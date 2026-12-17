import AppKit
import DotistCore
import QuartzCore

extension ViewsWindowView {
    func buildCalendarView(width: CGFloat, narrow: Bool, wrapNavigation: Bool, columnHeight: CGFloat) -> NSView {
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

        let navBar = buildPeriodNavBar(
            options: [("day", model.text("日")), ("week", model.text("周")), ("month", model.text("月"))],
            selection: scale,
            onSelectScale: { [weak self] value in
                guard let self else { return }
                if self.scale == "month" && value != "month" && !self.calendar.isDate(self.selectedDate, equalTo: self.visibleMonth, toGranularity: .month) {
                    self.selectedDate = self.startOfMonth(self.visibleMonth)
                }
                self.scale = value
                self.rebuildContent(animated: true)
            },
            onPrevious: { [weak self] in self?.movePeriod(-1) },
            onToday: { [weak self] in self?.choose(Date()) },
            onNext: { [weak self] in self?.movePeriod(1) }
        )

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

            let sideDivider = RuleLineView(alpha: 0.65)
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
        col.onTap = { [weak self] in self?.choose(date) }
        col.onMoveDate = { [weak self] delta in self?.moveDate(date, deltaDays: delta) }
        col.setAccessibilityLabel(dateText(date, format: "yyyyMMMMEEEEd"))
        col.setAccessibilityValue(isSelected ? model.text("已选择") : isToday ? model.text("今天") : "")

        var y: CGFloat = 8
        let weekdayLabel = makeLabel(dateText(date, format: "EEE"), size: 12, color: DotistDesign.muted)
        weekdayLabel.alignment = .center
        weekdayLabel.frame = CGRect(x: padX, y: y, width: innerW, height: 16)
        col.addSubview(weekdayLabel)
        y += 20

        let dayButton = DotistPlainButton()
        dayButton.onAction = { [weak self] in self?.choose(date) }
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
        cell.onTap = { [weak self] in self?.choose(date) }
        cell.onMoveDate = { [weak self] delta in self?.moveDate(date, deltaDays: delta) }
        cell.setAccessibilityLabel(dateText(date, format: "yyyyMMMMEEEEd"))
        cell.setAccessibilityValue(isSelected ? model.text("已选择") : isToday ? model.text("今天") : "")

        let dayBtn = DotistPlainButton()
        dayBtn.pressedCornerRadius = 12
        dayBtn.pressScale = DotistButtonFeedback.defaultPressScale
        dayBtn.feedbackStyle = (isToday || isSelected) ? .subtle : .luminous
        dayBtn.onAction = { [weak self] in self?.choose(date) }
        dayBtn.setAccessibilitySelected(isSelected)
        dayBtn.layer?.cornerRadius = 12
        if isToday {
            dayBtn.layer?.backgroundColor = DotistDesign.resolve(DotistDesign.accent, in: effectiveAppearance)
        } else if isSelected {
            dayBtn.layer?.backgroundColor = DotistDesign.resolve(DotistDesign.accent, opacity: 0.16, in: effectiveAppearance)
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
            drag.click = { [weak self] in self?.choose(date) }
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
