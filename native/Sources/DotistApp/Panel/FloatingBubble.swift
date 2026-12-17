import AppKit
import Combine
import CoreText
import DotistCore
import QuartzCore

/// Informational bubble labels rendered via CoreText using exact ink bounds.
final class BubbleTextView: NSView {
    var lines: [NSAttributedString] = [] { didSet { needsDisplay = true } }
    var centered = false { didSet { needsDisplay = true } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 0, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.textMatrix = .identity
        context.textPosition = .zero
        let runs = lines.compactMap { text -> (CTLine, CGRect)? in
            guard text.length > 0 else { return nil }
            let full = CTLineCreateWithAttributedString(text)
            let token = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: text.attributes(at: 0, effectiveRange: nil)))
            let line = CTLineGetTypographicBounds(full, nil, nil, nil) > bounds.width
                ? CTLineCreateTruncatedLine(full, bounds.width, .end, token) ?? token : full
            let ink = CTLineGetImageBounds(line, context)
            return ink.isEmpty || ink.isNull ? nil : (line, ink)
        }
        let gap: CGFloat = 6
        let height = runs.reduce(CGFloat(0)) { $0 + $1.1.height } + CGFloat(max(0, runs.count - 1)) * gap
        var top = bounds.midY + height / 2
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let haloColor = isDark
            ? CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.36)
            : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.32)
        context.setShadow(offset: .zero, blur: 1.5, color: haloColor)
        for (line, ink) in runs {
            context.textPosition = CGPoint(x: centered ? bounds.midX - ink.midX : 0, y: top - ink.maxY)
            CTLineDraw(line, context)
            top -= ink.height + gap
        }
    }
}

/// Pure AppKit floating bubble & hover strip view (replaces SwiftUI FloatingBubble).
@MainActor
final class FloatingBubbleView: FlippedView {
    let model: AppModel
    let motion: PanelMotion
    let groupName: String?
    let contextMenuHandler: (NSEvent, NSView) -> Void

    var details: BubbleContent { didSet { updateContent() } }
    var reveal: CGFloat = 0 { didSet { if abs(reveal - oldValue) > 0.0001 { updateLayout() } } }
    var extra: CGFloat = 0 { didSet { if abs(extra - oldValue) > 0.0001 { updateLayout() } } }
    var filter: [String] = [] { didSet { if filter != oldValue { updateContent() } } }
    var onPressChanged: ((Bool) -> Void)?
    var onCompleteFocusedTask: ((DotistTask) -> Void)?
    var onCompleteReminder: ((DotistTask) -> Void)?
    var onSnoozeReminder: ((DotistTask, Int) -> Void)?
    var onDismissReminder: ((DotistTask) -> Void)?
    var onOpenReminder: ((DotistTask) -> Void)?

    private let detailClipView = FlippedView()
    private let detailTextView = BubbleTextView()
    private let filterTextView = BubbleTextView()
    let countTextView = BubbleTextView()
    let reminderBellView = OpticalSymbolView(name: "bell.fill", size: 16, weight: .medium, color: DotistDesign.accent)
    let pointerView = BubblePointerView()
    let focusCompleteBtn = DotistPlainButton()
    let reminderCompleteBtn = DotistPlainButton()
    let reminderSnoozeBtn = ReminderSnoozeButton()
    private var typographyObserver: AnyCancellable?
    private var reminderStateObserver: AnyCancellable?
    private var reminderBellTransitionToken = 0
    private var lastAppliedReminderState: BubbleReminderState = .idle

