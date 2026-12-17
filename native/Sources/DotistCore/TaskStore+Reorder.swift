import Foundation
import GRDB

extension TaskStore {
    /// Snapshot queries include all active descendants, independently of UI expansion.
    public func children(of id: String) throws -> [DotistTask] {
        try read { TaskHierarchy(try Self.tasks($0)).children(of: id) }
    }

    public func depth(of id: String) throws -> Int {
        try read { TaskHierarchy(try Self.tasks($0)).depth(of: id) }
    }

    public func descendants(of id: String) throws -> [DotistTask] {
        try read { TaskHierarchy(try Self.tasks($0)).descendants(of: id) }
    }

    public func subtreeHeight(of id: String) throws -> Int {
        try read { TaskHierarchy(try Self.tasks($0)).subtreeHeight(of: id) }
    }

    @discardableResult
    public func reparent(_ id: String, parentId: String?) throws -> DotistTask {
        try write { db in
            let old = try Self.task(db, id)
            if let parentId {
                let parent = try Self.task(db, parentId)
                try Self.validateParent(TaskHierarchy(try Self.tasks(db)), id: id, parent: parent)
                if old.parentId == parentId { return old }
                try Self.commitReorder(db, id, groupID: parent.category, parentID: parentId, beforeID: nil)
            } else {
                guard old.parentId != nil else { throw TaskStoreError("这已经是一级任务") }
                try Self.outdent(db, ids: [id])
            }
            return try Self.task(db, id)
        }
    }

    /// Selected descendants travel with their selected ancestor. All validation
    /// and writes (including outbox records) belong to this single transaction.
    @discardableResult
    public func indent(ids: [String]) throws -> [DotistTask] {
        try write { db in
            let hierarchy = TaskHierarchy(try Self.tasks(db))
            for id in Set(ids) { _ = try Self.task(db, id) }
            let selected = hierarchy.selectionRoots(ids: ids, groupIDs: try Self.groups(db).map(\.id))
            guard let first = selected.first else { return [] }
            let siblings = first.parentId.map { hierarchy.children(of: $0) }
                ?? hierarchy.outline().filter { $0.parentId == nil && $0.category == first.category }
            let selectedIDs = Set(ids)
            guard let index = siblings.firstIndex(where: { $0.id == first.id }),
                  let parent = siblings.prefix(index).last(where: { !selectedIDs.contains($0.id) }) else {
                throw TaskStoreError("前面没有可以作为父任务的任务")
            }
            for task in selected { try Self.validateParent(hierarchy, id: task.id, parent: parent) }
            for task in selected {
                try Self.commitReorder(db, task.id, groupID: parent.category, parentID: parent.id, beforeID: nil)
            }
            return try selected.map { try Self.task(db, $0.id) }
        }
    }

    @discardableResult
    public func outdent(ids: [String]) throws -> [DotistTask] {
        try write { try Self.outdent($0, ids: ids) }
    }

    @discardableResult
    private static func outdent(_ db: Database, ids: [String]) throws -> [DotistTask] {
        let hierarchy = TaskHierarchy(try tasks(db))
        for id in Set(ids) { _ = try task(db, id) }
        let selected = hierarchy.selectionRoots(ids: ids, groupIDs: try groups(db).map(\.id))
        var lastAfterParent: [String: String] = [:]
        for old in selected {
            guard let parentID = old.parentId else { continue }
            let parent = try task(db, parentID)
            let anchorID = lastAfterParent[parentID] ?? parentID
            let peers = try DotistTask.fetchAll(
                db,
                sql: "SELECT * FROM tasks WHERE category=? AND parent_id IS ? AND deleted_at IS NULL ORDER BY position,id",
                arguments: [parent.category, parent.parentId]
            )
            guard let index = peers.firstIndex(where: { $0.id == anchorID }) else { throw TaskStoreError("找不到任务") }
            let beforeID = peers.dropFirst(index + 1).first?.id
            try commitReorder(db, old.id, groupID: parent.category, parentID: parent.parentId, beforeID: beforeID)
            lastAfterParent[parentID] = old.id
        }
        return try selected.map { try task(db, $0.id) }
    }

    static func validateParent(_ hierarchy: TaskHierarchy, id: String, parent: DotistTask?) throws {
        if let parent {
            guard parent.id != id, !hierarchy.descendants(of: id).contains(where: { $0.id == parent.id }) else {
                throw TaskStoreError("不能将任务移到自己或自己的后代下面")
            }
        }
        let depth = parent.map { hierarchy.depth(of: $0.id) + 1 } ?? 0
        guard depth + hierarchy.subtreeHeight(of: id) <= DotistTask.maxDepth else {
            throw TaskStoreError("最多支持 5 层任务")
        }
    }

    /// Moves an entire subtree atomically. `beforeID` must be a destination
    /// sibling; nil appends. A stale anchor rolls back every write.
    public func commitReorder(_ id: String, groupID: String, parentID: String?, beforeID: String?) throws {
        try write { try Self.commitReorder($0, id, groupID: groupID, parentID: parentID, beforeID: beforeID) }
    }

