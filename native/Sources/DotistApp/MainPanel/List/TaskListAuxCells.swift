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
