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
    public internal(set) var plannedDay: String? = nil
    public internal(set) var plannedWeekStart: String? = nil
    public internal(set) var reminderAt: String? = nil
    public internal(set) var repeatRule: String? = nil
    public internal(set) var repeatNextId: String? = nil

    public var parsedReminder: TaskReminder? {
        reminderAt.flatMap(TaskReminder.init(rawValue:))
    }

    public var parsedRepeat: TaskRecurrence? {
        try? TaskRecurrence.parse(repeatRule)
    }

    public func withTitle(_ title: String) -> DotistTask {
        var copy = DotistTask(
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
            startDate: startDate
        )
        copy.plannedDay = plannedDay
        copy.plannedWeekStart = plannedWeekStart
        copy.reminderAt = reminderAt
        copy.repeatRule = repeatRule
        copy.repeatNextId = repeatNextId
        return copy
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

/// The user's intended work window, independent of the task's schedule.
public enum TaskPlanScope: String, CaseIterable, Sendable {
    case today = "plan-today"
    case week = "plan-week"
}

public struct DotistGroup: Codable, Identifiable, Equatable, Sendable {
    public static let inboxID = "inbox"
    public let id: String
    public let name: String
    public let color: String
    public let position: Int64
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

/// Stable persisted IDs; unknown or absent choices always resolve to defaults.
public enum DotistFontRole: String, CaseIterable, Sendable {
    case serifLatin, sansLatin, serifCjk, sansCjk
    public var choices: [String] {
        switch self {
        case .serifLatin: return ["newsreader", "source-serif-4", "brygada-1918", "pt-serif", "playfair-display", "zodiak", "gambarino", "system"]
        case .sansLatin: return ["atkinson-next", "source-sans-3", "figtree", "rubik", "work-sans", "public-sans", "quicksand", "plus-jakarta-sans", "switzer", "satoshi", "system"]
        case .serifCjk: return ["noto-serif", "chiron-sung-hk", "system"]
        case .sansCjk: return ["noto-sans", "system"]
        }
    }
    public var defaultValue: String { choices[0] }
    public func normalized(_ value: String?) -> String { value.flatMap { choices.contains($0) ? $0 : nil } ?? defaultValue }
}

public struct DotistFontPreferences: Equatable, Sendable {
    public var serifLatin: String
    public var sansLatin: String
    public var serifCjk: String
    public var sansCjk: String
    public init(serifLatin: String? = nil, sansLatin: String? = nil, serifCjk: String? = nil, sansCjk: String? = nil) {
        self.serifLatin = DotistFontRole.serifLatin.normalized(serifLatin)
        self.sansLatin = DotistFontRole.sansLatin.normalized(sansLatin)
        self.serifCjk = DotistFontRole.serifCjk.normalized(serifCjk)
        self.sansCjk = DotistFontRole.sansCjk.normalized(sansCjk)
    }
    public var cacheKey: String { [serifLatin, sansLatin, serifCjk, sansCjk].joined(separator: "|") }
}

/// Native glass material style for the expanded floating main panel.
public enum DotistPanelMaterial: String, Codable, CaseIterable, Sendable {
    /// Crystal-clear Liquid Glass (`NSGlassEffectView.Style.clear`).
    case clear
    /// System native adaptive frosted glass (`NSGlassEffectView.Style.regular`).
    case regular

    public static let defaultValue: DotistPanelMaterial = .regular

    public init(rawValue: String) {
        self = Self.allCases.first { $0.rawValue == rawValue } ?? Self.defaultValue
    }

    public init(from decoder: Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    /// Infer a default material when loading a legacy settings file that only
    /// persisted `opacity`/`frost`. Legacy clear/ultra presets (38/22, 8/4) map
    /// to `.clear`; standard/default (56/35, 60/40) and higher values map to `.regular`.
    public static func inferredFromLegacy(opacity: UInt8, frost: UInt8) -> DotistPanelMaterial {
        (opacity <= 40 && frost <= 25) ? .clear : .regular
    }
}

/// UI values always increase toward transparency. Persisted *_opacity keys
/// keep their historical meaning; loading an old file never inverts its values.
public enum DotistTransparency {
    public static func value(opacity: UInt8) -> Double { 100 - Double(min(100, opacity)) }
    public static func opacity(value: Double) -> UInt8 {
        UInt8((100 - min(100, max(0, value.isFinite ? value : 0))).rounded())
    }
}

/// Native preferences persisted next to the task database.
public struct DotistSettings: Codable, Equatable, Sendable {
    public var theme: String
    public var language: String
    // LEGACY-MIGRATION: serif font keys retained for backward-compatible settings.json decoding after unifying UI to sans-serif.
    public var fontSerifLatin: String? = nil
    public var fontSansLatin: String? = nil
    public var fontSerifCjk: String? = nil
    public var fontSansCjk: String? = nil
    public var fontPreferences: DotistFontPreferences {
        DotistFontPreferences(serifLatin: fontSerifLatin, sansLatin: fontSansLatin, serifCjk: fontSerifCjk, sansCjk: fontSansCjk)
    }
    /// Native glass material for the expanded main panel ("clear" or "regular").
    public var panelMaterial: String = DotistPanelMaterial.defaultValue.rawValue
    public var resolvedPanelMaterial: DotistPanelMaterial {
        DotistPanelMaterial(rawValue: panelMaterial)
    }
    /// Background opacity of side tabs (0...100).
    // LEGACY-MIGRATION: retained for backward-compatible settings.json decoding after retiring the ineffective Liquid Glass side-tab opacity slider.
    public var sideTabOpacity: UInt8 = 85
    public var toggleShortcut: String
    public var quickAddShortcut: String
    public var settingsShortcut: String
    public var viewsShortcut: String
    public var searchShortcut: String = "Command+K"
    public var shortcutScopes: [String: String] = ["toggle": "global", "quickAdd": "global", "settings": "app", "views": "off", "search": "app"]
    public var trayMode: String
    public var trayRotateSecs: UInt16
    public var trayLeftClick: String
    public var trayRightClick: String
    public var alwaysOnTop: Bool
    public var hoverExpand: Bool
    public var hoverPreviewTaskId: String? = nil
    public var todayFocusDate: String? = nil
    public var todayFocusTaskIds: [String] = []
    public var morningCarryoverHandledDate: String? = nil
    public var showDock: Bool
    public var showMenubar: Bool
    public var idleFade: Bool
    public var locked: Bool
    public var windowWidth: UInt32
    public var windowHeight: UInt32
    public var idleOpacity: UInt8
    public var idleDelaySecs: UInt8
    public var idleFadeSecs: UInt8
    public var trayFilter: String
    public var trayGroup: String
    public var groupColors: String
    public var tagOrder: [String] = []
    public var allColor: String = "none"
    public var accentColor: String = DotistAccentColor.defaultValue.rawValue
    public var filters: [String]
    public var defaultFilter: String
    public var autoCollapse: Bool
    public var autoCollapseSecs: UInt16
    public var autoCheckUpdates: Bool
    public var autoInstallUpdates: Bool
    public var skippedUpdateVersion: String
    public var lastUpdateError: String
    public var mcpEnabled: Bool
    public var notificationsEnabled: Bool = false
    public var notificationSound: Bool = true
    public var notificationsAlwaysSystem: Bool = false
    public var dailyDigestEnabled: Bool = false
    public var dailyDigestTime: String = "09:00"
}

// Keep the memberwise initializer used by SettingsStore while decoding newly
// added preferences safely from older snapshots as well as on-disk settings.
extension DotistSettings {
    private enum CodingKeys: String, CodingKey {
        case theme, language, fontSerifLatin, fontSansLatin, fontSerifCjk, fontSansCjk
        case panelMaterial, sideTabOpacity, toggleShortcut, quickAddShortcut, settingsShortcut, viewsShortcut, searchShortcut, shortcutScopes
        case trayMode, trayRotateSecs, trayLeftClick, trayRightClick
        case alwaysOnTop, hoverExpand, showDock, showMenubar, idleFade, locked
        case hoverPreviewTaskId, todayFocusDate, todayFocusTaskIds, morningCarryoverHandledDate
        case windowWidth, windowHeight, idleOpacity, idleDelaySecs, idleFadeSecs
        case trayFilter, trayGroup, groupColors, tagOrder, allColor, accentColor, filters, defaultFilter
        case autoCollapse, autoCollapseSecs, autoCheckUpdates, autoInstallUpdates
        case skippedUpdateVersion, lastUpdateError, mcpEnabled
        case notificationsEnabled, notificationSound, notificationsAlwaysSystem, dailyDigestEnabled, dailyDigestTime
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        theme = try values.decode(String.self, forKey: .theme)
        language = try values.decode(String.self, forKey: .language)
        fontSerifLatin = try values.decodeIfPresent(String.self, forKey: .fontSerifLatin)
        fontSansLatin = try values.decodeIfPresent(String.self, forKey: .fontSansLatin)
        fontSerifCjk = try values.decodeIfPresent(String.self, forKey: .fontSerifCjk)
        fontSansCjk = try values.decodeIfPresent(String.self, forKey: .fontSansCjk)
        sideTabOpacity = try values.decodeIfPresent(UInt8.self, forKey: .sideTabOpacity) ?? 85
        panelMaterial = try values.decodeIfPresent(String.self, forKey: .panelMaterial) ?? DotistPanelMaterial.defaultValue.rawValue
        toggleShortcut = try values.decode(String.self, forKey: .toggleShortcut)
        quickAddShortcut = try values.decode(String.self, forKey: .quickAddShortcut)
        settingsShortcut = try values.decode(String.self, forKey: .settingsShortcut)
        viewsShortcut = try values.decode(String.self, forKey: .viewsShortcut)
        searchShortcut = try values.decodeIfPresent(String.self, forKey: .searchShortcut) ?? "Command+K"
        shortcutScopes = try values.decodeIfPresent([String: String].self, forKey: .shortcutScopes) ?? ["toggle": "global", "quickAdd": "global", "settings": "app", "views": "off", "search": "app"]
        trayMode = try values.decode(String.self, forKey: .trayMode)
        trayRotateSecs = try values.decode(UInt16.self, forKey: .trayRotateSecs)
        trayLeftClick = try values.decode(String.self, forKey: .trayLeftClick)
        trayRightClick = try values.decode(String.self, forKey: .trayRightClick)
        alwaysOnTop = try values.decode(Bool.self, forKey: .alwaysOnTop)
        hoverExpand = try values.decode(Bool.self, forKey: .hoverExpand)
        hoverPreviewTaskId = try values.decodeIfPresent(String.self, forKey: .hoverPreviewTaskId)
        todayFocusDate = try values.decodeIfPresent(String.self, forKey: .todayFocusDate)
        todayFocusTaskIds = try values.decodeIfPresent([String].self, forKey: .todayFocusTaskIds) ?? []
        morningCarryoverHandledDate = try values.decodeIfPresent(String.self, forKey: .morningCarryoverHandledDate)
        showDock = try values.decode(Bool.self, forKey: .showDock)
        showMenubar = try values.decode(Bool.self, forKey: .showMenubar)
        idleFade = try values.decode(Bool.self, forKey: .idleFade)
        locked = try values.decode(Bool.self, forKey: .locked)
        windowWidth = try values.decode(UInt32.self, forKey: .windowWidth)
        windowHeight = try values.decode(UInt32.self, forKey: .windowHeight)
        idleOpacity = try values.decode(UInt8.self, forKey: .idleOpacity)
        idleDelaySecs = try values.decode(UInt8.self, forKey: .idleDelaySecs)
        idleFadeSecs = try values.decode(UInt8.self, forKey: .idleFadeSecs)
        trayFilter = try values.decode(String.self, forKey: .trayFilter)
        trayGroup = try values.decode(String.self, forKey: .trayGroup)
        groupColors = try values.decode(String.self, forKey: .groupColors)
        tagOrder = try values.decodeIfPresent([String].self, forKey: .tagOrder) ?? []
        allColor = try values.decodeIfPresent(String.self, forKey: .allColor) ?? "none"
        // LEGACY-MIGRATION: existing settings files without accent_color default to bamboo green.
        accentColor = DotistAccentColor(rawValueOrDefault: try values.decodeIfPresent(String.self, forKey: .accentColor)).rawValue
        filters = try values.decode([String].self, forKey: .filters)
        defaultFilter = try values.decode(String.self, forKey: .defaultFilter)
        autoCollapse = try values.decode(Bool.self, forKey: .autoCollapse)
        autoCollapseSecs = try values.decode(UInt16.self, forKey: .autoCollapseSecs)
        autoCheckUpdates = try values.decode(Bool.self, forKey: .autoCheckUpdates)
        autoInstallUpdates = try values.decode(Bool.self, forKey: .autoInstallUpdates)
        skippedUpdateVersion = try values.decode(String.self, forKey: .skippedUpdateVersion)
        lastUpdateError = try values.decode(String.self, forKey: .lastUpdateError)
        mcpEnabled = try values.decode(Bool.self, forKey: .mcpEnabled)
        notificationsEnabled = try values.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? false
        notificationSound = try values.decodeIfPresent(Bool.self, forKey: .notificationSound) ?? true
        notificationsAlwaysSystem = try values.decodeIfPresent(Bool.self, forKey: .notificationsAlwaysSystem) ?? false
        dailyDigestEnabled = try values.decodeIfPresent(Bool.self, forKey: .dailyDigestEnabled) ?? false
        dailyDigestTime = try values.decodeIfPresent(String.self, forKey: .dailyDigestTime) ?? "09:00"
    }
}

public enum DotistAccentColor: String, CaseIterable, Codable, Sendable {
    case bamboo
    case system
    case blue
    case purple
    case pink
    case orange
    case graphite

    public static let defaultValue: DotistAccentColor = .bamboo

    public init(rawValueOrDefault raw: String?) {
        self = raw.flatMap(DotistAccentColor.init(rawValue:)) ?? Self.defaultValue
    }
}

public struct DotistSettingsPatch: Encodable, Sendable {
    public var theme: String?
    public var accentColor: String?
    public var language: String?
    public var fontSerifLatin: String?
    public var fontSansLatin: String?
    public var fontSerifCjk: String?
    public var fontSansCjk: String?
    public var panelMaterial: String?
    public var sideTabOpacity: UInt8?
    public var alwaysOnTop: Bool?
    public var hoverExpand: Bool?
    /// A task ID selects a preview, an empty string clears it, and nil leaves it unchanged.
    public var hoverPreviewTaskId: String?
    /// YYYY-MM-DD civil date for `todayFocusTaskIds`, empty string clears it, nil leaves unchanged.
    public var todayFocusDate: String?
    /// Ordered task IDs for today's top priorities (capped at 3).
    public var todayFocusTaskIds: [String]?
    /// YYYY-MM-DD civil date when morning carryover was handled/dismissed; empty string clears it.
    public var morningCarryoverHandledDate: String?
    public var idleFade: Bool?
    public var locked: Bool?
    public var windowWidth: UInt32?
    public var windowHeight: UInt32?
    public var idleOpacity: UInt8?
    public var idleDelaySecs: UInt8?
    public var idleFadeSecs: UInt8?
    public var groupColors: String?
    public var tagOrder: [String]?
    public var allColor: String?
    public var filters: [String]?
    public var defaultFilter: String?
    public var autoCollapse: Bool?
    public var autoCollapseSecs: UInt16?
    public var showDock: Bool?
    public var showMenubar: Bool?
    public var trayMode: String?
    public var trayRotateSecs: UInt16?
    public var trayLeftClick: String?
    public var trayRightClick: String?
    public var trayFilter: String?
    public var trayGroup: String?
    public var toggleShortcut: String?
    public var quickAddShortcut: String?
    public var settingsShortcut: String?
    public var viewsShortcut: String?
    public var searchShortcut: String?
    public var shortcutScopes: [String: String]?
    public var autoCheckUpdates: Bool?
    public var autoInstallUpdates: Bool?
    public var skippedUpdateVersion: String?
    public var lastUpdateError: String?
    public var mcpEnabled: Bool?
    public var notificationsEnabled: Bool?
    public var notificationSound: Bool?
    public var notificationsAlwaysSystem: Bool?
    public var dailyDigestEnabled: Bool?
    public var dailyDigestTime: String?
    public init() {}
}
