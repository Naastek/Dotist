import AppKit
import DotistCore
import QuartzCore

/// Pure AppKit empty-state block centered at 38% of the list viewport height,
/// with clickable bottom-composer guidance copy and a delicate dashed loopy arrow pointing down to the composer.
@MainActor
final class TaskEmptyStateView: FlippedView {
    private let titleLabel = OpticalTextView(title: "", size: 15, weight: .semibold, language: "en", color: DotistDesign.ink)
    let addButton = DotistPlainButton()
    private let hintLabel = OpticalTextView(title: "", size: 12.5, weight: .regular, language: "en", color: DotistDesign.muted)

    private let trailLayer = CAShapeLayer()
    private let arrowHeadLayer = CAShapeLayer()

    var minimumTop: CGFloat = 0 { didSet { needsLayout = true } }
    var onAdd: (() -> Void)? {
        didSet { addButton.onAction = onAdd }
    }

    private var showsHint = false
    private var showsAdd = false
    private var currentLanguage = "en"
    private(set) var trailVisible = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        titleLabel.alignment = .center
        hintLabel.alignment = .center

        addButton.wantsLayer = true
        addButton.title = ""
        addButton.pressedCornerRadius = 8
        addButton.pressScale = 0.98
        addButton.hoverBackground = DotistDesign.ink.withAlphaComponent(0.04)
        addButton.pressedBackground = DotistDesign.ink.withAlphaComponent(0.08)
        addButton.setAccessibilityIdentifier("empty-state-add")
        addButton.addSubview(hintLabel)
        addButton.onHoverChange = { [weak self] hovering in
            guard let self else { return }
            self.hintLabel.textColor = hovering ? DotistDesign.ink : DotistDesign.muted
        }

        trailLayer.fillColor = NSColor.clear.cgColor
        trailLayer.lineWidth = 1.25
        trailLayer.lineCap = .round
        trailLayer.lineJoin = .round
        trailLayer.lineDashPattern = [3.5, 4.5]
        layer?.addSublayer(trailLayer)

        arrowHeadLayer.fillColor = NSColor.clear.cgColor
        arrowHeadLayer.lineWidth = 1.35
        arrowHeadLayer.lineCap = .round
        arrowHeadLayer.lineJoin = .round
        layer?.addSublayer(arrowHeadLayer)

