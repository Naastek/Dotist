import Foundation
import GRDB

extension TaskStore {
    public struct NewTask: Sendable {
        public let title: String
        public let category: String
        public let parentId: String?
        public let dueDate: String?
        public let reminderAt: String?
        public let repeatRule: TaskRecurrence?

        public init(
            title: String,
            category: String = DotistGroup.inboxID,
            parentId: String? = nil,
            dueDate: String? = nil,
            reminderAt: String? = nil,
            repeatRule: TaskRecurrence? = nil
        ) {
            self.title = title
            self.category = category
            self.parentId = parentId
            self.dueDate = dueDate
            self.reminderAt = reminderAt
            self.repeatRule = repeatRule
        }
    }

    @discardableResult
    public func addTask(
        title: String,
        category: String = DotistGroup.inboxID,
        parentId: String? = nil,
        dueDate: String? = nil,
        reminderAt: String? = nil,
        repeatRule: TaskRecurrence? = nil
    ) throws -> DotistTask {
        try addTasks([NewTask(
            title: title,
            category: category,
            parentId: parentId,
            dueDate: dueDate,
            reminderAt: reminderAt,
            repeatRule: repeatRule
        )])[0]
    }

    /// A batch is one transaction: an invalid title, parent or date leaves no partial tasks.
    public func addTasks(_ values: [NewTask]) throws -> [DotistTask] {
        try write { db in
            let todayForRepeat = TaskRecurrence.civilDateString(for: Date(), calendar: .current)
            return try values.map { value in
                let title = try Self.validated(value.title, limit: 500, empty: "任务内容不能为空", long: "任务内容不能超过 500 个字")
                try Self.validateDate(value.dueDate)
                try Self.validateReminder(value.reminderAt)
                let (effectiveDueDate, encodedRepeat) = try Self.resolveRepeatSchedule(
                    dueDate: value.dueDate,
                    repeatRule: value.repeatRule,
                    today: todayForRepeat
                )
                let group = try Self.resolveGroup(db, value.category)
                let parent = try value.parentId.map { try Self.task(db, $0) }
                if let parent, TaskHierarchy(try Self.tasks(db)).depth(of: parent.id) >= DotistTask.maxDepth {
                    throw TaskStoreError("最多支持 5 层任务")
                }
                let category = parent?.category ?? group
                let position = try Int64.fetchOne(
                    db,
                    sql: "SELECT COALESCE(MAX(position),-1)+1 FROM tasks WHERE category=? AND parent_id IS ? AND deleted_at IS NULL",
                    arguments: [category, value.parentId]
                ) ?? 0
                let id = UUID().uuidString.lowercased()
                let now = Self.timestamp()
                try db.execute(sql: """
                    INSERT INTO tasks (id,title,category,completed,position,created_at,updated_at,revision,parent_id,due_date,status,reminder_at,repeat_rule)
                    VALUES (?,?,?,0,?,?,?,1,?,?,'todo',?,?)
                    """, arguments: [id, title, category, position, now, now, value.parentId, effectiveDueDate,
                                     value.reminderAt, encodedRepeat])
                let task = try Self.task(db, id)
                try Self.record(db, task, kind: "create", base: nil)
                return task
            }
        }
    }

