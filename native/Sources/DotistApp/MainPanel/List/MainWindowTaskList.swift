import AppKit
import DotistCore
import QuartzCore

/// Custom NSTableView subclass supporting transparent background, blank-area click dismiss, and context menu.
@MainActor
final class DotistTaskTableView: NSTableView {
    var onBlankClick: (() -> Void)?
    var onBlankContextMenu: ((NSEvent, NSView) -> Void)?
    var isRowAccessible: ((Int) -> Bool)?

    override var isOpaque: Bool { false }

    override func accessibilityChildren() -> [Any]? {
        var rows: [Any] = []
        let count = numberOfRows
        rows.reserveCapacity(count)
        for index in 0..<count {
            if let isRowAccessible, !isRowAccessible(index) { continue }
            if let rowView = rowView(atRow: index, makeIfNecessary: false) {
                rows.append(rowView)
            }
        }
        return rows
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let row = self.row(at: pt)
        if row < 0 {
            onBlankClick?()
            return
        }
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let row = self.row(at: pt)
        if row < 0 {
            onBlankContextMenu?(event, self)
            return
        }
        super.rightMouseDown(with: event)
    }
}

extension MainPanelView: NSTableViewDataSource, NSTableViewDelegate {
    #if DEBUG
    static var taskListRenders = 0
    #endif

