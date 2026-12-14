import AppKit
import DotistCore
import QuartzCore

/// Shared material strengths preserving optical glass, tint density, and accessibility fallback.
enum GlassTintMaterial {
    static let accessibilityTint = 0.08
    static let compactTintScale = 0.72
    static let expandedLightTint = 0.045
    static let expandedDarkTint = 0.055
    static let tabUnselectedTint = 0.06
    static let tabSelectedTint = 0.30
    static let tabHighContrastSelectedTint = 0.42

    static func compactDensity(_ scheme: DotistColorScheme) -> Double {
        scheme == .dark ? 0.53 : 0.60
    }

    static func neutral(_ scheme: DotistColorScheme) -> NSColor {
        scheme == .dark
            ? NSColor(srgbRed: 28 / 255, green: 28 / 255, blue: 30 / 255, alpha: 1)
            : .white
    }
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
    var debugParameters: GlassDebugParameters? = nil { didSet { if debugParameters != oldValue { updateAppearance() } } }
    var debugUsesNestedOpticalLens: Bool { nestedInGlass && glassView.isHidden && !lensGradientLayer.isHidden }
    var debugUsesNativeGlass: Bool { !glassView.isHidden && solidLayer.isHidden && solidTintLayer.isHidden }
    #endif

    private let glassView = NSGlassEffectView()
    private let rimView = PhysicalLiquidGlassRimView()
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
        let solid = solidOverride ?? (NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency || DotistDesign.increasedContrast(effectiveAppearance))
        let useNativeGlass = !solid && !nestedInGlass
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
        let solid = solidOverride ?? (NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency || DotistDesign.increasedContrast(effectiveAppearance))
        let clamped = bounds.isEmpty ? cornerRadius : min(cornerRadius, min(bounds.width, bounds.height) * 0.5)

