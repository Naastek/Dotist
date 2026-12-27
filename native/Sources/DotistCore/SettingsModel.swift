import Foundation

/// Stable persisted IDs; unknown or absent choices always resolve to defaults.
public enum DotistFontRole: String, CaseIterable, Sendable {
    // LEGACY-MIGRATION: serif roles retained for backward-compatible settings.json decoding; active UI uses unified sans-serif.
    case serifLatin, sansLatin, serifCjk, sansCjk
    public var choices: [String] {
        switch self {
        case .serifLatin: return ["system", "newsreader", "source-serif-4", "brygada-1918", "pt-serif", "playfair-display", "zodiak", "gambarino"]
        case .sansLatin: return ["atkinson-next", "system", "plus-jakarta-sans", "figtree", "source-sans-3", "public-sans", "work-sans", "rubik", "quicksand", "switzer", "satoshi"]
        case .serifCjk: return ["system", "noto-serif", "chiron-sung-hk"]
        case .sansCjk: return ["system", "noto-sans-sc", "noto-sans-tc", "noto-sans-jp"]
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

    // LEGACY-MIGRATION: infer material when loading a pre-0.3 settings file with only opacity/frost.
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
    // LEGACY-MIGRATION: retained for backward-compatible settings.json decoding after retiring the ineffective Liquid Glass side-tab opacity slider.
    public var sideTabOpacity: UInt8 = 85
    public var toggleShortcut: String
    public var quickAddShortcut: String
    // LEGACY-MIGRATION: retained for backward-compatible settings.json decoding; ⌘, is now a fixed standard macOS app shortcut.
    public var settingsShortcut: String
    public var viewsShortcut: String
    public var searchShortcut: String = "Command+K"
    public var shortcutScopes: [String: String] = ["toggle": "global", "quickAdd": "global", "settings": "app", "views": "app", "search": "app"]
    public var trayMode: String
    public var trayRotateSecs: UInt16
    public var trayLeftClick: String
    public var trayRightClick: String
    public var alwaysOnTop: Bool
    public var hoverExpand: Bool
    public var hoverPreviewTaskId: String? = nil
    public var todayFocusDate: String? = nil
    public var todayFocusTaskIds: [String] = []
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
    // LEGACY-MIGRATION: retained for backward-compatible settings.json decoding/round-tripping of historical configs.
    public var groupColors: String
    public var tagOrder: [String] = []
    public var allColor: String = "none"
    public var accentColor: String = DotistAccentColor.defaultValue.rawValue
    public var filters: [String]
    public var defaultFilter: String
    /// Controls date filter strip behavior in the main panel ("auto", "manual", or "always").
    public var filterStripMode: String = "auto"
    public var autoCollapse: Bool
    public var autoCollapseSecs: UInt16
    public var autoCheckUpdates: Bool
    public var autoInstallUpdates: Bool
    public var skippedUpdateVersion: String
    public var lastUpdateError: String
    public var mcpEnabled: Bool
    public var notificationsEnabled: Bool = false
    public var notificationSound: Bool = true
    public var notificationsAlwaysSystem: Bool = true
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
        case hoverPreviewTaskId, todayFocusDate, todayFocusTaskIds
        case windowWidth, windowHeight, idleOpacity, idleDelaySecs, idleFadeSecs
        case trayFilter, trayGroup, groupColors, tagOrder, allColor, accentColor, filters, defaultFilter, filterStripMode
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
        shortcutScopes = try values.decodeIfPresent([String: String].self, forKey: .shortcutScopes) ?? ["toggle": "global", "quickAdd": "global", "settings": "app", "views": "app", "search": "app"]
        trayMode = try values.decode(String.self, forKey: .trayMode)
        trayRotateSecs = try values.decode(UInt16.self, forKey: .trayRotateSecs)
        trayLeftClick = try values.decode(String.self, forKey: .trayLeftClick)
        trayRightClick = try values.decode(String.self, forKey: .trayRightClick)
        alwaysOnTop = try values.decode(Bool.self, forKey: .alwaysOnTop)
        hoverExpand = try values.decode(Bool.self, forKey: .hoverExpand)
        hoverPreviewTaskId = try values.decodeIfPresent(String.self, forKey: .hoverPreviewTaskId)
        todayFocusDate = try values.decodeIfPresent(String.self, forKey: .todayFocusDate)
        todayFocusTaskIds = try values.decodeIfPresent([String].self, forKey: .todayFocusTaskIds) ?? []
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
        groupColors = try values.decodeIfPresent(String.self, forKey: .groupColors) ?? "none"
        tagOrder = try values.decodeIfPresent([String].self, forKey: .tagOrder) ?? []
        allColor = try values.decodeIfPresent(String.self, forKey: .allColor) ?? "none"
        // LEGACY-MIGRATION: existing settings files without accent_color default to bamboo green.
        accentColor = DotistAccentColor(rawValueOrDefault: try values.decodeIfPresent(String.self, forKey: .accentColor)).rawValue
        filters = try values.decode([String].self, forKey: .filters)
        defaultFilter = try values.decode(String.self, forKey: .defaultFilter)
        filterStripMode = try values.decodeIfPresent(String.self, forKey: .filterStripMode) ?? "auto"
        autoCollapse = try values.decode(Bool.self, forKey: .autoCollapse)
        autoCollapseSecs = try values.decode(UInt16.self, forKey: .autoCollapseSecs)
        autoCheckUpdates = try values.decode(Bool.self, forKey: .autoCheckUpdates)
        autoInstallUpdates = try values.decode(Bool.self, forKey: .autoInstallUpdates)
        skippedUpdateVersion = try values.decode(String.self, forKey: .skippedUpdateVersion)
        lastUpdateError = try values.decode(String.self, forKey: .lastUpdateError)
        mcpEnabled = try values.decode(Bool.self, forKey: .mcpEnabled)
        notificationsEnabled = try values.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? false
        notificationSound = try values.decodeIfPresent(Bool.self, forKey: .notificationSound) ?? true
        notificationsAlwaysSystem = try values.decodeIfPresent(Bool.self, forKey: .notificationsAlwaysSystem) ?? true
        dailyDigestEnabled = try values.decodeIfPresent(Bool.self, forKey: .dailyDigestEnabled) ?? false
        dailyDigestTime = try values.decodeIfPresent(String.self, forKey: .dailyDigestTime) ?? "09:00"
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
    public var filterStripMode: String?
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
