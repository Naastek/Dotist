import AppKit
import Combine
import QuartzCore

/// Pure AppKit horizontal segmented / typographic tab switcher.
/// - `.glassSlider`: Concentric Liquid Glass pill slider for primary view switchers (e.g. 日历 / 看板 / 甘特).
/// - `.typographic`: Clean weight & contrast hierarchy for secondary scale/sort switchers (no underlines).
@MainActor
final class DotistTabBarView: FlippedView {
    enum Style {
        case glassSlider
        case typographic
    }

    var options: [(String, String)] = [] { didSet { rebuild() } }
    var selection: String = "" { didSet { if selection != oldValue { updateSelectionState(animated: true) } } }
    var language: String = "en" { didSet { if language != oldValue { updateSelectionState(animated: false) } } }
    var style: Style = .glassSlider { didSet { if style != oldValue { updateSelectionState(animated: false) } } }
    var onSelect: ((String) -> Void)?

    private var buttons: [DotistTabButton] = []
    private let trackLayer = CALayer()
    private let sliderLayer = CALayer()
    private var hasPositionedIndicator = false
    private var pressedOptionID: String?
    private var typographyObserver: AnyCancellable?
    private var workspaceObserver: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(false)
        trackLayer.cornerCurve = .continuous
        layer?.addSublayer(trackLayer)
        sliderLayer.cornerCurve = .continuous
        sliderLayer.borderWidth = 0.5
        sliderLayer.shadowOffset = CGSize(width: 0, height: -1)
        sliderLayer.shadowRadius = 3.5
        layer?.addSublayer(sliderLayer)
        typographyObserver = DotistTypography.shared.$preferences.dropFirst().sink { [weak self] _ in
            self?.updateSelectionState(animated: false)
        }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateSelectionState(animated: false) }
        }
    }

    required init?(coder: NSCoder) { nil }

    isolated deinit {
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSelectionState(animated: false)
    }

    private func rebuild() {
        buttons.forEach { $0.removeFromSuperview() }
        buttons.removeAll()
        hasPositionedIndicator = false
        for (index, option) in options.enumerated() {
            let button = DotistTabButton(id: option.0, title: option.1)
            button.tag = index
            button.onSelect = { [weak self] id in
                guard let self else { return }
                self.selection = id
                self.onSelect?(id)
            }
            button.onMove = { [weak self] delta in
                self?.moveSelection(by: delta)
            }
            button.onHoverChanged = { [weak self] in
                self?.updateButtonColorsOnly()
            }
            button.onPressChanged = { [weak self] id, pressed in
                guard let self else { return }
                self.pressedOptionID = pressed ? id : (self.pressedOptionID == id ? nil : self.pressedOptionID)
                self.updateButtonFeedbackChrome()
                self.updateSlider(animated: true, pressTransition: true)
            }
            addSubview(button)
            buttons.append(button)
        }
        updateSelectionState(animated: false)
        needsLayout = true
        invalidateIntrinsicContentSize()
    }

    private func moveSelection(by delta: Int) {
        guard let index = options.firstIndex(where: { $0.0 == selection }) else { return }
        let next = index + delta
        guard options.indices.contains(next) else { return }
        selection = options[next].0
        onSelect?(selection)
        window?.makeFirstResponder(buttons[next])
    }

    /// Strict concentric pill geometry when style == .glassSlider:
    /// outer pill height = 34 (R = 17), uniform inset P = 3 -> inner slider height = 28 (R = 14 = 17 - 3).
    private var trackInset: CGFloat { style == .glassSlider ? 3 : 0 }
    private var itemPaddingX: CGFloat { style == .glassSlider ? 14 : 2 }
    private var itemSpacing: CGFloat { style == .glassSlider ? 2 : 14 }
    private var itemFontSize: CGFloat { style == .glassSlider ? 13.5 : 12.5 }

    private var isUpdatingSelection = false

    /// Lightweight hover update that recolors tab labels without invalidating intrinsic
    /// content size or forcing a parent window layout pass.
    private func updateButtonColorsOnly() {
        for (index, button) in buttons.enumerated() where options.indices.contains(index) {
            let (id, title) = options[index]
            let isSelected = id == selection
            let weight: NSFont.Weight = isSelected ? .semibold : .regular
            let font = DotistDesign.textFont(itemFontSize, weight: weight, language: language)
            let isFocused = window?.firstResponder === button
            let color: NSColor
            if isFocused {
                color = DotistDesign.accent
            } else if isSelected {
                color = DotistDesign.ink
            } else if button.isHovered {
                color = style == .glassSlider ? DotistDesign.ink : DotistDesign.muted
            } else {
                color = style == .glassSlider ? DotistDesign.muted : DotistDesign.faint
            }
            button.attributedTitle = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: color])
        }
    }

    private func updateSelectionState(animated: Bool = false) {
        for (index, button) in buttons.enumerated() where options.indices.contains(index) {
            let (id, title) = options[index]
            let isSelected = id == selection
            let weight: NSFont.Weight = isSelected ? .semibold : .regular
            let font = DotistDesign.textFont(itemFontSize, weight: weight, language: language)
            let isFocused = window?.firstResponder === button
            let color: NSColor
            if isFocused {
                color = DotistDesign.accent
            } else if isSelected {
                color = DotistDesign.ink
            } else if button.isHovered {
                color = style == .glassSlider ? DotistDesign.ink : DotistDesign.muted
            } else {
                color = style == .glassSlider ? DotistDesign.muted : DotistDesign.faint
            }
            button.attributedTitle = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: color])
            button.setAccessibilitySelected(isSelected)
            button.sizeToFit()
        }
        needsLayout = true
        invalidateIntrinsicContentSize()
        isUpdatingSelection = true
        layout()
        isUpdatingSelection = false
        updateButtonFeedbackChrome()
        updateSlider(animated: animated && hasPositionedIndicator)
    }

    private func updateButtonFeedbackChrome() {
        let isDark = DotistColorScheme.from(effectiveAppearance) == .dark
        let solid = DotistButtonFeedback.isSolidSurface(appearance: effectiveAppearance)
        let concentricRadius = max(0, bounds.height / 2 - trackInset)
        for button in buttons {
            let isSelected = button.optionID == selection
            let showUnselectedChrome = style == .glassSlider && !isSelected
            let state: DotistButtonFeedback.InteractionState
            if showUnselectedChrome && button.isPressed {
                state = .press
            } else if showUnselectedChrome && button.isHovered {
                state = .hover
            } else {
                state = .rest
            }
            let spec = DotistButtonFeedback.resolve(state: state, isDark: isDark, solid: solid, style: .subtle)
            button.applyFeedback(
                spec: spec,
                cornerRadius: min(concentricRadius, button.bounds.height / 2),
                appearance: effectiveAppearance,
                animated: window?.isVisible == true && !DotistMotion.shouldReduceMotion
            )
        }
    }

    override func layout() {
        super.layout()
        let inset = trackInset
        let h: CGFloat = max(24, bounds.height - inset * 2)
        var x: CGFloat = inset
        for button in buttons {
            let w = ceil(button.intrinsicContentSize.width) + itemPaddingX * 2
            button.frame = CGRect(x: x, y: inset, width: w, height: h)
            x += w + itemSpacing
        }
        DotistMotion.disableActions {
            if style == .glassSlider {
                let isDark = DotistColorScheme.from(effectiveAppearance) == .dark
                let solid = DotistButtonFeedback.isSolidSurface(appearance: effectiveAppearance)
                trackLayer.isHidden = false
                trackLayer.frame = bounds
                trackLayer.cornerRadius = bounds.height / 2
                if solid {
                    trackLayer.backgroundColor = (isDark
                        ? NSColor(srgbRed: 0.16, green: 0.16, blue: 0.18, alpha: 1.0)
                        : NSColor(srgbRed: 0.88, green: 0.89, blue: 0.91, alpha: 1.0)).cgColor
                    trackLayer.borderColor = DotistDesign.resolve(DotistDesign.rule, in: effectiveAppearance)
                    trackLayer.borderWidth = 1.0
                } else {
                    trackLayer.backgroundColor = (isDark
                        ? NSColor.black.withAlphaComponent(0.24)
                        : NSColor.black.withAlphaComponent(0.055)).cgColor
                    trackLayer.borderColor = NSColor.clear.cgColor
                    trackLayer.borderWidth = 0
                }
            } else {
                trackLayer.isHidden = true
            }
        }
        if !isUpdatingSelection {
            updateButtonFeedbackChrome()
            updateSlider(animated: false)
        }
        if !buttons.isEmpty { hasPositionedIndicator = true }
    }

    private func updateSlider(animated: Bool, pressTransition: Bool = false) {
        guard style == .glassSlider,
              let index = options.firstIndex(where: { $0.0 == selection }),
              buttons.indices.contains(index) else {
            DotistMotion.disableActions { sliderLayer.opacity = 0 }
            return
        }
        let targetBtn = buttons[index]
        let targetFrame = targetBtn.frame
        let isDark = DotistColorScheme.from(effectiveAppearance) == .dark
        let solid = DotistButtonFeedback.isSolidSurface(appearance: effectiveAppearance)
        let isSliderPressed = pressedOptionID == selection

        let fillColor: CGColor
        let borderColor: CGColor
        let borderWidth: CGFloat
        if solid {
            if isSliderPressed {
                fillColor = (isDark
                    ? NSColor(srgbRed: 0.34, green: 0.34, blue: 0.38, alpha: 1.0)
                    : NSColor(srgbRed: 0.96, green: 0.96, blue: 0.98, alpha: 1.0)).cgColor
                borderColor = (isDark ? NSColor.white.withAlphaComponent(0.45) : NSColor.black.withAlphaComponent(0.28)).cgColor
                borderWidth = 1.0
            } else {
                fillColor = (isDark
                    ? NSColor(srgbRed: 0.28, green: 0.28, blue: 0.32, alpha: 1.0)
                    : NSColor.white).cgColor
                borderColor = (isDark ? NSColor.white.withAlphaComponent(0.32) : NSColor.black.withAlphaComponent(0.18)).cgColor
                borderWidth = 0.75
            }
        } else if isSliderPressed {
            fillColor = (isDark ? NSColor.white.withAlphaComponent(0.34) : NSColor.white.withAlphaComponent(1.0)).cgColor
            borderColor = (isDark ? NSColor.white.withAlphaComponent(0.46) : NSColor.white.withAlphaComponent(0.96)).cgColor
            borderWidth = 0.75
        } else {
            fillColor = (isDark ? NSColor.white.withAlphaComponent(0.22) : NSColor.white.withAlphaComponent(0.96)).cgColor
            borderColor = (isDark ? NSColor.white.withAlphaComponent(0.26) : NSColor.black.withAlphaComponent(0.07)).cgColor
            borderWidth = 0.5
        }
        let shadowColor = NSColor.black.cgColor
        let shadowOpacity: Float = solid ? 0 : (isDark ? (isSliderPressed ? 0.42 : 0.34) : (isSliderPressed ? 0.18 : 0.14))
        let concentricRadius = max(0, bounds.height / 2 - trackInset)
        let targetTransform = isSliderPressed
            ? CATransform3DMakeScale(DotistButtonFeedback.defaultPressScale, DotistButtonFeedback.defaultPressScale, 1)
            : CATransform3DIdentity

        let apply = {
            self.sliderLayer.opacity = 1
            self.sliderLayer.backgroundColor = fillColor
            self.sliderLayer.borderColor = borderColor
            self.sliderLayer.borderWidth = borderWidth
            self.sliderLayer.shadowColor = shadowColor
            self.sliderLayer.shadowOpacity = shadowOpacity
            self.sliderLayer.transform = CATransform3DIdentity
            self.sliderLayer.frame = targetFrame
            self.sliderLayer.cornerRadius = min(concentricRadius, targetFrame.height / 2)
            self.sliderLayer.transform = targetTransform
        }
        if animated && !DotistMotion.shouldReduceMotion && window?.isVisible == true {
            let duration: TimeInterval = pressTransition
                ? (isSliderPressed ? DotistButtonFeedback.pressInDuration : DotistButtonFeedback.releaseDuration)
                : 0.18
            CATransaction.begin()
            CATransaction.setAnimationDuration(duration)
            CATransaction.setAnimationTimingFunction(DotistMotion.snappyEaseOut)
            apply()
            CATransaction.commit()
        } else {
            DotistMotion.disableActions(apply)
        }
    }

    override var intrinsicContentSize: NSSize {
        let total = buttons.reduce(CGFloat(0)) { $0 + ceil($1.intrinsicContentSize.width) + itemPaddingX * 2 }
            + CGFloat(max(0, buttons.count - 1)) * itemSpacing
            + trackInset * 2
        return NSSize(width: total, height: style == .glassSlider ? 34 : 28)
    }

    private final class DotistTabButton: NSButton {
        let optionID: String
        var onSelect: ((String) -> Void)?
        var onMove: ((Int) -> Void)?
        var onHoverChanged: (() -> Void)?
        var onPressChanged: ((String, Bool) -> Void)?
        private(set) var isHovered = false
        private(set) var isPressed = false
        private var trackingArea: NSTrackingArea?
        private let feedbackLayer = CALayer()

        init(id: String, title: String) {
            self.optionID = id
            super.init(frame: .zero)
            wantsLayer = true
            self.title = title
            isBordered = false
            focusRingType = .none
            setButtonType(.momentaryChange)
            target = self
            action = #selector(clicked)

            feedbackLayer.cornerCurve = .continuous
            feedbackLayer.backgroundColor = NSColor.clear.cgColor
            feedbackLayer.borderColor = NSColor.clear.cgColor
            layer?.insertSublayer(feedbackLayer, at: 0)
        }

        required init?(coder: NSCoder) { nil }
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func layout() {
            super.layout()
            DotistMotion.disableActions { feedbackLayer.frame = bounds }
        }

        func applyFeedback(spec: DotistButtonFeedback.VisualSpec, cornerRadius: CGFloat, appearance: NSAppearance, animated: Bool) {
            let fill = DotistDesign.resolve(spec.fill, in: appearance)
            let border = DotistDesign.resolve(spec.borderColor, in: appearance)
            let apply = {
                self.feedbackLayer.frame = self.bounds
                self.feedbackLayer.cornerRadius = cornerRadius
                self.feedbackLayer.backgroundColor = fill
                self.feedbackLayer.borderColor = border
                self.feedbackLayer.borderWidth = spec.borderWidth
            }
            if animated {
                CATransaction.begin()
                CATransaction.setAnimationDuration(isPressed ? DotistButtonFeedback.pressInDuration : DotistButtonFeedback.releaseDuration)
                CATransaction.setAnimationTimingFunction(DotistMotion.snappyEaseOut)
                apply()
                CATransaction.commit()
            } else {
                DotistMotion.disableActions(apply)
            }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            isHovered = true
            onHoverChanged?()
        }

        override func mouseExited(with event: NSEvent) {
            isHovered = false
            onHoverChanged?()
        }

        override func mouseDown(with event: NSEvent) {
            isPressed = true
            onPressChanged?(optionID, true)
            super.mouseDown(with: event)
            isPressed = false
            onPressChanged?(optionID, false)
        }

        @objc private func clicked() {
            window?.makeFirstResponder(self)
            onSelect?(optionID)
        }

        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 123: onMove?(-1)
            case 124: onMove?(1)
            case 36, 49: onSelect?(optionID)
            default: super.keyDown(with: event)
            }
        }
    }
}
