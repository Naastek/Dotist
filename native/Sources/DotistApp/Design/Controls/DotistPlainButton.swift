import AppKit
import DotistCore
import QuartzCore

/// Pure AppKit flat borderless button with first-mouse activation, keyboard focus accent,
/// unified luminous glass feedback, crisp contour legibility, and solid accessibility fallback.
class DotistPlainButton: NSButton {
    var onAction: (() -> Void)?
    var onHoverChange: ((Bool) -> Void)?
    var normalColor: NSColor = DotistDesign.muted { didSet { refreshColors() } }
    var hoverColor: NSColor? { didSet { refreshColors() } }
    var focusedColor: NSColor = DotistDesign.accent { didSet { refreshColors() } }
    var feedbackStyle: DotistButtonFeedback.SurfaceStyle = .luminous { didSet { updatePressedLayer() } }
    var glassTintColor: DotistGroupColor = .none { didSet { if glassTintColor != oldValue { updatePressedLayer() } } }
    var hoverBackground: NSColor? { didSet { updatePressedLayer() } }
    var pressedBackground: NSColor? { didSet { updatePressedLayer() } }
    var pressedCornerRadius: CGFloat = 7 { didSet { needsLayout = true; updatePressedLayer() } }
    var feedbackOutset: CGSize = .zero { didSet { if feedbackOutset != oldValue { needsLayout = true; updatePressedLayer() } } }
    var pressScale: CGFloat = DotistButtonFeedback.defaultPressScale
    var solidSurfaceOverride: Bool? = nil { didSet { updatePressedLayer() } }
    private(set) var isHovered = false
    private(set) var isPressed = false
    private var lastInteractionState: DotistButtonFeedback.InteractionState = .rest
    private var trackingArea: NSTrackingArea?

    private let glassShadowLayer = CALayer()
    let feedbackLayer = CALayer()
    private let glassBodyGradient = CAGradientLayer()
    let topSheenLayer = CAGradientLayer()
    private let topSheenMask = CAShapeLayer()
    private let pressRadialLayer = CAGradientLayer()
    private var lastPressOrigin = CGPoint(x: 0.5, y: 0.5)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        title = ""
        alternateTitle = ""
        isBordered = false
        bezelStyle = .regularSquare
        focusRingType = .none
        setButtonType(.momentaryChange)
        target = self
        action = #selector(handleClick)

        glassShadowLayer.zPosition = -2
        glassShadowLayer.masksToBounds = false
        glassShadowLayer.backgroundColor = NSColor.clear.cgColor
        glassShadowLayer.shadowColor = NSColor.black.cgColor
        glassShadowLayer.shadowOffset = CGSize(width: 0, height: -1)
        glassShadowLayer.shadowRadius = 4.0
        glassShadowLayer.shadowOpacity = 0
        layer?.insertSublayer(glassShadowLayer, at: 0)

        feedbackLayer.zPosition = -1
        feedbackLayer.masksToBounds = true
        feedbackLayer.cornerCurve = .continuous
        feedbackLayer.backgroundColor = NSColor.clear.cgColor
        feedbackLayer.borderColor = NSColor.clear.cgColor
        feedbackLayer.borderWidth = 0
        layer?.insertSublayer(feedbackLayer, above: glassShadowLayer)

        glassBodyGradient.startPoint = CGPoint(x: 0.5, y: 0.0)
        glassBodyGradient.endPoint = CGPoint(x: 0.5, y: 1.0)
        glassBodyGradient.locations = [0.0, 0.52, 1.0]
        glassBodyGradient.opacity = 0
        feedbackLayer.addSublayer(glassBodyGradient)

        pressRadialLayer.type = .radial
        pressRadialLayer.locations = [0.0, 0.50, 1.0]
        pressRadialLayer.startPoint = lastPressOrigin
        pressRadialLayer.endPoint = CGPoint(x: 1.4, y: 1.4)
        pressRadialLayer.opacity = 0
        feedbackLayer.addSublayer(pressRadialLayer)

