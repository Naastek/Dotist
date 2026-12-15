import Foundation
import GRDB

/// Group rows and their migrated tasks are restored together by the same action.
public struct TaskHistoryGroup: Equatable, Sendable {
    public let group: DotistGroup
    public let createdAt: String
    public let updatedAt: String
    public let deletedAt: String?

    init(group: DotistGroup, createdAt: String, updatedAt: String, deletedAt: String?) {
        self.group = group
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }

    init(row: Row) throws {
        group = try DotistGroup(row: row)
        createdAt = row["created_at"]
        updatedAt = row["updated_at"]
        deletedAt = row["deleted_at"]
    }
}

/// Only touched identities are retained. A missing identity means that the
/// corresponding task/group did not exist on this side of the operation.
public struct TaskRestorePoint: Equatable, Sendable {
    public let tasks: [DotistTask]
    public let missingTaskIDs: Set<String>
    public let groups: [TaskHistoryGroup]
    public let missingGroupIDs: Set<String>

    public init(tasks: [DotistTask], missingTaskIDs: Set<String> = [], groups: [TaskHistoryGroup] = [], missingGroupIDs: Set<String> = []) {
        self.tasks = tasks
        self.missingTaskIDs = missingTaskIDs
        self.groups = groups
        self.missingGroupIDs = missingGroupIDs
    }
}

public enum TaskHistorySource: String, Equatable, Sendable {
    case user
    case agent
}

public struct TaskMutationPatch: Equatable, Sendable {
    public let before: TaskRestorePoint
    public let after: TaskRestorePoint
    public var isEmpty: Bool { before == after }

    public init(before: TaskRestorePoint, after: TaskRestorePoint) {
        self.before = before
        self.after = after
    }

    /// Combines two sequential patches (`self` followed by `next`) into one
    /// atomic patch while cancelling identities whose net change is a no-op.
    public func merged(with next: TaskMutationPatch) -> TaskMutationPatch {
        let firstBeforeTasks = Dictionary(uniqueKeysWithValues: before.tasks.map { ($0.id, $0) })
        let firstAfterTasks = Dictionary(uniqueKeysWithValues: after.tasks.map { ($0.id, $0) })
        let nextBeforeTasks = Dictionary(uniqueKeysWithValues: next.before.tasks.map { ($0.id, $0) })
        let nextAfterTasks = Dictionary(uniqueKeysWithValues: next.after.tasks.map { ($0.id, $0) })

        let firstTouchedTaskIDs = Set(firstBeforeTasks.keys)
            .union(firstAfterTasks.keys)
            .union(before.missingTaskIDs)
            .union(after.missingTaskIDs)
        let nextTouchedTaskIDs = Set(nextBeforeTasks.keys)
            .union(nextAfterTasks.keys)
            .union(next.before.missingTaskIDs)
            .union(next.after.missingTaskIDs)

        var mergedBeforeTasks: [DotistTask] = []
        var mergedAfterTasks: [DotistTask] = []
        var mergedBeforeMissing: Set<String> = []
        var mergedAfterMissing: Set<String> = []

        for id in firstTouchedTaskIDs.union(nextTouchedTaskIDs).sorted() {
            let startTask = firstTouchedTaskIDs.contains(id) ? firstBeforeTasks[id] : nextBeforeTasks[id]
            let endTask = nextTouchedTaskIDs.contains(id) ? nextAfterTasks[id] : firstAfterTasks[id]
            if let startTask, let endTask, startTask.hasSameHistoryContent(as: endTask) { continue }
            if startTask == nil && endTask == nil { continue }
            if let startTask { mergedBeforeTasks.append(startTask) } else { mergedBeforeMissing.insert(id) }
            if let endTask { mergedAfterTasks.append(endTask) } else { mergedAfterMissing.insert(id) }
        }

        let firstBeforeGroups = Dictionary(uniqueKeysWithValues: before.groups.map { ($0.group.id, $0) })
        let firstAfterGroups = Dictionary(uniqueKeysWithValues: after.groups.map { ($0.group.id, $0) })
        let nextBeforeGroups = Dictionary(uniqueKeysWithValues: next.before.groups.map { ($0.group.id, $0) })
        let nextAfterGroups = Dictionary(uniqueKeysWithValues: next.after.groups.map { ($0.group.id, $0) })

        let firstTouchedGroupIDs = Set(firstBeforeGroups.keys)
            .union(firstAfterGroups.keys)
            .union(before.missingGroupIDs)
            .union(after.missingGroupIDs)
        let nextTouchedGroupIDs = Set(nextBeforeGroups.keys)
            .union(nextAfterGroups.keys)
            .union(next.before.missingGroupIDs)
            .union(next.after.missingGroupIDs)

        var mergedBeforeGroups: [TaskHistoryGroup] = []
        var mergedAfterGroups: [TaskHistoryGroup] = []
        var mergedBeforeMissingGroups: Set<String> = []
        var mergedAfterMissingGroups: Set<String> = []

        for id in firstTouchedGroupIDs.union(nextTouchedGroupIDs).sorted() {
            let startGroup = firstTouchedGroupIDs.contains(id) ? firstBeforeGroups[id] : nextBeforeGroups[id]
            let endGroup = nextTouchedGroupIDs.contains(id) ? nextAfterGroups[id] : firstAfterGroups[id]
            if startGroup?.group == endGroup?.group && startGroup?.deletedAt == endGroup?.deletedAt { continue }
            if let startGroup { mergedBeforeGroups.append(startGroup) } else { mergedBeforeMissingGroups.insert(id) }
            if let endGroup { mergedAfterGroups.append(endGroup) } else { mergedAfterMissingGroups.insert(id) }
        }

        return TaskMutationPatch(
            before: TaskRestorePoint(
                tasks: mergedBeforeTasks,
                missingTaskIDs: mergedBeforeMissing,
                groups: mergedBeforeGroups,
                missingGroupIDs: mergedBeforeMissingGroups
            ),
            after: TaskRestorePoint(
                tasks: mergedAfterTasks,
                missingTaskIDs: mergedAfterMissing,
                groups: mergedAfterGroups,
                missingGroupIDs: mergedAfterMissingGroups
            )
        )
    }
}

