import AppKit
import CoreGraphics

/// Pure CoreGraphics layout geometry matching TaskRowMetrics for 5-level nested task rows.
enum TaskRowLayout {
    static func titleWidth(rowWidth: CGFloat, depth: Int, editing: Bool, metadataWidth: CGFloat) -> CGFloat {
        let lead = TaskRowMetrics.textX(depth) - TaskRowMetrics.inset
        let trailing = editing || metadataWidth == 0 ? 0 : metadataWidth + 8
        return max(0, rowWidth - lead - trailing)
    }

    static func rowHeight(depth: Int, titleHeight: CGFloat) -> CGFloat {
        TaskRowMetrics.height(depth, titleHeight: titleHeight)
    }

    static func circleFrame(in bounds: CGRect, depth: Int) -> CGRect {
        let d = TaskRowMetrics.diameter(depth)
        return CGRect(
            x: bounds.minX + TaskRowMetrics.circleX(depth) - TaskRowMetrics.inset,
            y: bounds.midY - d / 2,
            width: d,
            height: d
        )
    }

    static func titleFrame(in bounds: CGRect, depth: Int, titleWidth: CGFloat, titleHeight: CGFloat) -> CGRect {
        let lead = TaskRowMetrics.textX(depth) - TaskRowMetrics.inset
        return CGRect(
            x: bounds.minX + lead,
            y: bounds.midY - titleHeight / 2,
            width: titleWidth,
            height: titleHeight
        )
    }

    static func metadataFrame(in bounds: CGRect, metadataSize: CGSize) -> CGRect {
        CGRect(
            x: bounds.maxX - metadataSize.width,
            y: bounds.midY - metadataSize.height / 2,
            width: metadataSize.width,
            height: metadataSize.height
        )
    }
}
