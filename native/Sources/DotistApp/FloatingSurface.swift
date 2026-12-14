import AppKit
import CoreText
import DotistCore
import QuartzCore

/// Geometry and optical inset formulas shared by compact bubbles, hover strips, and expanded panels.
enum FloatingSurface {
    static let compactOpticalInset: CGFloat = 2
    static let expandedOpticalClearance: CGFloat = 2

    static func opticalInsets(
        compact: Bool,
        reduceTransparency: Bool,
        increasedContrast: Bool,
        frameInsets: DotistEdgeInsets? = nil
    ) -> DotistEdgeInsets {
        let inset = compact && !reduceTransparency && !increasedContrast ? compactOpticalInset : 0
        let normal = DotistEdgeInsets(top: inset, leading: inset, bottom: inset, trailing: inset)
        return !reduceTransparency && !increasedContrast ? frameInsets ?? normal : normal
    }

    static func visibleGlassInsets(
        compact: Bool,
        reduceTransparency: Bool,
        increasedContrast: Bool,
        frameInsets: DotistEdgeInsets? = nil
    ) -> DotistEdgeInsets {
        let outer = opticalInsets(
            compact: compact,
            reduceTransparency: reduceTransparency,
            increasedContrast: increasedContrast,
            frameInsets: frameInsets
        )
        let inner = (!compact && !reduceTransparency && !increasedContrast) ? expandedOpticalClearance : 0
        return DotistEdgeInsets(
            top: outer.top + inner,
            leading: outer.leading + inner,
            bottom: outer.bottom + inner,
            trailing: outer.trailing + inner
        )
    }

    static func outerCornerRadius(for size: CGSize, compact: Bool, transitioning: Bool) -> CGFloat {
        if transitioning {
            let t = min(1, max(0, (min(size.width, size.height) - 48) / 80))
            return 24 + (DotistDesign.windowCornerRadius - 24) * t
        }
        return compact ? 24 : DotistDesign.windowCornerRadius
    }

    static func glassCornerRadius(for size: CGSize, compact: Bool, transitioning: Bool, solid: Bool) -> CGFloat {
        let compactRadius: CGFloat = solid ? 24 : 24 - compactOpticalInset
        let expandedRadius = solid ? DotistDesign.windowCornerRadius : DotistDesign.windowCornerRadius - expandedOpticalClearance
        let raw: CGFloat
        if transitioning {
            let t = min(1, max(0, (min(size.width, size.height) - 48) / 80))
            raw = compactRadius + (expandedRadius - compactRadius) * t
        } else {
            raw = compact ? compactRadius : expandedRadius
        }
        let inset = solid ? 0 : (compact ? compactOpticalInset : expandedOpticalClearance)
        let innerMinSide = max(0, min(size.width, size.height) - inset * 2)
        return min(raw, innerMinSide * 0.5)
    }
}

/// Native two-tier glass profile for the expanded floating panel.
struct ExpandedGlassProfile: Equatable {
    let glassStyle: NSGlassEffectView.Style
    let tintAlpha: Double
    let maskInsetPt: CGFloat
    let maskFeatherPt: CGFloat

    static func resolve(material: DotistPanelMaterial, dark: Bool, hasGroupColor: Bool) -> ExpandedGlassProfile {
        switch material {
        case .clear:
            return ExpandedGlassProfile(
                glassStyle: .clear,
                tintAlpha: hasGroupColor ? (dark ? 0.035 : 0.025) : 0.0,
                maskInsetPt: 1.75,
                maskFeatherPt: 10.0
            )
        case .regular:
            return ExpandedGlassProfile(
                glassStyle: .regular,
                tintAlpha: hasGroupColor ? (dark ? GlassTintMaterial.expandedDarkTint : GlassTintMaterial.expandedLightTint) : 0.0,
                maskInsetPt: 1.75,
                maskFeatherPt: 10.0
            )
        }
    }
}

