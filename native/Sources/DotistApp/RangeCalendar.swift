import AppKit
import Combine
import DotistCore

struct TaskScheduleConfig {
    var reminderAt: String?
    var repeatRule: TaskRecurrence?
    var allowsRepeat: Bool
    var onScheduleChange: (String?, String?, TaskRecurrence?) -> Void
}

/// Pure AppKit date / date-range picker presented inside an NSPopover.
@MainActor
final class RangeCalendarViewController: NSViewController {
    let model: AppModel
    var start: String
    var end: String
    let choose: (String, String) -> Void
    let close: () -> Void
    let single: Bool
    let clear: (() -> Void)?
    private let scheduleConfig: TaskScheduleConfig?
    private(set) var reminderAt: String?
    private(set) var repeatRule: TaskRecurrence?
    private var customRepeatExpanded: Bool = false
    private weak var activeReminderTimePicker: NSDatePicker?
    private var pendingFocusTimePicker = false

    private var month: Date
    private var anchor: String?
    private var hover: String?
    private var keyboardDate: String?
    private let rootView = FlippedView(frame: NSRect(x: 0, y: 0, width: 344, height: 310))
    private var modelObserver: AnyCancellable?

    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.firstWeekday = Calendar.current.firstWeekday
        return value
    }

    init(
        model: AppModel,
        start: String,
        end: String,
        single: Bool = false,
        choose: @escaping (String, String) -> Void,
        close: @escaping () -> Void,
        clear: (() -> Void)? = nil,
        scheduleConfig: TaskScheduleConfig? = nil
    ) {
        self.model = model
        self.start = start
        self.end = end
        self.single = single
        self.choose = choose
        self.close = close
        self.clear = clear
        self.scheduleConfig = scheduleConfig
        self.reminderAt = scheduleConfig?.reminderAt
        self.repeatRule = scheduleConfig?.repeatRule
        if let rule = scheduleConfig?.repeatRule {
            self.customRepeatExpanded = rule.interval > 1
                || (rule.weekdays?.isEmpty == false)
                || rule.anchor == .completion
        }
        self.month = Date.dotistDay(start) ?? Date()
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        rootView.wantsLayer = true
        self.view = rootView
        rebuild()
        modelObserver = Publishers.Merge(
            model.$tasks.dropFirst().map { _ in () },
            AppModel.civilDateChanges().map { _ in () }
        ).sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let picker = self.activeReminderTimePicker,
                   let responder = self.view.window?.firstResponder as? NSView,
                   responder === picker || responder.isDescendant(of: picker) {
                    return
                }
                self.rebuild()
            }
        }
    }

    private var firstOfMonth: Date {
        calendar.date(from: calendar.dateComponents([.year, .month], from: month))!
    }

    private var gridStart: Date {
        let offset = (calendar.component(.weekday, from: firstOfMonth) - calendar.firstWeekday + 7) % 7
        return calendar.date(byAdding: .day, value: -offset, to: firstOfMonth)!
    }

    private func day(_ offset: Int) -> Date {
        calendar.date(byAdding: .day, value: offset, to: gridStart)!
    }

    private func format(_ date: Date, _ pattern: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: model.language)
        formatter.setLocalizedDateFormatFromTemplate(pattern)
        return formatter.string(from: date)
    }

    private var quickOptions: [(String, String, String)] {
        let today = calendar.startOfDay(for: Date())
        let weekday = calendar.component(.weekday, from: today)
        let monday = calendar.date(byAdding: .day, value: -((weekday + 5) % 7), to: today)!
        let weekStart = calendar.date(byAdding: .day, value: -((weekday - calendar.firstWeekday + 7) % 7), to: today)!
        func add(_ date: Date, _ n: Int) -> String { calendar.date(byAdding: .day, value: n, to: date)!.dotistDay }
        if single {
            return [("今天", today.dotistDay, today.dotistDay), ("明天", add(today, 1), add(today, 1)), ("下周一", add(monday, 7), add(monday, 7))]
        }
        return [
            ("今天", today.dotistDay, today.dotistDay),
            ("明天", add(today, 1), add(today, 1)),
            ("本周", weekStart.dotistDay, add(weekStart, 6)),
            ("下周", add(weekStart, 7), add(weekStart, 13)),
            ("未来 7 天", today.dotistDay, add(today, 6))
        ]
    }

    private func rebuild() {
        rootView.subviews.forEach { $0.removeFromSuperview() }
        rootView.layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
        rootView.appearance = DotistDesign.appearance(for: model.settings.theme)
        rootView.layer?.backgroundColor = DotistDesign.resolve(DotistDesign.paper, in: rootView.effectiveAppearance)

        let pad: CGFloat = 12
        let contentW: CGFloat = 344 - pad * 2
        var y: CGFloat = pad

        // Row 1: Quick presets
        var qx: CGFloat = pad
        for (labelKey, from, to) in quickOptions {
            let selected = start == from && end == to
            let btn = makeTextButton(
                title: model.text(labelKey),
                size: 12,
                weight: selected ? .semibold : .regular,
                color: selected ? DotistDesign.accent : DotistDesign.muted,
                hoverColor: selected ? DotistDesign.accent : DotistDesign.ink
            ) { [weak self] in
                guard let self else { return }
                self.anchor = nil; self.hover = nil
                self.start = from; self.end = to
                if self.single, self.scheduleConfig != nil {
                    self.syncReminderDate(to: from)
                    self.notifyScheduleChange()
                    self.rebuild()
                } else {
                    self.choose(from, to)
                    if !self.single { self.rebuild() }
                }
            }
            let w = ceil(btn.intrinsicContentSize.width)
            btn.frame = CGRect(x: qx, y: y, width: w, height: 22)
            rootView.addSubview(btn)
            qx += w + 10
        }
        if let clear, !start.isEmpty {
            let btn = makeTextButton(
                title: model.text("清除"),
                size: 12,
                weight: .regular,
                color: DotistDesign.faint,
                hoverColor: DotistDesign.ink
            ) { [weak self] in
                guard let self else { return }
                if self.single, self.scheduleConfig != nil {
                    self.start = ""
                    self.end = ""
                    self.notifyScheduleChange()
                    self.rebuild()
                } else {
                    clear()
                }
            }
            let w = ceil(btn.intrinsicContentSize.width)
            btn.frame = CGRect(x: max(qx, 344 - pad - w), y: y, width: w, height: 22)
            rootView.addSubview(btn)
        }
        y += 22 + 7

        let presetRule = CALayer()
        presetRule.frame = CGRect(x: pad, y: y, width: contentW, height: 0.5)
        presetRule.backgroundColor = DotistDesign.resolve(DotistDesign.rule, opacity: 0.45, in: rootView.effectiveAppearance)
        rootView.layer?.addSublayer(presetRule)
        y += 8

        // Row 2: Month navigation
        let prevBtn = makeSymbolButton(name: "chevron.left", size: 11, label: model.text("上个月")) { [weak self] in
            guard let self else { return }
            self.month = self.calendar.date(byAdding: .month, value: -1, to: self.firstOfMonth)!
            self.rebuild()
        }
        prevBtn.frame = CGRect(x: pad, y: y + 2, width: 24, height: 24)
        rootView.addSubview(prevBtn)

        let monthLabel = OpticalTextView(title: format(month, "yyyyMMMM"), size: 14, weight: .semibold, language: model.language, color: DotistDesign.ink)
        monthLabel.frame = CGRect(x: pad + 28, y: y, width: 170, height: 28)
        rootView.addSubview(monthLabel)

        let nextBtn = makeSymbolButton(name: "chevron.right", size: 11, label: model.text("下个月")) { [weak self] in
            guard let self else { return }
            self.month = self.calendar.date(byAdding: .month, value: 1, to: self.firstOfMonth)!
            self.rebuild()
        }
        nextBtn.frame = CGRect(x: 344 - pad - 24, y: y + 2, width: 24, height: 24)
        rootView.addSubview(nextBtn)

        let todayBtn = makeTextButton(
            title: model.text("今天"),
            size: 12,
            weight: .medium,
            color: DotistDesign.muted,
            hoverColor: DotistDesign.ink
        ) { [weak self] in
            guard let self else { return }
            self.month = Date()
            self.rebuild()
        }
        let todayW = ceil(todayBtn.intrinsicContentSize.width)
        todayBtn.frame = CGRect(x: nextBtn.frame.minX - 8 - todayW, y: y, width: todayW, height: 28)
        rootView.addSubview(todayBtn)
        y += 28 + 6

        // Row 3: Weekday header
        let weekColW: CGFloat = 24
        let dayColW = (contentW - weekColW) / 7
        let wkLbl = OpticalTextView(title: model.text("周"), size: 11, language: model.language, color: DotistDesign.muted)
        wkLbl.alignment = .center
        wkLbl.frame = CGRect(x: pad, y: y, width: weekColW, height: 18)
        rootView.addSubview(wkLbl)
        for index in 0..<7 {
            let lbl = OpticalTextView(title: format(day(index), "EEE"), size: 11, language: model.language, color: DotistDesign.muted)
            lbl.alignment = .center
            lbl.frame = CGRect(x: pad + weekColW + CGFloat(index) * dayColW, y: y, width: dayColW, height: 18)
            rootView.addSubview(lbl)
        }
        y += 18 + 6

        // 6 weeks grid
        let marks = Set(model.tasks.filter { !$0.completed }.compactMap(\.dueDate))
        let todayISO = Date().dotistDay
        let previewStart = anchor.flatMap { a in hover.map { min(a, $0) } } ?? start
        let previewEnd = anchor.flatMap { a in hover.map { max(a, $0) } } ?? end

        for week in 0..<6 {
            let monday = day(week * 7 + (calendar.firstWeekday == 1 ? 1 : 0))
            let wkNum = OpticalTextView(
                title: "\(Calendar(identifier: .iso8601).component(.weekOfYear, from: monday))",
                size: 10, language: model.language, color: DotistDesign.faint
            )
            wkNum.alignment = .center
            wkNum.frame = CGRect(x: pad, y: y, width: weekColW, height: 28)
            rootView.addSubview(wkNum)

            for weekday in 0..<7 {
                let date = day(week * 7 + weekday)
                let iso = date.dotistDay
                let selected = !previewStart.isEmpty && !previewEnd.isEmpty && iso >= previewStart && iso <= previewEnd
                let isRangeStart = selected && iso == previewStart
                let isRangeEnd = selected && iso == previewEnd
                let edge = isRangeStart || isRangeEnd
                let isMultiDayRange = selected && previewStart != previewEnd
                let inMonth = calendar.isDate(date, equalTo: month, toGranularity: .month)
                let color: NSColor = edge ? .white
                    : selected ? DotistDesign.accent
                    : !inMonth ? DotistDesign.faint
                    : (iso == todayISO || marks.contains(iso)) ? DotistDesign.ink : DotistDesign.muted

                let dayBtn = CalendarDayButton(
                    dayNumber: "\(calendar.component(.day, from: date))",
                    iso: iso,
                    weight: (edge || iso == todayISO) ? .semibold : .regular,
                    color: color,
                    language: model.language,
                    selected: selected,
                    isRangeEndpoint: edge,
                    connectsLeft: isMultiDayRange && !isRangeStart && weekday > 0,
                    connectsRight: isMultiDayRange && !isRangeEnd && weekday < 6,
                    axLabel: format(date, "yyyyMMMMEEEEd"),
                    axValue: selected ? model.text("已选择") : ""
                )
                dayBtn.frame = CGRect(x: pad + weekColW + CGFloat(weekday) * dayColW, y: y, width: dayColW, height: 28)
                dayBtn.onSelect = { [weak self] chosen in
                    self?.handleDaySelect(chosen)
                }
                dayBtn.onHover = { [weak self] over in
                    guard let self, self.anchor != nil else { return }
                    self.hover = over ? iso : nil
                    self.rebuild()
                }
                dayBtn.onMove = { [weak self] offset in
                    guard let self, let next = self.calendar.date(byAdding: .day, value: offset, to: date) else { return }
                    self.month = next
                    self.keyboardDate = next.dotistDay
                    self.rebuild()
                }
                dayBtn.onEscape = { [weak self] in
                    guard let self else { return }
                    if self.anchor != nil { self.anchor = nil; self.hover = nil; self.rebuild() }
                    else { self.close() }
                }
                rootView.addSubview(dayBtn)
            }
            y += 28
        }

        activeReminderTimePicker = nil
        if single, let config = scheduleConfig {
            y = buildScheduleSection(startY: y, pad: pad, contentW: contentW, config: config)
        }

        y += pad
        let targetSize = NSSize(width: 344, height: y)
        if preferredContentSize != targetSize {
            preferredContentSize = targetSize
        }
        // Preserve NSPopoverFrame's inset origin once attached to a superview;
        // resetting origin to .zero shifts the entire calendar left and clips its edges.
        if rootView.superview == nil {
            rootView.frame = CGRect(origin: .zero, size: targetSize)
        } else if rootView.frame.size != targetSize {
            rootView.frame = CGRect(origin: rootView.frame.origin, size: targetSize)
        }
        if pendingFocusTimePicker, let picker = activeReminderTimePicker {
            pendingFocusTimePicker = false
            DispatchQueue.main.async { [weak self, weak picker] in
                guard let self, let picker else { return }
                self.view.window?.makeFirstResponder(picker)
            }
        }
    }

    private var currentDueDate: String? {
        start.isEmpty ? nil : start
    }

    private func notifyScheduleChange() {
        scheduleConfig?.onScheduleChange(currentDueDate, reminderAt, repeatRule)
    }

    private func syncReminderDate(to newDate: String) {
        guard let raw = reminderAt, let parsed = TaskReminder(rawValue: raw) else { return }
        reminderAt = TaskReminder(date: newDate, hour: parsed.hour, minute: parsed.minute)?.rawValue ?? raw
    }

    private func buildScheduleSection(startY: CGFloat, pad: CGFloat, contentW: CGFloat, config: TaskScheduleConfig) -> CGFloat {
        var y = startY + 6
        let divider = CALayer()
        divider.frame = CGRect(x: pad, y: y, width: contentW, height: 0.5)
        divider.backgroundColor = DotistDesign.resolve(DotistDesign.rule, opacity: 0.45, in: rootView.effectiveAppearance)
        rootView.layer?.addSublayer(divider)
        y += 7

        let rowH: CGFloat = 28
        let rightEdge: CGFloat = 344 - pad

        // Reminder Row
        let parsedReminder = reminderAt.flatMap(TaskReminder.init(rawValue:))
        let bellIcon = OpticalSymbolView(
            name: "bell",
            size: 12,
            weight: .regular,
            color: parsedReminder != nil ? DotistDesign.accent : DotistDesign.muted
        )
        bellIcon.frame = CGRect(x: pad, y: y + (rowH - 16) / 2, width: 16, height: 16)
        rootView.addSubview(bellIcon)

        let reminderTitle = OpticalTextView(
            title: model.text("提醒"),
            size: 12,
            weight: .regular,
            language: model.language,
            color: DotistDesign.ink
        )
        reminderTitle.frame = CGRect(x: pad + 20, y: y, width: 72, height: rowH)
        rootView.addSubview(reminderTitle)

        if let parsedReminder {
            let clearBtn = DotistPlainButton()
            clearBtn.title = ""
            clearBtn.pressedCornerRadius = 10
            clearBtn.pressScale = DotistButtonFeedback.defaultPressScale
            clearBtn.feedbackStyle = .subtle
            let xSym = OpticalSymbolView(name: "xmark", size: 10, weight: .medium, color: DotistDesign.muted)
            xSym.autoresizingMask = [.width, .height]
            clearBtn.addSubview(xSym)
            clearBtn.onHoverChange = { hovering in
                xSym.tintColor = hovering ? DotistDesign.ink : DotistDesign.muted
            }
            clearBtn.toolTip = model.text("清除提醒")
            clearBtn.setAccessibilityLabel(model.text("清除提醒"))
            clearBtn.setAccessibilityIdentifier("schedule-reminder-clear")
            clearBtn.onAction = { [weak self] in
                guard let self else { return }
                self.reminderAt = nil
                self.notifyScheduleChange()
                self.rebuild()
            }
            clearBtn.frame = CGRect(x: rightEdge - 20, y: y + (rowH - 20) / 2, width: 20, height: 20)
            rootView.addSubview(clearBtn)

            let timePicker = ScheduleTimePicker(
                hour: parsedReminder.hour,
                minute: parsedReminder.minute,
                locale: Locale(identifier: model.language)
            ) { [weak self] hour, minute in
                guard let self, let current = self.reminderAt.flatMap(TaskReminder.init(rawValue:)) else { return }
                let updated = TaskReminder(date: current.date, hour: hour, minute: minute)?.rawValue
                guard updated != self.reminderAt else { return }
                self.reminderAt = updated
                self.notifyScheduleChange()
            }
            timePicker.setAccessibilityLabel(model.text("提醒"))
            timePicker.setAccessibilityIdentifier("schedule-reminder-time")
            let pickerW: CGFloat = 62
            timePicker.frame = CGRect(x: clearBtn.frame.minX - 4 - pickerW, y: y + (rowH - 22) / 2, width: pickerW, height: 22)
            rootView.addSubview(timePicker)
            activeReminderTimePicker = timePicker

            let presetTitle = model.dueLabel(parsedReminder.date)
            let presetBtn = makeTextButton(
                title: presetTitle,
                size: 12,
                weight: .medium,
                color: DotistDesign.accent,
                hoverColor: DotistDesign.accent
            ) { [weak self] in
                guard let self else { return }
                self.showReminderMenu(anchor: self.rootView.subviews.first { $0.accessibilityIdentifier() == "schedule-reminder-btn" } ?? self.rootView)
            }
            presetBtn.setAccessibilityIdentifier("schedule-reminder-btn")
            let pw = ceil(presetBtn.intrinsicContentSize.width)
            presetBtn.frame = CGRect(x: timePicker.frame.minX - 6 - pw, y: y + (rowH - 22) / 2, width: pw, height: 22)
            rootView.addSubview(presetBtn)
        } else {
            let reminderBtn = makeTextButton(
                title: model.text("无"),
                size: 12,
                weight: .regular,
                color: DotistDesign.muted,
                hoverColor: DotistDesign.ink
            ) { [weak self] in
                guard let self else { return }
                self.showReminderMenu(anchor: self.rootView.subviews.first { $0.accessibilityIdentifier() == "schedule-reminder-btn" } ?? self.rootView)
            }
            reminderBtn.setAccessibilityIdentifier("schedule-reminder-btn")
            let rw = ceil(reminderBtn.intrinsicContentSize.width)
            reminderBtn.frame = CGRect(x: rightEdge - rw, y: y + (rowH - 22) / 2, width: rw, height: 22)
            rootView.addSubview(reminderBtn)
        }
        y += rowH

        // Repeat Row (only when allowed)
        if config.allowsRepeat {
            y += 2
            let repeatIcon = OpticalSymbolView(
                name: "repeat",
                size: 12,
                weight: .regular,
                color: repeatRule != nil ? DotistDesign.accent : DotistDesign.muted
            )
            repeatIcon.frame = CGRect(x: pad, y: y + (rowH - 16) / 2, width: 16, height: 16)
            rootView.addSubview(repeatIcon)

            let repeatTitle = OpticalTextView(
                title: model.text("重复"),
                size: 12,
                weight: .regular,
                language: model.language,
                color: DotistDesign.ink
            )
            repeatTitle.frame = CGRect(x: pad + 20, y: y, width: 72, height: rowH)
            rootView.addSubview(repeatTitle)

            let repeatLabel = repeatRule.map { model.repeatSummary(for: $0) } ?? model.text("不重复")
            let repeatBtn = makeTextButton(
                title: repeatLabel,
                size: 12,
                weight: repeatRule != nil ? .medium : .regular,
                color: repeatRule != nil ? DotistDesign.accent : DotistDesign.muted,
                hoverColor: repeatRule != nil ? DotistDesign.accent : DotistDesign.ink
            ) { [weak self] in
                guard let self else { return }
                self.showRepeatMenu(anchor: self.rootView.subviews.first { $0.accessibilityIdentifier() == "schedule-repeat-btn" } ?? self.rootView)
            }
            repeatBtn.setAccessibilityIdentifier("schedule-repeat-btn")
            let repW = min(200, ceil(repeatBtn.intrinsicContentSize.width))
            repeatBtn.frame = CGRect(x: rightEdge - repW, y: y + (rowH - 22) / 2, width: repW, height: 22)
            rootView.addSubview(repeatBtn)
            y += rowH

            if customRepeatExpanded, let rule = repeatRule {
                y = buildCustomRepeatSection(startY: y + 4, pad: pad, contentW: contentW, rule: rule)
            }
        }

        return y
    }

    private func buildCustomRepeatSection(startY: CGFloat, pad: CGFloat, contentW: CGFloat, rule: TaskRecurrence) -> CGFloat {
        var y = startY
        let rightEdge = 344 - pad
        let rowH: CGFloat = 26

        // Interval + Frequency Row
        let everyLbl = OpticalTextView(title: model.text("每"), size: 12, language: model.language, color: DotistDesign.muted)
        let everyW = ceil(everyLbl.intrinsicContentSize.width)
        everyLbl.frame = CGRect(x: pad + 20, y: y, width: everyW, height: rowH)
        rootView.addSubview(everyLbl)

        let minusBtn = makeSymbolButton(name: "minus", size: 10, label: "-") { [weak self] in
            guard let self, var next = self.repeatRule else { return }
            next.interval = max(1, next.interval - 1)
            self.applyRepeatRule(next, keepCustomExpanded: true)
        }
        minusBtn.setAccessibilityIdentifier("schedule-repeat-interval-minus")
        minusBtn.frame = CGRect(x: everyLbl.frame.maxX + 6, y: y + 3, width: 20, height: 20)
        rootView.addSubview(minusBtn)

        let countLbl = OpticalTextView(title: "\(rule.interval)", size: 12, weight: .medium, language: model.language, color: DotistDesign.ink)
        countLbl.alignment = .center
        countLbl.frame = CGRect(x: minusBtn.frame.maxX + 2, y: y, width: 26, height: rowH)
        rootView.addSubview(countLbl)

        let plusBtn = makeSymbolButton(name: "plus", size: 10, label: "+") { [weak self] in
            guard let self, var next = self.repeatRule else { return }
            next.interval = min(365, next.interval + 1)
            self.applyRepeatRule(next, keepCustomExpanded: true)
        }
        plusBtn.setAccessibilityIdentifier("schedule-repeat-interval-plus")
        plusBtn.frame = CGRect(x: countLbl.frame.maxX + 2, y: y + 3, width: 20, height: 20)
        rootView.addSubview(plusBtn)

        let unitTitle = frequencyUnitLabel(rule.frequency)
        let freqBtn = makeTextButton(
            title: unitTitle,
            size: 12,
            weight: .medium,
            color: DotistDesign.accent,
            hoverColor: DotistDesign.accent
        ) { [weak self] in
            guard let self else { return }
            self.showFrequencyUnitMenu(anchor: self.rootView.subviews.first { $0.accessibilityIdentifier() == "schedule-repeat-unit-btn" } ?? self.rootView)
        }
        freqBtn.setAccessibilityIdentifier("schedule-repeat-unit-btn")
        let fw = ceil(freqBtn.intrinsicContentSize.width)
        freqBtn.frame = CGRect(x: plusBtn.frame.maxX + 6, y: y + 2, width: fw, height: 22)
        rootView.addSubview(freqBtn)
        y += rowH + 4

        // Weekday selector when weekly
        if rule.frequency == .weekly {
            let days: [(Int, String)] = [(2, "一"), (3, "二"), (4, "三"), (5, "四"), (6, "五"), (7, "六"), (1, "日")]
            let selectedDays = Set(rule.weekdays ?? [])
            let btnW: CGFloat = 34
            let gap: CGFloat = 4
            var wx = pad + 20
            for (weekday, key) in days {
                let isSelected = selectedDays.contains(weekday)
                let btn = DotistPlainButton()
                btn.title = ""
                btn.pressedCornerRadius = 11
                btn.pressScale = DotistButtonFeedback.defaultPressScale
                btn.feedbackStyle = .subtle
                btn.wantsLayer = true
                if isSelected {
                    btn.layer?.backgroundColor = DotistDesign.resolve(DotistDesign.accent, opacity: 0.16, in: rootView.effectiveAppearance)
                    btn.layer?.cornerRadius = 11
                    btn.layer?.cornerCurve = .continuous
                }
                let lbl = OpticalTextView(
                    title: model.text(key),
                    size: 11,
                    weight: isSelected ? .semibold : .regular,
                    language: model.language,
                    color: isSelected ? DotistDesign.accent : DotistDesign.muted
                )
                lbl.alignment = .center
                lbl.autoresizingMask = [.width, .height]
                btn.addSubview(lbl)
                btn.setAccessibilityLabel(model.text(key))
                btn.setAccessibilityIdentifier("schedule-repeat-weekday-\(weekday)")
                btn.onAction = { [weak self] in
                    guard let self, var next = self.repeatRule else { return }
                    var set = Set(next.weekdays ?? [])
                    if set.contains(weekday) { set.remove(weekday) } else { set.insert(weekday) }
                    next.weekdays = set.isEmpty ? nil : set.sorted()
                    self.applyRepeatRule(next, keepCustomExpanded: true)
                }
                btn.frame = CGRect(x: wx, y: y + 2, width: btnW, height: 22)
                rootView.addSubview(btn)
                wx += btnW + gap
            }
            y += rowH + 4
        }

        // Anchor toggle row
        let anchorLbl = OpticalTextView(title: model.text("重复基准"), size: 11, language: model.language, color: DotistDesign.muted)
        let anchorW = ceil(anchorLbl.intrinsicContentSize.width)
        anchorLbl.frame = CGRect(x: pad + 20, y: y, width: anchorW, height: rowH)
        rootView.addSubview(anchorLbl)

        let completionBtn = makeTextButton(
            title: model.text("按完成日期"),
            size: 11,
            weight: rule.anchor == .completion ? .semibold : .regular,
            color: rule.anchor == .completion ? DotistDesign.accent : DotistDesign.muted,
            hoverColor: rule.anchor == .completion ? DotistDesign.accent : DotistDesign.ink
        ) { [weak self] in
            guard let self, var next = self.repeatRule else { return }
            next.anchor = .completion
            self.applyRepeatRule(next, keepCustomExpanded: true)
        }
        completionBtn.setAccessibilityIdentifier("schedule-repeat-anchor-completion")
        let compW = ceil(completionBtn.intrinsicContentSize.width)
        completionBtn.frame = CGRect(x: rightEdge - compW, y: y + 2, width: compW, height: 22)
        rootView.addSubview(completionBtn)

        let scheduleBtn = makeTextButton(
            title: model.text("按计划日期"),
            size: 11,
            weight: rule.anchor == .schedule ? .semibold : .regular,
            color: rule.anchor == .schedule ? DotistDesign.accent : DotistDesign.muted,
            hoverColor: rule.anchor == .schedule ? DotistDesign.accent : DotistDesign.ink
        ) { [weak self] in
            guard let self, var next = self.repeatRule else { return }
            next.anchor = .schedule
            self.applyRepeatRule(next, keepCustomExpanded: true)
        }
        scheduleBtn.setAccessibilityIdentifier("schedule-repeat-anchor-schedule")
        let schedW = ceil(scheduleBtn.intrinsicContentSize.width)
        scheduleBtn.frame = CGRect(x: completionBtn.frame.minX - 8 - schedW, y: y + 2, width: schedW, height: 22)
        rootView.addSubview(scheduleBtn)

        y += rowH
        return y
    }

    private func frequencyUnitLabel(_ frequency: TaskRecurrence.Frequency) -> String {
        switch frequency {
        case .daily: return model.text("天")
        case .weekdays: return model.text("工作日")
        case .weekly: return model.text("周")
        case .monthly: return model.text("月")
        case .yearly: return model.text("年")
        }
    }

    private func applyReminderPreset(_ value: String?, focusTimePicker: Bool = false) {
        reminderAt = value
        pendingFocusTimePicker = focusTimePicker
        notifyScheduleChange()
        rebuild()
    }

    private func applyRepeatRule(_ rule: TaskRecurrence?, keepCustomExpanded: Bool) {
        repeatRule = rule
        customRepeatExpanded = rule != nil && keepCustomExpanded
        if let rule, rule.anchor == .schedule, start.isEmpty {
            let today = Date().dotistDay
            start = today
            end = today
        }
        notifyScheduleChange()
        rebuild()
    }

    #if DEBUG
    var testScheduleMenuInterceptor: ((NSMenu) -> Void)?
    #endif

    private func showReminderMenu(anchor: NSView) {
        let menu = NSMenu()
        let baseDate = !start.isEmpty ? start : Date().dotistDay
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: Date())!.dotistDay

        let noneItem = ContextMenuActionItem(title: model.text("无")) { [weak self] in
            self?.applyReminderPreset(nil)
        }
        noneItem.state = reminderAt == nil ? .on : .off
        menu.addItem(noneItem)

        let presets: [(String, String, String)] = [
            (model.text("当天 {time}").replacingOccurrences(of: "{time}", with: "09:00"), "\(baseDate)T09:00", "09:00"),
            (model.text("当天 {time}").replacingOccurrences(of: "{time}", with: "18:00"), "\(baseDate)T18:00", "18:00"),
            (model.text("明天 {time}").replacingOccurrences(of: "{time}", with: "09:00"), "\(tomorrow)T09:00", "09:00"),
        ]
        for (title, raw, _) in presets {
            let item = ContextMenuActionItem(title: title) { [weak self] in
                self?.applyReminderPreset(raw)
            }
            item.state = reminderAt == raw ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())
        let customItem = ContextMenuActionItem(title: model.text("自定义时间…")) { [weak self] in
            guard let self else { return }
            let target = self.reminderAt ?? "\(baseDate)T09:00"
            self.applyReminderPreset(target, focusTimePicker: true)
        }
        menu.addItem(customItem)

        #if DEBUG
        if let interceptor = testScheduleMenuInterceptor {
            interceptor(menu)
            return
        }
        #endif
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 4), in: anchor)
    }

    private func showRepeatMenu(anchor: NSView) {
        let menu = NSMenu()
        let noneItem = ContextMenuActionItem(title: model.text("不重复")) { [weak self] in
            self?.applyRepeatRule(nil, keepCustomExpanded: false)
        }
        noneItem.state = repeatRule == nil ? .on : .off
        menu.addItem(noneItem)

        let presets: [(String, TaskRecurrence.Frequency)] = [
            ("每天", .daily),
            ("每个工作日", .weekdays),
            ("每周", .weekly),
            ("每月", .monthly),
            ("每年", .yearly),
        ]
        for (key, freq) in presets {
            let candidate = TaskRecurrence(frequency: freq)
            let item = ContextMenuActionItem(title: model.text(key)) { [weak self] in
                self?.applyRepeatRule(candidate, keepCustomExpanded: false)
            }
            item.state = (!customRepeatExpanded && repeatRule == candidate) ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())
        let customItem = ContextMenuActionItem(title: model.text("自定义…")) { [weak self] in
            guard let self else { return }
            let next = self.repeatRule ?? TaskRecurrence(frequency: .weekly)
            self.applyRepeatRule(next, keepCustomExpanded: true)
        }
        customItem.state = customRepeatExpanded ? .on : .off
        menu.addItem(customItem)

        #if DEBUG
        if let interceptor = testScheduleMenuInterceptor {
            interceptor(menu)
            return
        }
        #endif
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 4), in: anchor)
    }

    private func showFrequencyUnitMenu(anchor: NSView) {
        let menu = NSMenu()
        let units: [TaskRecurrence.Frequency] = [.daily, .weekdays, .weekly, .monthly, .yearly]
        for freq in units {
            let item = ContextMenuActionItem(title: frequencyUnitLabel(freq)) { [weak self] in
                guard let self, var next = self.repeatRule else { return }
                next.frequency = freq
                if freq != .weekly { next.weekdays = nil }
                if freq != .monthly { next.dayOfMonth = nil }
                self.applyRepeatRule(next, keepCustomExpanded: true)
            }
            item.state = repeatRule?.frequency == freq ? .on : .off
            menu.addItem(item)
        }
        #if DEBUG
        if let interceptor = testScheduleMenuInterceptor {
            interceptor(menu)
            return
        }
        #endif
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 4), in: anchor)
    }

    private func handleDaySelect(_ chosen: String) {
        keyboardDate = chosen
        if single {
            start = chosen; end = chosen
            if scheduleConfig != nil {
                syncReminderDate(to: chosen)
                notifyScheduleChange()
                rebuild()
            } else {
                choose(chosen, chosen)
            }
            return
        }
        let from = anchor ?? (NSEvent.modifierFlags.contains(.shift) && !start.isEmpty ? start : nil)
        if let from {
            let s = min(from, chosen), e = max(from, chosen)
            start = s; end = e
            anchor = nil; hover = nil
            choose(s, e)
        } else {
            anchor = chosen
            start = chosen; end = chosen
            choose(chosen, chosen)
        }
        rebuild()
    }

    private func makeTextButton(
        title: String,
        size: CGFloat,
        weight: NSFont.Weight,
        color: NSColor,
        hoverColor: NSColor? = nil,
        action: @escaping () -> Void
    ) -> CalendarTextButton {
        let btn = CalendarTextButton(
            title: title,
            size: size,
            weight: weight,
            color: color,
            hoverColor: hoverColor ?? DotistDesign.ink,
            language: model.language
        )
        btn.onAction = action
        btn.setAccessibilityLabel(title)
        return btn
    }

    private func makeSymbolButton(name: String, size: CGFloat, label: String, action: @escaping () -> Void) -> DotistPlainButton {
        let btn = DotistPlainButton()
        btn.title = ""
        btn.pressedCornerRadius = 12
        btn.pressScale = DotistButtonFeedback.defaultPressScale
        btn.feedbackStyle = .luminous
        let sym = OpticalSymbolView(name: name, size: size, weight: .medium, color: DotistDesign.muted)
        sym.autoresizingMask = [.width, .height]
        btn.addSubview(sym)
        btn.onHoverChange = { hovering in
            sym.tintColor = hovering ? DotistDesign.ink : DotistDesign.muted
        }
        btn.onAction = action
        btn.setAccessibilityLabel(label)
        return btn
    }

    private final class CalendarTextButton: DotistPlainButton {
        private let labelView: OpticalTextView
        private let restingColor: NSColor
        private let hoveredColor: NSColor

        init(title: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, hoverColor: NSColor, language: String) {
            self.restingColor = color
            self.hoveredColor = hoverColor
            self.labelView = OpticalTextView(title: title, size: size, weight: weight, language: language, color: color)
            super.init(frame: .zero)
            self.title = ""
            self.feedbackOutset = CGSize(width: 6, height: 1)
            self.pressedCornerRadius = 12
            self.layer?.masksToBounds = false
            self.pressScale = DotistButtonFeedback.defaultPressScale
            self.feedbackStyle = .subtle
            labelView.autoresizingMask = [.width, .height]
            addSubview(labelView)
            onHoverChange = { [weak self] hovering in
                guard let self else { return }
                self.labelView.textColor = hovering ? self.hoveredColor : self.restingColor
            }
            let size = intrinsicContentSize
            self.frame = CGRect(origin: .zero, size: size)
        }

        required init?(coder: NSCoder) { nil }

        override var intrinsicContentSize: NSSize {
            let sz = labelView.intrinsicContentSize
            return NSSize(width: ceil(sz.width) + 4, height: max(22, ceil(sz.height)))
        }
    }

    private final class CalendarDayButton: DotistPlainButton {
        let iso: String
        var onSelect: ((String) -> Void)?
        var onHover: ((Bool) -> Void)?
        var onMove: ((Int) -> Void)?
        var onEscape: (() -> Void)?
        private let labelView: OpticalTextView
        private let rangeBand = CALayer()
        private let selectedPill = CALayer()
        private let isDaySelected: Bool
        private let isRangeEndpoint: Bool
        private let connectsLeft: Bool
        private let connectsRight: Bool

        init(
            dayNumber: String,
            iso: String,
            weight: NSFont.Weight,
            color: NSColor,
            language: String,
            selected: Bool,
            isRangeEndpoint: Bool,
            connectsLeft: Bool,
            connectsRight: Bool,
            axLabel: String,
            axValue: String
        ) {
            self.iso = iso
            self.isDaySelected = selected
            self.isRangeEndpoint = isRangeEndpoint
            self.connectsLeft = connectsLeft
            self.connectsRight = connectsRight
            self.labelView = OpticalTextView(title: dayNumber, size: 12, weight: weight, language: language, color: color)
            super.init(frame: .zero)
            self.title = ""
            self.pressedCornerRadius = 12
            self.pressScale = DotistButtonFeedback.defaultPressScale
            self.feedbackStyle = .luminous
            rangeBand.cornerCurve = .continuous
            selectedPill.cornerCurve = .continuous
            layer?.insertSublayer(rangeBand, at: 0)
            layer?.insertSublayer(selectedPill, above: rangeBand)
            labelView.alignment = .center
            labelView.autoresizingMask = [.width, .height]
            addSubview(labelView)
            setAccessibilityLabel(axLabel)
            setAccessibilityValue(axValue)
            setAccessibilitySelected(selected)
            setAccessibilityIdentifier("calendar-day:\(iso)")
            onAction = { [weak self] in
                guard let self else { return }
                self.onSelect?(self.iso)
            }
            onHoverChange = { [weak self] over in
                self?.onHover?(over)
            }
            updateSelectedAppearance()
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateSelectedAppearance()
        }

        override func layout() {
            super.layout()
            let pillSize = min(bounds.width - 8, bounds.height - 4)
            let pillY = (bounds.height - pillSize) / 2
            let pillX = (bounds.width - pillSize) / 2
            DotistMotion.disableActions {
                selectedPill.frame = CGRect(x: pillX, y: pillY, width: pillSize, height: pillSize)
                selectedPill.cornerRadius = pillSize / 2

                if isDaySelected && (connectsLeft || connectsRight) {
                    let leftX: CGFloat = connectsLeft ? 0 : (isRangeEndpoint ? bounds.midX : pillX)
                    let rightX: CGFloat = connectsRight ? bounds.width : (isRangeEndpoint ? bounds.midX : pillX + pillSize)
                    rangeBand.frame = CGRect(x: leftX, y: pillY, width: max(0, rightX - leftX), height: pillSize)
                    var corners: CACornerMask = []
                    if !connectsLeft && !isRangeEndpoint {
                        corners.formUnion([.layerMinXMinYCorner, .layerMinXMaxYCorner])
                    }
                    if !connectsRight && !isRangeEndpoint {
                        corners.formUnion([.layerMaxXMinYCorner, .layerMaxXMaxYCorner])
                    }
                    rangeBand.maskedCorners = corners
                    rangeBand.cornerRadius = corners.isEmpty ? 0 : pillSize / 2
                    rangeBand.isHidden = false
                } else {
                    rangeBand.isHidden = true
                }
            }
        }

        private func updateSelectedAppearance() {
            DotistMotion.disableActions {
                if isRangeEndpoint {
                    selectedPill.backgroundColor = DotistDesign.resolve(DotistDesign.accent, opacity: 0.92, in: effectiveAppearance)
                } else if isDaySelected && !connectsLeft && !connectsRight {
                    selectedPill.backgroundColor = DotistDesign.resolve(DotistDesign.accent, opacity: 0.14, in: effectiveAppearance)
                } else {
                    selectedPill.backgroundColor = NSColor.clear.cgColor
                }
                rangeBand.backgroundColor = isDaySelected
                    ? DotistDesign.resolve(DotistDesign.accent, opacity: 0.14, in: effectiveAppearance)
                    : NSColor.clear.cgColor
            }
        }

        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 123: onMove?(-1)
            case 124: onMove?(1)
            case 126: onMove?(-7)
            case 125: onMove?(7)
            case 53: onEscape?()
            case 36, 49: onSelect?(iso)
            default: super.keyDown(with: event)
            }
        }
    }

    private final class ScheduleTimePicker: NSDatePicker {
        private let onChange: (Int, Int) -> Void
        private var lastHour: Int
        private var lastMinute: Int

        init(hour: Int, minute: Int, locale: Locale, onChange: @escaping (Int, Int) -> Void) {
            self.onChange = onChange
            self.lastHour = hour
            self.lastMinute = minute
            super.init(frame: CGRect(x: 0, y: 0, width: 62, height: 22))
            datePickerStyle = .textField
            datePickerElements = .hourMinute
            isBezeled = false
            isBordered = false
            drawsBackground = false
            focusRingType = .none
            font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            textColor = DotistDesign.accent
            calendar = Calendar.current
            self.locale = locale
            var components = Calendar.current.dateComponents([.year, .month, .day], from: Date())
            components.hour = hour
            components.minute = minute
            components.second = 0
            dateValue = Calendar.current.date(from: components) ?? Date()
            target = self
            action = #selector(handleChanged)
        }

        required init?(coder: NSCoder) { nil }

        @objc private func handleChanged() {
            let comps = Calendar.current.dateComponents([.hour, .minute], from: dateValue)
            let h = comps.hour ?? lastHour
            let m = comps.minute ?? lastMinute
            guard h != lastHour || m != lastMinute else { return }
            lastHour = h
            lastMinute = m
            onChange(h, m)
        }
    }
}
