import AppKit
import Combine
import DotistCore
import QuartzCore

/// Pure AppKit multi-view workspace window hosting Calendar, Board, and Gantt views.
@MainActor
final class ViewsWindowView: FlippedView {
    let model: AppModel

    private var viewMode = "calendar"
    private var scale = "month"
    private var selectedDate = Date()
    private var visibleMonth = Date()
    private var ganttAnchor = Date()
    private var ganttScale = "month"
    private var grouped = false
    private var collapsedGroups: Set<String> = []
    private var showUnscheduled = false
    private var keyboardDate: String?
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

    private var calendar: Calendar {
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
        updateBackdropAppearance()
        rebuildContent()
    }

    private func updateBackdropAppearance() {
        let isDark = DotistColorScheme.from(effectiveAppearance) == .dark
        let solid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency || DotistDesign.increasedContrast(effectiveAppearance)
        DotistMotion.disableActions {
            backdropView.material = isDark ? .underWindowBackground : .windowBackground
            backdropTintLayer.backgroundColor = solid
                ? DotistDesign.resolve(DotistDesign.paper, in: effectiveAppearance)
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

    private func startOfWeek(_ date: Date) -> Date {
        let start = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: start)
        return calendar.date(byAdding: .day, value: -((weekday - calendar.firstWeekday + 7) % 7), to: start)!
    }

    private func startOfMonth(_ date: Date) -> Date {
        calendar.date(from: calendar.dateComponents([.year, .month], from: date))!
    }

    private func day(_ date: Date, _ offset: Int) -> Date {
        calendar.date(byAdding: .day, value: offset, to: date)!
    }

    private func choose(_ date: Date) {
        selectedDate = date
        visibleMonth = startOfMonth(date)
        rebuildContent(animated: true)
    }

    private func movePeriod(_ direction: Int) {
        switch scale {
        case "day": choose(day(selectedDate, direction))
        case "week": choose(day(selectedDate, direction * 7))
        default:
            visibleMonth = calendar.date(byAdding: .month, value: direction, to: startOfMonth(visibleMonth))!
            rebuildContent(animated: true)
        }
    }

    private func moveDate(_ date: Date, deltaDays: Int) {
        let target = day(date, deltaDays)
        selectedDate = target
        visibleMonth = startOfMonth(target)
        keyboardDate = target.dotistDay
        rebuildContent(animated: true)
    }

    private func dateText(_ date: Date, format: String) -> String {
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

    private var ganttStart: Date { ganttScale == "week" ? startOfWeek(ganttAnchor) : startOfMonth(ganttAnchor) }
    private var ganttCount: Int {
        if ganttScale == "week" { return 7 }
        return calendar.range(of: .day, in: .month, for: ganttStart)!.count
    }

    // MARK: - Content Builder

    private func rebuildContent(animated: Bool = false) {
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
        let docH = max(scrollView.bounds.height, contentStack.frame.height)
        documentView.frame = CGRect(x: 0, y: 0, width: docW, height: docH)
    }

    // MARK: - Calendar View

    private func buildCalendarView(width: CGFloat, narrow: Bool, wrapNavigation: Bool, columnHeight: CGFloat) -> NSView {
        let root = FlippedView()
        var y: CGFloat = 0

        let titleText = scale == "month"
            ? dateText(visibleMonth, format: "yyyyMMMM")
            : scale == "day"
                ? dateText(selectedDate, format: "yyyyMMMMEEEEd")
                : "\(dateText(startOfWeek(selectedDate), format: "MMMd")) – \(dateText(day(startOfWeek(selectedDate), 6), format: "MMMd"))"
        let titleView = OpticalTextView()
        titleView.configure(title: titleText, size: 20, weight: .semibold, serif: false, language: model.language, color: DotistDesign.ink)
        let titleSize = titleView.intrinsicContentSize

        let navBar = buildCalendarNavBar()
        if wrapNavigation {
            titleView.frame = CGRect(x: 0, y: y, width: min(width, ceil(titleSize.width)), height: ceil(titleSize.height))
            root.addSubview(titleView)
            y += titleView.frame.height + 12
            navBar.frame.origin = CGPoint(x: 0, y: y)
            root.addSubview(navBar)
            y += navBar.frame.height + 18
        } else {
            let rowH = max(36, max(ceil(titleSize.height), navBar.frame.height))
            titleView.frame = CGRect(x: 0, y: y + (rowH - ceil(titleSize.height)) / 2, width: min(width - navBar.frame.width - 8, ceil(titleSize.width)), height: ceil(titleSize.height))
            navBar.frame.origin = CGPoint(x: max(titleView.frame.maxX + 8, width - navBar.frame.width), y: y + (rowH - navBar.frame.height) / 2)
            root.addSubview(titleView)
            root.addSubview(navBar)
            y += rowH + 18
        }

        if scale == "day" || scale == "week" {
            let cols = buildCalendarColumns(width: width, minHeight: columnHeight)
            cols.frame.origin = CGPoint(x: 0, y: y)
            root.addSubview(cols)
            y += cols.frame.height + 18

            let unscheduled = buildUnscheduledSection(width: width)
            unscheduled.frame.origin = CGPoint(x: 0, y: y)
            root.addSubview(unscheduled)
            y += unscheduled.frame.height
        } else if narrow {
            let grid = buildCalendarGrid(width: width)
            grid.frame.origin = CGPoint(x: 0, y: y)
            root.addSubview(grid)
            y += grid.frame.height + 18

            let agenda = buildSelectedAgenda(width: width)
            agenda.frame.origin = CGPoint(x: 0, y: y)
            root.addSubview(agenda)
            y += agenda.frame.height + 18

            let unscheduled = buildUnscheduledSection(width: width)
            unscheduled.frame.origin = CGPoint(x: 0, y: y)
            root.addSubview(unscheduled)
            y += unscheduled.frame.height
        } else {
            let agendaW: CGFloat = 276
            let gridW = max(320, width - agendaW - 20)
            let grid = buildCalendarGrid(width: gridW)
            grid.frame.origin = CGPoint(x: 0, y: y)
            root.addSubview(grid)

            let sidePad: CGFloat = 16
            let innerAgendaW = agendaW - sidePad * 2
            let sideContainer = FlippedView()
            let sideGlass = TransientGlassView()
            sideGlass.cornerRadius = 12
            let sideContent = FlippedView()
            sideGlass.embeddedContentView = sideContent

            let selectedAgenda = buildSelectedAgenda(width: innerAgendaW)
            selectedAgenda.frame.origin = CGPoint(x: sidePad, y: sidePad)
            sideContent.addSubview(selectedAgenda)

            let sideDivider = RuleLineView(horizontal: true, alpha: 0.65)
            sideDivider.frame = CGRect(x: sidePad, y: selectedAgenda.frame.maxY + 12, width: innerAgendaW, height: 0.5)
            sideContent.addSubview(sideDivider)

            let unscheduled = buildUnscheduledSection(width: innerAgendaW)
            unscheduled.frame.origin = CGPoint(x: sidePad, y: sideDivider.frame.maxY + 10)
            sideContent.addSubview(unscheduled)

            let sideH = max(grid.frame.height, unscheduled.frame.maxY + sidePad)
            sideContainer.frame = CGRect(x: gridW + 20, y: y, width: agendaW, height: sideH)
            sideGlass.frame = sideContainer.bounds
            sideContent.frame = sideGlass.bounds
            sideGlass.updateAppearance()
            sideContainer.addSubview(sideGlass)
            root.addSubview(sideContainer)

            y += max(grid.frame.height, sideContainer.frame.height)
        }

        root.frame = CGRect(x: 0, y: 0, width: width, height: y)
        return root
    }

    private func buildCalendarNavBar() -> NSView {
        let bar = FlippedView()
        var x: CGFloat = 0

        let scaleTabs = DotistTabBarView()
        scaleTabs.style = .typographic
        scaleTabs.language = model.language
        scaleTabs.options = [("day", model.text("日")), ("week", model.text("周")), ("month", model.text("月"))]
        scaleTabs.selection = scale
        scaleTabs.onSelect = { [weak self] value in
            guard let self else { return }
            if self.scale == "month" && value != "month" && !self.calendar.isDate(self.selectedDate, equalTo: self.visibleMonth, toGranularity: .month) {
                self.selectedDate = self.startOfMonth(self.visibleMonth)
            }
            self.scale = value
            self.rebuildContent(animated: true)
        }
        let stSize = scaleTabs.intrinsicContentSize
        scaleTabs.frame = CGRect(x: x, y: 1, width: stSize.width, height: 28)
        bar.addSubview(scaleTabs)
        x += stSize.width + 14

        let divider = RuleLineView(horizontal: false, alpha: 0.55)
        divider.frame = CGRect(x: x, y: 8, width: 0.5, height: 14)
        bar.addSubview(divider)
        x += 12

        let prev = makeNavIconButton(symbol: "chevron.left", label: model.text("上一段")) { [weak self] in self?.movePeriod(-1) }
        prev.frame = CGRect(x: x, y: 3, width: 24, height: 24)
        bar.addSubview(prev)
        x += 26

        let today = makeActionTextButton(title: model.text("今天")) { [weak self] in self?.choose(Date()) }
        today.frame = CGRect(x: x, y: 3, width: today.frame.width, height: 24)
        bar.addSubview(today)
        x += today.frame.width + 2

        let next = makeNavIconButton(symbol: "chevron.right", label: model.text("下一段")) { [weak self] in self?.movePeriod(1) }
        next.frame = CGRect(x: x, y: 3, width: 24, height: 24)
        bar.addSubview(next)
        x += 24

        bar.frame = CGRect(x: 0, y: 0, width: x, height: 30)
        return bar
    }

    private func buildCalendarColumns(width: CGFloat, minHeight: CGFloat) -> NSView {
        let dates = scale == "day" ? [selectedDate] : (0..<7).map { day(startOfWeek(selectedDate), $0) }
        let colW = width / CGFloat(dates.count)
        let row = FlippedView()
        var maxH = minHeight

        var colViews: [CalendarDropZoneView] = []
        for (i, date) in dates.enumerated() {
            let col = buildCalendarColumn(date, width: colW, minHeight: minHeight, isDayScale: scale == "day")
            col.frame.origin = CGPoint(x: CGFloat(i) * colW, y: 0)
            row.addSubview(col)
            colViews.append(col)
            maxH = max(maxH, col.frame.height)
        }
        for col in colViews {
            col.frame.size.height = maxH
        }
        row.frame = CGRect(x: 0, y: 0, width: width, height: maxH)
        return row
    }

    private func buildCalendarColumn(_ date: Date, width: CGFloat, minHeight: CGFloat, isDayScale: Bool) -> CalendarDropZoneView {
        let dateKey = date.dotistDay
        let items = model.ordered(model.tasks.filter { $0.dueDate == dateKey })
        let isSelected = dateKey == selectedDate.dotistDay
        let isToday = dateKey == Date().dotistDay
        let padX: CGFloat = isDayScale ? 12 : 6
        let innerW = max(40, width - padX * 2)

        let col = CalendarDropZoneView(model: model, dateKey: dateKey, showTrailingRule: true, showTopRule: false)
        col.onTap = { [weak self] in
            self?.keyboardDate = dateKey
            self?.choose(date)
        }
        col.onMoveDate = { [weak self] delta in
            self?.moveDate(date, deltaDays: delta)
        }
        col.setAccessibilityLabel(dateText(date, format: "yyyyMMMMEEEEd"))
        col.setAccessibilityValue(isSelected ? model.text("已选择") : isToday ? model.text("今天") : "")

        var y: CGFloat = 8
        let weekdayLabel = makeLabel(dateText(date, format: "EEE"), size: 12, color: DotistDesign.muted)
        weekdayLabel.alignment = .center
        weekdayLabel.frame = CGRect(x: padX, y: y, width: innerW, height: 16)
        col.addSubview(weekdayLabel)
        y += 20

        let dayButton = DotistPlainButton()
        dayButton.onAction = { [weak self] in
            self?.keyboardDate = dateKey
            self?.choose(date)
        }
        dayButton.setAccessibilitySelected(isSelected)
        let dayLabel = makeLabel("\(calendar.component(.day, from: date))", size: 20, weight: isToday || isSelected ? .semibold : .regular, color: isToday ? DotistDesign.accent : DotistDesign.ink)
        dayLabel.alignment = .center
        dayLabel.frame = CGRect(x: 0, y: 0, width: innerW, height: 30)
        dayButton.addSubview(dayLabel)
        dayButton.frame = CGRect(x: padX, y: y, width: innerW, height: 30)
        col.addSubview(dayButton)
        y += 42

        for (idx, task) in items.enumerated() {
            let card = makeTaskCard(
                task: task,
                previous: idx > 0 ? items[idx - 1].id : nil,
                next: idx + 1 < items.count ? items[idx + 1].id : nil,
                scope: "date",
                width: innerW,
                calendarColumn: true
            )
            card.frame.origin = CGPoint(x: padX, y: y)
            col.addSubview(card)
            y += card.frame.height + 10
        }

        if items.isEmpty && isDayScale {
            let empty = makeLabel(model.text("当天没有任务"), size: 12, color: DotistDesign.muted)
            empty.alignment = .center
            let remaining = max(56, minHeight - y - 12)
            empty.frame = CGRect(x: padX, y: y + (remaining - 18) / 2, width: innerW, height: 18)
            col.addSubview(empty)
            y += remaining
        }

        col.frame = CGRect(x: 0, y: 0, width: width, height: max(minHeight, y + 12))
        return col
    }

    private func buildCalendarGrid(width: CGFloat) -> NSView {
        let month = startOfMonth(visibleMonth)
        let start = day(month, -((calendar.component(.weekday, from: month) - calendar.firstWeekday + 7) % 7))
        let colW = width / 7
        let cellH: CGFloat = 90
        let grid = FlippedView()

        for i in 0..<7 {
            let hdr = makeLabel(dateText(day(start, i), format: "EEE"), size: 12, color: DotistDesign.muted)
            hdr.alignment = .center
            hdr.frame = CGRect(x: CGFloat(i) * colW, y: 0, width: colW, height: 18)
            grid.addSubview(hdr)
        }

        let headerH: CGFloat = 30
        var tasksByDate: [String: [DotistTask]] = [:]
        for task in model.tasks {
            if let due = task.dueDate {
                tasksByDate[due, default: []].append(task)
            }
        }
        let todayKey = Date().dotistDay
        let selectedKey = selectedDate.dotistDay
        for week in 0..<6 {
            for weekday in 0..<7 {
                let date = day(start, week * 7 + weekday)
                let dateKey = date.dotistDay
                let dayTasks = tasksByDate[dateKey] ?? []
                let cell = buildCalendarCell(
                    date,
                    dateKey: dateKey,
                    dayTasks: dayTasks,
                    todayKey: todayKey,
                    selectedKey: selectedKey,
                    width: colW,
                    height: cellH
                )
                cell.frame = CGRect(x: CGFloat(weekday) * colW, y: headerH + CGFloat(week) * cellH, width: colW, height: cellH)
                grid.addSubview(cell)
            }
        }

        grid.frame = CGRect(x: 0, y: 0, width: width, height: headerH + 6 * cellH)
        return grid
    }

    private func buildCalendarCell(
        _ date: Date,
        dateKey: String,
        dayTasks: [DotistTask],
        todayKey: String,
        selectedKey: String,
        width: CGFloat,
        height: CGFloat
    ) -> CalendarDropZoneView {
        let items = dayTasks.isEmpty ? [] : model.ordered(dayTasks)
        let isToday = dateKey == todayKey
        let isSelected = dateKey == selectedKey
        let inMonth = calendar.isDate(date, equalTo: visibleMonth, toGranularity: .month)

        let cell = CalendarDropZoneView(model: model, dateKey: dateKey, showTrailingRule: false, showTopRule: true, isSelected: isSelected)
        cell.onTap = { [weak self] in
            self?.keyboardDate = dateKey
            self?.choose(date)
        }
        cell.onMoveDate = { [weak self] delta in
            self?.moveDate(date, deltaDays: delta)
        }
        cell.setAccessibilityLabel(dateText(date, format: "yyyyMMMMEEEEd"))
        cell.setAccessibilityValue(isSelected ? model.text("已选择") : isToday ? model.text("今天") : "")

        let dayBtn = DotistPlainButton()
        dayBtn.pressedCornerRadius = 12
        dayBtn.pressScale = 0.92
        dayBtn.onAction = { [weak self] in
            self?.keyboardDate = dateKey
            self?.choose(date)
        }
        dayBtn.setAccessibilitySelected(isSelected)
        dayBtn.layer?.cornerRadius = 12
        if isToday {
            dayBtn.layer?.backgroundColor = DotistDesign.resolve(DotistDesign.accent, in: effectiveAppearance)
        } else if isSelected {
            dayBtn.layer?.backgroundColor = DotistDesign.resolve(DotistDesign.accent, opacity: 0.16, in: effectiveAppearance)
        } else {
            dayBtn.hoverBackground = DotistDesign.ink.withAlphaComponent(0.06)
        }
        let dayColor: NSColor = isToday ? .white : isSelected ? DotistDesign.accent : inMonth ? DotistDesign.ink : DotistDesign.faint
        let dayLbl = OpticalTextView(
            title: "\(calendar.component(.day, from: date))",
            size: 12,
            weight: (isToday || isSelected) ? .semibold : .regular,
            language: model.language,
            color: dayColor
        )
        dayLbl.alignment = .center
        dayLbl.frame = CGRect(x: 0, y: 0, width: 24, height: 24)
        dayBtn.addSubview(dayLbl)
        dayBtn.frame = CGRect(x: 6, y: 5, width: 24, height: 24)
        cell.addSubview(dayBtn)

        var y: CGFloat = 32
        let innerW = max(20, width - 8)
        for task in items.prefix(2) {
            let row = FlippedView(frame: CGRect(x: 4, y: y, width: innerW, height: 16))
            var rx: CGFloat = 0
            let rowColor: NSColor = isSelected ? DotistDesign.accent : (task.completed ? DotistDesign.faint : DotistDesign.ink)
            if task.completed {
                let sym = OpticalSymbolView()
                sym.configure(name: "checkmark", size: 9, weight: .regular, color: rowColor)
                sym.frame = CGRect(x: rx, y: 2, width: 11, height: 12)
                row.addSubview(sym)
                rx += 14
            } else if task.dueDate.map({ $0 < todayKey }) == true {
                let sym = OpticalSymbolView()
                sym.configure(name: "exclamationmark.triangle", size: 9, weight: .regular, color: rowColor)
                sym.frame = CGRect(x: rx, y: 2, width: 11, height: 12)
                row.addSubview(sym)
                rx += 14
            }
            let titleLbl = makeLabel(task.title, size: 11, color: rowColor)
            titleLbl.lineBreakMode = .byTruncatingTail
            titleLbl.frame = CGRect(x: rx, y: 0, width: max(10, innerW - rx), height: 16)
            row.addSubview(titleLbl)

            let drag = TaskDragSourceView(id: task.id, title: task.title, font: DotistDesign.nativeFont(11, language: model.language))
            drag.frame = row.bounds
            drag.click = { [weak self] in
                self?.keyboardDate = dateKey
                self?.choose(date)
            }
            let dragModel = model
            let dragTaskID = task.id
            drag.begin = { [weak dragModel] in dragModel?.beginDrag(dragTaskID, scope: "calendar") }
            drag.finish = { [weak dragModel] in dragModel?.endDrag() }
            drag.setAccessibilityElement(false)
            row.addSubview(drag)

            cell.addSubview(row)
            y += 18
        }

        if items.count > 2 {
            let moreText = model.text("另有 {n} 件").replacingOccurrences(of: "{n}", with: "\(items.count - 2)")
            let moreLbl = makeLabel(moreText, size: 11, color: DotistDesign.muted)
            moreLbl.frame = CGRect(x: 4, y: y, width: innerW, height: 15)
            cell.addSubview(moreLbl)
        }

        return cell
    }

    private func buildSelectedAgenda(width: CGFloat) -> NSView {
        let box = FlippedView()
        var y: CGFloat = 0
        if scale != "day" {
            let hdr = makeLabel(dateText(selectedDate, format: "yyyyMMMMEEEEd"), size: 16, weight: .medium, color: DotistDesign.ink)
            hdr.frame = CGRect(x: 0, y: y, width: width, height: ceil(hdr.intrinsicContentSize.height))
            box.addSubview(hdr)
            y += hdr.frame.height + 12
        }
        let current = model.ordered(model.tasks.filter { $0.dueDate == selectedDate.dotistDay })
        for (idx, task) in current.enumerated() {
            let card = makeTaskCard(
                task: task,
                previous: idx > 0 ? current[idx - 1].id : nil,
                next: idx + 1 < current.count ? current[idx + 1].id : nil,
                scope: "date",
                width: width
            )
            card.frame.origin = CGPoint(x: 0, y: y)
            box.addSubview(card)
            y += card.frame.height + 12
        }
        if current.isEmpty {
            let empty = makeLabel(model.text("当天没有任务"), size: 12, color: DotistDesign.muted)
            empty.alignment = .center
            let bandH: CGFloat = 56
            empty.frame = CGRect(x: 0, y: y + (bandH - 18) / 2, width: width, height: 18)
            box.addSubview(empty)
            y += bandH
        }
        box.frame = CGRect(x: 0, y: 0, width: width, height: y)
        return box
    }

    private func buildUnscheduledSection(width: CGFloat) -> NSView {
        let box = FlippedView()
        let undated = model.ordered(model.tasks.filter { $0.dueDate == nil })
        var y: CGFloat = 0

        let toggleBtn = DotistPlainButton()
        toggleBtn.onAction = { [weak self] in
            guard let self else { return }
            self.showUnscheduled.toggle()
            self.rebuildContent(animated: true)
        }
        let chevron = OpticalSymbolView()
        chevron.configure(name: showUnscheduled ? "chevron.down" : "chevron.right", size: 9, weight: .semibold, color: DotistDesign.ink)
        chevron.frame = CGRect(x: 0, y: 8, width: 12, height: 14)
        toggleBtn.addSubview(chevron)

        let title = OpticalTextView()
        title.configure(title: "\(model.text("未排期")) \(undated.count)", size: 13, weight: .medium, serif: false, language: model.language, color: DotistDesign.ink)
        let titleSize = title.intrinsicContentSize
        title.frame = CGRect(x: 20, y: (30 - ceil(titleSize.height)) / 2, width: ceil(titleSize.width), height: ceil(titleSize.height))
        toggleBtn.addSubview(title)
        toggleBtn.frame = CGRect(x: 0, y: y, width: width, height: 30)
        box.addSubview(toggleBtn)
        y += 30

        if showUnscheduled {
            y += 10
            for (idx, task) in undated.enumerated() {
                let card = makeTaskCard(
                    task: task,
                    previous: idx > 0 ? undated[idx - 1].id : nil,
                    next: idx + 1 < undated.count ? undated[idx + 1].id : nil,
                    scope: "date",
                    width: width
                )
                card.frame.origin = CGPoint(x: 0, y: y)
                box.addSubview(card)
                y += card.frame.height + 12
            }
            if undated.isEmpty {
                let empty = makeLabel(model.text("所有任务均已排期"), size: 12, color: DotistDesign.muted)
                empty.alignment = .center
                let bandH: CGFloat = 44
                empty.frame = CGRect(x: 0, y: y + (bandH - 18) / 2, width: width, height: 18)
                box.addSubview(empty)
                y += bandH
            }
        }
        box.frame = CGRect(x: 0, y: 0, width: width, height: y)
        return box
    }

    // MARK: - Board View

    private func buildBoardView(width: CGFloat, narrow: Bool) -> NSView {
        let root = FlippedView()
        var y: CGFloat = 0

        let hint = makeLabel(model.text("拖动任务更改状态；也可在「调整任务」中更改状态或上下排序。"), size: 12, color: DotistDesign.muted)
        hint.frame = CGRect(x: 0, y: y, width: width, height: ceil(hint.intrinsicContentSize.height))
        root.addSubview(hint)
        y += hint.frame.height + 20

        let spacing: CGFloat = narrow ? 12 : 20
        let colW = (width - spacing * 2) / 3
        let specs: [(TaskStatus, String, String)] = [
            (.todo, "待办", "square"),
            (.doing, "进行中", "rectangle.fill"),
            (.done, "完成", "checkmark"),
        ]

        var maxH: CGFloat = 400
        var columns: [BoardDropColumnView] = []
        for (i, spec) in specs.enumerated() {
            let col = buildBoardColumn(status: spec.0, label: spec.1, symbol: spec.2, width: colW)
            col.frame.origin = CGPoint(x: CGFloat(i) * (colW + spacing), y: y)
            root.addSubview(col)
            columns.append(col)
            maxH = max(maxH, col.frame.height)
        }
        for col in columns {
            col.frame.size.height = maxH
        }

        root.frame = CGRect(x: 0, y: 0, width: width, height: y + maxH)
        return root
    }

    private func buildBoardColumn(status: TaskStatus, label: String, symbol: String, width: CGFloat) -> BoardDropColumnView {
        let values = model.ordered(model.tasks.filter { $0.parentId == nil && $0.status == status })
        let col = BoardDropColumnView(model: model, status: status)
        let pad: CGFloat = 12
        let innerW = max(120, width - pad * 2)

        let laneGlass = TransientGlassView()
        laneGlass.cornerRadius = 12
        laneGlass.autoresizingMask = [.width, .height]
        col.addSubview(laneGlass)

        let sym = OpticalSymbolView()
        sym.configure(name: symbol, size: 11, weight: .regular, color: status == .doing ? DotistDesign.accent : DotistDesign.muted)
        sym.frame = CGRect(x: pad, y: pad + 5, width: 14, height: 16)
        col.addSubview(sym)

        let title = OpticalTextView()
        title.configure(title: model.text(label), size: 15, weight: .semibold, serif: false, language: model.language, color: DotistDesign.ink)
        let titleSize = title.intrinsicContentSize
        title.frame = CGRect(x: pad + 20, y: pad, width: ceil(titleSize.width), height: ceil(titleSize.height))
        col.addSubview(title)

        let count = OpticalTextView()
        count.configure(title: "\(values.count)", size: 12, weight: .medium, serif: false, language: model.language, color: DotistDesign.muted)
        let countSize = count.intrinsicContentSize
        count.frame = CGRect(x: width - pad - ceil(countSize.width), y: pad + 4, width: ceil(countSize.width), height: ceil(countSize.height))
        col.addSubview(count)

        let headerH = pad + max(24, ceil(titleSize.height)) + 10
        let rule = RuleLineView(horizontal: true, alpha: 0.65)
        rule.frame = CGRect(x: pad, y: headerH - 0.5, width: innerW, height: 0.5)
        col.addSubview(rule)

        var y = headerH + 10
        if values.isEmpty {
            let empty = makeLabel(model.text("暂无任务"), size: 12, color: DotistDesign.muted)
            empty.alignment = .center
            let bandH: CGFloat = 64
            empty.frame = CGRect(x: pad, y: y + (bandH - 18) / 2, width: innerW, height: 18)
            col.addSubview(empty)
            y += bandH
        }
        for (idx, task) in values.enumerated() {
            let card = makeTaskCard(
                task: task,
                previous: idx > 0 ? values[idx - 1].id : nil,
                next: idx + 1 < values.count ? values[idx + 1].id : nil,
                scope: "board",
                width: innerW
            )
            card.frame.origin = CGPoint(x: pad, y: y)
            col.addSubview(card)
            y += card.frame.height + 8
        }

        col.frame = CGRect(x: 0, y: 0, width: width, height: max(400, y + pad))
        laneGlass.frame = col.bounds
        laneGlass.updateAppearance()
        return col
    }

    // MARK: - Gantt View

    private func buildGanttView(width: CGFloat, narrow: Bool) -> NSView {
        let roots = model.ordered(model.tasks.filter { $0.parentId == nil })
        let scheduled = roots.filter { $0.startDate != nil || $0.dueDate != nil }
        let undated = roots.filter { $0.startDate == nil && $0.dueDate == nil }
        let contentW = max(600, width)

        let root = FlippedView()
        var y: CGFloat = 0

        let titleView = OpticalTextView()
        titleView.configure(
            title: "\(ganttStart.dotistDay) – \(day(ganttStart, ganttCount - 1).dotistDay)",
            size: 20,
            weight: .semibold,
            serif: false,
            language: model.language,
            color: DotistDesign.ink
        )
        let titleSize = titleView.intrinsicContentSize

        let navBar = buildGanttNavBar()
        if narrow {
            titleView.frame = CGRect(x: 0, y: y, width: min(contentW, ceil(titleSize.width)), height: ceil(titleSize.height))
            root.addSubview(titleView)
            y += titleView.frame.height + 12
            navBar.frame.origin = CGPoint(x: 0, y: y)
            root.addSubview(navBar)
            y += navBar.frame.height + 20
        } else {
            let rowH = max(32, max(ceil(titleSize.height), navBar.frame.height))
            titleView.frame = CGRect(x: 0, y: y + (rowH - ceil(titleSize.height)) / 2, width: ceil(titleSize.width), height: ceil(titleSize.height))
            navBar.frame.origin = CGPoint(x: max(titleView.frame.maxX + 8, contentW - navBar.frame.width), y: y + (rowH - navBar.frame.height) / 2)
            root.addSubview(titleView)
            root.addSubview(navBar)
            y += rowH + 20
        }

        let sortLabel = OpticalTextView()
        sortLabel.configure(title: model.text("排序方式"), size: 12, weight: .regular, serif: false, language: model.language, color: DotistDesign.muted)
        let sortLblSize = sortLabel.intrinsicContentSize
        sortLabel.frame = CGRect(x: 0, y: y + (28 - ceil(sortLblSize.height)) / 2, width: ceil(sortLblSize.width), height: ceil(sortLblSize.height))
        root.addSubview(sortLabel)

        let sortTabs = DotistTabBarView()
        sortTabs.style = .typographic
        sortTabs.language = model.language
        sortTabs.options = [("manual", model.text("手动排序")), ("grouped", model.text("按分组"))]
        sortTabs.selection = grouped ? "grouped" : "manual"
        sortTabs.onSelect = { [weak self] mode in
            self?.grouped = (mode == "grouped")
            self?.rebuildContent(animated: true)
        }
        let stSize = sortTabs.intrinsicContentSize
        sortTabs.frame = CGRect(x: sortLabel.frame.maxX + 12, y: y, width: stSize.width, height: 28)
        root.addSubview(sortTabs)
        y += 38

        let hint = makeLabel(
            model.text("拖动横条或边缘调整日期；也可在「调整任务」中输入日期。") + " " + model.text("拖动排序；按住 Option 并使用上下方向键调整。"),
            size: 12,
            color: DotistDesign.muted
        )
        hint.frame = CGRect(x: 0, y: y, width: contentW, height: ceil(hint.intrinsicContentSize.height))
        root.addSubview(hint)
        y += hint.frame.height + 16

        // Day ruler
        let labelColW: CGFloat = 220
        let trackW = max(380, contentW - labelColW)
        let dayW = trackW / CGFloat(ganttCount)
        for i in 0..<ganttCount {
            let lbl = makeLabel("\(calendar.component(.day, from: day(ganttStart, i)))", size: 10, color: DotistDesign.muted)
            lbl.alignment = .center
            lbl.frame = CGRect(x: labelColW + CGFloat(i) * dayW, y: y, width: dayW, height: 20)
            root.addSubview(lbl)
        }
        y += 24

        if grouped {
            for group in model.groups {
                let values = scheduled.filter { $0.category == group.id }
                guard !values.isEmpty else { continue }

                let groupRow = SurfaceBoxView(cornerRadius: 0)
                groupRow.frame = CGRect(x: 0, y: y, width: contentW, height: 38)

                let toggleBtn = DotistPlainButton()
                toggleBtn.onAction = { [weak self] in
                    guard let self else { return }
                    if self.collapsedGroups.contains(group.id) { self.collapsedGroups.remove(group.id) }
                    else { self.collapsedGroups.insert(group.id) }
                    self.rebuildContent(animated: true)
                }
                toggleBtn.frame = CGRect(x: 0, y: 0, width: labelColW, height: 38)

                let chev = OpticalSymbolView()
                chev.configure(name: collapsedGroups.contains(group.id) ? "chevron.right" : "chevron.down", size: 9, weight: .semibold, color: DotistDesign.ink)
                chev.frame = CGRect(x: 10, y: 12, width: 12, height: 14)
                toggleBtn.addSubview(chev)

                let gName = OpticalTextView()
                gName.configure(title: model.groupDisplayName(group.id), size: 13, weight: .semibold, serif: true, language: model.language, color: DotistDesign.ink)
                let gnSize = gName.intrinsicContentSize
                gName.frame = CGRect(x: 26, y: (38 - ceil(gnSize.height)) / 2, width: min(155, ceil(gnSize.width)), height: ceil(gnSize.height))
                toggleBtn.addSubview(gName)

                let gCount = OpticalTextView()
                gCount.configure(title: "\(values.count)", size: 12, weight: .regular, serif: false, language: model.language, color: DotistDesign.muted)
                let gcSize = gCount.intrinsicContentSize
                gCount.frame = CGRect(x: labelColW - 10 - ceil(gcSize.width), y: (38 - ceil(gcSize.height)) / 2, width: ceil(gcSize.width), height: ceil(gcSize.height))
                toggleBtn.addSubview(gCount)

                groupRow.addSubview(toggleBtn)

                let groupTrack = GanttGroupTrackView(tasks: values, start: ganttStart, count: ganttCount)
                groupTrack.frame = CGRect(x: labelColW, y: 0, width: trackW, height: 38)
                groupRow.addSubview(groupTrack)

                root.addSubview(groupRow)
                y += 38

                if !collapsedGroups.contains(group.id) {
                    y = appendGanttRows(values, to: root, y: y, contentW: contentW, labelColW: labelColW, trackW: trackW)
                }
            }
        } else {
            y = appendGanttRows(scheduled, to: root, y: y, contentW: contentW, labelColW: labelColW, trackW: trackW)
        }

        if !undated.isEmpty {
            y += 18
            let hdr = makeLabel("\(model.text("未排期")) \(undated.count)", size: 16, weight: .medium, color: DotistDesign.ink)
            hdr.frame = CGRect(x: 0, y: y, width: contentW, height: ceil(hdr.intrinsicContentSize.height))
            root.addSubview(hdr)
            y += hdr.frame.height + 10

            let cardW = min(400, contentW)
            if grouped {
                for group in model.groups {
                    let values = undated.filter { $0.category == group.id }
                    guard !values.isEmpty else { continue }
                    let gLbl = makeLabel(model.groupDisplayName(group.id), size: 12, weight: .semibold, serif: true, color: DotistDesign.ink)
                    gLbl.frame = CGRect(x: 0, y: y + 8, width: cardW, height: 18)
                    root.addSubview(gLbl)
                    y += 30
                    for (idx, task) in values.enumerated() {
                        let card = makeTaskCard(task: task, previous: idx > 0 ? values[idx - 1].id : nil, next: idx + 1 < values.count ? values[idx + 1].id : nil, scope: "unscheduled", width: cardW, grouped: grouped)
                        card.frame.origin = CGPoint(x: 0, y: y)
                        root.addSubview(card)
                        y += card.frame.height + 8
                    }
                }
            } else {
                for (idx, task) in undated.enumerated() {
                    let card = makeTaskCard(task: task, previous: idx > 0 ? undated[idx - 1].id : nil, next: idx + 1 < undated.count ? undated[idx + 1].id : nil, scope: "unscheduled", width: cardW, grouped: grouped)
                    card.frame.origin = CGPoint(x: 0, y: y)
                    root.addSubview(card)
                    y += card.frame.height + 8
                }
            }
        }

        root.frame = CGRect(x: 0, y: 0, width: contentW, height: y)
        return root
    }

    private func buildGanttNavBar() -> NSView {
        let bar = FlippedView()
        var x: CGFloat = 0

        let scaleTabs = DotistTabBarView()
        scaleTabs.style = .typographic
        scaleTabs.language = model.language
        scaleTabs.options = [("week", model.text("周")), ("month", model.text("月"))]
        scaleTabs.selection = ganttScale
        scaleTabs.onSelect = { [weak self] value in
            self?.ganttScale = value
            self?.rebuildContent(animated: true)
        }
        let stSize = scaleTabs.intrinsicContentSize
        scaleTabs.frame = CGRect(x: x, y: 1, width: stSize.width, height: 28)
        bar.addSubview(scaleTabs)
        x += stSize.width + 14

        let divider = RuleLineView(horizontal: false, alpha: 0.55)
        divider.frame = CGRect(x: x, y: 8, width: 0.5, height: 14)
        bar.addSubview(divider)
        x += 12

        let prev = makeNavIconButton(symbol: "chevron.left", label: model.text("上一段")) { [weak self] in
            guard let self else { return }
            self.ganttAnchor = self.ganttScale == "week" ? self.day(self.ganttAnchor, -7) : self.calendar.date(byAdding: .month, value: -1, to: self.ganttAnchor)!
            self.rebuildContent(animated: true)
        }
        prev.frame = CGRect(x: x, y: 3, width: 24, height: 24)
        bar.addSubview(prev)
        x += 26

        let today = makeActionTextButton(title: model.text("今天")) { [weak self] in
            self?.ganttAnchor = Date()
            self?.rebuildContent(animated: true)
        }
        today.frame = CGRect(x: x, y: 3, width: today.frame.width, height: 24)
        bar.addSubview(today)
        x += today.frame.width + 2

        let next = makeNavIconButton(symbol: "chevron.right", label: model.text("下一段")) { [weak self] in
            guard let self else { return }
            self.ganttAnchor = self.ganttScale == "week" ? self.day(self.ganttAnchor, 7) : self.calendar.date(byAdding: .month, value: 1, to: self.ganttAnchor)!
            self.rebuildContent(animated: true)
        }
        next.frame = CGRect(x: x, y: 3, width: 24, height: 24)
        bar.addSubview(next)
        x += 24

        bar.frame = CGRect(x: 0, y: 0, width: x, height: 30)
        return bar
    }

    private func appendGanttRows(_ values: [DotistTask], to root: FlippedView, y startY: CGFloat, contentW: CGFloat, labelColW: CGFloat, trackW: CGFloat) -> CGFloat {
        var y = startY
        for (idx, task) in values.enumerated() {
            let prevID = idx > 0 ? values[idx - 1].id : nil
            let nextID = idx + 1 < values.count ? values[idx + 1].id : nil

            let labelBox = ViewReorderDropZoneView(model: model, task: task, scope: "scheduled", grouped: grouped)
            var ly: CGFloat = 8
            let titleW = labelColW - 16 - 26
            let titleLbl = makeWrappingLabel(task.title, size: 14, weight: .semibold, color: DotistDesign.ink, maxWidth: titleW, maxLines: 3)
            let titleH = max(20, ceil(titleLbl.frame.height))
            titleLbl.frame = CGRect(x: 8, y: ly, width: titleW, height: titleH)
            labelBox.addSubview(titleLbl)

            let drag = TaskDragSourceView(id: task.id, title: task.title, font: DotistDesign.nativeFont(14, weight: .semibold, language: model.language))
            drag.frame = titleLbl.frame
            let dragModel = model
            let dragTaskID = task.id
            drag.begin = { [weak dragModel] in dragModel?.beginDrag(dragTaskID, scope: "scheduled") }
            drag.finish = { [weak dragModel] in dragModel?.endDrag() }
            drag.setAccessibilityElement(false)
            labelBox.addSubview(drag)

            let compactBtn = makeTaskCard(task: task, previous: prevID, next: nextID, scope: "scheduled", width: 22, compact: true, grouped: grouped)
            compactBtn.frame = CGRect(x: labelColW - 8 - 22, y: ly, width: 22, height: 22)
            labelBox.addSubview(compactBtn)
            ly += titleH + 4

            let children = model.children(of: task)
            if !children.isEmpty {
                let text = model.text("子任务 {done}/{total}")
                    .replacingOccurrences(of: "{done}", with: "\(children.filter(\.completed).count)")
                    .replacingOccurrences(of: "{total}", with: "\(children.count)")
                let childLbl = makeLabel(text, size: 12, color: DotistDesign.ink)
                childLbl.frame = CGRect(x: 8, y: ly, width: labelColW - 16, height: 16)
                labelBox.addSubview(childLbl)
                ly += 20
            }

            if task.dueDate.map({ $0 < Date().dotistDay }) == true && !task.completed {
                let sym = OpticalSymbolView()
                sym.configure(name: "exclamationmark.triangle", size: 10, weight: .regular, color: DotistDesign.danger)
                sym.frame = CGRect(x: 8, y: ly + 2, width: 12, height: 12)
                labelBox.addSubview(sym)

                let overdueLbl = makeLabel(model.text("已逾期"), size: 12, color: DotistDesign.danger)
                overdueLbl.frame = CGRect(x: 23, y: ly, width: labelColW - 31, height: 16)
                labelBox.addSubview(overdueLbl)
                ly += 20
            }

            let rowH = max(56, ly + 8)
            let rowView = FlippedView(frame: CGRect(x: 0, y: y, width: contentW, height: rowH))
            labelBox.frame = CGRect(x: 0, y: 0, width: labelColW, height: rowH)
            rowView.addSubview(labelBox)

            let track = GanttTrackView(model: model, task: task, start: ganttStart, count: ganttCount)
            track.frame = CGRect(x: labelColW, y: 0, width: trackW, height: rowH)
            rowView.addSubview(track)

            let rule = RuleLineView(horizontal: true, alpha: 1.0)
            rule.frame = CGRect(x: 0, y: rowH - 1, width: contentW, height: 1)
            rowView.addSubview(rule)

            root.addSubview(rowView)
            y += rowH
        }
        return y
    }

    // MARK: - Helpers

    private func makeTaskCard(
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
        popover.animates = !LayoutMotionInputs.shouldReduceMotion(false)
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

    private func makeNavIconButton(symbol: String, label: String, action: @escaping () -> Void) -> DotistPlainButton {
        let btn = DotistPlainButton()
        btn.frame = CGRect(x: 0, y: 0, width: 24, height: 24)
        btn.pressedCornerRadius = 12
        btn.pressScale = 0.91
        btn.hoverBackground = DotistDesign.ink.withAlphaComponent(0.06)
        btn.pressedBackground = DotistDesign.ink.withAlphaComponent(0.12)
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

    private func makeActionTextButton(title: String, action: @escaping () -> Void) -> DotistPlainButton {
        let btn = DotistPlainButton()
        btn.pressedCornerRadius = 12
        btn.pressScale = 0.95
        btn.hoverBackground = DotistDesign.ink.withAlphaComponent(0.055)
        btn.pressedBackground = DotistDesign.ink.withAlphaComponent(0.11)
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

    private func makeLabel(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, serif: Bool = false, color: NSColor) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.font = DotistDesign.font(size, weight: weight, serif: serif, language: model.language)
        lbl.textColor = color
        lbl.lineBreakMode = .byTruncatingTail
        lbl.maximumNumberOfLines = 1
        return lbl
    }

    private func makeWrappingLabel(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor, maxWidth: CGFloat, maxLines: Int) -> NSTextField {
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

// MARK: - Drop Zones & Helper Views

private final class RuleLineView: NSView {
    private let horizontal: Bool
    private let lineAlpha: CGFloat

    init(horizontal: Bool, alpha: CGFloat) {
        self.horizontal = horizontal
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

private final class SurfaceBoxView: FlippedView {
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

@MainActor
private final class CalendarDropZoneView: FlippedView {
    private let model: AppModel
    private let dateKey: String
    private let showTrailingRule: Bool
    private let showTopRule: Bool
    private let isSelected: Bool
    private let ruleLayer = CALayer()
    private let highlightLayer = CALayer()
    private var tracking: NSTrackingArea?
    private var hovered = false

    var onTap: (() -> Void)?
    var onMoveDate: ((Int) -> Void)?

    init(model: AppModel, dateKey: String, showTrailingRule: Bool, showTopRule: Bool, isSelected: Bool = false) {
        self.model = model
        self.dateKey = dateKey
        self.showTrailingRule = showTrailingRule
        self.showTopRule = showTopRule
        self.isSelected = isSelected
        super.init(frame: .zero)
        wantsLayer = true
        highlightLayer.cornerRadius = 8
        highlightLayer.cornerCurve = .continuous
        layer?.addSublayer(highlightLayer)
        if showTrailingRule || showTopRule {
            layer?.addSublayer(ruleLayer)
        }
        registerForDraggedTypes([.string])
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        updateHighlight(animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        updateHighlight(animated: true)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        onTap?()
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: onMoveDate?(-1)
        case 124: onMoveDate?(1)
        case 126: onMoveDate?(-7)
        case 125: onMoveDate?(7)
        default: super.keyDown(with: event)
        }
    }

    override func layout() {
        super.layout()
        updateRule()
        updateHighlight(animated: false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateRule()
        updateHighlight(animated: false)
    }

    private func updateHighlight(animated: Bool) {
        let color: CGColor
        if isSelected {
            color = DotistDesign.resolve(DotistDesign.accent, opacity: hovered ? 0.11 : 0.075, in: effectiveAppearance)
        } else if hovered {
            color = DotistDesign.resolve(DotistDesign.rule, opacity: 0.45, in: effectiveAppearance)
        } else {
            color = NSColor.clear.cgColor
        }
        let targetFrame = bounds.insetBy(dx: 2, dy: 2)
        if animated && !DotistMotion.shouldReduceMotion {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.14)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            highlightLayer.frame = targetFrame
            highlightLayer.backgroundColor = color
            CATransaction.commit()
        } else {
            DotistMotion.disableActions {
                highlightLayer.frame = targetFrame
                highlightLayer.backgroundColor = color
            }
        }
    }

    private func updateRule() {
        DotistMotion.disableActions {
            if showTrailingRule {
                ruleLayer.frame = CGRect(x: bounds.width - 0.5, y: 0, width: 0.5, height: bounds.height)
                ruleLayer.backgroundColor = DotistDesign.resolve(DotistDesign.rule, opacity: 0.55, in: effectiveAppearance)
            } else if showTopRule {
                ruleLayer.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 0.5)
                ruleLayer.backgroundColor = DotistDesign.resolve(
                    isSelected ? DotistDesign.accent : DotistDesign.rule,
                    opacity: isSelected ? 0.55 : 0.75,
                    in: effectiveAppearance
                )
            }
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        model.dragId != nil ? .move : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let id = model.dragId, let task = model.tasks.first(where: { $0.id == id }) else { return false }
        let targetDateKey = dateKey
        model.endDrag()
        if task.dueDate == targetDateKey { return true }
        model.change { _ = try $0.setDueDate(id, date: targetDateKey) }
        return true
    }
}

@MainActor
private final class BoardDropColumnView: FlippedView {
    private let model: AppModel
    private let status: TaskStatus

    init(model: AppModel, status: TaskStatus) {
        self.model = model
        self.status = status
        super.init(frame: .zero)
        registerForDraggedTypes([.string])
    }

    required init?(coder: NSCoder) { nil }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        model.dragId != nil ? .move : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let id = model.dragId, let task = model.tasks.first(where: { $0.id == id }) else { return false }
        let targetStatus = status
        model.endDrag()
        if task.status == targetStatus { return true }
        model.change { _ = try $0.patchTask(id: id, status: targetStatus) }
        return true
    }
}

@MainActor
private class ViewReorderDropZoneView: FlippedView {
    let model: AppModel
    let task: DotistTask
    let scope: String
    let grouped: Bool

    private let indicatorLayer = CALayer()
    private var showingIndicator = false
    private var indicatorAfter = false

    init(model: AppModel, task: DotistTask, scope: String, grouped: Bool) {
        self.model = model
        self.task = task
        self.scope = scope
        self.grouped = grouped
        super.init(frame: .zero)
        wantsLayer = true
        indicatorLayer.isHidden = true
        layer?.addSublayer(indicatorLayer)
        registerForDraggedTypes([.string])
    }

    required init?(coder: NSCoder) { nil }

    private var reorderAllowed: Bool {
        guard let source = model.tasks.first(where: { $0.id == model.dragId }), source.id != task.id else { return false }
        if scope == "board" { return source.status == task.status }
        if scope == "date" { return source.dueDate == task.dueDate }
        guard source.parentId == nil && task.parentId == nil else { return false }
        if grouped && source.category != task.category { return false }
        return scope == "scheduled"
            ? (source.startDate != nil || source.dueDate != nil)
            : (source.startDate == nil && source.dueDate == nil)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard reorderAllowed else { return [] }
        updateIndicator(sender)
        return .move
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard reorderAllowed else { hideIndicator(); return [] }
        updateIndicator(sender)
        return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        hideIndicator()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard reorderAllowed, let id = model.dragId else { hideIndicator(); return false }
        let local = convert(sender.draggingLocation, from: nil)
        let after = local.y >= bounds.height / 2
        hideIndicator()
        model.endDrag()
        model.reorder(id, relativeTo: task.id, after: after, allTasks: true)
        return true
    }

    private func updateIndicator(_ sender: NSDraggingInfo) {
        let local = convert(sender.draggingLocation, from: nil)
        indicatorAfter = local.y >= bounds.height / 2
        showingIndicator = true
        layoutIndicator()
    }

    private func hideIndicator() {
        showingIndicator = false
        DotistMotion.disableActions { indicatorLayer.isHidden = true }
    }

    override func layout() {
        super.layout()
        layoutIndicator()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layoutIndicator()
    }

    private func layoutIndicator() {
        DotistMotion.disableActions {
            indicatorLayer.isHidden = !showingIndicator
            indicatorLayer.backgroundColor = DotistDesign.resolve(DotistDesign.accent, in: effectiveAppearance)
            let y: CGFloat = indicatorAfter ? max(0, bounds.height - 2) : 0
            indicatorLayer.frame = CGRect(x: 4, y: y, width: max(0, bounds.width - 8), height: 2)
        }
    }
}

// MARK: - ViewTaskCardView

@MainActor
private final class ViewTaskCardView: ViewReorderDropZoneView {
    private let previousID: String?
    private let nextID: String?
    private let compact: Bool
    private let calendarColumn: Bool
    private let adjustmentButton = DotistPlainButton()
    private let adjustmentSymbol = OpticalSymbolView()
    private var tracking: NSTrackingArea?
    private var hovered = false

    var onPresentAdjustments: ((NSView, DotistTask, String?, String?) -> Void)?

    init(
        model: AppModel,
        task: DotistTask,
        previous: String?,
        next: String?,
        scope: String,
        width: CGFloat,
        compact: Bool = false,
        calendarColumn: Bool = false,
        grouped: Bool = false
    ) {
        self.previousID = previous
        self.nextID = next
        self.compact = compact
        self.calendarColumn = calendarColumn
        super.init(model: model, task: task, scope: scope, grouped: grouped)

        buildLayout(width: width)
        updateSurface()
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        updateSurface(animated: true)
        updateAdjustmentTint()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        updateSurface(animated: true)
        updateAdjustmentTint()
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.option) {
            if event.keyCode == 126, let previousID {
                model.reorder(task.id, relativeTo: previousID, after: false, allTasks: true)
                return
            }
            if event.keyCode == 125, let nextID {
                model.reorder(task.id, relativeTo: nextID, after: true, allTasks: true)
                return
            }
        }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let adjust = NSMenuItem(title: model.text("调整任务"), action: #selector(openAdjustments), keyEquivalent: "")
        adjust.target = self
        menu.addItem(adjust)

        let up = NSMenuItem(title: model.text("上移"), action: #selector(reorderMoveUp), keyEquivalent: "")
        up.target = self
        up.isEnabled = previousID != nil
        menu.addItem(up)

        let down = NSMenuItem(title: model.text("下移"), action: #selector(reorderMoveDown), keyEquivalent: "")
        down.target = self
        down.isEnabled = nextID != nil
        menu.addItem(down)
        return menu
    }

    @objc private func openAdjustments() {
        onPresentAdjustments?(adjustmentButton, task, previousID, nextID)
    }

    @objc private func reorderMoveUp() {
        if let previousID { model.reorder(task.id, relativeTo: previousID, after: false, allTasks: true) }
    }

    @objc private func reorderMoveDown() {
        if let nextID { model.reorder(task.id, relativeTo: nextID, after: true, allTasks: true) }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSurface()
        updateAdjustmentTint()
    }

    private func updateSurface(animated: Bool = false) {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let bgColor: CGColor
        let borderColor: CGColor
        let borderWidth: CGFloat
        if compact {
            bgColor = NSColor.clear.cgColor
            borderColor = NSColor.clear.cgColor
            borderWidth = 0
        } else if calendarColumn {
            bgColor = DotistDesign.resolve(DotistDesign.muted, opacity: hovered ? 0.13 : 0.08, in: effectiveAppearance)
            borderColor = NSColor.white.withAlphaComponent(isDark ? (hovered ? 0.14 : 0.08) : (hovered ? 0.55 : 0.35)).cgColor
            borderWidth = 0.5
        } else {
            bgColor = DotistDesign.resolve(DotistDesign.surface, opacity: hovered ? 1.0 : 0.88, in: effectiveAppearance)
            borderColor = NSColor.white.withAlphaComponent(isDark ? (hovered ? 0.18 : 0.10) : (hovered ? 0.65 : 0.42)).cgColor
            borderWidth = 0.5
        }
        let apply = {
            self.layer?.cornerRadius = self.calendarColumn ? 6 : 8
            self.layer?.cornerCurve = .continuous
            self.layer?.backgroundColor = bgColor
            self.layer?.borderWidth = borderWidth
            self.layer?.borderColor = borderColor
        }
        if animated && !DotistMotion.shouldReduceMotion {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.14)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            apply()
            CATransaction.commit()
        } else {
            DotistMotion.disableActions(apply)
        }
    }

    private func updateAdjustmentTint() {
        adjustmentSymbol.configure(name: "ellipsis", size: 12, weight: .medium, color: hovered ? DotistDesign.ink : DotistDesign.faint)
    }

    private func buildLayout(width: CGFloat) {
        adjustmentButton.onAction = { [weak self] in self?.openAdjustments() }
        adjustmentButton.toolTip = model.text("调整任务")
        adjustmentButton.setAccessibilityLabel(model.text("调整任务") + " " + task.title)
        adjustmentSymbol.configure(name: "ellipsis", size: 12, weight: .medium, color: DotistDesign.faint)
        adjustmentSymbol.frame = CGRect(x: 3, y: 3, width: 12, height: 12)
        adjustmentButton.addSubview(adjustmentSymbol)

        if compact {
            adjustmentButton.frame = CGRect(x: max(0, width - 18), y: 2, width: 18, height: 18)
            addSubview(adjustmentButton)
            frame = CGRect(x: 0, y: 0, width: width, height: 22)
            return
        }

        let pad: CGFloat = calendarColumn ? 6 : 12
        let innerW = max(20, width - pad * 2)
        var y = pad

        if calendarColumn {
            let titleLbl = NSTextField(wrappingLabelWithString: task.title)
            titleLbl.font = DotistDesign.textFont(12, language: model.language)
            titleLbl.textColor = task.completed ? DotistDesign.faint : DotistDesign.ink
            titleLbl.maximumNumberOfLines = 4
            titleLbl.preferredMaxLayoutWidth = innerW
            let tSize = titleLbl.sizeThatFits(NSSize(width: innerW, height: .greatestFiniteMagnitude))
            titleLbl.frame = CGRect(x: pad, y: y, width: innerW, height: ceil(tSize.height))
            addSubview(titleLbl)

            let drag = TaskDragSourceView(id: task.id, title: task.title, font: DotistDesign.nativeFont(12, language: model.language))
            drag.frame = titleLbl.frame
            drag.click = { [weak self] in self?.openAdjustments() }
            let dragModel = model
            let dragTaskID = task.id
            let dragScope = scope
            drag.begin = { [weak dragModel] in dragModel?.beginDrag(dragTaskID, scope: dragScope) }
            drag.finish = { [weak dragModel] in dragModel?.endDrag() }
            drag.setAccessibilityElement(false)
            addSubview(drag)
            y += titleLbl.frame.height + 6

            let checkSize: CGFloat = 14
            let checkBtn = makeCheckButton(diameter: checkSize, glyphSize: 8)
            checkBtn.frame = CGRect(x: pad, y: y + 2, width: checkSize, height: checkSize)
            addSubview(checkBtn)

            let metaX = pad + checkSize + 4
            let metaW = max(10, innerW - checkSize - 26)
            var metaY = y
            let gName = OpticalTextView()
            gName.configure(title: model.group(for: task)?.name ?? "", size: 10, weight: .regular, serif: true, language: model.language, color: DotistDesign.muted)
            let gnSize = gName.intrinsicContentSize
            gName.frame = CGRect(x: metaX, y: metaY, width: min(metaW, ceil(gnSize.width)), height: ceil(gnSize.height))
            addSubview(gName)
            metaY += ceil(gnSize.height) + 2

            if task.parentId != nil {
                let subLbl = NSTextField(labelWithString: model.text("子任务"))
                subLbl.font = DotistDesign.textFont(10, language: model.language)
                subLbl.textColor = DotistDesign.muted
                subLbl.frame = CGRect(x: metaX, y: metaY, width: metaW, height: 13)
                addSubview(subLbl)
                metaY += 14
            }

            let rowH = max(18, metaY - y)
            adjustmentButton.frame = CGRect(x: width - pad - 18, y: y + (rowH - 18) / 2, width: 18, height: 18)
            addSubview(adjustmentButton)
            y += rowH

            if task.dueDate.map({ $0 < Date().dotistDay }) == true && !task.completed {
                y += 4
                let overdue = NSTextField(labelWithString: model.text("已逾期"))
                overdue.font = DotistDesign.textFont(10, language: model.language)
                overdue.textColor = DotistDesign.danger
                overdue.frame = CGRect(x: pad, y: y, width: innerW, height: 13)
                addSubview(overdue)
                y += 13
            }

            frame = CGRect(x: 0, y: 0, width: width, height: y + pad)
            return
        }

        // Standard card (Agenda / Board / Unscheduled)
        let checkSize: CGFloat = 18
        let checkBtn = makeCheckButton(diameter: checkSize, glyphSize: 10)
        checkBtn.frame = CGRect(x: pad, y: y + 1, width: checkSize, height: checkSize)
        addSubview(checkBtn)

        let titleX = pad + checkSize + 7
        let titleW = max(20, innerW - checkSize - 7 - 18 - 7)
        let titleLbl = NSTextField(labelWithString: task.title)
        titleLbl.font = DotistDesign.textFont(14, language: model.language)
        titleLbl.textColor = task.completed ? DotistDesign.faint : DotistDesign.ink
        titleLbl.lineBreakMode = .byTruncatingTail
        titleLbl.frame = CGRect(x: titleX, y: y, width: titleW, height: 20)
        addSubview(titleLbl)

        let drag = TaskDragSourceView(id: task.id, title: task.title, font: DotistDesign.nativeFont(14, language: model.language))
        drag.frame = titleLbl.frame
        let dragModel = model
        let dragTaskID = task.id
        let dragScope = scope
        drag.begin = { [weak dragModel] in dragModel?.beginDrag(dragTaskID, scope: dragScope) }
        drag.finish = { [weak dragModel] in dragModel?.endDrag() }
        drag.setAccessibilityElement(false)
        addSubview(drag)

        adjustmentButton.frame = CGRect(x: width - pad - 18, y: y + 1, width: 18, height: 18)
        addSubview(adjustmentButton)
        y += 28

        let gName = OpticalTextView()
        gName.configure(title: model.group(for: task)?.name ?? "", size: 11, weight: .regular, serif: true, language: model.language, color: DotistDesign.muted)
        let gnSize = gName.intrinsicContentSize
        gName.frame = CGRect(x: pad, y: y, width: min(innerW, ceil(gnSize.width)), height: ceil(gnSize.height))
        addSubview(gName)
        y += ceil(gnSize.height) + 3

        if task.parentId != nil {
            let sub = makeMetaLabel(model.text("子任务"), color: DotistDesign.muted)
            sub.frame = CGRect(x: pad, y: y, width: innerW, height: 16)
            addSubview(sub)
            y += 19
        }
        if let due = task.dueDate {
            let dueLbl = makeMetaLabel(due, color: DotistDesign.muted)
            dueLbl.frame = CGRect(x: pad, y: y, width: innerW, height: 16)
            addSubview(dueLbl)
            y += 19
        }
        if task.dueDate.map({ $0 < Date().dotistDay }) == true && !task.completed {
            let overdue = makeMetaLabel(model.text("已逾期"), color: DotistDesign.danger)
            overdue.frame = CGRect(x: pad, y: y, width: innerW, height: 16)
            addSubview(overdue)
            y += 19
        }
        if scope == "board" {
            let children = model.children(of: task)
            if !children.isEmpty {
                let text = model.text("子任务 {done}/{total}")
                    .replacingOccurrences(of: "{done}", with: "\(children.filter(\.completed).count)")
                    .replacingOccurrences(of: "{total}", with: "\(children.count)")
                let childLbl = makeMetaLabel(text, color: DotistDesign.muted)
                childLbl.frame = CGRect(x: pad, y: y, width: innerW, height: 16)
                addSubview(childLbl)
                y += 19
            }
        }

        frame = CGRect(x: 0, y: 0, width: width, height: y + pad - 3)
    }

    private func makeMetaLabel(_ text: String, color: NSColor) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.font = DotistDesign.textFont(12, language: model.language)
        lbl.textColor = color
        lbl.lineBreakMode = .byTruncatingTail
        return lbl
    }

    private func makeCheckButton(diameter: CGFloat, glyphSize: CGFloat) -> DotistPlainButton {
        let btn = DotistPlainButton()
        btn.onAction = { [weak self] in
            guard let self else { return }
            self.model.complete(self.task)
        }
        btn.setAccessibilityLabel(
            model.text(task.completed ? "恢复 {title}" : "完成 {title}")
                .replacingOccurrences(of: "{title}", with: task.title)
        )
        let circle = CheckCircleView(completed: task.completed, glyphSize: glyphSize)
        circle.frame = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        btn.addSubview(circle)
        return btn
    }
}

private final class CheckCircleView: NSView {
    private let completed: Bool
    private let glyphSize: CGFloat

    init(completed: Bool, glyphSize: CGFloat) {
        self.completed = completed
        self.glyphSize = glyphSize
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let inset: CGFloat = 1
        let circleRect = bounds.insetBy(dx: inset, dy: inset)
        let path = NSBezierPath(ovalIn: circleRect)
        path.lineWidth = 1.5
        if completed {
            DotistDesign.accent.setFill()
            path.fill()
            DotistDesign.accent.setStroke()
            path.stroke()
            if let img = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: glyphSize, weight: .bold)) {
                let tinted = img.copy() as! NSImage
                tinted.lockFocus()
                NSColor.white.set()
                NSRect(origin: .zero, size: tinted.size).fill(using: .sourceAtop)
                tinted.unlockFocus()
                let sz = tinted.size
                tinted.draw(in: NSRect(x: (bounds.width - sz.width) / 2, y: (bounds.height - sz.height) / 2, width: sz.width, height: sz.height))
            }
        } else {
            DotistDesign.faint.setStroke()
            path.stroke()
        }
    }
}

// MARK: - Task Adjustment Popover

@MainActor
final class TaskAdjustmentPopoverController: NSViewController, NSTextFieldDelegate {
    private let model: AppModel
    private let task: DotistTask
    private let previousID: String?
    private let nextID: String?
    private let dismiss: () -> Void

    private var savedTitleBaseline: String
    private var titleObservation: AnyCancellable?
    private let titleField = NSTextField()
    private let statusPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let startField: TaskDateFieldView
    private let dueField: TaskDateFieldView

    init(model: AppModel, task: DotistTask, previous: String?, next: String?, dismiss: @escaping () -> Void) {
        self.model = model
        self.task = task
        self.savedTitleBaseline = task.title
        self.previousID = previous
        self.nextID = next
        self.dismiss = dismiss
        self.startField = TaskDateFieldView(model: model, task: task, start: true)
        self.dueField = TaskDateFieldView(model: model, task: task, start: false)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        titleObservation?.cancel()
    }

    override func loadView() {
        let root = FlippedView(frame: NSRect(x: 0, y: 0, width: 280, height: 224))
        root.appearance = DotistDesign.appearance(for: model.settings.theme)

        let pad: CGFloat = 16
        let innerW = 280 - pad * 2
        var y: CGFloat = pad

        let titleBox = SurfaceBoxView(cornerRadius: 6)
        titleBox.frame = CGRect(x: pad, y: y, width: innerW, height: 32)
        titleField.stringValue = task.title
        titleField.placeholderString = model.text("任务内容")
        titleField.font = DotistDesign.textFont(14, weight: .medium, language: model.language)
        titleField.textColor = DotistDesign.ink
        titleField.isBordered = false
        titleField.drawsBackground = false
        titleField.focusRingType = .none
        titleField.delegate = self
        titleField.frame = CGRect(x: 8, y: 6, width: innerW - 16, height: 20)
        titleBox.addSubview(titleField)
        root.addSubview(titleBox)
        y += 46

        let statusLbl = NSTextField(labelWithString: model.text("状态"))
        statusLbl.font = DotistDesign.textFont(12, language: model.language)
        statusLbl.textColor = DotistDesign.ink
        statusLbl.sizeToFit()
        statusLbl.frame = CGRect(x: pad, y: y + 4, width: ceil(statusLbl.bounds.width), height: 18)
        root.addSubview(statusLbl)

        statusPopup.addItems(withTitles: [model.text("待办"), model.text("进行中"), model.text("完成")])
        let statusIndex = task.status == .todo ? 0 : task.status == .doing ? 1 : 2
        statusPopup.selectItem(at: statusIndex)
        statusPopup.target = self
        statusPopup.action = #selector(statusChanged)
        statusPopup.frame = CGRect(x: statusLbl.frame.maxX + 10, y: y, width: innerW - statusLbl.frame.width - 10, height: 26)
        root.addSubview(statusPopup)
        y += 40

        startField.frame = CGRect(x: pad, y: y, width: innerW, height: 30)
        startField.onHeightChanged = { [weak self, weak root] in
            guard let self, let root else { return }
            self.relayout(root)
        }
        startField.onSubmitRange = { [weak self] in
            self?.commitPendingDateRange()
        }
        root.addSubview(startField)
        y += 40

        dueField.frame = CGRect(x: pad, y: y, width: innerW, height: 30)
        dueField.onHeightChanged = { [weak self, weak root] in
            guard let self, let root else { return }
            self.relayout(root)
        }
        dueField.onSubmitRange = { [weak self] in
            self?.commitPendingDateRange()
        }
        root.addSubview(dueField)
        y += 44

        let upBtn = NSButton(title: model.text("上移"), target: self, action: #selector(reorderMoveUp))
        upBtn.isEnabled = previousID != nil
        upBtn.sizeToFit()
        upBtn.frame = CGRect(x: pad, y: y, width: upBtn.bounds.width, height: 26)
        root.addSubview(upBtn)

        let downBtn = NSButton(title: model.text("下移"), target: self, action: #selector(reorderMoveDown))
        downBtn.isEnabled = nextID != nil
        downBtn.sizeToFit()
        downBtn.frame = CGRect(x: upBtn.frame.maxX + 8, y: y, width: downBtn.bounds.width, height: 26)
        root.addSubview(downBtn)

        let doneBtn = NSButton(title: model.text("完成"), target: self, action: #selector(doneClicked))
        doneBtn.sizeToFit()
        doneBtn.frame = CGRect(x: 280 - pad - doneBtn.bounds.width, y: y, width: doneBtn.bounds.width, height: 26)
        root.addSubview(doneBtn)

        root.frame.size.height = y + 26 + pad
        view = root
        preferredContentSize = root.frame.size

        let taskID = task.id
        titleObservation = model.$tasks
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] tasks in
                guard let self, let latest = tasks.first(where: { $0.id == taskID }) else { return }
                if self.titleField.stringValue == self.savedTitleBaseline {
                    self.titleField.stringValue = latest.title
                    self.savedTitleBaseline = latest.title
                }
            }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        commitPendingChanges()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        startField.onHeightChanged = nil
        startField.onSubmitRange = nil
        dueField.onHeightChanged = nil
        dueField.onSubmitRange = nil
        titleObservation?.cancel()
        titleObservation = nil
    }

    private func relayout(_ root: FlippedView) {
        let pad: CGFloat = 16
        let innerW = 280 - pad * 2
        let startH = startField.preferredHeight
        let dueH = dueField.preferredHeight
        startField.frame = CGRect(x: pad, y: 102, width: innerW, height: startH)
        dueField.frame = CGRect(x: pad, y: startField.frame.maxY + 12, width: innerW, height: dueH)
        let btnY = dueField.frame.maxY + 14
        for sub in root.subviews where sub is NSButton {
            sub.frame.origin.y = btnY
        }
        let totalH = btnY + 26 + pad
        root.frame.size.height = totalH
        preferredContentSize = CGSize(width: 280, height: totalH)
    }

    private var dateRangeCommitInFlight = false
    private var inFlightDateRequest: (start: String?, due: String?)?
    private var pendingDateRangeRetry = false
    private var titleCommitInFlight: String?

    private func commitPendingChanges() {
        commitEditedTitle()
        commitPendingDateRange()
    }

    private func commitPendingDateRange() {
        let startDirty = startField.isDirty
        let dueDirty = dueField.isDirty
        guard startDirty || dueDirty else { return }
        if startField.hasConflict { startField.markConflict() }
        if dueField.hasConflict { dueField.markConflict() }
        if startField.hasConflict || dueField.hasConflict { return }
        if dateRangeCommitInFlight {
            pendingDateRangeRetry = true
            return
        }
        let taskID = task.id
        let startBase = startField.baselineValue
        let dueBase = dueField.baselineValue
        let requestedStart = startField.requestedValue
        let requestedDue = dueField.requestedValue

        dateRangeCommitInFlight = true
        inFlightDateRequest = (start: requestedStart, due: requestedDue)
        var resolvedStart: String? = startBase
        var resolvedDue: String? = dueBase
        var startConflicted = false
        var dueConflicted = false
        var didCommit = false

        // Keep controller alive only across the active async SQLite write so a retry queued
        // right before dismiss() is never dropped on deallocation; closure is released immediately after.
        model.change(completed: {
            self.dateRangeCommitInFlight = false
            self.inFlightDateRequest = nil
            if startConflicted { self.startField.markConflict() }
            if dueConflicted { self.dueField.markConflict() }
            if didCommit {
                if startDirty { self.startField.markCommitted(resolvedStart) }
                else { self.startField.syncUneditedValue(resolvedStart) }
                if dueDirty { self.dueField.markCommitted(resolvedDue) }
                else { self.dueField.syncUneditedValue(resolvedDue) }
            }
            if self.pendingDateRangeRetry {
                self.pendingDateRangeRetry = false
                if self.startField.isDirty || self.dueField.isDirty {
                    self.commitPendingDateRange()
                }
            }
        }, failed: {
            let failedRequest = self.inFlightDateRequest
            self.inFlightDateRequest = nil
            self.dateRangeCommitInFlight = false
            let shouldRetry = self.pendingDateRangeRetry
            self.pendingDateRangeRetry = false
            if shouldRetry,
               self.startField.isDirty || self.dueField.isDirty,
               (self.startField.requestedValue != failedRequest?.start || self.dueField.requestedValue != failedRequest?.due) {
                self.commitPendingDateRange()
            }
        }) { store in
            // Read live dates inside the write transaction so unmodified fields preserve
            // external concurrent updates, while modified fields verify baseline conflict atomically.
            guard let live = try store.listTasks().first(where: { $0.id == taskID }) else { return }
            if startDirty && live.startDate != startBase && requestedStart != live.startDate {
                startConflicted = true
            }
            if dueDirty && live.dueDate != dueBase && requestedDue != live.dueDate {
                dueConflicted = true
            }
            guard !startConflicted && !dueConflicted else { return }
            let finalStart = startDirty ? requestedStart : live.startDate
            let finalDue = dueDirty ? requestedDue : live.dueDate
            resolvedStart = finalStart
            resolvedDue = finalDue
            _ = try store.setDateRange(taskID, start: finalStart, due: finalDue)
            didCommit = true
        }
    }

    private func commitEditedTitle() {
        let trimmed = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != savedTitleBaseline, titleCommitInFlight != trimmed else { return }
        let taskID = task.id
        let expectedBaseline = savedTitleBaseline
        let latestTitle = model.tasks.first(where: { $0.id == taskID })?.title ?? expectedBaseline
        guard latestTitle == expectedBaseline || trimmed == latestTitle else { return }
        titleCommitInFlight = trimmed
        var committed = false
        model.change(completed: { [weak self] in
            guard let self else { return }
            if self.titleCommitInFlight == trimmed { self.titleCommitInFlight = nil }
            if committed { self.savedTitleBaseline = trimmed }
        }, failed: { [weak self] in
            if self?.titleCommitInFlight == trimmed { self?.titleCommitInFlight = nil }
        }) { store in
            // Verify live SQLite title inside the write transaction to prevent overwriting external concurrent writes.
            let live = try store.listTasks().first(where: { $0.id == taskID })
            guard live == nil || live?.title == expectedBaseline || live?.title == trimmed else { return }
            _ = try store.patchTask(id: taskID, title: trimmed)
            committed = true
        }
    }

    @objc private func statusChanged() {
        let statuses: [TaskStatus] = [.todo, .doing, .done]
        let idx = statusPopup.indexOfSelectedItem
        guard statuses.indices.contains(idx) else { return }
        let chosen = statuses[idx]
        let taskID = task.id
        model.change { _ = try $0.patchTask(id: taskID, status: chosen) }
    }

    @objc private func reorderMoveUp() {
        if let previousID { model.reorder(task.id, relativeTo: previousID, after: false, allTasks: true) }
    }

    @objc private func reorderMoveDown() {
        if let nextID { model.reorder(task.id, relativeTo: nextID, after: true, allTasks: true) }
    }

    @objc private func doneClicked() {
        commitPendingChanges()
        dismiss()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            commitEditedTitle()
            return true
        }
        return false
    }
}

@MainActor
private final class TaskDateFieldView: FlippedView, NSTextFieldDelegate {
    private let model: AppModel
    private let task: DotistTask
    private let start: Bool

    private let label = NSTextField(labelWithString: "")
    private let box = SurfaceBoxView(cornerRadius: 6)
    private let field = NSTextField()
    private let conflictLabel = NSTextField(wrappingLabelWithString: "")
    private let useLatestButton = NSButton(title: "", target: nil, action: nil)

    private var base = ""
    private var conflict = false
    private var saving = false
    private var pendingSave: String?
    private var cancellable: AnyCancellable?
    var onHeightChanged: (() -> Void)?
    var onSubmitRange: (() -> Void)?

    private var current: String {
        let latest = model.tasks.first { $0.id == task.id } ?? task
        return (start ? latest.startDate : latest.dueDate) ?? ""
    }

    var preferredHeight: CGFloat { conflict ? 84 : 30 }

    init(model: AppModel, task: DotistTask, start: Bool) {
        self.model = model
        self.task = task
        self.start = start
        super.init(frame: .zero)

        let title = model.text(start ? "开始日" : "到期日")
        label.stringValue = title
        label.font = DotistDesign.textFont(12, language: model.language)
        label.textColor = DotistDesign.ink
        addSubview(label)

        box.layer?.borderWidth = 0.5
        field.placeholderString = "YYYY-MM-DD"
        field.font = DotistDesign.textFont(12, language: model.language)
        field.textColor = DotistDesign.ink
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.setAccessibilityLabel(title)
        box.addSubview(field)
        addSubview(box)

        conflictLabel.stringValue = model.text("日期已被其他操作更新，请先确认当前值。")
        conflictLabel.font = DotistDesign.textFont(11, language: model.language)
        conflictLabel.textColor = DotistDesign.danger
        conflictLabel.isHidden = true
        addSubview(conflictLabel)

        useLatestButton.title = model.text("使用最新日期")
        useLatestButton.target = self
        useLatestButton.action = #selector(useLatest)
        useLatestButton.isHidden = true
        addSubview(useLatestButton)

        base = current
        field.stringValue = current

        cancellable = model.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let latest = self.current
                if self.field.stringValue == self.base {
                    self.field.stringValue = latest
                    self.base = latest
                }
            }
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        label.sizeToFit()
        let lw = ceil(label.bounds.width)
        label.frame = CGRect(x: 0, y: 6, width: lw, height: 18)
        let boxX = lw + 8
        let boxW = max(80, bounds.width - boxX)
        box.frame = CGRect(x: boxX, y: 0, width: boxW, height: 28)
        field.frame = CGRect(x: 8, y: 5, width: boxW - 16, height: 18)
        DotistMotion.disableActions {
            box.layer?.borderColor = DotistDesign.resolve(DotistDesign.rule, in: effectiveAppearance)
        }
        if conflict {
            conflictLabel.isHidden = false
            useLatestButton.isHidden = false
            conflictLabel.preferredMaxLayoutWidth = bounds.width
            conflictLabel.frame = CGRect(x: 0, y: 32, width: bounds.width, height: 24)
            useLatestButton.sizeToFit()
            useLatestButton.frame = CGRect(x: 0, y: 58, width: useLatestButton.bounds.width, height: 24)
        } else {
            conflictLabel.isHidden = true
            useLatestButton.isHidden = true
        }
    }

    @objc private func useLatest() {
        field.stringValue = current
        base = current
        conflict = false
        needsLayout = true
        onHeightChanged?()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            if let onSubmitRange {
                onSubmitRange()
            } else {
                submit(field.stringValue)
            }
            return true
        }
        return false
    }

    var isDirty: Bool {
        field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) != base
    }

    var baselineValue: String? {
        base.isEmpty ? nil : base
    }

    var hasConflict: Bool {
        let requested = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return current != base && requested != current
    }

    var requestedValue: String? {
        let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func markConflict() {
        conflict = true
        conflictLabel.isHidden = false
        useLatestButton.isHidden = false
        needsLayout = true
        onHeightChanged?()
    }

    func markCommitted(_ value: String?) {
        base = value ?? ""
        conflict = false
        needsLayout = true
        onHeightChanged?()
    }

    func syncUneditedValue(_ value: String?) {
        guard !isDirty else { return }
        let next = value ?? ""
        field.stringValue = next
        base = next
        conflict = false
        needsLayout = true
        onHeightChanged?()
    }

    func commitPendingInput() {
        let requested = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard requested != base else { return }
        submit(requested)
    }

    private func submit(_ requested: String) {
        guard !saving else { pendingSave = requested; return }
        guard current == base || requested == current else {
            conflict = true
            needsLayout = true
            onHeightChanged?()
            return
        }
        if requested == current {
            base = current
            conflict = false
            needsLayout = true
            onHeightChanged?()
            return
        }
        let value = requested.isEmpty ? nil : requested
        let isStart = start
        let taskID = task.id
        saving = true
        model.change(completed: { [weak self] in
            guard let self else { return }
            self.base = value ?? ""
            self.conflict = false
            self.saving = false
            self.needsLayout = true
            self.onHeightChanged?()
            if let pending = self.pendingSave {
                self.pendingSave = nil
                DispatchQueue.main.async { self.submit(pending) }
            }
        }, failed: { [weak self] in
            self?.saving = false
            self?.pendingSave = nil
        }) { store in
            if isStart { _ = try store.setStartDate(taskID, date: value) }
            else { _ = try store.setDueDate(taskID, date: value) }
        }
    }
}

// MARK: - Gantt Tracks (Core Animation)

private final class GanttGroupTrackView: FlippedView {
    private let tasks: [DotistTask]
    private let start: Date
    private let count: Int
    private let gridLayer = CAShapeLayer()
    private let barLayer = CALayer()

    init(tasks: [DotistTask], start: Date, count: Int) {
        self.tasks = tasks
        self.start = start
        self.count = max(1, count)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(gridLayer)
        layer?.addSublayer(barLayer)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        updateLayers()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLayers()
    }

    private func updateLayers() {
        let dayW = bounds.width / CGFloat(count)
        let gridPath = CGMutablePath()
        for i in 1...count {
            let x = CGFloat(i) * dayW
            gridPath.move(to: CGPoint(x: x, y: 0))
            gridPath.addLine(to: CGPoint(x: x, y: bounds.height))
        }

        let calendar = Calendar(identifier: .gregorian)
        let starts = tasks.compactMap { Date.dotistDay($0.startDate ?? $0.dueDate ?? "") }
        let ends = tasks.compactMap { Date.dotistDay($0.dueDate ?? $0.startDate ?? "") }
        let first = starts.min().map { calendar.dateComponents([.day], from: start, to: $0).day ?? 0 } ?? 0
        let last = ends.max().map { calendar.dateComponents([.day], from: start, to: $0).day ?? 0 } ?? -1
        let left = max(0, first)
        let right = min(count, last + 1)

        DotistMotion.disableActions {
            gridLayer.frame = bounds
            gridLayer.path = gridPath
            gridLayer.strokeColor = DotistDesign.resolve(DotistDesign.rule, in: effectiveAppearance)
            gridLayer.lineWidth = 1

            if right > left {
                barLayer.isHidden = false
                barLayer.frame = CGRect(x: CGFloat(left) * dayW, y: (bounds.height - 5) / 2, width: CGFloat(right - left) * dayW, height: 5)
                barLayer.cornerRadius = 1
                barLayer.backgroundColor = DotistDesign.resolve(DotistDesign.accent.withAlphaComponent(0.8), in: effectiveAppearance)
            } else {
                barLayer.isHidden = true
            }
        }
    }
}

@MainActor
private final class GanttTrackView: FlippedView {
    private let model: AppModel
    private let task: DotistTask
    private let start: Date
    private let count: Int

    private let gridLayer = CAShapeLayer()
    private let todayLayer = CALayer()
    private let barLayer = CALayer()
    private let pointerView = GanttPointerView()

    private var preview = 0
    private var edge = "move"
    private var dragging = false
    private var saving = false
    private let calendar = Calendar(identifier: .gregorian)

    init(model: AppModel, task: DotistTask, start: Date, count: Int) {
        self.model = model
        self.task = task
        self.start = start
        self.count = max(1, count)
        super.init(frame: .zero)

        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityLabel(model.text("甘特任务 {title}").replacingOccurrences(of: "{title}", with: task.title))

        layer?.addSublayer(gridLayer)
        layer?.addSublayer(todayLayer)
        layer?.addSublayer(barLayer)

        pointerView.setAccessibilityElement(false)
        pointerView.changed = { [weak self] startX, translation in
            self?.handleDragChanged(startX: startX, translation: translation)
        }
        pointerView.ended = { [weak self] cancelled in
            self?.handleDragEnded(cancelled: cancelled)
        }
        addSubview(pointerView)
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }

    private func distance(_ date: Date) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: start), to: calendar.startOfDay(for: date)).day ?? 0
    }

    private func shift(_ value: String?, days: Int) -> String? {
        guard let value, let date = Date.dotistDay(value) else { return nil }
        return calendar.date(byAdding: .day, value: days, to: date)?.dotistDay
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 123 || event.keyCode == 124 {
            let delta = event.keyCode == 123 ? -1 : 1
            let adjustEnd = event.modifierFlags.contains(.shift)
            let first = adjustEnd ? task.startDate : shift(task.startDate, days: delta)
            let last = shift(task.dueDate, days: delta)
            let taskID = task.id
            model.change { _ = try $0.setDateRange(taskID, start: first, due: last) }
            return
        }
        super.keyDown(with: event)
    }

    override func layout() {
        super.layout()
        updateBar()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBar()
    }

    private func computeRange() -> (first: Date, last: Date, left: Int, right: Int)? {
        guard let first = Date.dotistDay(task.startDate ?? task.dueDate ?? ""),
              let last = Date.dotistDay(task.dueDate ?? task.startDate ?? "") else { return nil }
        let begin = distance(first) + (edge == "end" ? 0 : preview)
        let end = distance(last) + (edge == "start" ? 0 : preview)
        let left = dragging ? min(count - 1, max(0, begin)) : max(0, begin)
        let right = dragging ? max(left + 1, min(count, end + 1)) : min(count, end + 1)
        return (first, last, left, right)
    }

    private func handleDragChanged(startX: CGFloat, translation: CGFloat) {
        guard !saving, bounds.width > 0, let range = computeRange() else { return }
        let dayW = bounds.width / CGFloat(count)
        if !dragging {
            let barW = CGFloat(range.right - range.left) * dayW
            edge = task.startDate != nil && distance(range.first) >= 0 && startX < min(8, barW / 2)
                ? "start"
                : task.dueDate != nil && distance(range.last) < count && startX > barW - min(8, barW / 2)
                    ? "end"
                    : "move"
            dragging = true
        }
        preview = Int((translation / dayW).rounded())
        updateBar()
    }

    private func handleDragEnded(cancelled: Bool) {
        guard !saving else { return }
        if cancelled {
            preview = 0
            edge = "move"
            dragging = false
            updateBar()
            return
        }
        let delta = preview
        let newStart = edge == "end" ? task.startDate : shift(task.startDate, days: delta)
        let newDue = edge == "start" ? task.dueDate : shift(task.dueDate, days: delta)
        let finish = { [weak self] in
            self?.preview = 0
            self?.edge = "move"
            self?.dragging = false
            self?.saving = false
            self?.updateBar()
        }
        guard delta != 0 else { finish(); return }
        let taskID = task.id
        saving = true
        model.change(completed: finish, failed: finish) {
            _ = try $0.setDateRange(taskID, start: newStart, due: newDue)
        }
    }

    private func updateBar() {
        guard bounds.width > 0 else { return }
        let dayW = bounds.width / CGFloat(count)
        let gridPath = CGMutablePath()
        for i in 1...count {
            let x = CGFloat(i) * dayW
            gridPath.move(to: CGPoint(x: x, y: 0))
            gridPath.addLine(to: CGPoint(x: x, y: bounds.height))
        }
        let today = distance(Date())

        DotistMotion.disableActions {
            gridLayer.frame = bounds
            gridLayer.path = gridPath
            gridLayer.strokeColor = DotistDesign.resolve(DotistDesign.rule, in: effectiveAppearance)
            gridLayer.lineWidth = 1

            if today >= 0 && today < count {
                todayLayer.isHidden = false
                todayLayer.frame = CGRect(x: (CGFloat(today) + 0.5) * dayW, y: 0, width: 1, height: bounds.height)
                todayLayer.backgroundColor = DotistDesign.resolve(DotistDesign.accent.withAlphaComponent(0.75), in: effectiveAppearance)
            } else {
                todayLayer.isHidden = true
            }

            if let range = computeRange(), range.right > range.left {
                let barFrame = CGRect(
                    x: CGFloat(range.left) * dayW,
                    y: (bounds.height - 20) / 2,
                    width: max(8, CGFloat(range.right - range.left) * dayW),
                    height: 20
                )
                barLayer.isHidden = false
                barLayer.frame = barFrame
                barLayer.cornerRadius = 6
                barLayer.cornerCurve = .continuous
                barLayer.backgroundColor = DotistDesign.resolve(
                    DotistDesign.accent.withAlphaComponent(task.completed ? 0.45 : 0.8),
                    in: effectiveAppearance
                )
                pointerView.isHidden = false
                pointerView.frame = barFrame
            } else {
                barLayer.isHidden = true
                pointerView.isHidden = true
            }
        }
    }
}

private final class GanttPointerView: NSView {
    var changed: (CGFloat, CGFloat) -> Void = { _, _ in }
    var ended: (Bool) -> Void = { _ in }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let startX = convert(event.locationInWindow, from: nil).x
        let origin = event.locationInWindow.x
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .keyDown]) {
            if next.type == .leftMouseDragged { changed(startX, next.locationInWindow.x - origin) }
            else if next.type == .leftMouseUp { ended(false); return }
            else if next.keyCode == 53 { ended(true); return }
            else { NSApp.sendEvent(next) }
        }
    }
}
