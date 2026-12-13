import AppKit
import DotistCore

/// Luminous chromatic pigments tuned for native macOS 26/27 `NSGlassEffectView.tintColor`.
/// High-clarity chromatic values refract cleanly through Apple's Liquid Glass shader without turning muddy/gray.
enum DotistTheme {
    static func tint(_ color: DotistGroupColor, _ scheme: DotistColorScheme) -> NSColor {
        guard color != .none else { return .clear }
        let light: UInt32
        let dark: UInt32
        switch color {
        case .none: return .clear
        case .red: (light, dark) = (0xeb6b68, 0xd45b59)
        case .orange: (light, dark) = (0xf09b46, 0xd98636)
        case .yellow: (light, dark) = (0xe5b83b, 0xc99e2c)
        case .green: (light, dark) = (0x46be73, 0x3ca362)
        case .teal: (light, dark) = (0x2eb5a8, 0x289d92)
        case .blue: (light, dark) = (0x4496f2, 0x3b82d6)
        case .purple: (light, dark) = (0x966ceb, 0x845cd6)
        case .pink: (light, dark) = (0xea6aa6, 0xd15892)
        }
        return rgb(scheme == .dark ? dark : light).withAlphaComponent(scheme == .dark ? 0.24 : 0.22)
    }

    static func tint(_ color: DotistGroupColor, scheme: DotistColorScheme) -> NSColor {
        tint(color, scheme)
    }

    static func swatch(_ color: DotistGroupColor) -> NSColor {
        let value: UInt32
        switch color {
        case .none: return .clear
        case .red: value = 0xc86b68
        case .orange: value = 0xd69355
        case .yellow: value = 0xc9b75d
        case .green: value = 0x81a570
        case .teal: value = 0x64a498
        case .blue: value = 0x729bc1
        case .purple: value = 0xa18abc
        case .pink: value = 0xc585a4
        }
        return rgb(value)
    }

    /// Mix two NSColors in sRGB / device RGB space under the current drawing appearance.
    static func mix(_ base: NSColor, with overlay: NSColor, by fraction: CGFloat) -> NSColor {
        let f = min(1, max(0, fraction))
        let a = base.usingColorSpace(.sRGB) ?? base
        let b = overlay.usingColorSpace(.sRGB) ?? overlay
        return NSColor(
            srgbRed: a.redComponent + (b.redComponent - a.redComponent) * f,
            green: a.greenComponent + (b.greenComponent - a.greenComponent) * f,
            blue: a.blueComponent + (b.blueComponent - a.blueComponent) * f,
            alpha: a.alphaComponent + (b.alphaComponent - a.alphaComponent) * f
        )
    }

    private static func rgb(_ value: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((value >> 16) & 0xff) / 255,
            green: CGFloat((value >> 8) & 0xff) / 255,
            blue: CGFloat(value & 0xff) / 255,
            alpha: 1
        )
    }
}
