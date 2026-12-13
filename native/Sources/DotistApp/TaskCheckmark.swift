import AppKit
import Combine
import QuartzCore

struct TaskProgressSegments {
    static func values(completed: [Bool]) -> [Bool] {
        guard completed.count > 12 else { return completed }
        let done = Int((Double(completed.filter { $0 }.count) / Double(completed.count) * 12).rounded())
        return (0..<12).map { $0 < done }
    }
}

/// Pure AppKit + CoreGraphics task completion circle with segmented subtask progress arcs.
final class TaskCheckmarkView: NSView {
    var depth: Int = 0 { didSet { if depth != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } } }
    var completed: Bool = false { didSet { if completed != oldValue { needsDisplay = true } } }
    var childrenCompleted: [Bool] = [] { didSet { if childrenCompleted != oldValue { needsDisplay = true } } }
    var emphasized: Bool = false { didSet { if emphasized != oldValue { needsDisplay = true } } }
    var onToggle: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func accessibilityPerformPress() -> Bool {
        onToggle?()
        return true
    }

    override var intrinsicContentSize: NSSize {
        let d = TaskRowMetrics.diameter(depth)
        return NSSize(width: d, height: d)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onToggle?()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let d = TaskRowMetrics.diameter(depth)
        let circleRect = CGRect(x: (bounds.width - d) / 2, y: (bounds.height - d) / 2, width: d, height: d)
        let center = CGPoint(x: circleRect.midX, y: circleRect.midY)
        let strokeWidth: CGFloat = 1.25
        let radius = d / 2 - strokeWidth / 2

        context.saveGState()
        defer { context.restoreGState() }

        if completed {
            context.setFillColor(DotistDesign.resolve(DotistDesign.accent, in: effectiveAppearance))
            context.fillEllipse(in: circleRect)

            let symbolSize: CGFloat = depth == 0 ? 9 : 7.5
            if let image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: symbolSize, weight: .heavy)) {
                let drawRect = CGRect(
                    x: center.x - image.size.width / 2,
                    y: center.y - image.size.height / 2,
                    width: image.size.width,
                    height: image.size.height
                )
                context.beginTransparencyLayer(in: drawRect, auxiliaryInfo: nil)
                image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                DotistDesign.paper.setFill()
                drawRect.fill(using: .sourceIn)
                context.endTransparencyLayer()
            }
        } else if childrenCompleted.isEmpty {
            let strokeColor = emphasized ? DotistDesign.accent : DotistDesign.checkStroke
            context.setStrokeColor(DotistDesign.resolve(strokeColor, in: effectiveAppearance))
            context.setLineWidth(strokeWidth)
            context.strokeEllipse(in: circleRect.insetBy(dx: strokeWidth / 2, dy: strokeWidth / 2))
        } else {
            let segments = TaskProgressSegments.values(completed: childrenCompleted)
            let step = (2 * CGFloat.pi) / CGFloat(segments.count)
            let gap: CGFloat = segments.count == 1 ? 0 : (8.0 * .pi / 180.0)
            context.setLineWidth(strokeWidth)
            context.setLineCap(.butt)
            for (index, isDone) in segments.enumerated() {
                let startAngle = -CGFloat.pi / 2 + CGFloat(index) * step + gap / 2
                let endAngle = -CGFloat.pi / 2 + CGFloat(index + 1) * step - gap / 2
                let color: NSColor
                if isDone {
                    color = DotistDesign.accent
                } else if emphasized {
                    color = DotistDesign.accent.withAlphaComponent(0.5)
                } else {
                    color = DotistDesign.checkStroke
                }
                context.setStrokeColor(DotistDesign.resolve(color, in: effectiveAppearance))
                context.beginPath()
                context.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
                context.strokePath()
            }
        }
    }
}

@MainActor final class TaskDragMotion: ObservableObject {
    @Published var location = CGPoint.zero
}
