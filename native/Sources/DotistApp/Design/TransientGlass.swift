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
    #endif

    private let glassView = NSGlassEffectView()
    private let rimView = PhysicalLiquidGlassRimView()
    private let sdrContourLayer = CAShapeLayer()
    private let sdrInnerHighlightLayer = CAShapeLayer()
    private let solidLayer = CALayer()
    private let solidTintLayer = CALayer()
    private var workspaceObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        solidLayer.cornerCurve = .continuous
        solidTintLayer.cornerCurve = .continuous
        layer?.addSublayer(solidLayer)
        layer?.addSublayer(solidTintLayer)

        addSubview(glassView)
        addSubview(rimView)

        sdrContourLayer.fillColor = NSColor.clear.cgColor
        sdrContourLayer.lineWidth = 0.5
        sdrContourLayer.isHidden = true
        layer?.addSublayer(sdrContourLayer)

        sdrInnerHighlightLayer.fillColor = NSColor.clear.cgColor
        sdrInnerHighlightLayer.lineWidth = 0.5
        sdrInnerHighlightLayer.isHidden = true
        layer?.addSublayer(sdrInnerHighlightLayer)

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
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        if let window {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeScreenNotification,
                object: window,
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
        if solid {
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
            if !sdrContourLayer.isHidden {
                sdrContourLayer.frame = bounds
                sdrContourLayer.path = DotistContinuousPath.roundedRect(
                    in: bounds.insetBy(dx: 0.25, dy: 0.25),
                    cornerRadius: max(0, clamped - 0.25)
                )
            }
            if !sdrInnerHighlightLayer.isHidden {
                sdrInnerHighlightLayer.frame = bounds
                sdrInnerHighlightLayer.path = DotistContinuousPath.roundedRect(
                    in: bounds.insetBy(dx: 0.75, dy: 0.75),
                    cornerRadius: max(0, clamped - 0.75)
                )
            }
            if let content = embeddedContentView {
                content.frame = glassView.isHidden ? bounds : glassView.bounds
            }
        }
        if !rimView.isHidden {
            rimView.cornerRadius = clamped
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
                sdrContourLayer.isHidden = true
                sdrInnerHighlightLayer.isHidden = true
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
                glassView.isHidden = false
                glassView.cornerRadius = clamped
                #if DEBUG
                if let debug = debugParameters {
                    glassView.style = debug.style == .clear ? .clear : .regular
                    let tint = groupColor == .none || debug.tint == .none
                        ? nil
                        : DotistTheme.tint(groupColor, scheme).withAlphaComponent(
                            DotistTheme.tint(groupColor, scheme).alphaComponent * debug.tint.scale
                        )
                    glassView.tintColor = tint
                    rimView.isHidden = !compact
                } else {
                    applyProductionGlass(scheme: scheme, clamped: clamped)
                }
                #else
                applyProductionGlass(scheme: scheme, clamped: clamped)
                #endif
            }
            attachEmbeddedContent()
        }
    }

    private func applyProductionGlass(scheme: DotistColorScheme, clamped: CGFloat) {
        let isDark = scheme == .dark
        let isSDR = DotistDisplayOptics.isSDR(for: window)
        glassView.style = (compact || clearStyle) ? .clear : .regular
        if groupColor == .none {
            if activeGlow {
                glassView.tintColor = DotistDesign.accent.withAlphaComponent(isDark ? 0.08 : (isSDR ? 0.08 : 0.045))
            } else if nestedInGlass {
                glassView.tintColor = DotistDisplayOptics.nestedGlassTint(isDark: isDark, isSDR: isSDR)
            } else if isSDR {
                glassView.tintColor = DotistDisplayOptics.neutralSDRElevatedTint(isDark: isDark)
            } else {
                glassView.tintColor = nil
            }
        } else {
            let base = DotistTheme.tint(groupColor, scheme)
            let alphaScale: CGFloat = compact ? GlassTintMaterial.compactTintScale : (activeGlow ? 1.15 : (nestedInGlass && isSDR ? 1.15 : 1.0))
            glassView.tintColor = base.withAlphaComponent(min(0.36, base.alphaComponent * alphaScale))
        }
        if #available(macOS 27.0, *) {
            glassView.effectIsInteractive = interactive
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
                isSDR: isSDR
            )
        }

        // Continuous 360° balanced glass contour for nested pills & SDR light surfaces so top/bottom
        // edges stay cohesive instead of clipping to invisible white while leaving grey side arcs.
        let showContour = nestedInGlass || (isSDR && !isDark && !showRim)
        sdrContourLayer.isHidden = !showContour
        sdrInnerHighlightLayer.isHidden = !(nestedInGlass && !isDark)
        if showContour && !bounds.isEmpty {
            sdrContourLayer.frame = bounds
            sdrContourLayer.path = DotistContinuousPath.roundedRect(
                in: bounds.insetBy(dx: 0.25, dy: 0.25),
                cornerRadius: max(0, clamped - 0.25)
            )
            if isDark {
                sdrContourLayer.strokeColor = NSColor.white.withAlphaComponent(isSDR ? 0.16 : 0.11).cgColor
            } else {
                let strokeAlpha: CGFloat = nestedInGlass ? (isSDR ? 0.095 : 0.06) : 0.085
                sdrContourLayer.strokeColor = NSColor(srgbRed: 0.08, green: 0.11, blue: 0.16, alpha: strokeAlpha).cgColor
            }
        }
        if nestedInGlass && !isDark && !bounds.isEmpty {
            sdrInnerHighlightLayer.frame = bounds
            sdrInnerHighlightLayer.path = DotistContinuousPath.roundedRect(
                in: bounds.insetBy(dx: 0.75, dy: 0.75),
                cornerRadius: max(0, clamped - 0.75)
            )
            sdrInnerHighlightLayer.strokeColor = NSColor.white.withAlphaComponent(isSDR ? 0.62 : 0.44).cgColor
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
