import AppKit
import Combine
import QuartzCore

/// Mask only the scrolling ink, before applying the glass shell.
enum DateFilterEdgeMask {
    static let safeBand: CGFloat = 4
    static let fadeWidth: CGFloat = 20
    static let contentInset: CGFloat = safeBand + fadeWidth

    static func makeGradientLayer(width: CGFloat, height: CGFloat) -> CAGradientLayer {
        let layer = CAGradientLayer()
        layer.frame = CGRect(x: 0, y: 0, width: width, height: height)
        layer.startPoint = CGPoint(x: 0, y: 0.5)
        layer.endPoint = CGPoint(x: 1, y: 0.5)
        updateGradientLayer(layer, width: width, height: height)
        return layer
    }

    static func updateGradientLayer(_ layer: CAGradientLayer, width: CGFloat, height: CGFloat) {
        let w = max(1, width)
        let clear = Double(min(0.5, safeBand / w))
        let solid = Double(min(0.5, contentInset / w))
        DotistMotion.disableActions {
            layer.frame = CGRect(x: 0, y: 0, width: width, height: height)
            layer.startPoint = CGPoint(x: 0, y: 0.5)
            layer.endPoint = CGPoint(x: 1, y: 0.5)
            layer.colors = [
                NSColor.clear.cgColor,
                NSColor.clear.cgColor,
                NSColor.black.cgColor,
                NSColor.black.cgColor,
                NSColor.clear.cgColor,
                NSColor.clear.cgColor
            ]
            layer.locations = [
                0,
                NSNumber(value: clear),
                NSNumber(value: solid),
                NSNumber(value: 1 - solid),
                NSNumber(value: 1 - clear),
                1
            ]
        }
    }
}

/// Hover and date-control interaction hold the strip open. Only an exit (or
/// an opening without hover) starts the two-second idle lifetime.
@MainActor
final class DateFilterPresentation: ObservableObject {
    enum Mode: String, Equatable {
        case auto
        case manual
        case always
    }

    @Published private(set) var isOpen = false
    var mode: Mode = .auto {
        didSet {
            guard mode != oldValue else { return }
            generation = UUID()
            if mode == .always {
                isOpen = true
            } else if oldValue == .always {
                isOpen = false
            } else if mode == .auto && isOpen {
                restartTimeout()
            }
        }
    }
    private var generation = UUID()
    private(set) var isHovered = false
    private(set) var controlsActive = false
    private let schedule: (TimeInterval, @escaping @MainActor @Sendable () -> Void) -> Void

    init(schedule: @escaping (TimeInterval, @escaping @MainActor @Sendable () -> Void) -> Void = { delay, action in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: action)
    }) { self.schedule = schedule }

    func toggle() {
        if mode == .always {
            isOpen = true
            return
        }
        if isOpen { dismiss() }
        else { isOpen = true; restartTimeout() }
    }
    func hoverChanged(_ inside: Bool) {
        guard isHovered != inside else { return }
        isHovered = inside
        if isOpen { restartTimeout() }
    }
    func dateControlsChanged(_ active: Bool) {
        guard controlsActive != active else { return }
        controlsActive = active
        if isOpen { restartTimeout() }
    }
    func contentClicked() {
        guard mode == .auto else { return }
        let request = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == request, self.mode == .auto else { return }
            self.dismiss()
        }
    }
    private func restartTimeout() {
        generation = UUID()
        guard mode == .auto, isOpen, !isHovered, !controlsActive else { return }
        let request = generation
        schedule(2) { [weak self] in
            guard let self, self.generation == request, self.mode == .auto, !self.isHovered, !self.controlsActive else { return }
            self.dismiss()
        }
    }
    /// Selection intentionally leaves the active hover/idle deadline unchanged.
    func selected() {}
    func dismiss() {
        guard mode != .always else { return }
        generation = UUID()
        isOpen = false
        isHovered = false
    }
}

