import AppKit

/// Unified 3-state luminous tactile feedback specification:
/// - Normal mode (on Liquid Glass): luminous frosted-crystal hover & whole-surface bright press
///   paired with crisp hairline contour legibility in Light mode, zero press dimming (`alphaValue == 1.0`).
/// - Accessibility / Solid mode (`reduceTransparency || increasedContrast`):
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

    /// Asymmetric tactile durations (instant press-in, luminous release fade).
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
            switch state {
            case .rest:
                return VisualSpec(fill: .clear, borderColor: .clear, borderWidth: 0, topSheenColor: .clear, scale: 1.0, contentAlpha: 1.0)
            case .hover:
                let fill = isDark ? NSColor.white.withAlphaComponent(0.14 * intensity) : NSColor.black.withAlphaComponent(0.08 * intensity)
                let border = isDark ? NSColor.white.withAlphaComponent(0.24 * intensity) : NSColor.black.withAlphaComponent(0.16 * intensity)
                return VisualSpec(fill: fill, borderColor: border, borderWidth: 0.75, topSheenColor: .clear, scale: 1.0, contentAlpha: 1.0)
            case .press:
                let fill = isDark ? NSColor.white.withAlphaComponent(0.24 * intensity) : NSColor.black.withAlphaComponent(0.16 * intensity)
                let border = isDark ? NSColor.white.withAlphaComponent(0.38 * intensity) : NSColor.black.withAlphaComponent(0.28 * intensity)
                return VisualSpec(fill: fill, borderColor: border, borderWidth: 1.0, topSheenColor: .clear, scale: pressScale, contentAlpha: 1.0)
            }
        }

        switch state {
        case .rest:
            return VisualSpec(fill: .clear, borderColor: .clear, borderWidth: 0, topSheenColor: .clear, scale: 1.0, contentAlpha: 1.0)
        case .hover:
            let fill = isDark ? NSColor.white.withAlphaComponent(0.22 * intensity) : NSColor.white.withAlphaComponent(0.48 * intensity)
            let border = isDark ? NSColor.white.withAlphaComponent(0.28 * intensity) : lightContourSlate.withAlphaComponent(0.08 * intensity)
            let topSheen = isDark ? NSColor.white.withAlphaComponent(0.44 * intensity) : NSColor.white.withAlphaComponent(0.94 * intensity)
            return VisualSpec(fill: fill, borderColor: border, borderWidth: 0.5, topSheenColor: topSheen, scale: 1.0, contentAlpha: 1.0)
        case .press:
            let fill = isDark ? NSColor.white.withAlphaComponent(0.38 * intensity) : NSColor.white.withAlphaComponent(0.74 * intensity)
            let border = isDark ? NSColor.white.withAlphaComponent(0.50 * intensity) : lightContourSlate.withAlphaComponent(0.13 * intensity)
            let topSheen = isDark ? NSColor.white.withAlphaComponent(0.64 * intensity) : NSColor.white.withAlphaComponent(1.0 * intensity)
            return VisualSpec(fill: fill, borderColor: border, borderWidth: 0.75, topSheenColor: topSheen, scale: pressScale, contentAlpha: 1.0)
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
        DotistDesign.usesSolidSurface(for: appearance)
    }
}
