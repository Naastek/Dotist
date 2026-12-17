import Foundation

public enum TaskStatus: String, Codable, Sendable {
    case todo, doing, done
}

public struct DotistTask: Codable, Identifiable, Equatable, Sendable {
    /// Root tasks have depth zero; five levels are supported without a schema change.
    public static let maxDepth = 4
    public let id: String
    public let title: String
    public let category: String
    public let completed: Bool
    public let status: TaskStatus
    public let position: Int64
    public let createdAt: String
    public let updatedAt: String
    public let deletedAt: String?
    public let revision: Int64
    public let parentId: String?
    public let dueDate: String?
    public let startDate: String?
    public internal(set) var reminderAt: String? = nil
    public internal(set) var repeatRule: String? = nil
    public internal(set) var repeatNextId: String? = nil

    public init(
        id: String,
        title: String,
        category: String,
        completed: Bool = false,
        status: TaskStatus = .todo,
        position: Int64 = 0,
        createdAt: String = "",
        updatedAt: String = "",
        deletedAt: String? = nil,
        revision: Int64 = 1,
        parentId: String? = nil,
        dueDate: String? = nil,
        startDate: String? = nil,
        reminderAt: String? = nil,
        repeatRule: String? = nil,
        repeatNextId: String? = nil
    ) {
        self.id = id
        self.title = title
        self.category = category
        self.completed = completed
        self.status = status
        self.position = position
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.revision = revision
        self.parentId = parentId
        self.dueDate = dueDate
        self.startDate = startDate
        self.reminderAt = reminderAt
        self.repeatRule = repeatRule
        self.repeatNextId = repeatNextId
    }

    public var parsedReminder: TaskReminder? {
        reminderAt.flatMap(TaskReminder.init(rawValue:))
    }

    public var parsedRepeat: TaskRecurrence? {
        try? TaskRecurrence.parse(repeatRule)
    }

    public func withTitle(_ title: String) -> DotistTask {
        DotistTask(
            id: id,
            title: title,
            category: category,
            completed: completed,
            status: status,
            position: position,
            createdAt: createdAt,
            updatedAt: updatedAt,
            deletedAt: deletedAt,
            revision: revision,
            parentId: parentId,
            dueDate: dueDate,
            startDate: startDate,
            reminderAt: reminderAt,
            repeatRule: repeatRule,
            repeatNextId: repeatNextId
        )
    }
}

/// Lightweight normalization for newly captured task titles without altering edits to existing tasks.
public enum TaskTitleInput {
    private static let leadingUncheckedCheckbox = try! NSRegularExpression(
        pattern: #"^(?:[-*]\s*\[\s*\]|\[\s*\])\s+"#
    )

    /// Strips a leading Markdown unchecked checkbox prefix (`- [ ] `, `* [ ] `, `[ ] `, `[] `)
    /// when non-empty body text remains.
    public static func normalizeNewTaskTitle(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let fullRange = NSRange(trimmed.startIndex..., in: trimmed)
        guard let match = leadingUncheckedCheckbox.firstMatch(in: trimmed, range: fullRange),
              let range = Range(match.range, in: trimmed) else {
            return trimmed
        }
        let stripped = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? trimmed : stripped
    }
}

public struct DotistGroup: Codable, Identifiable, Equatable, Sendable {
    public static let inboxID = "inbox"
    public let id: String
    public let name: String
    public let color: String
    public let position: Int64

    public init(id: String, name: String, color: String, position: Int64) {
        self.id = id
        self.name = name
        self.color = color
        self.position = position
    }
}

/// Stored independently of the UI palette. Legacy or unknown colors are neutral.
public enum DotistGroupColor: String, Codable, CaseIterable, Sendable {
    case none, red, orange, yellow, green, teal, blue, purple, pink

    public init(rawValue: String) {
        self = Self.allCases.first { $0.rawValue == rawValue } ?? .none
    }

    public init(from decoder: Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    public var localizedNameKey: String {
        switch self {
        case .none: return "无颜色"
        case .red: return "红"
        case .orange: return "橙"
        case .yellow: return "黄"
        case .green: return "绿"
        case .teal: return "青"
        case .blue: return "蓝"
        case .purple: return "紫"
        case .pink: return "粉"
        }
    }
}

public struct DotistTaskTags: Decodable, Equatable, Sendable {
    public let id: String
    public let text: String
    public let tags: [String]
}

public struct DotistTagCount: Decodable, Identifiable, Equatable, Sendable {
    public let tag: String
    public let open: Int
    public let all: Int
    public var id: String { tag }
}

public struct DotistTagDescription: Decodable, Equatable, Sendable {
    public let tasks: [DotistTaskTags]
    public let counts: [DotistTagCount]
}
