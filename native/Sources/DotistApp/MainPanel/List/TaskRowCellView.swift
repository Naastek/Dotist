import AppKit
import DotistCore
import QuartzCore

@MainActor
final class TaskRowCellView: NSTableCellView {
    private weak var panel: MainPanelView?
    private var rowInfo: TaskListRowFrame?

    let contentArea = FlippedView()
    private let bgLayer = CALayer()
    private let placeholderFillLayer = CALayer()
    private let placeholderBorderLayer = CAShapeLayer()

    private let checkmark = TaskCheckmarkView()
    private let titleClipView = FlippedView()
    private let titleFadeMask = CAGradientLayer()
    private let titleLabel = OpticalTextView(title: "", size: 13, weight: .regular, language: "en", color: DotistDesign.ink)
    private var tagButtons: [DotistPlainButton] = []

    private let metadataContainer = FlippedView()
    private let focusButton = DotistPlainButton()
    private let focusGlyph = OpticalSymbolView(name: "scope", size: 11.5, weight: .semibold, color: DotistDesign.accent)
    private let todayFocusButton = DotistPlainButton()
    private let todayFocusGlyph = OpticalSymbolView(name: "star.fill", size: 10.5, weight: .semibold, color: DotistDesign.accent)
    private let yesterdayFocusLabel = OpticalTextView(title: "", size: 11.5, weight: .medium, language: "en", color: DotistDesign.accent)
    private let dueButton = DotistPlainButton()
    private let overdueGlyph = OpticalSymbolView(name: "exclamationmark.circle.fill", size: 10, weight: .medium, color: DotistDesign.danger)
    private let repeatGlyph = OpticalSymbolView(name: "repeat", size: 10.5, weight: .regular, color: DotistDesign.muted)
    private let reminderGlyph = OpticalSymbolView(name: "bell.fill", size: 10.5, weight: .regular, color: DotistDesign.muted)
    private let dueLabel = OpticalTextView(title: "", size: 12, language: "en", color: DotistDesign.muted)
    private let groupLabel = OpticalTextView(title: "", size: 12, weight: .semibold, serif: false, language: "en", color: DotistDesign.faint)
    private let progressLabel = OpticalTextView(title: "", size: 12, language: "en", color: DotistDesign.faint)

    private let actionsContainer = FlippedView()
    private let focusActionBtn = DotistPlainButton()
    private let focusActionGlyph = OpticalSymbolView(name: "scope", size: 12, weight: .medium, color: DotistDesign.muted)
    private let addSubtaskBtn = DotistPlainButton()
    private let pickDueBtn = DotistPlainButton()
    private let deferTodayBtn = DotistPlainButton()
    private let deleteBtn = DotistPlainButton()

    private var inlineEditor: TaskEditorView?
    var hasActiveInlineEditor: Bool { inlineEditor != nil }
    func focusInlineEditor() { inlineEditor?.focus() }
    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var paintOnly = false
    private var collapseFraction: CGFloat = 1

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        setAccessibilityElement(true)
        setAccessibilityRole(.group)

        contentArea.wantsLayer = true
        contentArea.layer?.masksToBounds = false
        addSubview(contentArea)

        bgLayer.cornerRadius = 6
        bgLayer.cornerCurve = .continuous
        contentArea.layer?.addSublayer(bgLayer)

        placeholderFillLayer.cornerRadius = 6
        placeholderFillLayer.cornerCurve = .continuous
        placeholderFillLayer.isHidden = true
        contentArea.layer?.addSublayer(placeholderFillLayer)

        placeholderBorderLayer.fillColor = NSColor.clear.cgColor
        placeholderBorderLayer.lineWidth = 1
        placeholderBorderLayer.lineDashPattern = [3, 2]
        placeholderBorderLayer.isHidden = true
        contentArea.layer?.addSublayer(placeholderBorderLayer)

        contentArea.addSubview(checkmark)

        titleClipView.wantsLayer = true
        titleClipView.layer?.masksToBounds = true
        titleClipView.addSubview(titleLabel)
        contentArea.addSubview(titleClipView)

        focusButton.title = ""
        focusButton.feedbackStyle = .luminous
        focusButton.pressedCornerRadius = 9
        focusButton.pressScale = DotistButtonFeedback.defaultPressScale
        focusButton.isHidden = true
        focusButton.setAccessibilityIdentifier("task-focus-indicator")
        focusGlyph.autoresizingMask = [.width, .height]
        focusButton.addSubview(focusGlyph)

        todayFocusButton.title = ""
        todayFocusButton.feedbackStyle = .luminous
        todayFocusButton.pressedCornerRadius = 9
        todayFocusButton.pressScale = DotistButtonFeedback.defaultPressScale
        todayFocusButton.isHidden = true
        todayFocusButton.setAccessibilityIdentifier("task-today-focus-indicator")
        todayFocusGlyph.autoresizingMask = [.width, .height]
        todayFocusButton.addSubview(todayFocusGlyph)