    private static func commitReorder(_ db: Database, _ id: String, groupID: String, parentID: String?, beforeID: String?) throws {
        let old = try task(db, id)
        guard try groups(db).contains(where: { $0.id == groupID }) else { throw TaskStoreError("找不到分组") }
        let hierarchy = TaskHierarchy(try tasks(db))
        let parent = try parentID.map { try task(db, $0) }
        try validateParent(hierarchy, id: id, parent: parent)
        guard parent == nil || parent?.category == groupID else { throw TaskStoreError("子任务的分类跟随父任务") }
        let peers = try DotistTask.fetchAll(
            db,
            sql: "SELECT * FROM tasks WHERE category=? AND parent_id IS ? AND deleted_at IS NULL AND id<>? ORDER BY position,id",
            arguments: [groupID, parentID, id]
        )
        let anchor: DotistTask?
        if let beforeID {
            guard let found = peers.first(where: { $0.id == beforeID }) else { throw TaskStoreError("找不到任务") }
            anchor = found
        } else {
            anchor = peers.last
        }
        let now = timestamp()
        try db.execute(
            sql: "UPDATE tasks SET category=?,parent_id=?,updated_at=?,revision=revision+1 WHERE id=?",
            arguments: [groupID, parentID, old.completed ? old.updatedAt : now, id]
        )
        let moved = try task(db, id)
        try record(db, moved, kind: "update", base: old.revision)
        if let anchor { try reorder(db, task: moved, target: anchor, after: beforeID == nil) }
        if old.category != groupID {
            for child in hierarchy.descendants(of: id) {
                try db.execute(
                    sql: "UPDATE tasks SET category=?,updated_at=?,revision=revision+1 WHERE id=?",
                    arguments: [groupID, child.completed ? child.updatedAt : now, child.id]
                )
                try record(db, task(db, child.id), kind: "update", base: child.revision)
            }
        }
    }

    public func reorder(_ id: String, relativeTo targetId: String, after: Bool, allTasks: Bool) throws {
        try write { db in
            let task = try Self.task(db, id)
            let target = try Self.task(db, targetId)
            guard allTasks || (task.category == target.category && task.parentId == target.parentId) else {
                throw TaskStoreError("只能调整同级任务的顺序")
            }
            try Self.reorder(db, task: task, target: target, after: after)
        }
    }

    public func move(_ id: String, direction: Int) throws {
        guard [-1, 1].contains(direction) else { throw TaskStoreError("排序方向无效") }
        try write { db in
            let task = try Self.task(db, id)
            let peers = try Self.tasks(db)
                .filter { $0.category == task.category && $0.parentId == task.parentId }
                .sorted { $0.position == $1.position ? $0.id < $1.id : $0.position < $1.position }
            guard let index = peers.firstIndex(where: { $0.id == id }), peers.indices.contains(index + direction) else { return }
            try Self.reorder(db, task: task, target: peers[index + direction], after: direction > 0)
        }
    }

    private struct ReorderPeer: FetchableRecord {
        let id: String
        let position: Int64
        init(row: Row) {
            id = row[0]
            position = row[1]
        }
    }

    private static func reorder(_ db: Database, task: DotistTask, target: DotistTask, after: Bool) throws {
        guard task.id != target.id else { return }
        var peers = try ReorderPeer.fetchAll(db, sql: "SELECT id, position FROM tasks WHERE deleted_at IS NULL ORDER BY position,id")
        guard let source = peers.firstIndex(where: { $0.id == task.id }) else { throw TaskStoreError("找不到任务") }
        let moved = peers.remove(at: source)
        guard let targetIndex = peers.firstIndex(where: { $0.id == target.id }) else { throw TaskStoreError("找不到任务") }
        let insertion = targetIndex + (after ? 1 : 0)
        if insertion == source { return }
        peers.insert(moved, at: insertion)
        // Keep the narrowest valid gap so unrelated tasks retain their manual order and positions.
        func candidate(_ left: Bool) -> (unrelated: Int, changed: Int, first: Int, last: Int, start: Int64) {
            var first = insertion
            var last = insertion
            while true {
                let lower = first == 0 ? (partialValue: Int64.min, overflow: false) : peers[first - 1].position.addingReportingOverflow(1)
                let upper = last + 1 == peers.count ? (partialValue: Int64.max, overflow: false) : peers[last + 1].position.subtractingReportingOverflow(1)
                let latest = upper.partialValue.subtractingReportingOverflow(Int64(last - first))
                if !lower.overflow && !upper.overflow && !latest.overflow && lower.partialValue <= latest.partialValue {
                    let start = min(max(peers[first].position, lower.partialValue), latest.partialValue)
                    let changed = peers[first...last].enumerated().filter { $0.element.position != start + Int64($0.offset) }
                    return (changed.filter { $0.element.id != task.id && $0.element.id != target.id }.count, changed.count, first, last, start)
                }
                if first > 0 && (last + 1 == peers.count || left) { first -= 1 }
                else { last += 1 }
            }
        }
        let left = candidate(true)
        let right = candidate(false)
        let chosen = (left.unrelated, left.changed) <= (right.unrelated, right.changed) ? left : right
        let now = timestamp()
        for (index, peer) in peers[chosen.first...chosen.last].enumerated() {
            let position = chosen.start + Int64(index)
            if peer.position == position { continue }
            let current = try Self.task(db, peer.id)
            try db.execute(
                sql: "UPDATE tasks SET position=?,updated_at=?,revision=revision+1 WHERE id=?",
                arguments: [position, current.completed ? current.updatedAt : now, peer.id]
            )
            try record(db, Self.task(db, peer.id), kind: "reorder", base: current.revision)
        }
    }
}