        topSheenMask.fillColor = NSColor.clear.cgColor
        topSheenMask.strokeColor = NSColor.white.cgColor
        topSheenMask.lineWidth = 0.95
        topSheenLayer.startPoint = CGPoint(x: 0.25, y: 0.0)
        topSheenLayer.endPoint = CGPoint(x: 0.75, y: 1.0)
        topSheenLayer.locations = [0.0, 0.5, 1.0]
        topSheenLayer.mask = topSheenMask
        topSheenLayer.opacity = 0
        feedbackLayer.addSublayer(topSheenLayer)
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        handleClick()
        return true
    }

    @objc private func handleClick() {
        onAction?()
    }

    override func layout() {
        super.layout()
        DotistMotion.disableActions {
            let feedbackRect = bounds.insetBy(dx: -feedbackOutset.width, dy: -feedbackOutset.height)
            if feedbackOutset != .zero || glassShadowLayer.shadowOpacity > 0 {
                layer?.masksToBounds = false
            }
            let clampedRadius = feedbackRect.width > 0 && feedbackRect.height > 0
                ? min(pressedCornerRadius, min(feedbackRect.width, feedbackRect.height) * 0.5)
                : pressedCornerRadius
            let innerBounds = CGRect(origin: .zero, size: feedbackRect.size)
            glassShadowLayer.frame = feedbackRect
            if feedbackRect.width > 0.5 && feedbackRect.height > 0.5 {
                glassShadowLayer.shadowPath = DotistContinuousPath.roundedRect(in: innerBounds, cornerRadius: clampedRadius)
            } else {
                glassShadowLayer.shadowPath = nil
            }
            feedbackLayer.frame = feedbackRect
            feedbackLayer.cornerRadius = clampedRadius
            glassBodyGradient.frame = innerBounds
            pressRadialLayer.frame = innerBounds
            topSheenLayer.frame = innerBounds
            topSheenMask.frame = innerBounds
            if feedbackRect.width > 2 && feedbackRect.height > 2 {
                let insetRect = innerBounds.insetBy(dx: 0.75, dy: 0.75)
                topSheenMask.path = DotistContinuousPath.roundedRect(in: insetRect, cornerRadius: max(0, clampedRadius - 0.75))
            } else {
                topSheenMask.path = nil
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
        if isHovered {
            syncHoverFromPointer()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            resetInteractionState()
        }
    }

    /// Reconciles `isHovered` with the real pointer location when AppKit drops a `mouseExited`
    /// (e.g. after opening a menu/popover, collapsing a window, or hiding a toolbar item).
    func syncHoverFromPointer() {
        let shouldHover: Bool
        if let window, window.isVisible, !isHiddenOrHasHiddenAncestor, alphaValue > 0.05, isEnabled {
            let winPt = window.convertPoint(fromScreen: NSEvent.mouseLocation)
            let local = convert(winPt, from: nil)
            shouldHover = bounds.contains(local)
        } else {
            shouldHover = false
        }
        guard shouldHover != isHovered else { return }
        isHovered = shouldHover
        onHoverChange?(shouldHover)
        refreshColors()
        updatePressedLayer()
    }

    func resetInteractionState() {
        let changed = isHovered || isPressed
        isHovered = false
        isPressed = false
        if changed {
            onHoverChange?(false)
            refreshColors()
            updatePressedLayer()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard !isHiddenOrHasHiddenAncestor, alphaValue > 0.05, isEnabled else { return }
        isHovered = true
        onHoverChange?(true)
        refreshColors()
        updatePressedLayer()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        onHoverChange?(false)
        refreshColors()
        updatePressedLayer()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        if bounds.width > 0.5 && bounds.height > 0.5 {
            let local = convert(event.locationInWindow, from: nil)
            let nx = min(1.0, max(0.0, (local.x - bounds.minX) / bounds.width))
            let ny = min(1.0, max(0.0, (local.y - bounds.minY) / bounds.height))
            lastPressOrigin = CGPoint(x: nx, y: ny)
        } else {
            lastPressOrigin = CGPoint(x: 0.5, y: 0.5)
        }
        isPressed = true
        updatePressedLayer()
        super.mouseDown(with: event)
        isPressed = false
        // Re-check live pointer immediately and on the next runloop turn so clicks that
        // open menus/popovers or collapse/move windows never leave a stuck hover disc.
        syncHoverFromPointer()
        updatePressedLayer()
        DispatchQueue.main.async { [weak self] in
            self?.syncHoverFromPointer()
        }
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        refreshColors()
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        refreshColors()
        return ok
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
        updatePressedLayer()
    }

    func refreshColors() {
        let isFocused = window?.firstResponder === self
        let tint: NSColor
        if isFocused {
            tint = focusedColor
        } else if isHovered, let hoverColor {
            tint = hoverColor
        } else {
            tint = normalColor
        }
        contentTintColor = tint
        needsDisplay = true
    }

    var currentInteractionState: DotistButtonFeedback.InteractionState {
        if isPressed { return .press }
        if isHovered { return .hover }
        return .rest
    }

    #if DEBUG
    func setInteractionStateForTesting(hovered: Bool, pressed: Bool) {
        isHovered = hovered
        isPressed = pressed
        refreshColors()
        updatePressedLayer()
    }
    #endif

    func updatePressedLayer() {
        let state = currentInteractionState
        let previous = lastInteractionState
        lastInteractionState = state

        let isDark = DotistColorScheme.from(effectiveAppearance) == .dark
        let solid = solidSurfaceOverride ?? DotistButtonFeedback.isSolidSurface(appearance: effectiveAppearance)
        let spec = DotistButtonFeedback.resolve(
            state: state,
            isDark: isDark,
            solid: solid,
            style: feedbackStyle,
            pressScale: pressScale
        )

        let targetTransform = state == .press
            ? CATransform3D.centeredScale(spec.scale, in: bounds)
            : CATransform3DIdentity

        let themeTint: NSColor? = (glassTintColor != .none && !solid && feedbackStyle != .none)
            ? DotistTheme.swatch(glassTintColor, scheme: isDark ? .dark : .light)
            : nil

        let targetBg: CGColor
        if state == .press, let pressedBackground {
            targetBg = DotistDesign.resolve(pressedBackground, in: effectiveAppearance)
        } else if state == .hover, let hoverBackground {
            targetBg = DotistDesign.resolve(hoverBackground, in: effectiveAppearance)
        } else if let themeTint, state != .rest {
            let baseAlpha = spec.fill.alphaComponent
            let tinted = DotistTheme.mix(.white, with: themeTint, by: isDark ? 0.30 : 0.24).withAlphaComponent(baseAlpha)
            targetBg = DotistDesign.resolve(tinted, in: effectiveAppearance)
        } else {
            targetBg = DotistDesign.resolve(spec.fill, in: effectiveAppearance)
        }

        let targetBorder: CGColor
        if let themeTint, state != .rest {
            let borderBase = DotistTheme.mix(spec.borderColor.withAlphaComponent(1), with: themeTint, by: isDark ? 0.25 : 0.32)
                .withAlphaComponent(spec.borderColor.alphaComponent)
            targetBorder = DotistDesign.resolve(borderBase, in: effectiveAppearance)
        } else {
            targetBorder = DotistDesign.resolve(spec.borderColor, in: effectiveAppearance)
        }
        let sheenCG = DotistDesign.resolve(spec.topSheenColor, in: effectiveAppearance)
        let sheenAlpha = sheenCG.alpha
        let sheenColors: [CGColor] = [
            sheenCG,
            sheenCG.copy(alpha: sheenAlpha * 0.16) ?? sheenCG,
            sheenCG.copy(alpha: sheenAlpha * 0.45) ?? sheenCG
        ]
        let sheenOpacity: Float = spec.topSheenColor.alphaComponent > 0.001 ? 1.0 : 0.0
        let feedbackRect = bounds.insetBy(dx: -feedbackOutset.width, dy: -feedbackOutset.height)
        let innerBounds = CGRect(origin: .zero, size: feedbackRect.size)
        let clampedRadius = feedbackRect.width > 0 && feedbackRect.height > 0
            ? min(pressedCornerRadius, min(feedbackRect.width, feedbackRect.height) * 0.5)
            : pressedCornerRadius

        let intensity: CGFloat = feedbackStyle == .subtle ? 0.65 : 1.0
        let showGlassLens = state != .rest && !solid && feedbackStyle != .none
        let glassShadowOpacity: Float
        if showGlassLens {
            glassShadowOpacity = Float((isDark ? (state == .press ? 0.28 : 0.18) : (state == .press ? 0.12 : 0.08)) * intensity)
        } else {
            glassShadowOpacity = 0
        }
        let glassBodyColors: [CGColor]
        if isDark {
            let topTint = themeTint.map { DotistTheme.mix(.white, with: $0, by: 0.20) } ?? .white
            let midTint = themeTint.map { DotistTheme.mix(.white, with: $0, by: 0.26) } ?? .white
            let botTint = themeTint.map { DotistTheme.mix(NSColor(displayP3Red: 0.84, green: 0.92, blue: 1.0, alpha: 1), with: $0, by: 0.45) }
                ?? NSColor(displayP3Red: 0.84, green: 0.92, blue: 1.0, alpha: 1)
            if state == .press {
                glassBodyColors = [
                    topTint.withAlphaComponent(0.34 * intensity).cgColor,
                    midTint.withAlphaComponent(0.12 * intensity).cgColor,
                    botTint.withAlphaComponent(0.22 * intensity).cgColor
                ]
            } else {
                glassBodyColors = [
                    topTint.withAlphaComponent(0.22 * intensity).cgColor,
                    midTint.withAlphaComponent(0.06 * intensity).cgColor,
                    botTint.withAlphaComponent(0.14 * intensity).cgColor
                ]
            }
        } else {
            let topTint = themeTint.map { DotistTheme.mix(.white, with: $0, by: 0.14) } ?? .white
            let midTint = themeTint.map { DotistTheme.mix(NSColor(displayP3Red: 0.97, green: 0.99, blue: 1.0, alpha: 1), with: $0, by: 0.22) }
                ?? NSColor(displayP3Red: 0.97, green: 0.99, blue: 1.0, alpha: 1)
            let botTint = themeTint.map { DotistTheme.mix(NSColor(displayP3Red: 0.88, green: 0.94, blue: 1.0, alpha: 1), with: $0, by: 0.36) }
                ?? NSColor(displayP3Red: 0.88, green: 0.94, blue: 1.0, alpha: 1)
            if state == .press {
                glassBodyColors = [
                    topTint.withAlphaComponent(0.70 * intensity).cgColor,
                    midTint.withAlphaComponent(0.22 * intensity).cgColor,
                    botTint.withAlphaComponent(0.36 * intensity).cgColor
                ]
            } else {
                glassBodyColors = [
                    topTint.withAlphaComponent(0.54 * intensity).cgColor,
                    midTint.withAlphaComponent(0.10 * intensity).cgColor,
                    botTint.withAlphaComponent(0.26 * intensity).cgColor
                ]
            }
        }

        let showRadialBloom = state == .press && !solid && feedbackStyle != .none
        let radialCenterAlpha: CGFloat = (isDark ? 0.36 : 0.52) * intensity
        let radialMidAlpha: CGFloat = radialCenterAlpha * 0.45
        let radialColors: [CGColor] = [
            NSColor.white.withAlphaComponent(radialCenterAlpha).cgColor,
            NSColor.white.withAlphaComponent(radialMidAlpha).cgColor,
            NSColor.white.withAlphaComponent(0.0).cgColor
        ]
        let maxDx = max(lastPressOrigin.x, 1.0 - lastPressOrigin.x)
        let maxDy = max(lastPressOrigin.y, 1.0 - lastPressOrigin.y)
        let radialEnd = CGPoint(
            x: lastPressOrigin.x + max(0.85, maxDx * 1.35),
            y: lastPressOrigin.y + max(0.95, maxDy * 1.45)
        )
        let radialSeedEnd = CGPoint(
            x: lastPressOrigin.x + max(0.85, maxDx * 1.35) * 0.32,
            y: lastPressOrigin.y + max(0.95, maxDy * 1.45) * 0.32
        )

        let applyLayer = {
            if self.feedbackOutset != .zero || showGlassLens {
                self.layer?.masksToBounds = false
            }
            self.layer?.cornerRadius = clampedRadius
            self.layer?.cornerCurve = .continuous
            self.glassShadowLayer.frame = feedbackRect
            if feedbackRect.width > 0.5 && feedbackRect.height > 0.5 {
                self.glassShadowLayer.shadowPath = DotistContinuousPath.roundedRect(in: innerBounds, cornerRadius: clampedRadius)
            } else {
                self.glassShadowLayer.shadowPath = nil
            }
            self.glassShadowLayer.shadowOpacity = glassShadowOpacity
            self.feedbackLayer.frame = feedbackRect
            self.feedbackLayer.cornerRadius = clampedRadius
            self.feedbackLayer.backgroundColor = targetBg
            self.feedbackLayer.borderColor = targetBorder
            self.feedbackLayer.borderWidth = spec.borderWidth
            self.glassBodyGradient.frame = innerBounds
            self.glassBodyGradient.colors = glassBodyColors
            self.glassBodyGradient.opacity = showGlassLens ? 1.0 : 0.0
            self.pressRadialLayer.frame = innerBounds
            self.pressRadialLayer.colors = radialColors
            self.pressRadialLayer.startPoint = self.lastPressOrigin
            self.pressRadialLayer.endPoint = radialEnd
            self.pressRadialLayer.opacity = showRadialBloom ? 1.0 : 0.0
            self.topSheenLayer.frame = innerBounds
            self.topSheenMask.frame = innerBounds
            if feedbackRect.width > 2 && feedbackRect.height > 2 {
                let insetRect = innerBounds.insetBy(dx: 0.75, dy: 0.75)
                self.topSheenMask.path = DotistContinuousPath.roundedRect(in: insetRect, cornerRadius: max(0, clampedRadius - 0.75))
            } else {
                self.topSheenMask.path = nil
            }
            self.topSheenLayer.colors = sheenColors
            self.topSheenLayer.opacity = sheenOpacity
            if state == .press {
                self.layer?.removeAnimation(forKey: "dotist.toolbar.transform")
            }
            self.layer?.transform = targetTransform
        }
        if DotistMotion.shouldReduceMotion || window?.isVisible != true {
            DotistMotion.disableActions(applyLayer)
        } else {
            let duration = DotistButtonFeedback.duration(for: state, from: previous)
            CATransaction.begin()
            CATransaction.setAnimationDuration(duration)
            CATransaction.setAnimationTimingFunction(DotistMotion.snappyEaseOut)
            applyLayer()
            if showRadialBloom && previous != .press {
                let expand = CABasicAnimation(keyPath: "endPoint")
                expand.fromValue = NSValue(point: radialSeedEnd)
                expand.toValue = NSValue(point: radialEnd)
                expand.duration = 0.12
                expand.timingFunction = DotistMotion.snappyEaseOut
                self.pressRadialLayer.add(expand, forKey: "pressRadialExpand")
            }
            CATransaction.commit()
        }
    }
}
