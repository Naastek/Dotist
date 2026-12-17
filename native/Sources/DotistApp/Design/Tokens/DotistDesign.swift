import AppKit
import Combine
import CoreText
import DotistCore

/// Post-mutation Combine publisher wrapper so subscribers synchronously observe the updated value.
@propertyWrapper
final class PostSetPublished<Value> {
    private let subject: CurrentValueSubject<Value, Never>
    var wrappedValue: Value {
        get { subject.value }
        set { subject.send(newValue) }
    }
    var projectedValue: AnyPublisher<Value, Never> { subject.eraseToAnyPublisher() }
    init(wrappedValue: Value) {
        self.subject = CurrentValueSubject(wrappedValue)
    }
}

/// Observable typography state for AppKit views reacting to font preference changes.
final class DotistTypography: ObservableObject {
    static let shared = DotistTypography()
    @PostSetPublished var preferences = DotistFontPreferences()
}

enum DotistDesign {
    static let windowCornerRadius: CGFloat = 20
    private static let fonts = NSCache<NSString, NSFont>()

    static var fontPreferences: DotistFontPreferences {
        get { DotistTypography.shared.preferences }
        set {
            guard newValue != fontPreferences else { return }
            fonts.removeAllObjects()
            DotistTypography.shared.preferences = newValue
        }
    }
    static var fontCacheKey: String { fontPreferences.cacheKey }

    static let ink = dynamic(0x1c1c1f, 0xeeeef0)
    static let muted = dynamic(0x5b5b61, 0xc0c0c6, highLight: 0x414147, highDark: 0xd8d8dd)
    static let faint = dynamic(0x76767c, 0x8e8e96, highLight: 0x505056, highDark: 0xc8c8cf)
    static let checkStroke = dynamic(0x9a9aa0, 0x77777f)

    /// Active app-wide accent color preference (bamboo default, or native macOS system accent / curated presets).
    static var accentPreference: DotistAccentColor = .bamboo

    static let accent = NSColor(name: nil) { appearance in
        accentColor(for: accentPreference, in: appearance)
    }

    static func accentColor(for choice: DotistAccentColor, in appearance: NSAppearance) -> NSColor {
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let high = increasedContrast(appearance)
        switch choice {
        case .system:
            return NSColor.controlAccentColor
        case .bamboo:
            return rgb(dark ? (high ? 0xb4f5d6 : 0x7ee6b4) : (high ? 0x1b6e4c : 0x288a62))
        case .blue:
            return rgb(dark ? (high ? 0xadceff : 0x75b8ff) : (high ? 0x1554cc : 0x2272eb))
        case .purple:
            return rgb(dark ? (high ? 0xddc9ff : 0xc09eff) : (high ? 0x5c36bd : 0x7c52e6))
        case .pink:
            return rgb(dark ? (high ? 0xffc2db : 0xff94c0) : (high ? 0xb32966 : 0xe04688))
        case .orange:
            return rgb(dark ? (high ? 0xffc79e : 0xffa666) : (high ? 0xb84f14 : 0xe56d22))
        case .graphite:
            return rgb(dark ? (high ? 0xe0e0e6 : 0xb8b8c0) : (high ? 0x242428 : 0x3d3d43))
        }
    }

    static func accentSwatchColor(_ choice: DotistAccentColor) -> NSColor {
        NSColor(name: nil) { appearance in
            accentColor(for: choice, in: appearance)
        }
    }

