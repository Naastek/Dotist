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
final class TaskContentTransitionOpacity {
    private(set) var value: Double = 1
    private(set) var offsetY: CGFloat = 0
    var onValueChanged: ((Double) -> Void)?
    /// Callback invoked on every 120Hz transition frame with `(incomingOpacity, incomingOffsetY)`.
    var onMotionChanged: ((Double, CGFloat) -> Void)?
    var hasSnapshot = false
    func set(_ next: Double, offsetY: CGFloat = 0) {
        let changed = value != next
        value = next
        self.offsetY = offsetY
        if changed {
            onValueChanged?(next)
        }
        onMotionChanged?(next, offsetY)
    }
}

/// Pure AppKit viewport snapshot crossfade + directional GPU slide overlay during filter/group switches.
/// Captures ONLY its immediate list container (transparent background, never baking in the old glass tint)
/// and composites at up to 120Hz via CADisplayLink.
final class TaskContentTransitionView: NSView {
    static let duration: TimeInterval = 0.20
    private static let slideDistance: CGFloat = 10
    #if DEBUG
    static var installTimer: ((Timer) -> Void)?
    #endif
    /// Optional directional provider returning `+1` when moving down the side-tab list,
    /// `-1` when moving up, or `0` for non-directional transitions.
    var groupDirectionProvider: ((_ from: String?, _ to: String?) -> CGFloat)?
    /// Optional predicate returning `true` when the list view itself will animate the
    /// group change with a live structural row diff (e.g. `All <-> Group` with shared visible rows),
    /// bypassing full-viewport bitmap snapshotting and avoiding opacity dips on shared rows.
    var shouldBypassSnapshotForGroupSwitch: ((_ from: String?, _ to: String?) -> Bool)?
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
    private var slideDirection: CGFloat = 0
    weak var opacity: TaskContentTransitionOpacity?
    private(set) var outgoingOpacity: CGFloat = 0
    var isTransitioning: Bool { pending || snapshotImage != nil }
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
            state.$groupID.dropFirst().sink { [weak self, weak state] value in
                guard let self, value != state?.groupID else { return }
                if self.shouldBypassSnapshotForGroupSwitch?(state?.groupID, value) == true {
                    if self.isTransitioning { self.stop(publishOpacity: true) }
                    return
                }
                self.slideDirection = self.groupDirectionProvider?(state?.groupID, value) ?? 0
                self.capturePresentedViewport()
            }.store(in: &subscriptions)
            state.$scope.dropFirst().sink { [weak self, weak state] value in
                if value != state?.scope {
                    self?.slideDirection = 0
                    self?.capturePresentedViewport()
                }
            }.store(in: &subscriptions)
            state.$customStart.dropFirst().sink { [weak self, weak state] value in
                if value != state?.customStart {
                    self?.slideDirection = 0
                    self?.capturePresentedViewport()
                }
            }.store(in: &subscriptions)
            state.$customEnd.dropFirst().sink { [weak self, weak state] value in
                if value != state?.customEnd {
                    self?.slideDirection = 0
                    self?.capturePresentedViewport()
                }
            }.store(in: &subscriptions)
            state.$activeTag.dropFirst().sink { [weak self, weak state] value in
                if value != state?.activeTag {
                    self?.slideDirection = 0
                    self?.capturePresentedViewport()
                }
            }.store(in: &subscriptions)
        }
        if disabled || LayoutMotionInputs.shouldReduceMotion(false) { stop(publishOpacity: true) }
        else if next != selection && pending { begin() }
        selection = next
    }

    private func capturePresentedViewport() {
        guard !disabled, !LayoutMotionInputs.shouldReduceMotion(false),
              bounds.width > 0, bounds.height > 0 else { return }
        // Capture only our immediate superview (e.g. listHostView) so the snapshot stays
        // transparent and never bakes in the previous group's Liquid Glass background color.
        guard let root = superview else { return }
        if root.layer == nil { root.wantsLayer = true }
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
        if root.isFlipped || rootLayer.isGeometryFlipped {
            context.translateBy(x: 0, y: rect.height)
            context.scaleBy(x: 1, y: -1)
        }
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
            layer?.transform = CATransform3DIdentity
            // Atomically hide live content beneath the captured outgoing bitmap on the exact same
            // frame so muted text and anti-aliased glyph edges never double-composite for 1 tick.
            opacity?.set(0, offsetY: 0)
        }
        generation = UUID()
        let request = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == request, self.snapshotImage != nil else { return }
            if self.disabled || LayoutMotionInputs.shouldReduceMotion(false) { self.stop() }
            else if self.pending {
                self.begin()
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
        let startOffsetY = slideDirection * Self.slideDistance
        opacity?.set(Double(1 - outgoingOpacity), offsetY: startOffsetY)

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
        let eased = t * t * (3 - 2 * t)
        outgoingOpacity = 1 - eased
        let outgoingOffsetY = -slideDirection * Self.slideDistance * 0.8 * eased
        let incomingOffsetY = slideDirection * Self.slideDistance * (1 - eased)
        DotistMotion.disableActions {
            layer?.opacity = Float(outgoingOpacity)
            layer?.transform = abs(outgoingOffsetY) > 0.01
                ? CATransform3DMakeTranslation(0, outgoingOffsetY, 0)
                : CATransform3DIdentity
        }
        opacity?.set(Double(1 - outgoingOpacity), offsetY: incomingOffsetY)
    }

    func stop(publishOpacity: Bool = true) {
        generation = UUID()
        stopClock()
        snapshotImage = nil
        pending = false
        outgoingOpacity = 0
        slideDirection = 0
        DotistMotion.disableActions {
            layer?.contents = nil
            layer?.opacity = 0
            layer?.transform = CATransform3DIdentity
        }
        opacity?.hasSnapshot = false
        if publishOpacity { opacity?.set(1, offsetY: 0) }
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
