import AppKit
import Combine
import QuartzCore

/// The common destination of filter, calendar, side-tab, menu and navigation changes.
struct TaskContentSelection: Equatable {
    let scope: String
    let start: String?
    let end: String?
    let group: String?
    let tag: String?

    @MainActor init(state: TaskPanelState) {
        scope = state.scope; start = state.customStart; end = state.customEnd
        group = state.groupID; tag = state.activeTag
    }
}

@MainActor
final class TaskContentTransitionOpacity: ObservableObject {
    @Published private(set) var value: Double = 1
    var onValueChanged: ((Double) -> Void)?
    var hasSnapshot = false
    func set(_ next: Double) {
        guard value != next else { return }
        value = next
        onValueChanged?(next)
    }
}

/// Pure AppKit viewport snapshot crossfade overlay during filter/group switches.
final class TaskContentTransitionView: NSView {
    static let duration: TimeInterval = 0.18
    #if DEBUG
    static var installTimer: ((Timer) -> Void)?
    #endif
    private weak var state: TaskPanelState?
    private var subscriptions: Set<AnyCancellable> = []
    private var selection: TaskContentSelection?
    private var snapshot: NSImage?
    private var timer: Timer?
    private var pending = false
    private var generation = UUID()
    private var disabled = false
    weak var opacity: TaskContentTransitionOpacity?
    private(set) var outgoingOpacity: CGFloat = 0
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    func update(state: TaskPanelState, selection next: TaskContentSelection, disabled: Bool) {
        self.disabled = disabled
        if self.state !== state {
            stop(publishOpacity: false)
            self.state = state
            subscriptions.removeAll()
            state.$scope.dropFirst().sink { [weak self, weak state] value in
                if value != state?.scope { self?.capturePresentedViewport() }
            }.store(in: &subscriptions)
            state.$groupID.dropFirst().sink { [weak self, weak state] value in
                if value != state?.groupID { self?.capturePresentedViewport() }
            }.store(in: &subscriptions)
            state.$customStart.dropFirst().sink { [weak self, weak state] value in
                if value != state?.customStart { self?.capturePresentedViewport() }
            }.store(in: &subscriptions)
            state.$customEnd.dropFirst().sink { [weak self, weak state] value in
                if value != state?.customEnd { self?.capturePresentedViewport() }
            }.store(in: &subscriptions)
            state.$activeTag.dropFirst().sink { [weak self, weak state] value in
                if value != state?.activeTag { self?.capturePresentedViewport() }
            }.store(in: &subscriptions)
        }
        if disabled || LayoutMotionInputs.shouldReduceMotion(false) { stop(publishOpacity: true) }
        else if next != selection && pending { begin() }
        selection = next
    }

    private func capturePresentedViewport() {
        guard !disabled, !LayoutMotionInputs.shouldReduceMotion(false),
              bounds.width > 0, bounds.height > 0 else { return }
        var ancestor = superview
        var captureRoot: NSView?
        while let view = ancestor {
            if view.layer != nil { captureRoot = view }
            ancestor = view.superview
        }
        guard let root = captureRoot else { return }
        guard !pending else { return }
        let rect = convert(bounds, to: root)
        guard let layer = root.layer else { return }
        let scale = window?.backingScaleFactor ?? 2
        guard let context = CGContext(
            data: nil,
            width: Int(ceil(rect.width * scale)),
            height: Int(ceil(rect.height * scale)),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -rect.minX, y: -rect.minY)
        (layer.presentation() ?? layer).render(in: context)
        guard let pixels = context.makeImage() else { return }
        let image = NSImage(cgImage: pixels, size: bounds.size)
        timer?.invalidate(); timer = nil
        snapshot = image
        opacity?.hasSnapshot = true
        outgoingOpacity = 1
        pending = true
        needsDisplay = true
        generation = UUID()
        let request = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == request, self.snapshot != nil else { return }
            if self.disabled || LayoutMotionInputs.shouldReduceMotion(false) { self.stop() }
            else {
                self.opacity?.set(Double(1 - self.outgoingOpacity))
                if self.pending { self.begin() }
            }
        }
    }

    private func begin() {
        pending = false
        let began = LayoutMotionInputs.now
        timer?.invalidate()
        let clock = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                let t = min(1, max(0, (LayoutMotionInputs.now - began) / Self.duration))
                if t >= 1 || LayoutMotionInputs.shouldReduceMotion(false) { self.stop(); return }
                self.outgoingOpacity = 1 - t * t * (3 - 2 * t)
                self.opacity?.set(Double(1 - self.outgoingOpacity))
                self.needsDisplay = true
            }
        }
        timer = clock
        #if DEBUG
        if let installTimer = Self.installTimer { installTimer(clock); return }
        #endif
        RunLoop.main.add(clock, forMode: .common)
    }

    override func draw(_ dirtyRect: NSRect) {
        snapshot?.draw(in: bounds, from: .zero, operation: .sourceOver,
                       fraction: outgoingOpacity, respectFlipped: true, hints: nil)
    }

    func stop(publishOpacity: Bool = true) {
        generation = UUID()
        timer?.invalidate(); timer = nil
        snapshot = nil; pending = false; outgoingOpacity = 0
        opacity?.hasSnapshot = false
        if publishOpacity { opacity?.set(1) }
        needsDisplay = true
    }

    deinit { timer?.invalidate() }
}
