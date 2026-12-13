import AppKit
import QuartzCore

/// Trailing fade mask over task titles when hover actions overlap the right edge.
enum TaskTitleFade {
    static func updateMask(
        _ maskLayer: CAGradientLayer,
        in bounds: CGRect,
        trailingActionWidth: CGFloat,
        metadataWidth: CGFloat
    ) {
        guard bounds.width > 0, bounds.height > 0, trailingActionWidth > 0 else {
            return
        }
        let width = max(1, bounds.width)
        let overlap = max(0, trailingActionWidth + (metadataWidth > 0 ? 4 : 0))
        let end = max(0, min(width, width - overlap))
        let start = max(0, end - 24)
        DotistMotion.disableActions {
            maskLayer.frame = bounds
            maskLayer.startPoint = CGPoint(x: 0, y: 0.5)
            maskLayer.endPoint = CGPoint(x: 1, y: 0.5)
            maskLayer.colors = [
                NSColor.black.cgColor,
                NSColor.black.cgColor,
                NSColor.clear.cgColor,
                NSColor.clear.cgColor
            ]
            maskLayer.locations = [
                0,
                NSNumber(value: Double(start / width)),
                NSNumber(value: Double(end / width)),
                1
            ]
        }
    }
}
