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
/// Composites the captured snapshot directly on a GPU CALayer at up to 120Hz via CADisplayLink.
final class TaskContentTransitionView: NSView {
    static let duration: TimeInterval = 0.18
    #if DEBUG
    static var installTimer: ((Timer) -> Void)?
    #endif
    private weak var state: TaskPanelState?
    private var subscriptions: Set<AnyCancellable> = []
    private var selection: TaskContentSelection?
    private var snapshotImage: CGImage?
    private var timer: Timer?
    private var displayLink: CADisplayLink?
    private var linkTarget: TransitionDisplayTarget?
    private var animationBegan: TimeInterval = 0
    private var pending = false
    private var generation = UUID()
    private var disabled = false
    weak var opacity: TaskContentTransitionOpacity?
    private(set) var outgoingOpacity: CGFloat = 0
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.contentsGravity = .resize
        layer?.opacity = 0
    }

    required init?(coder: NSCoder) { nil }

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
        guard let rootLayer = root.layer else { return }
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
        (rootLayer.presentation() ?? rootLayer).render(in: context)
        guard let pixels = context.makeImage() else { return }
        stopClock()
        snapshotImage = pixels
        opacity?.hasSnapshot = true
        outgoingOpacity = 1
        pending = true
        wantsLayer = true
        DotistMotion.disableActions {
            layer?.contentsScale = scale
            layer?.contents = pixels
            layer?.opacity = 1
        }
        generation = UUID()
        let request = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == request, self.snapshotImage != nil else { return }
            if self.disabled || LayoutMotionInputs.shouldReduceMotion(false) { self.stop() }
            else {
                self.opacity?.set(Double(1 - self.outgoingOpacity))
                if self.pending { self.begin() }
            }
        }
    }

    private func stopClock() {
        timer?.invalidate()
        timer = nil
        displayLink?.invalidate()
        displayLink = nil
        linkTarget = nil
    }

    private func begin() {
        pending = false
        animationBegan = LayoutMotionInputs.now
        stopClock()

        #if DEBUG
        if let installTimer = Self.installTimer {
            let clock = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self else { timer.invalidate(); return }
                    self.step()
                }
            }
            timer = clock
            installTimer(clock)
            return
        }
        #endif

        if let window, window.isVisible {
            let target = TransitionDisplayTarget(view: self)
            let link = window.displayLink(target: target, selector: #selector(TransitionDisplayTarget.tick(_:)))
            link.add(to: .main, forMode: .common)
            linkTarget = target
            displayLink = link
        } else {
            let clock = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self else { timer.invalidate(); return }
                    self.step()
                }
            }
            timer = clock
            RunLoop.main.add(clock, forMode: .common)
        }
    }

    fileprivate func step() {
        let t = min(1, max(0, (LayoutMotionInputs.now - animationBegan) / Self.duration))
        if t >= 1 || LayoutMotionInputs.shouldReduceMotion(false) {
            stop()
            return
        }
        outgoingOpacity = 1 - t * t * (3 - 2 * t)
        DotistMotion.disableActions {
            layer?.opacity = Float(outgoingOpacity)
        }
        opacity?.set(Double(1 - outgoingOpacity))
    }

    func stop(publishOpacity: Bool = true) {
        generation = UUID()
        stopClock()
        snapshotImage = nil
        pending = false
        outgoingOpacity = 0
        DotistMotion.disableActions {
            layer?.contents = nil
            layer?.opacity = 0
        }
        opacity?.hasSnapshot = false
        if publishOpacity { opacity?.set(1) }
    }

    isolated deinit { stopClock() }
}

private final class TransitionDisplayTarget: NSObject {
    weak var view: TaskContentTransitionView?

    init(view: TaskContentTransitionView) {
        self.view = view
    }

    @objc func tick(_ link: CADisplayLink) {
        MainActor.assumeIsolated {
            guard let view else {
                link.invalidate()
                return
            }
            view.step()
        }
    }
}
