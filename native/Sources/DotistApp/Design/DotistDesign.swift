import AppKit
import Combine
import CoreText
import DotistCore
import QuartzCore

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
            return rgb(dark ? (high ? 0xb4ddc6 : 0x8dbaa2) : (high ? 0x2e5c46 : 0x3f6a56))
        case .blue:
            return rgb(dark ? (high ? 0x9bc4ff : 0x6ea8fe) : (high ? 0x1b52b8 : 0x2b63c9))
        case .purple:
            return rgb(dark ? (high ? 0xd0b8ff : 0xb392f0) : (high ? 0x5a38a3 : 0x7250ba))
        case .pink:
            return rgb(dark ? (high ? 0xffb3cf : 0xf08eb2) : (high ? 0xa33262 : 0xc24878))
        case .orange:
            return rgb(dark ? (high ? 0xffb98a : 0xef9860) : (high ? 0xa64a17 : 0xc56028))
        case .graphite:
            return rgb(dark ? (high ? 0xe0e0e6 : 0xb8b8c0) : (high ? 0x242428 : 0x3d3d43))
        }
    }

    static func accentSwatchColor(_ choice: DotistAccentColor) -> NSColor {
        NSColor(name: nil) { appearance in
            accentColor(for: choice, in: appearance)
        }
    }
    static let danger = dynamic(0xa63d2f, 0xe5826e, highLight: 0x903024, highDark: 0xf5a18f)
    static let paper = dynamic(0xf5f5f6, 0x1c1c1e)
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

    /// Resolves a dynamic NSColor under the given appearance and multiplies its alpha by `opacity`
    /// (matching SwiftUI's `Color.opacity(_:)` rather than `NSColor.withAlphaComponent(_:)` which replaces alpha).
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

    /// Names alone use the serif family; all other interface text uses sans.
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

    static func localFontAvailable(_ id: String, check: (String) -> Bool = { familyFont($0, size: 13, weight: .regular) != nil }) -> Bool {
        guard let families = localFontFamilies(id) else { return true }
        return families.contains(where: check)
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

/// Unified 3-state luminous tactile feedback specification (Scheme 5):
/// - Normal mode (on Liquid Glass): PopAgent luminous frosted-crystal hover & whole-surface bright press
///   paired with crisp hairline contour legibility in Light mode, zero press dimming (`alphaValue == 1.0`).
/// - Accessibility / Solid mode (`reduceTransparency || increasedContrast`): Antigravity-inspired
///   high-legibility tonal stepping with unmistakable Rest → Hover → Press separation.
enum DotistButtonFeedback {
    enum InteractionState: Equatable, Sendable {
        case rest
        case hover
        case press
    }

    enum SurfaceStyle: Equatable, Sendable {
        /// Standard luminous glass button chrome (toolbar icons, nav buttons, pills, action chips).
        case luminous
        /// Subtle text-only / lightweight control (gentle luminous glow on hover/press).
        case subtle
        /// No background plate (foreground tint & micro-scale only).
        case none
    }

    struct VisualSpec: Equatable {
        let fill: NSColor
        let borderColor: NSColor
        let borderWidth: CGFloat
        let topSheenColor: NSColor
        let scale: CGFloat
        let contentAlpha: CGFloat
    }

    /// Asymmetric Emil Kowalski tactile durations (instant press-in, luminous release fade).
    static let pressInDuration: TimeInterval = 0.06
    static let releaseDuration: TimeInterval = 0.18
    static let hoverDuration: TimeInterval = 0.14
    static let defaultPressScale: CGFloat = 0.97

    /// Cool slate contour pigment for Light-mode hairline legibility without heavy gray mud.
    private static let lightContourSlate = NSColor(srgbRed: 0.14, green: 0.17, blue: 0.24, alpha: 1.0)

    static func resolve(
        state: InteractionState,
        isDark: Bool,
        solid: Bool,
        style: SurfaceStyle = .luminous,
        pressScale: CGFloat = defaultPressScale
    ) -> VisualSpec {
        guard style != .none else {
            return VisualSpec(
                fill: .clear,
                borderColor: .clear,
                borderWidth: 0,
                topSheenColor: .clear,
                scale: state == .press ? pressScale : 1.0,
                contentAlpha: 1.0
            )
        }

        let intensity: CGFloat = style == .subtle ? 0.65 : 1.0

        if solid {
            // Accessibility / Solid surface fallback: high-legibility tonal stepping without transparency.
            switch state {
            case .rest:
                return VisualSpec(
                    fill: .clear,
                    borderColor: .clear,
                    borderWidth: 0,
                    topSheenColor: .clear,
                    scale: 1.0,
                    contentAlpha: 1.0
                )
            case .hover:
                let fill = isDark
                    ? NSColor.white.withAlphaComponent(0.14 * intensity)
                    : NSColor.black.withAlphaComponent(0.08 * intensity)
                let border = isDark
                    ? NSColor.white.withAlphaComponent(0.24 * intensity)
                    : NSColor.black.withAlphaComponent(0.16 * intensity)
                return VisualSpec(
                    fill: fill,
                    borderColor: border,
                    borderWidth: 0.75,
                    topSheenColor: .clear,
                    scale: 1.0,
                    contentAlpha: 1.0
                )
            case .press:
                let fill = isDark
                    ? NSColor.white.withAlphaComponent(0.24 * intensity)
                    : NSColor.black.withAlphaComponent(0.16 * intensity)
                let border = isDark
                    ? NSColor.white.withAlphaComponent(0.38 * intensity)
                    : NSColor.black.withAlphaComponent(0.28 * intensity)
                return VisualSpec(
                    fill: fill,
                    borderColor: border,
                    borderWidth: 1.0,
                    topSheenColor: .clear,
                    scale: pressScale,
                    contentAlpha: 1.0
                )
            }
        }

        // Normal Liquid Glass mode: PopAgent luminous crystal fill + crisp hairline contour + top inner sheen.
        switch state {
        case .rest:
            return VisualSpec(
                fill: .clear,
                borderColor: .clear,
                borderWidth: 0,
                topSheenColor: .clear,
                scale: 1.0,
                contentAlpha: 1.0
            )
        case .hover:
            let fill = isDark
                ? NSColor.white.withAlphaComponent(0.16 * intensity)
                : NSColor.white.withAlphaComponent(0.64 * intensity)
            let border = isDark
                ? NSColor.white.withAlphaComponent(0.22 * intensity)
                : lightContourSlate.withAlphaComponent(0.10 * intensity)
            let topSheen = isDark
                ? NSColor.white.withAlphaComponent(0.32 * intensity)
                : NSColor.white.withAlphaComponent(0.84 * intensity)
            return VisualSpec(
                fill: fill,
                borderColor: border,
                borderWidth: 0.5,
                topSheenColor: topSheen,
                scale: 1.0,
                contentAlpha: 1.0
            )
        case .press:
            let fill = isDark
                ? NSColor.white.withAlphaComponent(0.30 * intensity)
                : NSColor.white.withAlphaComponent(0.86 * intensity)
            let border = isDark
                ? NSColor.white.withAlphaComponent(0.42 * intensity)
                : lightContourSlate.withAlphaComponent(0.15 * intensity)
            let topSheen = isDark
                ? NSColor.white.withAlphaComponent(0.48 * intensity)
                : NSColor.white.withAlphaComponent(0.96 * intensity)
            return VisualSpec(
                fill: fill,
                borderColor: border,
                borderWidth: 0.75,
                topSheenColor: topSheen,
                scale: pressScale,
                contentAlpha: 1.0
            )
        }
    }

    /// Synchronized whole-surface luminous press glow for the floating compact bubble.
    static func bubblePressGlow(isDark: Bool, solid: Bool) -> VisualSpec {
        if solid {
            return VisualSpec(
                fill: isDark ? NSColor.white.withAlphaComponent(0.18) : NSColor.black.withAlphaComponent(0.10),
                borderColor: isDark ? NSColor.white.withAlphaComponent(0.34) : NSColor.black.withAlphaComponent(0.22),
                borderWidth: 1.0,
                topSheenColor: .clear,
                scale: defaultPressScale,
                contentAlpha: 1.0
            )
        }
        return VisualSpec(
            fill: isDark ? NSColor.white.withAlphaComponent(0.24) : NSColor.white.withAlphaComponent(0.52),
            borderColor: isDark ? NSColor.white.withAlphaComponent(0.38) : NSColor.white.withAlphaComponent(0.88),
            borderWidth: 0.85,
            topSheenColor: isDark ? NSColor.white.withAlphaComponent(0.40) : NSColor.white.withAlphaComponent(0.92),
            scale: defaultPressScale,
            contentAlpha: 1.0
        )
    }

    static func duration(for state: InteractionState, from previous: InteractionState) -> TimeInterval {
        if state == .press { return pressInDuration }
        if previous == .press { return releaseDuration }
        return hoverDuration
    }

    static func isSolidSurface(appearance: NSAppearance) -> Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            || DotistDesign.increasedContrast(appearance)
    }
}