extension DotistTask {
    /// Revisions are transport counters. updatedAt is restored, including the
    /// completion date used by Today, but metadata-only writes aren't actions.
    func hasSameHistoryContent(as other: DotistTask) -> Bool {
        id == other.id && title == other.title && category == other.category
            && completed == other.completed && status == other.status
            && position == other.position && parentId == other.parentId
            && dueDate == other.dueDate && startDate == other.startDate
            && hasSamePlan(as: other)
            && reminderAt == other.reminderAt
            && repeatRule == other.repeatRule
            && repeatNextId == other.repeatNextId
            && createdAt == other.createdAt && deletedAt == other.deletedAt
    }

    func hasSamePlan(as other: DotistTask) -> Bool {
        plannedDay == other.plannedDay && plannedWeekStart == other.plannedWeekStart
    }

    func withPlan(from other: DotistTask) -> DotistTask {
        var task = self
        task.plannedDay = other.plannedDay
        task.plannedWeekStart = other.plannedWeekStart
        return task
    }
}

extension TaskStore {
    /// A capture may call snapshot/query entry points from its writer queue.
    /// Outside a capture, retain the read transaction used by DatabaseQueue.read
    /// so task and group queries also agree with external SQLite connections.
    func read<T>(_ operation: (Database) throws -> T) throws -> T {
        try database.unsafeReentrantRead { db in
            if db.isInsideTransaction { return try operation(db) }
            var result: T?
            try db.inTransaction(.deferred) {
                result = try operation(db)
                return .commit
            }
            return result!
        }
    }

    /// Store entry points use savepoints so captureChanges can wrap an entire
    /// multi-operation UI action in one outer transaction on the same queue.
    func write<T>(_ operation: (Database) throws -> T) throws -> T {
        try database.unsafeReentrantWrite { db in
            let outermost = !inWriteTransaction
            if outermost { inWriteTransaction = true }
            defer { if outermost { inWriteTransaction = false } }
            var result: T?
            try db.inSavepoint {
                result = try operation(db)
                if outermost {
                    noteWriteCommitted()
                }
                return .commit
            }
            return result!
        }
    }