    @discardableResult
    public func patchTask(
        id: String,
        title: String? = nil,
        category: String? = nil,
        completed: Bool? = nil,
        status: TaskStatus? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) throws -> DotistTask {
        if let completed, let status, completed != (status == .done) { throw TaskStoreError("完成标记与状态不一致") }
        return try write { db in
            let old = try Self.task(db, id)
            let title = try Self.validated(title ?? old.title, limit: 500, empty: "任务内容不能为空", long: "任务内容不能超过 500 个字")
            let category = try category.map { try Self.resolveGroup(db, $0) } ?? old.category
            guard old.parentId == nil || old.category == category else { throw TaskStoreError("子任务的分类跟随父任务") }
            let status = status ?? completed.map { $0 ? .done : .todo } ?? old.status
            guard title != old.title || category != old.category || status != old.status else { return old }
            let position = old.category == category ? old.position : try Int64.fetchOne(
                db,
                sql: "SELECT COALESCE(MAX(position),-1)+1 FROM tasks WHERE category=? AND parent_id IS NULL AND deleted_at IS NULL",
                arguments: [category]
            ) ?? 0
            let nowStamp = Self.timestamp()
            let completeChildren = status == .done && !old.completed

            var spawnPlan: (newRootID: String, nextDue: String, encodedRule: String, delta: Int, descendants: [DotistTask])? = nil
            if completeChildren, old.repeatNextId == nil,
               let rule = try TaskRecurrence.parse(old.repeatRule) {
                let today = TaskRecurrence.civilDateString(for: now, calendar: calendar)
                if let nextDue = rule.nextDueDate(currentDueDate: old.dueDate, completedOn: today, calendar: calendar) {
                    let delta = old.dueDate.flatMap { TaskRecurrence.dayDelta(from: $0, to: nextDue) } ?? 0
                    let encodedRule = try rule.encodedString()
                    let descendants = TaskHierarchy(try Self.tasks(db)).descendants(of: id)
                    spawnPlan = (UUID().uuidString.lowercased(), nextDue, encodedRule, delta, descendants)
                }
            }

            let repeatNextId = spawnPlan?.newRootID ?? old.repeatNextId
            try db.execute(
                sql: "UPDATE tasks SET title=?,category=?,status=?,completed=?,position=?,updated_at=?,repeat_next_id=?,revision=revision+1 WHERE id=?",
                arguments: [title, category, status.rawValue, status == .done, position, nowStamp, repeatNextId, id]
            )
            let updated = try Self.task(db, id)
            try Self.record(db, updated, kind: "update", base: old.revision)

            if completeChildren || category != old.category {
                for child in TaskHierarchy(try Self.tasks(db)).descendants(of: id) {
                    // The Today view uses updatedAt as completion history; keep unchanged completed children intact.
                    if child.completed && category == old.category { continue }
                    try db.execute(
                        sql: "UPDATE tasks SET category=?,status=?,completed=?,updated_at=?,revision=revision+1 WHERE id=?",
                        arguments: [category, completeChildren ? "done" : child.status.rawValue, child.completed || completeChildren, nowStamp, child.id]
                    )
                    try Self.record(db, Self.task(db, child.id), kind: "update", base: child.revision)
                }
            }

            if let spawn = spawnPlan {
                try Self.spawnRecurringFamily(db, old: old, title: title, category: category, nowStamp: nowStamp, spawn: spawn)
            }
            return updated
        }
    }

    public func spawnedNextTask(for task: DotistTask) throws -> DotistTask? {
        guard let nextID = task.repeatNextId else { return nil }
        return try read { db in
            try DotistTask.fetchOne(db, sql: "SELECT * FROM tasks WHERE id=? AND deleted_at IS NULL", arguments: [nextID])
        }
    }

    @discardableResult
    public func setDueDate(_ id: String, date: String?) throws -> DotistTask {
        try write { db in let task = try Self.task(db, id); return try Self.dates(db, task, start: task.startDate, due: date) }
    }

    @discardableResult
    public func setStartDate(_ id: String, date: String?) throws -> DotistTask {
        try write { db in let task = try Self.task(db, id); return try Self.dates(db, task, start: date, due: task.dueDate) }
    }

    @discardableResult
    public func setDateRange(_ id: String, start: String?, due: String?) throws -> DotistTask {
        try write { try Self.dates($0, Self.task($0, id), start: start, due: due) }
    }

    @discardableResult
    public func setReminder(_ id: String, at reminderAt: String?) throws -> DotistTask {
        try Self.validateReminder(reminderAt)
        return try write { db in
            let old = try Self.task(db, id)
            guard reminderAt != old.reminderAt else { return old }
            let updatedAt = old.completed ? old.updatedAt : Self.timestamp()
            try db.execute(
                sql: "UPDATE tasks SET reminder_at=?,updated_at=?,revision=revision+1 WHERE id=?",
                arguments: [reminderAt, updatedAt, id]
            )
            let updated = try Self.task(db, id)
            try Self.record(db, updated, kind: "update", base: old.revision)
            return updated
        }
    }