/// Native pointer tracking view that also samples after layout.
final class DateFilterHoverView: NSView {
    var enabled = false {
        didSet {
            if enabled && tracking == nil { updateTrackingAreas() }
            sampleAfterLayout()
        }
    }
    var changed: (Bool) -> Void = { _ in }
    var pointerInWindow: ((NSWindow) -> CGPoint?) = { window in
        window.isVisible ? window.mouseLocationOutsideOfEventStream : nil
    }
    private var tracking: NSTrackingArea?
    private var sampleGeneration = UUID()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        updateTrackingAreas()
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); sampleAfterLayout() }
    override func layout() { super.layout(); sampleAfterLayout() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect, .enabledDuringMouseDrag],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area); tracking = area
        sampleAfterLayout()
    }

    override func mouseEntered(with event: NSEvent) { samplePointer() }
    override func mouseExited(with event: NSEvent) { publish(false) }

    func sampleAfterLayout() {
        let request = UUID(); sampleGeneration = request
        DispatchQueue.main.async { [weak self] in
            guard let self, self.sampleGeneration == request else { return }
            self.samplePointer()
        }
    }

    func samplePointer() {
        guard enabled, !isHiddenOrHasHiddenAncestor, let window,
              let point = pointerInWindow(window) else { publish(false); return }
        let local = convert(point, from: nil)
        publish(bounds.contains(local) && visibleRect.contains(local))
    }

    private func publish(_ value: Bool) { changed(value) }

    func stop() {
        sampleGeneration = UUID()
        if let tracking { removeTrackingArea(tracking) }; tracking = nil
        publish(false)
    }
}

/// Observe clicks in below-filter content to dismiss the filter strip on mouse-up.
final class DateFilterContentClickView: NSView {
    var enabled = false { didSet { if !enabled { pressedButton = nil } } }
    var dismiss: () -> Void = {}
    private var pressedButton: Int?
    private var monitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil && monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp]
            ) { [weak self] event in
                self?.observe(event, from: event.window) ?? event
            }
        } else if window == nil {
            stop()
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        pressedButton = nil
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    func observe(_ event: NSEvent, from eventWindow: NSWindow?) -> NSEvent {
        guard enabled, let window, eventWindow === window else { return event }
        let point = convert(event.locationInWindow, from: nil)
        let inside = !isHiddenOrHasHiddenAncestor && bounds.contains(point) && visibleRect.contains(point)
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            pressedButton = inside ? event.buttonNumber : nil
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            let clicked = inside && pressedButton == event.buttonNumber
            pressedButton = nil
            if clicked { dismiss() }
        default: break
        }
        return event
    }
}

/// Bounded ease-out motion clock for date filter pushdown and label selection scale/weight crossfade.
@MainActor
final class DateFilterSelectionMotion {
    static let duration = 0.16
    #if DEBUG
    struct Sample {
        let id: ObjectIdentifier
        let event: String
        let time: TimeInterval
        let fraction: CGFloat
        let target: CGFloat
    }
    static var trace: ((Sample) -> Void)?
    static var installTimer: ((Timer) -> Void)?
    static var testEnvironmentReduceMotion: Bool?
    private func record(_ event: String, target: CGFloat) {
        Self.trace?(Sample(id: ObjectIdentifier(self), event: event, time: LayoutMotionInputs.now,
                           fraction: fraction, target: target))
    }
    #endif

    private(set) var fraction: CGFloat
    var onFractionChanged: ((CGFloat) -> Void)?
    private var timer: Timer?

    init(selected: Bool) { fraction = selected ? 1 : 0 }

    static func environmentReduceMotion(_ value: Bool) -> Bool {
        #if DEBUG
        if let testEnvironmentReduceMotion { return testEnvironmentReduceMotion }
        #endif
        return value
    }

    func appear(selected: Bool) {
        stop()
        publish(selected ? 1 : 0)
        #if DEBUG
        record("appear", target: selected ? 1 : 0)
        #endif
    }

