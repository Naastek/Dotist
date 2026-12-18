import AppKit
import DotistCore

/// Curated Pantone & editorial mineral-glass Display P3 pigments tuned for macOS 26/27 `NSGlassEffectView.tintColor`.
/// Pairs complex architectural undertones (Living Coral, Peach Fuzz, Cream Gold, Celadon, Aqua Glass,
/// Cerulean/Serenity, Very Peri, Rose Quartz) with clean optical luminance across HDR XDR and SDR displays.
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
        case .red: (light, dark) = (0xf27b70, 0xec6f66)      // Pantone 16-1546 Living Coral
        case .orange: (light, dark) = (0xf7a876, 0xee9963)   // Pantone 13-1023 Peach Fuzz / Apricot Nectar
        case .yellow: (light, dark) = (0xf0d278, 0xe3c15e)   // Pantone 12-0736 Cream Gold / Champagne
        case .green: (light, dark) = (0x68cfa0, 0x59c292)    // Pantone 14-6316 Celadon / Fresh Jade
        case .teal: (light, dark) = (0x55c9c8, 0x4bbdbb)     // Pantone 14-4811 Aqua Glass / Glacier
        case .blue: (light, dark) = (0x6faeeb, 0x63a2e5)     // Pantone 15-4020 Cerulean / Serenity
        case .purple: (light, dark) = (0x9e8cf2, 0x9380ec)   // Pantone 17-3938 Very Peri / Lavender Mist
        case .pink: (light, dark) = (0xf294b2, 0xe882a4)     // Pantone 13-1520 Rose Quartz / Peony
        }
        let h = min(1, max(0, profile.headroom))
        let sdrBlend = 1 - h
        let base = p3(scheme == .dark ? dark : light)
        let alpha: CGFloat
        if scheme == .dark {
            // HDR Mini-LED glows like backlit Venetian glass; SDR IPS lifts chroma + brightness to cut backlight wash.
            let hdrA: CGFloat = largeSurface ? 0.22 : 0.27
            let sdrA: CGFloat = largeSurface ? 0.28 : 0.32
            alpha = sdrA + (hdrA - sdrA) * h
            let lifted = sdrBlend > 0.01 ? mix(base, with: .white, by: 0.08 * sdrBlend) : base
            return lifted.withAlphaComponent(alpha)
        } else {
            // Light HDR stays airy and luminous; Light SDR preserves sculptural Pantone hue without chalkiness.
            let hdrA: CGFloat = largeSurface ? 0.19 : 0.24
            let sdrA: CGFloat = largeSurface ? 0.25 : 0.29
            alpha = sdrA + (hdrA - sdrA) * h
            let lifted = sdrBlend > 0.01 ? mix(base, with: .white, by: 0.06 * sdrBlend) : base
            return lifted.withAlphaComponent(alpha)
        }
    }

    static func tint(_ color: DotistGroupColor, scheme: DotistColorScheme) -> NSColor {
        tint(color, scheme)
    }

    /// Sunlit high-luminance interior crystal glow layered smoothly inside `FloatingSurface`
    /// so tinted panels gain airy radiance (rather than darkening) across HDR and SDR displays.
    static func interiorGlow(
        _ color: DotistGroupColor,
        _ scheme: DotistColorScheme,
        profile: DisplayOpticsProfile
    ) -> NSColor {
        guard color != .none else { return .clear }
        let h = min(1, max(0, profile.headroom))
        let sdrBlend = 1 - h
        let base = swatch(color, scheme: scheme)
        if scheme == .dark {
            return mix(base, with: .white, by: 0.18 + 0.08 * sdrBlend)
        }
        return mix(base, with: .white, by: 0.34 + 0.08 * sdrBlend)
    }

    /// Refined Pantone Display P3 swatch pigments for dots, chips, and swatches (adapts to Light & Dark appearance).
    static func swatch(_ color: DotistGroupColor) -> NSColor {
        guard color != .none else { return .clear }
        return NSColor(name: nil) { appearance in
            let scheme = DotistColorScheme.from(appearance)
            return swatch(color, scheme: scheme)
        }
    }

    static func swatch(_ color: DotistGroupColor, scheme: DotistColorScheme) -> NSColor {
        let value: UInt32
        switch color {
        case .none: return .clear
        case .red: value = scheme == .dark ? 0xf4786e : 0xe36258
        case .orange: value = scheme == .dark ? 0xf7a46e : 0xec8f55
        case .yellow: value = scheme == .dark ? 0xeeca62 : 0xdfb645
        case .green: value = scheme == .dark ? 0x64d4a2 : 0x46b583
        case .teal: value = scheme == .dark ? 0x58cfce : 0x36b2b3
        case .blue: value = scheme == .dark ? 0x72b2f2 : 0x4e92de
        case .purple: value = scheme == .dark ? 0xa696f7 : 0x836ee3
        case .pink: value = scheme == .dark ? 0xf595b5 : 0xe27498
        }
        return p3(value)
    }

    /// Mix two NSColors in Display P3 space so wide-gamut pigments preserve crystal brilliance.
    static func mix(_ base: NSColor, with overlay: NSColor, by fraction: CGFloat) -> NSColor {
        let f = min(1, max(0, fraction))
        let a = base.usingColorSpace(.displayP3) ?? base.usingColorSpace(.sRGB) ?? base
        let b = overlay.usingColorSpace(.displayP3) ?? overlay.usingColorSpace(.sRGB) ?? overlay
        return NSColor(
            displayP3Red: a.redComponent + (b.redComponent - a.redComponent) * f,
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
}
