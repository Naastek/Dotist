import AppKit
import DotistCore
import QuartzCore

/// Shared material strengths preserving optical glass, tint density, and accessibility fallback.
enum GlassTintMaterial {
    static let accessibilityTint = 0.08
    static let compactTintScale = 1.0 / 3
    static let expandedLightTint = 0.16
    static let expandedDarkTint = 0.18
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
final class TransientGlassView: NSView {
    var cornerRadius: CGFloat = 12 { didSet { if cornerRadius != oldValue { needsLayout = true; updateAppearance() } } }
    var groupColor: DotistGroupColor = .none { didSet { if groupColor != oldValue { updateAppearance() } } }
    var interactive: Bool = false { didSet { if interactive != oldValue { updateAppearance(); updateSheenTracking() } } }
    var compact: Bool = false { didSet { if compact != oldValue { updateAppearance() } } }
    var clearStyle: Bool = false { didSet { if clearStyle != oldValue { updateAppearance() } } }
    var showsSpecularRim: Bool = false { didSet { if showsSpecularRim != oldValue { updateAppearance() } } }
    var activeGlow: Bool = false { didSet { if activeGlow != oldValue { updateSheenAppearance(animated: true) } } }
    var solidOverride: Bool? = nil { didSet { if solidOverride != oldValue { updateAppearance() } } }
    var schemeOverride: DotistColorScheme? = nil { didSet { if schemeOverride != oldValue { updateAppearance() } } }
    /// Optional content view embedded inside `NSGlassEffectView.contentView` so macOS 27 interactive
    /// Liquid Glass receives real pointer/focus interaction directly through its native host.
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
    private let sheenOverlayView = GlassSheenOverlayView()
    private let rimView = PhysicalLiquidGlassRimView()
    private let solidLayer = CALayer()
    private let solidTintLayer = CALayer()
    private var sheenTrackingArea: NSTrackingArea?
    private var pointerHovering = false
    private var pointerNormalized = CGPoint(x: 0.5, y: 0.5)
    private var workspaceObserver: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        solidLayer.cornerCurve = .continuous
        solidTintLayer.cornerCurve = .continuous
        layer?.addSublayer(solidLayer)
        layer?.addSublayer(solidTintLayer)

        addSubview(glassView)
        addSubview(sheenOverlayView)
        addSubview(rimView)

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

    deinit {
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
        }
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

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        updateSheenTracking()
    }

