import AppKit
import DotistCore

extension MainPanelView {
    func updateGhostFrame() {
        guard let drag,
              let row = rowFrames.first(where: { $0.task.id == drag.taskID && drag.carries($0.task.id, region: $0.region) }) else {
            ghostFrame = .zero
            ghostConnectorView.update(start: nil, end: nil, animated: false)
            return
        }
        ghostFrame = row.frame
        updateGhostConnector(animated: true)
    }

    func updateGhostConnector(animated: Bool) {
        guard let drag, let target = drag.target, target.level > 0, shelfTarget == nil, sideTabTarget == nil,
              let parent = rowFrames.first(where: { $0.task.id == target.parentID && $0.task.category == target.groupID && $0.region == drag.destination?.region }),
              !drag.visibleBlock.isEmpty else {
            ghostConnectorView.update(start: nil, end: nil, animated: false)
            return
        }
        let frame = drag.destination != nil ? ghostFrame : drag.startFrame
        guard frame != .zero else {
            ghostConnectorView.update(start: nil, end: nil, animated: false)
            return
        }
        let parentDepth = model.depth(of: parent.task)
        let start = CGPoint(
            x: parent.frame.minX + TaskRowMetrics.circleX(parentDepth) - TaskRowMetrics.inset + TaskRowMetrics.diameter(parentDepth) / 2,
            y: parent.frame.midY + TaskRowMetrics.diameter(parentDepth) / 2 + 2
        )
        let end = CGPoint(
            x: frame.minX + TaskRowMetrics.circleX(target.level) - TaskRowMetrics.inset - 2,
            y: frame.midY
        )
        ghostConnectorView.update(start: start, end: end, animated: animated)
    }