    /// TEMP triggers remember the first preimage of each changed row. They are
    /// connection-local, do not migrate the database, and never copy the store.
    /// The writer queue prevents MCP/other writers from entering the capture.
    public func captureChanges(_ operation: (TaskStore) throws -> Void) throws -> TaskMutationPatch {
        try write { db in
            try Self.prepareHistoryJournal(db)
            guard try Int.fetchOne(db, sql: "SELECT enabled FROM dotist_history_capture") == 0 else {
                throw TaskStoreError("不能嵌套记录撤销历史")
            }
            try db.execute(sql: "DELETE FROM dotist_history_tasks; DELETE FROM dotist_history_groups; UPDATE dotist_history_capture SET enabled=1")
            try operation(self)
            try db.execute(sql: "UPDATE dotist_history_capture SET enabled=0")
            let patch = try Self.historyPatch(db)
            try db.execute(sql: "DELETE FROM dotist_history_tasks; DELETE FROM dotist_history_groups")
            return patch
        }
    }

    public func restore(snapshots: [DotistTask]) throws {
        try apply(patch: TaskRestorePoint(tasks: snapshots))
    }

    /// Apply all rows before validating the resulting graph. Intermediate
    /// parent/category states never escape this transaction. New-task undo uses
    /// tombstones so its delete is also represented in the sync outbox.
    public func apply(patch: TaskRestorePoint) throws {
        try apply(patch: patch, relativeTo: [:], relativeGroups: [:])
    }

    public func apply(mutation: TaskMutationPatch, redo: Bool) throws {
        let target = redo ? mutation.after : mutation.before
        let source = redo ? mutation.before : mutation.after
        try apply(
            patch: target,
            relativeTo: Dictionary(uniqueKeysWithValues: source.tasks.map { ($0.id, $0) }),
            relativeGroups: Dictionary(uniqueKeysWithValues: source.groups.map { ($0.group.id, $0) })
        )
    }

