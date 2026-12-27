import AppKit
import DotistCore
import QuartzCore

/// Shared material strengths preserving optical glass, tint density, and accessibility fallback.
enum GlassTintMaterial {
    static let accessibilityTint = 0.08
    static let compactTintScale = 0.72
    static let expandedLightTint = 0.075
    static let expandedDarkTint = 0.085
}

/// Pure AppKit native optical surface for small floating controls, lifted drag blocks, and popovers.
/// Relies on macOS 26/27 `NSGlassEffectView` (`effectIsInteractive` + chromatic `tintColor`) with zero fake gradient overlays.
final class TransientGlassView: NSView {
    var cornerRadius: CGFloat = 12 { didSet { if cornerRadius != oldValue { needsLayout = true; updateAppearance() } } }
    var groupColor: DotistGroupColor = .none { didSet { if groupColor != oldValue { updateAppearance() } } }
    var interactive: Bool = false { didSet { if interactive != oldValue { updateAppearance() } } }
    var compact: Bool = false { didSet { if compact != oldValue { updateAppearance() } } }
    var clearStyle: Bool = false { didSet { if clearStyle != oldValue { updateAppearance() } } }
    var showsSpecularRim: Bool = false { didSet { if showsSpecularRim != oldValue { updateAppearance() } } }
    /// Set true for glass pills embedded inside an already-glass panel (e.g. filter strip, composer dock)
    /// so SDR/Light surfaces maintain a continuous 360° contour instead of blown-out top/bottom specular arcs.
    var nestedInGlass: Bool = false { didSet { if nestedInGlass != oldValue { updateAppearance() } } }
    /// Set true for text input wells inside a glass panel (bottom composer, group add field) so the control
    /// renders as a physical recessed optical well (sunken fill + top inner shadow + bottom catch-light lip)
    /// rather than a convex raised button lens.
    var recessedWell: Bool = false { didSet { if recessedWell != oldValue { updateAppearance() } } }
    var activeGlow: Bool = false { didSet { if activeGlow != oldValue { updateAppearance() } } }
    var solidOverride: Bool? = nil { didSet { if solidOverride != oldValue { updateAppearance() } } }
    var schemeOverride: DotistColorScheme? = nil { didSet { if schemeOverride != oldValue { updateAppearance() } } }
    /// Content view embedded inside `NSGlassEffectView.contentView` so macOS 27 interactive
    /// Liquid Glass receives real pointer/click interaction directly through Apple's GPU compositor.
    var embeddedContentView: NSView? {
        didSet {
            guard oldValue !== embeddedContentView else { return }
            oldValue?.removeFromSuperview()
            attachEmbeddedContent()
        }
    }
    #if DEBUG
    var debugUsesNestedOpticalLens: Bool {
        nestedInGlass && glassView.isHidden && (!lensGradientLayer.isHidden || !recessedWellView.isHidden)
    }
    var debugUsesRecessedWell: Bool { recessedWell && !recessedWellView.isHidden && glassView.isHidden }
    var debugUsesNativeGlass: Bool { !glassView.isHidden && solidLayer.isHidden && solidTintLayer.isHidden }
    #endif

    private let glassView = NSGlassEffectView()
    private let rimView = PhysicalLiquidGlassRimView()
    private let recessedWellView = RecessedWellOpticsView()
    private let lensGradientLayer = CAGradientLayer()
    private let lensOuterRimGradient = CAGradientLayer()
    private let lensOuterRimMask = CAShapeLayer()
    private let lensInnerBevelGradient = CAGradientLayer()
    private let lensInnerBevelMask = CAShapeLayer()
    private let solidLayer = CALayer()
    private let solidTintLayer = CALayer()
    private var workspaceObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    private var screenParamsObserver: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        solidLayer.cornerCurve = .continuous
        solidTintLayer.cornerCurve = .continuous
        layer?.addSublayer(solidLayer)
        layer?.addSublayer(solidTintLayer)

        lensGradientLayer.cornerCurve = .continuous
        lensGradientLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        lensGradientLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        lensGradientLayer.isHidden = true
        layer?.addSublayer(lensGradientLayer)

        addSubview(glassView)
        addSubview(rimView)
        recessedWellView.isHidden = true
        addSubview(recessedWellView)