/// Persistent `NSGlassEffectView` host with interior feathered group tint and physical specular rim.
final class NativeFloatingGlassHostView: NSView {
    final class GlassView: NSGlassEffectView {
        override init(frame: NSRect) {
            super.init(frame: frame)
            style = .clear
            if #available(macOS 27.0, *) {
                let selector = NSSelectorFromString("setEffectIsInteractive:")
                if responds(to: selector) {
                    setValue(true, forKey: "effectIsInteractive")
                }
            }
        }

        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    final class PigmentView: NSView {
        let washLayer = CALayer()
        let washMaskLayer = CALayer()
        let tintLayer = CALayer()
        let tintMaskLayer = CALayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            washLayer.name = "dotist.wash"
            tintLayer.name = "dotist.tint"
            washLayer.mask = washMaskLayer
            tintLayer.mask = tintMaskLayer
            layer?.addSublayer(washLayer)
            layer?.addSublayer(tintLayer)
        }

        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            DotistMotion.disableActions {
                washLayer.frame = bounds
                tintLayer.frame = bounds
                washMaskLayer.frame = bounds
                tintMaskLayer.frame = bounds
            }
        }
    }

    let glassView = GlassView()
    let pigmentView = PigmentView()
    let rimView = PhysicalLiquidGlassRimView()

    var radius: CGFloat = 0 { didSet { if radius != oldValue { needsLayout = true } } }
    var compact: Bool = false { didSet { if compact != oldValue { needsLayout = true } } }
    var isDark: Bool = false { didSet { if isDark != oldValue { needsLayout = true } } }
    var transitioning: Bool = false { didSet { if transitioning != oldValue { updateAppearance() } } }
    var material: DotistPanelMaterial = .regular { didSet { if material != oldValue { updateAppearance() } } }
    var groupColor: DotistGroupColor = .none { didSet { if groupColor != oldValue { updateAppearance() } } }

    private var lastMaskSize: CGSize = .zero
    private var lastMaskRadius: CGFloat = -1
    private var lastMaskCompact: Bool = false
    private var lastMaskInset: CGFloat = -1
    private var lastMaskFeather: CGFloat = -1
    private var lastMaskScale: CGFloat = -1
    private var screenObserver: NSObjectProtocol?
    private var screenParamsObserver: NSObjectProtocol?

    private var effectiveRadius: CGFloat {
        guard bounds.width > 0, bounds.height > 0 else { return max(0, radius) }
        return min(max(0, radius), min(bounds.width, bounds.height) * 0.5)
    }

    private var currentBackingScale: CGFloat {
        LiquidGlassOpticsRenderer.effectiveScale(
            for: window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        )
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        pigmentView.layer?.masksToBounds = true
        pigmentView.layer?.cornerCurve = .continuous
        addSubview(glassView)
        addSubview(pigmentView)
        addSubview(rimView)
    }

    required init?(coder: NSCoder) { nil }
    isolated deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let screenParamsObserver { NotificationCenter.default.removeObserver(screenParamsObserver) }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        lastMaskScale = -1
        updateAppearance()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver); self.screenObserver = nil }
        if let screenParamsObserver { NotificationCenter.default.removeObserver(screenParamsObserver); self.screenParamsObserver = nil }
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
        lastMaskScale = -1
        needsLayout = true
        updateAppearance()
    }

    private func syncCornerContainment() {
        let r = effectiveRadius
        if glassView.cornerRadius != r { glassView.cornerRadius = r }
        if layer?.masksToBounds != false { layer?.masksToBounds = false }
        if pigmentView.layer?.cornerRadius != r { pigmentView.layer?.cornerRadius = r }
        if pigmentView.layer?.cornerCurve != .continuous { pigmentView.layer?.cornerCurve = .continuous }
        if pigmentView.layer?.masksToBounds != true { pigmentView.layer?.masksToBounds = true }
    }

    private func updateInteriorMask(insetPt: CGFloat, featherPt: CGFloat) {
        let size = bounds.size
        guard size.width > 1, size.height > 1 else { return }
        let scale = currentBackingScale
        let r = effectiveRadius
        let sizeChanged = abs(size.width - lastMaskSize.width) > 0.5 || abs(size.height - lastMaskSize.height) > 0.5
        let geometryChanged = sizeChanged
            || abs(r - lastMaskRadius) > 0.5
            || compact != lastMaskCompact
            || abs(insetPt - lastMaskInset) > 0.01
            || abs(featherPt - lastMaskFeather) > 0.01
            || abs(scale - lastMaskScale) > 0.01
        guard geometryChanged else { return }
        let mask = LiquidGlassOpticsRenderer.featheredInteriorMask(
            size: size, cornerRadius: r, insetPt: insetPt, featherPt: featherPt, scale: scale
        )
        pigmentView.washLayer.isHidden = true
        pigmentView.washMaskLayer.contents = nil
        pigmentView.tintLayer.contentsScale = scale
        pigmentView.tintMaskLayer.contentsScale = scale
        pigmentView.tintMaskLayer.contents = mask
        lastMaskSize = size
        lastMaskRadius = r
        lastMaskCompact = compact
        lastMaskInset = insetPt
        lastMaskFeather = featherPt
        lastMaskScale = scale
    }

    override func layout() {
        super.layout()
        let size = bounds.size
        guard size.width > 1, size.height > 1 else { return }
        DotistMotion.disableActions {
            glassView.frame = bounds
            pigmentView.frame = bounds
            rimView.frame = bounds
            syncCornerContainment()
        }
        updateAppearance()
    }

    func updateAppearance() {
        let scheme: DotistColorScheme = isDark ? .dark : .light
        let profile = DotistDisplayOptics.profile(for: window)
        let targetStyle: NSGlassEffectView.Style = material == .clear ? .clear : .regular
        let materialTint: NSColor? = groupColor == .none
            ? DotistDisplayOptics.neutralGlassTint(isDark: isDark, profile: profile, isSatellite: compact)
            : DotistTheme.tint(groupColor, scheme, profile: profile, largeSurface: !compact)

        DotistMotion.disableActions {
            syncCornerContainment()
            if glassView.style != targetStyle { glassView.style = targetStyle }
            if glassView.tintColor != materialTint { glassView.tintColor = materialTint }

            let expandedProfile = ExpandedGlassProfile.resolve(
                material: material,
                dark: isDark,
                hasGroupColor: groupColor != .none
            )
            glassView.alphaValue = 1.0
            pigmentView.washLayer.backgroundColor = NSColor.clear.cgColor
            pigmentView.washLayer.isHidden = true
            let targetTintCG: CGColor
            if expandedProfile.tintAlpha > 0 {
                if !transitioning {
                    let featherPt: CGFloat = compact ? min(expandedProfile.maskFeatherPt, 6.0) : expandedProfile.maskFeatherPt
                    updateInteriorMask(insetPt: expandedProfile.maskInsetPt, featherPt: featherPt)
                }
                targetTintCG = DotistTheme.swatch(groupColor)
                    .withAlphaComponent(expandedProfile.tintAlpha).cgColor
            } else {
                targetTintCG = NSColor.clear.cgColor
            }
            let previousTintCG = pigmentView.tintLayer.presentation()?.backgroundColor ?? pigmentView.tintLayer.backgroundColor
            let tintChanged = previousTintCG != targetTintCG
            pigmentView.tintLayer.backgroundColor = targetTintCG
            if tintChanged && !transitioning && !DotistMotion.shouldReduceMotion && window?.isVisible == true,
               let previousTintCG {
                let anim = CABasicAnimation(keyPath: "backgroundColor")
                anim.fromValue = previousTintCG
                anim.toValue = targetTintCG
                anim.duration = 0.22
                anim.timingFunction = DotistMotion.snappyEaseOut
                pigmentView.tintLayer.add(anim, forKey: "groupTintFade")
            }
        }

        rimView.configure(
            cornerRadius: effectiveRadius,
            compact: compact,
            isDark: isDark,
            transitioning: transitioning,
            profile: profile
        )
    }
}

