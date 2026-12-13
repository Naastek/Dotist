import AppKit
import DotistCore

/// Soft color in the glass material, independent of selection and text colors.
enum DotistTheme {
    static func tint(_ color: DotistGroupColor, _ scheme: DotistColorScheme) -> NSColor {
        guard color != .none else { return .clear }
        let light: UInt32
        let dark: UInt32
        switch color {
        case .none: return .clear
        case .red: (light, dark) = (0xe4c3c0, 0x9a6463)
        case .orange: (light, dark) = (0xead0b4, 0xa17b57)
        case .yellow: (light, dark) = (0xe8dfb7, 0x9c925d)
        case .green: (light, dark) = (0xcbdcc6, 0x6e8a67)
        case .teal: (light, dark) = (0xc2dcd7, 0x608c83)
        case .blue: (light, dark) = (0xc8d8e8, 0x6783a1)
        case .purple: (light, dark) = (0xd7cee6, 0x87739e)
        case .pink: (light, dark) = (0xe7ccd9, 0xa0748b)
        }
        return rgb(scheme == .dark ? dark : light).withAlphaComponent(scheme == .dark ? 0.18 : 0.24)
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
