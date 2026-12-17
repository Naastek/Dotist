import AppKit
import Combine
import DotistCore
import QuartzCore

/// Pure AppKit multi-view workspace window hosting Calendar, Board, and Gantt views.
@MainActor
final class ViewsWindowView: FlippedView {
    let model: AppModel

    var viewMode = "calendar"
    var scale = "month"
    var selectedDate = Date()
    var visibleMonth = Date()
    var ganttAnchor = Date()
    var ganttScale = "month"
    var grouped = false
    var collapsedGroups: Set<String> = []
    var showUnscheduled = false
    private var lastContentWidth: CGFloat = 0

    private let backdropView = NSVisualEffectView()
    private let backdropTintLayer = CALayer()
    private let windowMaskLayer = CAShapeLayer()
    private let scrollView = NSScrollView()
    private let documentView = FlippedView()
    private let topEdgeFadeLayer = CAGradientLayer()
    private let headerDragHandle = WindowDragHandleView()
    private let modeTabContainer = NSGlassEffectContainerView()
    private let modeTabContainerHost = FlippedView()
    private let modeTabGlass = TransientGlassView()
    private let modeTabHost = FlippedView()
    private let modeTabBar = DotistTabBarView()
    private var contentStack: NSView?
    private var activePopover: NSPopover?
    private var cancellables: Set<AnyCancellable> = []
    private var pendingSyncScheduled = false
    private var pendingRebuildAfterDrag = false
    private var needsSyncWhenVisible = false
    private var hasInitializedScroll = false
    private var dateFormatters: [String: DateFormatter] = [:]
    private var lastBackdropKey: String = ""
    private var lastEffectiveAppearanceName: NSAppearance.Name?