/// Pure geometric kinematics for the official `NSGlassEffectContainerView` dual-droplet liquid hover morph.
/// As `reveal` moves 0 -> 1, a secondary water droplet buds out of the anchor pill across a metaball bridge
/// (`gap <= mergeSpacing`) and coalesces seamlessly into the unified expanded pill. Zero overshoot.
struct CompactLiquidDropletGeometry: Equatable {
    static let mergeSpacing: CGFloat = 44

    let anchor: CGRect
    let detail: CGRect
    let cornerRadius: CGFloat
    /// Positive separation between the two droplets (0 when overlapping / merged).
    let bridgeGap: CGFloat

    private static func smoothstep(_ edge0: CGFloat, _ edge1: CGFloat, _ x: CGFloat) -> CGFloat {
        let t = min(1, max(0, (x - edge0) / max(0.0001, edge1 - edge0)))
        return t * t * (3 - 2 * t)
    }

    static func compute(
        in size: CGSize,
        baseWidth: CGFloat,
        onRight: Bool,
        reveal: CGFloat,
        inset: CGFloat = FloatingSurface.compactOpticalInset
    ) -> CompactLiquidDropletGeometry {
        let p = min(1, max(0, reveal))
        let innerW = max(0, size.width - inset * 2)
        let innerH = max(0, size.height - inset * 2)
        let radius = innerH * 0.5
        let anchorW = min(innerW, max(innerH, baseWidth - inset * 2))
        let travelSpan = max(0, innerW - anchorW)

        // Compute in canonical right-anchored coordinates, then mirror if onRight == false.
        let anchorX = inset + innerW - anchorW
        let anchorCanonical = CGRect(x: anchorX, y: inset, width: anchorW, height: innerH)

        // Leading edge glides slightly ahead so the water droplet buds out briskly and settles smoothly.
        let lead = pow(p, 0.72)
        let detailLeft = anchorX - travelSpan * lead

        // Smooth bell-shaped bridge waist peaking around p ≈ 0.42 so NSGlassEffectContainerView pulls a real liquid neck.
        let maxGap: CGFloat = travelSpan >= 56 ? min(20, (travelSpan - 44) * 0.35) : 0
        let bellPhase = min(1, max(0, (p - 0.05) / 0.75))
        let gap = maxGap * sin(.pi * bellPhase)

        let desiredRight = anchorX - gap
        let naturalRight = min(anchorCanonical.maxX, max(detailLeft + innerH, desiredRight))
        let mergeT = smoothstep(0.62, 1.0, p)
        let detailRight = naturalRight + (anchorCanonical.maxX - naturalRight) * mergeT
        let detailCanonical = CGRect(x: detailLeft, y: inset, width: max(innerH, detailRight - detailLeft), height: innerH)

        let actualGap = max(0, anchorCanonical.minX - detailCanonical.maxX)

        if onRight {
            return CompactLiquidDropletGeometry(
                anchor: anchorCanonical,
                detail: detailCanonical,
                cornerRadius: radius,
                bridgeGap: actualGap
            )
        } else {
            func mirror(_ rect: CGRect) -> CGRect {
                CGRect(x: size.width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
            }
            return CompactLiquidDropletGeometry(
                anchor: mirror(anchorCanonical),
                detail: mirror(detailCanonical),
                cornerRadius: radius,
                bridgeGap: actualGap
            )
        }
    }
}

/// Official macOS 26 `NSGlassEffectContainerView` dual-droplet liquid morph host for compact bubble hover.
@MainActor
final class CompactLiquidDropletSurfaceView: FlippedView {
    let containerView = NSGlassEffectContainerView()
    private let dropletStage = FlippedView()
    let anchorGlass = NativeFloatingGlassHostView.GlassView()
    let detailGlass = NativeFloatingGlassHostView.GlassView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        containerView.spacing = CompactLiquidDropletGeometry.mergeSpacing
        dropletStage.wantsLayer = true
        dropletStage.layer?.masksToBounds = false
        dropletStage.addSubview(detailGlass)
        dropletStage.addSubview(anchorGlass)
        containerView.contentView = dropletStage
        addSubview(containerView)
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    func configure(
        size: CGSize,
        baseWidth: CGFloat,
        onRight: Bool,
        reveal: CGFloat,
        material: DotistPanelMaterial,
        groupColor: DotistGroupColor,
        scheme: DotistColorScheme
    ) {
        let isDark = scheme == .dark
        let profile = DotistDisplayOptics.profile(for: window)
        let targetStyle: NSGlassEffectView.Style = material == .clear ? .clear : .regular
        let expandedProfile = ExpandedGlassProfile.resolve(
            material: material,
            dark: isDark,
            hasGroupColor: groupColor != .none
        )
        let tint: NSColor?
        if groupColor == .none {
            tint = DotistDisplayOptics.neutralGlassTint(isDark: isDark, profile: profile, isSatellite: true)
        } else {
            let base = DotistTheme.tint(groupColor, scheme, profile: profile, largeSurface: false)
            let boostedAlpha = min(0.46, base.alphaComponent + CGFloat(expandedProfile.tintAlpha) * 0.65)
            tint = base.withAlphaComponent(boostedAlpha)
        }

        let geometry = CompactLiquidDropletGeometry.compute(
            in: size,
            baseWidth: baseWidth,
            onRight: onRight,
            reveal: reveal
        )

        DotistMotion.disableActions {
            let fullRect = CGRect(origin: .zero, size: size)
            if containerView.frame != fullRect { containerView.frame = fullRect }
            if dropletStage.frame != fullRect { dropletStage.frame = fullRect }

            for glass in [anchorGlass, detailGlass] {
                if glass.style != targetStyle { glass.style = targetStyle }
                if glass.tintColor != tint { glass.tintColor = tint }
                if abs(glass.cornerRadius - geometry.cornerRadius) > 0.05 {
                    glass.cornerRadius = geometry.cornerRadius
                }
            }
            anchorGlass.frame = geometry.anchor
            detailGlass.frame = geometry.detail
        }
    }
}

/// Pure AppKit floating surface combining native Liquid Glass, accessibility solid fallback,
/// optical insets, reveal clipping, and continuous-corner containment.
final class FloatingSurfaceView: FlippedView {
    private var isBatchSyncing = false

