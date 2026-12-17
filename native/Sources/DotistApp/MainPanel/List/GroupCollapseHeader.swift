import AppKit
import Combine

/// Pure AppKit collapsible group header row hosting GroupHeaderInkView + smooth chevron rotation.
@MainActor
final class GroupCollapseHeaderView: FlippedView {
    let inkView = GroupHeaderInkView()
    private let motion: DisclosureMotion
    private let ownsMotion: Bool
    private let emptyMotion: DisclosureMotion
    private var title: String
    private var language: String
    private var collapsed: Bool
    private var hovered: Bool
    private var empty: Bool
    var onToggle: () -> Void
    var onContextMenu: ((NSEvent, NSView) -> Void)?
    private var typographyObserver: AnyCancellable?

    init(
        title: String,
        language: String,
        collapsed: Bool,
        hovered: Bool,
        empty: Bool = false,
        sharedMotion: DisclosureMotion? = nil,
        toggle: @escaping () -> Void
    ) {
        self.title = title
        self.language = language
        self.collapsed = collapsed
        self.hovered = hovered
        self.empty = empty
        self.onToggle = toggle
        self.emptyMotion = DisclosureMotion(expanded: !empty)
        if let sharedMotion {
            self.motion = sharedMotion
            self.ownsMotion = false
        } else {
            self.motion = DisclosureMotion(expanded: !collapsed)
            self.ownsMotion = true
        }
        super.init(frame: NSRect(x: 0, y: 0, width: 332, height: 32))
        addSubview(inkView)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)

        if ownsMotion {
            motion.onFractionChanged = { [weak self] _ in
                self?.syncInk()
            }
        }
        emptyMotion.onFractionChanged = { [weak self] _ in
            self?.syncInk()
        }
        syncInk()

        typographyObserver = DotistTypography.shared.$preferences.dropFirst().sink { [weak self] _ in
            self?.syncInk()
        }
    }

    required init?(coder: NSCoder) { nil }
    isolated deinit {
        if ownsMotion { motion.stop() }
        emptyMotion.stop()
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func accessibilityPerformPress() -> Bool {
        onToggle()
        return true
    }

    func configure(title: String, language: String, collapsed: Bool, hovered: Bool, empty: Bool, animateEmptyChange: Bool = true) {
        let collapsedChanged = self.collapsed != collapsed
        let emptyChanged = self.empty != empty
        self.title = title
        self.language = language
        self.collapsed = collapsed
        self.hovered = hovered
        self.empty = empty
        if collapsedChanged && ownsMotion {
            motion.setExpanded(!collapsed, reduceMotion: DotistMotion.shouldReduceMotion)
        }
        if emptyChanged {
            let reduce = !animateEmptyChange || DotistMotion.shouldReduceMotion || window?.isVisible != true
            emptyMotion.setExpanded(!empty, reduceMotion: reduce)
        } else if !animateEmptyChange {
            emptyMotion.setExpanded(!empty, reduceMotion: true)
        }
        syncInk()
    }

    func refreshDisclosureInk() {
        syncInk()
    }

    private func resolvedTitleColor() -> NSColor {
        let f = emptyMotion.fraction
        if f >= 0.999 { return DotistDesign.ink }
        if f <= 0.001 { return DotistDesign.faint }
        var blended: NSColor = DotistDesign.ink
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let from = DotistDesign.faint.usingColorSpace(.sRGB) ?? DotistDesign.faint
            let to = DotistDesign.ink.usingColorSpace(.sRGB) ?? DotistDesign.ink
            blended = from.blended(withFraction: f, of: to) ?? (f > 0.5 ? to : from)
        }
        return blended
    }

    private func syncInk() {
        let font = DotistDesign.nativeFont(15, weight: .semibold, serif: false, language: language)
        let color = resolvedTitleColor()
        inkView.configure(
            title: title,
            font: font,
            symbol: collapsed ? "chevron.right" : "chevron.down",
            showsChevron: hovered || collapsed || motion.fraction < 1,
            titleColor: color,
            disclosureProgress: motion.fraction
        )
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h: CGFloat = 30
        let maxW = max(0, bounds.width - 28)
        let ideal = inkView.intrinsicContentSize
        inkView.frame = CGRect(x: 0, y: (bounds.height - h) / 2, width: min(ideal.width, maxW), height: h)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            onContextMenu?(event, self)
            return
        }
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onToggle()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onContextMenu?(event, self)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 49 {
            onToggle()
            return
        }
        super.keyDown(with: event)
    }
}
