import AppKit
import DotistCore
import QuartzCore

extension ViewsWindowView {
    func buildGanttView(width: CGFloat, narrow: Bool) -> NSView {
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

        let navBar = buildPeriodNavBar(
            options: [("week", model.text("周")), ("month", model.text("月"))],
            selection: ganttScale,
            onSelectScale: { [weak self] value in
                self?.ganttScale = value
                self?.rebuildContent(animated: true)
            },
            onPrevious: { [weak self] in
                guard let self else { return }
                self.ganttAnchor = self.ganttScale == "week" ? self.day(self.ganttAnchor, -7) : self.calendar.date(byAdding: .month, value: -1, to: self.ganttAnchor)!
                self.rebuildContent(animated: true)
            },
            onToday: { [weak self] in
                self?.ganttAnchor = Date()
                self?.rebuildContent(animated: true)
            },
            onNext: { [weak self] in
                guard let self else { return }
                self.ganttAnchor = self.ganttScale == "week" ? self.day(self.ganttAnchor, 7) : self.calendar.date(byAdding: .month, value: 1, to: self.ganttAnchor)!
                self.rebuildContent(animated: true)
            }
        )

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
                gName.configure(title: model.groupDisplayName(group.id), size: 13, weight: .semibold, serif: false, language: model.language, color: DotistDesign.ink)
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
                    let gLbl = makeLabel(model.groupDisplayName(group.id), size: 12, weight: .semibold, serif: false, color: DotistDesign.ink)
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

            let rule = RuleLineView(alpha: 1.0)
            rule.frame = CGRect(x: 0, y: rowH - 1, width: contentW, height: 1)
            rowView.addSubview(rule)

            root.addSubview(rowView)
            y += rowH
        }
        return y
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