    static func animationDuration(reduceMotion: Bool) -> TimeInterval? {
        (environmentReduceMotion(reduceMotion) || LayoutMotionInputs.shouldReduceMotion(false)) ? nil : duration
    }

    func setSelected(_ selected: Bool, reduceMotion: Bool) {
        stop()
        let target: CGFloat = selected ? 1 : 0
        #if DEBUG
        record("select(environment=\(reduceMotion),system=\(LayoutMotionInputs.shouldReduceMotion(false)))", target: target)
        #endif
        guard !reduceMotion, !LayoutMotionInputs.shouldReduceMotion(false), fraction != target else {
            publish(target)
            #if DEBUG
            record("snap", target: target)
            #endif
            return
        }
        let start = fraction
        let began = LayoutMotionInputs.now
        let clock = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                let t = min(1, max(0, (LayoutMotionInputs.now - began) / Self.duration))
                let eased = 1 - pow(1 - t, 3)
                self.publish(LayoutMotionInputs.shouldReduceMotion(false) ? target : start + (target - start) * eased)
                #if DEBUG
                self.record("tick(began=\(began))", target: target)
                #endif
                if t >= 1 || self.fraction == target { self.stop() }
            }
        }
        timer = clock
        #if DEBUG
        if let installTimer = Self.installTimer { installTimer(clock); return }
        #endif
        RunLoop.main.add(clock, forMode: .common)
    }

    private func publish(_ value: CGFloat) {
        fraction = value
        onFractionChanged?(value)
    }

    func stop() { timer?.invalidate(); timer = nil }
    deinit { timer?.invalidate() }
}

/// Pure AppKit crossfading/scaling optical label for date filter items.
@MainActor
final class DateFilterInkLabelView: FlippedView {
    private let regularLabel = OpticalTextView(title: "", size: 14, weight: .regular, language: "en", color: DotistDesign.faint)
    private let selectedLabel = OpticalTextView(title: "", size: 17, weight: .medium, language: "en", color: DotistDesign.ink)

    var title: String = "" { didSet { regularLabel.title = title; selectedLabel.title = title; needsLayout = true } }
    var language: String = "en" { didSet { regularLabel.language = language; selectedLabel.language = language; needsLayout = true } }
    var fraction: CGFloat = 0 { didSet { updateScaleAndOpacity() } }
    var regularColor: NSColor = DotistDesign.faint { didSet { regularLabel.textColor = regularColor } }
    var selectedColor: NSColor = DotistDesign.ink { didSet { selectedLabel.textColor = selectedColor } }
    var regularOpacity: CGFloat = 1 { didSet { updateScaleAndOpacity() } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        regularLabel.wantsLayer = true
        selectedLabel.wantsLayer = true
        regularLabel.alignment = .center
        selectedLabel.alignment = .center
        addSubview(regularLabel)
        addSubview(selectedLabel)
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        regularLabel.frame = bounds
        selectedLabel.frame = bounds
        updateScaleAndOpacity()
    }

    private func updateScaleAndOpacity() {
        let f = min(1, max(0, fraction))
        let size = 14 + 3 * f
        let regScale = size / 14
        let selScale = size / 17
        let cx = bounds.midX, cy = bounds.midY

        DotistMotion.disableActions {
            if let rl = regularLabel.layer {
                var t = CATransform3DIdentity
                t = CATransform3DTranslate(t, cx, cy, 0)
                t = CATransform3DScale(t, regScale, regScale, 1)
                t = CATransform3DTranslate(t, -cx, -cy, 0)
                rl.transform = t
                rl.opacity = Float((1 - f) * regularOpacity)
            }
            if let sl = selectedLabel.layer {
                var t = CATransform3DIdentity
                t = CATransform3DTranslate(t, cx, cy, 0)
                t = CATransform3DScale(t, selScale, selScale, 1)
                t = CATransform3DTranslate(t, -cx, -cy, 0)
                sl.transform = t
                sl.opacity = Float(f)
            }
        }
    }
}
