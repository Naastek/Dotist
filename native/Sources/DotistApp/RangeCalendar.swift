import AppKit
import Combine
import DotistCore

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
        clear: (() -> Void)? = nil
    ) {
        self.model = model
        self.start = start
        self.end = end
        self.single = single
        self.choose = choose
        self.close = close
        self.clear = clear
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
            DispatchQueue.main.async { [weak self] in self?.rebuild() }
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
                weight: selected ? .medium : .regular,
                color: selected ? DotistDesign.ink : DotistDesign.faint
            ) { [weak self] in
                guard let self else { return }
                self.anchor = nil; self.hover = nil
                self.start = from; self.end = to
                self.choose(from, to)
                if !self.single { self.rebuild() }
            }
            let w = ceil(btn.intrinsicContentSize.width)
            btn.frame = CGRect(x: qx, y: y, width: w, height: 22)
            rootView.addSubview(btn)
            qx += w + 12
        }
        if let clear, !start.isEmpty {
            let btn = makeTextButton(title: model.text("清除"), size: 12, weight: .regular, color: DotistDesign.muted) {
                clear()
            }
            let w = ceil(btn.intrinsicContentSize.width)
            btn.frame = CGRect(x: qx, y: y, width: w, height: 22)
            rootView.addSubview(btn)
        }
        y += 22 + 8

        // Row 2: Month navigation
        let prevBtn = makeSymbolButton(name: "chevron.left", size: 11, label: model.text("上个月")) { [weak self] in
            guard let self else { return }
            self.month = self.calendar.date(byAdding: .month, value: -1, to: self.firstOfMonth)!
            self.rebuild()
        }
        prevBtn.frame = CGRect(x: pad, y: y, width: 22, height: 28)
        rootView.addSubview(prevBtn)

        let monthLabel = OpticalTextView(title: format(month, "yyyyMMMM"), size: 14, weight: .semibold, language: model.language, color: DotistDesign.ink)
        monthLabel.frame = CGRect(x: pad + 26, y: y, width: 180, height: 28)
        rootView.addSubview(monthLabel)

        let nextBtn = makeSymbolButton(name: "chevron.right", size: 11, label: model.text("下个月")) { [weak self] in
            guard let self else { return }
            self.month = self.calendar.date(byAdding: .month, value: 1, to: self.firstOfMonth)!
            self.rebuild()
        }
        nextBtn.frame = CGRect(x: 344 - pad - 22, y: y, width: 22, height: 28)
        rootView.addSubview(nextBtn)

        let todayBtn = makeTextButton(title: model.text("今天"), size: 12, weight: .regular, color: DotistDesign.ink) { [weak self] in
            guard let self else { return }
            self.month = Date()
            self.rebuild()
        }
        let todayW = ceil(todayBtn.intrinsicContentSize.width)
        todayBtn.frame = CGRect(x: nextBtn.frame.minX - 8 - todayW, y: y, width: todayW, height: 28)
        rootView.addSubview(todayBtn)
        y += 28 + 8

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
                let edge = iso == previewStart || iso == previewEnd
                let inMonth = calendar.isDate(date, equalTo: month, toGranularity: .month)
                let color: NSColor = selected ? DotistDesign.accent
                    : !inMonth ? DotistDesign.faint
                    : (iso == todayISO || marks.contains(iso)) ? DotistDesign.ink : DotistDesign.muted

                let dayBtn = CalendarDayButton(
                    dayNumber: "\(calendar.component(.day, from: date))",
                    iso: iso,
                    weight: (edge || iso == todayISO) ? .semibold : .regular,
                    color: color,
                    language: model.language,
                    selected: selected,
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

        if !single {
            y += 8
            let hint = OpticalTextView(
                title: model.text(anchor == nil ? "点一天，再点另一天可选范围；按住 Shift 点击也能延伸。" : "再点一天，选出结束日期。"),
                size: 11, language: model.language, color: DotistDesign.muted
            )
            hint.lineLimit = 2
            hint.frame = CGRect(x: pad, y: y, width: contentW, height: 28)
            rootView.addSubview(hint)
            y += 28 + 6

            let doneBtn = makeTextButton(title: model.text("完成"), size: 12, weight: .medium, color: DotistDesign.accent) { [weak self] in
                self?.close()
            }
            let dw = ceil(doneBtn.intrinsicContentSize.width)
            doneBtn.frame = CGRect(x: 344 - pad - dw, y: y, width: dw, height: 24)
            rootView.addSubview(doneBtn)
            y += 24
        }

        y += pad
        preferredContentSize = NSSize(width: 344, height: y)
        rootView.frame = CGRect(origin: .zero, size: preferredContentSize)
    }

    private func handleDaySelect(_ chosen: String) {
        keyboardDate = chosen
        if single {
            start = chosen; end = chosen
            choose(chosen, chosen)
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

    private func makeTextButton(title: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, action: @escaping () -> Void) -> DotistPlainButton {
        let btn = DotistPlainButton()
        btn.title = ""
        let lbl = OpticalTextView(title: title, size: size, weight: weight, language: model.language, color: color)
        lbl.autoresizingMask = [.width, .height]
        btn.addSubview(lbl)
        btn.onAction = action
        btn.setAccessibilityLabel(title)
        let w = ceil(lbl.intrinsicContentSize.width)
        btn.frame = CGRect(x: 0, y: 0, width: w, height: 22)
        return btn
    }

    private func makeSymbolButton(name: String, size: CGFloat, label: String, action: @escaping () -> Void) -> DotistPlainButton {
        let btn = DotistPlainButton()
        btn.title = ""
        let sym = OpticalSymbolView(name: name, size: size, weight: .regular, color: DotistDesign.muted)
        sym.autoresizingMask = [.width, .height]
        btn.addSubview(sym)
        btn.onAction = action
        btn.setAccessibilityLabel(label)
        return btn
    }

    private final class CalendarDayButton: DotistPlainButton {
        let iso: String
        var onSelect: ((String) -> Void)?
        var onHover: ((Bool) -> Void)?
        var onMove: ((Int) -> Void)?
        var onEscape: (() -> Void)?
        private let labelView: OpticalTextView

        init(dayNumber: String, iso: String, weight: NSFont.Weight, color: NSColor, language: String, selected: Bool, axLabel: String, axValue: String) {
            self.iso = iso
            self.labelView = OpticalTextView(title: dayNumber, size: 12, weight: weight, language: language, color: color)
            super.init(frame: .zero)
            self.title = ""
            labelView.alignment = .center
            labelView.autoresizingMask = [.width, .height]
            addSubview(labelView)
            setAccessibilityLabel(axLabel)
            setAccessibilityValue(axValue)
            setAccessibilitySelected(selected)
            onAction = { [weak self] in
                guard let self else { return }
                self.onSelect?(self.iso)
            }
            onHoverChange = { [weak self] over in
                self?.onHover?(over)
            }
        }

        required init?(coder: NSCoder) { nil }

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
}
