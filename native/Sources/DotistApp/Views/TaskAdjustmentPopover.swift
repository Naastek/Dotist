import AppKit
import Combine
import DotistCore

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

    private var dateRangeCommitInFlight = false
    private var inFlightDateRequest: (start: String?, due: String?)?
    private var pendingDateRangeRetry = false
    private var titleCommitInFlight: String?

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
            guard let live = try store.task(id: taskID) else { return }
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
            let live = try store.task(id: taskID)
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

        cancellable = model.$tasks
            .dropFirst()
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
            onSubmitRange?()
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
}