/// Pure AppKit flat borderless button with first-mouse activation, keyboard focus accent,
/// unified PopAgent luminous glass feedback, crisp contour legibility, and solid accessibility fallback.
class DotistPlainButton: NSButton {
    var onAction: (() -> Void)?
    var onHoverChange: ((Bool) -> Void)?
    var normalColor: NSColor = DotistDesign.muted { didSet { refreshColors() } }
    var hoverColor: NSColor? { didSet { refreshColors() } }
    var focusedColor: NSColor = DotistDesign.accent { didSet { refreshColors() } }
    var feedbackStyle: DotistButtonFeedback.SurfaceStyle = .luminous { didSet { updatePressedLayer() } }
    var hoverBackground: NSColor? { didSet { updatePressedLayer() } }
    var pressedBackground: NSColor? { didSet { updatePressedLayer() } }
    var pressedCornerRadius: CGFloat = 7 { didSet { needsLayout = true; updatePressedLayer() } }
    var feedbackOutset: CGSize = .zero { didSet { if feedbackOutset != oldValue { needsLayout = true; updatePressedLayer() } } }
    var pressScale: CGFloat = DotistButtonFeedback.defaultPressScale
    var solidSurfaceOverride: Bool? = nil { didSet { updatePressedLayer() } }
    private(set) var isHovered = false
    private(set) var isPressed = false
    private var lastInteractionState: DotistButtonFeedback.InteractionState = .rest
    private var trackingArea: NSTrackingArea?