    static let danger = dynamic(0xd64038, 0xff8575, highLight: 0xb02820, highDark: 0xffaca1)
    /// Opaque accessibility fallback surface used when Reduce Transparency or Increase Contrast is active.
    static let solidFallbackSurface = dynamic(0xf5f5f6, 0x1c1c1e)
    static let rule = NSColor(name: nil) { appearance in
        let high = increasedContrast(appearance)
        return appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(high ? 0.35 : 0.13)
            : NSColor.black.withAlphaComponent(high ? 0.32 : 0.12)
    }
    static let surface = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.10)
            : NSColor.white.withAlphaComponent(0.68)
    }

    static func appearance(for theme: String) -> NSAppearance? {
        switch theme {
        case "light": return NSAppearance(named: .aqua)
        case "dark": return NSAppearance(named: .darkAqua)
        default: return nil
        }
    }

    static func resolve(_ color: NSColor, in appearance: NSAppearance?) -> CGColor {
        var resolved = color.cgColor
        (appearance ?? NSApp.effectiveAppearance).performAsCurrentDrawingAppearance {
            resolved = color.cgColor
        }
        return resolved
    }

    /// Resolves a dynamic NSColor under the given appearance and multiplies its alpha by `opacity`.
    static func resolve(_ color: NSColor, opacity: CGFloat, in appearance: NSAppearance?) -> CGColor {
        var resolved = NSColor.clear.cgColor
        (appearance ?? NSApp.effectiveAppearance).performAsCurrentDrawingAppearance {
            let base = color.cgColor
            resolved = base.copy(alpha: base.alpha * opacity) ?? base
        }
        return resolved
    }

    private static func rgb(_ hex: Int) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255,
            alpha: 1
        )
    }

    static func increasedContrast(_ appearance: NSAppearance) -> Bool {
        let match = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
        return NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            || match == .accessibilityHighContrastAqua
            || match == .accessibilityHighContrastDarkAqua
    }

    static func usesSolidSurface(for appearance: NSAppearance) -> Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            || increasedContrast(appearance)
    }

    private static func dynamic(_ light: Int, _ dark: Int, highLight: Int? = nil, highDark: Int? = nil) -> NSColor {
        NSColor(name: nil) { appearance in
            let darkAppearance = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let high = increasedContrast(appearance)
            return rgb(darkAppearance ? (high ? highDark ?? dark : dark) : (high ? highLight ?? light : light))
        }
    }

    /// Registers fonts for this process only; the user's installed fonts are never changed.
    static func registerFonts(in directory: URL? = nil) {
        guard let directory = directory ?? Bundle.main.resourceURL?.appendingPathComponent("Fonts", isDirectory: true) else { return }
        for name in ["Newsreader", "AtkinsonHyperlegibleNext", "ChironSungHK", "SourceSans3", "SourceSerif4", "NotoSansSC", "NotoSansTC", "NotoSansJP", "NotoSerifSC", "NotoSerifTC", "NotoSerifJP", "Figtree", "Rubik", "WorkSans", "PublicSans", "Quicksand", "PlusJakartaSans", "Brygada1918", "PTSerif", "PTSerifBold", "PlayfairDisplay"] {
            let url = directory.appendingPathComponent("\(name).ttf")
            if FileManager.default.fileExists(atPath: url.path) {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
        fonts.removeAllObjects()
    }

    /// Unified sans-serif font entry points for names and body text.
    static func nameFont(_ size: CGFloat, weight: NSFont.Weight = .regular, language: String) -> NSFont {
        nativeFont(size, weight: weight, serif: false, language: language)
    }

    static func textFont(_ size: CGFloat, weight: NSFont.Weight = .regular, language: String) -> NSFont {
        nativeFont(size, weight: weight, serif: false, language: language)
    }

    static func font(_ size: CGFloat, weight: NSFont.Weight = .regular, serif: Bool = false, language: String) -> NSFont {
        nativeFont(size, weight: weight, serif: serif, language: language)
    }

    static func nativeFont(_ size: CGFloat, weight: NSFont.Weight = .regular, serif: Bool = false, language: String, preferences: DotistFontPreferences? = nil) -> NSFont {
        let preferences = preferences ?? fontPreferences
        let region = ["zh-HK", "zh-Hant-HK"].contains(where: { language.hasPrefix($0) }) ? "HK" : ["zh-TW", "zh-Hant"].contains(where: { language.hasPrefix($0) }) ? "TC" : "SC"
        let key = "\(preferences.cacheKey)|\(size)|\(weight.rawValue)|\(serif)|\(region)" as NSString
        if let cached = fonts.object(forKey: key) { return cached }
        let latin = serif ? preferences.serifLatin : preferences.sansLatin
        let source = serif ? "Source Serif 4" : "Source Sans 3"
        let primary = serif ? "Newsreader" : "Atkinson Hyperlegible Next"
        let system = systemFont(size, weight: weight, serif: serif)
        let families = ["newsreader": "Newsreader", "source-serif-4": "Source Serif 4", "atkinson-next": "Atkinson Hyperlegible Next", "source-sans-3": "Source Sans 3", "figtree": "Figtree", "rubik": "Rubik", "work-sans": "Work Sans", "public-sans": "Public Sans", "quicksand": "Quicksand", "plus-jakarta-sans": "Plus Jakarta Sans", "brygada-1918": "Brygada 1918", "pt-serif": "PT Serif", "playfair-display": "Playfair Display", "switzer": "Switzer", "satoshi": "Satoshi", "zodiak": "Zodiak", "gambarino": "Gambarino"]
        let candidates = latin == "system" ? [] : (localFontFamilies(latin) ?? [families[latin] ?? primary]) + [source, primary]
        let base = candidates.lazy.compactMap { familyFont($0, size: size, weight: weight) }.first ?? system
        let cascade = cjkFamilies(serif: serif, region: region, preferences: preferences).compactMap {
            familyFont($0, size: size, weight: weight)?.fontDescriptor
        }
        let descriptor = base.fontDescriptor.addingAttributes([.cascadeList: cascade])
        let font = NSFont(descriptor: descriptor, size: size) ?? base
        fonts.setObject(font, forKey: key)
        return font
    }

    static func localFontFamilies(_ id: String) -> [String]? {
        ["switzer": ["Switzer", "Switzer Variable"], "satoshi": ["Satoshi", "Satoshi Variable"], "zodiak": ["Zodiak", "Zodiak Variable"], "gambarino": ["Gambarino"]][id]
    }

    static func cjkFamilies(serif: Bool, region: String, preferences: DotistFontPreferences) -> [String] {
        let noto = "Noto \(serif ? "Serif" : "Sans") \(region == "HK" ? "TC" : region)"
        let system = serif ? (region == "SC" ? "Songti SC" : "Songti TC") : "PingFang \(region == "JP" ? "TC" : region)"
        let choice = serif ? preferences.serifCjk : preferences.sansCjk
        if serif && choice == "chiron-sung-hk" && ["TC", "HK"].contains(region) { return ["Chiron Sung HK VF", noto, system] }
        if choice == "system" && region != "JP" { return [system, noto] }
        return [noto, region == "JP" ? (serif ? "Hiragino Mincho ProN" : "Hiragino Sans") : system]
    }

    private static func systemFont(_ size: CGFloat, weight: NSFont.Weight, serif: Bool) -> NSFont {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        guard serif, let descriptor = font.fontDescriptor.withDesign(.serif) else { return font }
        return NSFont(descriptor: descriptor, size: size) ?? font
    }

    static func familyFont(_ family: String, size: CGFloat, weight: NSFont.Weight) -> NSFont? {
        let descriptor = NSFontDescriptor(fontAttributes: [.family: family, .traits: [NSFontDescriptor.TraitKey.weight: weight.rawValue]])
        guard let base = NSFont(descriptor: descriptor, size: size), base.familyName == family else { return nil }
        let axes = CTFontCopyVariationAxes(base as CTFont) as? [[String: Any]] ?? []
        var variations: [NSNumber: CGFloat] = [:]
        for axis in axes {
            guard let id = axis[kCTFontVariationAxisIdentifierKey as String] as? NSNumber,
                  let minimum = axis[kCTFontVariationAxisMinimumValueKey as String] as? CGFloat,
                  let maximum = axis[kCTFontVariationAxisMaximumValueKey as String] as? CGFloat else { continue }
            let value: CGFloat
            switch id.uint32Value {
            case 0x77676874: value = openTypeWeight(weight) // wght
            case 0x6f70737a: value = size // opsz
            default: continue
            }
            variations[id] = min(maximum, max(minimum, value))
        }
        guard !variations.isEmpty else { return base }
        return NSFont(descriptor: descriptor.addingAttributes([NSFontDescriptor.AttributeName(kCTFontVariationAttribute as String): variations]), size: size) ?? base
    }

    private static func openTypeWeight(_ weight: NSFont.Weight) -> CGFloat {
        let stops: [(NSFont.Weight, CGFloat)] = [(.ultraLight, 100), (.thin, 200), (.light, 300), (.regular, 400), (.medium, 500), (.semibold, 600), (.bold, 700), (.heavy, 800), (.black, 900)]
        return stops.min(by: { abs($0.0.rawValue - weight.rawValue) < abs($1.0.rawValue - weight.rawValue) })?.1 ?? 400
    }
}
