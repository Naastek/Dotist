import AppKit
import Combine
import CoreText
import DotistCore
import QuartzCore

/// Informational bubble labels rendered via CoreText using exact ink bounds.
final class BubbleTextView: NSView {
    var lines: [NSAttributedString] = [] { didSet { needsDisplay = true } }
    var centered = false { didSet { needsDisplay = true } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 0, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.textMatrix = .identity
        context.textPosition = .zero
        let runs = lines.compactMap { text -> (CTLine, CGRect)? in
            guard text.length > 0 else { return nil }
            let full = CTLineCreateWithAttributedString(text)
            let token = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: text.attributes(at: 0, effectiveRange: nil)))
            let line = CTLineGetTypographicBounds(full, nil, nil, nil) > bounds.width
                ? CTLineCreateTruncatedLine(full, bounds.width, .end, token) ?? token : full
            let ink = CTLineGetImageBounds(line, context)
            return ink.isEmpty || ink.isNull ? nil : (line, ink)
        }
        let gap: CGFloat = 6
        let height = runs.reduce(CGFloat(0)) { $0 + $1.1.height } + CGFloat(max(0, runs.count - 1)) * gap
        var top = bounds.midY + height / 2
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let haloColor = isDark
            ? CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.36)
            : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.32)
        context.setShadow(offset: .zero, blur: 1.5, color: haloColor)
        for (line, ink) in runs {
            context.textPosition = CGPoint(x: centered ? bounds.midX - ink.midX : 0, y: top - ink.maxY)
            CTLineDraw(line, context)
            top -= ink.height + gap
        }
    }
}

/// Pure AppKit floating bubble & hover strip view (replaces SwiftUI FloatingBubble).
@MainActor
final class FloatingBubbleView: FlippedView {
    let model: AppModel
    let motion: PanelMotion
    let groupName: String?
    let contextMenuHandler: (NSEvent, NSView) -> Void

    var details: BubbleContent { didSet { updateContent() } }
    var reveal: CGFloat = 0 { didSet { if abs(reveal - oldValue) > 0.0001 { updateLayout() } } }
    var extra: CGFloat = 0 { didSet { if abs(extra - oldValue) > 0.0001 { updateLayout() } } }
    var filter: [String] = [] { didSet { if filter != oldValue { updateContent() } } }
    var onPressChanged: ((Bool) -> Void)?

    private let detailClipView = FlippedView()
    private let detailTextView = BubbleTextView()
    private let filterTextView = BubbleTextView()
    private let countTextView = BubbleTextView()
    let pointerView = BubblePointerView()
    private var typographyObserver: AnyCancellable?

    init(
        model: AppModel,
        motion: PanelMotion,
        details: BubbleContent,
        groupName: String?,
        contextMenu: @escaping (NSEvent, NSView) -> Void
    ) {
        self.model = model
        self.motion = motion
        self.details = details
        self.groupName = groupName
        self.contextMenuHandler = contextMenu
        super.init(frame: .zero)
        wantsLayer = true

        detailClipView.wantsLayer = true
        detailClipView.layer?.masksToBounds = true
        detailClipView.addSubview(detailTextView)
        addSubview(detailClipView)
        addSubview(filterTextView)

        countTextView.wantsLayer = true
        countTextView.centered = true
        addSubview(countTextView)

        configurePointer()
        addSubview(pointerView)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        updateContent()

        typographyObserver = DotistTypography.shared.$preferences.dropFirst().sink { [weak self] _ in
            self?.updateContent()
        }
    }

    required init?(coder: NSCoder) { nil }

    override func accessibilityPerformPress() -> Bool {
        motion.toggleBubble()
        return true
    }

    private func configurePointer() {
        pointerView.action = { [weak self] in
            guard let self, self.motion.environment.pointerEventsEnabled else { return }
            self.motion.toggleBubble()
        }
        pointerView.drag = { [weak self] in
            guard let self, self.motion.environment.pointerEventsEnabled else { return }
            self.motion.beginBubbleDrag()
        }
        pointerView.hover = { [weak self] active in
            guard let self, self.motion.environment.pointerEventsEnabled else { return }
            self.motion.setHover(active)
        }
        pointerView.contextMenu = { [weak self] event, view in
            guard let self, self.motion.environment.pointerEventsEnabled else { return }
            self.contextMenuHandler(event, view)
        }
        pointerView.dragEnd = { [weak self] in
            guard let self, self.motion.environment.pointerEventsEnabled else { return }
            self.motion.finishBubbleMove()
        }
        pointerView.preparePress = { [weak self] in
            self?.motion.prepareExpansionOnPress()
        }
        pointerView.cancelPress = { [weak self] in
            self?.motion.cancelExpansionOnPress()
        }
        pointerView.pressChanged = { [weak self] pressed in
            guard let self else { return }
            self.applyBubblePressScale(pressed)
            self.onPressChanged?(pressed)
        }
    }

