import AppKit
import DotistCore
import QuartzCore

/// Reusable NSTableCellView rendering a single task row with 5-level geometry,
/// segmented progress checkmark, inline editor, hover actions with trailing fade,
/// metadata, keyboard navigation, context menu, and native drag-reorder initiation.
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
    private let overdueGlyph = OpticalSymbolView(name: "exclamationmark.circle.fill", size: 10.5, weight: .medium, color: DotistDesign.danger)
    private let repeatGlyph = OpticalSymbolView(name: "repeat", size: 11, weight: .medium, color: DotistDesign.muted)
    private let reminderGlyph = OpticalSymbolView(name: "bell.fill", size: 11, weight: .medium, color: DotistDesign.muted)
    private let dueLabel = OpticalTextView(title: "", size: 12, language: "en", color: DotistDesign.muted)
    private let groupLabel = OpticalTextView(title: "", size: 12, weight: .semibold, serif: false, language: "en", color: DotistDesign.faint)
    private let progressLabel = OpticalTextView(title: "", size: 12, language: "en", color: DotistDesign.faint)

    private let actionsContainer = FlippedView()
    private let focusActionBtn = DotistPlainButton()
    private let focusActionDot = CALayer()
    private let focusActionLabel = OpticalTextView(title: "", size: 10.5, weight: .medium, language: "en", color: DotistDesign.ink)
    private let addSubtaskBtn = DotistPlainButton()
    private let pickDueBtn = DotistPlainButton()
    private let deferTodayBtn = DotistPlainButton()
    private let deleteBtn = DotistPlainButton()

    private var inlineEditor: TaskEditorView?
    var hasActiveInlineEditor: Bool { inlineEditor != nil }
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
        focusActionBtn.wantsLayer = true
        focusActionBtn.layer?.cornerRadius = 10
        focusActionBtn.layer?.cornerCurve = .continuous
        focusActionBtn.pressedCornerRadius = 10
        focusActionBtn.pressScale = DotistButtonFeedback.defaultPressScale
        focusActionBtn.feedbackStyle = .luminous
        focusActionDot.cornerRadius = 2.25
        focusActionBtn.layer?.addSublayer(focusActionDot)
        focusActionBtn.addSubview(focusActionLabel)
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
            metadataContainer.isHidden = true
            actionsContainer.isHidden = true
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
                    _ = panel?.settleEditing(for: task.id, sealHistory: true)
                }
                contentArea.addSubview(ed)
                inlineEditor = ed
                ed.focus(atWindowPoint: panel.editClickWindowPoint)
            }
        } else {
            inlineEditor?.detachCallbacks()
            inlineEditor?.removeFromSuperview()
            inlineEditor = nil
            titleClipView.isHidden = isCarried
            metadataContainer.isHidden = isCarried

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

            // Metadata
            let isCurrentFocus = model.isFocusedTask(task.id)
            focusButton.isHidden = !isCurrentFocus
            focusGlyph.tintColor = DotistDesign.accent
            if isCurrentFocus {
                focusButton.toolTip = model.text("当前聚焦，点击取消")
                focusButton.setAccessibilityLabel(model.text("当前聚焦，点击取消"))
                focusButton.onAction = { [weak panel] in
                    panel?.model.setFocusedTask(nil)
                    panel?.showNotice("已取消当前聚焦")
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
                todayFocusButton.onAction = { [weak panel] in
                    panel?.model.removeFromTodayFocus(task.id)
                    panel?.showNotice("已移出今日重点")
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

                overdueGlyph.isHidden = !isOverdue
                overdueGlyph.tintColor = DotistDesign.danger
                repeatGlyph.isHidden = parsedRepeat == nil
                repeatGlyph.tintColor = metaColor
                reminderGlyph.isHidden = parsedReminder == nil
                reminderGlyph.tintColor = metaColor

                let labelText: String
                if let parsedRepeat {
                    let repeatText = model.repeatSummary(for: parsedRepeat)
                    if showDueText, let due = task.dueDate {
                        labelText = "\(repeatText) · \(model.dueLabel(due))"
                    } else if let reminder = parsedReminder {
                        labelText = "\(repeatText) · \(reminder.timeString)"
                    } else {
                        labelText = repeatText
                    }
                } else if showDueText, let due = task.dueDate {
                    labelText = model.dueLabel(due)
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

            // Hover actions
            let canFocus = isCurrentFocus || !task.completed
            focusActionBtn.isHidden = !canFocus
            if canFocus {
                focusActionLabel.title = model.text(isCurrentFocus ? "专注中" : "专注")
                focusActionLabel.language = model.language
                focusActionLabel.textColor = isCurrentFocus ? DotistDesign.accent : DotistDesign.ink
                focusActionDot.isHidden = !isCurrentFocus
                let focusTip = model.text(isCurrentFocus ? "取消当前聚焦" : "设为当前聚焦")
                focusActionBtn.toolTip = focusTip
                focusActionBtn.setAccessibilityLabel(focusTip)
                focusActionBtn.onAction = { [weak panel] in
                    guard let panel else { return }
                    let nowFocused = panel.model.toggleFocusedTask(task)
                    panel.showNotice(nowFocused ? "已设为当前聚焦" : "已取消当前聚焦")
                }
            } else {
                focusActionBtn.toolTip = nil
                focusActionBtn.onAction = nil
            }

            addSubtaskBtn.isHidden = depth >= 4
            addSubtaskBtn.toolTip = model.text("添加子任务")
            addSubtaskBtn.setAccessibilityLabel(model.text("添加子任务 {title}").replacingOccurrences(of: "{title}", with: task.title))
            addSubtaskBtn.onAction = { [weak panel] in panel?.startDraft(after: task, asChild: true) }

            pickDueBtn.isHidden = task.dueDate != nil || task.parsedReminder != nil || task.parsedRepeat != nil
            pickDueBtn.toolTip = model.text("设置到期日")
            pickDueBtn.setAccessibilityLabel(model.text("设置到期日 {title}").replacingOccurrences(of: "{title}", with: task.title))
            pickDueBtn.onAction = { [weak panel, weak pickDueBtn] in
                guard let panel, let pickDueBtn else { return }
                panel.openDuePopover(for: task, anchor: pickDueBtn)
            }

            let isOverdueOpenTask = !task.completed && (task.dueDate.map { $0 < Date().dotistDay } ?? false)
            deferTodayBtn.isHidden = !isOverdueOpenTask
            if isOverdueOpenTask {
                deferTodayBtn.toolTip = model.text("顺延到今天")
                deferTodayBtn.setAccessibilityLabel(model.text("顺延到今天"))
                deferTodayBtn.onAction = { [weak panel] in
                    panel?.model.deferTaskToToday(task)
                    panel?.showNotice("已顺延到今天")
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
        let showActions = !isEditing && !carried && !isDragging && (isHovered || focused || panel.activePopoverKind == .taskDue(task.id))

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
        refreshFocusActionPillAppearance()
    }

    private func refreshFocusActionPillAppearance() {
        guard let panel, let rowInfo, !focusActionBtn.isHidden else { return }
        let isCurrentFocus = panel.model.isFocusedTask(rowInfo.task.id)
        let isDark = DotistColorScheme.from(effectiveAppearance) == .dark
        DotistMotion.disableActions {
            if isCurrentFocus {
                focusActionBtn.layer?.backgroundColor = DotistDesign.resolve(
                    DotistDesign.accent,
                    opacity: isDark ? 0.22 : 0.14,
                    in: effectiveAppearance
                )
                focusActionDot.backgroundColor = DotistDesign.resolve(DotistDesign.accent, in: effectiveAppearance)
            } else {
                focusActionBtn.layer?.backgroundColor = DotistDesign.resolve(
                    DotistDesign.rule,
                    opacity: isDark ? 0.22 : 0.12,
                    in: effectiveAppearance
                )
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshFocusActionPillAppearance()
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
        if !focusActionBtn.isHidden {
            let labelW = ceil(focusActionLabel.intrinsicContentSize.width)
            let hasDot = !focusActionDot.isHidden
            let pillH: CGFloat = 20
            let pillW = (hasDot ? (7 + 4.5 + 4) : 8) + labelW + 8
            focusActionBtn.frame = CGRect(x: ax, y: 1, width: pillW, height: pillH)
            if hasDot {
                DotistMotion.disableActions {
                    focusActionDot.frame = CGRect(x: 7, y: (pillH - 4.5) / 2, width: 4.5, height: 4.5)
                }
                focusActionLabel.frame = CGRect(x: 15.5, y: (pillH - 16) / 2, width: labelW, height: 16)
            } else {
                focusActionLabel.frame = CGRect(x: 8, y: (pillH - 16) / 2, width: labelW, height: 16)
            }
            ax += pillW + 3
        }
        for btn in [addSubtaskBtn, deleteBtn, pickDueBtn, deferTodayBtn] where !btn.isHidden {
            btn.frame = CGRect(x: ax, y: 0, width: 22, height: 22)
            ax += 23
        }
        let actionW = max(0, ax > 0 ? ax - 1 : 0)
        actionsContainer.frame = TaskRowActionMetrics.frame(row: cb, metadataWidth: mx, actionWidth: actionW)

        let isEditing = inlineEditor != nil
        let tWidth = TaskRowLayout.titleWidth(rowWidth: cb.width, depth: depth, editing: isEditing, metadataWidth: mx)
        if let ed = inlineEditor {
            let lead = TaskRowMetrics.textX(depth) - TaskRowMetrics.inset
            ed.frame = CGRect(x: lead, y: 0, width: max(40, cb.width - lead), height: cb.height)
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
@MainActor
final class GroupHeaderCellView: NSTableCellView {
    private weak var panel: MainPanelView?
    private var group: DotistGroup?
    private var region = ""
    private var afterTaskID: String?
    private var topInset: CGFloat = 0
    private var isVisibleHeader = true
    private var isEmptyGroup = false

    private var headerView: GroupCollapseHeaderView?
    private let addButton = DotistPlainButton()
    private var trackingArea: NSTrackingArea?
    private var hovered = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addButton.title = ""
        addButton.pressedCornerRadius = 11
        addButton.pressScale = DotistButtonFeedback.defaultPressScale
        addButton.feedbackStyle = .luminous
        let plus = OpticalSymbolView(name: "plus", size: 11, color: DotistDesign.faint)
        plus.autoresizingMask = [.width, .height]
        addButton.addSubview(plus)
        addButton.alphaValue = 0
        addSubview(addButton)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    override func prepareForReuse() {
        super.prepareForReuse()
        hovered = false
        isEmptyGroup = false
        group = nil
        region = ""
        afterTaskID = nil
        headerView?.removeFromSuperview()
        headerView = nil
        addButton.alphaValue = 0
    }

    func configure(panel: MainPanelView, group: DotistGroup, region: String, empty: Bool, afterTaskID: String?, topInset: CGFloat, visible: Bool) {
        self.panel = panel
        self.group = group
        self.region = region
        self.afterTaskID = afterTaskID
        self.topInset = topInset
        self.isVisibleHeader = visible
        self.isEmptyGroup = empty

        guard visible else {
            headerView?.isHidden = true
            addButton.isHidden = true
            return
        }

        let collapsed = panel.state.collapsedGroups.contains(group.id)
        let sharedMotion = panel.groupCollapseMotion(for: group.id)
        if headerView == nil {
            let hv = GroupCollapseHeaderView(title: group.name, language: panel.model.language, collapsed: collapsed, hovered: hovered, empty: empty, sharedMotion: sharedMotion) { [weak panel] in
                panel?.toggleGroupCollapsed(group.id)
            }
            addSubview(hv, positioned: .below, relativeTo: addButton)
            headerView = hv
        }
        if let hv = headerView {
            hv.isHidden = false
            hv.onToggle = { [weak panel] in panel?.toggleGroupCollapsed(group.id) }
            hv.onContextMenu = { [weak self, weak panel] event, view in
                guard let self, let panel, let group = self.group else { return }
                let after = self.afterTaskID.flatMap { id in panel.model.tasks.first { $0.id == id } }
                panel.showGroupHeaderContextMenu(group: group, after: after, event: event, in: view)
            }
            hv.configure(title: group.name, language: panel.model.language, collapsed: collapsed, hovered: hovered, empty: empty)
            hv.setAccessibilityLabel(panel.model.text(collapsed ? "展开 {name}" : "折叠 {name}").replacingOccurrences(of: "{name}", with: group.name))
            hv.setAccessibilityIdentifier("group-header:\(group.id)")
        }

        addButton.isHidden = false
        addButton.setAccessibilityLabel(panel.model.text("添加任务（{name}）").replacingOccurrences(of: "{name}", with: group.name))
        addButton.setAccessibilityIdentifier("group-add:\(group.id)")
        addButton.onAction = { [weak self, weak panel] in
            guard let self, let panel, let group = self.group else { return }
            let after = self.afterTaskID.flatMap { id in panel.model.tasks.first { $0.id == id } }
            panel.beginGroupDraft(group, after: after)
        }
        updateHoverAlpha(animated: false)
        needsLayout = true
    }

    func refreshDisclosureInk() {
        headerView?.refreshDisclosureInk()
    }

    private func updateHoverAlpha(animated: Bool = true) {
        let visible = hovered || (panel?.addingToGroup == group?.id && group != nil)
        let target: CGFloat = visible ? 1 : 0
        if animated && !DotistMotion.shouldReduceMotion {
            DotistMotion.animate(duration: 0.14, timing: .easeOut) {
                self.addButton.animator().alphaValue = target
            }
        } else {
            addButton.alphaValue = target
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        if let panel, let group {
            panel.hoveredGroupID = region
            let collapsed = panel.state.collapsedGroups.contains(group.id)
            headerView?.configure(title: group.name, language: panel.model.language, collapsed: collapsed, hovered: true, empty: isEmptyGroup)
        }
        updateHoverAlpha()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        if let panel, let group {
            if panel.hoveredGroupID == region { panel.hoveredGroupID = nil }
            let collapsed = panel.state.collapsedGroups.contains(group.id)
            headerView?.configure(title: group.name, language: panel.model.language, collapsed: collapsed, hovered: false, empty: isEmptyGroup)
        }
        updateHoverAlpha()
    }

    override func layout() {
        super.layout()
        guard isVisibleHeader else { return }
        headerView?.frame = CGRect(x: 16, y: topInset, width: max(0, bounds.width - 32), height: 32)
        addButton.frame = CGRect(x: bounds.width - 16 - 22, y: topInset + 5, width: 22, height: 22)
    }
}

/// Section heading cell (e.g., "Overdue", "Today's Top 3", date headings, today-drop target).
@MainActor
final class SectionHeaderCellView: NSTableCellView {
    private let label = OpticalTextView(title: "", size: 15, weight: .semibold, language: "en", color: DotistDesign.ink)
    private let actionButton = DotistPlainButton()
    private let actionLabel = OpticalTextView(title: "", size: 12, weight: .medium, language: "en", color: DotistDesign.muted)
    private var topGap: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(label)
        actionButton.title = ""
        actionButton.feedbackStyle = .luminous
        actionButton.pressedCornerRadius = 8
        actionButton.feedbackOutset = CGSize(width: 6, height: 2)
        actionButton.isHidden = true
        actionButton.addSubview(actionLabel)
        actionButton.onHoverChange = { [weak self] hovering in
            self?.actionLabel.textColor = hovering ? DotistDesign.accent : DotistDesign.muted
        }
        addSubview(actionButton)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    func configure(
        title: String,
        language: String,
        danger: Bool,
        topGap: CGFloat,
        identifier: String,
        actionTitle: String? = nil,
        onAction: (() -> Void)? = nil
    ) {
        self.topGap = topGap
        label.title = title
        label.language = language
        label.textColor = danger ? DotistDesign.danger : DotistDesign.ink
        setAccessibilityIdentifier(identifier)

        if let actionTitle, !actionTitle.isEmpty, let onAction {
            actionLabel.title = actionTitle
            actionLabel.language = language
            actionLabel.textColor = DotistDesign.muted
            actionButton.setAccessibilityLabel(actionTitle)
            actionButton.setAccessibilityIdentifier("\(identifier)-action")
            actionButton.onAction = onAction
            actionButton.isHidden = false
        } else {
            actionButton.isHidden = true
            actionButton.onAction = nil
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        var trailingReserve: CGFloat = 0
        if !actionButton.isHidden {
            let aw = ceil(actionLabel.intrinsicContentSize.width)
            actionButton.frame = CGRect(x: bounds.width - 16 - aw, y: 9 + topGap, width: aw, height: 20)
            actionLabel.frame = actionButton.bounds
            trailingReserve = aw + 10
        }
        label.frame = CGRect(x: 16, y: 4 + topGap, width: max(0, bounds.width - 32 - trailingReserve), height: 30)
    }
}

/// Disclosure toggle cell ("Upcoming 7 days", "Completed").
@MainActor
final class DisclosureCellView: NSTableCellView {
    private let rowView = DisclosureRowView(title: "", expanded: false, language: "en")
    private var topGap: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(rowView)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    func configure(title: String, expanded: Bool, language: String, topGap: CGFloat, onToggle: @escaping () -> Void) {
        self.topGap = topGap
        rowView.configure(title: title, expanded: expanded, language: language)
        rowView.onAction = onToggle
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let maxW = max(0, bounds.width - 32)
        let compactW = min(maxW, ceil(rowView.intrinsicContentSize.width) + 12)
        rowView.frame = CGRect(x: 16, y: topGap, width: compactW, height: 28)
    }
}

/// Quiet inner group sub-header rendered inside each time bucket of the Completed archive.
/// Displays a 6pt group color dot, muted group name, and faint count (no card boxes or colored text).
@MainActor
final class CompletedGroupHeaderCellView: NSTableCellView {
    private let dotLayer = CALayer()
    private let nameLabel = OpticalTextView(title: "", size: 12, weight: .medium, language: "en", color: DotistDesign.muted)
    private let countLabel = OpticalTextView(title: "", size: 11.5, weight: .regular, language: "en", color: DotistDesign.faint)
    private var groupColor: DotistGroupColor = .none
    private var topGap: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        dotLayer.cornerRadius = 3
        layer?.addSublayer(dotLayer)
        countLabel.monospacedDigits = true
        addSubview(nameLabel)
        addSubview(countLabel)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    func configure(group: DotistGroup, count: Int, model: AppModel, key: String, topGap: CGFloat) {
        self.topGap = topGap
        self.groupColor = DotistGroupColor(rawValue: group.color)
        nameLabel.title = model.groupDisplayName(group.id)
        nameLabel.language = model.language
        countLabel.title = "· \(count)"
        countLabel.language = model.language
        setAccessibilityIdentifier("completed-group-header:\(key)")
        setAccessibilityLabel("\(nameLabel.title) \(count)")
        refreshDotColor()
        needsLayout = true
    }

    private func refreshDotColor() {
        DotistMotion.disableActions {
            if groupColor == .none {
                dotLayer.backgroundColor = DotistDesign.resolve(DotistDesign.faint, opacity: 0.65, in: effectiveAppearance)
            } else {
                dotLayer.backgroundColor = DotistDesign.resolve(DotistTheme.swatch(groupColor), in: effectiveAppearance)
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshDotColor()
    }

    override func layout() {
        super.layout()
        let rowY = topGap
        let rowH: CGFloat = 24
        DotistMotion.disableActions {
            dotLayer.frame = CGRect(x: TaskRowMetrics.inset, y: rowY + (rowH - 6) / 2, width: 6, height: 6)
        }
        let nameX = TaskRowMetrics.inset + 12
        let countW = ceil(countLabel.intrinsicContentSize.width)
        let maxNameW = max(0, bounds.width - nameX - TaskRowMetrics.inset - countW - 6)
        let nameW = min(maxNameW, ceil(nameLabel.intrinsicContentSize.width))
        nameLabel.frame = CGRect(x: nameX, y: rowY + (rowH - 18) / 2, width: nameW, height: 18)
        countLabel.frame = CGRect(x: nameX + nameW + 5, y: rowY + (rowH - 18) / 2, width: countW, height: 18)
    }
}

/// Inline draft row cell (sibling/subtask draft or empty-group draft).
@MainActor
final class DraftRowCellView: NSTableCellView {
    private let bgLayer = CALayer()
    private let checkmark = TaskCheckmarkView()
    private var editor: TaskEditorView?
    private var activeDraftKey: String?
    private var depth: Int = 0
    private var groupIndent: CGFloat = 0
    var hasActiveEditor: Bool { editor != nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        bgLayer.cornerRadius = 6
        bgLayer.cornerCurve = .continuous
        layer?.addSublayer(bgLayer)
        addSubview(checkmark)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    override func prepareForReuse() {
        super.prepareForReuse()
        activeDraftKey = nil
        editor?.detachCallbacks()
        editor?.removeFromSuperview()
        editor = nil
    }

    func configureTaskDraft(panel: MainPanelView, afterTask: DotistTask, depth: Int) {
        self.depth = depth
        self.groupIndent = afterTask.category != DotistGroup.inboxID ? TaskRowMetrics.groupChildIndent : 0
        bgLayer.backgroundColor = DotistDesign.resolve(DotistDesign.rule, opacity: 0.18, in: effectiveAppearance)
        checkmark.depth = depth
        checkmark.completed = false
        checkmark.childrenCompleted = []

        let key = "task:\(afterTask.id)"
        let minH = TaskRowMetrics.height(depth, titleHeight: 20)
        if activeDraftKey == key, let ed = editor {
            ed.minRowHeight = minH
            ed.onTextChange = { [weak panel] text in panel?.draftTitle = text }
            ed.onCommit = { [weak panel] in panel?.saveDraft(after: afterTask, continueEditing: true) }
            ed.onIndent = { [weak panel] reverse in
                guard let panel else { return }
                panel.draftParentID = TaskDraftFlow.parent(reverse: reverse, current: panel.draftParentID, after: afterTask, tasks: panel.model.tasks)
                let newDepth = panel.draftParentID.flatMap { id in panel.model.tasks.first { $0.id == id } }.map { panel.model.depth(of: $0) + 1 } ?? 0
                panel.draftHeight = TaskRowMetrics.height(newDepth, titleHeight: 20)
                panel.reloadListEntries()
            }
            ed.onBlur = { [weak panel] in _ = panel?.settleDraftRow(after: afterTask.id, sealHistory: true) }
            needsLayout = true
            return
        }

        editor?.detachCallbacks()
        editor?.removeFromSuperview()
        activeDraftKey = key
        let ed = TaskEditorView(
            text: panel.draftTitle,
            font: DotistDesign.nativeFont(13, language: panel.model.language),
            label: panel.model.text("任务内容"),
            minRowHeight: minH
        )
        ed.onTextChange = { [weak panel] text in panel?.draftTitle = text }
        ed.onHeightChange = { [weak panel] h in
            guard let panel else { return }
            panel.draftHeight = h
            panel.taskTableView.noteHeightOfRows(withIndexesChanged: IndexSet(0..<panel.presentedEntries.count))
        }
        ed.onCommit = { [weak panel] in panel?.saveDraft(after: afterTask, continueEditing: true) }
        ed.onCancel = { [weak panel] in panel?.clearDraft(); panel?.reloadListEntries() }
        ed.onIndent = { [weak panel] reverse in
            guard let panel else { return }
            panel.draftParentID = TaskDraftFlow.parent(reverse: reverse, current: panel.draftParentID, after: afterTask, tasks: panel.model.tasks)
            let newDepth = panel.draftParentID.flatMap { id in panel.model.tasks.first { $0.id == id } }.map { panel.model.depth(of: $0) + 1 } ?? 0
            panel.draftHeight = TaskRowMetrics.height(newDepth, titleHeight: 20)
            panel.reloadListEntries()
        }
        ed.onBlur = { [weak panel] in _ = panel?.settleDraftRow(after: afterTask.id, sealHistory: true) }
        addSubview(ed)
        editor = ed
        ed.focus()
        needsLayout = true
    }

    func configureGroupDraft(panel: MainPanelView, group: DotistGroup) {
        self.depth = 0
        self.groupIndent = group.id != DotistGroup.inboxID ? TaskRowMetrics.groupChildIndent : 0
        bgLayer.backgroundColor = NSColor.clear.cgColor
        checkmark.depth = 0
        checkmark.completed = false
        checkmark.childrenCompleted = []

        let key = "group:\(group.id)"
        if activeDraftKey == key, let ed = editor {
            ed.onTextChange = { [weak panel] text in panel?.groupTitles[group.id] = text }
            ed.onCommit = { [weak panel] in panel?.saveGroupDraft(group, continuing: true) }
            ed.onBlur = { [weak panel] in _ = panel?.settleGroupDraft(for: group.id, sealHistory: true) }
            needsLayout = true
            return
        }

        editor?.detachCallbacks()
        editor?.removeFromSuperview()
        activeDraftKey = key
        let ed = TaskEditorView(
            text: panel.groupTitles[group.id] ?? "",
            font: DotistDesign.nativeFont(13, language: panel.model.language),
            label: panel.model.text("新任务（{name}）").replacingOccurrences(of: "{name}", with: group.name),
            minRowHeight: 32
        )
        ed.onTextChange = { [weak panel] text in panel?.groupTitles[group.id] = text }
        ed.onHeightChange = { [weak panel] h in
            guard let panel else { return }
            panel.draftHeight = h
            panel.taskTableView.noteHeightOfRows(withIndexesChanged: IndexSet(0..<panel.presentedEntries.count))
        }
        ed.onCommit = { [weak panel] in panel?.saveGroupDraft(group, continuing: true) }
        ed.onCancel = { [weak panel] in panel?.clearInputs(); panel?.reloadListEntries() }
        ed.onBlur = { [weak panel] in _ = panel?.settleGroupDraft(for: group.id, sealHistory: true) }
        addSubview(ed)
        editor = ed
        ed.focus()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let leftX = TaskRowMetrics.inset + groupIndent
        let contentRect = CGRect(x: leftX, y: 0, width: max(0, bounds.width - leftX - TaskRowMetrics.inset), height: bounds.height)
        DotistMotion.disableActions {
            bgLayer.frame = contentRect.insetBy(dx: -6, dy: 0)
        }
        let d = TaskRowMetrics.diameter(depth)
        checkmark.frame = CGRect(x: TaskRowMetrics.circleX(depth) + groupIndent, y: (bounds.height - d) / 2, width: d, height: d)
        let lead = TaskRowMetrics.textX(depth) + groupIndent
        editor?.frame = CGRect(x: lead, y: 0, width: max(40, bounds.width - lead - TaskRowMetrics.inset), height: bounds.height)
    }
}

// MARK: - Row Interactions, Keyboard & Context Menus

extension MainPanelView {
    var displayOrder: [String] {
        var seen: Set<String> = []
        return presentedEntries.compactMap { entry in
            guard entry.expanded, let id = entry.row?.task.id, seen.insert(id).inserted else { return nil }
            return id
        }
    }

    func clickRow(_ task: DotistTask, edit: Bool = true, clickWindowPoint: CGPoint? = nil) {
        if hold.dismissedEditingTaskID == task.id {
            hold.dismissedEditingTaskID = nil
            return
        }
        hold.dismissedEditingTaskID = nil
        traceReorder("row.click", taskID: task.id, fields: ["edit": "\(edit)"])
        let flags = NSEvent.modifierFlags
        selection.update { $0.click(task.id, order: displayOrder, shift: flags.contains(.shift), command: flags.contains(.command)) }
        if flags.intersection([.shift, .command]).isEmpty && edit {
            selection.setFocusTarget(task.id)
            beginEditing(task, at: clickWindowPoint)
        } else {
            focusTaskRow(task.id)
        }
    }

    func focusTaskRow(_ id: String) {
        guard let idx = presentedEntries.firstIndex(where: { $0.expanded && $0.row?.task.id == id }) else { return }
        selection.row(id).focusRequest.send()
        taskTableView.scrollRowToVisible(idx)
        taskScrollView.layoutSubtreeIfNeeded()
        taskTableView.layoutSubtreeIfNeeded()
        if let cell = taskTableView.view(atColumn: 0, row: idx, makeIfNecessary: true) {
            window?.makeFirstResponder(cell)
        }
    }

    func indentEditingTask(_ taskID: String, reverse: Bool) {
        guard editingTaskID == taskID, !editSaving else { return }
        guard let task = model.tasks.first(where: { $0.id == taskID }) else { return }
        if reverse && task.parentId == nil {
            showNotice("这已经是一级任务")
            return
        }
        let titleToSave = TaskDraftFlow.titleToSave(editedTitle)
        let shouldUpdateTitle = (titleToSave != nil && titleToSave != task.title)
        editClickWindowPoint = nil
        editSaving = true
        model.change(sealHistory: true, completed: { [weak self] in
            guard let self else { return }
            self.editSaving = false
            self.reloadListEntries()
            self.scrollToTaskID(taskID)
        }, failed: { [weak self] in
            guard let self else { return }
            self.editSaving = false
            self.showNotice(self.model.error ?? self.model.text("无法更改任务层级"))
            self.model.error = nil
        }) { store in
            if shouldUpdateTitle, let title = titleToSave {
                _ = try store.patchTask(id: taskID, title: title)
            }
            if reverse {
                _ = try store.outdent(ids: [taskID])
            } else {
                _ = try store.indent(ids: [taskID])
            }
        }
    }

    func changeIndent(ids: [String], reverse: Bool) {
        if reverse, ids.count == 1,
           let id = ids.first,
           let task = model.tasks.first(where: { $0.id == id }),
           task.parentId == nil {
            showNotice("这已经是一级任务")
            return
        }
        if let primaryID = ids.first {
            selection.keepFocus(on: primaryID, assertKeyboardFocus: true, scroll: true)
        }
        let completed = { [weak self] in
            guard let self, let primaryID = ids.first else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.editingTaskID == nil else { return }
                self.focusTaskRow(primaryID)
            }
        }
        let failed = { [weak self] in
            guard let self else { return }
            self.showNotice(self.model.error ?? self.model.text("无法更改任务层级"))
            self.model.error = nil
        }
        if reverse { model.outdent(ids: ids, completed: completed, failed: failed) }
        else { model.indent(ids: ids, completed: completed, failed: failed) }
    }

    func handleUndoShortcut(redo: Bool) -> Bool {
        guard !isCompactOrAnimating(), !composerFocused, editingTaskID == nil, draftAfterTaskID == nil, addingToGroup == nil else { return false }
        if redo {
            guard model.canRedoAction else { return false }
            model.redoLast()
            showNotice("已重做")
        } else {
            guard model.canUndoAction else { return false }
            model.undoLast()
            showNotice("已撤销")
        }
        return true
    }

    func handleRowKeyDown(_ event: NSEvent, row: TaskListRowFrame) -> Bool {
        let task = row.task
        let order = displayOrder
        let mods = event.modifierFlags

        switch event.keyCode {
        case 53: // Escape
            return handleEscapeKey()
        case 126, 125: // Up / Down
            let direction = event.keyCode == 126 ? -1 : 1
            if mods.contains(.option) {
                let siblings = model.ordered(model.tasks.filter { $0.parentId == task.parentId && $0.category == task.category && $0.completed == task.completed })
                if let i = siblings.firstIndex(where: { $0.id == task.id }), siblings.indices.contains(i + direction) {
                    selection.keepFocus(on: task.id, assertKeyboardFocus: true, scroll: true)
                    model.reorder(task.id, relativeTo: siblings[i + direction].id, after: direction > 0, allTasks: false)
                }
            } else if let i = order.firstIndex(of: task.id), order.indices.contains(i + direction) {
                let id = order[i + direction]
                selection.update {
                    if mods.contains(.shift) {
                        if $0.anchor == nil { $0.anchor = task.id }
                        $0.click(id, order: order, shift: true, command: false)
                    } else { $0.clear() }
                }
                focusTaskRow(id)
                scrollToTaskID(id)
            }
            return true
        case 36, 76: // Return
            if mods.contains(.command) {
                model.complete(task)
            } else {
                let last = selection.value.last(in: order).flatMap { id in model.tasks.first { $0.id == id } } ?? task
                selection.update { $0.clear() }
                startDraft(after: last)
            }
            return true
        case 49: // Space
            model.complete(task)
            return true
        case 48: // Tab
            let ids = selection.value.ids.isEmpty ? [task.id] : order.filter { selection.value.ids.contains($0) }
            clearInputs()
            changeIndent(ids: ids, reverse: mods.contains(.shift))
            return true
        default:
            let cleanMods = mods.intersection([.command, .option, .control, .shift])
            if cleanMods.isEmpty, event.charactersIgnoringModifiers?.lowercased() == "f" {
                let isCurrentlyFocused = model.isFocusedTask(task.id)
                guard isCurrentlyFocused || !task.completed else { return false }
                let nowFocused = model.toggleFocusedTask(task)
                showNotice(nowFocused ? "已设为当前聚焦" : "已取消当前聚焦")
                return true
            }
            return false
        }
    }

    func openDuePopover(for task: DotistTask, anchor: NSView) {
        togglePopover(.taskDue(task.id), anchor: anchor) { [weak self] pop in
            guard let self else { return nil }
            let config = TaskScheduleConfig(
                reminderAt: task.reminderAt,
                repeatRule: task.parsedRepeat,
                allowsRepeat: true,
                onScheduleChange: { [weak self] dueDate, reminderAt, repeatRule in
                    guard let self else { return }
                    let latest = self.model.tasks.first(where: { $0.id == task.id }) ?? task
                    self.model.setSchedule(latest, dueDate: dueDate, reminderAt: reminderAt, repeatRule: repeatRule)
                }
            )
            return RangeCalendarViewController(
                model: self.model,
                start: task.dueDate ?? "",
                end: task.dueDate ?? "",
                single: true,
                choose: { _, _ in },
                close: { [weak pop] in pop?.close() },
                clear: { [weak self] in
                    guard let self else { return }
                    let latest = self.model.tasks.first(where: { $0.id == task.id }) ?? task
                    self.model.setSchedule(latest, dueDate: nil, reminderAt: latest.reminderAt, repeatRule: latest.parsedRepeat)
                },
                scheduleConfig: config
            )
        }
    }

    func showGroupHeaderContextMenu(group: DotistGroup, after task: DotistTask?, event: NSEvent, in view: NSView) {
        let menu = NSMenu()
        let addItem = ContextMenuActionItem(title: model.text("添加任务"), symbol: "plus") { [weak self] in
            self?.beginGroupDraft(group, after: task)
        }
        menu.addItem(addItem)
        let openPanel = ContextMenuActionItem(title: model.text("在独立面板中打开"), symbol: "macwindow.badge.plus") { [weak self] in
            self?.showGroupPanel(group.id)
        }
        menu.addItem(openPanel)
        menu.addItem(.separator())
        let colorItem = NSMenuItem(title: model.text("颜色"), action: nil, keyEquivalent: "")
        colorItem.image = ContextMenuActionItem.menuSymbol("paintpalette")
        colorItem.submenu = buildGroupColorSubmenu(groupID: group.id)
        menu.addItem(colorItem)
        isContextMenuOpen = true
        defer { isContextMenuOpen = false }
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    func showTaskContextMenu(rowInfo: TaskListRowFrame, event: NSEvent, in view: NSView) {
        let task = rowInfo.task
        let menu = NSMenu()

        // Section 1: Edit & hierarchy
        menu.addItem(ContextMenuActionItem(
            title: model.text("编辑 {title}").replacingOccurrences(of: "{title}", with: task.title),
            symbol: "pencil"
        ) { [weak self] in
            self?.beginEditing(task)
        })

        let isFocused = model.isFocusedTask(task.id)
        if isFocused || !task.completed {
            menu.addItem(ContextMenuActionItem(
                title: model.text(isFocused ? "取消当前聚焦" : "设为当前聚焦"),
                symbol: isFocused ? "xmark.circle" : "scope"
            ) { [weak self] in
                guard let self else { return }
                let nowFocused = self.model.toggleFocusedTask(task)
                self.showNotice(nowFocused ? "已设为当前聚焦" : "已取消当前聚焦")
            })
        }

        let isTodayFocus = model.isTodayFocusTask(task.id)
        if isTodayFocus || !task.completed {
            menu.addItem(ContextMenuActionItem(
                title: model.text(isTodayFocus ? "移出今日重点" : "加入今日重点"),
                symbol: isTodayFocus ? "star.slash" : "star"
            ) { [weak self] in
                guard let self else { return }
                switch self.model.toggleTodayFocus(task) {
                case .added:
                    self.showNotice("已加入今日重点")
                case .removed:
                    self.showNotice("已移出今日重点")
                case .full:
                    self.showNotice("今日重点最多 3 条，请先移出一条")
                case .ineligible:
                    break
                }
            })
        }

        if model.depth(of: task) < 4 {
            menu.addItem(ContextMenuActionItem(title: model.text("添加子任务"), symbol: "plus.circle") { [weak self] in
                self?.startDraft(after: task, asChild: true)
            })
        }
        if task.parentId != nil {
            menu.addItem(ContextMenuActionItem(title: model.text("取消缩进"), symbol: "arrow.left.to.line") { [weak self] in
                self?.changeIndent(ids: [task.id], reverse: true)
            })
        }
        if rowInfo.previous != nil {
            menu.addItem(ContextMenuActionItem(title: model.text("缩进为上一条的子任务"), symbol: "arrow.right.to.line") { [weak self] in
                self?.changeIndent(ids: [task.id], reverse: false)
            })
        }
        if let prev = rowInfo.previous {
            menu.addItem(ContextMenuActionItem(title: model.text("上移"), symbol: "arrow.up") { [weak self] in
                self?.selection.keepFocus(on: task.id, scroll: true)
                self?.model.reorder(task.id, relativeTo: prev, after: false, allTasks: rowInfo.allTasks)
            })
        }
        if let next = rowInfo.next {
            menu.addItem(ContextMenuActionItem(title: model.text("下移"), symbol: "arrow.down") { [weak self] in
                self?.selection.keepFocus(on: task.id, scroll: true)
                self?.model.reorder(task.id, relativeTo: next, after: true, allTasks: rowInfo.allTasks)
            })
        }

        // Section 2: Plan, Due Date & Group
        menu.addItem(.separator())

        if !task.completed {
            let planItem = NSMenuItem(title: model.text("计划"), action: nil, keyEquivalent: "")
            planItem.image = ContextMenuActionItem.menuSymbol("sun.max")
            let planMenu = NSMenu()
            let active = TaskFiltering([]).planScope(for: task)
            for scope in TaskPlanScope.allCases {
                let sym = scope == .today ? "sun.max" : "calendar.badge.clock"
                let item = ContextMenuActionItem(title: model.text(scope.title), symbol: sym) { [weak self] in
                    self?.model.change { _ = try $0.setPlan(task.id, scope: scope) }
                }
                item.state = active == scope ? .on : .off
                planMenu.addItem(item)
            }
            if active != nil {
                planMenu.addItem(.separator())
                planMenu.addItem(ContextMenuActionItem(title: model.text("移出计划"), symbol: "xmark.circle") { [weak self] in
                    self?.model.change { _ = try $0.setPlan(task.id, scope: nil) }
                })
            }
            planItem.submenu = planMenu
            menu.addItem(planItem)
        }

        if !task.completed, let due = task.dueDate, due < Date().dotistDay {
            menu.addItem(ContextMenuActionItem(title: model.text("顺延到今天"), symbol: "sun.max") { [weak self] in
                self?.model.deferTaskToToday(task)
                self?.showNotice("已顺延到今天")
            })
        }

        let dueItem = NSMenuItem(title: model.text("到期日"), action: nil, keyEquivalent: "")
        dueItem.image = ContextMenuActionItem.menuSymbol("calendar")
        let dueMenu = NSMenu()
        dueMenu.addItem(ContextMenuActionItem(title: model.text("今天"), symbol: "sun.max") { [weak self] in
            self?.selection.keepFocus(on: task.id, scroll: true)
            let day = Date().dotistDay
            self?.model.change { _ = try $0.setDueDate(task.id, date: day) }
        })
        dueMenu.addItem(ContextMenuActionItem(title: model.text("明天"), symbol: "sunrise") { [weak self] in
            self?.selection.keepFocus(on: task.id, scroll: true)
            let day = Calendar.current.date(byAdding: .day, value: 1, to: Date())!.dotistDay
            self?.model.change { _ = try $0.setDueDate(task.id, date: day) }
        })
        dueMenu.addItem(ContextMenuActionItem(
            title: model.text(task.dueDate == nil ? "设置到期日…" : "修改到期日…"),
            symbol: "calendar.badge.plus"
        ) { [weak self, weak view] in
            guard let self, let view else { return }
            self.openDuePopover(for: task, anchor: view)
        })
        if task.dueDate != nil {
            dueMenu.addItem(.separator())
            dueMenu.addItem(ContextMenuActionItem(title: model.text("清除到期日"), symbol: "xmark.circle") { [weak self] in
                self?.selection.keepFocus(on: task.id, scroll: true)
                self?.model.change { _ = try $0.setDueDate(task.id, date: nil) }
            })
        }
        dueItem.submenu = dueMenu
        menu.addItem(dueItem)

        let reminderItem = NSMenuItem(title: model.text("提醒"), action: nil, keyEquivalent: "")
        reminderItem.image = ContextMenuActionItem.menuSymbol("bell")
        let reminderMenu = NSMenu()
        reminderMenu.addItem(ContextMenuActionItem(title: model.text("15 分钟后"), symbol: "clock") { [weak self] in
            self?.selection.keepFocus(on: task.id, scroll: true)
            let reminder = TaskReminder.snoozed(minutes: 15)
            self?.model.setReminder(task, at: reminder.rawValue)
        })
        reminderMenu.addItem(ContextMenuActionItem(title: model.text("1 小时后"), symbol: "clock.badge.checkmark") { [weak self] in
            self?.selection.keepFocus(on: task.id, scroll: true)
            let reminder = TaskReminder.snoozed(minutes: 60)
            self?.model.setReminder(task, at: reminder.rawValue)
        })
        reminderMenu.addItem(ContextMenuActionItem(
            title: model.text("明天 {time}").replacingOccurrences(of: "{time}", with: "09:00"),
            symbol: "sunrise"
        ) { [weak self] in
            self?.selection.keepFocus(on: task.id, scroll: true)
            let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!.dotistDay
            self?.model.setReminder(task, at: "\(tomorrow)T09:00")
        })
        reminderMenu.addItem(ContextMenuActionItem(title: model.text("设置提醒…"), symbol: "bell.badge") { [weak self, weak view] in
            guard let self, let view else { return }
            self.openDuePopover(for: task, anchor: view)
        })
        if task.reminderAt != nil {
            reminderMenu.addItem(.separator())
            reminderMenu.addItem(ContextMenuActionItem(title: model.text("清除提醒"), symbol: "bell.slash") { [weak self] in
                self?.selection.keepFocus(on: task.id, scroll: true)
                self?.model.setReminder(task, at: nil)
            })
        }
        reminderItem.submenu = reminderMenu
        menu.addItem(reminderItem)

        let repeatItem = NSMenuItem(title: model.text("重复"), action: nil, keyEquivalent: "")
        repeatItem.image = ContextMenuActionItem.menuSymbol("repeat")
        let repeatMenu = NSMenu()
        let currentRule = task.parsedRepeat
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
                self?.selection.keepFocus(on: task.id, scroll: true)
                self?.model.setRepeat(task, rule: candidate)
            }
            item.state = currentRule == candidate ? .on : .off
            repeatMenu.addItem(item)
        }
        repeatMenu.addItem(ContextMenuActionItem(title: model.text("自定义…"), symbol: "slider.horizontal.3") { [weak self, weak view] in
            guard let self, let view else { return }
            self.openDuePopover(for: task, anchor: view)
        })
        if task.repeatRule != nil {
            repeatMenu.addItem(.separator())
            repeatMenu.addItem(ContextMenuActionItem(title: model.text("停止重复"), symbol: "xmark.circle") { [weak self] in
                self?.selection.keepFocus(on: task.id, scroll: true)
                self?.model.setRepeat(task, rule: nil)
            })
        }
        repeatItem.submenu = repeatMenu
        menu.addItem(repeatItem)

        if !rowInfo.sub {
            let groupItem = NSMenuItem(title: model.text("分组"), action: nil, keyEquivalent: "")
            groupItem.image = ContextMenuActionItem.menuSymbol("folder")
            let groupMenu = NSMenu()
            for id in dropGroupIDs {
                let item = ContextMenuActionItem(title: model.groupDisplayName(id)) { [weak self] in
                    self?.selection.keepFocus(on: task.id, scroll: true)
                    self?.model.change { _ = try $0.patchTask(id: task.id, category: id) }
                }
                item.state = (task.category == id) ? .on : .off
                groupMenu.addItem(item)
            }
            groupItem.submenu = groupMenu
            menu.addItem(groupItem)
        }

        // Section 3: Completion & Destructive
        menu.addItem(.separator())

        menu.addItem(ContextMenuActionItem(
            title: model.text(task.completed ? "恢复" : "完成"),
            symbol: task.completed ? "arrow.uturn.backward.circle" : "checkmark.circle"
        ) { [weak self] in
            guard let self else { return }
            if self.editingTaskID == task.id || self.draftAfterTaskID == task.id { self.flushInputsOptimistically() }
            self.model.complete(task)
        })
        menu.addItem(ContextMenuActionItem(title: model.text("删除"), symbol: "trash") { [weak self] in
            guard let self else { return }
            if self.editingTaskID == task.id { self.clearEditing() }
            if self.draftAfterTaskID == task.id { self.clearInputs() }
            self.model.delete(task)
        })

        isContextMenuOpen = true
        defer { isContextMenuOpen = false }
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }
}

/// Closure-backed NSMenuItem helper for concise pure AppKit context menus.
@MainActor
final class ContextMenuActionItem: NSMenuItem {
    private let handler: () -> Void

    static func menuSymbol(_ name: String) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        img?.isTemplate = true
        return img
    }

    init(title: String, symbol: String? = nil, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        self.target = self
        if let symbol {
            self.image = Self.menuSymbol(symbol)
        }
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func invoke() {
        handler()
    }
}
