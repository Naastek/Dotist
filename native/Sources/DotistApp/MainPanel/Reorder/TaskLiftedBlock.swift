import AppKit
import DotistCore
import QuartzCore

enum TaskLiftedSurfaceMetrics {
    static let horizontalInset: CGFloat = 10
    static let verticalInset: CGFloat = 1
}

/// Pure AppKit floating one-line lifted task block following the pointer during drag-reorder.
@MainActor
final class TaskLiftedBlockView: FlippedView {
    static let height: CGFloat = 32

    private let glassBackground = TransientGlassView()
    private let checkmark = TaskCheckmarkView()
    private let titleLabel = OpticalTextView(title: "", size: 13, weight: .regular, language: "en", color: DotistDesign.ink)
    private let badgeContainer = FlippedView()
    private let badgeLabel = OpticalTextView(title: "", size: 11, weight: .semibold, language: "en", color: DotistDesign.ink)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        glassBackground.cornerRadius = (Self.height + TaskLiftedSurfaceMetrics.verticalInset * 2) / 2
        glassBackground.wantsLayer = true
        glassBackground.layer?.shadowColor = NSColor.black.cgColor
        glassBackground.layer?.shadowRadius = 7
        glassBackground.layer?.shadowOffset = CGSize(width: 0, height: -2)
        addSubview(glassBackground)
        addSubview(checkmark)
        addSubview(titleLabel)

        badgeContainer.wantsLayer = true
        badgeContainer.layer?.cornerRadius = 9
        badgeContainer.layer?.cornerCurve = .continuous
        badgeContainer.addSubview(badgeLabel)
        badgeLabel.alignment = .center
        addSubview(badgeContainer)
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    func configure(drag: TaskListDrag?, location: CGPoint, model: AppModel, selected: Bool) {
        guard let drag, let row = drag.visibleBlock.first(where: { $0.task.id == drag.taskID }) else {
            isHidden = true
            return
        }
        isHidden = false
        updateLocation(location, drag: drag)
        let isDark = DotistColorScheme.from(effectiveAppearance) == .dark
        glassBackground.layer?.shadowOpacity = isDark ? 0.30 : 0.13
        glassBackground.updateAppearance()

        let depth = row.depth
        checkmark.depth = depth
        checkmark.completed = row.task.completed
        checkmark.childrenCompleted = model.children(of: row.task).map(\.completed)
        checkmark.emphasized = selected
        checkmark.frame = TaskRowLayout.circleFrame(in: bounds, depth: depth)

        let extraCount = drag.blockIDs.count - 1
        let badgeWidth: CGFloat
        if extraCount > 0 {
            badgeContainer.isHidden = false
            badgeLabel.title = "+\(extraCount)"
            badgeLabel.language = model.language
            badgeWidth = max(24, badgeLabel.intrinsicContentSize.width + 12)
            badgeContainer.frame = CGRect(x: bounds.width - badgeWidth, y: (Self.height - 18) / 2, width: badgeWidth, height: 18)
            badgeContainer.layer?.backgroundColor = DotistDesign.resolve(DotistDesign.surface, in: effectiveAppearance)
            badgeLabel.frame = badgeContainer.bounds
        } else {
            badgeContainer.isHidden = true
            badgeWidth = 0
        }

        let titleParts = model.tags(for: row.task)
        titleLabel.title = (titleParts?.tags.isEmpty ?? true) ? row.task.title : (titleParts?.text ?? row.task.title)
        titleLabel.language = model.language
        titleLabel.weight = selected ? .medium : .regular
        titleLabel.textColor = row.task.completed ? DotistDesign.faint : DotistDesign.ink
        titleLabel.strikethrough = row.task.completed
        let lead = TaskRowMetrics.textX(depth) - TaskRowMetrics.inset
        let trailing = badgeWidth > 0 ? badgeWidth + 8 : 0
        titleLabel.frame = CGRect(x: lead, y: (Self.height - 20) / 2, width: max(0, bounds.width - lead - trailing), height: 20)
    }

    /// Lightweight per-pixel position update during drag without re-resolving appearance, fonts, or child counts.
    func updateLocation(_ location: CGPoint, drag: TaskListDrag) {
        let x = drag.startFrame.minX + location.x - drag.startLocation.x
        let y = location.y - min(max(drag.startLocation.y - drag.startFrame.minY, 0), Self.height)
        let targetFrame = CGRect(x: x, y: y, width: drag.startFrame.width, height: Self.height)
        DotistMotion.disableActions {
            frame = targetFrame
            let glassRect = bounds.insetBy(
                dx: -TaskLiftedSurfaceMetrics.horizontalInset,
                dy: -TaskLiftedSurfaceMetrics.verticalInset
            )
            if glassBackground.frame != glassRect {
                glassBackground.frame = glassRect
            }
        }
    }
}
