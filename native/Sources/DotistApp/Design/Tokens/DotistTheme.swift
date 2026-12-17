import AppKit
import DotistCore

/// Luminous Display P3 chromatic pigments tuned for native macOS 26/27 `NSGlassEffectView.tintColor`.
/// Adapts luminance and chroma density continuously across HDR XDR and SDR IPS displays so panels stay
/// bright, airy, and jewel-like on XDR without clipping while preserving vivid, luminous color on SDR.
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
        case .red: (light, dark) = (0xff787d, 0xff7076)
        case .orange: (light, dark) = (0xffad52, 0xffa64a)
        case .yellow: (light, dark) = (0xffd54f, 0xffcf45)
        case .green: (light, dark) = (0x4ee38b, 0x45db84)
        case .teal: (light, dark) = (0x38e0d2, 0x35d9cb)
        case .blue: (light, dark) = (0x5cb3ff, 0x57adff)
        case .purple: (light, dark) = (0xb287ff, 0xab7eff)
        case .pink: (light, dark) = (0xff7ec0, 0xff75ba)
        }
        let h = min(1, max(0, profile.headroom))
        let sdrBlend = 1 - h
        let base = p3(scheme == .dark ? dark : light)
        let alpha: CGFloat
        if scheme == .dark {
            // HDR Mini-LED glows like backlit crystal; SDR IPS lifts chroma + brightness to cut backlight wash.
            let hdrA: CGFloat = largeSurface ? 0.21 : 0.26
            let sdrA: CGFloat = largeSurface ? 0.27 : 0.31
            alpha = sdrA + (hdrA - sdrA) * h
            let lifted = sdrBlend > 0.01 ? mix(base, with: .white, by: 0.08 * sdrBlend) : base
            return lifted.withAlphaComponent(alpha)
        } else {
            // Light HDR stays airy and sunlit; Light SDR adds subtle chroma density + brightness lift without graying.
            let hdrA: CGFloat = largeSurface ? 0.17 : 0.22
            let sdrA: CGFloat = largeSurface ? 0.23 : 0.27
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
        return mix(base, with: .white, by: 0.36 + 0.08 * sdrBlend)
    }

    /// Clear, luminous Display P3 swatch pigments for dots, chips, and swatches (adapts to Light & Dark appearance).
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
        case .red: value = scheme == .dark ? 0xff757b : 0xf56268
        case .orange: value = scheme == .dark ? 0xffab4d : 0xfa9a38
        case .yellow: value = scheme == .dark ? 0xffd54a : 0xf2bf2c
        case .green: value = scheme == .dark ? 0x4ee38d : 0x38cf78
        case .teal: value = scheme == .dark ? 0x3ce3d5 : 0x22ccb9
        case .blue: value = scheme == .dark ? 0x61b6ff : 0x429eff
        case .purple: value = scheme == .dark ? 0xb58aff : 0x9b6eff
        case .pink: value = scheme == .dark ? 0xff80c2 : 0xf76ab2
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