    /// Reverts a recorded mutation (typically from an external MCP agent) while
    /// preserving any later user edits to the same tasks or groups.
    public func applySelectiveUndo(of mutation: TaskMutationPatch) throws {
        try write { db in
            let now = Self.timestamp()
            let afterTasks = Dictionary(uniqueKeysWithValues: mutation.after.tasks.map { ($0.id, $0) })
            let afterGroups = Dictionary(uniqueKeysWithValues: mutation.after.groups.map { ($0.group.id, $0) })
            var categoryReverted: [(id: String, category: String)] = []

            // 1. Restore modified or deleted groups without clobbering later user edits.
            for beforeGroup in mutation.before.groups {
                let id = beforeGroup.group.id
                let current = try Row.fetchOne(db, sql: "SELECT * FROM task_groups WHERE id=?", arguments: [id])
                    .map { try TaskHistoryGroup(row: $0) }
                let restored: TaskHistoryGroup
                if let current, let agentGroup = afterGroups[id] {
                    let name = (beforeGroup.group.name != agentGroup.group.name && current.group.name == agentGroup.group.name)
                        ? beforeGroup.group.name : current.group.name
                    let color = (beforeGroup.group.color != agentGroup.group.color && current.group.color == agentGroup.group.color)
                        ? beforeGroup.group.color : current.group.color
                    let position = (beforeGroup.group.position != agentGroup.group.position && current.group.position == agentGroup.group.position)
                        ? beforeGroup.group.position : current.group.position
                    let deletedAt = (beforeGroup.deletedAt != agentGroup.deletedAt && current.deletedAt == agentGroup.deletedAt)
                        ? beforeGroup.deletedAt : current.deletedAt
                    restored = TaskHistoryGroup(
                        group: DotistGroup(id: id, name: name, color: color, position: position),
                        createdAt: current.createdAt,
                        updatedAt: now,
                        deletedAt: deletedAt
                    )
                    if restored.group == current.group && restored.deletedAt == current.deletedAt { continue }
                } else if current == nil {
                    restored = beforeGroup
                } else {
                    continue
                }
                let group = restored.group
                try db.execute(sql: """
                    INSERT INTO task_groups (id,name,color,position,created_at,updated_at,deleted_at)
                    VALUES (?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET
                    name=excluded.name,color=excluded.color,position=excluded.position,
                    created_at=excluded.created_at,updated_at=excluded.updated_at,deleted_at=excluded.deleted_at
                    """, arguments: [group.id, group.name, group.color, group.position, restored.createdAt, restored.updatedAt, restored.deletedAt])
            }

            // 2. Revert modified or deleted tasks field-by-field, keeping any field
            //    the user subsequently changed and preserving completion timestamps.
            for beforeTask in mutation.before.tasks {
                let current = try DotistTask.fetchOne(db, sql: "SELECT * FROM tasks WHERE id=?", arguments: [beforeTask.id])
                let nextState: DotistTask
                if let current, let agentTask = afterTasks[beforeTask.id] {
                    let title = (beforeTask.title != agentTask.title && current.title == agentTask.title) ? beforeTask.title : current.title
                    let category = (beforeTask.category != agentTask.category && current.category == agentTask.category) ? beforeTask.category : current.category
                    let revertCompletion = (beforeTask.completed != agentTask.completed || beforeTask.status != agentTask.status)
                        && current.completed == agentTask.completed && current.status == agentTask.status
                    let completed = revertCompletion ? beforeTask.completed : current.completed
                    let status = revertCompletion ? beforeTask.status : current.status
                    let position = (beforeTask.position != agentTask.position && current.position == agentTask.position) ? beforeTask.position : current.position
                    let parentId = (beforeTask.parentId != agentTask.parentId && current.parentId == agentTask.parentId) ? beforeTask.parentId : current.parentId
                    let dueDate = (beforeTask.dueDate != agentTask.dueDate && current.dueDate == agentTask.dueDate) ? beforeTask.dueDate : current.dueDate
                    let startDate = (beforeTask.startDate != agentTask.startDate && current.startDate == agentTask.startDate) ? beforeTask.startDate : current.startDate
                    let reminderAt = (beforeTask.reminderAt != agentTask.reminderAt && current.reminderAt == agentTask.reminderAt) ? beforeTask.reminderAt : current.reminderAt
                    let repeatRule = (beforeTask.repeatRule != agentTask.repeatRule && current.repeatRule == agentTask.repeatRule) ? beforeTask.repeatRule : current.repeatRule
                    let repeatNextId = (beforeTask.repeatNextId != agentTask.repeatNextId && current.repeatNextId == agentTask.repeatNextId) ? beforeTask.repeatNextId : current.repeatNextId
                    let deletedAt = (beforeTask.deletedAt != agentTask.deletedAt && current.deletedAt == agentTask.deletedAt) ? beforeTask.deletedAt : current.deletedAt
                    let updatedAt = revertCompletion ? beforeTask.updatedAt : (current.completed ? current.updatedAt : now)
                    var merged = DotistTask(
                        id: current.id,
                        title: title,
                        category: category,
                        completed: completed,
                        status: status,
                        position: position,
                        createdAt: current.createdAt,
                        updatedAt: updatedAt,
                        deletedAt: deletedAt,
                        revision: current.revision,
                        parentId: parentId,
                        dueDate: dueDate,
                        startDate: startDate
                    )
                    if !beforeTask.hasSamePlan(as: agentTask) && current.hasSamePlan(as: agentTask) {
                        merged = merged.withPlan(from: beforeTask)
                    } else {
                        merged = merged.withPlan(from: current)
                    }
                    merged.reminderAt = reminderAt
                    merged.repeatRule = repeatRule
                    merged.repeatNextId = repeatNextId
                    if merged.hasSameHistoryContent(as: current) { continue }
                    if category != current.category {
                        categoryReverted.append((id: current.id, category: category))
                    }
                    nextState = merged
                } else if current == nil {
                    nextState = beforeTask
                } else {
                    continue
                }
                let revision = max(current?.revision ?? 0, nextState.revision) + 1
                try db.execute(sql: """
                    INSERT INTO tasks (id,title,category,completed,status,position,created_at,updated_at,deleted_at,revision,parent_id,due_date,start_date,planned_day,planned_week_start,reminder_at,repeat_rule,repeat_next_id)
                    VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET
                    title=excluded.title,category=excluded.category,completed=excluded.completed,status=excluded.status,
                    position=excluded.position,created_at=excluded.created_at,updated_at=excluded.updated_at,
                    deleted_at=excluded.deleted_at,revision=excluded.revision,parent_id=excluded.parent_id,
                    due_date=excluded.due_date,start_date=excluded.start_date,
                    planned_day=excluded.planned_day,planned_week_start=excluded.planned_week_start,
                    reminder_at=excluded.reminder_at,repeat_rule=excluded.repeat_rule,repeat_next_id=excluded.repeat_next_id
                    """, arguments: [nextState.id, nextState.title, nextState.category, nextState.completed, nextState.status.rawValue, nextState.position,
                                      nextState.createdAt, nextState.updatedAt, nextState.deletedAt, revision, nextState.parentId, nextState.dueDate,
                                      nextState.startDate, nextState.plannedDay, nextState.plannedWeekStart,
                                      nextState.reminderAt, nextState.repeatRule, nextState.repeatNextId])
                let restored = try Self.task(db, nextState.id, deleted: true)
                let kind = nextState.deletedAt != nil ? "delete" : current == nil ? "create" : current?.deletedAt != nil ? "restore" : "update"
                try Self.record(db, restored, kind: kind, base: current?.revision)
            }

            // 3. Soft-delete tasks created by the agent only if the user has not
            //    edited them or attached new active subtasks underneath them.
            var candidateDeleteIDs: Set<String> = []
            for id in mutation.before.missingTaskIDs {
                guard let current = try DotistTask.fetchOne(db, sql: "SELECT * FROM tasks WHERE id=? AND deleted_at IS NULL", arguments: [id]),
                      let agentTask = afterTasks[id],
                      current.hasSameHistoryContent(as: agentTask) else { continue }
                candidateDeleteIDs.insert(id)
            }
            if !candidateDeleteIDs.isEmpty {
                let activeTasks = try DotistTask.fetchAll(db, sql: "SELECT * FROM tasks WHERE deleted_at IS NULL")
                let byID = Dictionary(uniqueKeysWithValues: activeTasks.map { ($0.id, $0) })
                // Any active task that will remain must keep its ancestor chain alive.
                for task in activeTasks where !candidateDeleteIDs.contains(task.id) {
                    var parentID = task.parentId
                    var visited: Set<String> = [task.id]
                    while let pid = parentID, visited.insert(pid).inserted {
                        candidateDeleteIDs.remove(pid)
                        parentID = byID[pid]?.parentId
                    }
                }
                for id in candidateDeleteIDs.sorted() {
                    guard let old = try DotistTask.fetchOne(db, sql: "SELECT * FROM tasks WHERE id=? AND deleted_at IS NULL", arguments: [id]) else { continue }
                    try db.execute(sql: "UPDATE tasks SET deleted_at=?,updated_at=?,revision=revision+1 WHERE id=?", arguments: [now, now, id])
                    try Self.record(db, Self.task(db, id, deleted: true), kind: "delete", base: old.revision)
                }
            }

            // 4. Propagate reverted categories across active descendants so user-added
            //    children attached under a migrated parent stay attached in the restored group.
            if !categoryReverted.isEmpty {
                let activeTasks = try DotistTask.fetchAll(db, sql: "SELECT * FROM tasks WHERE deleted_at IS NULL")
                let childrenByParent = Dictionary(grouping: activeTasks.filter { $0.parentId != nil }, by: { $0.parentId! })
                var queue = categoryReverted
                var visited: Set<String> = []
                while let item = queue.first {
                    queue.removeFirst()
                    guard visited.insert(item.id).inserted else { continue }
                    for child in childrenByParent[item.id] ?? [] {
                        if child.category != item.category {
                            let childUpdatedAt = child.completed ? child.updatedAt : now
                            try db.execute(sql: "UPDATE tasks SET category=?,updated_at=?,revision=revision+1 WHERE id=?",
                                           arguments: [item.category, childUpdatedAt, child.id])
                            try Self.record(db, Self.task(db, child.id, deleted: true), kind: "update", base: child.revision)
                        }
                        queue.append((id: child.id, category: item.category))
                    }
                }
            }

            // 5. Soft-delete groups created by the agent only if untouched and empty.
            for id in mutation.before.missingGroupIDs.sorted() {
                guard let current = try Row.fetchOne(db, sql: "SELECT * FROM task_groups WHERE id=? AND deleted_at IS NULL", arguments: [id])
                    .map({ try TaskHistoryGroup(row: $0) }),
                      let agentGroup = afterGroups[id],
                      current.group == agentGroup.group && current.deletedAt == agentGroup.deletedAt else { continue }
                let activeTaskCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tasks WHERE category=? AND deleted_at IS NULL", arguments: [id]) ?? 0
                if activeTaskCount == 0 {
                    try db.execute(sql: "UPDATE task_groups SET deleted_at=?,updated_at=? WHERE id=? AND deleted_at IS NULL", arguments: [now, now, id])
                }
            }

            try Self.validateRestoredGraph(db)
        }
    }