        DotistMotion.disableActions {
            if solid {
                glassView.isHidden = true
                rimView.isHidden = true
                lensGradientLayer.isHidden = true
                lensOuterRimGradient.isHidden = true
                lensInnerBevelGradient.isHidden = true
                solidLayer.isHidden = false
                solidTintLayer.isHidden = false
                solidLayer.cornerRadius = clamped
                solidTintLayer.cornerRadius = clamped
                solidLayer.backgroundColor = DotistDesign.resolve(DotistDesign.paper, in: appearance)
                solidTintLayer.backgroundColor = groupColor == .none
                    ? NSColor.clear.cgColor
                    : DotistDesign.resolve(DotistTheme.swatch(groupColor).withAlphaComponent(GlassTintMaterial.accessibilityTint), in: appearance)
            } else {
                solidLayer.isHidden = true
                solidTintLayer.isHidden = true
                #if DEBUG
                if let debug = debugParameters {
                    lensGradientLayer.isHidden = true
                    lensOuterRimGradient.isHidden = true
                    lensInnerBevelGradient.isHidden = true
                    glassView.isHidden = false
                    glassView.cornerRadius = clamped
                    glassView.style = debug.style == .clear ? .clear : .regular
                    let tint = groupColor == .none || debug.tint == .none
                        ? nil
                        : DotistTheme.tint(groupColor, scheme).withAlphaComponent(
                            DotistTheme.tint(groupColor, scheme).alphaComponent * debug.tint.scale
                        )
                    glassView.tintColor = tint
                    rimView.isHidden = !compact
                } else {
                    applyProductionGlass(scheme: scheme, appearance: appearance, clamped: clamped)
                }
                #else
                applyProductionGlass(scheme: scheme, appearance: appearance, clamped: clamped)
                #endif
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
                    let ipsBoost: CGFloat = profile.isHDRCapable ? 0 : 0.025
                    let topA: CGFloat = (activeGlow ? 0.13 : 0.075) + 0.02 * sdrBlend + ipsBoost
                    let botA: CGFloat = (activeGlow ? 0.065 : 0.032) + 0.015 * sdrBlend + ipsBoost * 0.6
                    let topColor = tintBase.map { DotistTheme.mix(.white, with: $0, by: activeGlow ? 0.22 : 0.12) } ?? .white
                    let botColor = tintBase.map { DotistTheme.mix(.white, with: $0, by: activeGlow ? 0.14 : 0.08) } ?? NSColor(srgbRed: 0.88, green: 0.92, blue: 1.0, alpha: 1)
                    lensGradientLayer.colors = [
                        topColor.withAlphaComponent(topA).cgColor,
                        botColor.withAlphaComponent(botA).cgColor
                    ]
                    lensOuterRimGradient.colors = [
                        NSColor.white.withAlphaComponent(0.18 + 0.08 * sdrBlend + ipsBoost).cgColor,
                        NSColor.white.withAlphaComponent(0.06 + 0.04 * sdrBlend).cgColor,
                        NSColor.black.withAlphaComponent(0.32).cgColor
                    ]
                    lensInnerBevelGradient.colors = [
                        NSColor.white.withAlphaComponent((activeGlow ? 0.30 : 0.20) + 0.08 * sdrBlend).cgColor,
                        NSColor.white.withAlphaComponent(0.04).cgColor,
                        NSColor.white.withAlphaComponent(0.09 + 0.04 * sdrBlend).cgColor
                    ]
                } else {
                    // Light mode: translucent recessed crystal pocket on resting, luminous frosted lens on focus.
                    let coolTop = NSColor(srgbRed: 0.84, green: 0.875, blue: 0.93, alpha: 1)
                    let coolBot = NSColor(srgbRed: 0.91, green: 0.94, blue: 0.975, alpha: 1)
                    let focusTop = NSColor.white
                    let focusBot = NSColor(srgbRed: 0.935, green: 0.955, blue: 0.985, alpha: 1)
                    var topColor = activeGlow ? focusTop : coolTop
                    var botColor = activeGlow ? focusBot : coolBot
                    if let tintBase {
                        topColor = DotistTheme.mix(topColor, with: tintBase, by: activeGlow ? 0.09 : 0.06)
                        botColor = DotistTheme.mix(botColor, with: tintBase, by: activeGlow ? 0.06 : 0.04)
                    }
                    let topA: CGFloat = activeGlow ? (0.64 + 0.14 * sdrBlend) : (0.24 + 0.18 * sdrBlend)
                    let botA: CGFloat = activeGlow ? (0.46 + 0.16 * sdrBlend) : (0.34 + 0.20 * sdrBlend)
                    lensGradientLayer.colors = [
                        topColor.withAlphaComponent(topA).cgColor,
                        botColor.withAlphaComponent(botA).cgColor
                    ]
                    // Directional 360° glass cut contour (softer at lit top, crisper at bottom lip)
                    let slate = NSColor(srgbRed: 0.07, green: 0.105, blue: 0.165, alpha: 1)
                    let topEdgeA: CGFloat = activeGlow ? (0.07 + 0.03 * sdrBlend) : (0.065 + 0.035 * sdrBlend)
                    let midEdgeA: CGFloat = 0.075 + 0.035 * sdrBlend
                    let botEdgeA: CGFloat = activeGlow ? (0.11 + 0.04 * sdrBlend) : (0.095 + 0.045 * sdrBlend)
                    lensOuterRimGradient.colors = [
                        slate.withAlphaComponent(topEdgeA).cgColor,
                        slate.withAlphaComponent(midEdgeA).cgColor,
                        slate.withAlphaComponent(botEdgeA).cgColor
                    ]
                    // Inner crystal specular highlight (overhead light catching the top-leading glass lip)
                    let specTop: CGFloat = (activeGlow ? 0.88 : 0.68) + 0.12 * sdrBlend
                    let specMid: CGFloat = 0.14 + 0.06 * sdrBlend
                    let specBot: CGFloat = (activeGlow ? 0.42 : 0.28) + 0.10 * sdrBlend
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
        if #available(macOS 27.0, *) {
            let selector = NSSelectorFromString("setEffectIsInteractive:")
            if glassView.responds(to: selector) {
                glassView.setValue(interactive, forKey: "effectIsInteractive")
            }
        }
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

/// Keep sampling the real desktop even when another app becomes active.
final class FloatingGlassBackdropView: NSVisualEffectView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
