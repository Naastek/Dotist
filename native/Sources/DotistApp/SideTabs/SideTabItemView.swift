import AppKit
import DotistCore
import QuartzCore

/// Pure AppKit vertical label view: stacks East Asian text upright vertically,
/// and rotates Latin/English text +90° clockwise (top-to-bottom) for ergonomic bilingual scanning.
@MainActor
final class SideTabVerticalTextView: FlippedView {
    var text: String = "" { didSet { if text != oldValue { needsDisplay = true } } }
    var language: String = "en" { didSet { if language != oldValue { needsDisplay = true } } }
    var textColor: NSColor = DotistDesign.ink { didSet { if textColor != oldValue { needsDisplay = true } } }
    /// Stable resting height from collapsed layout so characters never truncate to "…" mid-morph.
    var restingHeight: CGFloat = 44 { didSet { if abs(restingHeight - oldValue) > 0.5 { needsDisplay = true } } }

    override var isOpaque: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, bounds.width > 2, bounds.height > 4 else { return }

        if SideTabVerticalLayout.isCJK(trimmed) {
            let font = DotistDesign.nativeFont(12, weight: .semibold, language: language)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: textColor,
            ]
            var chars = Array(trimmed).map(String.init)
            let step = SideTabVerticalLayout.cjkCharStep
            let layoutH = max(bounds.height, restingHeight)
            let maxCount = max(1, Int(floor(layoutH / step)))
            if chars.count > maxCount {
                chars = Array(chars.prefix(max(1, maxCount - 1))) + ["…"]
            }
            let totalH = CGFloat(chars.count) * step
            var y = (bounds.height - totalH) / 2
            for ch in chars {
                let s = ch as NSString
                let sz = s.size(withAttributes: attrs)
                let drawX = (bounds.width - sz.width) / 2
                let drawY = y + (step - sz.height) / 2
                s.draw(at: NSPoint(x: drawX, y: drawY), withAttributes: attrs)
                y += step
            }
        } else {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            let font = DotistDesign.nativeFont(11.5, weight: .semibold, language: language)
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            style.lineBreakMode = .byTruncatingTail
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: textColor,
                .paragraphStyle: style,
            ]
            let attributed = NSAttributedString(string: trimmed, attributes: attrs)
            let lineH = ceil(font.ascender - font.descender + font.leading)
            ctx.saveGState()
            // Rotate +90° clockwise in flipped coords so Latin reads cleanly top-to-bottom below the group dot.
            ctx.translateBy(x: bounds.midX, y: bounds.midY)
            ctx.rotate(by: .pi / 2)
            let drawRect = CGRect(x: -bounds.height / 2, y: -lineH / 2, width: bounds.height, height: lineH)
            attributed.draw(in: drawRect)
            ctx.restoreGState()
        }
    }
}

@MainActor
final class SideTabItemView: FlippedView {
    let rowID: String
    var groupID: String?
    var onPointer: ((String, NSEvent.EventType, CGPoint) -> Void)?
    var onSelect: ((String?) -> Void)?

    private let hoverLayer = CAShapeLayer()
    private let sheenLayer = CAGradientLayer()
    private let sheenMask = CAShapeLayer()
    private let dropLayer = CAShapeLayer()
    private let dotLayer = CALayer()
    private let verticalLabelHost = FlippedView()
    private let verticalLabelView = SideTabVerticalTextView()
    private let labelClipView = FlippedView()
    private let labelView = OpticalTextView(title: "", size: 12.5, weight: .regular, language: "en", color: DotistDesign.muted)

    private var interactive = true
    private var rowName = ""
    private var selected = false
    private var isHovered = false
    private var isDropTarget = false
    private var isDragged = false
    private var isPressed = false
    private var lastCornerRadius: CGFloat = 6
    private var lastAppearance: NSAppearance?
    private var lastContrast: DotistColorContrast = .standard

    #if DEBUG
    var debugVerticalLabelBoundsSize: CGSize { verticalLabelView.bounds.size }
    var debugHorizontalLabelBoundsSize: CGSize { labelView.bounds.size }
    var debugHorizontalLabelLayerBacked: Bool { labelView.wantsLayer && labelView.layerContentsRedrawPolicy == .onSetNeedsDisplay }
    var debugVerticalLabelLayerBacked: Bool { verticalLabelView.wantsLayer && verticalLabelView.layerContentsRedrawPolicy == .onSetNeedsDisplay }
    #endif