    private func apply(patch: TaskRestorePoint, relativeTo sources: [String: DotistTask], relativeGroups: [String: TaskHistoryGroup]) throws {
        try write { db in
            let now = Self.timestamp()
            for targetGroup in patch.groups {
                let id = targetGroup.group.id
                let oldGroup = try Row.fetchOne(db, sql: "SELECT * FROM task_groups WHERE id=?", arguments: [id])
                    .map { try TaskHistoryGroup(row: $0) }
                let state: TaskHistoryGroup
                if let oldGroup, let sourceGroup = relativeGroups[id] {
                    let name = sourceGroup.group.name != targetGroup.group.name ? targetGroup.group.name : oldGroup.group.name
                    let color = sourceGroup.group.color != targetGroup.group.color ? targetGroup.group.color : oldGroup.group.color
                    let position = sourceGroup.group.position != targetGroup.group.position ? targetGroup.group.position : oldGroup.group.position
                    let deletedAt = sourceGroup.deletedAt != targetGroup.deletedAt ? targetGroup.deletedAt : oldGroup.deletedAt
                    let updatedAt = sourceGroup.updatedAt != targetGroup.updatedAt ? targetGroup.updatedAt : oldGroup.updatedAt
                    state = TaskHistoryGroup(
                        group: DotistGroup(id: id, name: name, color: color, position: position),
                        createdAt: oldGroup.createdAt,
                        updatedAt: updatedAt,
                        deletedAt: deletedAt
                    )
                } else {
                    state = targetGroup
                }
                let group = state.group
                try db.execute(sql: """
                    INSERT INTO task_groups (id,name,color,position,created_at,updated_at,deleted_at)
                    VALUES (?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET
                    name=excluded.name,color=excluded.color,position=excluded.position,
                    created_at=excluded.created_at,updated_at=excluded.updated_at,deleted_at=excluded.deleted_at
                    """, arguments: [group.id, group.name, group.color, group.position, state.createdAt, state.updatedAt, state.deletedAt])
            }
            for id in patch.missingGroupIDs {
                try db.execute(sql: "UPDATE task_groups SET deleted_at=?,updated_at=? WHERE id=? AND deleted_at IS NULL", arguments: [now, now, id])
            }
            for target in patch.tasks {
                let old = try DotistTask.fetchOne(db, sql: "SELECT * FROM tasks WHERE id=?", arguments: [target.id])
                let state: DotistTask
                if let old, let source = sources[target.id] {
                    // Replay only fields owned by this mutation so intervening selective
                    // withdrawals (e.g. an undone MCP due date) are never re-applied.
                    let title = source.title != target.title ? target.title : old.title
                    let category = source.category != target.category ? target.category : old.category
                    let completionChanged = source.completed != target.completed || source.status != target.status
                    let completed = completionChanged ? target.completed : old.completed
                    let status = completionChanged ? target.status : old.status
                    let position = source.position != target.position ? target.position : old.position
                    let parentId = source.parentId != target.parentId ? target.parentId : old.parentId
                    let dueDate = source.dueDate != target.dueDate ? target.dueDate : old.dueDate
                    let startDate = source.startDate != target.startDate ? target.startDate : old.startDate
                    let reminderAt = source.reminderAt != target.reminderAt ? target.reminderAt : old.reminderAt
                    let repeatRule = source.repeatRule != target.repeatRule ? target.repeatRule : old.repeatRule
                    let repeatNextId = source.repeatNextId != target.repeatNextId ? target.repeatNextId : old.repeatNextId
                    let deletedAt = source.deletedAt != target.deletedAt ? target.deletedAt : old.deletedAt
                    let updatedAt: String
                    if completionChanged {
                        updatedAt = target.updatedAt
                    } else if old.completed && old.updatedAt != source.updatedAt {
                        updatedAt = old.updatedAt
                    } else if source.updatedAt != target.updatedAt {
                        updatedAt = target.updatedAt
                    } else {
                        updatedAt = old.updatedAt
                    }
                    var merged = DotistTask(
                        id: old.id,
                        title: title,
                        category: category,
                        completed: completed,
                        status: status,
                        position: position,
                        createdAt: old.createdAt,
                        updatedAt: updatedAt,
                        deletedAt: deletedAt,
                        revision: old.revision,
                        parentId: parentId,
                        dueDate: dueDate,
                        startDate: startDate
                    )
                    if !source.hasSamePlan(as: target) {
                        merged = merged.withPlan(from: target)
                    } else {
                        merged = merged.withPlan(from: old)
                    }
                    merged.reminderAt = reminderAt
                    merged.repeatRule = repeatRule
                    merged.repeatNextId = repeatNextId
                    state = merged
                } else { state = target }
                // Redo/undo is a new sync mutation; revisions never move back.
                let revision = max(old?.revision ?? 0, state.revision) + 1
                try db.execute(sql: """
                    INSERT INTO tasks (id,title,category,completed,status,position,created_at,updated_at,deleted_at,revision,parent_id,due_date,start_date,planned_day,planned_week_start,reminder_at,repeat_rule,repeat_next_id)
                    VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET
                    title=excluded.title,category=excluded.category,completed=excluded.completed,status=excluded.status,
                    position=excluded.position,created_at=excluded.created_at,updated_at=excluded.updated_at,
                    deleted_at=excluded.deleted_at,revision=excluded.revision,parent_id=excluded.parent_id,
                    due_date=excluded.due_date,start_date=excluded.start_date,
                    planned_day=excluded.planned_day,planned_week_start=excluded.planned_week_start,
                    reminder_at=excluded.reminder_at,repeat_rule=excluded.repeat_rule,repeat_next_id=excluded.repeat_next_id
                    """, arguments: [state.id, state.title, state.category, state.completed, state.status.rawValue, state.position,
                                      state.createdAt, state.updatedAt, state.deletedAt, revision, state.parentId, state.dueDate,
                                      state.startDate, state.plannedDay, state.plannedWeekStart,
                                      state.reminderAt, state.repeatRule, state.repeatNextId])
                let restored = try Self.task(db, state.id, deleted: true)
                let kind = state.deletedAt != nil ? "delete" : old == nil ? "create" : old?.deletedAt != nil ? "restore" : "update"
                try Self.record(db, restored, kind: kind, base: old?.revision)
            }
            for id in patch.missingTaskIDs {
                guard let old = try DotistTask.fetchOne(db, sql: "SELECT * FROM tasks WHERE id=? AND deleted_at IS NULL", arguments: [id]) else { continue }
                try db.execute(sql: "UPDATE tasks SET deleted_at=?,updated_at=?,revision=revision+1 WHERE id=?", arguments: [now, now, id])
                try Self.record(db, Self.task(db, id, deleted: true), kind: "delete", base: old.revision)
            }
            try Self.validateRestoredGraph(db)
        }
    }