    private func updateSheenTracking() {
        if let sheenTrackingArea {
            removeTrackingArea(sheenTrackingArea)
            self.sheenTrackingArea = nil
        }
        guard interactive else {
            pointerHovering = false
            updateSheenAppearance(animated: false)
            return
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        sheenTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard interactive else { return }
        pointerHovering = true
        updatePointerLocation(from: event)
        updateSheenAppearance(animated: true)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard interactive, pointerHovering else { return }
        updatePointerLocation(from: event)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        guard interactive else { return }
        pointerHovering = false
        updateSheenAppearance(animated: true)
    }

    private func updatePointerLocation(from event: NSEvent) {
        guard bounds.width > 1, bounds.height > 1 else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let nx = min(max(0, pt.x / bounds.width), 1)
        let ny = min(max(0, pt.y / bounds.height), 1)
        pointerNormalized = CGPoint(x: nx, y: ny)
        sheenOverlayView.updatePointer(normalized: pointerNormalized, animated: !DotistMotion.shouldReduceMotion)
    }

    private func updateSheenAppearance(animated: Bool) {
        let scheme = schemeOverride ?? DotistColorScheme.from(effectiveAppearance)
        let solid = solidOverride ?? (NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency || DotistDesign.increasedContrast(effectiveAppearance))
        let showSheen = !solid && (interactive || activeGlow)
        sheenOverlayView.isHidden = !showSheen
        guard showSheen else { return }
        sheenOverlayView.configure(
            cornerRadius: bounds.isEmpty ? cornerRadius : min(cornerRadius, min(bounds.width, bounds.height) * 0.5),
            isDark: scheme == .dark,
            hovering: interactive && pointerHovering && !DotistMotion.shouldReduceMotion,
            activeGlow: activeGlow,
            appearance: schemeOverride?.nsAppearance ?? effectiveAppearance,
            animated: animated
        )
    }

    override func layout() {
        super.layout()
        let clamped = min(cornerRadius, min(bounds.width, bounds.height) * 0.5)
        DotistMotion.disableActions {
            glassView.frame = bounds
            sheenOverlayView.frame = bounds
            rimView.frame = bounds
            solidLayer.frame = bounds
            solidTintLayer.frame = bounds
            solidLayer.cornerRadius = clamped
            solidTintLayer.cornerRadius = clamped
            glassView.cornerRadius = clamped
            if let content = embeddedContentView {
                content.frame = glassView.isHidden ? bounds : glassView.bounds
            }
        }
        rimView.cornerRadius = clamped
        updateSheenAppearance(animated: false)
    }

    func updateAppearance() {
        let appearance = schemeOverride?.nsAppearance ?? effectiveAppearance
        let scheme = schemeOverride ?? DotistColorScheme.from(effectiveAppearance)
        let solid = solidOverride ?? (NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency || DotistDesign.increasedContrast(effectiveAppearance))
        let clamped = bounds.isEmpty ? cornerRadius : min(cornerRadius, min(bounds.width, bounds.height) * 0.5)

        DotistMotion.disableActions {
            if solid {
                glassView.isHidden = true
                sheenOverlayView.isHidden = true
                rimView.isHidden = true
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
        glassView.style = (compact || clearStyle) ? .clear : .regular
        if groupColor == .none {
            glassView.tintColor = nil
        } else {
            let base = DotistTheme.tint(groupColor, scheme)
            glassView.tintColor = compact ? base.withAlphaComponent(base.alphaComponent * GlassTintMaterial.compactTintScale) : base
        }
        if #available(macOS 27.0, *) {
            glassView.effectIsInteractive = interactive
        }
        let showRim = compact || showsSpecularRim
        rimView.isHidden = !showRim
        if showRim {
            rimView.cornerRadius = clamped
            rimView.compact = compact
            rimView.isDark = scheme == .dark
            rimView.transitioning = false
        }
        updateSheenAppearance(animated: false)
    }
}

/// GPU-only specular gloss and flowing pointer-reactive sheen overlay for Liquid Glass surfaces.
private final class GlassSheenOverlayView: NSView {
    private let topGlossLayer = CAGradientLayer()
    private let pointerSheenLayer = CAGradientLayer()
    private let accentSweepLayer = CAGradientLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous

        topGlossLayer.type = .axial
        topGlossLayer.startPoint = CGPoint(x: 0.5, y: 1.0)
        topGlossLayer.endPoint = CGPoint(x: 0.5, y: 0.0)
        topGlossLayer.locations = [0.0, 0.42, 1.0]
        layer?.addSublayer(topGlossLayer)

        pointerSheenLayer.type = .radial
        pointerSheenLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        pointerSheenLayer.endPoint = CGPoint(x: 1.0, y: 1.0)
        pointerSheenLayer.opacity = 0
        layer?.addSublayer(pointerSheenLayer)

        accentSweepLayer.type = .axial
        accentSweepLayer.startPoint = CGPoint(x: 0.0, y: 0.5)
        accentSweepLayer.endPoint = CGPoint(x: 1.0, y: 0.5)
        accentSweepLayer.opacity = 0
        layer?.addSublayer(accentSweepLayer)
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func layout() {
        super.layout()
        DotistMotion.disableActions {
            topGlossLayer.frame = bounds
            pointerSheenLayer.frame = bounds
            accentSweepLayer.frame = bounds
        }
    }

    func updatePointer(normalized: CGPoint, animated: Bool) {
        let radiusX: CGFloat = 0.55
        let radiusY: CGFloat = 0.85
        let apply = {
            self.pointerSheenLayer.startPoint = normalized
            self.pointerSheenLayer.endPoint = CGPoint(x: normalized.x + radiusX, y: normalized.y + radiusY)
        }
        if animated {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.16)
            CATransaction.setAnimationTimingFunction(DotistMotion.snappyEaseOut)
            apply()
            CATransaction.commit()
        } else {
            DotistMotion.disableActions(apply)
        }
    }

    func configure(
        cornerRadius: CGFloat,
        isDark: Bool,
        hovering: Bool,
        activeGlow: Bool,
        appearance: NSAppearance,
        animated: Bool
    ) {
        let topHighlight = NSColor.white.withAlphaComponent(isDark ? 0.06 : 0.28).cgColor
        let midClear = NSColor.white.withAlphaComponent(isDark ? 0.01 : 0.04).cgColor
        let bottomTint = NSColor.white.withAlphaComponent(0.0).cgColor
        let pointerCore = NSColor.white.withAlphaComponent(isDark ? 0.15 : 0.40).cgColor
        let pointerEdge = NSColor.white.withAlphaComponent(0.0).cgColor
        let accentMid = DotistDesign.resolve(DotistDesign.accent, opacity: isDark ? 0.035 : 0.055, in: appearance)
        let accentEdge = DotistDesign.resolve(DotistDesign.accent, opacity: 0.0, in: appearance)

        let apply = {
            self.layer?.cornerRadius = cornerRadius
            self.topGlossLayer.colors = [topHighlight, midClear, bottomTint]
            self.pointerSheenLayer.colors = [pointerCore, pointerEdge]
            self.pointerSheenLayer.opacity = hovering ? 1.0 : 0.0
            self.accentSweepLayer.colors = [accentEdge, accentMid, accentEdge]
            self.accentSweepLayer.opacity = activeGlow ? 1.0 : 0.0
        }
        if animated && !DotistMotion.shouldReduceMotion {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.16)
            CATransaction.setAnimationTimingFunction(DotistMotion.snappyEaseOut)
            apply()
            CATransaction.commit()
        } else {
            DotistMotion.disableActions(apply)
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
