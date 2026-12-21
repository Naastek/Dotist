import AppKit
import DotistCore
import QuartzCore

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
        let sameGroup = self.group?.id == group.id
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
            hv.configure(title: group.name, language: panel.model.language, collapsed: collapsed, hovered: hovered, empty: empty, animateEmptyChange: sameGroup)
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

/// Inline draft row cell (sibling/subtask draft or empty-group draft) with full right-side actions & schedule.
@MainActor
final class DraftRowCellView: NSTableCellView {
    private let bgLayer = CALayer()
    private let checkmark = TaskCheckmarkView()
    private let metadataContainer = FlippedView()
    private let dueButton = DotistPlainButton()
    private let repeatGlyph = OpticalSymbolView(name: "repeat", size: 10.5, weight: .regular, color: DotistDesign.muted)
    private let reminderGlyph = OpticalSymbolView(name: "bell.fill", size: 10.5, weight: .regular, color: DotistDesign.muted)
    private let dueLabel = OpticalTextView(title: "", size: 12, language: "en", color: DotistDesign.muted)

    private let actionsContainer = FlippedView()
    private let focusActionBtn = DotistPlainButton()
    private let focusActionGlyph = OpticalSymbolView(name: "scope", size: 12, weight: .medium, color: DotistDesign.muted)
    private let addSubtaskBtn = DotistPlainButton()
    private let deleteBtn = DotistPlainButton()
    private let pickDueBtn = DotistPlainButton()

    private var editor: TaskEditorView?
    private var activeDraftKey: String?
    private var depth: Int = 0
    private var groupIndent: CGFloat = 0
    var hasActiveEditor: Bool { editor != nil }
    func focusEditor() { editor?.focus() }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        bgLayer.cornerRadius = 6
        bgLayer.cornerCurve = .continuous
        layer?.addSublayer(bgLayer)
        addSubview(checkmark)

        metadataContainer.wantsLayer = true
        metadataContainer.layer?.masksToBounds = false
        dueButton.title = ""
        dueButton.feedbackStyle = .luminous
        dueButton.feedbackOutset = CGSize(width: 7, height: 2)
        dueButton.pressedCornerRadius = 12
        dueButton.layer?.masksToBounds = false
        dueButton.isHidden = true
        dueButton.setAccessibilityIdentifier("draft-due")
        repeatGlyph.isHidden = true
        reminderGlyph.isHidden = true
        dueButton.addSubview(repeatGlyph)
        dueButton.addSubview(reminderGlyph)
        dueButton.addSubview(dueLabel)
        metadataContainer.addSubview(dueButton)
        addSubview(metadataContainer)

        focusActionBtn.title = ""
        focusActionBtn.pressedCornerRadius = 11
        focusActionBtn.pressScale = DotistButtonFeedback.defaultPressScale
        focusActionBtn.feedbackStyle = .luminous
        focusActionGlyph.autoresizingMask = [.width, .height]
        focusActionBtn.addSubview(focusActionGlyph)
        focusActionBtn.setAccessibilityIdentifier("draft-focus-action")

        setupActionButton(addSubtaskBtn, symbol: "plus")
        addSubtaskBtn.setAccessibilityIdentifier("draft-add-subtask")
        setupActionButton(deleteBtn, symbol: "xmark")
        deleteBtn.setAccessibilityIdentifier("draft-delete")
        setupActionButton(pickDueBtn, symbol: "calendar")
        pickDueBtn.setAccessibilityIdentifier("draft-pick-due")