    @discardableResult
    public func setRepeat(
        _ id: String,
        rule: TaskRecurrence?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) throws -> DotistTask {
        try write { db in
            let old = try Self.task(db, id)
            let today = TaskRecurrence.civilDateString(for: now, calendar: calendar)
            let (nextDueDate, encoded) = try Self.resolveRepeatSchedule(dueDate: old.dueDate, repeatRule: rule, today: today)
            if let start = old.startDate, let due = nextDueDate, start > due {
                throw TaskStoreError("开始日不能晚于到期日")
            }
            guard encoded != old.repeatRule || nextDueDate != old.dueDate else { return old }
            let updatedAt = old.completed ? old.updatedAt : Self.timestamp()
            try db.execute(
                sql: "UPDATE tasks SET repeat_rule=?,due_date=?,updated_at=?,revision=revision+1 WHERE id=?",
                arguments: [encoded, nextDueDate, updatedAt, id]
            )
            let updated = try Self.task(db, id)
            try Self.record(db, updated, kind: "update", base: old.revision)
            return updated
        }
    }

    @discardableResult
    public func setSchedule(
        _ id: String,
        dueDate: String?,
        reminderAt: String?,
        repeatRule: TaskRecurrence?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) throws -> DotistTask {
        try Self.validateDate(dueDate)
        try Self.validateReminder(reminderAt)
        return try write { db in
            let old = try Self.task(db, id)
            let today = TaskRecurrence.civilDateString(for: now, calendar: calendar)
            let (effectiveDueDate, encodedRepeat) = try Self.resolveRepeatSchedule(dueDate: dueDate, repeatRule: repeatRule, today: today)
            if let start = old.startDate, let due = effectiveDueDate, start > due {
                throw TaskStoreError("开始日不能晚于到期日")
            }
            guard effectiveDueDate != old.dueDate || reminderAt != old.reminderAt || encodedRepeat != old.repeatRule else {
                return old
            }
            let updatedAt = old.completed ? old.updatedAt : Self.timestamp()
            try db.execute(
                sql: "UPDATE tasks SET due_date=?,reminder_at=?,repeat_rule=?,updated_at=?,revision=revision+1 WHERE id=?",
                arguments: [effectiveDueDate, reminderAt, encodedRepeat, updatedAt, id]
            )
            let updated = try Self.task(db, id)
            try Self.record(db, updated, kind: "update", base: old.revision)
            return updated
        }
    }

    @discardableResult
    public func snoozeReminder(
        _ id: String,
        minutes: Int,
        now: Date = Date(),
        calendar: Calendar = .current
    ) throws -> DotistTask {
        guard minutes > 0 else { throw TaskStoreError("推迟时间需大于 0 分钟") }
        let snoozed = TaskReminder.snoozed(minutes: minutes, from: now, calendar: calendar)
        return try setReminder(id, at: snoozed.rawValue)
    }

    public func deleteTask(_ id: String) throws {
        try write { db in
            let now = Self.timestamp()
            let root = try Self.task(db, id)
            for task in [root] + TaskHierarchy(try Self.tasks(db)).descendants(of: id) {
                try db.execute(sql: "UPDATE tasks SET deleted_at=?,updated_at=?,revision=revision+1 WHERE id=?", arguments: [now, now, task.id])
                try Self.record(db, Self.task(db, task.id, deleted: true), kind: "delete", base: task.revision)
            }
        }
    }

    @discardableResult
    public func restoreTask(_ id: String) throws -> DotistTask {
        try write { db in
            let old = try Self.task(db, id, deleted: true)
            guard let stamp = old.deletedAt else { throw TaskStoreError("任务没有被删除") }
            let parent = try old.parentId.map { try Self.task(db, $0) }
            let category = parent?.category ?? old.category
            guard try String.fetchOne(db, sql: "SELECT id FROM task_groups WHERE id=? AND deleted_at IS NULL", arguments: [category]) != nil else {
                throw TaskStoreError("所属分组已删除，请先恢复分组")
            }
            let deleted = try DotistTask.fetchAll(db, sql: "SELECT * FROM tasks WHERE deleted_at=?", arguments: [stamp])
            let family = [old] + TaskHierarchy(deleted).descendants(of: id)
            try Self.validateParent(TaskHierarchy(try Self.tasks(db) + family), id: id, parent: parent)
            for task in family {
                try db.execute(sql: "UPDATE tasks SET deleted_at=NULL,category=?,updated_at=?,revision=revision+1 WHERE id=?", arguments: [category, Self.timestamp(), task.id])
                try Self.record(db, Self.task(db, task.id), kind: "restore", base: task.revision)
            }
            return try Self.task(db, id)
        }
    }

