import AppKit
import Combine
import CoreText
import DotistCore
import QuartzCore

/// Pure CoreGraphics silhouette path shared by content masking and glass surface clipping.
struct FloatingPanelShape {
    let compact: Bool
    let transitioning: Bool
    let onRight: Bool
    var reveal: CGFloat
    var base: CGFloat = 48

    func cgPath(in rect: CGRect) -> CGPath {
        let width = compact && !transitioning ? base + (rect.width - base) * min(1, max(0, reveal)) : rect.width
        let surface = CGRect(x: rect.minX + (onRight ? rect.width - width : 0), y: rect.minY, width: width, height: rect.height)
        let radius: CGFloat
        if transitioning {
            let t = min(1, max(0, (min(surface.width, surface.height) - 48) / 80))
            radius = 24 + (DotistDesign.windowCornerRadius - 24) * t
        } else {
            radius = compact ? 24 : DotistDesign.windowCornerRadius
        }
        return DotistContinuousPath.roundedRect(in: surface, cornerRadius: radius)
    }
}

/// Pure AppKit floating panel host coordinating expanded content, compact bubble,
/// native Liquid Glass surface, hover-strip reveal animation, and continuous-corner masking.
@MainActor
final class FloatingPanelHostView: FlippedView {
    let model: AppModel
    let motion: PanelMotion
    let colorState: TaskPanelState
    let titleProvider: () -> String
    let groupName: String?
    let contextMenuHandler: (NSEvent, NSView) -> Void
    let expandedContentView: NSView

    let surfaceView = FloatingSurfaceView()
    let bubbleView: FloatingBubbleView
    private let maskedContainer = FlippedView()
    private let contentMaskLayer = CAShapeLayer()
    private let shadowInvalidation = ShadowInvalidationView()
    let resizeBorderView = PanelResizeBorderView()

    static let hoverEnterDuration: TimeInterval = 0.22
    static let hoverExitDuration: TimeInterval = 0.16

    private var hoverReveal: CGFloat = 0
    private var hoverDisplayLink: CADisplayLink?
    private var hoverLinkTarget: HoverRevealDisplayTarget?
    private var hoverTimer: Timer?
    private var hoverStart: CGFloat = 0
    private var hoverTarget: CGFloat = 0
    private var hoverBegan: CFTimeInterval = 0
    private var hoverActiveTarget: Bool = false
    private var isLiveResizing: Bool = false
    private var lastBubbleState: Bool = false
    private var pendingSyncScheduled = false
    private var pendingAnimatedBubbleFade = false
    private var subscriptions: Set<AnyCancellable> = []
    private var workspaceObserver: NSObjectProtocol?

    #if DEBUG
    var debugHoverReveal: CGFloat { hoverReveal }
    var debugHoverAnimationRunning: Bool { hoverDisplayLink != nil || hoverTimer != nil }
    #endif

    var onOpenReminder: ((DotistTask) -> Void)? {
        didSet { bubbleView.onOpenReminder = onOpenReminder }
    }

    var filter: [String] {
        colorState.filterParts(in: model, includeGroup: groupName == nil)
    }

    private var relevantPendingReminderIDs: [String] {
        let groupID = colorState.groupID
        return model.notifications.pendingReminderTaskIDs.filter { id in
            guard let task = model.tasks.first(where: { $0.id == id && !$0.completed && $0.deletedAt == nil }) else {
                return false
            }
            return groupID == nil || task.category == groupID
        }
    }

    private func resolvedRemindedTask(id: String) -> DotistTask? {
        if let task = model.tasks.first(where: { $0.id == id && !$0.completed && $0.deletedAt == nil }) {
            if let groupID = colorState.groupID, task.category != groupID {
                return nil
            }
            return task
        }
        if let preview = motion.previewReminderTask, preview.id == id {
            if let groupID = colorState.groupID, preview.category != groupID {
                return nil
            }
            return preview
        }
        return nil
    }

    var bubbleContent: BubbleContent {
        if let activeID = motion.reminderState.activeTaskID,
           let remindedTask = resolvedRemindedTask(id: activeID) {
            let extraCount = max(0, relevantPendingReminderIDs.count - 1)
            return BubbleContent(
                remindedTask: remindedTask,
                model: model,
                groupID: colorState.groupID,
                state: colorState,
                extraPendingCount: extraCount
            )
        }
        return BubbleContent(model: model, groupID: colorState.groupID, fallbackTitle: titleProvider(), state: colorState)
    }