    func setupTaskList() {
        taskScrollView.drawsBackground = false
        taskScrollView.borderType = .noBorder
        taskScrollView.hasVerticalScroller = true
        taskScrollView.hasHorizontalScroller = false
        taskScrollView.autohidesScrollers = true
        taskScrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 12, right: 0)
        taskScrollView.automaticallyAdjustsContentInsets = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("task-column"))
        column.resizingMask = .autoresizingMask
        taskTableView.addTableColumn(column)
        taskTableView.headerView = nil
        taskTableView.backgroundColor = .clear
        taskTableView.selectionHighlightStyle = .none
        taskTableView.intercellSpacing = .zero
        taskTableView.usesAlternatingRowBackgroundColors = false
        taskTableView.focusRingType = .none
        taskTableView.style = .plain
        taskTableView.dataSource = self
        taskTableView.delegate = self
        taskTableView.onBlankClick = { [weak self] in self?.dismissActiveFocus() }
        taskTableView.onBlankContextMenu = { [weak self] event, view in self?.showListContextMenu(event, in: view) }
        taskTableView.isRowAccessible = { [weak self] row in
            guard let self, self.presentedEntries.indices.contains(row) else { return false }
            let entry = self.presentedEntries[row]
            guard let taskRow = entry.row else { return true }
            return entry.expanded && !self.isArchivingTask(taskRow.task.id)
        }

        taskScrollView.documentView = taskTableView
        taskScrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleTaskScrollBoundsChanged),
            name: NSView.boundsDidChangeNotification,
            object: taskScrollView.contentView
        )
        listHostView.wantsLayer = true
        listHostView.layer?.masksToBounds = true
        taskScrollView.wantsLayer = true
        listHostView.addSubview(taskScrollView)

        contentTransitionOpacity.onMotionChanged = { [weak self] value, offsetY in
            guard let self else { return }
            let alpha = CGFloat(max(0.001, value))
            let transform = abs(offsetY) > 0.01
                ? CATransform3DMakeTranslation(0, offsetY, 0)
                : CATransform3DIdentity
            DotistMotion.disableActions {
                self.taskScrollView.alphaValue = alpha
                self.taskScrollView.layer?.transform = transform
                if !self.emptyStateView.isHidden {
                    self.emptyStateView.alphaValue = alpha
                    self.emptyStateView.layer?.transform = transform
                }
            }
        }
        contentTransitionView.opacity = contentTransitionOpacity
        contentTransitionView.shouldBypassSnapshotForGroupSwitch = { [weak self] from, to in
            self?.canUseLiveGroupDiff(from: from, to: to) ?? false
        }
        contentTransitionView.groupDirectionProvider = { [weak self] from, to in
            // Switching between "All" (superset) and any specific group shares identical
            // group headers & tasks at the same Y coordinates; vertical sliding splits them
            // into double-vision ghosts. Only slide directionally between distinct sibling groups.
            guard let self, let from, let to, from != to else { return 0 }
            let order = self.model.visibleGroups.map(\.id)
            guard let oldIdx = order.firstIndex(of: from),
                  let newIdx = order.firstIndex(of: to) else { return 0 }
            return newIdx > oldIdx ? 1 : -1
        }
        listHostView.addSubview(contentTransitionView)

        emptyStateView.onAdd = { [weak self] in
            guard let self else { return }
            self.focusEmptyStateComposer(self.emptyStateContext)
        }
        listHostView.addSubview(emptyStateView)
        // Keep contentTransitionView above both taskScrollView and emptyStateView so outgoing
        // snapshots always composite cleanly over whichever view is arriving.
        listHostView.addSubview(contentTransitionView, positioned: .above, relativeTo: emptyStateView)

        reorderRuntime.scrollView = taskScrollView
        reorderRuntime.registerPickup(listHostView, role: .viewport)
    }

    func reloadListEntries() {
        #if DEBUG
        Self.taskListRenders += 1
        #endif
        let previousEntries = presentedEntries
        let entries = computePresentedListEntries()
        presentedEntries = entries

        let disabledTransition = drag != nil || model.dragId != nil || DotistMotion.shouldReduceMotion
        contentTransitionView.update(state: state, selection: TaskContentSelection(state: state), disabled: disabledTransition)

        let contextKey = "\(state.groupID ?? "")|\(state.scope)|\(state.activeTag ?? "")|\(customStart ?? "")|\(customEnd ?? "")"
        let scopeKey = "\(state.scope)|\(state.activeTag ?? "")|\(customStart ?? "")|\(customEnd ?? "")"
        let sameContext = !lastRenderedListContext.isEmpty && contextKey == lastRenderedListContext
        let previousGroupID = lastRenderedGroupID
        let sameScope = !lastRenderedScopeKey.isEmpty && scopeKey == lastRenderedScopeKey
        let isAllGroupToggle = sameScope && previousGroupID != state.groupID && (previousGroupID == nil || state.groupID == nil)
        lastRenderedListContext = contextKey
        lastRenderedGroupID = state.groupID
        lastRenderedScopeKey = scopeKey

        let oldIDs = previousEntries.map(\.id)
        let newIDs = entries.map(\.id)
        let canDiffTable = !DotistMotion.shouldReduceMotion
            && window?.isVisible == true
            && taskTableView.numberOfRows == oldIDs.count
            && Set(oldIDs).count == oldIDs.count
            && Set(newIDs).count == newIDs.count
        let hasActiveCollapseMotion = isFinalizingGroupCollapse
            || isFinalizingArchiveFold
            || groupCollapseMotions.values.contains { $0.fraction > 0.001 && $0.fraction < 0.999 }
            || !taskFoldBatches.isEmpty
        let shouldAnimateDrag = drag != nil && canDiffTable
        let sharedIDs = isAllGroupToggle ? Set(oldIDs).intersection(newIDs) : []
        let hasVisibleSharedRow: Bool = {
            guard !sharedIDs.isEmpty else { return false }
            let visible = taskTableView.rows(in: taskTableView.visibleRect)
            guard visible.length > 0 else { return false }
            for rowIdx in visible.location..<(visible.location + visible.length) where previousEntries.indices.contains(rowIdx) {
                if sharedIDs.contains(previousEntries[rowIdx].id) { return true }
            }
            return false
        }()
        let shouldAnimateGroupToggle = isAllGroupToggle
            && drag == nil
            && !hasActiveCollapseMotion
            && canDiffTable
            && editingTaskID == nil
            && draftAfterTaskID == nil
            && addingToGroup == nil
            && !oldIDs.isEmpty
            && !newIDs.isEmpty
            && hasVisibleSharedRow
        let draftRowChanging = oldIDs.contains { $0.hasPrefix("draft:") || $0.hasPrefix("group-draft:") }
            || newIDs.contains { $0.hasPrefix("draft:") || $0.hasPrefix("group-draft:") }
        let editingRowChanging: Bool = {
            guard let editingTaskID else { return false }
            let oldEditing = oldIDs.filter { $0.hasSuffix(":\(editingTaskID)") }
            let newEditing = newIDs.filter { $0.hasSuffix(":\(editingTaskID)") }
            return oldEditing != newEditing
        }()
        let shouldAnimateMutation = sameContext
            && drag == nil
            && !hasActiveCollapseMotion
            && canDiffTable
            && !draftRowChanging
            && !editingRowChanging
            && (!oldIDs.isEmpty || !newIDs.isEmpty)

        if shouldAnimateGroupToggle && contentTransitionView.isTransitioning {
            contentTransitionView.stop(publishOpacity: true)
        }

        if oldIDs == newIDs,
           taskTableView.numberOfRows == entries.count {
            if drag != nil || shouldAnimateGroupToggle {
                // Keep existing row/header views mounted in place so switching between All and a group
                // with identical visible rows performs zero rebuilds and zero flicker.
                refreshVisibleCellsInPlace(isDrag: drag != nil)
            } else {
                refreshVisibleCellsInPlace(isDrag: false, updateAllHeights: true)
            }
        } else if shouldAnimateDrag {
            applyAnimatedTableDiff(from: oldIDs, to: newIDs, style: .drag)
        } else if shouldAnimateGroupToggle {
            applyAnimatedTableDiff(from: oldIDs, to: newIDs, style: .groupToggle)
        } else if shouldAnimateMutation {
            applyAnimatedTableDiff(from: oldIDs, to: newIDs, style: .mutation)
        } else {
            taskTableView.reloadData()
        }
        taskScrollView.layoutSubtreeIfNeeded()
        taskTableView.layoutSubtreeIfNeeded()
        updateEmptyStateView()
        refreshCachedFramesFromTable()
        updateGhostFrame()
        updateGuardRowFrames()
    }

    private enum TableDiffStyle {
        case drag
        case mutation
        case groupToggle
    }

    /// Returns `true` when switching between "All" and a specific group can animate via live
    /// `NSTableView` row diffs (keeping every shared group header & task mounted at full 1.0 opacity
    /// with zero bitmap swap and zero Porter-Duff opacity dip).
    func canUseLiveGroupDiff(from: String?, to: String?) -> Bool {
        guard from != to, (from == nil) != (to == nil) else { return false }
        guard !DotistMotion.shouldReduceMotion,
              window?.isVisible == true,
              drag == nil, model.dragId == nil,
              editingTaskID == nil, draftAfterTaskID == nil, addingToGroup == nil,
              !isFinalizingGroupCollapse,
              !groupCollapseMotions.values.contains(where: { $0.fraction > 0.001 && $0.fraction < 0.999 }),
              !presentedEntries.isEmpty,
              taskTableView.numberOfRows == presentedEntries.count else { return false }
        let sharedGroupID = to ?? from!
        let visible = taskTableView.rows(in: taskTableView.visibleRect)
        guard visible.length > 0 else { return false }
        var hasVisibleShared = false
        for rowIdx in visible.location..<(visible.location + visible.length) where presentedEntries.indices.contains(rowIdx) {
            let entry = presentedEntries[rowIdx]
            if entry.row?.task.category == sharedGroupID || entry.group?.id == sharedGroupID {
                hasVisibleShared = true
                break
            }
        }
        guard hasVisibleShared else { return false }
        if let targetGroup = to {
            let hasRenderedTask = presentedEntries.contains { $0.row?.task.category == targetGroup }
            if !hasRenderedTask {
                let filtered = model.filteredTasks(
                    scope: state.scope,
                    groupID: targetGroup,
                    tag: state.activeTag,
                    customRange: customDateRange
                )
                if filtered.matches.isEmpty { return false }
            }
        }
        return true
    }

    private func refreshVisibleCellsInPlace(isDrag: Bool, updateAllHeights: Bool = false) {
        let visible = taskTableView.rows(in: taskTableView.visibleRect)
        guard visible.length > 0 else {
            if updateAllHeights && !presentedEntries.isEmpty {
                taskTableView.reloadData()
            }
            return
        }
        var headerIndexes = IndexSet()
        var fallbackReloadRows = IndexSet()
        for rowIdx in visible.location..<(visible.location + visible.length) {
            guard presentedEntries.indices.contains(rowIdx) else { continue }
            let entry = presentedEntries[rowIdx]
            let existing = taskTableView.view(atColumn: 0, row: rowIdx, makeIfNecessary: false)
            if isDrag {
                if let cell = existing as? TaskRowCellView {
                    cell.refreshVisualState()
                }
                continue
            }
            switch entry.kind {
            case .taskRow(let info):
                if let cell = existing as? TaskRowCellView {
                    configureTaskRowCell(cell, info: info, entry: entry, rowIndex: rowIdx)
                } else {
                    fallbackReloadRows.insert(rowIdx)
                }
            case .groupHeader(let group, let region, let date, let empty, let afterTaskID, let inset, let visibleHeader):
                if let header = existing as? GroupHeaderCellView {
                    header.configure(panel: self, group: group, region: region, empty: empty, afterTaskID: afterTaskID, topInset: inset, visible: visibleHeader)
                    reorderRuntime.registerPickup(header, role: .group(region), group: TaskListGroupFrame(id: group.id, region: region, frame: .zero, date: date))
                    headerIndexes.insert(rowIdx)
                } else {
                    fallbackReloadRows.insert(rowIdx)
                }
            case .sectionHeader(let title, let key, let danger, let gap, let identifier, let dropGroup, let dropRegion, let dropDate, let actionTitle):
                if let header = existing as? SectionHeaderCellView {
                    configureSectionHeaderCell(header, title: title, key: key, danger: danger, gap: gap, identifier: identifier, dropGroup: dropGroup, dropRegion: dropRegion, dropDate: dropDate, actionTitle: actionTitle)
                } else {
                    fallbackReloadRows.insert(rowIdx)
                }
            case .disclosure(let title, _, let upcoming, let expanded, let gap):
                if let cell = existing as? DisclosureCellView {
                    configureDisclosureCell(cell, title: title, upcoming: upcoming, expanded: expanded, gap: gap)
                } else {
                    fallbackReloadRows.insert(rowIdx)
                }
            case .completedGroupHeader(let group, let count, let key, let gap):
                if let cell = existing as? CompletedGroupHeaderCellView {
                    cell.configure(group: group, count: count, model: model, key: key, topGap: gap)
                } else {
                    fallbackReloadRows.insert(rowIdx)
                }
            case .draftRow(let afterTask, let depth):
                if let draft = existing as? DraftRowCellView {
                    draft.configureTaskDraft(panel: self, afterTask: afterTask, depth: depth)
                    draft.layoutSubtreeIfNeeded()
                } else {
                    fallbackReloadRows.insert(rowIdx)
                }
            case .groupDraft(let group):
                if let draft = existing as? DraftRowCellView {
                    draft.configureGroupDraft(panel: self, group: group)
                    draft.layoutSubtreeIfNeeded()
                } else {
                    fallbackReloadRows.insert(rowIdx)
                }
            case .spacer:
                break
            }
        }
        if !fallbackReloadRows.isEmpty {
            taskTableView.reloadData(forRowIndexes: fallbackReloadRows, columnIndexes: IndexSet(integer: 0))
        }
        if updateAllHeights, !presentedEntries.isEmpty {
            taskTableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<presentedEntries.count))
        } else if !headerIndexes.isEmpty {
            taskTableView.noteHeightOfRows(withIndexesChanged: headerIndexes)
        }
    }

    /// Smoothly animates row/group push-away displacement during drag reorder, smooth fade/collapse on
    /// `All <-> Group` switches (keeping shared rows live at 1.0 opacity), and deletion/insertion mutations.
    private func applyAnimatedTableDiff(from oldIDs: [String], to newIDs: [String], style: TableDiffStyle) {
        let newSet = Set(newIDs)
        let oldSet = Set(oldIDs)
        var working = oldIDs

        var removed = IndexSet()
        for (idx, id) in oldIDs.enumerated() where !newSet.contains(id) {
            removed.insert(idx)
        }
        var inserted = IndexSet()
        for (idx, id) in newIDs.enumerated() where !oldSet.contains(id) {
            inserted.insert(idx)
        }

        let targetCommonOrder = newIDs.filter { oldSet.contains($0) }
        let removeAnim: NSTableView.AnimationOptions
        let insertAnim: NSTableView.AnimationOptions
        let duration: TimeInterval
        switch style {
        case .drag:
            removeAnim = .effectFade
            insertAnim = .effectFade
            duration = 0.16
        case .groupToggle:
            // Pure fade + height collapse keeps surviving group headers and tasks rock-solid at 1.0 opacity
            // and lets groups below glide smoothly into place without overlapping neighbors.
            removeAnim = .effectFade
            insertAnim = .effectFade
            duration = 0.22
        case .mutation:
            removeAnim = [.effectFade, .slideUp]
            insertAnim = [.effectFade, .slideDown]
            duration = 0.22
        }

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = DotistMotion.snappyEaseOut
            taskTableView.beginUpdates()
            if !removed.isEmpty {
                taskTableView.removeRows(at: removed, withAnimation: removeAnim)
                for idx in removed.reversed() {
                    working.remove(at: idx)
                }
            }
            for (targetIdx, id) in targetCommonOrder.enumerated() {
                if let currentIdx = working.firstIndex(of: id), currentIdx != targetIdx {
                    taskTableView.moveRow(at: currentIdx, to: targetIdx)
                    let moved = working.remove(at: currentIdx)
                    working.insert(moved, at: targetIdx)
                }
            }
            if !inserted.isEmpty {
                taskTableView.insertRows(at: inserted, withAnimation: insertAnim)
            }
            taskTableView.endUpdates()
            refreshVisibleCellsInPlace(isDrag: style == .drag)
        }
    }

    func groupCollapseMotion(for groupID: String) -> DisclosureMotion {
        if let existing = groupCollapseMotions[groupID] { return existing }
        let expanded = !state.collapsedGroups.contains(groupID)
        let motion = DisclosureMotion(expanded: expanded)
        motion.onFractionChanged = { [weak self] fraction in
            self?.applyCollapseMotionTick(for: groupID, fraction: fraction)
        }
        groupCollapseMotions[groupID] = motion
        return motion
    }

    func handleCollapsedGroupsChanged(to nextCollapsed: Set<String>) {
        let changed = lastCollapsedGroups.symmetricDifference(nextCollapsed)
        lastCollapsedGroups = nextCollapsed
        pruneStaleInputState()
        let reduced = DotistMotion.shouldReduceMotion
        for groupID in changed {
            let expanded = !nextCollapsed.contains(groupID)
            let motion = groupCollapseMotion(for: groupID)
            motion.setExpanded(expanded, reduceMotion: reduced)
        }
        reloadListEntries()
    }

    /// Pure per-row staggered cascade collapse curve: each row fades out with a gentle upward lift
    /// at full height BEFORE its own height begins reclaiming (bottom row first, top row last).
    /// This starts gliding groups below immediately with zero dead pause and zero horizontal text slicing.
    static func staggeredCollapseMetrics(
        groupRowIndex: Int,
        groupRowCount: Int,
        fraction: CGFloat
    ) -> (fade: CGFloat, lift: CGFloat, heightFactor: CGFloat) {
        let t = max(0, min(1, fraction))
        if t >= 0.999 { return (1, 0, 1) }
        if t <= 0.001 { return (0, -6, 0) }
        let normalizedOrder: CGFloat = groupRowCount > 1
            ? CGFloat(groupRowCount - 1 - groupRowIndex) / CGFloat(groupRowCount - 1)
            : 0
        // Bottom row (normalizedOrder = 0) fades across t in [0.76, 1.00], then collapses across [0.22, 0.76].
        // Top row (normalizedOrder = 1) fades across t in [0.54, 0.78], then collapses across [0.00, 0.54].
        let fadeStart: CGFloat = 1.0 - normalizedOrder * 0.22
        let fadeEnd: CGFloat = max(0.50, fadeStart - 0.24)
        let fade = max(0, min(1, (t - fadeEnd) / max(0.01, fadeStart - fadeEnd)))
        let lift = (1 - fade) * -6

        let collapseStart = fadeEnd
        let collapseEnd: CGFloat = (1 - normalizedOrder) * 0.22
        let rawH = max(0, min(1, (t - collapseEnd) / max(0.01, collapseStart - collapseEnd)))
        let heightFactor = rawH * rawH * (3 - 2 * rawH)
        return (fade, lift, heightFactor)
    }

    func rebuildGroupRowPositionCache() {
        var indicesByGroup: [String: [Int]] = [:]
        for (idx, entry) in presentedEntries.enumerated() {
            guard let row = entry.row else { continue }
            indicesByGroup[row.task.category, default: []].append(idx)
        }
        var cache: [Int: (index: Int, count: Int)] = [:]
        cache.reserveCapacity(presentedEntries.count)
        for indices in indicesByGroup.values {
            let count = max(1, indices.count)
            for (pos, idx) in indices.enumerated() {
                cache[idx] = (pos, count)
            }
        }
        groupRowPositionCache = cache
    }

    private func groupRowPosition(for entryIndex: Int, groupID: String) -> (index: Int, count: Int) {
        groupRowPositionCache[entryIndex] ?? (0, 1)
    }

    private func configureTaskRowCell(_ cell: TaskRowCellView, info: TaskListRowFrame, entry: TaskListEntry, rowIndex: Int) {
        cell.configure(panel: self, row: info)
        let groupFraction: CGFloat
        if info.task.category != DotistGroup.inboxID, let motion = groupCollapseMotions[info.task.category] {
            groupFraction = motion.fraction
        } else {
            groupFraction = entry.expanded ? 1 : 0
        }
        let pos = groupRowPosition(for: rowIndex, groupID: info.task.category)
        let groupMetrics = Self.staggeredCollapseMetrics(groupRowIndex: pos.index, groupRowCount: pos.count, fraction: groupFraction)
        let foldMetrics = taskFoldFraction(for: info.task.id).map(Self.completedRowFoldMetrics(fraction:))
        let fade = groupMetrics.fade * (foldMetrics?.fade ?? 1)
        let lift = groupMetrics.lift + (foldMetrics?.lift ?? 0)
        let paintOnly = !entry.expanded || isArchivingTask(info.task.id)
        cell.applyCollapsePresentation(paintOnly: paintOnly, fade: fade, lift: lift)
        if !paintOnly {
            reorderRuntime.registerPickup(cell.contentArea, role: .row(.before(info.task.id, region: info.region)), row: info)
        }
    }

    private func configureSectionHeaderCell(
        _ cell: SectionHeaderCellView,
        title: String,
        key: String,
        danger: Bool,
        gap: CGFloat,
        identifier: String,
        dropGroup: DotistGroup?,
        dropRegion: String?,
        dropDate: String?,
        actionTitle: String?
    ) {
        let sectionAction: (() -> Void)? = (key == "overdue" && actionTitle != nil) ? { [weak self] in
            self?.deferAllOverdueToToday()
        } : nil
        cell.configure(title: title, language: model.language, danger: danger, topGap: gap, identifier: identifier, actionTitle: actionTitle, onAction: sectionAction)
        if let dropGroup, let dropRegion {
            reorderRuntime.registerPickup(cell, role: .group(dropRegion), group: TaskListGroupFrame(id: dropGroup.id, region: dropRegion, frame: .zero, date: dropDate))
        }
    }

    private func configureDisclosureCell(_ cell: DisclosureCellView, title: String, upcoming: Bool, expanded: Bool, gap: CGFloat) {
        cell.configure(title: title, expanded: expanded, language: model.language, topGap: gap) { [weak self] in
            guard let self else { return }
            if upcoming { self.upcomingOpen.toggle() }
            self.reloadListEntries()
        }
    }

    private func applyCollapseMotionTick(for groupID: String, fraction: CGFloat) {
        var affectedRows = IndexSet()
        let groupIndices = presentedEntries.enumerated().compactMap { idx, entry -> Int? in
            guard let row = entry.row, row.task.category == groupID else { return nil }
            return idx
        }
        let groupRowCount = max(1, groupIndices.count)
        let positionByIndex = Dictionary(uniqueKeysWithValues: groupIndices.enumerated().map { ($1, $0) })

        for (index, entry) in presentedEntries.enumerated() {
            if let row = entry.row, row.task.category == groupID {
                affectedRows.insert(index)
                let pos = positionByIndex[index] ?? 0
                let metrics = Self.staggeredCollapseMetrics(groupRowIndex: pos, groupRowCount: groupRowCount, fraction: fraction)
                if let cell = taskTableView.view(atColumn: 0, row: index, makeIfNecessary: false) as? TaskRowCellView {
                    cell.applyCollapsePresentation(paintOnly: !entry.expanded, fade: metrics.fade, lift: metrics.lift)
                }
            } else if let group = entry.group, group.id == groupID {
                if let cell = taskTableView.view(atColumn: 0, row: index, makeIfNecessary: false) as? GroupHeaderCellView {
                    cell.refreshDisclosureInk()
                }
            }
        }
        let settled = fraction <= 0.001 || fraction >= 0.999
        if !affectedRows.isEmpty {
            taskTableView.noteHeightOfRows(withIndexesChanged: affectedRows)
            taskScrollView.layoutSubtreeIfNeeded()
            taskTableView.layoutSubtreeIfNeeded()
            if settled {
                refreshCachedFramesFromTable()
                updateGuardRowFrames()
            }
        }
        if fraction <= 0.001 && state.collapsedGroups.contains(groupID) {
            let hasClosingRows = presentedEntries.contains { $0.row?.task.category == groupID && !$0.expanded }
            if hasClosingRows {
                isFinalizingGroupCollapse = true
                defer { isFinalizingGroupCollapse = false }
                reloadListEntries()
            }
        }
    }

    /// Smooth row-folding curve for completed tasks/subtasks hiding after the 0.5s grace period
    /// (and unfolding in reverse on Undo). Fades and lifts cleanly while folding height to zero so
    /// rows and groups below glide upward continuously with zero flash or text slicing.
    static func completedRowFoldMetrics(fraction: CGFloat) -> (fade: CGFloat, lift: CGFloat, heightFactor: CGFloat) {
        let t = max(0, min(1, fraction))
        if t >= 0.999 { return (1, 0, 1) }
        if t <= 0.001 { return (0, -6, 0) }
        let fade = max(0, min(1, (t - 0.35) / 0.65))
        let lift = (1 - fade) * -6
        let rawH = max(0, min(1, t / 0.78))
        let heightFactor = rawH * rawH * (3 - 2 * rawH)
        return (fade, lift, heightFactor)
    }

    func applyTaskFoldMotionTick(for batch: TaskRowFoldBatch) {
        let fraction = batch.motion.fraction
        let fold = Self.completedRowFoldMetrics(fraction: fraction)
        var affectedRows = IndexSet()

        for (index, entry) in presentedEntries.enumerated() {
            guard let row = entry.row, batch.taskIDs.contains(row.task.id) else { continue }
            affectedRows.insert(index)
            if let cell = taskTableView.view(atColumn: 0, row: index, makeIfNecessary: false) as? TaskRowCellView {
                let groupFraction: CGFloat
                if row.task.category != DotistGroup.inboxID, let gm = groupCollapseMotions[row.task.category] {
                    groupFraction = gm.fraction
                } else {
                    groupFraction = entry.expanded ? 1 : 0
                }
                let pos = groupRowPosition(for: index, groupID: row.task.category)
                let gmMetrics = Self.staggeredCollapseMetrics(groupRowIndex: pos.index, groupRowCount: pos.count, fraction: groupFraction)
                let paintOnly = !entry.expanded || !batch.expanding
                cell.applyCollapsePresentation(
                    paintOnly: paintOnly,
                    fade: gmMetrics.fade * fold.fade,
                    lift: gmMetrics.lift + fold.lift
                )
            }
        }

        let settled = batch.expanding ? fraction >= 0.999 : fraction <= 0.001
        if !affectedRows.isEmpty {
            taskTableView.noteHeightOfRows(withIndexesChanged: affectedRows)
            taskScrollView.layoutSubtreeIfNeeded()
            taskTableView.layoutSubtreeIfNeeded()
            if settled {
                refreshCachedFramesFromTable()
                updateGuardRowFrames()
            }
        }

        if settled {
            taskFoldBatches.removeAll { $0.id == batch.id }
            if !batch.expanding {
                isFinalizingArchiveFold = true
                defer { isFinalizingArchiveFold = false }
                reloadListEntries()
            } else {
                refreshVisibleCellsInPlace(isDrag: false, updateAllHeights: true)
                refreshCachedFramesFromTable()
                updateGuardRowFrames()
            }
        }
    }

    func computePresentedListEntries() -> [TaskListEntry] {
        let entries = buildListEntries().filter { entry in
            guard let row = entry.row else { return true }
            if entry.expanded { return true }
            let fraction = groupCollapseMotions[row.task.category]?.fraction ?? 0
            return fraction > 0.001
        }
        guard let drag,
              let head = entries.first(where: { $0.row?.task.id == drag.taskID && drag.carries(drag.taskID, region: $0.row?.region ?? "") }),
              let destination = drag.destination else {
            return entries
        }
        var rest = reorderRestEntries(entries, session: drag)
        let index = TaskListEntry.insertionIndex(destination.slot, in: rest)
        rest.insert(head, at: min(index, rest.count))
        return rest
    }

    func reorderRestEntries(_ entries: [TaskListEntry], session: TaskListDrag) -> [TaskListEntry] {
        var rest = entries.filter { entry in
            guard let row = entry.row else { return true }
            return !session.carries(row.task.id, region: row.region)
        }
        if state.scope != "all" || customDateRange != nil {
            let regions = Set(rest.compactMap { $0.row?.region })
            rest.removeAll { entry in
                guard let group = entry.group else { return false }
                if group.region.hasPrefix("today-drop:") { return false }
                return !regions.contains(group.region) && group.region != session.destination?.region
            }
        }
        return rest
    }

    /// Task ID currently promoted to the top `FocusDeckView`, omitted from the regular list below to avoid duplication.
    var hiddenFocusedTaskID: String? {
        guard !isViewingCompletedArchive,
              !manageGroups,
              !manageTags,
              let focused = model.focusedTask,
              !focused.completed,
              editingTaskID != focused.id,
              draftAfterTaskID != focused.id,
              draftParentID != focused.id,
              drag?.taskID != focused.id else { return nil }
        return focused.id
    }

    func buildListEntries() -> [TaskListEntry] {
        var entries: [TaskListEntry] = []
        let cachedPanelTasks = panelTasks
        let cachedPanelTaskIDs = Set(cachedPanelTasks.map(\.id))
        let excludedFocusedID = hiddenFocusedTaskID

        func addHeader(_ group: DotistGroup, region: String, date: String? = nil, empty: Bool, after: DotistTask?, inset: CGFloat = 0, visible: Bool = true) {
            entries.append(TaskListEntry(
                id: "header:" + region,
                group: TaskListGroupFrame(id: group.id, region: region, frame: .zero, date: date),
                kind: .groupHeader(group: group, region: region, date: date, empty: empty, afterTaskID: after?.id, inset: inset, visible: visible)
            ))
        }

        func addRow(_ task: DotistTask, region: String, date: String? = nil, flat: Bool = false, context: Bool = false, previous: String?, next: String?) {
            let depth = model.depth(of: task)
            let rowFrame = TaskListRowFrame(
                task: task,
                frame: .zero,
                sub: depth > 0,
                allTasks: flat,
                hideDue: date != nil,
                region: region,
                date: date,
                depth: depth,
                context: context,
                previous: previous,
                next: next
            )
            let expanded = state.showsGroupContents(task.category, hasHeader: task.category != DotistGroup.inboxID)
            entries.append(TaskListEntry(
                id: "row:" + region + ":" + task.id,
                expanded: expanded,
                row: rowFrame,
                kind: .taskRow(rowFrame)
            ))
            if draftAfterTaskID == task.id && expanded {
                let draftDepth = draftParentID.flatMap { id in model.tasks.first { $0.id == id } }.map { model.depth(of: $0) + 1 } ?? 0
                entries.append(TaskListEntry(
                    id: "draft:" + region + ":" + task.id,
                    kind: .draftRow(afterTask: task, depth: draftDepth)
                ))
            }
        }

        func visibleChildren(of task: DotistTask, result: TaskFilterResult) -> [DotistTask] {
            model.visibleChildren(of: task).filter { child in
                cachedPanelTaskIDs.contains(child.id)
                    && (!child.completed || isRecentlyCompleted(child.id) || isArchivingTask(child.id) || isViewingCompletedArchive || result.contextIDs.contains(child.id))
            }
        }

        func hasVisibleDescendantOrSelf(_ task: DotistTask, result: TaskFilterResult) -> Bool {
            if task.id != excludedFocusedID && !isArchivingTask(task.id) { return true }
            return visibleChildren(of: task, result: result).contains { hasVisibleDescendantOrSelf($0, result: result) }
        }

        func addTree(_ task: DotistTask, region: String, result: TaskFilterResult, previous: String?, next: String?) {
            if task.id != excludedFocusedID {
                addRow(task, region: region, context: result.contextIDs.contains(task.id), previous: previous, next: next)
            }
            let children = visibleChildren(of: task, result: result)
            for (index, child) in children.enumerated() {
                addTree(
                    child,
                    region: region,
                    result: result,
                    previous: index > 0 ? children[index - 1].id : nil,
                    next: index + 1 < children.count ? children[index + 1].id : nil
                )
            }
        }

        func addFlat(_ result: TaskFilterResult, section: String, date: String? = nil) {
            for id in dropGroupIDs.filter({ state.groupID == nil || $0 == state.groupID }) {
                let items = result.tasks.filter { $0.category == id && $0.id != excludedFocusedID }
                guard !items.isEmpty, let group = model.groups.first(where: { $0.id == id }) else { continue }
                let region = section + ":" + id
                let ids = Set(items.map(\.id))
                let heads = items.filter { $0.parentId == nil || !ids.contains($0.parentId!) }
                let children = Dictionary(grouping: items.filter { $0.parentId != nil }, by: { $0.parentId! })
                func outline(_ task: DotistTask) -> [DotistTask] { [task] + (children[task.id] ?? []).flatMap(outline) }
                let ordered = heads.flatMap(outline)
                addHeader(group, region: region, date: date, empty: false, after: heads.last, visible: id != DotistGroup.inboxID)
                for (index, task) in ordered.enumerated() {
                    addRow(
                        task,
                        region: region,
                        date: date,
                        flat: false,
                        context: result.contextIDs.contains(task.id),
                        previous: index > 0 ? ordered[index - 1].id : nil,
                        next: index + 1 < ordered.count ? ordered[index + 1].id : nil
                    )
                }
            }
        }

        func hasVisibleFlatTasks(_ result: TaskFilterResult) -> Bool {
            result.tasks.contains { $0.id != excludedFocusedID }
        }

        func addSection(_ title: String, result: TaskFilterResult, key: String, date: String? = nil, gap: CGFloat = 0, actionTitle: String? = nil) {
            guard hasVisibleFlatTasks(result) else { return }
            entries.append(TaskListEntry(
                id: "section:" + key,
                kind: .sectionHeader(
                    title: model.text(title),
                    key: key,
                    danger: title == "已逾期",
                    gap: gap,
                    identifier: "section-heading:\(title)",
                    dropGroup: nil,
                    dropRegion: nil,
                    dropDate: nil,
                    actionTitle: actionTitle
                )
            ))
            addFlat(result, section: key, date: date)
        }

        func addDisclosure(_ title: String, result: TaskFilterResult, upcoming: Bool, gap: CGFloat) {
            let key = upcoming ? "upcoming" : "completed"
            let open = upcoming ? upcomingOpen : false
            entries.append(TaskListEntry(
                id: "disclosure:" + key,
                kind: .disclosure(title: model.text(title), key: key, upcoming: upcoming, expanded: open, gap: gap)
            ))
            if open { addFlat(result, section: key) }
        }

        let graceIDs = Set(recentlyCompletedTaskIDs.keys).union(archivingTaskIDs)
        let filtering = TaskFiltering(model.tasks)

        if state.scope == "all" && customDateRange == nil {
            guard !showsEmptyState else { return [] }
            let groups = model.groups.filter { dropGroupIDs.contains($0.id) && (state.groupID == nil || state.groupID == $0.id) }
                .sorted { dropGroupIDs.firstIndex(of: $0.id)! < dropGroupIDs.firstIndex(of: $1.id)! }
            var first = true
            for group in groups {
                let open = pinFiltered(model.filteredTasks(scope: "all", groupID: group.id, tag: state.activeTag), groupID: group.id, completed: false)
                let done = pinFiltered(model.filteredTasks(scope: "done", groupID: group.id, tag: state.activeTag), groupID: group.id, completed: true)
                let merged = filtering.mergingRecentlyCompleted(into: open, from: done, graceIDs: graceIDs)
                let activeRoots = merged.roots
                let hasRemainingRoots = activeRoots.contains { hasVisibleDescendantOrSelf($0, result: merged) }
                let visible = group.id != DotistGroup.inboxID
                // Omit the hidden empty Inbox placeholder header when not dragging so switching between
                // "All" and the first visible group keeps every group header and task at the exact same Y.
                let needsHiddenInboxHeader = !visible && (hasRemainingRoots || drag != nil || addingToGroup == group.id)
                if visible || needsHiddenInboxHeader {
                    let lastVisibleRoot = activeRoots.last { $0.id != excludedFocusedID }
                    addHeader(group, region: group.id, empty: !hasRemainingRoots, after: lastVisibleRoot, inset: first ? 6 : 8, visible: visible)
                    if visible || hasRemainingRoots { first = false }
                }
                for (index, task) in activeRoots.enumerated() {
                    addTree(
                        task,
                        region: group.id,
                        result: merged,
                        previous: index > 0 ? activeRoots[index - 1].id : nil,
                        next: index + 1 < activeRoots.count ? activeRoots[index + 1].id : nil
                    )
                }
                if state.showsGroupContents(group.id, hasHeader: visible), addingToGroup == group.id {
                    entries.append(TaskListEntry(id: "group-draft:" + group.id, kind: .groupDraft(group: group)))
                }
            }
        } else if let values = state.todayAgenda(in: model) {
            var hasSection = false
            let overdueDone = model.filteredTasks(scope: "overdue", groupID: state.groupID, tag: state.activeTag, completed: true)
            let overdueWithGrace = filtering.mergingRecentlyCompleted(into: values.overdue, from: overdueDone, graceIDs: graceIDs)
            let todayDone = model.filteredTasks(scope: "today", groupID: state.groupID, tag: state.activeTag, completed: true)
            let todayWithGrace = filtering.mergingRecentlyCompleted(into: values.today, from: todayDone, graceIDs: graceIDs)
            if hasVisibleFlatTasks(overdueWithGrace) {
                let action = values.overdue.matches.isEmpty ? nil : model.text("全部顺延今天")
                addSection("已逾期", result: overdueWithGrace, key: "overdue", gap: 0, actionTitle: action)
                hasSection = true
            }
            if hasVisibleFlatTasks(todayWithGrace) {
                if hasSection { entries.append(TaskListEntry(id: "today-gap", kind: .spacer(height: 20))) }
                addFlat(todayWithGrace, section: "today", date: Date().dotistDay)
                hasSection = true
            } else if drag != nil, hasVisibleFlatTasks(overdueWithGrace) || (upcomingOpen && hasVisibleFlatTasks(values.upcoming)) {
                let targetGroupID = state.groupID ?? drag?.visibleBlock.first?.task.category ?? DotistGroup.inboxID
                if let group = model.groups.first(where: { $0.id == targetGroupID }) ?? model.groups.first {
                    if hasSection { entries.append(TaskListEntry(id: "today-gap", kind: .spacer(height: 20))) }
                    let today = Date().dotistDay
                    let region = "today-drop:" + group.id
                    entries.append(TaskListEntry(
                        id: "header:" + region,
                        group: TaskListGroupFrame(id: group.id, region: region, frame: .zero, date: today),
                        kind: .sectionHeader(
                            title: model.text("今天"),
                            key: region,
                            danger: false,
                            gap: 0,
                            identifier: "section-heading:today-drop",
                            dropGroup: group,
                            dropRegion: region,
                            dropDate: today
                        )
                    ))
                    hasSection = true
                }
            }
            if upcomingOpen {
                let upcomingRange = TaskDateRange(
                    Calendar.current.date(byAdding: .day, value: 1, to: Date())!.dotistDay,
                    Calendar.current.date(byAdding: .day, value: 7, to: Date())!.dotistDay
                )
                let upcomingDone = model.filteredTasks(scope: "today", groupID: state.groupID, tag: state.activeTag, customRange: upcomingRange, completed: true)
                let upcomingWithGrace = filtering.mergingRecentlyCompleted(into: values.upcoming, from: upcomingDone, graceIDs: graceIDs)
                if !upcomingWithGrace.matches.isEmpty {
                    addDisclosure("接下来 {n} 天".replacingOccurrences(of: "{n}", with: "7"), result: upcomingWithGrace, upcoming: true, gap: hasSection ? 20 : 0)
                }
            }
        } else {
            let result = dateFilterResult()
            if customDateRange == nil && state.scope == "overdue" {
                let merged = filtering.mergingRecentlyCompleted(into: result, from: dateFilterResult(completed: true), graceIDs: graceIDs)
                if !merged.matches.isEmpty {
                    let action = result.matches.isEmpty ? nil : model.text("全部顺延今天")
                    addSection("已逾期", result: merged, key: "overdue", actionTitle: action)
                }
            } else if customDateRange == nil && state.scope == "undated" {
                let merged = filtering.mergingRecentlyCompleted(into: result, from: dateFilterResult(completed: true), graceIDs: graceIDs)
                addFlat(merged, section: "undated")
            } else if customDateRange == nil && state.scope == "done" {
                let archiveSections = filtering.completedArchiveSections(from: result, groupOrder: dropGroupIDs)
                for (sectionIdx, section) in archiveSections.enumerated() {
                    let bucketKey = "done:\(section.bucket.rawValue)"
                    entries.append(TaskListEntry(
                        id: "section:" + bucketKey,
                        kind: .sectionHeader(
                            title: model.text(section.bucket.titleKey),
                            key: bucketKey,
                            danger: false,
                            gap: sectionIdx > 0 ? 20 : 0,
                            identifier: "section-heading:\(bucketKey)",
                            dropGroup: nil,
                            dropRegion: nil,
                            dropDate: nil,
                            actionTitle: nil
                        )
                    ))
                    for (groupIdx, archiveGroup) in section.groups.enumerated() {
                        let groupKey = "\(section.bucket.rawValue):\(archiveGroup.groupID)"
                        if state.groupID == nil, let group = model.groups.first(where: { $0.id == archiveGroup.groupID }) {
                            entries.append(TaskListEntry(
                                id: "completed-group:" + groupKey,
                                kind: .completedGroupHeader(
                                    group: group,
                                    count: archiveGroup.result.matches.count,
                                    key: groupKey,
                                    gap: groupIdx > 0 ? 10 : 2
                                )
                            ))
                        }
                        let items = archiveGroup.result.tasks
                        let ids = Set(items.map(\.id))
                        let heads = items.filter { $0.parentId == nil || !ids.contains($0.parentId!) }
                        let childrenByParent = Dictionary(grouping: items.filter { $0.parentId != nil }, by: { $0.parentId! })
                        func outline(_ task: DotistTask) -> [DotistTask] { [task] + (childrenByParent[task.id] ?? []).flatMap(outline) }
                        let ordered = heads.flatMap(outline)
                        let region = "done:" + groupKey
                        for (rowIdx, task) in ordered.enumerated() {
                            addRow(
                                task,
                                region: region,
                                date: nil,
                                flat: false,
                                context: archiveGroup.result.contextIDs.contains(task.id),
                                previous: rowIdx > 0 ? ordered[rowIdx - 1].id : nil,
                                next: rowIdx + 1 < ordered.count ? ordered[rowIdx + 1].id : nil
                            )
                        }
                    }
                }
            } else {
                let done = dateFilterResult(completed: true)
                let merged = filtering.mergingRecentlyCompleted(into: result, from: done, graceIDs: graceIDs)
                let dates = Array(Set(merged.matches.compactMap(\.dueDate))).sorted()
                for (index, date) in dates.enumerated() {
                    let dayOpen = dateFilterResult(range: TaskDateRange(date, date))
                    let dayDone = dateFilterResult(completed: true, range: TaskDateRange(date, date))
                    let dayMerged = filtering.mergingRecentlyCompleted(into: dayOpen, from: dayDone, graceIDs: graceIDs)
                    addSection(model.dueLabel(date), result: dayMerged, key: date, date: date, gap: index > 0 ? 20 : 0)
                }
            }
        }

        if showsEmptyState && emptyStateMinimumTop > 0 {
            entries.append(TaskListEntry(id: "empty-state-spacer", kind: .spacer(height: max(emptyStateView.contentHeight + 48, 136))))
        }
        return entries
    }

    private func pinFiltered(_ result: TaskFilterResult, groupID: String? = nil, completed: Bool? = nil) -> TaskFilterResult {
        guard let pinnedID = pinnedFilteredTaskID ?? drag?.taskID,
              state.activeTag != nil,
              let task = model.tasks.first(where: { $0.id == pinnedID }),
              (groupID == nil || task.category == groupID),
              (completed == nil || task.completed == completed) else { return result }
        return result.including(pinnedID: pinnedID, in: model.tasks)
    }

    var emptyStateContext: TaskEmptyState {
        TaskEmptyState(scope: state.scope, groupID: state.groupID, customRange: customDateRange)
    }

    var showsEmptyState: Bool {
        let graceIDs = Set(recentlyCompletedTaskIDs.keys).union(archivingTaskIDs)
        if customDateRange == nil && state.scope == "all" {
            return !panelTasks.contains { !$0.completed || graceIDs.contains($0.id) }
        }
        if let sections = state.todayAgenda(in: model) {
            let hasOverdueGrace = !graceIDs.isEmpty
                && model.filteredTasks(scope: "overdue", groupID: state.groupID, tag: state.activeTag, completed: true)
                    .matches.contains { graceIDs.contains($0.id) }
            let hasTodayGrace = !graceIDs.isEmpty
                && model.filteredTasks(scope: "today", groupID: state.groupID, tag: state.activeTag, completed: true)
                    .matches.contains { graceIDs.contains($0.id) }
            return sections.openCount == 0
                && !hasOverdueGrace
                && !hasTodayGrace
                && !(upcomingOpen && !sections.upcoming.matches.isEmpty)
        }
        let result = dateFilterResult()
        if !result.matches.isEmpty { return false }
        if !graceIDs.isEmpty && !isViewingCompletedArchive {
            if dateFilterResult(completed: true).matches.contains(where: { graceIDs.contains($0.id) }) {
                return false
            }
        }
        return true
    }

    var emptyStateMinimumTop: CGFloat {
        if let sections = state.todayAgenda(in: model) {
            let hasUpcoming = upcomingOpen && !sections.upcoming.matches.isEmpty
            return hasUpcoming ? 44 : 0
        }
        return 0
    }

    @objc private func handleTaskScrollBoundsChanged() {
        syncEmptyStateFrame()
        refreshCachedFramesFromTable()
        updateGuardRowFrames()
    }

    func syncEmptyStateFrame() {
        guard !emptyStateView.isHidden else { return }
        let scrollY = taskScrollView.contentView.bounds.origin.y
        let listBounds = listHostView.bounds
        let neededH = max(listBounds.height, emptyStateView.minimumTop + emptyStateView.contentHeight + 24)
        emptyStateView.frame = CGRect(x: 0, y: -scrollY, width: listBounds.width, height: neededH)
        emptyStateView.layoutSubtreeIfNeeded()
    }

    func updateEmptyStateView() {
        let wasHidden = emptyStateView.isHidden
        let show = showsEmptyState
        emptyStateView.isHidden = !show
        guard show else {
            emptyStateView.alphaValue = 1
            emptyStateView.layer?.transform = CATransform3DIdentity
            return
        }
        let ctx = emptyStateContext
        emptyStateView.minimumTop = emptyStateMinimumTop
        emptyStateView.configure(
            title: model.text(ctx.title),
            hint: ctx.hint.map { model.text($0) },
            allowsAdding: ctx.allowsAdding,
            addAccessibilityLabel: model.text(TaskEmptyState.addAccessibilityLabel),
            language: model.language
        )
        syncEmptyStateFrame()
        if contentTransitionView.isTransitioning {
            // Let the unified directional group transition drive emptyStateView's fade & glide.
            let offsetY = contentTransitionOpacity.offsetY
            let transform = abs(offsetY) > 0.01
                ? CATransform3DMakeTranslation(0, offsetY, 0)
                : CATransform3DIdentity
            DotistMotion.disableActions {
                emptyStateView.alphaValue = CGFloat(max(0.001, contentTransitionOpacity.value))
                emptyStateView.layer?.transform = transform
            }
            if wasHidden && !DotistMotion.shouldReduceMotion && window?.isVisible == true {
                emptyStateView.animateGuideDrawIn()
            }
        } else if wasHidden && !DotistMotion.shouldReduceMotion && window?.isVisible == true {
            emptyStateView.alphaValue = 0
            emptyStateView.layer?.transform = CATransform3DIdentity
            DotistMotion.animate(duration: 0.2, timingFunction: DotistMotion.snappyEaseOut) {
                self.emptyStateView.animator().alphaValue = 1
            }
            emptyStateView.animateGuideDrawIn()
        } else {
            emptyStateView.alphaValue = 1
            emptyStateView.layer?.transform = CATransform3DIdentity
        }
    }

    func refreshCachedFramesFromTable() {
        var rows: [TaskListRowFrame] = []
        var groups: [TaskListGroupFrame] = []
        reorderRuntime.clearRegisteredRows()

        for (index, entry) in presentedEntries.enumerated() {
            let rawRect = taskTableView.rect(ofRow: index)
            let groupIndent: CGFloat = (entry.row?.task.category != nil && entry.row?.task.category != DotistGroup.inboxID)
                ? TaskRowMetrics.groupChildIndent
                : 0
            let leftPad = TaskRowMetrics.inset + groupIndent
            let paddedRect = CGRect(x: rawRect.minX + leftPad, y: rawRect.minY, width: max(0, rawRect.width - leftPad - TaskRowMetrics.inset), height: rawRect.height)
            let inPanel = convert(paddedRect, from: taskTableView)
            if var row = entry.row {
                guard entry.expanded, !isArchivingTask(row.task.id) else { continue }
                row.frame = inPanel
                rows.append(row)
                if let cell = taskTableView.view(atColumn: 0, row: index, makeIfNecessary: false) as? TaskRowCellView {
                    reorderRuntime.registerPickup(cell.contentArea, role: .row(.before(row.task.id, region: row.region)), row: row)
                }
            } else if let group = entry.group {
                let gf = TaskListGroupFrame(id: group.id, region: group.region, frame: inPanel, date: group.date)
                groups.append(gf)
                if let cell = taskTableView.view(atColumn: 0, row: index, makeIfNecessary: false) {
                    reorderRuntime.registerPickup(cell, role: .group(group.region), group: gf)
                }
            }
        }
        rowFrames = rows
        groupFrames = groups
        reorderRuntime.setValidRowSlots(Set(rows.map { .before($0.task.id, region: $0.region) }))
    }

    func scrollToTaskID(_ id: String) {
        guard let index = presentedEntries.firstIndex(where: { $0.row?.task.id == id }) else { return }
        taskTableView.scrollRowToVisible(index)
    }

    func scrollToGroupID(_ id: String) {
        guard let index = presentedEntries.firstIndex(where: { $0.group?.id == id }) else { return }
        taskTableView.scrollRowToVisible(index)
    }

    func refreshVisibleTaskRowAppearance() {
        let visibleRange = taskTableView.rows(in: taskTableView.visibleRect)
        guard visibleRange.length > 0 else { return }
        for idx in visibleRange.location..<(visibleRange.location + visibleRange.length) {
            if let cell = taskTableView.view(atColumn: 0, row: idx, makeIfNecessary: false) as? TaskRowCellView {
                cell.refreshVisualState()
            }
        }
    }

    func showListContextMenu(_ event: NSEvent, in view: NSView) {
        let menu = NSMenu()
        if model.canUndoAgentAction {
            let undoAI = NSMenuItem(title: model.text("撤销 AI 改动"), action: #selector(handleUndoAgentMenu), keyEquivalent: "")
            undoAI.image = ContextMenuActionItem.menuSymbol("arrow.uturn.backward")
            undoAI.target = self
            menu.addItem(undoAI)
            menu.addItem(.separator())
        }
        let addGroup = NSMenuItem(title: model.text("新建分组…"), action: #selector(handleOpenGroupsMenu), keyEquivalent: "")
        addGroup.image = ContextMenuActionItem.menuSymbol("folder.badge.plus")
        addGroup.target = self
        menu.addItem(addGroup)
        let mg = NSMenuItem(title: model.text("管理分组…"), action: #selector(handleOpenGroupsMenu), keyEquivalent: "")
        mg.image = ContextMenuActionItem.menuSymbol("folder")
        mg.target = self
        menu.addItem(mg)
        let mt = NSMenuItem(title: model.text("管理标签…"), action: #selector(handleOpenTagsMenu), keyEquivalent: "")
        mt.image = ContextMenuActionItem.menuSymbol("tag")
        mt.target = self
        menu.addItem(mt)
        menu.addItem(.separator())
        let views = NSMenuItem(title: model.text("任务视图"), action: #selector(handleShowViewsMenu), keyEquivalent: "")
        views.image = ContextMenuActionItem.menuSymbol("rectangle.split.2x1")
        views.target = self
        menu.addItem(views)
        let col = NSMenuItem(title: model.text("收起为悬浮球"), action: #selector(handleCollapseMenu), keyEquivalent: "")
        col.image = ContextMenuActionItem.menuSymbol("arrow.down.right.and.arrow.up.left")
        col.target = self
        menu.addItem(col)
        menu.addItem(.separator())
        let settings = NSMenuItem(title: model.text("设置…"), action: #selector(handleShowSettingsMenu), keyEquivalent: "")
        settings.image = ContextMenuActionItem.menuSymbol("gearshape")
        settings.target = self
        menu.addItem(settings)
        let quit = NSMenuItem(title: model.text("退出 Dotist"), action: #selector(handleQuitMenu), keyEquivalent: "")
        quit.image = ContextMenuActionItem.menuSymbol("power")
        quit.target = self
        menu.addItem(quit)
        isContextMenuOpen = true
        defer { isContextMenuOpen = false }
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    @objc private func handleUndoAgentMenu() { model.undoLastAgentAction { [weak self] in self?.showNotice("已撤销 AI 改动") } }
    @objc private func handleOpenGroupsMenu() { manageGroups = true }
    @objc private func handleOpenTagsMenu() { manageTags = true }
    @objc private func handleShowViewsMenu() { showViews() }
    @objc private func handleCollapseMenu() { collapse() }
    @objc private func handleShowSettingsMenu() { showSettings() }
    @objc private func handleQuitMenu() { NSApp.terminate(nil) }

    func deferAllOverdueToToday() {
        let overdueTasks: [DotistTask]
        if let sections = state.todayAgenda(in: model) {
            overdueTasks = sections.overdue.matches
        } else {
            overdueTasks = model.filteredTasks(scope: "overdue", groupID: state.groupID, tag: state.activeTag).matches
        }
        guard !overdueTasks.isEmpty else { return }
        let count = overdueTasks.count
        model.deferTasksToToday(overdueTasks) { [weak self] in
            guard let self else { return }
            self.showNotice(self.model.text("已顺延 {n} 条到今天").replacingOccurrences(of: "{n}", with: "\(count)"))
        }
    }

    // MARK: - NSTableViewDataSource

    func numberOfRows(in tableView: NSTableView) -> Int {
        presentedEntries.count
    }

    // MARK: - NSTableViewDelegate

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard presentedEntries.indices.contains(row) else { return 32 }
        switch presentedEntries[row].kind {
        case .taskRow(let info):
            let carried = drag?.carries(info.task.id, region: info.region) == true
            let baseHeight: CGFloat
            if carried {
                baseHeight = 32
            } else if editingTaskID == info.task.id {
                baseHeight = max(editHeight, TaskRowMetrics.height(info.depth, titleHeight: 20))
            } else {
                baseHeight = TaskRowMetrics.height(info.depth, titleHeight: 20)
            }
            var heightFactor: CGFloat = 1
            let hasHeader = info.task.category != DotistGroup.inboxID
            if hasHeader, let motion = groupCollapseMotions[info.task.category], motion.fraction < 0.999 {
                let pos = groupRowPosition(for: row, groupID: info.task.category)
                let metrics = Self.staggeredCollapseMetrics(groupRowIndex: pos.index, groupRowCount: pos.count, fraction: motion.fraction)
                heightFactor *= metrics.heightFactor
            }
            if let foldFraction = taskFoldFraction(for: info.task.id) {
                heightFactor *= Self.completedRowFoldMetrics(fraction: foldFraction).heightFactor
            }
            if heightFactor < 0.999 {
                return max(0.5, baseHeight * heightFactor)
            }
            return baseHeight
        case .groupHeader(_, _, _, _, _, let inset, let visible):
            return visible ? (32 + inset) : max(1, inset)
        case .sectionHeader(_, _, _, let gap, _, _, _, _, _):
            return 34 + gap
        case .disclosure(_, _, _, _, let gap):
            return 28 + gap
        case .completedGroupHeader(_, _, _, let gap):
            return 24 + gap
        case .draftRow(_, let depth):
            return max(draftHeight, TaskRowMetrics.height(depth, titleHeight: 20))
        case .groupDraft:
            return max(draftHeight, 32)
        case .spacer(let height):
            return height
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard presentedEntries.indices.contains(row) else { return nil }
        let entry = presentedEntries[row]
        switch entry.kind {
        case .taskRow(let info):
            let id = NSUserInterfaceItemIdentifier("TaskRowCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? TaskRowCellView) ?? {
                let c = TaskRowCellView(frame: .zero)
                c.identifier = id
                return c
            }()
            configureTaskRowCell(cell, info: info, entry: entry, rowIndex: row)
            return cell

        case .groupHeader(let group, let region, let date, let empty, let afterTaskID, let inset, let visible):
            let id = NSUserInterfaceItemIdentifier("GroupHeaderCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? GroupHeaderCellView) ?? {
                let c = GroupHeaderCellView(frame: .zero)
                c.identifier = id
                return c
            }()
            cell.configure(panel: self, group: group, region: region, empty: empty, afterTaskID: afterTaskID, topInset: inset, visible: visible)
            reorderRuntime.registerPickup(cell, role: .group(region), group: TaskListGroupFrame(id: group.id, region: region, frame: .zero, date: date))
            return cell

        case .sectionHeader(let title, let key, let danger, let gap, let identifier, let dropGroup, let dropRegion, let dropDate, let actionTitle):
            let id = NSUserInterfaceItemIdentifier("SectionHeaderCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? SectionHeaderCellView) ?? {
                let c = SectionHeaderCellView(frame: .zero)
                c.identifier = id
                return c
            }()
            configureSectionHeaderCell(cell, title: title, key: key, danger: danger, gap: gap, identifier: identifier, dropGroup: dropGroup, dropRegion: dropRegion, dropDate: dropDate, actionTitle: actionTitle)
            return cell

        case .disclosure(let title, _, let upcoming, let expanded, let gap):
            let id = NSUserInterfaceItemIdentifier("DisclosureCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? DisclosureCellView) ?? {
                let c = DisclosureCellView(frame: .zero)
                c.identifier = id
                return c
            }()
            configureDisclosureCell(cell, title: title, upcoming: upcoming, expanded: expanded, gap: gap)
            return cell

        case .completedGroupHeader(let group, let count, let key, let gap):
            let id = NSUserInterfaceItemIdentifier("CompletedGroupHeaderCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? CompletedGroupHeaderCellView) ?? {
                let c = CompletedGroupHeaderCellView(frame: .zero)
                c.identifier = id
                return c
            }()
            cell.configure(group: group, count: count, model: model, key: key, topGap: gap)
            return cell

        case .draftRow(let afterTask, let depth):
            let id = NSUserInterfaceItemIdentifier("DraftRowCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? DraftRowCellView) ?? {
                let c = DraftRowCellView(frame: .zero)
                c.identifier = id
                return c
            }()
            cell.configureTaskDraft(panel: self, afterTask: afterTask, depth: depth)
            return cell

        case .groupDraft(let group):
            let id = NSUserInterfaceItemIdentifier("GroupDraftCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? DraftRowCellView) ?? {
                let c = DraftRowCellView(frame: .zero)
                c.identifier = id
                return c
            }()
            cell.configureGroupDraft(panel: self, group: group)
            return cell

        case .spacer:
            let id = NSUserInterfaceItemIdentifier("SpacerCell")
            let cell = tableView.makeView(withIdentifier: id, owner: self) ?? {
                let c = NSTableCellView(frame: .zero)
                c.identifier = id
                return c
            }()
            return cell
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
}