    private let glassShadowLayer = CALayer()
    let feedbackLayer = CALayer()
    private let glassBodyGradient = CAGradientLayer()
    let topSheenLayer = CAGradientLayer()
    private let topSheenMask = CAShapeLayer()
    private let pressRadialLayer = CAGradientLayer()
    private var lastPressOrigin = CGPoint(x: 0.5, y: 0.5)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        title = ""
        alternateTitle = ""
        isBordered = false
        bezelStyle = .regularSquare
        focusRingType = .none
        setButtonType(.momentaryChange)
        target = self
        action = #selector(handleClick)

        glassShadowLayer.zPosition = -2
        glassShadowLayer.masksToBounds = false
        glassShadowLayer.backgroundColor = NSColor.clear.cgColor
        glassShadowLayer.shadowColor = NSColor.black.cgColor
        glassShadowLayer.shadowOffset = CGSize(width: 0, height: -1)
        glassShadowLayer.shadowRadius = 4.0
        glassShadowLayer.shadowOpacity = 0
        layer?.insertSublayer(glassShadowLayer, at: 0)

        feedbackLayer.zPosition = -1
        feedbackLayer.masksToBounds = true
        feedbackLayer.cornerCurve = .continuous
        feedbackLayer.backgroundColor = NSColor.clear.cgColor
        feedbackLayer.borderColor = NSColor.clear.cgColor
        feedbackLayer.borderWidth = 0
        layer?.insertSublayer(feedbackLayer, above: glassShadowLayer)

        glassBodyGradient.startPoint = CGPoint(x: 0.5, y: 0.0)
        glassBodyGradient.endPoint = CGPoint(x: 0.5, y: 1.0)
        glassBodyGradient.locations = [0.0, 0.52, 1.0]
        glassBodyGradient.opacity = 0
        feedbackLayer.addSublayer(glassBodyGradient)

        pressRadialLayer.type = .radial
        pressRadialLayer.locations = [0.0, 0.50, 1.0]
        pressRadialLayer.startPoint = lastPressOrigin
        pressRadialLayer.endPoint = CGPoint(x: 1.4, y: 1.4)
        pressRadialLayer.opacity = 0
        feedbackLayer.addSublayer(pressRadialLayer)