    init(
        model: AppModel,
        motion: PanelMotion,
        colorState: TaskPanelState,
        title: @escaping () -> String,
        groupName: String?,
        contextMenu: @escaping (NSEvent, NSView) -> Void,
        content: NSView
    ) {
        self.model = model
        self.motion = motion
        self.colorState = colorState
        self.titleProvider = title
        self.groupName = groupName
        self.contextMenuHandler = contextMenu
        self.expandedContentView = content
        self.bubbleView = FloatingBubbleView(
            model: model,
            motion: motion,
            details: BubbleContent(model: model, groupID: colorState.groupID, fallbackTitle: title(), state: colorState),
            groupName: groupName,
            contextMenu: contextMenu
        )
        super.init(frame: .zero)
        wantsLayer = true

        addSubview(shadowInvalidation)
        addSubview(surfaceView)

        maskedContainer.wantsLayer = true
        maskedContainer.layer?.mask = contentMaskLayer
        maskedContainer.addSubview(expandedContentView)
        maskedContainer.addSubview(bubbleView)
        addSubview(maskedContainer)
        addSubview(resizeBorderView)
        resizeBorderView.onLiveResizeChange = { [weak self] resizing in
            guard let self else { return }
            self.isLiveResizing = resizing
            self.updateSurfaceAndMaskGeometry()
        }

        bubbleView.onPressChanged = { [weak self] pressed in
            self?.surfaceView.setBubblePressed(pressed)
        }
        bubbleView.onCompleteFocusedTask = { [weak self] task in
            guard let self else { return }
            if let latest = self.model.tasks.first(where: { $0.id == task.id && !$0.completed && $0.deletedAt == nil }) {
                self.model.complete(latest)
            }
        }
        bubbleView.onCompleteReminder = { [weak self] task in
            guard let self else { return }
            self.model.notifications.acknowledgeReminder(taskID: task.id)
            if let latest = self.model.tasks.first(where: { $0.id == task.id }) {
                self.model.complete(latest)
            }
        }
        bubbleView.onSnoozeReminder = { [weak self] task, minutes in
            guard let self else { return }
            if let latest = self.model.tasks.first(where: { $0.id == task.id }) {
                self.model.snoozeReminder(latest, minutes: minutes)
            } else {
                self.model.notifications.acknowledgeReminder(taskID: task.id)
            }
        }
        bubbleView.onDismissReminder = { [weak self] task in
            self?.model.notifications.acknowledgeReminder(taskID: task.id)
        }

        lastBubbleState = motion.bubble
        motion.filterState = colorState
        motion.filterLines = filter
        motion.bubbleContent = { [weak self, model] in
            self?.bubbleContent ?? BubbleContent(model: model)
        }

        bindPublishers()
        applyThemeAppearance()
        syncPresentation(animatedBubbleFade: false)
    }

    required init?(coder: NSCoder) { nil }

