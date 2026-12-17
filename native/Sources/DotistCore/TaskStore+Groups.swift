import Foundation
import GRDB

extension TaskStore {
    @discardableResult
    public func addGroup(name: String, color: String? = nil) throws -> DotistGroup {
        try write { db in
            let name = try Self.validated(name, limit: 20, empty: "分组名不能为空", long: "分组名不能超过 20 个字")
            try Self.availableGroupName(db, name, except: "")
            let color = color ?? "none"
            guard Self.colors.contains(color) else { throw TaskStoreError("无效的分组颜色") }
            let id = UUID().uuidString.lowercased()
            let position = try Int64.fetchOne(db, sql: "SELECT COALESCE(MAX(position),-1)+1 FROM task_groups WHERE deleted_at IS NULL") ?? 0
            let now = Self.timestamp()
            try db.execute(sql: "INSERT INTO task_groups VALUES (?,?,?,?,?,?,NULL)", arguments: [id, name, color, position, now, now])
            return DotistGroup(id: id, name: name, color: color, position: position)
        }
    }

    @discardableResult
    public func updateGroup(_ id: String, name: String? = nil, color: String? = nil) throws -> DotistGroup {
        guard id != DotistGroup.inboxID else { throw TaskStoreError("Inbox 是固定的收集箱") }
        return try write { db in
            guard let old = try Self.groups(db).first(where: { $0.id == id }) else { throw TaskStoreError("找不到分组") }
            let name = try Self.validated(name ?? old.name, limit: 20, empty: "分组名不能为空", long: "分组名不能超过 20 个字")
            try Self.availableGroupName(db, name, except: id, preservingName: name == old.name)
            if let color { guard Self.colors.contains(color) else { throw TaskStoreError("无效的分组颜色") } }
            let color = color ?? old.color
            try db.execute(sql: "UPDATE task_groups SET name=?,color=?,updated_at=? WHERE id=?", arguments: [name, color, Self.timestamp(), id])
            return DotistGroup(id: id, name: name, color: color, position: old.position)
        }
    }

    public func moveGroup(_ id: String, direction: Int) throws {
        guard [-1, 1].contains(direction) else { throw TaskStoreError("排序方向无效") }
        guard id != DotistGroup.inboxID else { return }
        try write { db in
            let groups = try Self.groups(db).filter { $0.id != DotistGroup.inboxID }
            guard let index = groups.firstIndex(where: { $0.id == id }) else { throw TaskStoreError("找不到分组") }
            guard groups.indices.contains(index + direction) else { return }
            try moveGroup(id, toIndex: index + direction)
        }
    }

    /// The index is the final index among visible groups, with the system bucket excluded.
    public func moveGroup(_ id: String, toIndex: Int) throws {
        guard id != DotistGroup.inboxID else { return }
        try write { db in
            var groups = try Self.groups(db).filter { $0.id != DotistGroup.inboxID }
            guard let source = groups.firstIndex(where: { $0.id == id }) else { throw TaskStoreError("找不到分组") }
            let destination = min(max(toIndex, 0), groups.count - 1)
            guard source != destination else { return }
            groups.insert(groups.remove(at: source), at: destination)
            let now = Self.timestamp()
            for (position, group) in groups.enumerated() where group.position != Int64(position) {
                try db.execute(sql: "UPDATE task_groups SET position=?,updated_at=? WHERE id=?", arguments: [position, now, group.id])
            }
        }
    }

    public func setGroupColor(_ id: String, _ color: DotistGroupColor) throws {
        _ = try updateGroup(id, color: color.rawValue)
    }

    public func deleteGroup(_ id: String) throws {
        guard id != DotistGroup.inboxID else { throw TaskStoreError("Inbox 是固定的收集箱") }
        try write { db in
            let groups = try Self.groups(db)
            guard groups.contains(where: { $0.id == id }) else { throw TaskStoreError("找不到分组") }
            let now = Self.timestamp()
            try db.execute(sql: "UPDATE task_groups SET deleted_at=?,updated_at=? WHERE id=?", arguments: [now, now, id])
            let tasks = try DotistTask.fetchAll(db, sql: "SELECT * FROM tasks WHERE category=? ORDER BY position,id", arguments: [id])
            let roots = try DotistTask.fetchAll(db, sql: "SELECT * FROM tasks WHERE category=? AND parent_id IS NULL AND deleted_at IS NULL ORDER BY position,id", arguments: [DotistGroup.inboxID])
            var rootPosition = roots.last?.position ?? -1
            let rootCount = tasks.filter { $0.parentId == nil && $0.deletedAt == nil }.count
            if rootPosition.addingReportingOverflow(Int64(rootCount)).overflow {
                // Rebase only if appending would exceed SQLite's integer range.
                for (position, root) in roots.enumerated() where root.position != Int64(position) {
                    try db.execute(sql: "UPDATE tasks SET position=?,updated_at=?,revision=revision+1 WHERE id=?", arguments: [position, root.completed ? root.updatedAt : now, root.id])
                    try Self.record(db, Self.task(db, root.id), kind: "reorder", base: root.revision)
                }
                rootPosition = Int64(roots.count) - 1
            }
            for task in tasks {
                // Tombstones keep their deletion state, so separately deleted tasks remain restorable.
                var position = task.position
                if task.parentId == nil && task.deletedAt == nil { rootPosition += 1; position = rootPosition }
                try db.execute(sql: "UPDATE tasks SET category=?,position=?,updated_at=?,revision=revision+1 WHERE id=?", arguments: [DotistGroup.inboxID, position, task.completed ? task.updatedAt : now, task.id])
                try Self.record(db, Self.task(db, task.id, deleted: true), kind: "update", base: task.revision)
            }
        }
    }

    @discardableResult
    public func restoreGroup(_ id: String) throws -> DotistGroup {
        try write { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM task_groups WHERE id=?", arguments: [id]) else { throw TaskStoreError("找不到分组") }
            guard let stamp: String = row["deleted_at"] else { throw TaskStoreError("分组没有被删除") }
            let group = try DotistGroup(row: row)
            try Self.availableGroupName(db, group.name, except: id, preservingName: true)
            try db.execute(sql: "UPDATE task_groups SET deleted_at=NULL,updated_at=? WHERE id=?", arguments: [Self.timestamp(), id])
            for task in try DotistTask.fetchAll(db, sql: "SELECT * FROM tasks WHERE category=? AND deleted_at=?", arguments: [id, stamp]) {
                try db.execute(sql: "UPDATE tasks SET deleted_at=NULL,updated_at=?,revision=revision+1 WHERE id=?", arguments: [Self.timestamp(), task.id])
                try Self.record(db, Self.task(db, task.id), kind: "restore", base: task.revision)
            }
            return group
        }
    }
}