        dueButton.title = ""
        dueButton.feedbackStyle = .luminous
        dueButton.feedbackOutset = CGSize(width: 7, height: 2)
        dueButton.pressedCornerRadius = 12
        dueButton.layer?.masksToBounds = false
        metadataContainer.wantsLayer = true
        metadataContainer.layer?.masksToBounds = false
        overdueGlyph.isHidden = true
        overdueGlyph.setAccessibilityIdentifier("task-overdue-glyph")
        repeatGlyph.isHidden = true
        repeatGlyph.setAccessibilityIdentifier("task-repeat-glyph")
        reminderGlyph.isHidden = true
        reminderGlyph.setAccessibilityIdentifier("task-reminder-glyph")
        yesterdayFocusLabel.isHidden = true
        yesterdayFocusLabel.setAccessibilityIdentifier("task-yesterday-focus")

        dueButton.addSubview(overdueGlyph)
        dueButton.addSubview(repeatGlyph)
        dueButton.addSubview(reminderGlyph)
        dueButton.addSubview(dueLabel)
        metadataContainer.addSubview(focusButton)
        metadataContainer.addSubview(todayFocusButton)
        metadataContainer.addSubview(yesterdayFocusLabel)
        metadataContainer.addSubview(dueButton)
        metadataContainer.addSubview(groupLabel)
        metadataContainer.addSubview(progressLabel)
        contentArea.addSubview(metadataContainer)

        focusActionBtn.title = ""
        focusActionBtn.pressedCornerRadius = 11
        focusActionBtn.pressScale = DotistButtonFeedback.defaultPressScale
        focusActionBtn.feedbackStyle = .luminous
        focusActionGlyph.autoresizingMask = [.width, .height]
        focusActionBtn.addSubview(focusActionGlyph)
        focusActionBtn.setAccessibilityIdentifier("task-focus-action")