    init(
        model: AppModel,
        motion: PanelMotion,
        details: BubbleContent,
        groupName: String?,
        contextMenu: @escaping (NSEvent, NSView) -> Void
    ) {
        self.model = model
        self.motion = motion
        self.details = details
        self.groupName = groupName
        self.contextMenuHandler = contextMenu
        super.init(frame: .zero)
        wantsLayer = true

        detailClipView.wantsLayer = true
        detailClipView.layer?.masksToBounds = true
        detailClipView.addSubview(detailTextView)
        addSubview(detailClipView)
        addSubview(filterTextView)

        countTextView.wantsLayer = true
        countTextView.centered = true
        addSubview(countTextView)

        reminderBellView.wantsLayer = true
        reminderBellView.alphaValue = 0
        reminderBellView.isHidden = true
        reminderBellView.setAccessibilityIdentifier("bubble-reminder-bell")
        addSubview(reminderBellView)

        configurePointer()
        addSubview(pointerView)

        configureReminderActionButtons()
        addSubview(focusCompleteBtn)
        addSubview(reminderCompleteBtn)
        addSubview(reminderSnoozeBtn)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        updateContent()

        typographyObserver = DotistTypography.shared.$preferences.dropFirst().sink { [weak self] _ in
            self?.updateContent()
        }
        reminderStateObserver = motion.$reminderState.dropFirst().sink { [weak self] _ in
            self?.syncReminderBallState(animated: true)
        }
    }

    required init?(coder: NSCoder) { nil }

    override func accessibilityPerformPress() -> Bool {
        if details.isReminder, let task = details.task, let onOpenReminder {
            onOpenReminder(task)
            return true
        }
        motion.toggleBubble()
        return true
    }

    private func configureReminderActionButtons() {
        focusCompleteBtn.title = ""
        focusCompleteBtn.pressedCornerRadius = 12
        focusCompleteBtn.pressScale = DotistButtonFeedback.defaultPressScale
        focusCompleteBtn.feedbackStyle = .luminous
        let focusCheckSym = OpticalSymbolView(name: "checkmark", size: 11, weight: .semibold, color: DotistDesign.accent)
        focusCheckSym.autoresizingMask = [.width, .height]
        focusCompleteBtn.addSubview(focusCheckSym)
        focusCompleteBtn.setAccessibilityIdentifier("bubble-focus-complete")
        focusCompleteBtn.isHidden = true
        focusCompleteBtn.alphaValue = 0
        focusCompleteBtn.onAction = { [weak self] in
            guard let self, let task = self.details.task else { return }
            self.onCompleteFocusedTask?(task)
        }

        reminderCompleteBtn.title = ""
        reminderCompleteBtn.pressedCornerRadius = 12
        reminderCompleteBtn.pressScale = DotistButtonFeedback.defaultPressScale
        reminderCompleteBtn.feedbackStyle = .luminous
        let checkSym = OpticalSymbolView(name: "checkmark", size: 11, weight: .semibold, color: DotistDesign.accent)
        checkSym.autoresizingMask = [.width, .height]
        reminderCompleteBtn.addSubview(checkSym)
        reminderCompleteBtn.setAccessibilityIdentifier("bubble-reminder-complete")
        reminderCompleteBtn.isHidden = true
        reminderCompleteBtn.alphaValue = 0
        reminderCompleteBtn.onAction = { [weak self] in
            guard let self, let task = self.details.task else { return }
            self.onCompleteReminder?(task)
        }

        reminderSnoozeBtn.title = ""
        reminderSnoozeBtn.pressedCornerRadius = 12
        reminderSnoozeBtn.pressScale = DotistButtonFeedback.defaultPressScale
        reminderSnoozeBtn.feedbackStyle = .luminous
        let snoozeSym = OpticalSymbolView(name: "clock.arrow.circlepath", size: 11, weight: .medium, color: DotistDesign.muted)
        snoozeSym.autoresizingMask = [.width, .height]
        reminderSnoozeBtn.addSubview(snoozeSym)
        reminderSnoozeBtn.onHoverChange = { hovering in
            snoozeSym.tintColor = hovering ? DotistDesign.ink : DotistDesign.muted
        }
        reminderSnoozeBtn.setAccessibilityIdentifier("bubble-reminder-snooze")
        reminderSnoozeBtn.isHidden = true
        reminderSnoozeBtn.alphaValue = 0
        reminderSnoozeBtn.onAction = { [weak self] in
            guard let self, let task = self.details.task else { return }
            self.onSnoozeReminder?(task, 15)
        }
        reminderSnoozeBtn.onRightClick = { [weak self] event, view in
            self?.showReminderSnoozeMenu(event: event, in: view)
        }
    }

