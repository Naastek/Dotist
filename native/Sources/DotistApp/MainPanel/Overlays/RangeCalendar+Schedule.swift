import AppKit
import DotistCore

extension RangeCalendarViewController {
    var currentDueDate: String? {
        start.isEmpty ? nil : start
    }

    func notifyScheduleChange() {
        scheduleConfig?.onScheduleChange(currentDueDate, reminderAt, repeatRule)
    }

    func syncReminderDate(to newDate: String) {
        guard let raw = reminderAt, let parsed = TaskReminder(rawValue: raw) else { return }
        reminderAt = TaskReminder(date: newDate, hour: parsed.hour, minute: parsed.minute)?.rawValue ?? raw
    }

    func buildScheduleSection(startY: CGFloat, pad: CGFloat, contentW: CGFloat, config: TaskScheduleConfig) -> CGFloat {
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
            ) {}
            presetBtn.onAction = { [weak self, weak presetBtn] in
                guard let self else { return }
                self.showReminderMenu(anchor: presetBtn ?? self.rootView)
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
            ) {}
            reminderBtn.onAction = { [weak self, weak reminderBtn] in
                guard let self else { return }
                self.showReminderMenu(anchor: reminderBtn ?? self.rootView)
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
            ) {}
            repeatBtn.onAction = { [weak self, weak repeatBtn] in
                guard let self else { return }
                self.showRepeatMenu(anchor: repeatBtn ?? self.rootView)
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
        ) {}
        freqBtn.onAction = { [weak self, weak freqBtn] in
            guard let self else { return }
            self.showFrequencyUnitMenu(anchor: freqBtn ?? self.rootView)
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

    private func presentScheduleMenu(_ menu: NSMenu, anchor: NSView) {
        #if DEBUG
        if let interceptor = testScheduleMenuInterceptor {
            interceptor(menu)
            return
        }
        #endif
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 4), in: anchor)
    }

    private func showReminderMenu(anchor: NSView) {
        let menu = NSMenu()
        let baseDate = !start.isEmpty ? start : Date().dotistDay
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: Date())!.dotistDay

        let noneItem = ContextMenuActionItem(title: model.text("无")) { [weak self] in
            self?.applyReminderPreset(nil)
        }
        noneItem.state = reminderAt == nil ? .on : .off
        menu.addItem(noneItem)

        let presets: [(String, String)] = [
            (model.text("当天 {time}").replacingOccurrences(of: "{time}", with: "09:00"), "\(baseDate)T09:00"),
            (model.text("当天 {time}").replacingOccurrences(of: "{time}", with: "18:00"), "\(baseDate)T18:00"),
            (model.text("明天 {time}").replacingOccurrences(of: "{time}", with: "09:00"), "\(tomorrow)T09:00"),
        ]
        for (title, raw) in presets {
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

        presentScheduleMenu(menu, anchor: anchor)
    }

    private func showRepeatMenu(anchor: NSView) {
        let menu = NSMenu()
        let noneItem = ContextMenuActionItem(title: model.text("不重复")) { [weak self] in
            self?.applyRepeatRule(nil, keepCustomExpanded: false)
        }
        noneItem.state = repeatRule == nil ? .on : .off
        menu.addItem(noneItem)

        for freq in TaskRecurrence.Frequency.allCases {
            let candidate = TaskRecurrence(frequency: freq)
            let item = ContextMenuActionItem(title: model.text(freq.presetLabelKey)) { [weak self] in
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

        presentScheduleMenu(menu, anchor: anchor)
    }

    private func showFrequencyUnitMenu(anchor: NSView) {
        let menu = NSMenu()
        for freq in TaskRecurrence.Frequency.allCases {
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
        presentScheduleMenu(menu, anchor: anchor)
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
