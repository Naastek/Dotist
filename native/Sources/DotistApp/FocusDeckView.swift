import AppKit
import DotistCore
import QuartzCore

/// Full-bleed translucent Liquid Glass focus bookmark band (Direction 2 / Tot aesthetic).
/// Renders directly over the panel's native glass surface with zero nested card boxes,
/// zero secondary corner radii, and zero capsule badges: just an edge-to-edge whisper tint,
/// razor-thin top/bottom hairlines, a checkmark aligned to the outer left spine,
/// and borderless bamboo-green "专注中" text on the right.
@MainActor
final class FocusDeckView: FlippedView {
    var onComplete: ((DotistTask) -> Void)?
    var onJump: ((DotistTask) -> Void)?
    var onClearFocus: (() -> Void)?

    private let washLayer = CALayer()
    private let topHairline = CALayer()
    private let bottomHairline = CALayer()

    private let checkmark = TaskCheckmarkView()
    private let jumpButton = DotistPlainButton()
    private let titleLabel = OpticalTextView(title: "", size: 13, weight: .medium, language: "en", color: DotistDesign.ink)
    private let statusButton = DotistPlainButton()
    private let statusLabel = OpticalTextView(title: "", size: 11.5, weight: .medium, language: "en", color: DotistDesign.accent)

    private var activeTask: DotistTask?
    private static let bandHeight: CGFloat = 44
    private static let bottomSpacing: CGFloat = 6

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        setAccessibilityIdentifier("panel-focus-deck")

        layer?.addSublayer(washLayer)
        layer?.addSublayer(topHairline)
        layer?.addSublayer(bottomHairline)

        checkmark.depth = 0
        checkmark.completed = false
        checkmark.emphasized = true
        checkmark.setAccessibilityIdentifier("panel-focus-complete")
        addSubview(checkmark)

        jumpButton.title = ""
        jumpButton.feedbackStyle = .none
        jumpButton.addSubview(titleLabel)
        jumpButton.setAccessibilityIdentifier("panel-focus-jump")
        addSubview(jumpButton)

        statusButton.title = ""
        statusButton.feedbackStyle = .none
        statusButton.pressScale = 1.0
        statusButton.pressedCornerRadius = 6
        statusButton.feedbackOutset = CGSize(width: 6, height: 2)
        statusButton.hoverBackground = DotistDesign.accent.withAlphaComponent(0.10)
        statusButton.pressedBackground = DotistDesign.accent.withAlphaComponent(0.16)
        statusButton.addSubview(statusLabel)
        statusButton.setAccessibilityIdentifier("panel-focus-clear")
        addSubview(statusButton)
    }

    required init?(coder: NSCoder) { nil }

    var requiredHeight: CGFloat {
        activeTask == nil ? 0 : (Self.bandHeight + Self.bottomSpacing)
    }

    func update(activeFocusedTask: DotistTask?, model: AppModel) {
        activeTask = activeFocusedTask
        guard let task = activeFocusedTask else {
            needsLayout = true
            return
        }

        let children = model.children(of: task)
        checkmark.completed = task.completed
        checkmark.childrenCompleted = children.map(\.completed)
        checkmark.emphasized = true
        checkmark.setAccessibilityLabel(model.text("完成聚焦任务"))
        checkmark.toolTip = model.text("完成聚焦任务")
        checkmark.onToggle = { [weak self] in
            self?.onComplete?(task)
        }

        let cleanTitle = BubbleContent.clean(task.title) ?? model.text("未命名任务")
        titleLabel.title = cleanTitle
        titleLabel.language = model.language
        jumpButton.toolTip = cleanTitle
        jumpButton.setAccessibilityLabel(cleanTitle)
        jumpButton.onAction = { [weak self] in
            self?.onJump?(task)
        }

        statusLabel.title = model.text("专注中")
        statusLabel.language = model.language
        statusLabel.textColor = DotistDesign.accent
        statusButton.toolTip = model.text("取消当前聚焦")
        statusButton.setAccessibilityLabel(model.text("取消当前聚焦"))
        statusButton.onAction = { [weak self] in
            self?.onClearFocus?()
        }

        refreshAppearance()
        needsLayout = true
        layout()
    }

    func refreshAppearance() {
        let isDark = DotistColorScheme.from(effectiveAppearance) == .dark
        let solid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast

        let washColor: CGColor
        if solid {
            washColor = DotistDesign.resolve(DotistDesign.accent, opacity: isDark ? 0.16 : 0.09, in: effectiveAppearance)
        } else {
            // Whisper translucent bamboo wash that preserves the native Liquid Glass refraction beneath.
            washColor = DotistDesign.resolve(DotistDesign.accent, opacity: isDark ? 0.12 : 0.068, in: effectiveAppearance)
        }
        let topLineColor = DotistDesign.resolve(DotistDesign.accent, opacity: isDark ? 0.22 : 0.14, in: effectiveAppearance)
        let bottomLineColor = DotistDesign.resolve(DotistDesign.accent, opacity: isDark ? 0.18 : 0.11, in: effectiveAppearance)

        DotistMotion.disableActions {
            washLayer.backgroundColor = washColor
            topHairline.backgroundColor = topLineColor
            bottomHairline.backgroundColor = bottomLineColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        guard w > 0, activeTask != nil else { return }

        let bandH = Self.bandHeight
        let lineH: CGFloat = 0.5
        DotistMotion.disableActions {
            washLayer.frame = CGRect(x: 0, y: 0, width: w, height: bandH)
            topHairline.frame = CGRect(x: 0, y: 0, width: w, height: lineH)
            bottomHairline.frame = CGRect(x: 0, y: bandH - lineH, width: w, height: lineH)
        }

        // Align checkmark cleanly to the panel's outer left spine (TaskRowMetrics.inset = 16).
        let checkSize: CGFloat = 16
        let checkX = TaskRowMetrics.inset
        checkmark.frame = CGRect(x: checkX, y: (bandH - checkSize) / 2, width: checkSize, height: checkSize)

        let statusW = ceil(statusLabel.intrinsicContentSize.width)
        let statusH: CGFloat = 20
        statusButton.frame = CGRect(x: w - TaskRowMetrics.inset - statusW, y: (bandH - statusH) / 2, width: statusW, height: statusH)
        statusLabel.frame = statusButton.bounds

        let titleX = TaskRowMetrics.textX(0)
        let titleW = max(32, statusButton.frame.minX - 10 - titleX)
        jumpButton.frame = CGRect(x: titleX, y: 0, width: titleW, height: bandH)
        titleLabel.frame = CGRect(x: 0, y: (bandH - 20) / 2, width: titleW, height: 20)
    }
}