    private func showReminderSnoozeMenu(event: NSEvent, in view: NSView) {
        guard let task = details.task else { return }
        let menu = NSMenu()
        menu.addItem(ContextMenuActionItem(title: model.text("推迟 15 分钟"), symbol: "clock") { [weak self] in
            self?.onSnoozeReminder?(task, 15)
        })
        menu.addItem(ContextMenuActionItem(title: model.text("推迟 1 小时"), symbol: "clock.badge.checkmark") { [weak self] in
            self?.onSnoozeReminder?(task, 60)
        })
        menu.addItem(ContextMenuActionItem(title: model.text("推迟到明天"), symbol: "sunrise") { [weak self] in
            let minutes = Self.minutesUntilTomorrowMorning()
            self?.onSnoozeReminder?(task, minutes)
        })
        menu.addItem(.separator())
        menu.addItem(ContextMenuActionItem(title: model.text("忽略提醒"), symbol: "bell.slash") { [weak self] in
            self?.onDismissReminder?(task)
        })
        motion.showMenu(menu, event: event, in: view)
    }

    private static func minutesUntilTomorrowMorning(from now: Date = Date(), calendar: Calendar = .current) -> Int {
        let nowFloor = calendar.date(from: calendar.dateComponents([.year, .month, .day, .hour, .minute], from: now)) ?? now
        let startOfToday = calendar.startOfDay(for: now)
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday),
              let tomorrowNine = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) else {
            return 60 * 12
        }
        return max(15, Int(tomorrowNine.timeIntervalSince(nowFloor) / 60))
    }

    private func configurePointer() {
        pointerView.action = { [weak self] in
            guard let self, self.motion.environment.pointerEventsEnabled else { return }
            if self.details.isReminder, let task = self.details.task, let onOpen = self.onOpenReminder {
                onOpen(task)
            } else {
                self.motion.toggleBubble()
            }
        }
        pointerView.drag = { [weak self] in
            guard let self, self.motion.environment.pointerEventsEnabled else { return }
            self.motion.beginBubbleDrag()
        }
        pointerView.hover = { [weak self] active in
            guard let self, self.motion.environment.pointerEventsEnabled else { return }
            self.motion.setHover(active)
        }
        pointerView.contextMenu = { [weak self] event, view in
            guard let self, self.motion.environment.pointerEventsEnabled else { return }
            self.contextMenuHandler(event, view)
        }
        pointerView.dragEnd = { [weak self] in
            guard let self, self.motion.environment.pointerEventsEnabled else { return }
            self.motion.finishBubbleMove()
        }
        pointerView.preparePress = { [weak self] in
            self?.motion.prepareExpansionOnPress()
        }
        pointerView.cancelPress = { [weak self] in
            self?.motion.cancelExpansionOnPress()
        }
        pointerView.pressChanged = { [weak self] pressed in
            guard let self else { return }
            self.applyBubblePressScale(pressed)
            self.onPressChanged?(pressed)
        }
    }

    private func applyBubblePressScale(_ pressed: Bool) {
        guard let countLayer = countTextView.layer else { return }
        let targetTransform: CATransform3D
        if pressed && countTextView.bounds.width > 1 && countTextView.bounds.height > 1 {
            var t = CATransform3DIdentity
            t = CATransform3DTranslate(t, countTextView.bounds.midX, countTextView.bounds.midY, 0)
            t = CATransform3DScale(t, DotistButtonFeedback.defaultPressScale, DotistButtonFeedback.defaultPressScale, 1)
            t = CATransform3DTranslate(t, -countTextView.bounds.midX, -countTextView.bounds.midY, 0)
            targetTransform = t
        } else {
            targetTransform = CATransform3DIdentity
        }
        if DotistMotion.shouldReduceMotion || window?.isVisible != true {
            DotistMotion.disableActions { countLayer.transform = targetTransform }
        } else {
            CATransaction.begin()
            CATransaction.setAnimationDuration(pressed ? DotistButtonFeedback.pressInDuration : DotistButtonFeedback.releaseDuration)
            CATransaction.setAnimationTimingFunction(DotistMotion.snappyEaseOut)
            countLayer.transform = targetTransform
            CATransaction.commit()
        }
    }

    private func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, serif: Bool = false, color: NSColor) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: DotistDesign.nativeFont(size, weight: weight, serif: serif, language: model.language),
            .foregroundColor: color
        ])
    }

    private var textLines: [NSAttributedString] {
        let displayTitle = (details.task == nil && filter.contains(details.title))
            ? model.text("没有待办")
            : details.title
        let title = label(displayTitle, size: 13, weight: .medium, color: DotistDesign.ink)
        let visibleGroup = details.group.flatMap { (!details.isReminder && filter.contains($0)) ? nil : $0 }
        let visibleDue = details.due
        if details.isReminder {
            guard visibleGroup != nil || visibleDue != nil else { return [title] }
            let metadata = NSMutableAttributedString(string: "")
            if let group = visibleGroup {
                metadata.append(label(group, size: 12, weight: .semibold, serif: false, color: DotistDesign.muted))
            }
            if visibleGroup != nil && visibleDue != nil {
                metadata.append(label(" · ", size: 12, color: DotistDesign.muted))
            }
            if let due = visibleDue {
                metadata.append(label(due, size: 12, color: DotistDesign.accent))
            }
            return [title, metadata]
        }

        let visibleFocusLabel: String? = details.isFocusedTask ? model.text("聚焦中") : nil
        let visibleRepeat = details.repeatSummary
        let visibleOverdueCount: String? = (!details.dueIsOverdue && details.overdueCount > 0)
            ? model.text("有 {n} 件已逾期任务").replacingOccurrences(of: "{n}", with: "\(details.overdueCount)")
            : nil
        guard visibleFocusLabel != nil || visibleGroup != nil || visibleDue != nil || visibleRepeat != nil || visibleOverdueCount != nil else {
            return [title]
        }
        let metadata = NSMutableAttributedString(string: "")
        var hasSegment = false
        if let focusText = visibleFocusLabel {
            metadata.append(label(focusText, size: 12, weight: .medium, color: DotistDesign.accent))
            hasSegment = true
        }
        if let group = visibleGroup {
            if hasSegment {
                metadata.append(label(" · ", size: 12, color: DotistDesign.muted))
            }
            metadata.append(label(group, size: 12, weight: .semibold, serif: false, color: DotistDesign.muted))
            hasSegment = true
        }
        if let due = visibleDue {
            if hasSegment {
                metadata.append(label(" · ", size: 12, color: DotistDesign.muted))
            }
            let dueText = details.dueIsOverdue ? "\(model.text("已逾期")) · \(due)" : due
            metadata.append(label(dueText, size: 12, color: details.dueIsOverdue ? DotistDesign.danger : DotistDesign.muted))
            hasSegment = true
        }
        if let repeatSummary = visibleRepeat {
            if hasSegment {
                metadata.append(label(" · ", size: 12, color: DotistDesign.muted))
            }
            metadata.append(label(repeatSummary, size: 12, color: DotistDesign.muted))
            hasSegment = true
        }
        if let overdueText = visibleOverdueCount {
            if hasSegment {
                metadata.append(label(" · ", size: 12, color: DotistDesign.muted))
            }
            metadata.append(label(overdueText, size: 12, color: DotistDesign.danger))
        }
        return [title, metadata]
    }

    func syncReminderBallState(animated: Bool) {
        let state = motion.reminderState
        let countColor: NSColor
        if state.isPending {
            countColor = DotistDesign.accent
        } else if state == .idle && details.overdueCount > 0 {
            countColor = DotistDesign.danger
        } else {
            countColor = DotistDesign.ink
        }
        countTextView.lines = [label("\(details.remaining)", size: 20, weight: .semibold, color: countColor)]
        reminderBellView.tintColor = DotistDesign.accent

        let showBell = state.isPeeking
        let stateChanged = state != lastAppliedReminderState
        lastAppliedReminderState = state
        let shouldAnimate = animated && stateChanged && !DotistMotion.shouldReduceMotion && window?.isVisible == true

        reminderBellTransitionToken &+= 1
        let token = reminderBellTransitionToken
        if showBell {
            reminderBellView.isHidden = false
            if shouldAnimate {
                DotistMotion.animate(duration: 0.14, timing: .easeOut) {
                    self.countTextView.animator().alphaValue = 0
                    self.reminderBellView.animator().alphaValue = 1
                }
            } else {
                countTextView.alphaValue = 0
                reminderBellView.alphaValue = 1
            }
        } else {
            if shouldAnimate {
                DotistMotion.animate(duration: 0.14, timing: .easeOut, changes: {
                    self.countTextView.animator().alphaValue = 1
                    self.reminderBellView.animator().alphaValue = 0
                }, completion: { [weak self] in
                    guard let self, self.reminderBellTransitionToken == token else { return }
                    self.reminderBellView.isHidden = true
                })
            } else {
                countTextView.alphaValue = 1
                reminderBellView.alphaValue = 0
                reminderBellView.isHidden = true
            }
        }
    }

    func updateContent() {
        detailTextView.lines = textLines
        filterTextView.lines = filter.map { label($0, size: 12, color: DotistDesign.muted) }
        filterTextView.isHidden = details.isReminder || filter.isEmpty || extra <= 0
        syncReminderBallState(animated: false)
        pointerView.isHidden = !motion.environment.pointerEventsEnabled

        focusCompleteBtn.toolTip = model.text("完成聚焦任务")
        focusCompleteBtn.setAccessibilityLabel(model.text("完成聚焦任务"))
        reminderCompleteBtn.toolTip = model.text("完成")
        reminderCompleteBtn.setAccessibilityLabel(model.text("完成提醒任务"))
        reminderSnoozeBtn.toolTip = model.text("推迟 15 分钟")
        reminderSnoozeBtn.setAccessibilityLabel(model.text("推迟提醒"))

        var axLabel = groupName.map {
            model.text("展开分组 {name}").replacingOccurrences(of: "{name}", with: $0)
        } ?? (details.remaining > 0
            ? model.text("还有 {n} 件，点击展开").replacingOccurrences(of: "{n}", with: "\(details.remaining)")
            : model.text("全部完成，点击展开"))
        if details.overdueCount > 0 {
            let overdueText = model.text("有 {n} 件已逾期任务").replacingOccurrences(of: "{n}", with: "\(details.overdueCount)")
            axLabel += " · \(overdueText)"
        }
        setAccessibilityLabel(axLabel)
        let axValue = motion.filterState?.isTodayAgenda == true ? model.todayCountLabel(details.remaining) : ""
        setAccessibilityValue(axValue)
        updateLayout()
    }

    override func layout() {
        super.layout()
        updateLayout()
    }

    func updateLayout() {
        let width = bounds.width
        let height: CGFloat = 48
        let onRight = motion.bubbleOnRight
        let clampedReveal = min(1, max(0, reveal))

        let clipWidth = max(0, width - 48)
        detailClipView.frame = CGRect(x: onRight ? 0 : 48, y: 0, width: clipWidth, height: height)

        let effectiveExtra: CGFloat = details.isReminder ? 0 : extra
        let showsFocusComplete = !details.isReminder && details.isFocusedTask && details.task != nil
        let actionReserve: CGFloat = details.isReminder ? 64 : (showsFocusComplete ? 34 : 0)
        let textWidth = max(0, width - 78 - effectiveExtra - actionReserve)
        let rawFade = min(1, max(0, (clampedReveal - 0.24) / 0.62))
        let smoothFade = rawFade * rawFade * (3 - 2 * rawFade)
        let slideOffset = (1 - smoothFade) * 18 * (onRight ? 1 : -1)
        let baseX: CGFloat
        if details.isReminder || showsFocusComplete {
            baseX = onRight ? (12 + actionReserve) : (18 + effectiveExtra)
        } else {
            baseX = onRight ? 12 : (18 + effectiveExtra)
        }
        detailTextView.frame = CGRect(x: baseX + slideOffset, y: 0, width: textWidth, height: height)
        detailClipView.alphaValue = smoothFade

        if !details.isReminder, !filter.isEmpty, extra > 0 {
            filterTextView.isHidden = false
            let fw = max(0, extra - 16)
            filterTextView.frame = CGRect(
                x: onRight ? max(0, width - 52 - fw) : 52,
                y: 0,
                width: fw,
                height: height
            )
        } else {
            filterTextView.isHidden = true
        }

        let ballFrame = CGRect(x: onRight ? max(0, width - 48) : 0, y: 0, width: 48, height: height)
        countTextView.frame = ballFrame
        reminderBellView.frame = ballFrame
        pointerView.frame = bounds

        if details.isReminder && clampedReveal > 0.55 {
            focusCompleteBtn.isHidden = true
            focusCompleteBtn.alphaValue = 0
            reminderCompleteBtn.isHidden = false
            reminderSnoozeBtn.isHidden = false
            reminderCompleteBtn.alphaValue = smoothFade
            reminderSnoozeBtn.alphaValue = smoothFade
            if onRight {
                reminderCompleteBtn.frame = CGRect(x: 10, y: 12, width: 24, height: 24)
                reminderSnoozeBtn.frame = CGRect(x: 40, y: 12, width: 24, height: 24)
            } else {
                reminderCompleteBtn.frame = CGRect(x: max(48, width - 64), y: 12, width: 24, height: 24)
                reminderSnoozeBtn.frame = CGRect(x: max(78, width - 34), y: 12, width: 24, height: 24)
            }
        } else if showsFocusComplete && clampedReveal > 0.55 {
            reminderCompleteBtn.isHidden = true
            reminderSnoozeBtn.isHidden = true
            reminderCompleteBtn.alphaValue = 0
            reminderSnoozeBtn.alphaValue = 0
            focusCompleteBtn.isHidden = false
            focusCompleteBtn.alphaValue = smoothFade
            if onRight {
                focusCompleteBtn.frame = CGRect(x: 10, y: 12, width: 24, height: 24)
            } else {
                focusCompleteBtn.frame = CGRect(x: max(48, width - 34), y: 12, width: 24, height: 24)
            }
        } else {
            focusCompleteBtn.isHidden = true
            focusCompleteBtn.alphaValue = 0
            reminderCompleteBtn.isHidden = true
            reminderSnoozeBtn.isHidden = true
            reminderCompleteBtn.alphaValue = 0
            reminderSnoozeBtn.alphaValue = 0
        }
    }
}