    func beginRowPointerDown(task: DotistTask, windowPoint: CGPoint) {
        guard !hold.pointerInsideEditor else { return }
        resetPointerDragState()
        let ptInPanel = convert(windowPoint, from: nil)
        activePointerTask = task
        activePointerStartInPanel = ptInPanel
        activePointerStartWindowPoint = windowPoint
        activePointerDragStarted = false
        hold.pointer = ptInPanel

        let taskID = task.id
        activePointerHoldTimer = Timer.scheduledTimer(withTimeInterval: TaskHoldTracker.duration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self,
                      self.activePointerTask?.id == taskID,
                      let start = self.activePointerStartInPanel,
                      !self.activePointerDragStarted,
                      !self.hold.pointerInsideEditor else { return }
                self.activePointerDragStarted = true
                self.hold.lifted = true
                self.reorderRuntime.send(.begin(taskID, start))
            }
        }
    }

    func handleRowPointerDragged(windowPoint: CGPoint, eventTimestamp: TimeInterval? = nil) {
        if let ts = eventTimestamp {
            if ts == lastPointerDragTimestamp { return }
            lastPointerDragTimestamp = ts
        }
        guard let task = activePointerTask, let start = activePointerStartInPanel else { return }
        guard !hold.pointerInsideEditor else { return }
        let current = convert(windowPoint, from: nil)
        hold.pointer = current
        if !activePointerDragStarted {
            guard hypot(current.x - start.x, current.y - start.y) >= 6 else { return }
            activePointerHoldTimer?.invalidate()
            activePointerHoldTimer = nil
            activePointerDragStarted = true
            reorderRuntime.send(.begin(task.id, start))
        }
        reorderRuntime.send(.move(task.id, current))
    }

    func handleRowPointerUp(windowPoint: CGPoint, eventTimestamp: TimeInterval? = nil) {
        if let ts = eventTimestamp {
            if ts == lastPointerUpTimestamp { return }
            lastPointerUpTimestamp = ts
        }
        let task = activePointerTask
        let startWindowPoint = activePointerStartWindowPoint
        let wasDragging = activePointerDragStarted
        let activeDragTaskID = drag?.taskID
        resetPointerDragState()

        if wasDragging, let task {
            let current = convert(windowPoint, from: nil)
            reorderRuntime.send(.end(task.id, current))
            return
        }
        if let activeDragTaskID, drag?.committing == false {
            let current = convert(windowPoint, from: nil)
            reorderRuntime.send(.end(activeDragTaskID, current))
            return
        }
        guard let task, !hold.suppressesClick else { return }
        let ptInTable = taskTableView.convert(windowPoint, from: nil)
        let hitRowIndex = taskTableView.row(at: ptInTable)
        if presentedEntries.indices.contains(hitRowIndex),
           presentedEntries[hitRowIndex].expanded,
           presentedEntries[hitRowIndex].row?.task.id == task.id {
            clickRow(task, edit: true, clickWindowPoint: startWindowPoint)
        }
    }

    func resetPointerDragState() {
        activePointerHoldTimer?.invalidate()
        activePointerHoldTimer = nil
        activePointerTask = nil
        activePointerStartInPanel = nil
        activePointerStartWindowPoint = nil
        activePointerDragStarted = false
        hold.finish()
    }

    func traceReorder(_ event: String, taskID: String? = nil, point: CGPoint? = nil, fields: [String: String] = [:]) {
        guard TaskDragDiagnostics.enabled else { return }
        var context = fields
        context["taskID"] = taskID ?? drag?.taskID ?? "nil"
        context["point"] = "\(point ?? dragMotion.location)"
        context["dragCancelled"] = "\(dragCancelled)"
        context["hasDrag"] = "\(drag != nil)"
        context["committing"] = "\(drag?.committing == true)"
        context["editing"] = "\(editingTaskID != nil)"
        context["draft"] = "\(draftAfterTaskID != nil)"
        context["rowCount"] = "\(rowFrames.count)"
        context["target"] = String(describing: drag?.target)
        context["viewport"] = "\(listViewport)"
        TaskDragDiagnostics.record(event, fields: context)
    }

    func handleReorderInput(_ input: TaskReorderRuntime.Input) {
        switch input {
        case .begin(let id, let point):
            traceReorder("input.begin", taskID: id, point: point)
            guard !dragCancelled, !hold.pointerInsideEditor, drag == nil else { return }
            if editingTaskID != nil || draftAfterTaskID != nil || addingToGroup != nil {
                flushInputsOptimistically()
                if NSApp.keyWindow?.firstResponder is TaskTextView {
                    NSApp.keyWindow?.makeFirstResponder(nil)
                }
            }
            guard let task = model.tasks.first(where: { $0.id == id }) else { return }
            beginReorder(task, at: point)
        case .move(let id, let point):
            traceReorder("input.move", taskID: id, point: point)
            guard !hold.pointerInsideEditor, editingTaskID != id else { return }
            guard !dragCancelled, let activeDrag = drag, activeDrag.taskID == id, !activeDrag.committing else { return }
            dragMotion.location = point
            retargetReorder()
            syncAutoScrollTimer()
            if let currentDrag = drag {
                liftedBlockView.updateLocation(point, drag: currentDrag)
            }
        case .end(let id, let point):
            traceReorder("input.end", taskID: id, point: point)
            guard !dragCancelled, drag?.taskID == id, drag?.committing == false else { return }
            dragMotion.location = point
            finishReorder()
        case .cancel:
            traceReorder("input.cancel")
            cancelReorder()
        }
    }

    private func beginReorder(_ task: DotistTask, at start: CGPoint) {
        hold.dismissedEditingTaskID = nil
        refreshCachedFramesFromTable()
        let liveFrames = reorderRuntime.pickupFrames(self.rowFrames)
        guard let head = liveFrames.first(where: { $0.task.id == task.id && $0.frame.contains(start) })
            ?? liveFrames.first(where: { $0.task.id == task.id }) else { return }

        let hierarchy = TaskHierarchy(model.tasks)
        let selectedIDs = selection.value.ids.contains(task.id) ? Array(selection.value.ids) : [task.id]
        let roots = hierarchy.selectionRoots(ids: selectedIDs, groupIDs: model.groups.map(\.id))
            .sorted { (displayOrder.firstIndex(of: $0.id) ?? 0) < (displayOrder.firstIndex(of: $1.id) ?? 0) }
        let ids = Set(roots.flatMap { [$0.id] + model.descendants(of: $0).map(\.id) })
        let latestTasks = Dictionary(uniqueKeysWithValues: model.tasks.map { ($0.id, $0) })

        var seen: Set<String> = []
        let block = liveFrames.filter { ids.contains($0.task.id) && $0.frame.height > 0 }
            .sorted {
                if ($0.region == head.region) != ($1.region == head.region) { return $0.region == head.region }
                return abs($0.frame.midY - head.frame.midY) < abs($1.frame.midY - head.frame.midY)
            }
            .filter { seen.insert($0.task.id).inserted }
            .sorted { $0.frame.minY < $1.frame.minY }
            .map { row -> TaskListRowFrame in
                guard let fresh = latestTasks[row.task.id] else { return row }
                return TaskListRowFrame(task: fresh, frame: row.frame, sub: row.sub, allTasks: row.allTasks, hideDue: row.hideDue, region: row.region, date: row.date, depth: row.depth)
            }
        guard !block.isEmpty else { return }

        dragMotion.location = start
        var next = TaskListDrag(
            taskID: task.id,
            blockIDs: ids,
            visibleBlock: block,
            startFrame: CGRect(x: head.frame.minX, y: head.frame.minY, width: head.frame.width, height: 32),
            startLocation: start,
            rootIDs: roots.map(\.id),
            sourceDepth: roots.first.map { model.depth(of: $0) } ?? model.depth(of: task),
            subtreeHeight: roots.map { model.subtreeHeight(of: $0) }.max() ?? 0
        )

        let members = liveFrames.filter { !ids.contains($0.task.id) && $0.region == head.region }.sorted { $0.frame.minY < $1.frame.minY }
        let slot = members.prefix { $0.frame.midY < head.frame.midY }.count
        let target = TaskReorderEngine.Target(
            groupID: task.category,
            slot: slot,
            level: next.sourceDepth,
            parentID: roots.first?.parentId,
            beforeID: members.dropFirst(slot).first?.task.id
        )
        let anchor: TaskInsertionSlot = slot < members.count
            ? .before(members[slot].task.id, region: head.region)
            : members.last.map { .after($0.task.id, region: head.region) } ?? .empty(head.region)
        next.destination = .init(target: target, region: head.region, slot: anchor, frame: head.frame, date: nil)

        drag = next
        activeDragBaseEntries = buildListEntries()
        ghostFrame = next.startFrame
        model.beginDrag(task.id, scope: "list:\(state.scope)")
        model.focusId = task.id
        syncAutoScrollTimer()
        updateComposerBar()
        scheduleReload()
        updateLiftedBlock()
    }

    private func retargetReorder() {
        guard var next = drag, !next.committing else { return }
        let location = dragMotion.location
        let screenPoint = reorderRuntime.screenPoint(forListPoint: location)
        let sideTab = screenPoint.flatMap { sideTabDropTarget?($0) }
        sideTabTarget = sideTab
        let shelf = sideTab == nil ? shelfFrames.first(where: { $0.value.contains(location) })?.key : nil
        if shelfTarget != shelf {
            shelfTarget = shelf
            if !groupShelfScroll.isHidden { rebuildGroupShelf() }
        }

        let baseEntries = activeDragBaseEntries ?? buildListEntries()
        let entries = reorderRestEntries(baseEntries, session: next)
        let rows = reorderRuntime.pickupFrames(rowFrames)
        let groups = reorderRuntime.pickupGroupFrames(groupFrames)
        func frame(_ entry: TaskListEntry) -> CGRect? {
            if let row = entry.row { return rows.first { $0.task.id == row.task.id && $0.region == row.region }?.frame }
            return groups.first { $0.region == entry.group?.region }?.frame
        }
        let content = entries.filter { entry in
            guard let bounds = frame(entry) else { return false }
            return entry.row == nil || (entry.expanded && TaskRowVisibility.hasUsableFrame(bounds))
        }

        if let dropGroup = sideTab ?? shelf {
            let target = TaskReorderEngine.Target(groupID: dropGroup, slot: 0, level: 0, parentID: nil, beforeID: nil)
            let region = content.first { $0.group?.id == dropGroup }?.group?.region ?? dropGroup
            let destination = TaskDropDestination(target: target, region: region, slot: .empty(region), frame: .zero, date: nil)
            if destination.target != next.destination?.target || destination.slot != next.destination?.slot || destination.date != next.destination?.date {
                next.destination = destination
                drag = next
                reloadListEntries()
            }
            return
        }

        let center = location.y - min(max(next.startLocation.y - next.startFrame.minY, 0), 32) + 16
        let slot = content.filter { entry in
            guard let bounds = frame(entry) else { return false }
            if entry.group?.region.hasPrefix("today-drop:") == true { return bounds.minY <= center }
            return bounds.midY < center
        }.count
        let preceding = Array(content.prefix(slot))
        let owner = preceding.last.flatMap { entry -> TaskListGroupFrame? in
            let region = entry.row?.region ?? entry.group?.region
            return content.first { $0.group?.region == region }?.group
        } ?? content.first?.group
        guard let group = owner else { return }

        let rootIDSet = Set(next.rootIDs)
        let rootRegions = next.visibleBlock.filter { rootIDSet.contains($0.task.id) }.map(\.region)
        let sourceRegions = rootRegions.isEmpty ? Array(next.visibleBlock.prefix(1).map(\.region)) : rootRegions
        let resolvedSection = TaskDropSection.resolve(sourceRegions: sourceRegions, destinationRegion: group.region, destinationDate: group.date)
        guard resolvedSection.allowed else {
            if next.destination != nil {
                next.destination = nil
                drag = next
                reloadListEntries()
            }
            return
        }

        if state.collapsedGroups.contains(group.id) {
            next.expandedDropGroup = group.id
            state.setGroupCollapsed(false, id: group.id)
            activeDragBaseEntries = nil
        }

        let members = content.compactMap(\.row).filter { $0.region == group.region }
        let rawSlot = preceding.compactMap(\.row).filter { $0.region == group.region }.count
        let engineRows = next.rootIDs.compactMap { id in model.tasks.first { $0.id == id } }.map {
            TaskReorderEngine.Row(id: $0.id, depth: model.depth(of: $0), groupID: $0.category, parentID: $0.parentId, midY: -1)
        } + members.enumerated().map { index, row in
            TaskReorderEngine.Row(id: row.task.id, depth: row.depth, groupID: row.task.category, parentID: row.task.parentId, midY: Double(index))
        }
        guard let target = TaskReorderEngine.target(
            rows: engineRows,
            groups: [.init(id: group.id, minY: -1, maxY: Double(members.count + 1))],
            draggedID: next.rootIDs.first ?? next.taskID,
            blockIDs: next.blockIDs,
            startY: 0,
            offsetY: Double(rawSlot) - 0.5,
            offsetX: location.x - next.startLocation.x,
            subtreeHeight: next.subtreeHeight
        ) else { return }

        let anchor: TaskInsertionSlot = target.slot < members.count
            ? .before(members[target.slot].task.id, region: group.region)
            : members.last.map { .after($0.task.id, region: group.region) } ?? .empty(group.region)
        let destination = TaskDropDestination(target: target, region: group.region, slot: anchor, frame: .zero, date: resolvedSection.dueDate)
        guard destination.target != next.destination?.target || destination.slot != next.destination?.slot || destination.date != next.destination?.date || next.expandedDropGroup != drag?.expandedDropGroup else { return }
        next.destination = destination
        drag = next
        reloadListEntries()
    }

    private func updateLiftedBlock() {
        let selected = drag.map { selection.value.ids.contains($0.taskID) } ?? false
        liftedBlockView.configure(drag: drag, location: dragMotion.location, model: model, selected: selected)
    }

    private func finishReorder() {
        guard let drag, !drag.committing else { return }
        guard let target = drag.target,
              listViewport.contains(dragMotion.location) || shelfTarget != nil || sideTabTarget != nil else {
            cancelReorder()
            return
        }
        self.drag?.committing = true
        let targetDate = drag.destination?.date
        let movedID = drag.rootIDs.first ?? drag.taskID
        let hadFocus = selection.activeFocusedID != nil
        let complete = { [weak self] in
            guard let self else { return }
            self.selection.keepFocus(on: movedID, assertKeyboardFocus: hadFocus, scroll: true)
            self.clearReorder()
            self.selection.ensureValidFocusTarget(in: self.displayOrder)
        }
        if drag.rootIDs.count == 1 {
            model.commitReorder(taskID: drag.rootIDs[0], to: target, dueDate: targetDate, completed: complete, failed: { [weak self] in self?.clearReorder() })
        } else {
            model.change(completed: complete, failed: { [weak self] in self?.clearReorder() }) { store in
                try TaskDragBatch.commit(ids: drag.rootIDs, target: target, dueDate: targetDate, store: store)
            }
        }
    }

    func cancelReorder() {
        resetPointerDragState()
        guard drag != nil, drag?.committing == false else { return }
        dragCancelled = false
        clearReorder()
    }

    private func clearReorder() {
        let hadDrag = drag != nil
        resetPointerDragState()
        drag = nil
        activeDragBaseEntries = nil
        ghostFrame = .zero
        shelfTarget = nil
        sideTabTarget = nil
        autoScrollTimer.stop()
        liftedBlockView.configure(drag: nil, location: .zero, model: model, selected: false)
        ghostConnectorView.update(start: nil, end: nil, animated: false)
        endSideTabDrop?()
        if hadDrag || model.dragId != nil {
            model.endDrag()
        }
        updateComposerBar()
        reloadListEntries()
    }

    private func syncAutoScrollTimer() {
        guard let drag, !drag.committing, shelfTarget == nil, sideTabTarget == nil,
              dragMotion.location.x >= listViewport.minX, dragMotion.location.x <= listViewport.maxX else {
            autoScrollTimer.stop()
            return
        }
        let y = dragMotion.location.y
        let inTopZone = y >= listViewport.minY - 24 && y < listViewport.minY + 24
        let inBottomZone = y > listViewport.maxY - 24 && y <= listViewport.maxY + 24
        autoScrollTimer.setActive(inTopZone || inBottomZone, every: 1.0 / 30.0)
    }

    func autoScrollReorder() {
        guard let drag, !drag.committing, shelfTarget == nil, sideTabTarget == nil,
              dragMotion.location.x >= listViewport.minX, dragMotion.location.x <= listViewport.maxX else { return }
        let y = dragMotion.location.y
        let delta: CGFloat
        if y >= listViewport.minY - 24 && y < listViewport.minY + 24 {
            delta = -max(2, min(14, (listViewport.minY + 24 - y) * 0.45))
        } else if y > listViewport.maxY - 24 && y <= listViewport.maxY + 24 {
            delta = max(2, min(14, (y - listViewport.maxY + 24) * 0.45))
        } else { return }
        if reorderRuntime.scroll(by: delta) {
            refreshCachedFramesFromTable()
            retargetReorder()
        }
    }
}