    isolated deinit {
        stopHoverAnimation()
        motion.surface.onChange = nil
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
        }
    }

    private func stopHoverAnimation() {
        hoverDisplayLink?.invalidate()
        hoverDisplayLink = nil
        hoverLinkTarget = nil
        hoverTimer?.invalidate()
        hoverTimer = nil
    }

    private func scheduleSync(animatedBubbleFade: Bool = false, refreshShadow: Bool = false) {
        if animatedBubbleFade { pendingAnimatedBubbleFade = true }
        guard !pendingSyncScheduled else { return }
        pendingSyncScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let animated = self.pendingAnimatedBubbleFade
            self.pendingSyncScheduled = false
            self.pendingAnimatedBubbleFade = false
            self.applyThemeAppearance()
            if refreshShadow { self.motion.refreshShadow() }
            self.syncPresentation(animatedBubbleFade: animated)
        }
    }

    private func bindPublishers() {
        motion.$bubble.dropFirst().sink { [weak self] _ in
            self?.scheduleSync(animatedBubbleFade: true)
        }.store(in: &subscriptions)

        motion.$animationInProgress.dropFirst().sink { [weak self] _ in
            self?.scheduleSync(animatedBubbleFade: false)
        }.store(in: &subscriptions)

        motion.$bubbleOnRight.dropFirst().sink { [weak self] _ in
            self?.scheduleSync(animatedBubbleFade: false)
        }.store(in: &subscriptions)

        motion.$transitionHost.dropFirst().sink { [weak self] _ in
            self?.scheduleSync(animatedBubbleFade: false)
        }.store(in: &subscriptions)

        motion.$reminderState.dropFirst().sink { [weak self] _ in
            guard let self else { return }
            self.refreshBubbleDetails()
            self.updateSurfaceAndMaskGeometry()
        }.store(in: &subscriptions)

        model.notifications.$pendingReminderTaskIDs.dropFirst().sink { [weak self] _ in
            self?.scheduleSync(animatedBubbleFade: false)
        }.store(in: &subscriptions)

        model.notifications.$peekingTaskID.dropFirst().sink { [weak self] _ in
            self?.scheduleSync(animatedBubbleFade: false)
        }.store(in: &subscriptions)

        // Start hover reveal synchronously on the exact same runloop turn as `panel.setFrame`.
        motion.$hovering.dropFirst().sink { [weak self] active in
            self?.animateHoverReveal(active: active)
        }.store(in: &subscriptions)

        // Commit 120Hz CADisplayLink surface & mask updates synchronously in the same VSync transaction.
        motion.surface.onChange = { [weak self] in
            self?.updateSurfaceAndMaskGeometry()
        }

        model.$settings.dropFirst().sink { [weak self] _ in
            self?.scheduleSync(animatedBubbleFade: false, refreshShadow: true)
        }.store(in: &subscriptions)

        model.$tasks.dropFirst().sink { [weak self] _ in
            self?.scheduleSync(animatedBubbleFade: false)
        }.store(in: &subscriptions)

        model.$groups.dropFirst().sink { [weak self] _ in
            self?.scheduleSync(animatedBubbleFade: false, refreshShadow: true)
        }.store(in: &subscriptions)

        AppModel.civilDateChanges().sink { [weak self] _ in
            self?.scheduleSync(animatedBubbleFade: false)
        }.store(in: &subscriptions)

        colorState.$groupID.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.handleFilterOrColorChange() }
        }.store(in: &subscriptions)

        colorState.$scope.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.handleFilterOrColorChange() }
        }.store(in: &subscriptions)

        colorState.$activeTag.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.handleFilterOrColorChange() }
        }.store(in: &subscriptions)

        colorState.$customStart.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.handleFilterOrColorChange() }
        }.store(in: &subscriptions)

        colorState.$customEnd.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.handleFilterOrColorChange() }
        }.store(in: &subscriptions)

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.motion.refreshShadow()
                self?.syncSurfaceColor()
                self?.updateSurfaceAndMaskGeometry()
            }
        }
    }

    private func handleFilterOrColorChange() {
        let lines = filter
        motion.filterLines = lines
        motion.refreshBaseWidth()
        motion.refreshShadow()
        refreshBubbleDetails()
        updateSurfaceAndMaskGeometry()
    }

    private func applyThemeAppearance() {
        appearance = DotistDesign.appearance(for: model.settings.theme)
    }

    private func refreshBubbleDetails() {
        bubbleView.details = bubbleContent
        bubbleView.filter = filter
        bubbleView.extra = motion.reminderState != .idle ? 0 : motion.filterExtra
    }

    private func syncSurfaceColor() {
        surfaceView.material = model.settings.resolvedPanelMaterial
        surfaceView.groupColor = model.themeColor(forGroup: colorState.groupID)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        motion.refreshShadow()
        motion.filterState = colorState
        motion.filterLines = filter
        syncPresentation(animatedBubbleFade: false)
    }

    override func layout() {
        super.layout()
        shadowInvalidation.frame = bounds
        maskedContainer.frame = bounds
        resizeBorderView.frame = bounds
        updateLayoutGeometry()
    }

    private func syncPresentation(animatedBubbleFade: Bool) {
        let isBubble = motion.bubble
        let animating = motion.animationInProgress

        refreshBubbleDetails()
        updateLayoutGeometry()

        let targetExpandedAlpha: CGFloat = isBubble ? 0 : 1
        let targetBubbleAlpha: CGFloat = isBubble ? 1 : 0

        if animatedBubbleFade && !DotistMotion.shouldReduceMotion {
            let duration: TimeInterval = isBubble ? 0.08 : 0.14
            let delay: TimeInterval = isBubble ? 0 : 0.1
            if delay > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, self.motion.bubble == isBubble else { return }
                    DotistMotion.animate(duration: duration, timing: .easeOut) {
                        self.expandedContentView.animator().alphaValue = targetExpandedAlpha
                    }
                }
            } else {
                DotistMotion.animate(duration: duration, timing: .easeOut) {
                    self.expandedContentView.animator().alphaValue = targetExpandedAlpha
                }
            }
            bubbleView.alphaValue = targetBubbleAlpha
        } else {
            expandedContentView.alphaValue = targetExpandedAlpha
            bubbleView.alphaValue = targetBubbleAlpha
        }

        expandedContentView.isHidden = false
        bubbleView.isHidden = !isBubble && !animating && targetBubbleAlpha == 0
        bubbleView.setAccessibilityHidden(!isBubble || animating)
        expandedContentView.setAccessibilityHidden(isBubble || animating)
        resizeBorderView.isResizable = !isBubble && !animating && (window?.styleMask.contains(.resizable) ?? true)
        lastBubbleState = isBubble
    }

    private func updateLayoutGeometry() {
        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return }

        let host = motion.transitionHost
        let fixed = motion.bubble || motion.animationInProgress
        let expanded = host.map { $0.local($0.expanded) }
            ?? CGRect(origin: .zero, size: fixed ? motion.transitionSize : size)
        let restingCompact = motion.bubble
            ? CGRect(origin: .zero, size: size)
            : CGRect(x: motion.bubbleOnRight ? size.width - 48 : 0, y: 0, width: 48, height: 48)
        let compact = host.map { $0.local($0.compact) } ?? restingCompact

        expandedContentView.frame = expanded
        bubbleView.frame = compact
        bubbleView.extra = motion.reminderState != .idle ? 0 : motion.filterExtra
        bubbleView.reveal = hoverReveal
        bubbleView.updateLayout()

        updateSurfaceAndMaskGeometry()
    }

    private func updateSurfaceAndMaskGeometry() {
        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return }

        let extra = motion.filterExtra
        let frame = motion.surface.transitionFrame ?? CGRect(origin: .zero, size: size)
        let dynamicMotion = motion.animationInProgress || isLiveResizing

        surfaceView.batchUpdate(
            frame: frame,
            compact: motion.bubble,
            transitioning: dynamicMotion,
            onRight: motion.bubbleOnRight,
            reveal: hoverReveal,
            baseWidth: 48 + extra,
            frameInsets: motion.surface.value,
            material: model.settings.resolvedPanelMaterial,
            groupColor: model.themeColor(forGroup: colorState.groupID),
            reminderPending: motion.reminderState.isPending
        )

        let shape = FloatingPanelShape(
            compact: motion.bubble,
            transitioning: motion.animationInProgress,
            onRight: motion.bubbleOnRight,
            reveal: hoverReveal,
            base: 48 + extra
        )

        DotistMotion.disableActions {
            contentMaskLayer.frame = bounds
            var transform = CGAffineTransform(translationX: frame.minX, y: frame.minY)
            contentMaskLayer.path = shape.cgPath(in: CGRect(origin: .zero, size: frame.size)).copy(using: &transform)
        }
    }

    private func animateHoverReveal(active: Bool) {
        stopHoverAnimation()
        let target: CGFloat = active ? 1 : 0
        if !motion.bubble || motion.animationInProgress {
            hoverReveal = target
            updateLayoutGeometry()
            return
        }
        if DotistMotion.shouldReduceMotion {
            hoverReveal = target
            updateLayoutGeometry()
            motion.finishHover(active)
            updateLayoutGeometry()
            return
        }
        hoverStart = hoverReveal
        hoverTarget = target
        hoverActiveTarget = active
        hoverBegan = CACurrentMediaTime()
        updateLayoutGeometry()

        if let window, window.isVisible {
            let linkTarget = HoverRevealDisplayTarget(host: self)
            let link = window.displayLink(target: linkTarget, selector: #selector(HoverRevealDisplayTarget.tick(_:)))
            link.add(to: .main, forMode: .common)
            hoverLinkTarget = linkTarget
            hoverDisplayLink = link
        } else {
            let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self else { timer.invalidate(); return }
                    self.stepHoverReveal()
                }
            }
            hoverTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    fileprivate func stepHoverReveal() {
        let duration: TimeInterval = hoverActiveTarget ? Self.hoverEnterDuration : Self.hoverExitDuration
        let t = min(1.0, max(0.0, (CACurrentMediaTime() - hoverBegan) / duration))
        let eased = hoverActiveTarget
            ? CGFloat(DotistUnitCurve.hoverEnter(t))
            : CGFloat(DotistUnitCurve.hoverExit(t))
        hoverReveal = hoverStart + (hoverTarget - hoverStart) * eased
        if t >= 1.0 {
            let finishedActive = hoverActiveTarget
            hoverReveal = hoverTarget
            stopHoverAnimation()
            updateLayoutGeometry()
            motion.finishHover(finishedActive)
            updateLayoutGeometry()
        } else {
            updateLayoutGeometry()
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        if motion.animationInProgress { return nil }
        if motion.bubble {
            return bubbleView.hitTest(convert(local, to: bubbleView.superview))
        }
        if let resizeHit = resizeBorderView.hitTest(convert(local, to: resizeBorderView.superview)) {
            return resizeHit
        }
        return expandedContentView.hitTest(convert(local, to: expandedContentView.superview))
    }
}

private final class HoverRevealDisplayTarget: NSObject {
    weak var host: FloatingPanelHostView?

    init(host: FloatingPanelHostView) {
        self.host = host
    }

    @objc func tick(_ link: CADisplayLink) {
        MainActor.assumeIsolated {
            guard let host else {
                link.invalidate()
                return
            }
            host.stepHoverReveal()
        }
    }
}