        actionsContainer.wantsLayer = true
        actionsContainer.layer?.masksToBounds = false
        actionsContainer.addSubview(focusActionBtn)
        actionsContainer.addSubview(addSubtaskBtn)
        actionsContainer.addSubview(deleteBtn)
        actionsContainer.addSubview(pickDueBtn)
        addSubview(actionsContainer)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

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
        activeDraftKey = nil
        editor?.detachCallbacks()
        editor?.removeFromSuperview()
        editor = nil
    }

    private func configureMetadataAndActions(
        panel: MainPanelView,
        depth: Int,
        onAddSubtask: @escaping () -> Void
    ) {
        let model = panel.model
        let panelTint = model.themeColor(forGroup: panel.state.groupID)
        for btn in [dueButton, focusActionBtn, addSubtaskBtn, deleteBtn, pickDueBtn] {
            btn.glassTintColor = panelTint
        }

        let dueDate = panel.draftDueDate
        let parsedReminder = panel.draftReminderAt.flatMap(TaskReminder.init(rawValue:))
        let parsedRepeat = panel.draftRepeatRule
        let hasSchedule = dueDate != nil || parsedReminder != nil || parsedRepeat != nil

        if hasSchedule {
            dueButton.isHidden = false
            let todayISO = Date().dotistDay
            let isOverdueDue = dueDate.map { $0 < todayISO } ?? false
            let metaColor: NSColor
            if isOverdueDue {
                metaColor = DotistDesign.danger
            } else if dueDate == todayISO || parsedReminder != nil {
                metaColor = DotistDesign.accent
            } else {
                metaColor = DotistDesign.muted
            }

            repeatGlyph.isHidden = parsedRepeat == nil
            repeatGlyph.tintColor = metaColor
            reminderGlyph.isHidden = parsedReminder == nil
            reminderGlyph.tintColor = metaColor

            let labelText: String
            if let dueDate {
                labelText = model.dueLabel(dueDate)
            } else if let parsedRepeat {
                let repeatText = model.repeatSummary(for: parsedRepeat)
                labelText = parsedReminder.map { "\(repeatText) · \($0.timeString)" } ?? repeatText
            } else if let parsedReminder {
                labelText = parsedReminder.timeString
            } else {
                labelText = ""
            }
            dueLabel.title = labelText
            dueLabel.language = model.language
            dueLabel.textColor = metaColor
            dueLabel.isHidden = labelText.isEmpty

            var tooltipParts: [String] = []
            if let dueDate { tooltipParts.append(model.dueLabel(dueDate)) }
            if let parsedRepeat { tooltipParts.append(model.repeatSummary(for: parsedRepeat)) }
            if let parsedReminder { tooltipParts.append(model.reminderLabel(parsedReminder.rawValue)) }
            let tooltip = tooltipParts.joined(separator: " · ")
            dueButton.toolTip = tooltip.isEmpty ? model.text("设置到期日") : tooltip
            dueButton.setAccessibilityLabel(tooltip.isEmpty ? model.text("设置到期日") : tooltip)
            dueButton.onAction = { [weak panel, weak dueButton] in
                guard let panel, let dueButton else { return }
                panel.openDraftDuePopover(anchor: dueButton)
            }
        } else {
            dueButton.isHidden = true
            repeatGlyph.isHidden = true
            reminderGlyph.isHidden = true
            dueLabel.isHidden = true
            dueButton.toolTip = nil
            dueButton.onAction = nil
        }

        let isDraftFocused = panel.draftFocused
        focusActionGlyph.tintColor = isDraftFocused ? DotistDesign.accent : DotistDesign.muted
        focusActionBtn.onHoverChange = { [weak focusActionGlyph] hovering in
            focusActionGlyph?.tintColor = (isDraftFocused || hovering) ? DotistDesign.accent : DotistDesign.muted
        }
        let focusTip = model.text(isDraftFocused ? "取消当前聚焦" : "设为当前聚焦")
        focusActionBtn.toolTip = focusTip
        focusActionBtn.setAccessibilityLabel(focusTip)
        focusActionBtn.onAction = { [weak self, weak panel] in
            guard let panel else { return }
            panel.draftFocused.toggle()
            panel.reloadListEntries()
            self?.focusEditor()
        }

        addSubtaskBtn.isHidden = depth >= 4
        addSubtaskBtn.toolTip = model.text("添加子任务")
        addSubtaskBtn.setAccessibilityLabel(model.text("添加子任务"))
        addSubtaskBtn.onAction = onAddSubtask

        deleteBtn.toolTip = model.text("取消")
        deleteBtn.setAccessibilityLabel(model.text("取消"))
        deleteBtn.onAction = { [weak panel] in
            panel?.clearInputs()
            panel?.reloadListEntries()
        }

        pickDueBtn.isHidden = hasSchedule
        pickDueBtn.toolTip = model.text("设置到期日")
        pickDueBtn.setAccessibilityLabel(model.text("设置到期日"))
        pickDueBtn.onAction = { [weak panel, weak pickDueBtn] in
            guard let panel, let pickDueBtn else { return }
            panel.openDraftDuePopover(anchor: pickDueBtn)
        }
    }

    func configureTaskDraft(panel: MainPanelView, afterTask: DotistTask, depth: Int) {
        self.depth = depth
        self.groupIndent = afterTask.category != DotistGroup.inboxID ? TaskRowMetrics.groupChildIndent : 0
        bgLayer.backgroundColor = DotistDesign.resolve(DotistDesign.rule, opacity: 0.18, in: effectiveAppearance)
        checkmark.depth = depth
        checkmark.completed = false
        checkmark.childrenCompleted = []

        configureMetadataAndActions(panel: panel, depth: depth) { [weak self, weak panel] in
            guard let panel else { return }
            guard TaskDraftFlow.newTaskTitleToSave(panel.draftTitle) != nil else {
                self?.focusEditor()
                return
            }
            panel.saveDraft(after: afterTask, continueEditing: true, asChildAfterSave: true)
        }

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
            ed.onBlur = { [weak panel] in
                guard let panel, panel.activePopoverKind != .draftDue else { return }
                _ = panel.settleDraftRow(after: afterTask.id, sealHistory: true)
            }
            needsLayout = true
            layout()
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
        ed.onBlur = { [weak panel] in
            guard let panel, panel.activePopoverKind != .draftDue else { return }
            _ = panel.settleDraftRow(after: afterTask.id, sealHistory: true)
        }
        addSubview(ed, positioned: .below, relativeTo: metadataContainer)
        editor = ed
        ed.focus()
        needsLayout = true
        layout()
    }

    func configureGroupDraft(panel: MainPanelView, group: DotistGroup) {
        self.depth = 0
        self.groupIndent = group.id != DotistGroup.inboxID ? TaskRowMetrics.groupChildIndent : 0
        bgLayer.backgroundColor = DotistDesign.resolve(DotistDesign.rule, opacity: 0.18, in: effectiveAppearance)
        checkmark.depth = 0
        checkmark.completed = false
        checkmark.childrenCompleted = []

        configureMetadataAndActions(panel: panel, depth: 0) { [weak self, weak panel] in
            guard let panel else { return }
            guard TaskDraftFlow.newTaskTitleToSave(panel.groupTitles[group.id] ?? "") != nil else {
                self?.focusEditor()
                return
            }
            panel.saveGroupDraft(group, continuing: true, asChildAfterSave: true)
        }

        let key = "group:\(group.id)"
        if activeDraftKey == key, let ed = editor {
            ed.onTextChange = { [weak panel] text in panel?.groupTitles[group.id] = text }
            ed.onCommit = { [weak panel] in panel?.saveGroupDraft(group, continuing: true) }
            ed.onBlur = { [weak panel] in
                guard let panel, panel.activePopoverKind != .draftDue else { return }
                _ = panel.settleGroupDraft(for: group.id, sealHistory: true)
            }
            needsLayout = true
            layout()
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
        ed.onBlur = { [weak panel] in
            guard let panel, panel.activePopoverKind != .draftDue else { return }
            _ = panel.settleGroupDraft(for: group.id, sealHistory: true)
        }
        addSubview(ed, positioned: .below, relativeTo: metadataContainer)
        editor = ed
        ed.focus()
        needsLayout = true
        layout()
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

        var mx: CGFloat = 0
        if !dueButton.isHidden {
            var dx: CGFloat = 0
            if !repeatGlyph.isHidden {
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
            dueButton.frame = CGRect(x: 0, y: 0, width: dx, height: 20)
            mx = dx
        }
        metadataContainer.frame = CGRect(
            x: contentRect.maxX - mx,
            y: contentRect.midY - 10,
            width: mx,
            height: 20
        )

        var ax: CGFloat = 0
        for btn in [focusActionBtn, addSubtaskBtn, deleteBtn, pickDueBtn] where !btn.isHidden {
            btn.frame = CGRect(x: ax, y: 0, width: 22, height: 22)
            ax += 23
        }
        let actionW = max(0, ax > 0 ? ax - 1 : 0)
        let actionFrameInContent = TaskRowActionMetrics.frame(
            row: CGRect(origin: .zero, size: contentRect.size),
            metadataWidth: mx,
            actionWidth: actionW
        )
        actionsContainer.frame = actionFrameInContent.offsetBy(dx: contentRect.minX, dy: 0)

        let lead = TaskRowMetrics.textX(depth) + groupIndent
        let rightLimit: CGFloat
        if actionW > 0 {
            rightLimit = actionsContainer.frame.minX - 6
        } else if mx > 0 {
            rightLimit = metadataContainer.frame.minX - 8
        } else {
            rightLimit = contentRect.maxX
        }
        editor?.frame = CGRect(x: lead, y: 0, width: max(40, rightLimit - lead), height: bounds.height)
    }
}
