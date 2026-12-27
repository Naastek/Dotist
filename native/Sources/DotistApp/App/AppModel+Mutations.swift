import DotistCore
import Foundation

@MainActor
extension AppModel {
    func complete(_ task: DotistTask) {
        let shouldCheckSpawn = !task.completed && task.repeatRule != nil
        changeWithValue(completed: { [weak self] _, spawnedNext in
            guard let self else { return }
            if !task.completed {
                self.notifications.acknowledgeReminder(taskID: task.id)
            }
            if let next = spawnedNext, let nextDue = next.dueDate {
                self.repeatNotice = (id: UUID(), title: next.title, nextDueDate: nextDue)
            }
            self.reconcileNotifications()
        }) { store -> DotistTask? in
            let updated = try store.patchTask(id: task.id, completed: !task.completed)
            return shouldCheckSpawn ? try store.spawnedNextTask(for: updated) : nil
        }
    }

    func clearRepeatNotice(_ id: UUID? = nil) {
        if id == nil || repeatNotice?.id == id {
            repeatNotice = nil
        }
    }

    func undoCompletion(taskIDs: [String]) {
        let targetIDs = Set(taskIDs)
        guard !targetIDs.isEmpty else { return }
        // Consume the top undo entry directly when it matches this exact completion so
        // ⌘Z and the completion toast stay unified (including auto-completed subtasks).
        if canUndoAction,
           let lastEntry = undoEntries.last,
           lastEntry.source == .user {
            let patch = lastEntry.patch
            let beforeByID = Dictionary(uniqueKeysWithValues: patch.before.tasks.map { ($0.id, $0) })
            let newlyCompletedInPatch = Set(patch.after.tasks.compactMap { after -> String? in
                guard after.completed, let before = beforeByID[after.id], !before.completed else { return nil }
                return after.id
            })
            if newlyCompletedInPatch == targetIDs {
                undoLast()
                return
            }
        }
        let stillCompletedIDs = tasks
            .filter { targetIDs.contains($0.id) && $0.completed && $0.deletedAt == nil }
            .map(\.id)
        guard !stillCompletedIDs.isEmpty else { return }
        change { store in
            for id in stillCompletedIDs {
                _ = try store.patchTask(id: id, completed: false)
            }
        }
    }

    func setSchedule(
        _ task: DotistTask,
        dueDate: String?,
        reminderAt: String?,
        repeatRule: TaskRecurrence?,
        completed: (() -> Void)? = nil
    ) {
        let shouldAutoEnable = reminderAt != nil && !settings.notificationsEnabled
        change(completed: { [weak self] in
            if reminderAt == nil {
                self?.notifications.acknowledgeReminder(taskID: task.id)
            }
            if shouldAutoEnable {
                self?.enableNotificationsForReminderIfNeeded()
            }
            completed?()
        }) { store in
            _ = try store.setSchedule(task.id, dueDate: dueDate, reminderAt: reminderAt, repeatRule: repeatRule)
        }
    }

    func setReminder(_ task: DotistTask, at reminderAt: String?, completed: (() -> Void)? = nil) {
        let shouldAutoEnable = reminderAt != nil && !settings.notificationsEnabled
        change(completed: { [weak self] in
            if reminderAt == nil {
                self?.notifications.acknowledgeReminder(taskID: task.id)
            }
            if shouldAutoEnable {
                self?.enableNotificationsForReminderIfNeeded()
            }
            completed?()
        }) { store in
            _ = try store.setReminder(task.id, at: reminderAt)
        }
    }

    func setRepeat(_ task: DotistTask, rule: TaskRecurrence?, completed: (() -> Void)? = nil) {
        change(completed: completed) { store in
            _ = try store.setRepeat(task.id, rule: rule)
        }
    }

    func snoozeReminder(_ task: DotistTask, minutes: Int, completed: (() -> Void)? = nil) {
        change(completed: { [weak self] in
            self?.notifications.acknowledgeReminder(taskID: task.id)
            completed?()
        }) { store in
            _ = try store.snoozeReminder(task.id, minutes: minutes)
        }
    }

    func enableNotificationsForReminderIfNeeded() {
        if !settings.notificationsEnabled {
            var patch = DotistSettingsPatch()
            patch.notificationsEnabled = true
            updateSettings(patch)
        }
        Task { @MainActor [weak self] in
            let status = await self?.notifications.requestAuthorizationIfNeeded()
            if status == .authorized {
                self?.reconcileNotifications()
            }
        }
    }

    func patchTaskTitleOptimistically(id: String, title: String, historyGroupKey: String? = nil, sealHistory: Bool = false) {
        applyOptimisticTaskTitle(id: id, title: title)
        change(
            historyGroupKey: historyGroupKey ?? "task-title:\(id)",
            sealHistory: sealHistory,
            failed: { [weak self] in self?.refresh() }
        ) { _ = try $0.patchTask(id: id, title: title) }
    }

    func delete(_ task: DotistTask) {
        change(completed: { [weak self] in self?.undo = UndoEntry(id: task.id, title: task.title, group: false) }) {
            try $0.deleteTask(task.id)
        }
    }