        topSheenMask.fillColor = NSColor.clear.cgColor
        topSheenMask.strokeColor = NSColor.white.cgColor
        topSheenMask.lineWidth = 0.95
        topSheenLayer.startPoint = CGPoint(x: 0.25, y: 0.0)
        topSheenLayer.endPoint = CGPoint(x: 0.75, y: 1.0)
        topSheenLayer.locations = [0.0, 0.5, 1.0]
        topSheenLayer.mask = topSheenMask
        topSheenLayer.opacity = 0
        feedbackLayer.addSublayer(topSheenLayer)
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        handleClick()
        return true
    }

    @objc private func handleClick() {
        onAction?()
    }

    override func layout() {
        super.layout()
        DotistMotion.disableActions {
            let feedbackRect = bounds.insetBy(dx: -feedbackOutset.width, dy: -feedbackOutset.height)
            if feedbackOutset != .zero || glassShadowLayer.shadowOpacity > 0 {
                layer?.masksToBounds = false
            }
            let clampedRadius = feedbackRect.width > 0 && feedbackRect.height > 0
                ? min(pressedCornerRadius, min(feedbackRect.width, feedbackRect.height) * 0.5)
                : pressedCornerRadius
            let innerBounds = CGRect(origin: .zero, size: feedbackRect.size)
            glassShadowLayer.frame = feedbackRect
            if feedbackRect.width > 0.5 && feedbackRect.height > 0.5 {
                glassShadowLayer.shadowPath = DotistContinuousPath.roundedRect(
                    in: innerBounds,
                    cornerRadius: clampedRadius
                )
            } else {
                glassShadowLayer.shadowPath = nil
            }
            feedbackLayer.frame = feedbackRect
            feedbackLayer.cornerRadius = clampedRadius
            glassBodyGradient.frame = innerBounds
            pressRadialLayer.frame = innerBounds
            topSheenLayer.frame = innerBounds
            topSheenMask.frame = innerBounds
            if feedbackRect.width > 2 && feedbackRect.height > 2 {
                let insetRect = innerBounds.insetBy(dx: 0.75, dy: 0.75)
                topSheenMask.path = DotistContinuousPath.roundedRect(
                    in: insetRect,
                    cornerRadius: max(0, clampedRadius - 0.75)
                )
            } else {
                topSheenMask.path = nil
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        onHoverChange?(true)
        refreshColors()
        updatePressedLayer()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        onHoverChange?(false)
        refreshColors()
        updatePressedLayer()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        if bounds.width > 0.5 && bounds.height > 0.5 {
            let local = convert(event.locationInWindow, from: nil)
            let nx = min(1.0, max(0.0, (local.x - bounds.minX) / bounds.width))
            let ny = min(1.0, max(0.0, (local.y - bounds.minY) / bounds.height))
            lastPressOrigin = CGPoint(x: nx, y: ny)
        } else {
            lastPressOrigin = CGPoint(x: 0.5, y: 0.5)
        }
        isPressed = true
        updatePressedLayer()
        super.mouseDown(with: event)
        isPressed = false
        updatePressedLayer()
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        refreshColors()
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        refreshColors()
        return ok
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
        updatePressedLayer()
    }

    func refreshColors() {
        let isFocused = window?.firstResponder === self
        let tint: NSColor
        if isFocused {
            tint = focusedColor
        } else if isHovered, let hoverColor {
            tint = hoverColor
        } else {
            tint = normalColor
        }
        contentTintColor = tint
        needsDisplay = true
    }

    var currentInteractionState: DotistButtonFeedback.InteractionState {
        if isPressed { return .press }
        if isHovered { return .hover }
        return .rest
    }

    #if DEBUG
    func setInteractionStateForTesting(hovered: Bool, pressed: Bool) {
        isHovered = hovered
        isPressed = pressed
        refreshColors()
        updatePressedLayer()
    }
    #endif

    func updatePressedLayer() {
        let state = currentInteractionState
        let previous = lastInteractionState
        lastInteractionState = state

        let isDark = DotistColorScheme.from(effectiveAppearance) == .dark
        let solid = solidSurfaceOverride ?? DotistButtonFeedback.isSolidSurface(appearance: effectiveAppearance)
        let spec = DotistButtonFeedback.resolve(
            state: state,
            isDark: isDark,
            solid: solid,
            style: feedbackStyle,
            pressScale: pressScale
        )

        let targetTransform: CATransform3D
        if state == .press && spec.scale < 0.999 && bounds.width > 1 && bounds.height > 1 {
            var t = CATransform3DIdentity
            t = CATransform3DTranslate(t, bounds.midX, bounds.midY, 0)
            t = CATransform3DScale(t, spec.scale, spec.scale, 1)
            t = CATransform3DTranslate(t, -bounds.midX, -bounds.midY, 0)
            targetTransform = t
        } else {
            targetTransform = CATransform3DIdentity
        }

        let targetBg: CGColor
        if state == .press, let pressedBackground {
            targetBg = DotistDesign.resolve(pressedBackground, in: effectiveAppearance)
        } else if state == .hover, let hoverBackground {
            targetBg = DotistDesign.resolve(hoverBackground, in: effectiveAppearance)
        } else {
            targetBg = DotistDesign.resolve(spec.fill, in: effectiveAppearance)
        }

        let targetBorder = DotistDesign.resolve(spec.borderColor, in: effectiveAppearance)
        let sheenCG = DotistDesign.resolve(spec.topSheenColor, in: effectiveAppearance)
        let sheenAlpha = sheenCG.alpha
        let sheenColors: [CGColor] = [
            sheenCG,
            sheenCG.copy(alpha: sheenAlpha * 0.16) ?? sheenCG,
            sheenCG.copy(alpha: sheenAlpha * 0.45) ?? sheenCG
        ]
        let sheenOpacity: Float = spec.topSheenColor.alphaComponent > 0.001 ? 1.0 : 0.0
        let feedbackRect = bounds.insetBy(dx: -feedbackOutset.width, dy: -feedbackOutset.height)
        let innerBounds = CGRect(origin: .zero, size: feedbackRect.size)
        let clampedRadius = feedbackRect.width > 0 && feedbackRect.height > 0
            ? min(pressedCornerRadius, min(feedbackRect.width, feedbackRect.height) * 0.5)
            : pressedCornerRadius

        let intensity: CGFloat = feedbackStyle == .subtle ? 0.65 : 1.0
        let showGlassLens = state != .rest && !solid && feedbackStyle != .none
        let glassShadowOpacity: Float
        if showGlassLens {
            if isDark {
                glassShadowOpacity = Float((state == .press ? 0.32 : 0.24) * intensity)
            } else {
                glassShadowOpacity = Float((state == .press ? 0.13 : 0.09) * intensity)
            }
        } else {
            glassShadowOpacity = 0
        }
        let glassBodyColors: [CGColor]
        if isDark {
            if state == .press {
                glassBodyColors = [
                    NSColor.white.withAlphaComponent(0.24 * intensity).cgColor,
                    NSColor.white.withAlphaComponent(0.08 * intensity).cgColor,
                    NSColor(srgbRed: 0.80, green: 0.88, blue: 1.0, alpha: 0.14 * intensity).cgColor
                ]
            } else {
                glassBodyColors = [
                    NSColor.white.withAlphaComponent(0.14 * intensity).cgColor,
                    NSColor.white.withAlphaComponent(0.03 * intensity).cgColor,
                    NSColor(srgbRed: 0.76, green: 0.85, blue: 1.0, alpha: 0.08 * intensity).cgColor
                ]
            }
        } else {
            if state == .press {
                glassBodyColors = [
                    NSColor.white.withAlphaComponent(0.66 * intensity).cgColor,
                    NSColor(srgbRed: 0.96, green: 0.98, blue: 1.0, alpha: 0.24 * intensity).cgColor,
                    NSColor(srgbRed: 0.84, green: 0.89, blue: 0.96, alpha: 0.38 * intensity).cgColor
                ]
            } else {
                glassBodyColors = [
                    NSColor.white.withAlphaComponent(0.50 * intensity).cgColor,
                    NSColor(srgbRed: 0.95, green: 0.97, blue: 1.0, alpha: 0.14 * intensity).cgColor,
                    NSColor(srgbRed: 0.82, green: 0.87, blue: 0.95, alpha: 0.34 * intensity).cgColor
                ]
            }
        }

        let showRadialBloom = state == .press && !solid && feedbackStyle != .none
        let radialCenterAlpha: CGFloat = (isDark ? 0.36 : 0.52) * intensity
        let radialMidAlpha: CGFloat = radialCenterAlpha * 0.45
        let radialColors: [CGColor] = [
            NSColor.white.withAlphaComponent(radialCenterAlpha).cgColor,
            NSColor.white.withAlphaComponent(radialMidAlpha).cgColor,
            NSColor.white.withAlphaComponent(0.0).cgColor
        ]
        let maxDx = max(lastPressOrigin.x, 1.0 - lastPressOrigin.x)
        let maxDy = max(lastPressOrigin.y, 1.0 - lastPressOrigin.y)
        let radialEnd = CGPoint(
            x: lastPressOrigin.x + max(0.85, maxDx * 1.35),
            y: lastPressOrigin.y + max(0.95, maxDy * 1.45)
        )
        let radialSeedEnd = CGPoint(
            x: lastPressOrigin.x + max(0.85, maxDx * 1.35) * 0.32,
            y: lastPressOrigin.y + max(0.95, maxDy * 1.45) * 0.32
        )

        let applyLayer = {
            if self.feedbackOutset != .zero || showGlassLens {
                self.layer?.masksToBounds = false
            }
            self.layer?.cornerRadius = clampedRadius
            self.layer?.cornerCurve = .continuous
            self.glassShadowLayer.frame = feedbackRect
            if feedbackRect.width > 0.5 && feedbackRect.height > 0.5 {
                self.glassShadowLayer.shadowPath = DotistContinuousPath.roundedRect(
                    in: innerBounds,
                    cornerRadius: clampedRadius
                )
            } else {
                self.glassShadowLayer.shadowPath = nil
            }
            self.glassShadowLayer.shadowOpacity = glassShadowOpacity
            self.feedbackLayer.frame = feedbackRect
            self.feedbackLayer.cornerRadius = clampedRadius
            self.feedbackLayer.backgroundColor = targetBg
            self.feedbackLayer.borderColor = targetBorder
            self.feedbackLayer.borderWidth = spec.borderWidth
            self.glassBodyGradient.frame = innerBounds
            self.glassBodyGradient.colors = glassBodyColors
            self.glassBodyGradient.opacity = showGlassLens ? 1.0 : 0.0
            self.pressRadialLayer.frame = innerBounds
            self.pressRadialLayer.colors = radialColors
            self.pressRadialLayer.startPoint = self.lastPressOrigin
            self.pressRadialLayer.endPoint = radialEnd
            self.pressRadialLayer.opacity = showRadialBloom ? 1.0 : 0.0
            self.topSheenLayer.frame = innerBounds
            self.topSheenMask.frame = innerBounds
            if feedbackRect.width > 2 && feedbackRect.height > 2 {
                let insetRect = innerBounds.insetBy(dx: 0.75, dy: 0.75)
                self.topSheenMask.path = DotistContinuousPath.roundedRect(
                    in: insetRect,
                    cornerRadius: max(0, clampedRadius - 0.75)
                )
            } else {
                self.topSheenMask.path = nil
            }
            self.topSheenLayer.colors = sheenColors
            self.topSheenLayer.opacity = sheenOpacity
            self.layer?.transform = targetTransform
        }
        if DotistMotion.shouldReduceMotion || window?.isVisible != true {
            DotistMotion.disableActions(applyLayer)
        } else {
            let duration = DotistButtonFeedback.duration(for: state, from: previous)
            CATransaction.begin()
            CATransaction.setAnimationDuration(duration)
            CATransaction.setAnimationTimingFunction(DotistMotion.snappyEaseOut)
            applyLayer()
            if showRadialBloom && previous != .press {
                let expand = CABasicAnimation(keyPath: "endPoint")
                expand.fromValue = NSValue(point: radialSeedEnd)
                expand.toValue = NSValue(point: radialEnd)
                expand.duration = 0.12
                expand.timingFunction = DotistMotion.snappyEaseOut
                self.pressRadialLayer.add(expand, forKey: "pressRadialExpand")
            }
            CATransaction.commit()
        }
    }
}

/// Pure AppKit horizontal segmented / typographic tab switcher.
/// - `.glassSlider`: Concentric Liquid Glass pill slider for primary view switchers (e.g. 日历 / 看板 / 甘特).
/// - `.typographic`: Clean weight & contrast hierarchy for secondary scale/sort switchers (no underlines).
@MainActor
final class DotistTabBarView: FlippedView {
    enum Style {
        case glassSlider
        case typographic
    }

    var options: [(String, String)] = [] { didSet { rebuild() } }
    var selection: String = "" { didSet { if selection != oldValue { updateSelectionState(animated: true) } } }
    var language: String = "en" { didSet { if language != oldValue { updateSelectionState(animated: false) } } }
    var style: Style = .glassSlider { didSet { if style != oldValue { updateSelectionState(animated: false) } } }
    var onSelect: ((String) -> Void)?

    private var buttons: [DotistTabButton] = []
    private let trackLayer = CALayer()
    private let sliderLayer = CALayer()
    private var hasPositionedIndicator = false
    private var pressedOptionID: String?
    private var typographyObserver: AnyCancellable?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(false)
        trackLayer.cornerCurve = .continuous
        layer?.addSublayer(trackLayer)
        sliderLayer.cornerCurve = .continuous
        sliderLayer.borderWidth = 0.5
        sliderLayer.shadowOffset = CGSize(width: 0, height: -1)
        sliderLayer.shadowRadius = 3.5
        layer?.addSublayer(sliderLayer)
        typographyObserver = DotistTypography.shared.$preferences.dropFirst().sink { [weak self] _ in
            self?.updateSelectionState(animated: false)
        }
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSelectionState(animated: false)
    }

    private func rebuild() {
        buttons.forEach { $0.removeFromSuperview() }
        buttons.removeAll()
        hasPositionedIndicator = false
        for (index, option) in options.enumerated() {
            let button = DotistTabButton(id: option.0, title: option.1)
            button.tag = index
            button.onSelect = { [weak self] id in
                guard let self else { return }
                self.selection = id
                self.onSelect?(id)
            }
            button.onMove = { [weak self] delta in
                self?.moveSelection(by: delta)
            }
            button.onHoverChanged = { [weak self] in
                self?.updateSelectionState(animated: false)
            }
            button.onPressChanged = { [weak self] id, pressed in
                guard let self else { return }
                self.pressedOptionID = pressed ? id : (self.pressedOptionID == id ? nil : self.pressedOptionID)
                self.updateButtonFeedbackChrome()
                self.updateSlider(animated: true, pressTransition: true)
            }
            addSubview(button)
            buttons.append(button)
        }
        updateSelectionState(animated: false)
        needsLayout = true
        invalidateIntrinsicContentSize()
    }

    private func moveSelection(by delta: Int) {
        guard let index = options.firstIndex(where: { $0.0 == selection }) else { return }
        let next = index + delta
        guard options.indices.contains(next) else { return }
        selection = options[next].0
        onSelect?(selection)
        window?.makeFirstResponder(buttons[next])
    }

    /// Strict concentric pill geometry when style == .glassSlider:
    /// outer pill height = 34 (R = 17), uniform inset P = 3 -> inner slider height = 28 (R = 14 = 17 - 3).
    private var trackInset: CGFloat { style == .glassSlider ? 3 : 0 }
    private var itemPaddingX: CGFloat { style == .glassSlider ? 14 : 2 }
    private var itemSpacing: CGFloat { style == .glassSlider ? 2 : 14 }
    private var itemFontSize: CGFloat { style == .glassSlider ? 13.5 : 12.5 }

    private var isUpdatingSelection = false

    private func updateSelectionState(animated: Bool = false) {
        for (index, button) in buttons.enumerated() where options.indices.contains(index) {
            let (id, title) = options[index]
            let isSelected = id == selection
            let weight: NSFont.Weight = isSelected ? .semibold : .regular
            let font = DotistDesign.textFont(itemFontSize, weight: weight, language: language)
            let isFocused = window?.firstResponder === button
            let color: NSColor
            if isFocused {
                color = DotistDesign.accent
            } else if isSelected {
                color = DotistDesign.ink
            } else if button.isHovered {
                color = style == .glassSlider ? DotistDesign.ink : DotistDesign.muted
            } else {
                color = style == .glassSlider ? DotistDesign.muted : DotistDesign.faint
            }
            button.attributedTitle = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: color])
            button.setAccessibilitySelected(isSelected)
            button.sizeToFit()
        }
        needsLayout = true
        invalidateIntrinsicContentSize()
        isUpdatingSelection = true
        layout()
        isUpdatingSelection = false
        updateButtonFeedbackChrome()
        updateSlider(animated: animated && hasPositionedIndicator)
    }

    private func updateButtonFeedbackChrome() {
        let isDark = DotistColorScheme.from(effectiveAppearance) == .dark
        let solid = DotistButtonFeedback.isSolidSurface(appearance: effectiveAppearance)
        let concentricRadius = max(0, bounds.height / 2 - trackInset)
        for button in buttons {
            let isSelected = button.optionID == selection
            let showUnselectedChrome = style == .glassSlider && !isSelected
            let state: DotistButtonFeedback.InteractionState
            if showUnselectedChrome && button.isPressed {
                state = .press
            } else if showUnselectedChrome && button.isHovered {
                state = .hover
            } else {
                state = .rest
            }
            let spec = DotistButtonFeedback.resolve(
                state: state,
                isDark: isDark,
                solid: solid,
                style: .subtle
            )
            button.applyFeedback(
                spec: spec,
                cornerRadius: min(concentricRadius, button.bounds.height / 2),
                appearance: effectiveAppearance,
                animated: window?.isVisible == true && !DotistMotion.shouldReduceMotion
            )
        }
    }

    override func layout() {
        super.layout()
        let inset = trackInset
        let h: CGFloat = max(24, bounds.height - inset * 2)
        var x: CGFloat = inset
        for button in buttons {
            let w = ceil(button.intrinsicContentSize.width) + itemPaddingX * 2
            button.frame = CGRect(x: x, y: inset, width: w, height: h)
            x += w + itemSpacing
        }
        DotistMotion.disableActions {
            if style == .glassSlider {
                let isDark = DotistColorScheme.from(effectiveAppearance) == .dark
                trackLayer.isHidden = false
                trackLayer.frame = bounds
                trackLayer.cornerRadius = bounds.height / 2
                trackLayer.backgroundColor = (isDark
                    ? NSColor.black.withAlphaComponent(0.24)
                    : NSColor.black.withAlphaComponent(0.055)).cgColor
            } else {
                trackLayer.isHidden = true
            }
        }
        if !isUpdatingSelection {
            updateButtonFeedbackChrome()
            updateSlider(animated: false)
        }
        if !buttons.isEmpty { hasPositionedIndicator = true }
    }

    private func updateSlider(animated: Bool, pressTransition: Bool = false) {
        guard style == .glassSlider,
              let index = options.firstIndex(where: { $0.0 == selection }),
              buttons.indices.contains(index) else {
            DotistMotion.disableActions { sliderLayer.opacity = 0 }
            return
        }
        let targetBtn = buttons[index]
        let targetFrame = targetBtn.frame
        let isDark = DotistColorScheme.from(effectiveAppearance) == .dark
        let solid = DotistButtonFeedback.isSolidSurface(appearance: effectiveAppearance)
        let isSliderPressed = pressedOptionID == selection

        // High-contrast elevated glass pill with PopAgent whole-surface luminous press illumination
        // (and high-legibility tonal step in solid accessibility mode).
        let fillColor: CGColor
        let borderColor: CGColor
        let borderWidth: CGFloat
        if isSliderPressed {
            if solid {
                fillColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.32)
                    : NSColor.black.withAlphaComponent(0.14)).cgColor
                borderColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.45)
                    : NSColor.black.withAlphaComponent(0.26)).cgColor
                borderWidth = 1.0
            } else {
                fillColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.34)
                    : NSColor.white.withAlphaComponent(1.0)).cgColor
                borderColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.46)
                    : NSColor.white.withAlphaComponent(0.96)).cgColor
                borderWidth = 0.75
            }
        } else {
            fillColor = (isDark
                ? NSColor.white.withAlphaComponent(0.22)
                : NSColor.white.withAlphaComponent(0.96)).cgColor
            borderColor = (isDark
                ? NSColor.white.withAlphaComponent(0.26)
                : NSColor.black.withAlphaComponent(0.07)).cgColor
            borderWidth = 0.5
        }
        let shadowColor = NSColor.black.cgColor
        let shadowOpacity: Float = isDark ? (isSliderPressed ? 0.42 : 0.34) : (isSliderPressed ? 0.18 : 0.14)
        let concentricRadius = max(0, bounds.height / 2 - trackInset)
        let targetTransform = isSliderPressed
            ? CATransform3DMakeScale(DotistButtonFeedback.defaultPressScale, DotistButtonFeedback.defaultPressScale, 1)
            : CATransform3DIdentity

        let apply = {
            self.sliderLayer.opacity = 1
            self.sliderLayer.backgroundColor = fillColor
            self.sliderLayer.borderColor = borderColor
            self.sliderLayer.borderWidth = borderWidth
            self.sliderLayer.shadowColor = shadowColor
            self.sliderLayer.shadowOpacity = shadowOpacity
            self.sliderLayer.transform = CATransform3DIdentity
            self.sliderLayer.frame = targetFrame
            self.sliderLayer.cornerRadius = min(concentricRadius, targetFrame.height / 2)
            self.sliderLayer.transform = targetTransform
        }
        if animated && !DotistMotion.shouldReduceMotion && window?.isVisible == true {
            let duration: TimeInterval
            if pressTransition {
                duration = isSliderPressed ? DotistButtonFeedback.pressInDuration : DotistButtonFeedback.releaseDuration
            } else {
                duration = 0.18
            }
            CATransaction.begin()
            CATransaction.setAnimationDuration(duration)
            CATransaction.setAnimationTimingFunction(DotistMotion.snappyEaseOut)
            apply()
            CATransaction.commit()
        } else {
            DotistMotion.disableActions(apply)
        }
    }

    override var intrinsicContentSize: NSSize {
        let total = buttons.reduce(CGFloat(0)) { $0 + ceil($1.intrinsicContentSize.width) + itemPaddingX * 2 }
            + CGFloat(max(0, buttons.count - 1)) * itemSpacing
            + trackInset * 2
        return NSSize(width: total, height: style == .glassSlider ? 34 : 28)
    }

    private final class DotistTabButton: NSButton {
        let optionID: String
        var onSelect: ((String) -> Void)?
        var onMove: ((Int) -> Void)?
        var onHoverChanged: (() -> Void)?
        var onPressChanged: ((String, Bool) -> Void)?
        private(set) var isHovered = false
        private(set) var isPressed = false
        private var trackingArea: NSTrackingArea?
        private let feedbackLayer = CALayer()

        init(id: String, title: String) {
            self.optionID = id
            super.init(frame: .zero)
            wantsLayer = true
            self.title = title
            isBordered = false
            focusRingType = .none
            setButtonType(.momentaryChange)
            target = self
            action = #selector(clicked)

            feedbackLayer.cornerCurve = .continuous
            feedbackLayer.backgroundColor = NSColor.clear.cgColor
            feedbackLayer.borderColor = NSColor.clear.cgColor
            layer?.insertSublayer(feedbackLayer, at: 0)
        }

        required init?(coder: NSCoder) { nil }
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func layout() {
            super.layout()
            DotistMotion.disableActions {
                feedbackLayer.frame = bounds
            }
        }

        func applyFeedback(spec: DotistButtonFeedback.VisualSpec, cornerRadius: CGFloat, appearance: NSAppearance, animated: Bool) {
            let fill = DotistDesign.resolve(spec.fill, in: appearance)
            let border = DotistDesign.resolve(spec.borderColor, in: appearance)
            let apply = {
                self.feedbackLayer.frame = self.bounds
                self.feedbackLayer.cornerRadius = cornerRadius
                self.feedbackLayer.backgroundColor = fill
                self.feedbackLayer.borderColor = border
                self.feedbackLayer.borderWidth = spec.borderWidth
            }
            if animated {
                CATransaction.begin()
                CATransaction.setAnimationDuration(isPressed ? DotistButtonFeedback.pressInDuration : DotistButtonFeedback.releaseDuration)
                CATransaction.setAnimationTimingFunction(DotistMotion.snappyEaseOut)
                apply()
                CATransaction.commit()
            } else {
                DotistMotion.disableActions(apply)
            }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            isHovered = true
            onHoverChanged?()
        }

        override func mouseExited(with event: NSEvent) {
            isHovered = false
            onHoverChanged?()
        }

        override func mouseDown(with event: NSEvent) {
            isPressed = true
            onPressChanged?(optionID, true)
            super.mouseDown(with: event)
            isPressed = false
            onPressChanged?(optionID, false)
        }

        @objc private func clicked() {
            window?.makeFirstResponder(self)
            onSelect?(optionID)
        }

        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 123: onMove?(-1)
            case 124: onMove?(1)
            case 36, 49: onSelect?(optionID)
            default: super.keyDown(with: event)
            }
        }
    }
}
