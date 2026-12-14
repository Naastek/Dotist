import AppKit
import DotistCore

/// Luminous Display P3 chromatic pigments tuned for native macOS 26/27 `NSGlassEffectView.tintColor`.
/// Adapts density smoothly across HDR XDR and SDR IPS displays so large panels stay luminous
/// without blinding on XDR while preserving crisp chromatic identity on SDR.
enum DotistTheme {
    static func tint(_ color: DotistGroupColor, _ scheme: DotistColorScheme) -> NSColor {
        tint(color, scheme, profile: .standardHDR, largeSurface: false)
    }

    static func tint(
        _ color: DotistGroupColor,
        _ scheme: DotistColorScheme,
        profile: DisplayOpticsProfile,
        largeSurface: Bool = false
    ) -> NSColor {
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
        let h = min(1, max(0, profile.headroom))
        let alpha: CGFloat
        if scheme == .dark {
            // SDR IPS benefits from slightly firmer chroma to counter backlight wash; HDR Mini-LED stays crystalline.
            let hdrA: CGFloat = largeSurface ? 0.19 : 0.24
            let sdrA: CGFloat = largeSurface ? 0.25 : 0.28
            alpha = sdrA + (hdrA - sdrA) * h
        } else {
            // Large Light panels on bright HDR XDR stay airy; SDR gains subtle density so tints resist white clip.
            let hdrA: CGFloat = largeSurface ? 0.18 : 0.22
            let sdrA: CGFloat = largeSurface ? 0.25 : 0.27
            alpha = sdrA + (hdrA - sdrA) * h
        }
        return p3(scheme == .dark ? dark : light).withAlphaComponent(alpha)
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

    private static func p3(_ value: UInt32) -> NSColor {
        NSColor(
            displayP3Red: CGFloat((value >> 16) & 0xff) / 255,
            green: CGFloat((value >> 8) & 0xff) / 255,
            blue: CGFloat(value & 0xff) / 255,
            alpha: 1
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
