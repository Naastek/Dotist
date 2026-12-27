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
                tintAlpha: hasGroupColor ? (dark ? 0.055 : 0.045) : 0.0,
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

/// Persistent `NSGlassEffectView` host with interior feathered group tint, synchronized luminous press glow,
/// and physical specular rim.
final class NativeFloatingGlassHostView: NSView {
    final class GlassView: NSGlassEffectView {
        private(set) var interactiveEffectEnabled: Bool = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            style = .clear
            setInteractiveEffect(false)
        }

        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func setInteractiveEffect(_ enabled: Bool) {
            interactiveEffectEnabled = enabled
            setDotistInteractive(enabled)
        }
    }

    final class PigmentView: NSView {
        let washLayer = CALayer()
        let washMaskLayer = CALayer()
        let tintLayer = CALayer()
        let tintMaskLayer = CALayer()
        let pressGlowLayer = CALayer()
        let pressRadialLayer = CAGradientLayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            washLayer.name = "dotist.wash"
            tintLayer.name = "dotist.tint"
            pressGlowLayer.name = "dotist.pressGlow"
            pressRadialLayer.name = "dotist.pressRadial"
            washLayer.mask = washMaskLayer
            tintLayer.mask = tintMaskLayer
            pressGlowLayer.cornerCurve = .continuous
            pressGlowLayer.backgroundColor = NSColor.clear.cgColor
            pressGlowLayer.borderColor = NSColor.clear.cgColor
            pressGlowLayer.borderWidth = 0
            pressGlowLayer.opacity = 0
            pressRadialLayer.type = .radial
            pressRadialLayer.locations = [0.0, 0.52, 1.0]
            pressRadialLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
            pressRadialLayer.endPoint = CGPoint(x: 1.35, y: 1.45)
            pressRadialLayer.opacity = 0
            layer?.addSublayer(washLayer)
            layer?.addSublayer(tintLayer)
            layer?.addSublayer(pressGlowLayer)
            layer?.addSublayer(pressRadialLayer)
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
                pressGlowLayer.frame = bounds
                pressRadialLayer.frame = bounds
            }
        }
    }

    let glassView = GlassView()
    let pigmentView = PigmentView()
    let rimView = PhysicalLiquidGlassRimView()
    var pressGlowLayer: CALayer { pigmentView.pressGlowLayer }
    var isInteractiveEffectEnabled: Bool { glassView.interactiveEffectEnabled }
    private(set) var isPressed: Bool = false

    var radius: CGFloat = 0 { didSet { if radius != oldValue { needsLayout = true } } }
    var compact: Bool = false { didSet { if compact != oldValue { needsLayout = true } } }
    var isDark: Bool = false { didSet { if isDark != oldValue { needsLayout = true } } }
    var transitioning: Bool = false { didSet { if transitioning != oldValue { updateAppearance() } } }
    var material: DotistPanelMaterial = .regular { didSet { if material != oldValue { updateAppearance() } } }
    var groupColor: DotistGroupColor = .none { didSet { if groupColor != oldValue { updateAppearance() } } }
    var reminderPending: Bool = false {
        didSet {
            guard reminderPending != oldValue else { return }
            if reminderPending && compact {
                triggerReminderSwellIfNeeded()
            }
            updateAppearance()
        }
    }

    private var lastMaskSize: CGSize = .zero
    private var lastMaskRadius: CGFloat = -1
    private var lastMaskCompact: Bool = false
    private var lastMaskInset: CGFloat = -1
    private var lastMaskFeather: CGFloat = -1
    private var lastMaskScale: CGFloat = -1
    private var screenObserver: NSObjectProtocol?
    private var screenParamsObserver: NSObjectProtocol?
    private var tintDisplayLink: CADisplayLink?
    private var tintLinkTarget: WeakDisplayLinkTarget?
    private var tintAnimFrom: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)?
    private var tintAnimTo: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)?
    private var tintAnimTargetColor: NSColor?
    private var tintAnimHasAppliedInitial: Bool = false
    private var tintAnimBegan: CFTimeInterval = 0
    private static let tintDuration: TimeInterval = 0.22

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
        stopTintAnimation()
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
        if pigmentView.pressGlowLayer.cornerRadius != r { pigmentView.pressGlowLayer.cornerRadius = r }
    }

    private func updateInteriorMask(insetPt: CGFloat, featherPt: CGFloat) {
        let size = bounds.size
        guard size.width > 1, size.height > 1 else { return }
        let scale = currentBackingScale
        let r = effectiveRadius

        if !compact,
           let plate = LiquidGlassOpticsRenderer.nineSliceFeatheredInteriorMask(
                cornerRadius: r, insetPt: insetPt, featherPt: featherPt, scale: scale
           ),
           size.width >= plate.minSize.width,
           size.height >= plate.minSize.height {
            let paramsChanged = abs(r - lastMaskRadius) > 0.5
                || compact != lastMaskCompact
                || abs(insetPt - lastMaskInset) > 0.01
                || abs(featherPt - lastMaskFeather) > 0.01
                || abs(scale - lastMaskScale) > 0.01
                || (pigmentView.tintMaskLayer.contents as AnyObject?) !== plate.image
            if paramsChanged {
                DotistMotion.disableActions {
                    pigmentView.washLayer.isHidden = true
                    pigmentView.washMaskLayer.contents = nil
                    pigmentView.tintLayer.contentsScale = scale
                    pigmentView.tintMaskLayer.contentsScale = scale
                    pigmentView.tintMaskLayer.contentsCenter = plate.contentsCenter
                    pigmentView.tintMaskLayer.contents = plate.image
                }
                lastMaskRadius = r
                lastMaskCompact = compact
                lastMaskInset = insetPt
                lastMaskFeather = featherPt
                lastMaskScale = scale
            }
            lastMaskSize = size
            return
        }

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
        let fullCenter = CGRect(x: 0, y: 0, width: 1, height: 1)
        DotistMotion.disableActions {
            pigmentView.washLayer.isHidden = true
            pigmentView.washMaskLayer.contents = nil
            pigmentView.tintLayer.contentsScale = scale
            pigmentView.tintMaskLayer.contentsScale = scale
            if pigmentView.tintMaskLayer.contentsCenter != fullCenter {
                pigmentView.tintMaskLayer.contentsCenter = fullCenter
            }
            pigmentView.tintMaskLayer.contents = mask
        }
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

    func setPressed(_ pressed: Bool, animated: Bool = true) {
        let effectivePressed = pressed && compact
        guard isPressed != effectivePressed else { return }
        isPressed = effectivePressed
        applyPressGlow(animated: animated)
    }

    private func triggerReminderSwellIfNeeded() {
        guard compact, !isPressed, !DotistMotion.shouldReduceMotion, window?.isVisible == true else { return }
        let appearance = (isDark ? DotistColorScheme.dark : .light).nsAppearance ?? effectiveAppearance
        DotistMotion.disableActions {
            pigmentView.pressGlowLayer.frame = pigmentView.bounds
            pigmentView.pressGlowLayer.cornerRadius = effectiveRadius
            pigmentView.pressGlowLayer.backgroundColor = DotistDesign.resolve(
                DotistDesign.accent,
                opacity: isDark ? 0.55 : 0.45,
                in: appearance
            )
            pigmentView.pressGlowLayer.borderColor = NSColor.clear.cgColor
            pigmentView.pressGlowLayer.borderWidth = 0
            pigmentView.pressGlowLayer.opacity = 0
        }
        let swell = CAKeyframeAnimation(keyPath: "opacity")
        swell.values = [0.0, 0.26, 0.0]
        swell.keyTimes = [0.0, 0.38, 1.0]
        swell.duration = 1.2
        swell.repeatCount = 1
        swell.timingFunctions = [
            CAMediaTimingFunction(name: .easeOut),
            CAMediaTimingFunction(name: .easeInEaseOut),
        ]
        swell.isRemovedOnCompletion = true
        pigmentView.pressGlowLayer.add(swell, forKey: "reminderLuminanceSwell")
    }

    private func applyPressGlow(animated: Bool) {
        let active = isPressed && compact
        if !active && pigmentView.pressGlowLayer.animation(forKey: "reminderLuminanceSwell") != nil {
            return
        }
        let spec = DotistButtonFeedback.bubblePressGlow(isDark: isDark, solid: false)
        let appearance = (isDark ? DotistColorScheme.dark : .light).nsAppearance ?? effectiveAppearance
        let fillCG = active ? DotistDesign.resolve(spec.fill, in: appearance) : NSColor.clear.cgColor
        let borderCG = active ? DotistDesign.resolve(spec.borderColor, in: appearance) : NSColor.clear.cgColor
        let borderWidth: CGFloat = active ? spec.borderWidth : 0
        let opacity: Float = active ? 1.0 : 0.0
        let radialCenterAlpha: CGFloat = isDark ? 0.24 : 0.42
        let radialMidAlpha: CGFloat = isDark ? 0.11 : 0.20
        let radialColors: [CGColor] = [
            NSColor.white.withAlphaComponent(radialCenterAlpha).cgColor,
            NSColor.white.withAlphaComponent(radialMidAlpha).cgColor,
            NSColor.white.withAlphaComponent(0.0).cgColor
        ]

        let apply = {
            self.pigmentView.pressGlowLayer.frame = self.pigmentView.bounds
            self.pigmentView.pressGlowLayer.cornerRadius = self.effectiveRadius
            self.pigmentView.pressGlowLayer.backgroundColor = fillCG
            self.pigmentView.pressGlowLayer.borderColor = borderCG
            self.pigmentView.pressGlowLayer.borderWidth = borderWidth
            self.pigmentView.pressGlowLayer.opacity = opacity
            self.pigmentView.pressRadialLayer.frame = self.pigmentView.bounds
            self.pigmentView.pressRadialLayer.colors = radialColors
            self.pigmentView.pressRadialLayer.opacity = opacity
        }
        if animated && !DotistMotion.shouldReduceMotion && window?.isVisible == true {
            let duration = active ? DotistButtonFeedback.pressInDuration : DotistButtonFeedback.releaseDuration
            CATransaction.begin()
            CATransaction.setAnimationDuration(duration)
            CATransaction.setAnimationTimingFunction(DotistMotion.snappyEaseOut)
            apply()
            if active {
                let expand = CABasicAnimation(keyPath: "endPoint")
                expand.fromValue = NSValue(point: CGPoint(x: 0.78, y: 0.82))
                expand.toValue = NSValue(point: CGPoint(x: 1.35, y: 1.45))
                expand.duration = 0.12
                expand.timingFunction = DotistMotion.snappyEaseOut
                self.pigmentView.pressRadialLayer.add(expand, forKey: "pressRadialExpand")
            }
            CATransaction.commit()
        } else {
            DotistMotion.disableActions(apply)
        }
    }

    func updateAppearance() {
        let scheme: DotistColorScheme = isDark ? .dark : .light
        let profile = DotistDisplayOptics.profile(for: window)
        let targetStyle: NSGlassEffectView.Style = material == .clear ? .clear : .regular
        let baseMaterialTint: NSColor? = groupColor == .none
            ? DotistDisplayOptics.neutralGlassTint(isDark: isDark, profile: profile, isSatellite: compact)
            : DotistTheme.tint(groupColor, scheme, profile: profile, largeSurface: !compact)
        let materialTint: NSColor? = baseMaterialTint

        DotistMotion.disableActions {
            if bounds.width > 1 && bounds.height > 1 {
                if glassView.frame != bounds { glassView.frame = bounds }
                if pigmentView.frame != bounds { pigmentView.frame = bounds }
                if rimView.frame != bounds { rimView.frame = bounds }
            }
            syncCornerContainment()
            if glassView.interactiveEffectEnabled != compact {
                glassView.setInteractiveEffect(compact)
            }
            if !compact && isPressed {
                isPressed = false
            }
            if glassView.style != targetStyle { glassView.style = targetStyle }
            applyGlassTint(
                materialTint,
                animated: !transitioning && !DotistMotion.shouldReduceMotion && window?.isVisible == true
            )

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
                let glowColor = DotistTheme.interiorGlow(groupColor, scheme, profile: profile)
                    .withAlphaComponent(expandedProfile.tintAlpha)
                let appearance = (isDark ? DotistColorScheme.dark : .light).nsAppearance ?? effectiveAppearance
                targetTintCG = DotistDesign.resolve(glowColor, in: appearance)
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

        applyPressGlow(animated: false)

        rimView.configure(
            cornerRadius: effectiveRadius,
            compact: compact,
            isDark: isDark,
            transitioning: transitioning,
            profile: profile
        )
    }

    private func stopTintAnimation() {
        tintDisplayLink?.invalidate()
        tintDisplayLink = nil
        tintLinkTarget = nil
        tintAnimFrom = nil
        tintAnimTo = nil
    }

    private static func p3Components(of color: NSColor?) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)? {
        guard let c = color?.usingColorSpace(.displayP3) ?? color?.usingColorSpace(.sRGB) else { return nil }
        return (c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent)
    }

    private func applyGlassTint(_ target: NSColor?, animated: Bool) {
        if tintAnimHasAppliedInitial && tintAnimTargetColor == target {
            if !animated, tintDisplayLink != nil {
                stopTintAnimation()
                glassView.tintColor = target
            }
            return
        }
        let previousDisplayed = glassView.tintColor
        let shouldAnimate = animated && tintAnimHasAppliedInitial && window?.isVisible == true
        tintAnimHasAppliedInitial = true
        tintAnimTargetColor = target

        if shouldAnimate {
            let fromRaw = Self.p3Components(of: previousDisplayed)
            let toRaw = Self.p3Components(of: target)
            if let from = fromRaw ?? toRaw.map({ ($0.r, $0.g, $0.b, CGFloat(0)) }),
               let to = toRaw ?? fromRaw.map({ ($0.r, $0.g, $0.b, CGFloat(0)) }) {
                let delta = max(abs(from.r - to.r), abs(from.g - to.g), abs(from.b - to.b), abs(from.a - to.a))
                if delta > 0.002, let window {
                    stopTintAnimation()
                    tintAnimFrom = from
                    tintAnimTo = to
                    tintAnimBegan = CACurrentMediaTime()
                    let linkTarget = WeakDisplayLinkTarget { [weak self] _ in
                        guard let self else { return false }
                        self.stepGlassTint()
                        return true
                    }
                    let link = window.displayLink(target: linkTarget, selector: #selector(WeakDisplayLinkTarget.tick(_:)))
                    link.add(to: .main, forMode: .common)
                    tintLinkTarget = linkTarget
                    tintDisplayLink = link
                    return
                }
            }
        }
        stopTintAnimation()
        if glassView.tintColor != target {
            glassView.tintColor = target
        }
    }

    fileprivate func stepGlassTint() {
        guard let from = tintAnimFrom, let to = tintAnimTo else {
            stopTintAnimation()
            return
        }
        let t = min(1.0, max(0.0, (CACurrentMediaTime() - tintAnimBegan) / Self.tintDuration))
        if t >= 1.0 || DotistMotion.shouldReduceMotion || transitioning {
            let finalColor = tintAnimTargetColor
            stopTintAnimation()
            glassView.tintColor = finalColor
            return
        }
        let eased = CGFloat(DotistUnitCurve.liquidFluid(t))
        glassView.tintColor = NSColor(
            displayP3Red: from.r + (to.r - from.r) * eased,
            green: from.g + (to.g - from.g) * eased,
            blue: from.b + (to.b - from.b) * eased,
            alpha: from.a + (to.a - from.a) * eased
        )
    }
}

/// Pure AppKit floating surface combining one persistent native Liquid Glass host,
/// accessibility solid fallback, optical insets, reveal clipping, and continuous-corner containment.
final class FloatingSurfaceView: FlippedView {
    private var isBatchSyncing = false

    var material: DotistPanelMaterial = .regular { didSet { if !isBatchSyncing && material != oldValue { syncAll() } } }
    var compact: Bool = false { didSet { if !isBatchSyncing && compact != oldValue { syncAll() } } }
    var transitioning: Bool = false { didSet { if !isBatchSyncing && transitioning != oldValue { syncAll() } } }
    var onRight: Bool = true { didSet { if !isBatchSyncing && onRight != oldValue { syncAll() } } }
    var reveal: CGFloat = 0 { didSet { if !isBatchSyncing && abs(reveal - oldValue) > 0.0001 { needsLayout = true; updateLayoutAndClip() } } }
    var groupColor: DotistGroupColor = .none { didSet { if !isBatchSyncing && groupColor != oldValue { syncAll() } } }
    var reminderPending: Bool = false { didSet { if !isBatchSyncing && reminderPending != oldValue { syncAll() } } }
    var baseWidth: CGFloat = 48 { didSet { if !isBatchSyncing && baseWidth != oldValue { needsLayout = true; updateLayoutAndClip() } } }
    var frameInsets: DotistEdgeInsets? = nil { didSet { if !isBatchSyncing && frameInsets != oldValue { needsLayout = true; updateLayoutAndClip() } } }
    private(set) var bubblePressed: Bool = false

    func batchUpdate(
        frame: CGRect,
        compact: Bool,
        transitioning: Bool,
        onRight: Bool,
        reveal: CGFloat,
        baseWidth: CGFloat,
        frameInsets: DotistEdgeInsets?,
        material: DotistPanelMaterial? = nil,
        groupColor: DotistGroupColor? = nil,
        reminderPending: Bool = false
    ) {
        isBatchSyncing = true
        if let material { self.material = material }
        if let groupColor { self.groupColor = groupColor }
        self.reminderPending = reminderPending
        self.compact = compact
        self.transitioning = transitioning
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

    let glassHost = NativeFloatingGlassHostView()
    private let solidLayer = CALayer()
    private let solidTintLayer = CALayer()
    private let solidPressLayer = CALayer()
    private let silhouetteMaskLayer = CAShapeLayer()
    private var workspaceObserver: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.mask = silhouetteMaskLayer

        solidLayer.cornerCurve = .continuous
        solidTintLayer.cornerCurve = .continuous
        solidPressLayer.cornerCurve = .continuous
        solidPressLayer.backgroundColor = NSColor.clear.cgColor
        solidPressLayer.borderColor = NSColor.clear.cgColor
        solidPressLayer.borderWidth = 0
        solidPressLayer.opacity = 0
        layer?.addSublayer(solidLayer)
        layer?.addSublayer(solidTintLayer)
        layer?.addSublayer(solidPressLayer)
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

    func setBubblePressed(_ pressed: Bool, animated: Bool = true) {
        let next = pressed && compact
        bubblePressed = next
        glassHost.setPressed(next, animated: animated)
        applySolidPressOverlay(animated: animated)
    }

    private func applySolidPressOverlay(animated: Bool) {
        let reduceTransparency = reduceTransparencyOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let increasedContrast = increasedContrastOverride ?? DotistDesign.increasedContrast(effectiveAppearance)
        let solid = reduceTransparency || increasedContrast
        let active = solid && bubblePressed && compact
        let scheme = schemeOverride ?? DotistColorScheme.from(effectiveAppearance)
        let appearance = schemeOverride?.nsAppearance ?? effectiveAppearance
        let spec = DotistButtonFeedback.bubblePressGlow(isDark: scheme == .dark, solid: true)
        let fillCG = active ? DotistDesign.resolve(spec.fill, in: appearance) : NSColor.clear.cgColor
        let borderCG = active ? DotistDesign.resolve(spec.borderColor, in: appearance) : NSColor.clear.cgColor
        let borderWidth: CGFloat = active ? spec.borderWidth : 0
        let opacity: Float = active ? 1.0 : 0.0

        let apply = {
            self.solidPressLayer.backgroundColor = fillCG
            self.solidPressLayer.borderColor = borderCG
            self.solidPressLayer.borderWidth = borderWidth
            self.solidPressLayer.opacity = opacity
        }
        if animated && !DotistMotion.shouldReduceMotion && window?.isVisible == true {
            let duration = active ? DotistButtonFeedback.pressInDuration : DotistButtonFeedback.releaseDuration
            CATransaction.begin()
            CATransaction.setAnimationDuration(duration)
            CATransaction.setAnimationTimingFunction(DotistMotion.snappyEaseOut)
            apply()
            CATransaction.commit()
        } else {
            DotistMotion.disableActions(apply)
        }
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

        let shape = FloatingPanelShape(
            compact: compact,
            transitioning: transitioning,
            onRight: onRight,
            reveal: reveal,
            base: baseWidth
        )

        DotistMotion.disableActions {
            silhouetteMaskLayer.frame = bounds
            silhouetteMaskLayer.path = shape.cgPath(in: bounds)

            if solid {
                glassHost.isHidden = true
                solidLayer.isHidden = false
                solidTintLayer.isHidden = false
                solidPressLayer.isHidden = false
                solidLayer.frame = surfaceRect
                solidTintLayer.frame = surfaceRect
                solidPressLayer.frame = surfaceRect
                solidLayer.cornerRadius = radius
                solidTintLayer.cornerRadius = radius
                solidPressLayer.cornerRadius = radius
                solidLayer.backgroundColor = DotistDesign.resolve(DotistDesign.solidFallbackSurface, in: appearance)
                solidLayer.borderWidth = 0
                solidLayer.borderColor = NSColor.clear.cgColor
                solidTintLayer.backgroundColor = groupColor == .none
                    ? NSColor.clear.cgColor
                    : DotistDesign.resolve(DotistTheme.swatch(groupColor).withAlphaComponent(GlassTintMaterial.accessibilityTint), in: appearance)
                applySolidPressOverlay(animated: false)
            } else {
                solidLayer.isHidden = true
                solidTintLayer.isHidden = true
                solidPressLayer.isHidden = true
                glassHost.isHidden = false
                glassHost.frame = glassRect
                glassHost.radius = radius
                glassHost.compact = compact
                glassHost.isDark = scheme == .dark
                glassHost.transitioning = transitioning
                glassHost.material = material
                glassHost.groupColor = groupColor
                glassHost.reminderPending = reminderPending
                glassHost.updateAppearance()
            }
        }
    }
}