        lensOuterRimMask.fillColor = NSColor.clear.cgColor
        lensOuterRimMask.strokeColor = NSColor.white.cgColor
        lensOuterRimMask.lineWidth = 0.65
        lensOuterRimGradient.startPoint = CGPoint(x: 0.5, y: 0.0)
        lensOuterRimGradient.endPoint = CGPoint(x: 0.5, y: 1.0)
        lensOuterRimGradient.mask = lensOuterRimMask
        lensOuterRimGradient.isHidden = true
        layer?.addSublayer(lensOuterRimGradient)

        lensInnerBevelMask.fillColor = NSColor.clear.cgColor
        lensInnerBevelMask.strokeColor = NSColor.white.cgColor
        lensInnerBevelMask.lineWidth = 0.75
        lensInnerBevelGradient.startPoint = CGPoint(x: 0.25, y: 0.0)
        lensInnerBevelGradient.endPoint = CGPoint(x: 0.75, y: 1.0)
        lensInnerBevelGradient.mask = lensInnerBevelMask
        lensInnerBevelGradient.isHidden = true
        layer?.addSublayer(lensInnerBevelGradient)

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateAppearance() }
        }
        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }

    isolated deinit {
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
        }
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
        if let screenParamsObserver {
            NotificationCenter.default.removeObserver(screenParamsObserver)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        if let screenParamsObserver {
            NotificationCenter.default.removeObserver(screenParamsObserver)
            self.screenParamsObserver = nil
        }
        if let window {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeScreenNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateAppearance() }
            }
            screenParamsObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateAppearance() }
            }
        }
        updateAppearance()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard embeddedContentView != nil else { return nil }
        return super.hitTest(point)
    }
    override func isAccessibilityElement() -> Bool { false }

    private func attachEmbeddedContent() {
        guard let content = embeddedContentView else {
            glassView.contentView = nil
            return
        }
        let solid = solidOverride ?? DotistDesign.usesSolidSurface(for: effectiveAppearance)
        let useNativeGlass = !solid && !nestedInGlass && !recessedWell
        if !useNativeGlass {
            if glassView.contentView === content {
                glassView.contentView = nil
            }
            if content.superview !== self {
                addSubview(content)
            }
            content.frame = bounds
        } else {
            if content.superview === self {
                content.removeFromSuperview()
            }
            if glassView.contentView !== content {
                glassView.contentView = content
            }
            content.frame = glassView.bounds
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    override func layout() {
        super.layout()
        let clamped = min(cornerRadius, min(bounds.width, bounds.height) * 0.5)
        DotistMotion.disableActions {
            glassView.frame = bounds
            if !rimView.isHidden {
                rimView.frame = bounds
            }
            if !recessedWellView.isHidden {
                recessedWellView.frame = bounds
                recessedWellView.cornerRadius = clamped
            }
            solidLayer.frame = bounds
            solidTintLayer.frame = bounds
            solidLayer.cornerRadius = clamped
            solidTintLayer.cornerRadius = clamped
            glassView.cornerRadius = clamped
            if !lensGradientLayer.isHidden {
                lensGradientLayer.frame = bounds
                lensGradientLayer.cornerRadius = clamped
            }
            updateOpticalBevelPaths(clamped: clamped)
            if let content = embeddedContentView {
                content.frame = glassView.isHidden ? bounds : glassView.bounds
            }
        }
        if !rimView.isHidden {
            rimView.cornerRadius = clamped
        }
    }

    private func updateOpticalBevelPaths(clamped: CGFloat) {
        guard !bounds.isEmpty else { return }
        if !lensOuterRimGradient.isHidden {
            lensOuterRimGradient.frame = bounds
            lensOuterRimMask.frame = bounds
            lensOuterRimMask.path = DotistContinuousPath.roundedRect(
                in: bounds.insetBy(dx: 0.325, dy: 0.325),
                cornerRadius: max(0, clamped - 0.325)
            )
        }
        if !lensInnerBevelGradient.isHidden {
            lensInnerBevelGradient.frame = bounds
            lensInnerBevelMask.frame = bounds
            lensInnerBevelMask.path = DotistContinuousPath.roundedRect(
                in: bounds.insetBy(dx: 0.95, dy: 0.95),
                cornerRadius: max(0, clamped - 0.95)
            )
        }
    }

    func updateAppearance() {
        let appearance = schemeOverride?.nsAppearance ?? effectiveAppearance
        let scheme = schemeOverride ?? DotistColorScheme.from(effectiveAppearance)
        let solid = solidOverride ?? DotistDesign.usesSolidSurface(for: effectiveAppearance)
        let clamped = bounds.isEmpty ? cornerRadius : min(cornerRadius, min(bounds.width, bounds.height) * 0.5)

        DotistMotion.disableActions {
            if recessedWell {
                glassView.isHidden = true
                rimView.isHidden = true
                lensGradientLayer.isHidden = true
                lensOuterRimGradient.isHidden = true
                lensInnerBevelGradient.isHidden = true
                solidLayer.isHidden = true
                solidTintLayer.isHidden = true
                recessedWellView.isHidden = false
                recessedWellView.frame = bounds
                recessedWellView.configure(
                    cornerRadius: clamped,
                    isDark: scheme == .dark,
                    solid: solid,
                    focused: activeGlow,
                    groupColor: groupColor,
                    appearance: appearance
                )
            } else if solid {
                recessedWellView.isHidden = true
                glassView.isHidden = true
                rimView.isHidden = true
                lensGradientLayer.isHidden = true
                lensOuterRimGradient.isHidden = true
                lensInnerBevelGradient.isHidden = true
                solidLayer.isHidden = false
                solidTintLayer.isHidden = false
                solidLayer.cornerRadius = clamped
                solidTintLayer.cornerRadius = clamped
                solidLayer.backgroundColor = DotistDesign.resolve(DotistDesign.solidFallbackSurface, in: appearance)
                solidTintLayer.backgroundColor = groupColor == .none
                    ? NSColor.clear.cgColor
                    : DotistDesign.resolve(DotistTheme.swatch(groupColor).withAlphaComponent(GlassTintMaterial.accessibilityTint), in: appearance)
            } else {
                recessedWellView.isHidden = true
                solidLayer.isHidden = true
                solidTintLayer.isHidden = true
                applyProductionGlass(scheme: scheme, appearance: appearance, clamped: clamped)
            }
            attachEmbeddedContent()
        }
    }

    private func applyProductionGlass(scheme: DotistColorScheme, appearance: NSAppearance, clamped: CGFloat) {
        let isDark = scheme == .dark
        let profile = DotistDisplayOptics.profile(for: window)
        let h = min(1, max(0, profile.headroom))
        let sdrBlend = 1 - h

        // Option A for L3 nested controls (filter strip, composer dock, group add input):
        // Replace glass-on-glass double sampling with a calibrated crystal optical lens layer
        // so neither HDR nor SDR ever blows out to clipped white or fractured grey side arcs.
        if nestedInGlass {
            glassView.isHidden = true
            rimView.isHidden = true
            lensGradientLayer.isHidden = false
            lensGradientLayer.frame = bounds
            lensGradientLayer.cornerRadius = clamped
            lensOuterRimGradient.isHidden = false
            lensInnerBevelGradient.isHidden = false

            appearance.performAsCurrentDrawingAppearance {
                let accent = DotistDesign.accent
                let tintBase: NSColor? = groupColor == .none
                    ? (activeGlow ? accent : nil)
                    : DotistTheme.swatch(groupColor)

                if isDark {
                    let ipsBoost: CGFloat = profile.isHDRCapable ? 0 : 0.03
                    let topA: CGFloat = (activeGlow ? 0.17 : 0.115) + 0.03 * sdrBlend + ipsBoost
                    let botA: CGFloat = (activeGlow ? 0.095 : 0.055) + 0.02 * sdrBlend + ipsBoost * 0.6
                    let topColor = tintBase.map { DotistTheme.mix(.white, with: $0, by: activeGlow ? 0.30 : 0.26) } ?? .white
                    let botColor = tintBase.map { DotistTheme.mix(.white, with: $0, by: activeGlow ? 0.24 : 0.22) } ?? NSColor(displayP3Red: 0.90, green: 0.94, blue: 1.0, alpha: 1)
                    lensGradientLayer.colors = [
                        topColor.withAlphaComponent(topA).cgColor,
                        botColor.withAlphaComponent(botA).cgColor
                    ]
                    let rimTint = tintBase.map { DotistTheme.mix(.white, with: $0, by: 0.24) } ?? .white
                    lensOuterRimGradient.colors = [
                        rimTint.withAlphaComponent(0.24 + 0.09 * sdrBlend + ipsBoost).cgColor,
                        rimTint.withAlphaComponent(0.08 + 0.04 * sdrBlend).cgColor,
                        NSColor.black.withAlphaComponent(0.28).cgColor
                    ]
                    lensInnerBevelGradient.colors = [
                        NSColor.white.withAlphaComponent((activeGlow ? 0.36 : 0.26) + 0.09 * sdrBlend).cgColor,
                        NSColor.white.withAlphaComponent(0.06).cgColor,
                        rimTint.withAlphaComponent(0.14 + 0.05 * sdrBlend).cgColor
                    ]
                } else {
                    // Light mode: sunlit translucent crystal pocket harmonizing with the active panel theme color.
                    let coolTop = NSColor(displayP3Red: 0.985, green: 0.992, blue: 1.0, alpha: 1)
                    let coolBot = NSColor(displayP3Red: 0.955, green: 0.978, blue: 1.0, alpha: 1)
                    let focusTop = NSColor.white
                    let focusBot = NSColor(displayP3Red: 0.97, green: 0.985, blue: 1.0, alpha: 1)
                    var topColor = activeGlow ? focusTop : coolTop
                    var botColor = activeGlow ? focusBot : coolBot
                    if let tintBase {
                        topColor = DotistTheme.mix(topColor, with: tintBase, by: activeGlow ? 0.16 : 0.24)
                        botColor = DotistTheme.mix(botColor, with: tintBase, by: activeGlow ? 0.14 : 0.20)
                    }
                    let topA: CGFloat = activeGlow ? (0.74 + 0.12 * sdrBlend) : (0.42 + 0.14 * sdrBlend)
                    let botA: CGFloat = activeGlow ? (0.54 + 0.14 * sdrBlend) : (0.30 + 0.12 * sdrBlend)
                    lensGradientLayer.colors = [
                        topColor.withAlphaComponent(topA).cgColor,
                        botColor.withAlphaComponent(botA).cgColor
                    ]
                    // Directional 360° glass cut contour tinted subtly with the active group color
                    let baseEdge = NSColor(srgbRed: 0.07, green: 0.105, blue: 0.165, alpha: 1)
                    let edgeColor = tintBase.map { DotistTheme.mix(baseEdge, with: $0, by: 0.32) } ?? baseEdge
                    let topEdgeA: CGFloat = activeGlow ? (0.055 + 0.025 * sdrBlend) : (0.055 + 0.03 * sdrBlend)
                    let midEdgeA: CGFloat = 0.065 + 0.03 * sdrBlend
                    let botEdgeA: CGFloat = activeGlow ? (0.095 + 0.035 * sdrBlend) : (0.08 + 0.04 * sdrBlend)
                    lensOuterRimGradient.colors = [
                        edgeColor.withAlphaComponent(topEdgeA).cgColor,
                        edgeColor.withAlphaComponent(midEdgeA).cgColor,
                        edgeColor.withAlphaComponent(botEdgeA).cgColor
                    ]
                    // Inner crystal specular highlight (overhead light catching the top-leading glass lip)
                    let specTop: CGFloat = (activeGlow ? 0.95 : 0.84) + 0.06 * sdrBlend
                    let specMid: CGFloat = 0.22 + 0.06 * sdrBlend
                    let specBot: CGFloat = (activeGlow ? 0.52 : 0.38) + 0.08 * sdrBlend
                    lensInnerBevelGradient.colors = [
                        NSColor.white.withAlphaComponent(min(0.96, specTop)).cgColor,
                        NSColor.white.withAlphaComponent(specMid).cgColor,
                        NSColor.white.withAlphaComponent(specBot).cgColor
                    ]
                }
            }
            updateOpticalBevelPaths(clamped: clamped)
            return
        }

        // L2 satellite floating glass (popovers, command palette, lifted drag blocks, toast, mode tabs).
        lensGradientLayer.isHidden = true
        glassView.isHidden = false
        if !bounds.isEmpty && glassView.frame != bounds {
            glassView.frame = bounds
        }
        glassView.cornerRadius = clamped
        glassView.style = (compact || clearStyle) ? .clear : .regular
        if groupColor == .none {
            if activeGlow {
                glassView.tintColor = DotistDesign.accent.withAlphaComponent(isDark ? (0.08 + 0.04 * sdrBlend) : (0.055 + 0.04 * sdrBlend))
            } else {
                glassView.tintColor = DotistDisplayOptics.neutralGlassTint(isDark: isDark, profile: profile, isSatellite: true)
            }
        } else {
            let base = DotistTheme.tint(groupColor, scheme, profile: profile, largeSurface: false)
            let alphaScale: CGFloat = compact ? GlassTintMaterial.compactTintScale : (activeGlow ? 1.12 : 1.0)
            glassView.tintColor = base.withAlphaComponent(min(0.36, base.alphaComponent * alphaScale))
        }
        glassView.setDotistInteractive(interactive)
        let showRim = compact || showsSpecularRim
        rimView.isHidden = !showRim
        if showRim {
            rimView.frame = bounds
            rimView.configure(
                cornerRadius: clamped,
                compact: compact,
                isDark: isDark,
                transitioning: false,
                profile: profile
            )
        }

        // For non-rim L2 floating glass on SDR / low-headroom screens, apply directional crystal thickness edge.
        let showDirectionalBevel = !showRim && sdrBlend > 0.25
        lensOuterRimGradient.isHidden = !showDirectionalBevel
        lensInnerBevelGradient.isHidden = !showDirectionalBevel
        if showDirectionalBevel {
            appearance.performAsCurrentDrawingAppearance {
                if isDark {
                    lensOuterRimGradient.colors = [
                        NSColor.white.withAlphaComponent(0.24 * sdrBlend).cgColor,
                        NSColor.white.withAlphaComponent(0.08 * sdrBlend).cgColor,
                        NSColor.black.withAlphaComponent(0.24 * sdrBlend).cgColor
                    ]
                    lensInnerBevelGradient.colors = [
                        NSColor.white.withAlphaComponent(0.18 * sdrBlend).cgColor,
                        NSColor.white.withAlphaComponent(0.03 * sdrBlend).cgColor,
                        NSColor.white.withAlphaComponent(0.09 * sdrBlend).cgColor
                    ]
                } else {
                    let slate = NSColor(srgbRed: 0.07, green: 0.105, blue: 0.165, alpha: 1)
                    lensOuterRimGradient.colors = [
                        slate.withAlphaComponent(0.075 * sdrBlend).cgColor,
                        slate.withAlphaComponent(0.095 * sdrBlend).cgColor,
                        slate.withAlphaComponent(0.125 * sdrBlend).cgColor
                    ]
                    lensInnerBevelGradient.colors = [
                        NSColor.white.withAlphaComponent(0.76 * sdrBlend).cgColor,
                        NSColor.white.withAlphaComponent(0.16 * sdrBlend).cgColor,
                        NSColor.white.withAlphaComponent(0.38 * sdrBlend).cgColor
                    ]
                }
            }
            updateOpticalBevelPaths(clamped: clamped)
        }
    }
}

/// Flipped CoreGraphics optical renderer for physical recessed input wells inside glass panels (`Option A`:
/// subtle sunken cool-grey well fill, `2.5–4.5pt` top inner shadow, directional top-dark / bottom-catch-light rim,
/// and subtle focus lightening).
final class RecessedWellOpticsView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    var cornerRadius: CGFloat = 10 { didSet { if cornerRadius != oldValue { needsDisplay = true } } }
    private var isDark: Bool = false
    private var solid: Bool = false
    private var focused: Bool = false
    private var groupColor: DotistGroupColor = .none
    private var resolvedAppearance: NSAppearance?

    func configure(
        cornerRadius: CGFloat,
        isDark: Bool,
        solid: Bool,
        focused: Bool,
        groupColor: DotistGroupColor,
        appearance: NSAppearance
    ) {
        self.cornerRadius = cornerRadius
        self.isDark = isDark
        self.solid = solid
        self.focused = focused
        self.groupColor = groupColor
        self.resolvedAppearance = appearance
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 2, bounds.height > 2,
              let ctx = NSGraphicsContext.current?.cgContext else { return }
        let appearance = resolvedAppearance ?? effectiveAppearance
        let wellRect = CGRect(x: 0.5, y: 0.5, width: bounds.width - 1.0, height: max(1, bounds.height - 1.5))
        let r = min(cornerRadius, min(wellRect.width, wellRect.height) * 0.5)
        let wellPath = DotistContinuousPath.roundedRect(in: wellRect, cornerRadius: r)

        ctx.saveGState()
        defer { ctx.restoreGState() }

        // 1. Bottom outer catch-light lip (`y + 0.75pt` in flipped coordinates = bottom lip catching overhead light)
        if !solid {
            let lipRect = wellRect.offsetBy(dx: 0, dy: 0.75)
            let lipPath = DotistContinuousPath.roundedRect(in: lipRect, cornerRadius: r)
            let lipAlpha: CGFloat = isDark ? (focused ? 0.12 : 0.09) : (focused ? 0.92 : 0.86)
            ctx.addPath(lipPath)
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(lipAlpha).cgColor)
            ctx.setLineWidth(0.85)
            ctx.strokePath()
        }

        // 2. Sunken well interior fill
        let fillNSColor: NSColor
        if solid {
            fillNSColor = isDark
                ? NSColor(srgbRed: 0.075, green: 0.078, blue: 0.09, alpha: 1.0)
                : NSColor(srgbRed: 0.915, green: 0.918, blue: 0.93, alpha: 1.0)
        } else if isDark {
            let base = NSColor.black
            let tinted = groupColor == .none ? base : DotistTheme.mix(base, with: DotistTheme.swatch(groupColor, scheme: .dark), by: 0.10)
            fillNSColor = tinted.withAlphaComponent(focused ? 0.25 : 0.31)
        } else {
            let base = NSColor(srgbRed: 0.07, green: 0.08, blue: 0.105, alpha: 1.0)
            let tinted = groupColor == .none ? base : DotistTheme.mix(base, with: DotistTheme.swatch(groupColor, scheme: .light), by: 0.18)
            fillNSColor = tinted.withAlphaComponent(focused ? 0.036 : 0.058)
        }
        ctx.addPath(wellPath)
        ctx.setFillColor(DotistDesign.resolve(fillNSColor, in: appearance))
        ctx.fillPath()

        // 3. Top recessed inner shadow inside continuous-corner clip (`minY -> minY + 4.5pt`)
        if !solid {
            ctx.saveGState()
            ctx.addPath(wellPath)
            ctx.clip()
            let topShadowAlpha: CGFloat = isDark
                ? (focused ? 0.36 : 0.48)
                : (focused ? 0.06 : 0.095)
            let midShadowAlpha: CGFloat = topShadowAlpha * 0.36
            let colors = [
                NSColor.black.withAlphaComponent(topShadowAlpha).cgColor,
                NSColor.black.withAlphaComponent(midShadowAlpha).cgColor,
                NSColor.black.withAlphaComponent(0.0).cgColor,
            ] as CFArray
            if let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: colors,
                locations: [0.0, 0.42, 1.0]
            ) {
                ctx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: wellRect.midX, y: wellRect.minY),
                    end: CGPoint(x: wellRect.midX, y: wellRect.minY + min(5.0, wellRect.height * 0.35)),
                    options: []
                )
            }
            ctx.restoreGState()
        }

        // 4. Recessed cut rim (darker at top cut, subtle around sides)
        ctx.saveGState()
        let strokeClipPath = wellPath.copy(strokingWithWidth: 0.85, lineCap: .round, lineJoin: .round, miterLimit: 4)
        ctx.addPath(strokeClipPath)
        ctx.clip()
        let topBorder: NSColor
        let botBorder: NSColor
        if solid {
            let c = DotistDesign.rule
            topBorder = c
            botBorder = c
        } else if isDark {
            topBorder = NSColor.black.withAlphaComponent(0.62)
            botBorder = NSColor.white.withAlphaComponent(0.07)
        } else {
            topBorder = NSColor.black.withAlphaComponent(focused ? 0.11 : 0.145)
            botBorder = NSColor.black.withAlphaComponent(focused ? 0.055 : 0.075)
        }
        let rimColors = [
            DotistDesign.resolve(topBorder, in: appearance),
            DotistDesign.resolve(botBorder, in: appearance),
        ] as CFArray
        if let rimGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: rimColors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                rimGrad,
                start: CGPoint(x: wellRect.midX, y: wellRect.minY),
                end: CGPoint(x: wellRect.midX, y: wellRect.maxY),
                options: []
            )
        }
        ctx.restoreGState()
    }
}