    init(id: String) {
        self.rowID = id
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false

        hoverLayer.fillColor = NSColor.clear.cgColor
        hoverLayer.strokeColor = NSColor.clear.cgColor
        hoverLayer.lineWidth = 0
        layer?.addSublayer(hoverLayer)

        sheenMask.fillColor = NSColor.clear.cgColor
        sheenMask.strokeColor = NSColor.white.cgColor
        sheenMask.lineWidth = 0.75
        sheenLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        sheenLayer.endPoint = CGPoint(x: 0.5, y: 0.45)
        sheenLayer.mask = sheenMask
        sheenLayer.opacity = 0
        layer?.addSublayer(sheenLayer)

        dropLayer.fillColor = NSColor.clear.cgColor
        dropLayer.lineWidth = 1.25
        layer?.addSublayer(dropLayer)

        dotLayer.cornerCurve = .continuous
        layer?.addSublayer(dotLayer)

        verticalLabelHost.wantsLayer = true
        verticalLabelHost.layer?.masksToBounds = false
        verticalLabelHost.isHidden = true
        verticalLabelHost.addSubview(verticalLabelView)
        addSubview(verticalLabelHost)

        labelClipView.wantsLayer = true
        labelClipView.layer?.masksToBounds = true
        labelView.wantsLayer = true
        labelView.layerContentsRedrawPolicy = .onSetNeedsDisplay
        labelClipView.addSubview(labelView)
        addSubview(labelClipView)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityIdentifier("side-tab:\(id)")
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func accessibilityPerformPress() -> Bool {
        guard interactive else { return false }
        onSelect?(groupID)
        return true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard interactive else { return nil }
        let local = convert(point, from: superview)
        return bounds.contains(local) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        updateFeedbackChrome(animated: true, enteringPress: true)
        if interactive && !DotistMotion.shouldReduceMotion && bounds.width > 1 {
            animatePressScale(DotistButtonFeedback.defaultPressScale, duration: DotistButtonFeedback.pressInDuration)
        }
        send(event)
    }

    override func mouseDragged(with event: NSEvent) { send(event) }

    override func mouseUp(with event: NSEvent) {
        isPressed = false
        updateFeedbackChrome(animated: true, enteringPress: false)
        if !DotistMotion.shouldReduceMotion {
            animatePressScale(1.0, duration: DotistButtonFeedback.releaseDuration)
        }
        send(event)
    }

    private func updateFeedbackChrome(animated: Bool, enteringPress: Bool) {
        let localBounds = bounds
        guard localBounds.width > 1, localBounds.height > 1 else { return }
        let resolvedAppearance = lastAppearance ?? effectiveAppearance
        let isDark = DotistColorScheme.from(resolvedAppearance) == .dark
        let solid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency || lastContrast == .increased
        let cornerR = min(lastCornerRadius, localBounds.width / 2, localBounds.height / 2)
        let pillPath = DotistContinuousPath.roundedRect(in: localBounds, cornerRadius: cornerR)

        let state: DotistButtonFeedback.InteractionState
        if isPressed && interactive {
            state = .press
        } else if isHovered && !selected && !isDropTarget {
            state = .hover
        } else {
            state = .rest
        }
        let spec = DotistButtonFeedback.resolve(state: state, isDark: isDark, solid: solid, style: .luminous)

        let fillCG: CGColor
        let strokeCG: CGColor
        let lineWidth: CGFloat
        let showPath: Bool
        let sheenCG: CGColor
        let sheenOpacity: Float

        if isDragged && !isPressed {
            fillCG = NSColor.white.withAlphaComponent(isDark ? 0.18 : 0.72).cgColor
            strokeCG = NSColor.clear.cgColor
            lineWidth = 0
            showPath = true
            sheenCG = NSColor.clear.cgColor
            sheenOpacity = 0
        } else if state != .rest {
            fillCG = DotistDesign.resolve(spec.fill, in: resolvedAppearance)
            strokeCG = DotistDesign.resolve(spec.borderColor, in: resolvedAppearance)
            lineWidth = spec.borderWidth
            showPath = true
            sheenCG = DotistDesign.resolve(spec.topSheenColor, in: resolvedAppearance)
            sheenOpacity = spec.topSheenColor.alphaComponent > 0.001 ? 1.0 : 0.0
        } else {
            fillCG = NSColor.clear.cgColor
            strokeCG = NSColor.clear.cgColor
            lineWidth = 0
            showPath = false
            sheenCG = NSColor.clear.cgColor
            sheenOpacity = 0
        }

        let insetStrokeRect = localBounds.insetBy(dx: max(0.25, lineWidth * 0.5), dy: max(0.25, lineWidth * 0.5))
        let strokePath = showPath
            ? DotistContinuousPath.roundedRect(in: insetStrokeRect, cornerRadius: max(0, cornerR - max(0.25, lineWidth * 0.5)))
            : nil
        let sheenPath = sheenOpacity > 0
            ? DotistContinuousPath.roundedRect(in: localBounds.insetBy(dx: 0.75, dy: 0.75), cornerRadius: max(0, cornerR - 0.75))
            : nil

        let apply = {
            self.hoverLayer.frame = localBounds
            self.hoverLayer.path = lineWidth > 0 ? strokePath : (showPath ? pillPath : nil)
            self.hoverLayer.fillColor = fillCG
            self.hoverLayer.strokeColor = strokeCG
            self.hoverLayer.lineWidth = lineWidth
            self.sheenLayer.frame = localBounds
            self.sheenMask.frame = localBounds
            self.sheenMask.path = sheenPath
            let transparentSheen = sheenCG.copy(alpha: 0) ?? NSColor.white.withAlphaComponent(0).cgColor
            self.sheenLayer.colors = [sheenCG, transparentSheen]
            self.sheenLayer.opacity = sheenOpacity
        }
        if animated && !DotistMotion.shouldReduceMotion && window?.isVisible == true {
            CATransaction.begin()
            CATransaction.setAnimationDuration(enteringPress ? DotistButtonFeedback.pressInDuration : DotistButtonFeedback.releaseDuration)
            CATransaction.setAnimationTimingFunction(DotistMotion.snappyEaseOut)
            apply()
            CATransaction.commit()
        } else {
            DotistMotion.disableActions(apply)
        }
    }

    private func animatePressScale(_ scale: CGFloat, duration: TimeInterval) {
        let target: NSView = !verticalLabelHost.isHidden ? verticalLabelView : labelClipView
        guard let targetLayer = target.layer else { return }
        let cx = target.bounds.midX
        let cy = target.bounds.midY
        var t = CATransform3DIdentity
        if abs(scale - 1.0) > 0.001 {
            t = CATransform3DTranslate(t, cx, cy, 0)
            t = CATransform3DScale(t, scale, scale, 1)
            t = CATransform3DTranslate(t, -cx, -cy, 0)
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(DotistMotion.snappyEaseOut)
        targetLayer.transform = t
        CATransaction.commit()
    }

    private func send(_ event: NSEvent) {
        guard interactive else { return }
        let screenPoint = event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
        onPointer?(rowID, event.type, screenPoint)
    }

    func configure(
        row: SideTabLayout,
        language: String,
        color: DotistGroupColor,
        selected: Bool,
        hovered: Bool,
        dropTarget: Bool,
        innerCornerRadius: CGFloat,
        expansionProgress: CGFloat,
        textOpacity: Double,
        isInward: Bool = false,
        showCollapsedLabel: Bool = true,
        contrast: DotistColorContrast,
        appearance: NSAppearance?
    ) {
        self.groupID = row.groupID
        self.interactive = row.interactive
        self.rowName = row.name
        self.selected = selected
        self.isHovered = hovered
        self.isDropTarget = dropTarget
        self.isDragged = row.dragged
        self.lastCornerRadius = innerCornerRadius
        self.lastAppearance = appearance
        self.lastContrast = contrast

        let resolvedAppearance = appearance ?? effectiveAppearance
        let p = min(1, max(0, expansionProgress))
        let size = CGSize(width: row.rect.width, height: row.rect.height)
        let localBounds = CGRect(origin: .zero, size: size)
        let cornerR = min(innerCornerRadius, size.width / 2, size.height / 2)

        var dropFillCG = NSColor.clear.cgColor
        var dropStrokeCG = NSColor.clear.cgColor
        var dotCG = NSColor.clear.cgColor

        resolvedAppearance.performAsCurrentDrawingAppearance {
            if dropTarget {
                dropFillCG = DotistDesign.accent.withAlphaComponent(contrast == .increased ? 0.26 : 0.18).cgColor
                dropStrokeCG = DotistDesign.accent.withAlphaComponent(contrast == .increased ? 0.72 : 0.55).cgColor
            }
            if color != .none {
                let swatch = DotistTheme.swatch(color)
                let dotAlpha: CGFloat = (selected || hovered || dropTarget || contrast == .increased) ? 1.0 : 0.78
                dotCG = swatch.withAlphaComponent(dotAlpha).cgColor
            } else {
                let dotAlpha: CGFloat = selected ? 0.88 : hovered ? 0.68 : (contrast == .increased ? 0.72 : 0.38)
                dotCG = DotistDesign.ink.withAlphaComponent(dotAlpha).cgColor
            }
        }

        let hasVerticalName = selected && showCollapsedLabel && !row.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // Clean two-stage fluid handoff:
        // Stage 1 (p: 0.00 -> 0.32): vertical name softly scales down & fades out without ever truncating.
        // Breath gap (p: 0.32 -> 0.36): zero double-text overlap.
        // Stage 2 (p: 0.36 -> 1.00): horizontal dot + label glide smoothly into resting position.
        let vRaw = min(1, max(0, p / 0.32))
        let vEaseOut = 1 - vRaw * vRaw * (3 - 2 * vRaw)
        let hRaw = textOpacity <= 0 ? 0 : CGFloat(min(1, max(0, (textOpacity - 0.36) / 0.64)))
        let hEaseIn = hRaw * hRaw * (3 - 2 * hRaw)
        let isMorphing = p > 0.001 && p < 0.999

        let dotW: CGFloat
        let dotH: CGFloat
        let dotCenterX: CGFloat
        let dotCenterY: CGFloat
        let dotOpacity: Float

        if hasVerticalName {
            dotW = 8
            dotH = 8
            dotCenterX = 12
            dotCenterY = size.height / 2
            dotOpacity = Float(hEaseIn)
        } else {
            dotW = selected ? (6 + 2 * p) : (7.5 + 0.5 * p)
            dotH = selected ? (16 - 8 * p) : (7.5 + 0.5 * p)
            let collapsedCX = size.width / 2
            let expandedCX: CGFloat = 12
            dotCenterX = collapsedCX + (expandedCX - collapsedCX) * p
            dotCenterY = size.height / 2
            dotOpacity = 1
        }

        let rawDotX = dotCenterX - dotW / 2
        let rawDotY = dotCenterY - dotH / 2
        let dotRect = CGRect(
            x: isMorphing ? rawDotX : rawDotX.roundedToPixel,
            y: isMorphing ? rawDotY : rawDotY.roundedToPixel,
            width: dotW,
            height: dotH
        )

        DotistMotion.disableActions {
            dropLayer.frame = localBounds
            dropLayer.path = dropTarget
                ? DotistContinuousPath.roundedRect(in: localBounds.insetBy(dx: 0.75, dy: 0.75), cornerRadius: max(3, cornerR - 0.75))
                : nil
            dropLayer.fillColor = dropFillCG
            dropLayer.strokeColor = dropStrokeCG

            dotLayer.frame = dotRect
            dotLayer.cornerRadius = min(dotW, dotH) / 2
            dotLayer.backgroundColor = dotCG
            dotLayer.opacity = dotOpacity

            layer?.opacity = Float(row.opacity)
        }
        updateFeedbackChrome(animated: false, enteringPress: isPressed)

        let collapsedInnerWidth = SideTabGeometry.collapsedWidth - SideTabGeometry.railPadding * 2
        let verticalAlpha = hasVerticalName ? vEaseOut : 0
        if verticalAlpha > 0.005 {
            let vPad: CGFloat = 6
            let stableH = max(24, SideTabVerticalLayout.collapsedHeight(name: row.name, language: language, selected: true) - vPad * 2)
            let fixedVSize = CGSize(width: collapsedInnerWidth, height: stableH)
            verticalLabelView.text = row.name
            verticalLabelView.language = language
            verticalLabelView.textColor = DotistDesign.ink
            verticalLabelView.restingHeight = stableH
            // Anchor the vertical label to its resting horizontal coordinate so outward expansion
            // never drags it sideways while dissolving; keep verticalLabelView at a constant GPU-cached
            // bounds size and apply scale strictly to its layer without ever mutating a scaled view's frame.
            let hostX = isInward ? 0 : (size.width - collapsedInnerWidth)
            let hostFrame = CGRect(
                x: hostX,
                y: (size.height - stableH) / 2,
                width: collapsedInnerWidth,
                height: stableH
            )
            DotistMotion.disableActions {
                if verticalLabelHost.isHidden { verticalLabelHost.isHidden = false }
                if verticalLabelHost.frame != hostFrame {
                    verticalLabelHost.frame = hostFrame
                }
                if verticalLabelView.bounds.size != fixedVSize {
                    verticalLabelView.layer?.transform = CATransform3DIdentity
                    verticalLabelView.frame = CGRect(origin: .zero, size: fixedVSize)
                }
                verticalLabelView.alphaValue = verticalAlpha
                if !isPressed, let vLayer = verticalLabelView.layer {
                    let s = 0.88 + 0.12 * verticalAlpha
                    if abs(s - 1.0) > 0.002 {
                        let cx = fixedVSize.width / 2
                        let cy = fixedVSize.height / 2
                        var t = CATransform3DIdentity
                        t = CATransform3DTranslate(t, cx, cy, 0)
                        t = CATransform3DScale(t, s, s, 1)
                        t = CATransform3DTranslate(t, -cx, -cy, 0)
                        vLayer.transform = t
                    } else {
                        vLayer.transform = CATransform3DIdentity
                    }
                }
            }
        } else {
            DotistMotion.disableActions {
                if !verticalLabelHost.isHidden { verticalLabelHost.isHidden = true }
                if !isPressed {
                    verticalLabelView.layer?.transform = CATransform3DIdentity
                }
            }
        }

        // Keep horizontal OpticalTextView at a constant GPU-cached bounds size (fullLabelWidth x height)
        // so morphing row height/width performs 0 CPU text redraws and 0 vertical 0.5pt pixel-snapping jumps.
        let horizontalAlpha = hEaseIn
        let fixedLabelWidth = max(0, row.fullWidth - SideTabGeometry.railPadding * 2 - 30)
        let fixedLabelHeight = SideTabGeometry.height
        let targetClipFrame = CGRect(
            x: 22,
            y: 0,
            width: max(0, size.width - 30),
            height: size.height
        )
        let targetLabelFrame = CGRect(
            x: 0,
            y: (size.height - fixedLabelHeight) / 2,
            width: fixedLabelWidth,
            height: fixedLabelHeight
        )
        labelView.title = row.name
        labelView.language = language
        labelView.weight = (selected || dropTarget) ? .semibold : .regular
        labelView.textColor = (selected || hovered || dropTarget || contrast == .increased) ? DotistDesign.ink : DotistDesign.muted
        DotistMotion.disableActions {
            if labelClipView.frame != targetClipFrame {
                labelClipView.frame = targetClipFrame
            }
            if labelView.frame != targetLabelFrame {
                labelView.frame = targetLabelFrame
            }
            if abs(labelView.alphaValue - horizontalAlpha) > 0.001 {
                labelView.alphaValue = horizontalAlpha
            }
        }

        setAccessibilityHidden(!row.interactive)
        setAccessibilityLabel(row.name)
        setAccessibilitySelected(selected)
    }
}

extension CGFloat {
    var roundedToPixel: CGFloat { (self * 2).rounded() / 2 }
}

/// Pure AppKit canvas hosting the unified floating Liquid Glass capsule rail,