    var material: DotistPanelMaterial = .regular { didSet { if !isBatchSyncing && material != oldValue { syncAll() } } }
    var compact: Bool = false { didSet { if !isBatchSyncing && compact != oldValue { syncAll() } } }
    var transitioning: Bool = false { didSet { if !isBatchSyncing && transitioning != oldValue { syncAll() } } }
    var liquidHoverMorph: Bool = false { didSet { if !isBatchSyncing && liquidHoverMorph != oldValue { syncAll() } } }
    var onRight: Bool = true { didSet { if !isBatchSyncing && onRight != oldValue { syncAll() } } }
    var reveal: CGFloat = 0 { didSet { if !isBatchSyncing && abs(reveal - oldValue) > 0.0001 { needsLayout = true; updateLayoutAndClip() } } }
    var groupColor: DotistGroupColor = .none { didSet { if !isBatchSyncing && groupColor != oldValue { syncAll() } } }
    var baseWidth: CGFloat = 48 { didSet { if !isBatchSyncing && baseWidth != oldValue { needsLayout = true; updateLayoutAndClip() } } }
    var frameInsets: DotistEdgeInsets? = nil { didSet { if !isBatchSyncing && frameInsets != oldValue { needsLayout = true; updateLayoutAndClip() } } }

    func batchUpdate(
        frame: CGRect,
        compact: Bool,
        transitioning: Bool,
        liquidHoverMorph: Bool = false,
        onRight: Bool,
        reveal: CGFloat,
        baseWidth: CGFloat,
        frameInsets: DotistEdgeInsets?
    ) {
        isBatchSyncing = true
        self.compact = compact
        self.transitioning = transitioning
        self.liquidHoverMorph = liquidHoverMorph
        self.onRight = onRight
        self.reveal = reveal
        self.baseWidth = baseWidth
        self.frameInsets = frameInsets
        if self.frame != frame { self.frame = frame }
        isBatchSyncing = false
        syncAll()
    }
    var reduceTransparencyOverride: Bool? = nil { didSet { syncAll() } }
    var increasedContrastOverride: Bool? = nil { didSet { syncAll() } }
    var schemeOverride: DotistColorScheme? = nil { didSet { syncAll() } }
    #if DEBUG
    var debugParameters: GlassDebugParameters? = nil { didSet { syncAll() } }
    #endif