        setupActionButton(addSubtaskBtn, symbol: "plus")
        setupActionButton(deleteBtn, symbol: "xmark")
        setupActionButton(pickDueBtn, symbol: "calendar")
        setupActionButton(deferTodayBtn, symbol: "sun.max", color: DotistDesign.accent)
        deferTodayBtn.isHidden = true
        deferTodayBtn.setAccessibilityIdentifier("task-defer-today")
        actionsContainer.wantsLayer = true
        actionsContainer.layer?.masksToBounds = false
        actionsContainer.alphaValue = 0
        actionsContainer.isHidden = true
        actionsContainer.addSubview(focusActionBtn)
        actionsContainer.addSubview(addSubtaskBtn)
        actionsContainer.addSubview(deleteBtn)
        actionsContainer.addSubview(pickDueBtn)
        actionsContainer.addSubview(deferTodayBtn)
        contentArea.addSubview(actionsContainer)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { !paintOnly }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { !paintOnly }
    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !paintOnly else { return nil }
        guard let result = super.hitTest(point) else { return nil }
        if result === contentArea || result === titleClipView || result === metadataContainer {
            return self
        }
        return result
    }

    override func isAccessibilityElement() -> Bool {
        !paintOnly
    }

    override func accessibilityChildren() -> [Any]? {
        paintOnly ? [] : super.accessibilityChildren()
    }

    func applyCollapsePresentation(paintOnly: Bool, fade: CGFloat, lift: CGFloat = 0) {
        self.paintOnly = paintOnly
        self.collapseFraction = fade
        setAccessibilityElement(!paintOnly)
        setAccessibilityHidden(paintOnly)
        if paintOnly {
            setAccessibilityIdentifier("")
        } else if let taskID = rowInfo?.task.id {
            setAccessibilityIdentifier("task-row:\(taskID)")
        }
        // Keep masksToBounds disabled during staggered cascade collapse so rows fade and lift
        // cleanly at full height without horizontal text slicing.
        layer?.masksToBounds = false
        let baseAlpha: CGFloat = (rowInfo?.context == true) ? 0.5 : 1.0
        alphaValue = baseAlpha * max(0, min(1, fade))
        DotistMotion.disableActions {
            contentArea.layer?.transform = abs(lift) > 0.01
                ? CATransform3DMakeTranslation(0, lift, 0)
                : CATransform3DIdentity
        }
    }

    private func setupActionButton(_ btn: DotistPlainButton, symbol: String, color: NSColor = DotistDesign.muted) {
        btn.title = ""
        btn.pressedCornerRadius = 11
        btn.pressScale = DotistButtonFeedback.defaultPressScale
        btn.feedbackStyle = .luminous
        let sym = OpticalSymbolView(name: symbol, size: 11, color: color)
        sym.autoresizingMask = [.width, .height]
        btn.addSubview(sym)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
        paintOnly = false
        collapseFraction = 1
        setAccessibilityElement(true)
        setAccessibilityHidden(false)
        layer?.masksToBounds = false
        titleClipView.layer?.mask = nil
        DotistMotion.disableActions {
            contentArea.layer?.transform = CATransform3DIdentity
            bgLayer.backgroundColor = NSColor.clear.cgColor
            placeholderFillLayer.isHidden = true
            placeholderBorderLayer.isHidden = true
            actionsContainer.alphaValue = 0
            actionsContainer.isHidden = true
        }
        inlineEditor?.detachCallbacks()
        inlineEditor?.removeFromSuperview()
        inlineEditor = nil
    }

    func configure(panel: MainPanelView, row: TaskListRowFrame) {
        self.panel = panel
        self.rowInfo = row
        let task = row.task
        let model = panel.model
        let depth = row.depth
        let children = model.children(of: task)
        let isEditing = panel.editingTaskID == task.id
        let isCarried = panel.drag?.carries(task.id, region: row.region) == true
        let selected = panel.selection.value.ids.contains(task.id)
        let focused = window?.firstResponder === self

        setAccessibilityIdentifier("task-row:\(task.id)")
        alphaValue = row.context ? 0.5 : 1.0

        // Checkmark
        checkmark.depth = depth
        checkmark.completed = task.completed
        checkmark.childrenCompleted = children.map(\.completed)
        checkmark.emphasized = selected || focused || panel.drag?.target?.parentID == task.id
        checkmark.setAccessibilityLabel(model.text(task.completed ? "恢复 {title}" : "完成 {title}").replacingOccurrences(of: "{title}", with: task.title))
        checkmark.onToggle = { [weak panel] in
            guard let panel else { return }
            if panel.editingTaskID == task.id || panel.draftAfterTaskID == task.id { panel.flushInputsOptimistically() }
            panel.selection.update { $0.clear() }
            panel.model.complete(task)
        }

        // Inline editor vs static title + tags
        if isEditing {
            titleClipView.isHidden = true
            let minH = TaskRowMetrics.height(depth, titleHeight: 20)
            if let existing = inlineEditor {
                existing.minRowHeight = minH
            } else {
                let ed = TaskEditorView(
                    text: panel.editedTitle,
                    font: DotistDesign.nativeFont(13, language: model.language),
                    label: model.text("任务内容"),
                    minRowHeight: minH,
                    restrictHitTestToText: true
                )
                ed.onTextChange = { [weak panel] text in panel?.editedTitle = text }
                ed.onHeightChange = { [weak panel] h in
                    guard let panel else { return }
                    panel.editHeight = h
                    panel.taskTableView.noteHeightOfRows(withIndexesChanged: IndexSet(0..<panel.presentedEntries.count))
                }
                ed.onCaretMove = { [weak panel] in panel?.checkpointEditingForCaretMove(for: task.id) }
                ed.onCommit = { [weak panel] in
                    guard let panel else { return }
                    _ = panel.settleEditing(for: task.id, sealHistory: true, restorePendingDraft: false)
                    panel.startDraft(after: task)
                }
                ed.onCancel = { [weak panel] in
                    panel?.cancelEditing()
                }
                ed.onIndent = { [weak panel] reverse in
                    panel?.indentEditingTask(task.id, reverse: reverse)
                }
                ed.onBlur = { [weak panel] in
                    guard let panel, panel.activePopoverKind != .taskDue(task.id) else { return }
                    _ = panel.settleEditing(for: task.id, sealHistory: true)
                }
                contentArea.addSubview(ed, positioned: .below, relativeTo: metadataContainer)
                inlineEditor = ed
                ed.focus(atWindowPoint: panel.editClickWindowPoint)
            }
        } else {
            inlineEditor?.detachCallbacks()
            inlineEditor?.removeFromSuperview()
            inlineEditor = nil
            titleClipView.isHidden = isCarried

            let titleParts = model.tags(for: task)
            titleLabel.title = (titleParts?.tags.isEmpty ?? true) ? task.title : (titleParts?.text ?? task.title)
            titleLabel.language = model.language
            titleLabel.weight = selected ? .medium : .regular
            titleLabel.textColor = task.completed ? DotistDesign.faint : focused ? DotistDesign.accent : DotistDesign.ink
            titleLabel.strikethrough = task.completed

            tagButtons.forEach { $0.removeFromSuperview() }
            tagButtons.removeAll()
            for tag in titleParts?.tags ?? [] {
                let active = panel.state.activeTag == tag
                let btn = DotistPlainButton()
                btn.title = ""
                let lbl = OpticalTextView(
                    title: "#" + tag,
                    size: 12,
                    weight: active ? .medium : .regular,
                    language: model.language,
                    color: active ? DotistDesign.ink : DotistDesign.faint
                )
                lbl.autoresizingMask = NSView.AutoresizingMask([.width, .height])
                btn.addSubview(lbl)
                btn.onAction = { [weak panel] in
                    guard let panel else { return }
                    if NSEvent.modifierFlags.intersection([.shift, .command]).isEmpty {
                        panel.state.activeTag = panel.state.activeTag == tag ? nil : tag
                    } else {
                        panel.clickRow(task, edit: false)
                    }
                }
                btn.frame = CGRect(x: 0, y: 0, width: ceil(lbl.intrinsicContentSize.width), height: 20)
                titleClipView.addSubview(btn)
                tagButtons.append(btn)
            }
        }

        // Metadata (kept visible & interactive during inline editing too)
        metadataContainer.isHidden = isCarried
        let isCurrentFocus = model.isFocusedTask(task.id)
        focusButton.isHidden = !isCurrentFocus
        focusGlyph.tintColor = DotistDesign.accent
        if isCurrentFocus {
            focusButton.toolTip = model.text("当前聚焦，点击取消")
            focusButton.setAccessibilityLabel(model.text("当前聚焦，点击取消"))
            focusButton.onAction = { [weak self, weak panel] in
                guard let panel else { return }
                let wasEditing = panel.editingTaskID == task.id
                if wasEditing { panel.checkpointEditingForCaretMove(for: task.id) }
                panel.model.setFocusedTask(nil)
                panel.showNotice("已取消当前聚焦")
                if wasEditing { self?.focusInlineEditor() }
            }
        } else {
            focusButton.toolTip = nil
            focusButton.onAction = nil
        }

        let isTodayFocus = model.isTodayFocusTask(task.id)
        todayFocusButton.isHidden = !isTodayFocus
        todayFocusGlyph.tintColor = DotistDesign.accent
        if isTodayFocus {
            todayFocusButton.toolTip = model.text("今日重点，点击移出")
            todayFocusButton.setAccessibilityLabel(model.text("今日重点，点击移出"))
            todayFocusButton.onAction = { [weak self, weak panel] in
                guard let panel else { return }
                let wasEditing = panel.editingTaskID == task.id
                if wasEditing { panel.checkpointEditingForCaretMove(for: task.id) }
                panel.model.removeFromTodayFocus(task.id)
                panel.showNotice("已移出今日重点")
                if wasEditing { self?.focusInlineEditor() }
            }
        } else {
            todayFocusButton.toolTip = nil
            todayFocusButton.onAction = nil
        }

        let isYesterdayFocus = !task.completed && model.isYesterdayFocusTask(task.id)
        yesterdayFocusLabel.isHidden = !isYesterdayFocus
        if isYesterdayFocus {
            yesterdayFocusLabel.title = model.text("昨日重点")
            yesterdayFocusLabel.language = model.language
            yesterdayFocusLabel.textColor = DotistDesign.accent
        }

        let showDueText = task.dueDate != nil && !row.hideDue
        let parsedReminder = task.parsedReminder
        let parsedRepeat = task.parsedRepeat
        if showDueText || parsedReminder != nil || parsedRepeat != nil {
            dueButton.isHidden = false
            let now = Date()
            let todayISO = now.dotistDay
            let isOverdueDue = !task.completed && (task.dueDate.map { $0 < todayISO } ?? false)
            let isExpiredReminder = !task.completed && (parsedReminder?.fireDate().map { $0 <= now } ?? false)
            let isOverdue = isOverdueDue || isExpiredReminder
            let isPendingReminder = !task.completed && model.notifications.pendingReminderTaskIDs.contains(task.id)
            let metaColor: NSColor
            if isOverdue {
                metaColor = DotistDesign.danger
            } else if task.dueDate == todayISO || isPendingReminder {
                metaColor = DotistDesign.accent
            } else {
                metaColor = DotistDesign.muted
            }

            // Red overdue date text already communicates overdue cleanly; reserve the
            // exclamation badge for expired reminders whose due date is not itself overdue.
            overdueGlyph.isHidden = !(isExpiredReminder && !isOverdueDue)
            overdueGlyph.tintColor = DotistDesign.danger
            repeatGlyph.isHidden = parsedRepeat == nil
            repeatGlyph.tintColor = metaColor
            reminderGlyph.isHidden = parsedReminder == nil
            reminderGlyph.tintColor = metaColor

            // Keep the trailing date compact: when a due date is visible, pair it with the
            // repeat/reminder icon rather than duplicating prose like "每天 · 昨天" (full detail
            // stays in the hover tooltip). Show repeat summary text when no due date is shown.
            let labelText: String
            if showDueText, let due = task.dueDate {
                labelText = model.dueLabel(due)
            } else if let parsedRepeat {
                let repeatText = model.repeatSummary(for: parsedRepeat)
                if let reminder = parsedReminder {
                    labelText = "\(repeatText) · \(reminder.timeString)"
                } else {
                    labelText = repeatText
                }
            } else if let reminder = parsedReminder {
                labelText = reminder.timeString
            } else {
                labelText = ""
            }
            dueLabel.title = labelText
            dueLabel.language = model.language
            dueLabel.textColor = metaColor
            dueLabel.isHidden = labelText.isEmpty

            var tooltipParts: [String] = []
            if isOverdueDue {
                tooltipParts.append(model.text("已逾期"))
            } else if isExpiredReminder {
                tooltipParts.append(model.text("提醒已过期"))
            }
            if let due = task.dueDate { tooltipParts.append(model.dueLabel(due)) }
            if let parsedRepeat { tooltipParts.append(model.repeatSummary(for: parsedRepeat)) }
            if let parsedReminder { tooltipParts.append(model.reminderLabel(parsedReminder.rawValue)) }
            let tooltip = tooltipParts.joined(separator: " · ")
            dueButton.toolTip = tooltip.isEmpty ? nil : tooltip

            if showDueText, let due = task.dueDate {
                let dueStr = model.dueLabel(due)
                dueButton.setAccessibilityLabel(model.text("到期日 {date}，点击修改").replacingOccurrences(of: "{date}", with: dueStr))
            } else {
                dueButton.setAccessibilityLabel(tooltip)
            }
            dueButton.setAccessibilityIdentifier("task-due:\(task.id)")
            dueButton.onAction = { [weak panel, weak dueButton] in
                guard let panel, let dueButton else { return }
                if panel.editingTaskID == task.id { panel.checkpointEditingForCaretMove(for: task.id) }
                panel.openDuePopover(for: task, anchor: dueButton)
            }
        } else {
            dueButton.isHidden = true
            overdueGlyph.isHidden = true
            repeatGlyph.isHidden = true
            reminderGlyph.isHidden = true
            dueLabel.isHidden = true
            dueButton.toolTip = nil
        }

        if row.allTasks, panel.state.groupID == nil, let grp = model.group(for: task) {
            groupLabel.isHidden = false
            groupLabel.title = grp.name
            groupLabel.language = model.language
        } else {
            groupLabel.isHidden = true
        }

        if !children.isEmpty {
            progressLabel.isHidden = false
            let done = children.filter(\.completed).count
            progressLabel.title = "\(done)/\(children.count)"
            progressLabel.language = model.language
            progressLabel.setAccessibilityIdentifier("task-progress:\(task.id)")
            progressLabel.setAccessibilityLabel(
                model.text("子任务 {done}/{total}")
                    .replacingOccurrences(of: "{done}", with: "\(done)")
                    .replacingOccurrences(of: "{total}", with: "\(children.count)")
            )
        } else {
            progressLabel.isHidden = true
        }

        // Hover / editing actions & panel theme hover tint
        let panelTint = model.themeColor(forGroup: panel.state.groupID)
        for btn in [focusButton, todayFocusButton, dueButton, focusActionBtn, addSubtaskBtn, deleteBtn, pickDueBtn, deferTodayBtn] {
            btn.glassTintColor = panelTint
        }

        let canFocus = isCurrentFocus || !task.completed
        focusActionBtn.isHidden = !canFocus
        if canFocus {
            focusActionGlyph.tintColor = isCurrentFocus ? DotistDesign.accent : DotistDesign.muted
            focusActionBtn.onHoverChange = { [weak focusActionGlyph] hovering in
                focusActionGlyph?.tintColor = (isCurrentFocus || hovering) ? DotistDesign.accent : DotistDesign.muted
            }
            let focusTip = model.text(isCurrentFocus ? "取消当前聚焦" : "设为当前聚焦")
            focusActionBtn.toolTip = focusTip
            focusActionBtn.setAccessibilityLabel(focusTip)
            focusActionBtn.onAction = { [weak self, weak panel] in
                guard let panel else { return }
                let wasEditing = panel.editingTaskID == task.id
                if wasEditing { panel.checkpointEditingForCaretMove(for: task.id) }
                let nowFocused = panel.model.toggleFocusedTask(task)
                panel.showNotice(nowFocused ? "已设为当前聚焦" : "已取消当前聚焦")
                if wasEditing { self?.focusInlineEditor() }
            }
        } else {
            focusActionBtn.onHoverChange = nil
            focusActionBtn.toolTip = nil
            focusActionBtn.onAction = nil
        }

        addSubtaskBtn.isHidden = depth >= 4
        addSubtaskBtn.toolTip = model.text("添加子任务")
        addSubtaskBtn.setAccessibilityLabel(model.text("添加子任务 {title}").replacingOccurrences(of: "{title}", with: task.title))
        addSubtaskBtn.onAction = { [weak panel] in
            guard let panel else { return }
            if panel.editingTaskID == task.id {
                _ = panel.settleEditing(for: task.id, sealHistory: true, restorePendingDraft: false)
            }
            panel.startDraft(after: task, asChild: true)
        }

        pickDueBtn.isHidden = task.dueDate != nil || task.parsedReminder != nil || task.parsedRepeat != nil
        pickDueBtn.toolTip = model.text("设置到期日")
        pickDueBtn.setAccessibilityLabel(model.text("设置到期日 {title}").replacingOccurrences(of: "{title}", with: task.title))
        pickDueBtn.onAction = { [weak panel, weak pickDueBtn] in
            guard let panel, let pickDueBtn else { return }
            if panel.editingTaskID == task.id { panel.checkpointEditingForCaretMove(for: task.id) }
            panel.openDuePopover(for: task, anchor: pickDueBtn)
        }

        let isOverdueOpenTask = !task.completed && (task.dueDate.map { $0 < Date().dotistDay } ?? false)
        deferTodayBtn.isHidden = !isOverdueOpenTask
        if isOverdueOpenTask {
            deferTodayBtn.toolTip = model.text("顺延到今天")
            deferTodayBtn.setAccessibilityLabel(model.text("顺延到今天"))
            deferTodayBtn.onAction = { [weak self, weak panel] in
                guard let panel else { return }
                let wasEditing = panel.editingTaskID == task.id
                if wasEditing { panel.checkpointEditingForCaretMove(for: task.id) }
                panel.model.deferTaskToToday(task)
                panel.showNotice("已顺延到今天")
                if wasEditing { self?.focusInlineEditor() }
            }
        } else {
            deferTodayBtn.toolTip = nil
            deferTodayBtn.onAction = nil
        }

        deleteBtn.toolTip = model.text("删除")
        deleteBtn.setAccessibilityLabel(model.text("删除 {title}").replacingOccurrences(of: "{title}", with: task.title))
        deleteBtn.onAction = { [weak panel] in
            guard let panel else { return }
            if panel.editingTaskID == task.id { panel.clearEditing() }
            if panel.draftAfterTaskID == task.id { panel.clearInputs() }
            panel.model.delete(task)
        }

        checkmark.isHidden = isCarried
        refreshVisualState()
        needsLayout = true
        layout()
    }

    func refreshVisualState(focusedOverride: Bool? = nil) {
        guard let panel, let rowInfo else { return }
        let task = rowInfo.task
        let carried = panel.drag?.carries(task.id, region: rowInfo.region) == true
        let selected = panel.selection.value.ids.contains(task.id)
        let focused = focusedOverride ?? (window?.firstResponder === self)
        let isEditing = panel.editingTaskID == task.id
        let isDragging = panel.drag != nil || panel.model.dragId != nil
        let showActions = !carried && !isDragging && (isEditing || isHovered || focused || panel.activePopoverKind == .taskDue(task.id))

        let bgState = TaskRowBackgroundState(hovered: isHovered, selected: selected, editing: isEditing, dragging: isDragging, carried: carried)
        let bgColor = DotistDesign.resolve(DotistDesign.rule, opacity: bgState.opacity, in: effectiveAppearance)

        if DotistMotion.shouldReduceMotion || isDragging {
            DotistMotion.disableActions {
                bgLayer.backgroundColor = bgColor
            }
        } else {
            DotistMotion.animate(duration: 0.1, timing: .easeInEaseOut) {
                self.bgLayer.backgroundColor = bgColor
            }
        }

        if carried {
            placeholderFillLayer.isHidden = false
            placeholderBorderLayer.isHidden = false
            updatePlaceholderGeometry(panel: panel)
        } else {
            placeholderFillLayer.isHidden = true
            placeholderBorderLayer.isHidden = true
        }

        if showActions {
            actionsContainer.isHidden = false
            updateTitleFadeMask(actionsVisible: true)
            DotistMotion.animate(duration: 0.15, timing: .easeOut) {
                self.actionsContainer.animator().alphaValue = 1
            }
        } else {
            if DotistMotion.shouldReduceMotion || window?.isVisible != true || actionsContainer.isHidden {
                DotistMotion.disableActions {
                    actionsContainer.alphaValue = 0
                    actionsContainer.isHidden = true
                }
                updateTitleFadeMask(actionsVisible: false)
            } else {
                // Keep trailing fade mask attached while actions fade out so title text never pops behind buttons.
                DotistMotion.animate(duration: 0.15, timing: .easeOut, changes: {
                    self.actionsContainer.animator().alphaValue = 0
                }, completion: { [weak self] in
                    guard let self, self.actionsContainer.alphaValue < 0.01 else { return }
                    self.actionsContainer.isHidden = true
                    self.updateTitleFadeMask(actionsVisible: false)
                })
            }
        }

        titleLabel.textColor = task.completed ? DotistDesign.faint : focused ? DotistDesign.accent : DotistDesign.ink
        titleLabel.weight = selected ? .medium : .regular
        checkmark.emphasized = selected || focused || panel.drag?.target?.parentID == task.id
    }

    private func updateTitleFadeMask(actionsVisible: Bool) {
        if actionsVisible && !actionsContainer.isHidden {
            let metaW = metadataContainer.frame.width
            let actionW = actionsContainer.frame.width
            TaskTitleFade.updateMask(titleFadeMask, in: titleClipView.bounds, trailingActionWidth: actionW, metadataWidth: metaW)
            titleClipView.layer?.mask = titleFadeMask
        } else {
            titleClipView.layer?.mask = nil
        }
    }

    private func updatePlaceholderGeometry(panel: MainPanelView) {
        let lead = CGFloat(panel.drag?.target?.level ?? 0) * TaskRowMetrics.indent
        // Generous horizontal padding around the circle + full pill radius matching the lifted glass pill.
        let padX: CGFloat = 10
        let padY: CGFloat = 1
        let rect = CGRect(
            x: lead - padX,
            y: padY,
            width: max(28, contentArea.bounds.width - lead + padX * 2),
            height: max(22, contentArea.bounds.height - padY * 2)
        )
        let pillR = rect.height / 2
        DotistMotion.disableActions {
            placeholderFillLayer.frame = rect
            placeholderFillLayer.cornerRadius = pillR
            placeholderFillLayer.backgroundColor = DotistDesign.resolve(DotistDesign.rule, opacity: 0.10, in: effectiveAppearance)
            placeholderBorderLayer.frame = rect
            placeholderBorderLayer.strokeColor = DotistDesign.resolve(DotistDesign.rule, opacity: 0.9, in: effectiveAppearance)
            placeholderBorderLayer.path = DotistContinuousPath.roundedRect(
                in: CGRect(origin: .zero, size: rect.size).insetBy(dx: 0.5, dy: 0.5),
                cornerRadius: max(0, pillR - 0.5)
            )
        }
    }

    override func layout() {
        super.layout()
        guard let rowInfo else { return }
        let groupIndent: CGFloat = rowInfo.task.category != DotistGroup.inboxID ? TaskRowMetrics.groupChildIndent : 0
        let leftX = TaskRowMetrics.inset + groupIndent
        let contentRect = CGRect(x: leftX, y: 0, width: max(0, bounds.width - leftX - TaskRowMetrics.inset), height: bounds.height)
        contentArea.frame = contentRect
        let cb = contentArea.bounds

        DotistMotion.disableActions {
            bgLayer.frame = cb.insetBy(dx: -6, dy: 0)
        }
        if let panel, !placeholderBorderLayer.isHidden {
            updatePlaceholderGeometry(panel: panel)
        }

        let depth = rowInfo.depth
        checkmark.frame = TaskRowLayout.circleFrame(in: cb, depth: depth)

        // Layout metadata on the right
        var mx: CGFloat = 0
        if !focusButton.isHidden {
            focusButton.frame = CGRect(x: mx, y: 1, width: 18, height: 18)
            mx += 18
        }
        if !todayFocusButton.isHidden {
            if mx > 0 { mx += 2 }
            todayFocusButton.frame = CGRect(x: mx, y: 1, width: 18, height: 18)
            mx += 18
        }
        if !yesterdayFocusLabel.isHidden {
            if mx > 0 { mx += 6 }
            let yw = ceil(yesterdayFocusLabel.intrinsicContentSize.width)
            yesterdayFocusLabel.frame = CGRect(x: mx, y: 0, width: yw, height: 20)
            mx += yw
        }
        if !dueButton.isHidden {
            if mx > 0 { mx += 4 }
            var dx: CGFloat = 0
            if !overdueGlyph.isHidden {
                overdueGlyph.frame = CGRect(x: dx, y: 0, width: 12, height: 20)
                dx += 12
            }
            if !repeatGlyph.isHidden {
                if dx > 0 { dx += 2 }
                repeatGlyph.frame = CGRect(x: dx, y: 0, width: 12, height: 20)
                dx += 12
            }
            if !reminderGlyph.isHidden {
                if dx > 0 { dx += 2 }
                reminderGlyph.frame = CGRect(x: dx, y: 0, width: 12, height: 20)
                dx += 12
            }
            if !dueLabel.isHidden {
                if dx > 0 { dx += 3 }
                let lw = ceil(dueLabel.intrinsicContentSize.width)
                dueLabel.frame = CGRect(x: dx, y: 0, width: lw, height: 20)
                dx += lw
            }
            dueButton.frame = CGRect(x: mx, y: 0, width: dx, height: 20)
            mx += dx
        }
        if !groupLabel.isHidden {
            if mx > 0 { mx += 8 }
            let gw = ceil(groupLabel.intrinsicContentSize.width)
            groupLabel.frame = CGRect(x: mx, y: 0, width: gw, height: 20)
            mx += gw
        }
        if !progressLabel.isHidden {
            if mx > 0 { mx += 8 }
            let pw = ceil(progressLabel.intrinsicContentSize.width)
            progressLabel.frame = CGRect(x: mx, y: 0, width: pw, height: 20)
            mx += pw
        }
        metadataContainer.frame = TaskRowLayout.metadataFrame(in: cb, metadataSize: CGSize(width: mx, height: 20))

        // Layout hover action buttons aligned to fixed column against metadata
        var ax: CGFloat = 0
        for btn in [focusActionBtn, addSubtaskBtn, deleteBtn, pickDueBtn, deferTodayBtn] where !btn.isHidden {
            btn.frame = CGRect(x: ax, y: 0, width: 22, height: 22)
            ax += 23
        }
        let actionW = max(0, ax > 0 ? ax - 1 : 0)
        actionsContainer.frame = TaskRowActionMetrics.frame(row: cb, metadataWidth: mx, actionWidth: actionW)

        let isEditing = inlineEditor != nil
        let tWidth = TaskRowLayout.titleWidth(rowWidth: cb.width, depth: depth, editing: isEditing, metadataWidth: mx)
        if let ed = inlineEditor {
            let lead = TaskRowMetrics.textX(depth) - TaskRowMetrics.inset
            let rightLimit: CGFloat
            if !actionsContainer.isHidden && actionW > 0 {
                rightLimit = actionsContainer.frame.minX - 6
            } else if !metadataContainer.isHidden && mx > 0 {
                rightLimit = metadataContainer.frame.minX - 8
            } else {
                rightLimit = cb.width
            }
            ed.frame = CGRect(x: lead, y: 0, width: max(40, rightLimit - lead), height: cb.height)
            titleClipView.layer?.mask = nil
        } else {
            let tFrame = TaskRowLayout.titleFrame(in: cb, depth: depth, titleWidth: tWidth, titleHeight: 20)
            titleClipView.frame = tFrame
            let tagsTotalW = tagButtons.reduce(CGFloat(0)) { $0 + $1.frame.width + 4 }
            let mainTitleW = max(0, min(ceil(titleLabel.intrinsicContentSize.width), tWidth - tagsTotalW))
            titleLabel.frame = CGRect(x: 0, y: 0, width: mainTitleW, height: 20)
            var tx = mainTitleW + 4
            for btn in tagButtons {
                btn.frame = CGRect(x: tx, y: 0, width: btn.frame.width, height: 20)
                tx += btn.frame.width + 4
            }
            updateTitleFadeMask(actionsVisible: !actionsContainer.isHidden && actionsContainer.alphaValue > 0.01)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
        if isHovered {
            syncHoverFromPointer()
        }
    }

    func syncHoverFromPointer() {
        let shouldHover: Bool
        if let window, window.isVisible, !paintOnly, !isHiddenOrHasHiddenAncestor {
            let winPt = window.convertPoint(fromScreen: NSEvent.mouseLocation)
            let local = convert(winPt, from: nil)
            shouldHover = bounds.contains(local)
        } else {
            shouldHover = false
        }
        guard shouldHover != isHovered else { return }
        isHovered = shouldHover
        if !shouldHover, let rowInfo, panel?.hoveredTaskID == rowInfo.task.id {
            panel?.hoveredTaskID = nil
        }
        refreshVisualState()
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        if let rowInfo { panel?.hoveredTaskID = rowInfo.task.id }
        refreshVisualState()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        if let rowInfo, panel?.hoveredTaskID == rowInfo.task.id { panel?.hoveredTaskID = nil }
        refreshVisualState()
    }

    // MARK: - Native Click & Drag-Reorder (delegated to panel-level lifecycle)

    override func mouseDown(with event: NSEvent) {
        guard let panel, let rowInfo else { return }
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
            return
        }
        panel.beginRowPointerDown(task: rowInfo.task, windowPoint: event.locationInWindow)
    }

    override func mouseDragged(with event: NSEvent) {
        panel?.handleRowPointerDragged(windowPoint: event.locationInWindow, eventTimestamp: event.timestamp)
    }

    override func mouseUp(with event: NSEvent) {
        panel?.handleRowPointerUp(windowPoint: event.locationInWindow, eventTimestamp: event.timestamp)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let panel, let rowInfo else { return }
        panel.showTaskContextMenu(rowInfo: rowInfo, event: event, in: self)
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if let id = rowInfo?.task.id { panel?.selection.row(id).notifyFocusChanged(true) }
        refreshVisualState(focusedOverride: true)
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if let id = rowInfo?.task.id { panel?.selection.row(id).notifyFocusChanged(false) }
        refreshVisualState(focusedOverride: false)
        return ok
    }

    override func keyDown(with event: NSEvent) {
        guard !paintOnly, let panel, let rowInfo, panel.editingTaskID == nil else {
            super.keyDown(with: event)
            return
        }
        if panel.handleRowKeyDown(event, row: rowInfo) { return }
        super.keyDown(with: event)
    }

    override func insertTab(_ sender: Any?) {
        guard !paintOnly, let panel, let rowInfo, panel.editingTaskID == nil else { return }
        let order = panel.displayOrder
        let ids = panel.selection.value.ids.isEmpty ? [rowInfo.task.id] : order.filter { panel.selection.value.ids.contains($0) }
        panel.clearInputs()
        panel.changeIndent(ids: ids, reverse: false)
    }

    override func insertBacktab(_ sender: Any?) {
        guard !paintOnly, let panel, let rowInfo, panel.editingTaskID == nil else { return }
        let order = panel.displayOrder
        let ids = panel.selection.value.ids.isEmpty ? [rowInfo.task.id] : order.filter { panel.selection.value.ids.contains($0) }
        panel.clearInputs()
        panel.changeIndent(ids: ids, reverse: true)
    }
}

/// Group header table cell.