    private func applyBubblePressScale(_ pressed: Bool) {
        guard let countLayer = countTextView.layer else { return }
        let targetTransform: CATransform3D
        if pressed && countTextView.bounds.width > 1 && countTextView.bounds.height > 1 {
            var t = CATransform3DIdentity
            t = CATransform3DTranslate(t, countTextView.bounds.midX, countTextView.bounds.midY, 0)
            t = CATransform3DScale(t, DotistButtonFeedback.defaultPressScale, DotistButtonFeedback.defaultPressScale, 1)
            t = CATransform3DTranslate(t, -countTextView.bounds.midX, -countTextView.bounds.midY, 0)
            targetTransform = t
        } else {
            targetTransform = CATransform3DIdentity
        }
        if DotistMotion.shouldReduceMotion || window?.isVisible != true {
            DotistMotion.disableActions { countLayer.transform = targetTransform }
        } else {
            CATransaction.begin()
            CATransaction.setAnimationDuration(pressed ? DotistButtonFeedback.pressInDuration : DotistButtonFeedback.releaseDuration)
            CATransaction.setAnimationTimingFunction(DotistMotion.snappyEaseOut)
            countLayer.transform = targetTransform
            CATransaction.commit()
        }
    }

    private func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, serif: Bool = false, color: NSColor) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: DotistDesign.nativeFont(size, weight: weight, serif: serif, language: model.language),
            .foregroundColor: color
        ])
    }

    private var textLines: [NSAttributedString] {
        let displayTitle = (details.task == nil && filter.contains(details.title))
            ? model.text("没有待办")
            : details.title
        let title = label(displayTitle, size: 13, weight: .medium, color: DotistDesign.ink)
        let visibleGroup = details.group.flatMap { filter.contains($0) ? nil : $0 }
        let visibleDue = details.due
        guard visibleGroup != nil || visibleDue != nil else { return [title] }
        let metadata = NSMutableAttributedString(string: "")
        if let group = visibleGroup {
            metadata.append(label(group, size: 12, weight: .semibold, serif: true, color: DotistDesign.muted))
        }
        if visibleGroup != nil && visibleDue != nil {
            metadata.append(label(" · ", size: 12, color: DotistDesign.muted))
        }
        if let due = visibleDue {
            metadata.append(label(due, size: 12, color: DotistDesign.muted))
        }
        return [title, metadata]
    }

    func updateContent() {
        detailTextView.lines = textLines
        filterTextView.lines = filter.map { label($0, size: 12, color: DotistDesign.muted) }
        filterTextView.isHidden = filter.isEmpty || extra <= 0
        countTextView.lines = [label("\(details.remaining)", size: 20, weight: .semibold, color: DotistDesign.ink)]
        pointerView.isHidden = !motion.environment.pointerEventsEnabled

        let axLabel = groupName.map {
            model.text("展开分组 {name}").replacingOccurrences(of: "{name}", with: $0)
        } ?? (details.remaining > 0
            ? model.text("还有 {n} 件，点击展开").replacingOccurrences(of: "{n}", with: "\(details.remaining)")
            : model.text("全部完成，点击展开"))
        setAccessibilityLabel(axLabel)
        let axValue = motion.filterState?.isTodayAgenda == true ? model.todayCountLabel(details.remaining) : ""
        setAccessibilityValue(axValue)
        updateLayout()
    }

    override func layout() {
        super.layout()
        updateLayout()
    }

    func updateLayout() {
        let width = bounds.width
        let height: CGFloat = 48
        let onRight = motion.bubbleOnRight
        let clampedReveal = min(1, max(0, reveal))

        let clipWidth = max(0, width - 48)
        detailClipView.frame = CGRect(x: onRight ? 0 : 48, y: 0, width: clipWidth, height: height)

        let textWidth = max(0, width - 78 - extra)
        let rawFade = min(1, max(0, (clampedReveal - 0.24) / 0.62))
        let smoothFade = rawFade * rawFade * (3 - 2 * rawFade)
        let slideOffset = (1 - smoothFade) * 18 * (onRight ? 1 : -1)
        let baseX = onRight ? 12 : (18 + extra)
        detailTextView.frame = CGRect(x: baseX + slideOffset, y: 0, width: textWidth, height: height)
        detailClipView.alphaValue = smoothFade

        if !filter.isEmpty, extra > 0 {
            filterTextView.isHidden = false
            let fw = max(0, extra - 16)
            filterTextView.frame = CGRect(
                x: onRight ? max(0, width - 52 - fw) : 52,
                y: 0,
                width: fw,
                height: height
            )
        } else {
            filterTextView.isHidden = true
        }

        countTextView.frame = CGRect(x: onRight ? max(0, width - 48) : 0, y: 0, width: 48, height: height)
        pointerView.frame = bounds
    }
}
