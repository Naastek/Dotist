import AppKit
import Combine

/// Pure AppKit draggable date-filter button: dragging moves the window, clicking selects the filter.
@MainActor
final class DraggableFilterButtonView: FlippedView {
    let filterID: String
    var title: String { didSet { refresh() } }
    var selected: Bool {
        didSet {
            if selected != oldValue {
                motion.setSelected(selected, reduceMotion: DotistMotion.shouldReduceMotion)
                refresh()
            }
        }
    }
    var language: String { didSet { refresh() } }
    var distance: Int { didSet { refresh() } }
    var choose: () -> Void

    private let labelView = DateFilterInkLabelView()
    private let motion: DateFilterSelectionMotion
    private var hovered = false
    private var trackingArea: NSTrackingArea?
    private var downPoint: (mouse: NSPoint, origin: NSPoint)?
    private var draggedWindow = false
    private var typographyObserver: AnyCancellable?

    init(id: String, title: String, selected: Bool, language: String, distance: Int = 0, choose: @escaping () -> Void) {
        self.filterID = id
        self.title = title
        self.selected = selected
        self.language = language
        self.distance = distance
        self.choose = choose
        self.motion = DateFilterSelectionMotion(selected: selected)
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(labelView)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityIdentifier("date-filter:\(id)")

        motion.onFractionChanged = { [weak self] fraction in
            self?.labelView.fraction = fraction
        }
        motion.appear(selected: selected)
        refresh()

        typographyObserver = DotistTypography.shared.$preferences.dropFirst().sink { [weak self] _ in
            self?.refresh()
        }
    }

    required init?(coder: NSCoder) { nil }
    isolated deinit { motion.stop() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func accessibilityPerformPress() -> Bool {
        choose()
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        refresh()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        refresh()
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        downPoint = (window.convertPoint(toScreen: event.locationInWindow), window.frame.origin)
        draggedWindow = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let downPoint, let window else { return }
        let current = window.convertPoint(toScreen: event.locationInWindow)
        let dx = current.x - downPoint.mouse.x
        let dy = current.y - downPoint.mouse.y
        guard draggedWindow || hypot(dx, dy) > 4 else { return }
        draggedWindow = true
        window.setFrameOrigin(NSPoint(x: downPoint.origin.x + dx, y: downPoint.origin.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        guard downPoint != nil else { return }
        downPoint = nil
        let wasDragged = draggedWindow
        draggedWindow = false
        if !wasDragged, bounds.contains(convert(event.locationInWindow, from: nil)) {
            choose()
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 49 {
            choose()
            return
        }
        super.keyDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        refresh()
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        refresh()
        return ok
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: TaskDateFilterMetrics.slotWidth(title: title, language: language), height: TaskDateFilterMetrics.rowHeight)
    }

    override func layout() {
        super.layout()
        labelView.frame = bounds
    }

    func refresh() {
        let focused = window?.firstResponder === self
        let increasedContrast = DotistDesign.increasedContrast(effectiveAppearance)
        let voiceOver = NSWorkspace.shared.isVoiceOverEnabled
        let regularOpacity = TaskDateFilterMetrics.opacity(
            distance: distance,
            hovered: hovered,
            focused: focused,
            increasedContrast: increasedContrast,
            voiceOver: voiceOver
        )
        labelView.title = title
        labelView.language = language
        labelView.regularColor = focused ? DotistDesign.accent : (hovered ? DotistDesign.muted : DotistDesign.faint)
        labelView.selectedColor = focused ? DotistDesign.accent : DotistDesign.ink
        labelView.regularOpacity = CGFloat(regularOpacity)
        labelView.fraction = motion.fraction
        setAccessibilityLabel(title)
        setAccessibilitySelected(selected)
        invalidateIntrinsicContentSize()
    }
}
