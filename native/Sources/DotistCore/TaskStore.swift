import Foundation
import GRDB

public struct TaskStoreError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}

public struct TaskSnapshot: Equatable, Sendable {
    public let tasks: [DotistTask]
    public let groups: [DotistGroup]
    public let tags: DotistTagDescription
    public init(tasks: [DotistTask], groups: [DotistGroup]) {
        self.tasks = tasks
        self.groups = groups
        tags = TaskTags.describe(tasks)
    }
}

/// The UI and MCP share this queue, including its transactions and change observations.
public final class TaskStore: @unchecked Sendable {
    public let database: DatabaseQueue
    private let path: String
    private let preferences: SettingsStore
    private let stateLock = NSLock()
    private var _snapshotFetchCount = 0
    private var _writeSequence: UInt64 = 0
    private var _selfSnapshottedSequence: UInt64?
    /// Accessed exclusively on GRDB's serial writer queue inside `write(_:)`.
    var inWriteTransaction = false
    public var snapshotFetchCount: Int { stateLock.withLock { _snapshotFetchCount } }

    private static let timestampLock = NSLock()
    private static let isoFormatter = ISO8601DateFormatter()
    private static let outboxEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return encoder
    }()

    func noteWriteCommitted() {
        stateLock.withLock { _writeSequence &+= 1 }
    }

    public static var dataDirectory: URL {
        ProcessInfo.processInfo.environment["DOTIST_DATA_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/com.dotist.app")
    }

    public init(databasePath: String? = nil) throws {
        path = databasePath ?? Self.dataDirectory.appendingPathComponent("tasks.sqlite").path
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var configuration = Configuration()
        configuration.busyMode = .timeout(3)
        database = try DatabaseQueue(path: path, configuration: configuration)
        let version = try database.read { try Int.fetchOne($0, sql: "PRAGMA user_version") ?? 0 }
        // v5 is the existing native data baseline. Keep additive columns compatible with v5 clients.
        guard version == 0 || version == 5 else {
            throw TaskStoreError("数据库不属于当前原生版本支持的数据格式，请使用备份或升级 Dotist")
        }
        if version == 0 {
            try database.write { db in
                try db.execute(sql: """
                    CREATE TABLE tasks (
                        id TEXT PRIMARY KEY, title TEXT NOT NULL, category TEXT NOT NULL,
                        completed INTEGER NOT NULL DEFAULT 0, position INTEGER NOT NULL,
                        created_at TEXT NOT NULL, updated_at TEXT NOT NULL, deleted_at TEXT,
                        revision INTEGER NOT NULL, remote_revision TEXT, parent_id TEXT, due_date TEXT,
                        status TEXT NOT NULL DEFAULT 'todo' CHECK(status IN ('todo','doing','done')),
                        start_date TEXT
                    );
                    CREATE INDEX task_order ON tasks(category,position,id);
                    CREATE INDEX task_parent ON tasks(parent_id);
                    CREATE INDEX task_due ON tasks(due_date);
                    CREATE INDEX task_status ON tasks(status,position,id);
                    CREATE TABLE task_groups (
                        id TEXT PRIMARY KEY, name TEXT NOT NULL, color TEXT NOT NULL, position INTEGER NOT NULL,
                        created_at TEXT NOT NULL, updated_at TEXT NOT NULL, deleted_at TEXT
                    );
                    CREATE TABLE sync_outbox (
                        operation_id TEXT PRIMARY KEY, task_id TEXT NOT NULL, kind TEXT NOT NULL,
                        base_revision INTEGER, payload TEXT NOT NULL, created_at TEXT NOT NULL
                    );
                    PRAGMA user_version=5;
                    """)
                for (position, pair) in [("work", "工作"), ("life", "生活"), ("study", "学习")].enumerated() {
                    try db.execute(sql: "INSERT INTO task_groups VALUES (?,?,?,?,?,?,NULL)",
                                   arguments: [pair.0, pair.1, pair.0, position, Self.timestamp(), Self.timestamp()])
                }
            }
        }
        // Add nullable reminder and recurrence columns in place for v5 compatibility.
        try database.write { db in
            let columns = try db.columns(in: "tasks").map(\.name)
            for column in ["reminder_at", "repeat_rule", "repeat_next_id"] where !columns.contains(column) {
                try db.execute(sql: "ALTER TABLE tasks ADD COLUMN \(column) TEXT")
            }
            // Add the system Inbox by identity; existing groups and task history stay intact.
            let now = Self.timestamp()
            try db.execute(sql: """
                INSERT OR IGNORE INTO task_groups (id,name,color,position,created_at,updated_at)
                VALUES (?, 'Inbox', 'work', (SELECT COALESCE(MIN(position),0)-1 FROM task_groups), ?, ?)
                """, arguments: [DotistGroup.inboxID, now, now])
        }
        preferences = try SettingsStore(path: directory.appendingPathComponent("settings.json"))
    }

    public func databasePath() throws -> String { path }
    public func settings() throws -> DotistSettings { preferences.current() }
    public func updateSettings(_ patch: DotistSettingsPatch) throws -> DotistSettings { try preferences.update(patch) }

    public func observe(
        onError: @escaping (Error) -> Void,
        onChange: @escaping (TaskSnapshot) -> Void
    ) -> any DatabaseCancellable {
        observeVersioned(onError: onError) { snapshot, _ in onChange(snapshot) }
    }

    public func observeVersioned(
        onError: @escaping (Error) -> Void,
        onChange: @escaping (TaskSnapshot, UInt64) -> Void
    ) -> any DatabaseCancellable {
        var initialized = false
        var lastDataVersion: Int?
        struct VersionedSnapshot: Equatable {
            let snapshot: TaskSnapshot
            let sequence: UInt64
        }
        let observation = ValueObservation.trackingConstantRegion { [weak self] db -> VersionedSnapshot? in
            let dataVersion = try Int.fetchOne(db, sql: "PRAGMA data_version")
            guard let self else {
                return VersionedSnapshot(snapshot: try TaskSnapshot(tasks: Self.tasks(db), groups: Self.groups(db)), sequence: 0)
            }
            let seq = self.stateLock.withLock { self._writeSequence }
            if !initialized {
                initialized = true
                lastDataVersion = dataVersion
                return VersionedSnapshot(snapshot: try self.buildSnapshot(db), sequence: seq)
            }
            let externalChange = lastDataVersion != nil && dataVersion != nil && lastDataVersion != dataVersion
            lastDataVersion = dataVersion
            let skip = !externalChange && self.stateLock.withLock {
                self._selfSnapshottedSequence == self._writeSequence
            }
            if skip { return nil }
            return VersionedSnapshot(snapshot: try self.buildSnapshot(db), sequence: seq)
        }.removeDuplicates()
        return observation.start(in: database, scheduling: .async(onQueue: .main), onError: onError) { value in
            if let value { onChange(value.snapshot, value.sequence) }
        }
    }

    public func performAndSnapshot(
        recordHistory: Bool,
        _ operation: (TaskStore) throws -> Void
    ) throws -> (patch: TaskMutationPatch?, snapshot: TaskSnapshot, writeSequence: UInt64) {
        try write { db in
            let patch: TaskMutationPatch?
            if recordHistory {
                patch = try self.captureChanges(operation)
            } else {
                try operation(self)
                patch = nil
            }
            let snapshot = try self.buildSnapshot(db)
            let nextSeq = self.stateLock.withLock { () -> UInt64 in
                let seq = self._writeSequence &+ 1
                self._selfSnapshottedSequence = seq
                return seq
            }
            return (patch, snapshot, nextSeq)
        }
    }

    public func snapshot() throws -> TaskSnapshot {
        try read { try self.buildSnapshot($0) }
    }

    private func buildSnapshot(_ db: Database) throws -> TaskSnapshot {
        stateLock.withLock { _snapshotFetchCount += 1 }
        return try TaskSnapshot(tasks: Self.tasks(db), groups: Self.groups(db))
    }

    public func listTasks() throws -> [DotistTask] { try read(Self.tasks) }
    public func listGroups() throws -> [DotistGroup] { try read(Self.groups) }
    public func task(id: String) throws -> DotistTask? {
        try read { db in
            try DotistTask.fetchOne(db, sql: "SELECT * FROM tasks WHERE id=? AND deleted_at IS NULL", arguments: [id])
        }
    }

    /// Prunes stale `sync_outbox` rows, reclaims expired leaf soft-delete tombstones,
    /// runs `PRAGMA optimize`, and optionally truncates the SQLite WAL journal file.
    @discardableResult
    public func compactStorage(
        maxOutboxRows: Int = 200,
        maxOutboxAgeDays: Int = 7,
        maxTombstoneAgeDays: Int = 30,
        truncateWAL: Bool = false,
        now: Date = Date()
    ) throws -> (prunedOutbox: Int, prunedTombstones: Int) {
        let outboxCutoff = Self.isoCutoffString(before: now, days: max(1, maxOutboxAgeDays))
        let tombstoneCutoff = Self.isoCutoffString(before: now, days: max(1, maxTombstoneAgeDays))
        let cap = max(0, maxOutboxRows)

        let counts = try database.write { db -> (Int, Int) in
            try db.execute(
                sql: """
                    DELETE FROM sync_outbox
                    WHERE created_at < ?
                       OR rowid NOT IN (SELECT rowid FROM sync_outbox ORDER BY rowid DESC LIMIT ?)
                    """,
                arguments: [outboxCutoff, cap]
            )
            let prunedOutbox = db.changesCount

            try db.execute(
                sql: """
                    DELETE FROM tasks
                    WHERE deleted_at IS NOT NULL
                      AND deleted_at < ?
                      AND id NOT IN (SELECT DISTINCT parent_id FROM tasks WHERE parent_id IS NOT NULL)
                    """,
                arguments: [tombstoneCutoff]
            )
            let prunedTombstones = db.changesCount
            try db.execute(sql: "PRAGMA optimize")
            return (prunedOutbox, prunedTombstones)
        }

        try database.inDatabase { db in
            let mode = truncateWAL ? "TRUNCATE" : "PASSIVE"
            try db.execute(sql: "PRAGMA wal_checkpoint(\(mode))")
        }
        return counts
    }

    private static func isoCutoffString(before date: Date, days: Int) -> String {
        let target = date.addingTimeInterval(-Double(days) * 86_400)
        let whole = floor(target.timeIntervalSince1970)
        return timestampLock.withLock {
            isoFormatter.string(from: Date(timeIntervalSince1970: whole))
        }
    }

    // MARK: - Shared Internal Helpers

    // LEGACY-MIGRATION: Keep legacy values writable for older MCP clients; they resolve to a neutral theme.
    static let colors = Set(DotistGroupColor.allCases.map(\.rawValue) + ["work", "life", "study", "rose", "moss"])

    static func tasks(_ db: Database) throws -> [DotistTask] {
        try DotistTask.fetchAll(db, sql: "SELECT * FROM tasks WHERE deleted_at IS NULL ORDER BY category,position,id")
    }

    static func groups(_ db: Database) throws -> [DotistGroup] {
        try DotistGroup.fetchAll(db, sql: "SELECT * FROM task_groups WHERE deleted_at IS NULL ORDER BY position,id")
    }

    static func task(_ db: Database, _ id: String, deleted: Bool = false) throws -> DotistTask {
        guard let task = try DotistTask.fetchOne(db, sql: "SELECT * FROM tasks WHERE id=?", arguments: [id]),
              deleted || task.deletedAt == nil else { throw TaskStoreError("找不到任务") }
        return task
    }

    static func resolveGroup(_ db: Database, _ key: String) throws -> String {
        guard let id = try String.fetchOne(db, sql: "SELECT id FROM task_groups WHERE deleted_at IS NULL AND (id=? OR name=?) ORDER BY id=? DESC LIMIT 1", arguments: [key, key, key]) else {
            throw TaskStoreError("无效的任务分类")
        }
        return id
    }

    static func availableGroupName(_ db: Database, _ name: String, except id: String, preservingName: Bool = false) throws {
        // Migrated custom Inbox names can coexist with the fixed Inbox; new name conflicts still fail.
        let inbox = preservingName ? DotistGroup.inboxID : id
        guard try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM task_groups WHERE deleted_at IS NULL AND name=? AND id<>? AND id<>?", arguments: [name, id, inbox]) == 0 else {
            throw TaskStoreError("已经有同名的分组")
        }
    }

    static func validated(_ value: String, limit: Int, empty: String, long: String) throws -> String {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw TaskStoreError(empty) }
        guard value.unicodeScalars.count <= limit else { throw TaskStoreError(long) }
        return value
    }

    static func validateDate(_ value: String?) throws {
        guard let value else { return }
        guard CivilDate(rawValue: value) != nil else { throw TaskStoreError("日期格式应为 YYYY-MM-DD") }
    }

    static func validateReminder(_ value: String?) throws {
        guard let value else { return }
        guard TaskReminder(rawValue: value) != nil else { throw TaskStoreError("提醒时间格式应为 YYYY-MM-DDTHH:mm") }
    }

    static func record(_ db: Database, _ task: DotistTask, kind: String, base: Int64?) throws {
        let payload = String(decoding: try outboxEncoder.encode(task), as: UTF8.self)
        try db.execute(sql: "INSERT INTO sync_outbox VALUES (?,?,?,?,?,?)", arguments: [UUID().uuidString.lowercased(), task.id, kind, base, payload, timestamp()])
    }

    static func timestamp() -> String {
        let now = Date().timeIntervalSince1970
        let whole = floor(now)
        let prefix = timestampLock.withLock {
            String(isoFormatter.string(from: Date(timeIntervalSince1970: whole)).dropLast())
        }
        return String(format: "%@.%09dZ", prefix, Int((now - whole) * 1_000_000_000))
    }
}

extension DotistTask: FetchableRecord {
    public init(row: Row) throws {
        guard let status = TaskStatus(rawValue: row["status"]) else { throw TaskStoreError("无效的任务状态") }
        self.init(id: row["id"], title: row["title"], category: row["category"], completed: row["completed"], status: status,
                  position: row["position"], createdAt: row["created_at"], updatedAt: row["updated_at"], deletedAt: row["deleted_at"],
                  revision: row["revision"], parentId: row["parent_id"], dueDate: row["due_date"], startDate: row["start_date"],
                  reminderAt: row["reminder_at"], repeatRule: row["repeat_rule"], repeatNextId: row["repeat_next_id"])
    }
}

extension DotistGroup: FetchableRecord {
    public init(row: Row) throws {
        self.init(id: row["id"], name: row["name"], color: row["color"], position: row["position"])
    }
}