final class ReminderSnoozeButton: DotistPlainButton {
    var onRightClick: ((NSEvent, NSView) -> Void)?

    override func rightMouseDown(with event: NSEvent) {
        if let onRightClick {
            onRightClick(event, self)
        } else {
            super.rightMouseDown(with: event)
        }
    }
}


final class BubblePointerView: NSView {
    var action: () -> Void = {}
    var drag: () -> Void = {}
    var hover: (Bool) -> Void = { _ in }
    var contextMenu: (NSEvent, NSView) -> Void = { _, _ in }
    var dragEnd: () -> Void = {}
    var preparePress: () -> Void = {}
    var cancelPress: () -> Void = {}
    var pressChanged: (Bool) -> Void = { _ in }
    private var down: (mouse: NSPoint, origin: NSPoint)?
    private var dragged = false
    private var hoverTrackingArea: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        // This AppKit overlay owns pointer input, including while another app is active.
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        hoverTrackingArea = area
        addTrackingArea(area)
    }
    override func mouseEntered(with event: NSEvent) { hover(true) }
    override func mouseExited(with event: NSEvent) { hover(false) }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
        guard let window else { return }
        down = (window.convertPoint(toScreen: event.locationInWindow), window.frame.origin)
        dragged = false
        preparePress()
        pressChanged(true)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let down, let window else { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        let dx = point.x - down.mouse.x, dy = point.y - down.mouse.y
        guard dragged || hypot(dx, dy) > 4 else { return }
        if !dragged { dragged = true; cancelPress(); drag() }
        // Keep the bubble out of the system drag session that offers edge tiling.
        window.setFrameOrigin(NSPoint(x: down.origin.x + dx, y: down.origin.y + dy))
    }
    override func mouseUp(with event: NSEvent) {
        guard down != nil else { return }
        down = nil
        pressChanged(false)
        defer { dragged = false }
        if dragged { dragEnd(); return }
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
        else { cancelPress() }
    }
    override func rightMouseDown(with event: NSEvent) {
        pressChanged(false)
        cancelPress()
        down = nil
        dragged = false
        contextMenu(event, self)
    }
}
