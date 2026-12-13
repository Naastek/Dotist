import AppKit
import QuartzCore

/// Rounded L-shaped connector from parent checkmark to dragged nested placeholder.
enum TaskGhostConnector {
    static func cgPath(start: CGPoint, end: CGPoint) -> CGPath {
        let path = CGMutablePath()
        let corner = min(6, max(0, end.y - start.y) / 2, max(0, end.x - start.x) / 2)
        path.move(to: start)
        if corner > 0 {
            path.addLine(to: CGPoint(x: start.x, y: end.y - corner))
            path.addQuadCurve(to: CGPoint(x: start.x + corner, y: end.y), control: CGPoint(x: start.x, y: end.y))
        } else {
            path.addLine(to: CGPoint(x: start.x, y: end.y))
        }
        path.addLine(to: end)
        return path
    }
}

/// Core Animation CAShapeLayer host for the reorder parent connector.
final class TaskGhostConnectorView: FlippedView {
    private let shapeLayer = CAShapeLayer()
    private var currentStart: CGPoint?
    private var currentEnd: CGPoint?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        shapeLayer.fillColor = NSColor.clear.cgColor
        shapeLayer.lineWidth = 1
        shapeLayer.lineCap = .round
        shapeLayer.lineJoin = .round
        layer?.addSublayer(shapeLayer)
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        shapeLayer.strokeColor = DotistDesign.resolve(DotistDesign.rule, in: effectiveAppearance)
    }

    func update(start: CGPoint?, end: CGPoint?, animated: Bool) {
        guard let start, let end else {
            currentStart = nil
            currentEnd = nil
            DotistMotion.disableActions {
                shapeLayer.path = nil
                isHidden = true
            }
            return
        }
        isHidden = false
        let newPath = TaskGhostConnector.cgPath(start: start, end: end)
        let stroke = DotistDesign.resolve(DotistDesign.rule, in: effectiveAppearance)
        let shouldAnimate = animated && !DotistMotion.shouldReduceMotion && currentStart != nil && (currentStart != start || currentEnd != end)
        currentStart = start
        currentEnd = end

        DotistMotion.disableActions {
            shapeLayer.frame = bounds
            shapeLayer.strokeColor = stroke
        }
        if shouldAnimate, let oldPath = shapeLayer.path {
            let anim = CABasicAnimation(keyPath: "path")
            anim.fromValue = oldPath
            anim.toValue = newPath
            anim.duration = 0.16
            anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
            shapeLayer.add(anim, forKey: "connectorPath")
        }
        DotistMotion.disableActions {
            shapeLayer.path = newPath
        }
    }
}