    private static func prepareHistoryJournal(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TEMP TABLE IF NOT EXISTS dotist_history_capture (enabled INTEGER NOT NULL);
            INSERT INTO dotist_history_capture SELECT 0 WHERE NOT EXISTS (SELECT 1 FROM dotist_history_capture);
            """
        )
        for (table, journal) in [("tasks", "dotist_history_tasks"), ("task_groups", "dotist_history_groups")] {
            try db.execute(sql: "CREATE TEMP TABLE IF NOT EXISTS \(journal) AS SELECT *,1 AS existed FROM main.\(table) WHERE 0")
            try db.execute(sql: "CREATE UNIQUE INDEX IF NOT EXISTS \(journal)_id ON \(journal)(id)")
            let columns = try db.columns(in: table).map(\.name)
            // An outer UPSERT overrides a trigger's OR IGNORE policy. Explicit
            // deduplication keeps the first preimage when INSERT also fires UPDATE.
            for (event, source, existed) in [("INSERT", "NEW", 0), ("UPDATE", "OLD", 1), ("DELETE", "OLD", 1)] {
                let values = columns.map { "\(source).\($0)" }.joined(separator: ",")
                // BEFORE INSERT also runs for an UPSERT of an existing identity.
                // Capture that row before NEW can masquerade as a new creation.
                let existing = event == "INSERT" ? """
                    INSERT INTO \(journal) SELECT \(columns.joined(separator: ",")),1 FROM main.\(table)
                    WHERE id=NEW.id AND NOT EXISTS (SELECT 1 FROM \(journal) WHERE id=NEW.id);
                    """ : ""
                try db.execute(sql: """
                    CREATE TEMP TRIGGER IF NOT EXISTS \(journal)_\(event) BEFORE \(event) ON main.\(table)
                    WHEN (SELECT enabled FROM dotist_history_capture)=1 BEGIN
                        \(existing)
                        INSERT INTO \(journal) SELECT \(values),\(existed)
                        WHERE NOT EXISTS (SELECT 1 FROM \(journal) WHERE id=\(source).id);
                    END
                    """
                )
            }
        }
    }

    private static func historyPatch(_ db: Database) throws -> TaskMutationPatch {
        var beforeTasks: [DotistTask] = [], afterTasks: [DotistTask] = []
        var beforeMissing: Set<String> = [], afterMissing: Set<String> = []
        for row in try Row.fetchAll(db, sql: "SELECT * FROM dotist_history_tasks ORDER BY id") {
            let id: String = row["id"]
            let old = (row["existed"] as Bool) ? try DotistTask(row: row) : nil
            let new = try DotistTask.fetchOne(db, sql: "SELECT * FROM tasks WHERE id=?", arguments: [id])
            if let old, let new, old.hasSameHistoryContent(as: new) { continue }
            if old == nil && new == nil { continue }
            if let old { beforeTasks.append(old) } else { beforeMissing.insert(id) }
            if let new { afterTasks.append(new) } else { afterMissing.insert(id) }
        }
        var beforeGroups: [TaskHistoryGroup] = [], afterGroups: [TaskHistoryGroup] = []
        var beforeMissingGroups: Set<String> = [], afterMissingGroups: Set<String> = []
        for row in try Row.fetchAll(db, sql: "SELECT * FROM dotist_history_groups ORDER BY id") {
            let id: String = row["id"]
            let old = (row["existed"] as Bool) ? try TaskHistoryGroup(row: row) : nil
            let new = try Row.fetchOne(db, sql: "SELECT * FROM task_groups WHERE id=?", arguments: [id]).map { try TaskHistoryGroup(row: $0) }
            if old?.group == new?.group && old?.deletedAt == new?.deletedAt { continue }
            if let old { beforeGroups.append(old) } else { beforeMissingGroups.insert(id) }
            if let new { afterGroups.append(new) } else { afterMissingGroups.insert(id) }
        }
        return TaskMutationPatch(
            before: .init(tasks: beforeTasks, missingTaskIDs: beforeMissing, groups: beforeGroups, missingGroupIDs: beforeMissingGroups),
            after: .init(tasks: afterTasks, missingTaskIDs: afterMissing, groups: afterGroups, missingGroupIDs: afterMissingGroups))
    }

    private static func validateRestoredGraph(_ db: Database) throws {
        let tasks = try DotistTask.fetchAll(db, sql: "SELECT * FROM tasks WHERE deleted_at IS NULL")
        let byID = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
        let groups = Set(try String.fetchAll(db, sql: "SELECT id FROM task_groups WHERE deleted_at IS NULL"))
        for task in tasks {
            guard groups.contains(task.category) else { throw TaskStoreError("所属分组已删除，请先恢复分组") }
            guard task.completed == (task.status == .done) else { throw TaskStoreError("完成标记与状态不一致") }
            var seen: Set<String> = [task.id]
            var current = task
            var depth = 0
            while let parentID = current.parentId {
                guard seen.insert(parentID).inserted else { throw TaskStoreError("不能将任务移到自己或自己的后代下面") }
                guard let parent = byID[parentID] else { throw TaskStoreError("找不到任务") }
                guard parent.category == current.category else { throw TaskStoreError("子任务的分类跟随父任务") }
                depth += 1
                guard depth <= DotistTask.maxDepth else { throw TaskStoreError("最多支持 5 层任务") }
                current = parent
            }
        }
    }
}
