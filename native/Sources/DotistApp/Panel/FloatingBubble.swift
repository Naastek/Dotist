import AppKit
import Combine
import CoreText
import DotistCore
import QuartzCore

/// Informational bubble labels rendered via CoreText using exact ink bounds.
final class BubbleTextView: NSView {
    enum HorizontalAlignment {
        case leading
        case center
        case trailing
    }

    var lines: [NSAttributedString] = [] { didSet { needsDisplay = true } }
    var centered = false {
        didSet {
            alignment = centered ? .center : .leading
            needsDisplay = true
        }
    }
    var alignment: HorizontalAlignment = .leading { didSet { needsDisplay = true } }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    var isTruncatingFirstLine: Bool {
        guard bounds.width > 0, let first = lines.first, first.length > 0 else { return false }
        let full = CTLineCreateWithAttributedString(first)
        return CGFloat(CTLineGetTypographicBounds(full, nil, nil, nil)) > bounds.width
    }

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
            let x: CGFloat
            switch alignment {
            case .leading:
                x = 0
            case .center:
                x = bounds.midX - ink.midX
            case .trailing:
                x = bounds.width - ink.maxX
            }
            context.textPosition = CGPoint(x: x, y: top - ink.maxY)
            CTLineDraw(line, context)
            top -= ink.height + gap
        }
    }
}

/// Concentric 36×36pt (`R_inner = 18pt = 22pt - 4pt`) recessed optical dial well anchoring the count/bell when the strip expands.
final class BubbleDialWellView: NSView {
    override var isFlipped: Bool { true }
    var emphasizedFocus = false { didSet { if emphasizedFocus != oldValue { needsDisplay = true } } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 2, bounds.height > 2,
              let ctx = NSGraphicsContext.current?.cgContext else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let solid = DotistDesign.usesSolidSurface(for: effectiveAppearance)
        // Strictly symmetric bounds (`minY + maxY == bounds.height`) so offscreen ink bounds stay centered at `midY = 24.0`.
        let wellRect = bounds.insetBy(dx: 1.0, dy: 1.0)
        let radius = min(wellRect.width, wellRect.height) * 0.5

        ctx.saveGState()
        defer { ctx.restoreGState() }

        // 1. Recessed dial interior fill
        let fillColor: NSColor
        if emphasizedFocus {
            fillColor = DotistDesign.accent.withAlphaComponent(isDark ? 0.12 : 0.075)
        } else if isDark {
            fillColor = NSColor.black.withAlphaComponent(solid ? 0.22 : 0.28)
        } else {
            fillColor = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: solid ? 0.05 : 0.055)
        }
        ctx.addEllipse(in: wellRect)
        ctx.setFillColor(DotistDesign.resolve(fillColor, in: effectiveAppearance))
        ctx.fillPath()

        // 2. Top recessed inner shadow + bottom inner catch-light inside symmetric ellipse clip
        if !solid {
            ctx.saveGState()
            ctx.addEllipse(in: wellRect)
            ctx.clip()
            let shadowTopAlpha: CGFloat = isDark ? 0.34 : 0.082
            let colors = [
                NSColor.black.withAlphaComponent(shadowTopAlpha).cgColor,
                NSColor.black.withAlphaComponent(0.0).cgColor
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 1.0]) {
                ctx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: wellRect.midX, y: wellRect.minY),
                    end: CGPoint(x: wellRect.midX, y: wellRect.minY + min(5.0, radius)),
                    options: []
                )
            }
            let lipAlpha: CGFloat = isDark ? 0.085 : 0.095
            let lipColors = [
                NSColor.white.withAlphaComponent(0.0).cgColor,
                NSColor.white.withAlphaComponent(lipAlpha).cgColor
            ] as CFArray
            if let lipGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: lipColors, locations: [0.0, 1.0]) {
                ctx.drawLinearGradient(
                    lipGrad,
                    start: CGPoint(x: wellRect.midX, y: wellRect.maxY - 2.0),
                    end: CGPoint(x: wellRect.midX, y: wellRect.maxY),
                    options: []
                )
            }
            ctx.restoreGState()
        }

        // 3. Crisp symmetric optical bezel ring
        let ringColor: NSColor
        if emphasizedFocus {
            ringColor = DotistDesign.accent.withAlphaComponent(isDark ? 0.36 : 0.32)
        } else if isDark {
            ringColor = NSColor.white.withAlphaComponent(0.08)
        } else {
            ringColor = NSColor.black.withAlphaComponent(0.085)
        }
        ctx.addEllipse(in: wellRect)
        ctx.setStrokeColor(DotistDesign.resolve(ringColor, in: effectiveAppearance))
        ctx.setLineWidth(emphasizedFocus ? 0.85 : 0.75)
        ctx.strokePath()
    }
}