        addSubview(titleLabel)
        addSubview(addButton)
        updateTrailColors()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateTrailColors()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, showsAdd, !addButton.isHidden else { return nil }
        let local = convert(point, from: superview)
        guard addButton.frame.contains(local) else { return nil }
        return addButton
    }

    func configure(
        title: String,
        hint: String?,
        allowsAdding: Bool,
        addAccessibilityLabel: String,
        language: String
    ) {
        currentLanguage = language
        titleLabel.title = title
        titleLabel.language = language
        showsHint = hint != nil
        showsAdd = allowsAdding
        hintLabel.title = hint ?? ""
        hintLabel.language = language
        addButton.isHidden = !(showsHint && allowsAdding)
        addButton.setAccessibilityLabel(addAccessibilityLabel)
        updateTrailColors()
        needsLayout = true
    }

    func animateGuideDrawIn() {
        guard trailVisible, !DotistMotion.shouldReduceMotion else { return }
        trailLayer.removeAnimation(forKey: "guideStroke")
        arrowHeadLayer.removeAnimation(forKey: "guideArrow")

        let stroke = CABasicAnimation(keyPath: "strokeEnd")
        stroke.fromValue = 0.0
        stroke.toValue = 1.0
        stroke.duration = 0.52
        stroke.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
        trailLayer.strokeEnd = 1.0
        trailLayer.add(stroke, forKey: "guideStroke")

        let arrow = CABasicAnimation(keyPath: "opacity")
        arrow.fromValue = 0.0
        arrow.toValue = 1.0
        arrow.beginTime = CACurrentMediaTime() + 0.34
        arrow.duration = 0.18
        arrow.fillMode = .backwards
        arrow.timingFunction = CAMediaTimingFunction(name: .easeOut)
        arrowHeadLayer.opacity = 1.0
        arrowHeadLayer.add(arrow, forKey: "guideArrow")
    }

    private func updateTrailColors() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let trailColor = DotistDesign.resolve(DotistDesign.ink, opacity: dark ? 0.30 : 0.25, in: effectiveAppearance)
        let headColor = DotistDesign.resolve(DotistDesign.ink, opacity: dark ? 0.42 : 0.36, in: effectiveAppearance)
        DotistMotion.disableActions {
            trailLayer.strokeColor = trailColor
            arrowHeadLayer.strokeColor = headColor
        }
    }

    var contentHeight: CGFloat {
        var h: CGFloat = 22
        if showsHint && showsAdd { h += 6 + 24 }
        return h
    }

    override func layout() {
        super.layout()
        let contentH = contentHeight
        var y = TaskEmptyStateLayout.top(height: bounds.height, contentHeight: contentH, minimumTop: minimumTop)
        let insetX: CGFloat = 12
        let w = max(0, bounds.width - insetX * 2)
        titleLabel.frame = CGRect(x: insetX, y: y, width: w, height: 22)
        y += 22
        if showsHint && showsAdd {
            y += 6
            let hintWidth = min(w, max(120, ceil(hintLabel.intrinsicContentSize.width) + 20))
            addButton.frame = CGRect(x: (bounds.width - hintWidth) / 2, y: y, width: hintWidth, height: 24)
            hintLabel.frame = CGRect(x: 8, y: 2, width: max(0, hintWidth - 16), height: 20)
            y += 24
        }
        layoutDashedGuide(startY: y + 14)
    }

    private func layoutDashedGuide(startY: CGFloat) {
        let endY = bounds.height - 14
        let span = endY - startY
        guard showsAdd, showsHint, span >= 40, bounds.width >= 120 else {
            trailVisible = false
            DotistMotion.disableActions {
                trailLayer.isHidden = true
                arrowHeadLayer.isHidden = true
                trailLayer.path = nil
                arrowHeadLayer.path = nil
            }
            return
        }

        trailVisible = true
        let cx = bounds.midX
        let amp = min(30, max(18, span * 0.14))

        func pt(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
            CGPoint(x: cx + u * amp, y: startY + v * span)
        }

        let path = CGMutablePath()
        if span >= 130 {
            // Graceful 2-loop cursive dashed path descending to the bottom composer.
            path.move(to: pt(0.00, 0.00))
            path.addCurve(to: pt(0.52, 0.30), control1: pt(-0.22, 0.11), control2: pt(0.15, 0.24))
            path.addCurve(to: pt(0.58, 0.14), control1: pt(0.89, 0.36), control2: pt(0.96, 0.16))
            path.addCurve(to: pt(-0.60, 0.56), control1: pt(0.20, 0.12), control2: pt(-0.22, 0.38))
            path.addCurve(to: pt(-0.54, 0.43), control1: pt(-0.98, 0.74), control2: pt(-0.98, 0.44))
            path.addCurve(to: pt(0.14, 0.78), control1: pt(-0.10, 0.42), control2: pt(0.24, 0.64))
            path.addCurve(to: pt(0.00, 1.00), control1: pt(0.04, 0.92), control2: pt(0.00, 0.93))
        } else if span >= 72 {
            // Compact 1-loop cursive dashed path for shorter windows.
            path.move(to: pt(0.00, 0.00))
            path.addCurve(to: pt(0.58, 0.50), control1: pt(-0.18, 0.16), control2: pt(0.22, 0.44))
            path.addCurve(to: pt(0.52, 0.25), control1: pt(0.94, 0.56), control2: pt(0.92, 0.24))
            path.addCurve(to: pt(0.00, 1.00), control1: pt(0.12, 0.26), control2: pt(0.00, 0.66))
        } else {
            // Minimal S-curve dashed pointer for very tight viewports.
            path.move(to: pt(0.00, 0.00))
            path.addCurve(to: pt(0.00, 1.00), control1: pt(0.32, 0.32), control2: pt(-0.24, 0.68))
        }

        let head = CGMutablePath()
        let wing: CGFloat = 5.5
        head.move(to: CGPoint(x: cx - wing, y: endY - 6))
        head.addLine(to: CGPoint(x: cx, y: endY))
        head.addLine(to: CGPoint(x: cx + wing, y: endY - 6))

        DotistMotion.disableActions {
            trailLayer.frame = bounds
            trailLayer.path = path
            trailLayer.isHidden = false
            arrowHeadLayer.frame = bounds
            arrowHeadLayer.path = head
            arrowHeadLayer.isHidden = false
        }
        updateTrailColors()
    }
}