    var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.firstWeekday = Calendar.current.firstWeekday
        return value
    }

    init(model: AppModel) {
        self.model = model
        super.init(frame: NSRect(x: 0, y: 0, width: 980, height: 680))

        wantsLayer = true
        layer?.mask = windowMaskLayer
        setAccessibilityElement(false)

        // Clean native macOS translucent window canvas (no glass-on-glass cancellation)
        backdropView.material = .windowBackground
        backdropView.blendingMode = .behindWindow
        backdropView.state = .active
        backdropView.wantsLayer = true
        backdropView.layer?.addSublayer(backdropTintLayer)
        addSubview(backdropView)

        scrollView.documentView = documentView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 52, left: 0, bottom: 0, right: 0)
        addSubview(scrollView)

        topEdgeFadeLayer.type = .axial
        topEdgeFadeLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        topEdgeFadeLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        topEdgeFadeLayer.locations = [0.0, 0.72, 1.0]
        layer?.addSublayer(topEdgeFadeLayer)

        addSubview(headerDragHandle)

        modeTabBar.style = .glassSlider
        modeTabBar.onSelect = { [weak self] mode in
            guard let self, self.viewMode != mode else { return }
            self.viewMode = mode
            self.needsLayout = true
            self.rebuildContent(animated: true)
        }
        modeTabGlass.cornerRadius = 17
        modeTabGlass.interactive = true
        modeTabGlass.showsSpecularRim = false
        modeTabGlass.embeddedContentView = modeTabHost
        modeTabHost.addSubview(modeTabBar)

        modeTabContainer.spacing = 8
        modeTabContainer.contentView = modeTabContainerHost
        modeTabContainerHost.addSubview(modeTabGlass)
        addSubview(modeTabContainer)

        model.$tasks.dropFirst().sink { [weak self] _ in self?.scheduleModelSync() }.store(in: &cancellables)
        model.$groups.dropFirst().sink { [weak self] _ in self?.scheduleModelSync() }.store(in: &cancellables)
        model.$settings.dropFirst().sink { [weak self] _ in self?.scheduleModelSync() }.store(in: &cancellables)
        model.$error.dropFirst().sink { [weak self] _ in self?.scheduleModelSync() }.store(in: &cancellables)
        model.$dragId.dropFirst().sink { [weak self] dragId in
            DispatchQueue.main.async { [weak self] in
                guard let self, dragId == nil, self.pendingRebuildAfterDrag else { return }
                self.pendingRebuildAfterDrag = false
                self.syncFromModel()
            }
        }.store(in: &cancellables)
        AppModel.civilDateChanges().sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.scheduleModelSync() }
        }.store(in: &cancellables)

        DotistTypography.shared.$preferences
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.scheduleModelSync()
            }
            .store(in: &cancellables)

        syncFromModel()
    }

    private func scheduleModelSync() {
        if window != nil && window?.isVisible == false {
            needsSyncWhenVisible = true
            return
        }
        guard !pendingSyncScheduled else { return }
        pendingSyncScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingSyncScheduled = false
            if self.window != nil && self.window?.isVisible == false {
                self.needsSyncWhenVisible = true
                return
            }
            if self.model.dragId != nil {
                self.pendingRebuildAfterDrag = true
                return
            }
            self.needsSyncWhenVisible = false
            self.syncFromModel()
        }
    }

    func syncIfNeeded() {
        guard needsSyncWhenVisible else { return }
        needsSyncWhenVisible = false
        syncFromModel()
    }

    required init?(coder: NSCoder) { nil }

    var currentViewMode: String { viewMode }

    func selectViewMode(_ mode: String) {
        guard ["calendar", "board", "gantt"].contains(mode), viewMode != mode else { return }
        viewMode = mode
        modeTabBar.selection = mode
        rebuildContent(animated: true)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        syncFromModel()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        let nextName = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        updateBackdropAppearance()
        if nextName != lastEffectiveAppearanceName {
            lastEffectiveAppearanceName = nextName
            rebuildContent()
        }
    }

    private func updateBackdropAppearance() {
        let isDark = DotistColorScheme.from(effectiveAppearance) == .dark
        let solid = DotistDesign.usesSolidSurface(for: effectiveAppearance)
        let key = "\(isDark)|\(solid)"
        guard key != lastBackdropKey else { return }
        lastBackdropKey = key
        DotistMotion.disableActions {
            let targetMaterial: NSVisualEffectView.Material = isDark ? .underWindowBackground : .windowBackground
            if backdropView.material != targetMaterial {
                backdropView.material = targetMaterial
            }
            backdropTintLayer.backgroundColor = solid
                ? DotistDesign.resolve(DotistDesign.solidFallbackSurface, in: effectiveAppearance)
                : (isDark
                    ? NSColor(srgbRed: 24 / 255, green: 24 / 255, blue: 26 / 255, alpha: 0.72).cgColor
                    : NSColor(srgbRed: 248 / 255, green: 249 / 255, blue: 251 / 255, alpha: 0.78).cgColor)
            let fadeTop = isDark
                ? NSColor(srgbRed: 26 / 255, green: 26 / 255, blue: 28 / 255, alpha: 0.72).cgColor
                : NSColor(srgbRed: 248 / 255, green: 249 / 255, blue: 251 / 255, alpha: 0.78).cgColor
            let fadeMid = isDark
                ? NSColor(srgbRed: 26 / 255, green: 26 / 255, blue: 28 / 255, alpha: 0.25).cgColor
                : NSColor(srgbRed: 248 / 255, green: 249 / 255, blue: 251 / 255, alpha: 0.28).cgColor
            topEdgeFadeLayer.colors = [fadeTop, fadeMid, NSColor.clear.cgColor]
        }
    }

    override func layout() {
        super.layout()
        DotistMotion.disableActions {
            windowMaskLayer.frame = bounds
            windowMaskLayer.path = DotistContinuousPath.roundedRect(in: bounds, cornerRadius: DotistDesign.windowCornerRadius)
            backdropView.frame = bounds
            backdropTintLayer.frame = backdropView.bounds
            topEdgeFadeLayer.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 60)
        }
        updateBackdropAppearance()

        scrollView.frame = bounds
        headerDragHandle.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 52)

        let tabSize = modeTabBar.intrinsicContentSize
        let glassW = tabSize.width
        let glassH = tabSize.height
        modeTabGlass.cornerRadius = glassH / 2
        let centeredX = round((bounds.width - glassW) / 2)
        modeTabContainer.frame = CGRect(
            x: max(88, min(centeredX, bounds.width - 16 - glassW)),
            y: (52 - glassH) / 2,
            width: glassW,
            height: glassH
        )
        modeTabContainerHost.frame = modeTabContainer.bounds
        modeTabGlass.frame = modeTabContainerHost.bounds
        modeTabGlass.updateAppearance()
        modeTabHost.frame = modeTabGlass.bounds
        modeTabBar.frame = modeTabHost.bounds

        if abs(bounds.width - lastContentWidth) > 1 {
            lastContentWidth = bounds.width
            rebuildContent()
        } else {
            layoutDocument()
        }
    }

    private func syncFromModel() {
        appearance = DotistDesign.appearance(for: model.settings.theme)
        modeTabBar.language = model.language
        modeTabBar.options = [
            ("calendar", model.text("日历")),
            ("board", model.text("看板")),
            ("gantt", model.text("甘特")),
        ]
        modeTabBar.selection = viewMode
        rebuildContent()
    }

    // MARK: - Date Helpers

    func startOfWeek(_ date: Date) -> Date {
        let start = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: start)
        return calendar.date(byAdding: .day, value: -((weekday - calendar.firstWeekday + 7) % 7), to: start)!
    }

    func startOfMonth(_ date: Date) -> Date {
        calendar.date(from: calendar.dateComponents([.year, .month], from: date))!
    }

    func day(_ date: Date, _ offset: Int) -> Date {
        calendar.date(byAdding: .day, value: offset, to: date)!
    }

    func choose(_ date: Date) {
        selectedDate = date
        visibleMonth = startOfMonth(date)
        rebuildContent(animated: true)
    }

    func movePeriod(_ direction: Int) {
        switch scale {
        case "day": choose(day(selectedDate, direction))
        case "week": choose(day(selectedDate, direction * 7))
        default:
            visibleMonth = calendar.date(byAdding: .month, value: direction, to: startOfMonth(visibleMonth))!
            rebuildContent(animated: true)
        }
    }

    func moveDate(_ date: Date, deltaDays: Int) {
        let target = day(date, deltaDays)
        selectedDate = target
        visibleMonth = startOfMonth(target)
        rebuildContent(animated: true)
    }

    func dateText(_ date: Date, format: String) -> String {
        let cal = calendar
        let key = "\(model.language)|\(cal.firstWeekday)|\(format)"
        let formatter: DateFormatter
        if let cached = dateFormatters[key] {
            formatter = cached
        } else {
            let created = DateFormatter()
            created.calendar = cal
            created.locale = Locale(identifier: model.language)
            created.setLocalizedDateFormatFromTemplate(format)
            dateFormatters[key] = created
            formatter = created
        }
        return formatter.string(from: date)
    }

    var ganttStart: Date { ganttScale == "week" ? startOfWeek(ganttAnchor) : startOfMonth(ganttAnchor) }
    var ganttCount: Int {
        if ganttScale == "week" { return 7 }
        return calendar.range(of: .day, in: .month, for: ganttStart)!.count
    }

    // MARK: - Content Builder

    func rebuildContent(animated: Bool = false) {
        if animated && !DotistMotion.shouldReduceMotion && window?.isVisible == true {
            scrollView.contentView.wantsLayer = true
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.16
            transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
            scrollView.contentView.layer?.add(transition, forKey: "viewsContentTransition")
        }
        let savedScroll = scrollView.contentView.bounds.origin
        contentStack?.removeFromSuperview()

        let viewportW = max(bounds.width, 632)
        let narrow = viewportW <= 860
        let padX: CGFloat = narrow ? 16 : 24
        let innerW = max(632 - padX * 2, viewportW - padX * 2)

        let container = FlippedView(frame: .zero)
        var y: CGFloat = 12

        if let error = model.error {
            let errLabel = makeLabel(model.text(error), size: 13, color: DotistDesign.danger)
            errLabel.frame = CGRect(x: padX, y: y, width: innerW, height: ceil(errLabel.intrinsicContentSize.height))
            container.addSubview(errLabel)
            y += errLabel.frame.height + 12
        }

        let bodyView: NSView
        switch viewMode {
        case "board":
            bodyView = buildBoardView(width: innerW, narrow: narrow)
        case "gantt":
            bodyView = buildGanttView(width: innerW, narrow: viewportW <= 760)
        default:
            let colHeight = max(340, bounds.height - 206)
            bodyView = buildCalendarView(width: innerW, narrow: narrow, wrapNavigation: viewportW <= 700, columnHeight: colHeight)
        }
        bodyView.frame.origin = CGPoint(x: padX, y: y)
        container.addSubview(bodyView)
        y += bodyView.frame.height + 20

        let docW = max(viewportW, bodyView.frame.width + padX * 2)
        let docH = max(max(0, scrollView.bounds.height - 52), y)
        container.frame = CGRect(x: 0, y: 0, width: docW, height: docH)
        documentView.frame = container.frame
        documentView.addSubview(container)
        contentStack = container

        let minY = -scrollView.contentInsets.top
        let maxY = max(minY, docH - scrollView.bounds.height)
        let targetY: CGFloat
        if !hasInitializedScroll {
            hasInitializedScroll = true
            targetY = minY
        } else {
            targetY = max(minY, min(savedScroll.y, maxY))
        }
        scrollView.contentView.scroll(to: NSPoint(x: min(savedScroll.x, max(0, docW - scrollView.bounds.width)), y: targetY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func layoutDocument() {
        guard let contentStack else { return }
        let docW = max(scrollView.bounds.width, contentStack.frame.width)
        let visibleH = max(0, scrollView.bounds.height - scrollView.contentInsets.top)
        let docH = max(visibleH, contentStack.frame.height)
        let target = CGRect(x: 0, y: 0, width: docW, height: docH)
        if documentView.frame != target {
            documentView.frame = target
        }
    }

    // MARK: - Shared Helpers

    func buildPeriodNavBar(
        options: [(String, String)],
        selection: String,
        onSelectScale: @escaping (String) -> Void,
        onPrevious: @escaping () -> Void,
        onToday: @escaping () -> Void,
        onNext: @escaping () -> Void
    ) -> NSView {
        let bar = FlippedView()
        var x: CGFloat = 0

        let scaleTabs = DotistTabBarView()
        scaleTabs.style = .typographic
        scaleTabs.language = model.language
        scaleTabs.options = options
        scaleTabs.selection = selection
        scaleTabs.onSelect = onSelectScale
        let stSize = scaleTabs.intrinsicContentSize
        scaleTabs.frame = CGRect(x: x, y: 1, width: stSize.width, height: 28)
        bar.addSubview(scaleTabs)
        x += stSize.width + 14

        let divider = RuleLineView(alpha: 0.55)
        divider.frame = CGRect(x: x, y: 8, width: 0.5, height: 14)
        bar.addSubview(divider)
        x += 12

        let prev = makeNavIconButton(symbol: "chevron.left", label: model.text("上一段"), action: onPrevious)
        prev.frame = CGRect(x: x, y: 3, width: 24, height: 24)
        bar.addSubview(prev)
        x += 26

        let today = makeActionTextButton(title: model.text("今天"), action: onToday)
        today.frame = CGRect(x: x, y: 3, width: today.frame.width, height: 24)
        bar.addSubview(today)
        x += today.frame.width + 2

        let next = makeNavIconButton(symbol: "chevron.right", label: model.text("下一段"), action: onNext)
        next.frame = CGRect(x: x, y: 3, width: 24, height: 24)
        bar.addSubview(next)
        x += 24

        bar.frame = CGRect(x: 0, y: 0, width: x, height: 30)
        return bar
    }

    func makeTaskCard(
        task: DotistTask,
        previous: String?,
        next: String?,
        scope: String,
        width: CGFloat,
        compact: Bool = false,
        calendarColumn: Bool = false,
        grouped: Bool = false
    ) -> ViewTaskCardView {
        let card = ViewTaskCardView(
            model: model,
            task: task,
            previous: previous,
            next: next,
            scope: scope,
            width: width,
            compact: compact,
            calendarColumn: calendarColumn,
            grouped: grouped
        )
        card.onPresentAdjustments = { [weak self] anchor, task, prev, nxt in
            self?.presentAdjustments(from: anchor, task: task, previous: prev, next: nxt)
        }
        return card
    }

    private func presentAdjustments(from anchor: NSView, task: DotistTask, previous: String?, next: String?) {
        activePopover?.performClose(nil)
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = !DotistMotion.shouldReduceMotion
        let controller = TaskAdjustmentPopoverController(
            model: model,
            task: task,
            previous: previous,
            next: next
        ) { [weak popover] in
            popover?.performClose(nil)
        }
        popover.contentViewController = controller
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxX)
        activePopover = popover
    }

    func makeNavIconButton(symbol: String, label: String, action: @escaping () -> Void) -> DotistPlainButton {
        let btn = DotistPlainButton()
        btn.frame = CGRect(x: 0, y: 0, width: 24, height: 24)
        btn.pressedCornerRadius = 12
        btn.pressScale = DotistButtonFeedback.defaultPressScale
        btn.feedbackStyle = .luminous
        btn.onAction = action
        btn.setAccessibilityLabel(label)
        let sym = OpticalSymbolView()
        sym.configure(name: symbol, size: 11, weight: .medium, color: DotistDesign.muted)
        sym.frame = btn.bounds
        sym.autoresizingMask = [.width, .height]
        btn.onHoverChange = { hovering in
            sym.tintColor = hovering ? DotistDesign.ink : DotistDesign.muted
        }
        btn.addSubview(sym)
        return btn
    }

    func makeActionTextButton(title: String, action: @escaping () -> Void) -> DotistPlainButton {
        let btn = DotistPlainButton()
        btn.pressedCornerRadius = 12
        btn.pressScale = DotistButtonFeedback.defaultPressScale
        btn.feedbackStyle = .luminous
        btn.onAction = action
        let lbl = OpticalTextView()
        lbl.configure(title: title, size: 12.5, weight: .medium, serif: false, language: model.language, color: DotistDesign.muted)
        let sz = lbl.intrinsicContentSize
        let w = ceil(sz.width) + 16
        lbl.frame = CGRect(x: 8, y: (24 - ceil(sz.height)) / 2, width: ceil(sz.width), height: ceil(sz.height))
        btn.onHoverChange = { hovering in
            lbl.textColor = hovering ? DotistDesign.ink : DotistDesign.muted
        }
        btn.addSubview(lbl)
        btn.frame = CGRect(x: 0, y: 0, width: w, height: 24)
        btn.setAccessibilityLabel(title)
        return btn
    }

    func makeLabel(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, serif: Bool = false, color: NSColor) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.font = DotistDesign.font(size, weight: weight, serif: serif, language: model.language)
        lbl.textColor = color
        lbl.lineBreakMode = .byTruncatingTail
        lbl.maximumNumberOfLines = 1
        return lbl
    }

    func makeWrappingLabel(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor, maxWidth: CGFloat, maxLines: Int) -> NSTextField {
        let lbl = NSTextField(wrappingLabelWithString: text)
        lbl.font = DotistDesign.font(size, weight: weight, language: model.language)
        lbl.textColor = color
        lbl.maximumNumberOfLines = maxLines
        lbl.preferredMaxLayoutWidth = maxWidth
        let size = lbl.sizeThatFits(NSSize(width: maxWidth, height: .greatestFiniteMagnitude))
        lbl.frame = CGRect(origin: .zero, size: CGSize(width: maxWidth, height: ceil(size.height)))
        return lbl
    }
}

// MARK: - Shared Surface & Hairline Primitives

final class RuleLineView: NSView {
    private let lineAlpha: CGFloat

    init(alpha: CGFloat) {
        self.lineAlpha = alpha
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColor()
    }

    override func layout() {
        super.layout()
        updateColor()
    }

    private func updateColor() {
        DotistMotion.disableActions {
            layer?.backgroundColor = DotistDesign.resolve(DotistDesign.rule, opacity: lineAlpha, in: effectiveAppearance)
        }
    }
}

final class SurfaceBoxView: FlippedView {
    private let cornerRadius: CGFloat
    private let customColor: NSColor?

    init(cornerRadius: CGFloat, customColor: NSColor? = nil) {
        self.cornerRadius = cornerRadius
        self.customColor = customColor
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColor()
    }

    override func layout() {
        super.layout()
        updateColor()
    }

    private func updateColor() {
        DotistMotion.disableActions {
            layer?.cornerRadius = cornerRadius
            layer?.cornerCurve = .continuous
            layer?.backgroundColor = DotistDesign.resolve(customColor ?? DotistDesign.surface, in: effectiveAppearance)
        }
    }
}