/// Pure AppKit floating bubble & monoline hover gallery (`1C`: Horizontal Monoline + Concentric Recessed Dial).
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
    let detailTextView = BubbleTextView()
    let sideMetaTextView = BubbleTextView()
    private let filterTextView = BubbleTextView()
    let dialWellView = BubbleDialWellView()
    let countTextView = BubbleTextView()
    let reminderBellView = OpticalSymbolView(name: "bell", size: 15, weight: .medium, color: DotistDesign.ink)
    let pointerView = BubblePointerView()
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
        sideMetaTextView.alignment = .trailing
        detailClipView.addSubview(sideMetaTextView)
        addSubview(detailClipView)
        addSubview(filterTextView)

        dialWellView.alphaValue = 0
        dialWellView.setAccessibilityIdentifier("bubble-dial-well")
        addSubview(dialWellView)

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

    private static func minutesUntilTomorrowMorning(from now: Date = Date(), calendar: Calendar = .current) -> Int {
        let nowFloor = calendar.date(from: calendar.dateComponents([.year, .month, .day, .hour, .minute], from: now)) ?? now
        let startOfToday = calendar.startOfDay(for: now)
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday),
              let tomorrowNine = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) else {
            return 60 * 12
        }
        return max(15, Int(tomorrowNine.timeIntervalSince(nowFloor) / 60))
    }

    func presentContextMenu(event: NSEvent, in view: NSView) {
        if details.isReminder, let task = details.task {
            let menu = NSMenu()
            menu.addItem(ContextMenuActionItem(title: model.text("完成"), symbol: "checkmark.circle") { [weak self] in
                self?.onCompleteReminder?(task)
            })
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
            return
        }
        contextMenuHandler(event, view)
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
            self.presentContextMenu(event: event, in: view)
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

    private func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: DotistDesign.nativeFont(size, weight: weight, serif: false, language: model.language),
            .foregroundColor: color
        ])
    }

    private var titleAttributedLine: NSAttributedString {
        let displayTitle = (details.task == nil && filter.contains(details.title))
            ? model.text("没有待办")
            : details.title
        return label(displayTitle, size: BubbleContent.titleFontSize, weight: .medium, color: DotistDesign.ink)
    }

    private var sideMetaAttributedLine: NSAttributedString? {
        guard let meta = details.inlineMetadata(excluding: filter) else { return nil }
        return NSAttributedString(string: meta, attributes: [
            .font: BubbleContent.metaFont(language: model.language),
            .foregroundColor: DotistDesign.faint
        ])
    }

    func syncReminderBallState(animated: Bool) {
        let state = motion.reminderState
        let hasActiveDialHighlight = (!details.isReminder && details.isFocusedTask && details.task != nil) || state.isPending
        dialWellView.emphasizedFocus = hasActiveDialHighlight

        // Keep count calm ink (subtle accent ink only when dial is highlighted for active focus/pending reminder, never alarming red).
        let countColor: NSColor = DotistDesign.ink
        countTextView.lines = [label("\(details.remaining)", size: 19, weight: .semibold, color: countColor)]
        reminderBellView.tintColor = DotistDesign.ink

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
        detailTextView.lines = [titleAttributedLine]
        if let metaLine = sideMetaAttributedLine {
            sideMetaTextView.lines = [metaLine]
            sideMetaTextView.isHidden = false
        } else {
            sideMetaTextView.lines = []
            sideMetaTextView.isHidden = true
        }
        filterTextView.lines = filter.map { label($0, size: 12, color: DotistDesign.muted) }
        filterTextView.isHidden = details.isReminder || filter.isEmpty || extra <= 0
        syncReminderBallState(animated: false)
        pointerView.isHidden = !motion.environment.pointerEventsEnabled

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
        let rawFade = min(1, max(0, (clampedReveal - 0.24) / 0.62))
        let smoothFade = rawFade * rawFade * (3 - 2 * rawFade)
        let slideOffset = (1 - smoothFade) * 18 * (onRight ? 1 : -1)

        if let metaLine = sideMetaTextView.lines.first, !sideMetaTextView.isHidden {
            // Symmetric 12pt inner glass margin on leading edge and 12pt clearance before the 36pt concentric dial,
            // while reserving full CoreText typographic width so normal titles never truncate into `…`.
            let baseX: CGFloat = onRight ? 12 : (17.5 + effectiveExtra)
            let trailingX: CGFloat = onRight ? max(baseX, clipWidth - 6) : max(baseX, clipWidth - 12)
            let totalSpan = max(0, trailingX - baseX)
            let rawMetaW = BubbleContent.typographicWidth(of: metaLine) + 1
            let maxMetaW = max(0, min(rawMetaW, floor(totalSpan * 0.45)))
            let gap: CGFloat = maxMetaW > 0 ? 16 : 0
            let titleW = max(0, totalSpan - maxMetaW - gap)
            detailTextView.frame = CGRect(x: baseX + slideOffset, y: 0, width: titleW, height: height)
            sideMetaTextView.frame = CGRect(x: baseX + titleW + gap + slideOffset, y: 0, width: maxMetaW, height: height)
        } else {
            let baseX: CGFloat = onRight ? 12 : (18 + effectiveExtra)
            let totalSpan = max(0, width - 78 - effectiveExtra)
            detailTextView.frame = CGRect(x: baseX + slideOffset, y: 0, width: totalSpan, height: height)
            sideMetaTextView.frame = .zero
        }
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

        // Concentric 36×36pt (`R_inner = 18pt`) recessed dial centered at the 48×48 ball core `(core.midX, 24)`
        let dialSize: CGFloat = 36
        let dialX: CGFloat = onRight ? max(0, width - 24 - dialSize / 2) : (24 - dialSize / 2)
        dialWellView.frame = CGRect(x: dialX, y: (height - dialSize) / 2, width: dialSize, height: dialSize)
        dialWellView.alphaValue = smoothFade

        let ballFrame = CGRect(x: onRight ? max(0, width - 48) : 0, y: 0, width: 48, height: height)
        countTextView.frame = ballFrame
        reminderBellView.frame = ballFrame
        pointerView.frame = bounds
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