    let glassHost = NativeFloatingGlassHostView()
    private(set) var dropletSurface: CompactLiquidDropletSurfaceView?
    #if DEBUG
    private var debugView: GlassDebugOpticalSurfaceView?
    #endif
    private let solidLayer = CALayer()
    private let solidTintLayer = CALayer()
    private let silhouetteMaskLayer = CAShapeLayer()
    private var workspaceObserver: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.mask = silhouetteMaskLayer

        solidLayer.cornerCurve = .continuous
        solidTintLayer.cornerCurve = .continuous
        layer?.addSublayer(solidLayer)
        layer?.addSublayer(solidTintLayer)
        addSubview(glassHost)

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncAll() }
        }
    }

    required init?(coder: NSCoder) { nil }

    isolated deinit {
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        syncAll()
    }

    override func layout() {
        super.layout()
        updateLayoutAndClip()
    }

    func syncAll() {
        updateLayoutAndClip()
    }

    private func updateLayoutAndClip() {
        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return }

        let reduceTransparency = reduceTransparencyOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let increasedContrast = increasedContrastOverride ?? DotistDesign.increasedContrast(effectiveAppearance)
        let solid = reduceTransparency || increasedContrast
        let scheme = schemeOverride ?? DotistColorScheme.from(effectiveAppearance)
        let appearance = schemeOverride?.nsAppearance ?? effectiveAppearance

        let outerInsets = FloatingSurface.opticalInsets(
            compact: compact,
            reduceTransparency: reduceTransparency,
            increasedContrast: increasedContrast,
            frameInsets: frameInsets
        )
        let innerClearance: CGFloat = (!solid && !compact) ? FloatingSurface.expandedOpticalClearance : 0
        let totalTop = outerInsets.top + innerClearance
        let totalLeading = outerInsets.leading + innerClearance
        let totalBottom = outerInsets.bottom + innerClearance
        let totalTrailing = outerInsets.trailing + innerClearance

        let surfaceWidth = compact && !transitioning
            ? baseWidth + (size.width - baseWidth) * min(1, max(0, reveal))
            : size.width
        let surfaceRect = CGRect(
            x: onRight ? size.width - surfaceWidth : 0,
            y: 0,
            width: surfaceWidth,
            height: size.height
        )
        let glassRect = CGRect(
            x: surfaceRect.minX + totalLeading,
            y: surfaceRect.minY + totalTop,
            width: max(0, surfaceRect.width - totalLeading - totalTrailing),
            height: max(0, surfaceRect.height - totalTop - totalBottom)
        )
        let radius = FloatingSurface.glassCornerRadius(
            for: surfaceRect.size,
            compact: compact,
            transitioning: transitioning,
            solid: solid
        )

        #if DEBUG
        let shape = FloatingPanelShape(
            compact: compact,
            transitioning: transitioning,
            onRight: onRight,
            reveal: reveal,
            base: baseWidth,
            debug: !solid ? debugParameters : nil
        )
        #else
        let shape = FloatingPanelShape(
            compact: compact,
            transitioning: transitioning,
            onRight: onRight,
            reveal: reveal,
            base: baseWidth
        )
        #endif

        #if DEBUG
        let hasDebugOverride = compact && debugParameters != nil
        #else
        let hasDebugOverride = false
        #endif
        let useLiquidDroplet = liquidHoverMorph && compact && !solid && !transitioning && !hasDebugOverride

        DotistMotion.disableActions {
            if useLiquidDroplet {
                if layer?.mask != nil { layer?.mask = nil }
                if layer?.masksToBounds != false { layer?.masksToBounds = false }
                solidLayer.isHidden = true
                solidTintLayer.isHidden = true
                glassHost.isHidden = true
                #if DEBUG
                debugView?.isHidden = true
                #endif
                let droplets = dropletSurface ?? {
                    let v = CompactLiquidDropletSurfaceView(frame: bounds)
                    addSubview(v)
                    dropletSurface = v
                    return v
                }()
                droplets.isHidden = false
                if droplets.frame != bounds { droplets.frame = bounds }
                droplets.configure(
                    size: size,
                    baseWidth: baseWidth,
                    onRight: onRight,
                    reveal: reveal,
                    material: material,
                    groupColor: groupColor,
                    scheme: scheme
                )
                return
            }

            dropletSurface?.isHidden = true
            if layer?.mask !== silhouetteMaskLayer { layer?.mask = silhouetteMaskLayer }
            if layer?.masksToBounds != true { layer?.masksToBounds = true }
            silhouetteMaskLayer.frame = bounds
            silhouetteMaskLayer.path = shape.cgPath(in: bounds)

            if solid {
                glassHost.isHidden = true
                #if DEBUG
                debugView?.isHidden = true
                #endif
                solidLayer.isHidden = false
                solidTintLayer.isHidden = false
                solidLayer.frame = surfaceRect
                solidTintLayer.frame = surfaceRect
                solidLayer.cornerRadius = radius
                solidTintLayer.cornerRadius = radius
                solidLayer.backgroundColor = DotistDesign.resolve(DotistDesign.paper, in: appearance)
                solidTintLayer.backgroundColor = groupColor == .none
                    ? NSColor.clear.cgColor
                    : DotistDesign.resolve(DotistTheme.swatch(groupColor).withAlphaComponent(GlassTintMaterial.accessibilityTint), in: appearance)
            } else {
                solidLayer.isHidden = true
                solidTintLayer.isHidden = true
                #if DEBUG
                if compact, let debugParameters {
                    glassHost.isHidden = true
                    let dbg = debugView ?? {
                        let v = GlassDebugOpticalSurfaceView(frame: glassRect)
                        addSubview(v)
                        debugView = v
                        return v
                    }()
                    dbg.isHidden = false
                    dbg.frame = glassRect
                    dbg.parameters = debugParameters
                    dbg.groupColor = groupColor
                    dbg.scheme = scheme
                    dbg.updateAppearance()
                } else {
                    debugView?.isHidden = true
                    glassHost.isHidden = false
                    glassHost.frame = glassRect
                    glassHost.radius = radius
                    glassHost.compact = compact
                    glassHost.isDark = scheme == .dark
                    glassHost.transitioning = transitioning
                    glassHost.material = material
                    glassHost.groupColor = groupColor
                    glassHost.updateAppearance()
                }
                #else
                glassHost.isHidden = false
                glassHost.frame = glassRect
                glassHost.radius = radius
                glassHost.compact = compact
                glassHost.isDark = scheme == .dark
                glassHost.transitioning = transitioning
                glassHost.material = material
                glassHost.groupColor = groupColor
                glassHost.updateAppearance()
                #endif
            }
        }
    }
}