    func deleteMany(_ targets: [DotistTask]) {
        guard !targets.isEmpty else { return }
        if targets.count == 1, let single = targets.first {
            delete(single)
            return
        }
        let primary = targets[0]
        let ids = targets.map(\.id)
        change(completed: { [weak self] in
            self?.undo = UndoEntry(id: primary.id, title: primary.title, group: false)
        }) { store in
            for id in ids {
                if (try? store.task(id: id))?.deletedAt == nil {
                    try store.deleteTask(id)
                }
            }
        }
    }

    func deleteGroup(_ group: DotistGroup) {
        change(completed: { [weak self] in self?.undo = UndoEntry(id: group.id, title: group.name, group: true) }) {
            try $0.deleteGroup(group.id)
        }
    }

    func moveGroup(_ id: String, toIndex: Int) { change { try $0.moveGroup(id, toIndex: toIndex) } }
    func setGroupColor(_ id: String, _ color: DotistGroupColor) { change { try $0.setGroupColor(id, color) } }
    func moveTag(_ tag: String, toIndex: Int) { change(recordHistory: false) { try $0.moveTag(tag, toIndex: toIndex) } }
    func deleteTag(_ tag: String) { change { try $0.retag(tag, replacement: nil) } }

    func renameTag(_ tag: String, to name: String) {
        let wasSelected = activeTag == tag
        let normalized = TaskTags.normalize(name)
        guard !normalized.isEmpty else { return }
        change(completed: { [weak self] in
            if wasSelected { self?.selectTag(normalized) }
        }) { try $0.retag(tag, replacement: name) }
    }

    func restore() {
        guard let item = undo else { return }
        // The deletion banner and ⌘Z consume the same entry when possible.
        // Restoring from the banner must not add an inverse deletion entry.
        if canUndoAction, let patch = undoHistory.last,
           item.group ? patch.after.groups.contains(where: { $0.group.id == item.id && $0.deletedAt != nil })
                      : patch.after.tasks.contains(where: { $0.id == item.id && $0.deletedAt != nil }) {
            undoLast()
            return
        }
        let deletion = item.group ? undoHistory.last(where: {
            $0.after.groups.contains { $0.group.id == item.id && $0.deletedAt != nil }
        }) : nil
        change(completed: { [weak self] in self?.undo = nil }) {
            if let deletion { try $0.apply(patch: deletion.before) }
            else if item.group { _ = try $0.restoreGroup(item.id) }
            else { _ = try $0.restoreTask(item.id) }
        }
    }

    func reorder(_ id: String, relativeTo target: String, after: Bool, allTasks: Bool) {
        guard id != target else { return }
        change { try $0.reorder(id, relativeTo: target, after: after, allTasks: allTasks) }
    }

    /// The active drag remains frozen until the UI ends its session. The store
    /// validates the anchor and commits the complete move in one transaction.
    func commitReorder(
        taskID: String,
        to target: TaskReorderEngine.Target,
        dueDate: String? = nil,
        completed: (() -> Void)? = nil,
        failed: (() -> Void)? = nil
    ) {
        changeWithValue(completed: { [weak self] snapshot, _ in
            // The committed snapshot is already applied before releasing the
            // frozen drag; expand moved ancestors from the same snapshot.
            self?.expanded.formUnion(TaskHierarchy(snapshot.tasks).ancestors(of: taskID).map(\.id))
            completed?()
        }, failed: failed) { store in
            try store.commitReorder(taskID, groupID: target.groupID, parentID: target.parentID, beforeID: target.beforeID)
            if let dueDate {
                let start = try store.task(id: taskID)?.startDate.map { min($0, dueDate) }
                _ = try store.setDateRange(taskID, start: start, due: dueDate)
            }
        }
    }

    func indent(ids: [String], completed: (() -> Void)? = nil, failed: (() -> Void)? = nil) {
        changeHierarchy(completed: completed, failed: failed) { try $0.indent(ids: ids) }
    }

    func outdent(ids: [String], completed: (() -> Void)? = nil, failed: (() -> Void)? = nil) {
        changeHierarchy(completed: completed, failed: failed) { try $0.outdent(ids: ids) }
    }

    func indent(_ task: DotistTask, completed: (() -> Void)? = nil, failed: (() -> Void)? = nil) {
        indent(ids: [task.id], completed: completed, failed: failed)
    }

    func outdent(_ task: DotistTask, completed: (() -> Void)? = nil, failed: (() -> Void)? = nil) {
        outdent(ids: [task.id], completed: completed, failed: failed)
    }

    private func changeHierarchy(
        completed: (() -> Void)?,
        failed: (() -> Void)?,
        _ operation: @escaping (TaskStore) throws -> [DotistTask]
    ) {
        changeWithValue(completed: { [weak self] snapshot, movedIDs in
            let hierarchy = TaskHierarchy(snapshot.tasks)
            var parents: Set<String> = []
            for id in movedIDs { parents.formUnion(hierarchy.ancestors(of: id).map(\.id)) }
            self?.expanded.formUnion(parents)
            completed?()
        }, failed: failed) { store in
            try operation(store).map(\.id)
        }
    }
}