    // MARK: - Private Task Helpers

    private static func resolveRepeatSchedule(
        dueDate: String?,
        repeatRule: TaskRecurrence?,
        today: String
    ) throws -> (dueDate: String?, encodedRepeat: String?) {
        guard let repeatRule else { return (dueDate, nil) }
        let encoded = try repeatRule.encodedString()
        let effectiveDue = (repeatRule.anchor == .schedule && dueDate == nil) ? today : dueDate
        return (effectiveDue, encoded)
    }

    private static func dates(_ db: Database, _ old: DotistTask, start: String?, due: String?) throws -> DotistTask {
        try validateDate(start)
        try validateDate(due)
        if let start, let due, start > due { throw TaskStoreError("开始日不能晚于到期日") }
        guard start != old.startDate || due != old.dueDate else { return old }
        let updatedAt = old.completed ? old.updatedAt : timestamp()
        try db.execute(
            sql: "UPDATE tasks SET start_date=?,due_date=?,updated_at=?,revision=revision+1 WHERE id=?",
            arguments: [start, due, updatedAt, old.id]
        )
        let updated = try task(db, old.id)
        try record(db, updated, kind: "update", base: old.revision)
        return updated
    }

    private static func spawnRecurringFamily(
        _ db: Database,
        old: DotistTask,
        title: String,
        category: String,
        nowStamp: String,
        spawn: (newRootID: String, nextDue: String, encodedRule: String, delta: Int, descendants: [DotistTask])
    ) throws {
        let nextPosition = try Int64.fetchOne(
            db,
            sql: "SELECT COALESCE(MAX(position),-1)+1 FROM tasks WHERE category=? AND parent_id IS ? AND deleted_at IS NULL",
            arguments: [category, old.parentId]
        ) ?? 0
        let shiftedStart = old.startDate.flatMap { TaskRecurrence.shiftDate($0, byDays: spawn.delta) }
        let shiftedReminder = old.reminderAt.flatMap { TaskRecurrence.shiftReminder($0, byDays: spawn.delta) }
        try db.execute(sql: """
            INSERT INTO tasks (id,title,category,completed,position,created_at,updated_at,revision,parent_id,due_date,start_date,status,reminder_at,repeat_rule)
            VALUES (?,?,?,0,?,?,?,1,?,?,?,'todo',?,?)
            """, arguments: [spawn.newRootID, title, category, nextPosition, nowStamp, nowStamp,
                             old.parentId, spawn.nextDue, shiftedStart, shiftedReminder, spawn.encodedRule])
        let spawnedRoot = try Self.task(db, spawn.newRootID)
        try Self.record(db, spawnedRoot, kind: "create", base: nil)

        var idMap: [String: String] = [old.id: spawn.newRootID]
        for child in spawn.descendants {
            guard let newParentID = child.parentId.flatMap({ idMap[$0] }) else { continue }
            let newChildID = UUID().uuidString.lowercased()
            idMap[child.id] = newChildID
            let childDue = child.dueDate.flatMap { TaskRecurrence.shiftDate($0, byDays: spawn.delta) }
            let childStart = child.startDate.flatMap { TaskRecurrence.shiftDate($0, byDays: spawn.delta) }
            let childReminder = child.reminderAt.flatMap { TaskRecurrence.shiftReminder($0, byDays: spawn.delta) }
            try db.execute(sql: """
                INSERT INTO tasks (id,title,category,completed,position,created_at,updated_at,revision,parent_id,due_date,start_date,status,reminder_at,repeat_rule)
                VALUES (?,?,?,0,?,?,?,1,?,?,?,'todo',?,?)
                """, arguments: [newChildID, child.title, category, child.position, nowStamp, nowStamp,
                                 newParentID, childDue, childStart, childReminder, child.repeatRule])
            let clonedChild = try Self.task(db, newChildID)
            try Self.record(db, clonedChild, kind: "create", base: nil)
        }
    }
}
