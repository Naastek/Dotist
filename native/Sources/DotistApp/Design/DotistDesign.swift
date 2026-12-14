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
        nativeFont(size, weight: weight, serif: true, language: language)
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

/// Pure AppKit flat borderless button with first-mouse activation, keyboard focus accent, and hover callback.
class DotistPlainButton: NSButton {
    var onAction: (() -> Void)?
    var onHoverChange: ((Bool) -> Void)?
    var normalColor: NSColor = DotistDesign.muted { didSet { refreshColors() } }
    var hoverColor: NSColor? { didSet { refreshColors() } }
    var focusedColor: NSColor = DotistDesign.accent { didSet { refreshColors() } }
    var hoverBackground: NSColor?
    var pressedBackground: NSColor?
    var pressedCornerRadius: CGFloat = 7
    var pressScale: CGFloat = 0.94
    private(set) var isHovered = false
    private var isPressed = false
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        title = ""
        alternateTitle = ""
        isBordered = false
        bezelStyle = .regularSquare
        focusRingType = .none
        setButtonType(.momentaryChange)
        target = self
        action = #selector(handleClick)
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

    private func updatePressedLayer() {
        let targetAlpha: CGFloat = isPressed ? 0.72 : 1.0
        let targetTransform: CATransform3D
        if isPressed && pressScale < 0.999 && bounds.width > 1 && bounds.height > 1 {
            var t = CATransform3DIdentity
            t = CATransform3DTranslate(t, bounds.midX, bounds.midY, 0)
            t = CATransform3DScale(t, pressScale, pressScale, 1)
            t = CATransform3DTranslate(t, -bounds.midX, -bounds.midY, 0)
            targetTransform = t
        } else {
            targetTransform = CATransform3DIdentity
        }
        let targetBg: CGColor
        if isPressed, let pressedBackground {
            targetBg = DotistDesign.resolve(pressedBackground, in: effectiveAppearance)
        } else if isHovered, let hoverBackground {
            targetBg = DotistDesign.resolve(hoverBackground, in: effectiveAppearance)
        } else {
            targetBg = NSColor.clear.cgColor
        }

        let applyLayer = {
            self.layer?.cornerRadius = self.pressedCornerRadius
            self.layer?.cornerCurve = .continuous
            self.layer?.backgroundColor = targetBg
            self.layer?.transform = targetTransform
        }
        if DotistMotion.shouldReduceMotion || window?.isVisible != true {
            alphaValue = targetAlpha
            DotistMotion.disableActions(applyLayer)
        } else {
            let duration: TimeInterval = isPressed ? 0.08 : 0.14
            DotistMotion.animate(duration: duration, timingFunction: DotistMotion.snappyEaseOut) {
                self.animator().alphaValue = targetAlpha
            }
            CATransaction.begin()
            CATransaction.setAnimationDuration(duration)
            CATransaction.setAnimationTimingFunction(DotistMotion.snappyEaseOut)
            applyLayer()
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
        updateSlider(animated: animated && hasPositionedIndicator)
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
            updateSlider(animated: false)
        }
        if !buttons.isEmpty { hasPositionedIndicator = true }
    }

    private func updateSlider(animated: Bool) {
        guard style == .glassSlider,
              let index = options.firstIndex(where: { $0.0 == selection }),
              buttons.indices.contains(index) else {
            DotistMotion.disableActions { sliderLayer.opacity = 0 }
            return
        }
        let targetBtn = buttons[index]
        let targetFrame = targetBtn.frame
        let isDark = DotistColorScheme.from(effectiveAppearance) == .dark
        // High-contrast elevated glass pill clearly distinguished from the recessed track in both Light and Dark mode.
        let fillColor = (isDark
            ? NSColor.white.withAlphaComponent(0.22)
            : NSColor.white.withAlphaComponent(0.96)).cgColor
        let borderColor = (isDark
            ? NSColor.white.withAlphaComponent(0.26)
            : NSColor.black.withAlphaComponent(0.07)).cgColor
        let shadowColor = NSColor.black.cgColor
        let shadowOpacity: Float = isDark ? 0.34 : 0.14
        let concentricRadius = max(0, bounds.height / 2 - trackInset)

        let apply = {
            self.sliderLayer.opacity = 1
            self.sliderLayer.backgroundColor = fillColor
            self.sliderLayer.borderColor = borderColor
            self.sliderLayer.shadowColor = shadowColor
            self.sliderLayer.shadowOpacity = shadowOpacity
            self.sliderLayer.frame = targetFrame
            self.sliderLayer.cornerRadius = min(concentricRadius, targetFrame.height / 2)
        }
        if animated && !DotistMotion.shouldReduceMotion && window?.isVisible == true {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.18)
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
        private(set) var isHovered = false
        private var trackingArea: NSTrackingArea?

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
        }

        required init?(coder: NSCoder) { nil }
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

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
