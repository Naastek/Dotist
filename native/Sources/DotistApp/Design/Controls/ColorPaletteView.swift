import AppKit
import DotistCore

/// Shared circular group color swatch palette view (used in toolbar popover, group manager, and settings).
@MainActor
final class DotistColorPaletteView: FlippedView {
    let model: AppModel
    var selected: DotistGroupColor { didSet { rebuild() } }
    var identifierPrefix: String
    var onChoose: (DotistGroupColor) -> Void

    init(model: AppModel, selected: DotistGroupColor, identifierPrefix: String, onChoose: @escaping (DotistGroupColor) -> Void) {
        self.model = model
        self.selected = selected
        self.identifierPrefix = identifierPrefix
        self.onChoose = onChoose
        super.init(frame: NSRect(x: 0, y: 0, width: 234, height: 24))
        setAccessibilityElement(false)
        rebuild()
    }

    required init?(coder: NSCoder) { nil }

    private func rebuild() {
        subviews.forEach { $0.removeFromSuperview() }
        let stride: CGFloat = 26
        for (index, color) in DotistGroupColor.allCases.enumerated() {
            let btn = ColorSwatchButton(color: color, selected: selected == color)
            btn.frame = CGRect(x: CGFloat(index) * stride, y: 0, width: 24, height: 24)
            let name = model.text(color.localizedNameKey)
            btn.toolTip = name
            btn.setAccessibilityLabel(name)
            btn.setAccessibilitySelected(selected == color)
            btn.setAccessibilityIdentifier("\(identifierPrefix)-\(color.rawValue)")
            btn.onAction = { [weak self] in
                self?.onChoose(color)
            }
            addSubview(btn)
        }
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: CGFloat(DotistGroupColor.allCases.count) * 26 - 2, height: 24)
    }

    final class ColorSwatchButton: DotistPlainButton {
        let swatchColor: DotistGroupColor
        let isSelectedSwatch: Bool
        private var noneSymbolView: OpticalSymbolView?

        init(color: DotistGroupColor, selected: Bool) {
            self.swatchColor = color
            self.isSelectedSwatch = selected
            super.init(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
            self.title = ""
            if color == .none {
                let sym = OpticalSymbolView(name: "circle.slash", size: 13, weight: .light, color: DotistDesign.faint)
                sym.frame = bounds
                sym.autoresizingMask = [.width, .height]
                addSubview(sym)
                noneSymbolView = sym
            }
            onHoverChange = { [weak self] hovering in
                guard let self else { return }
                self.noneSymbolView?.tintColor = hovering ? DotistDesign.ink : DotistDesign.faint
            }
        }

        required init?(coder: NSCoder) { nil }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            ctx.saveGState()
            defer { ctx.restoreGState() }
            if swatchColor != .none {
                let diameter: CGFloat = 14
                let circleRect = CGRect(x: (bounds.width - diameter) / 2, y: (bounds.height - diameter) / 2, width: diameter, height: diameter)
                let base = DotistTheme.swatch(swatchColor)
                let highlight = DotistTheme.mix(base, with: .white, by: 0.28)
                let colors = [
                    DotistDesign.resolve(highlight, in: effectiveAppearance),
                    DotistDesign.resolve(base, in: effectiveAppearance)
                ] as CFArray
                ctx.saveGState()
                ctx.addEllipse(in: circleRect)
                ctx.clip()
                if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.displayP3), colors: colors, locations: [0.0, 1.0]) {
                    ctx.drawLinearGradient(
                        gradient,
                        start: CGPoint(x: circleRect.midX, y: circleRect.minY),
                        end: CGPoint(x: circleRect.midX, y: circleRect.maxY),
                        options: []
                    )
                } else {
                    ctx.setFillColor(DotistDesign.resolve(base, in: effectiveAppearance))
                    ctx.fillEllipse(in: circleRect)
                }
                ctx.restoreGState()
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.32).cgColor)
                ctx.setLineWidth(0.5)
                ctx.strokeEllipse(in: circleRect.insetBy(dx: 0.25, dy: 0.25))
            }
            if isSelectedSwatch {
                let ringDiameter: CGFloat = 20
                let ringRect = CGRect(x: (bounds.width - ringDiameter) / 2, y: (bounds.height - ringDiameter) / 2, width: ringDiameter, height: ringDiameter)
                ctx.setStrokeColor(DotistDesign.resolve(DotistDesign.accent, in: effectiveAppearance))
                ctx.setLineWidth(1.75)
                ctx.strokeEllipse(in: ringRect)
            }
        }
    }
}

/// Popover wrapper around DotistColorPaletteView.
@MainActor
final class ColorPalettePopoverController: NSViewController {
    private let paletteView: DotistColorPaletteView

    init(model: AppModel, selected: DotistGroupColor, identifierPrefix: String, onChoose: @escaping (DotistGroupColor) -> Void) {
        self.paletteView = DotistColorPaletteView(model: model, selected: selected, identifierPrefix: identifierPrefix, onChoose: onChoose)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let size = paletteView.intrinsicContentSize
        let container = FlippedView(frame: NSRect(x: 0, y: 0, width: size.width + 24, height: size.height + 24))
        paletteView.frame = CGRect(x: 12, y: 12, width: size.width, height: size.height)
        container.addSubview(paletteView)
        preferredContentSize = container.frame.size
        view = container
    }
}

/// Native circular accent color picker for Settings -> Appearance.
@MainActor
final class DotistAccentPaletteView: FlippedView {
    private static let choices: [(DotistAccentColor, String)] = [
        (.system, "跟随系统"),
        (.bamboo, "竹绿"),
        (.blue, "蓝色"),
        (.purple, "紫色"),
        (.pink, "粉色"),
        (.orange, "橙色"),
        (.graphite, "炭墨"),
    ]
    let model: AppModel
    var selected: DotistAccentColor { didSet { rebuild() } }
    var onChoose: (DotistAccentColor) -> Void

    init(model: AppModel, selected: DotistAccentColor, onChoose: @escaping (DotistAccentColor) -> Void) {
        self.model = model
        self.selected = selected
        self.onChoose = onChoose
        super.init(frame: NSRect(x: 0, y: 0, width: CGFloat(Self.choices.count) * 26 - 2, height: 24))
        setAccessibilityElement(false)
        rebuild()
    }

    required init?(coder: NSCoder) { nil }

    private func rebuild() {
        subviews.forEach { $0.removeFromSuperview() }
        let stride: CGFloat = 26
        for (idx, item) in Self.choices.enumerated() {
            let btn = AccentSwatchButton(accent: item.0, selected: selected == item.0)
            btn.frame = CGRect(x: CGFloat(idx) * stride, y: 0, width: 24, height: 24)
            let name = model.text(item.1)
            btn.toolTip = name
            btn.setAccessibilityLabel(name)
            btn.setAccessibilitySelected(selected == item.0)
            btn.setAccessibilityIdentifier("settings-accent-\(item.0.rawValue)")
            btn.onAction = { [weak self] in self?.onChoose(item.0) }
            addSubview(btn)
        }
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: CGFloat(Self.choices.count) * 26 - 2, height: 24)
    }

    private final class AccentSwatchButton: DotistPlainButton {
        let accentChoice: DotistAccentColor
        let isSelectedSwatch: Bool

        init(accent: DotistAccentColor, selected: Bool) {
            self.accentChoice = accent
            self.isSelectedSwatch = selected
            super.init(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
        }

        required init?(coder: NSCoder) { nil }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            ctx.saveGState()
            defer { ctx.restoreGState() }
            let d: CGFloat = 14
            let circleRect = CGRect(x: (bounds.width - d) / 2, y: (bounds.height - d) / 2, width: d, height: d)
            if accentChoice == .system {
                ctx.setFillColor(DotistDesign.resolve(NSColor.controlAccentColor, in: effectiveAppearance))
                ctx.fillEllipse(in: circleRect.insetBy(dx: 1.5, dy: 1.5))
                ctx.setStrokeColor(DotistDesign.resolve(DotistDesign.muted, opacity: 0.65, in: effectiveAppearance))
                ctx.setLineWidth(1.0)
                ctx.strokeEllipse(in: circleRect)
            } else {
                ctx.setFillColor(DotistDesign.resolve(DotistDesign.accentSwatchColor(accentChoice), in: effectiveAppearance))
                ctx.fillEllipse(in: circleRect)
            }
            if isSelectedSwatch {
                let ringD: CGFloat = 20
                let ringRect = CGRect(x: (bounds.width - ringD) / 2, y: (bounds.height - ringD) / 2, width: ringD, height: ringD)
                ctx.setStrokeColor(DotistDesign.resolve(DotistDesign.accent, in: effectiveAppearance))
                ctx.setLineWidth(1.75)
                ctx.strokeEllipse(in: ringRect)
            }
        }
    }
}

/// Refined 2x3 micro-dot drag grip rendered cleanly on pixel grid.
@MainActor
final class DotistGripHandleView: NSView {
    var active: Bool = false {
        didSet {
            guard active != oldValue else { return }
            let targetAlpha: CGFloat = (active || accented) ? 0.90 : 0.30
            if !DotistMotion.shouldReduceMotion && window?.isVisible == true {
                DotistMotion.animate(duration: 0.14, timing: .easeOut) {
                    self.animator().alphaValue = targetAlpha
                }
            } else {
                alphaValue = targetAlpha
            }
            needsDisplay = true
        }
    }

    var accented: Bool = false {
        didSet {
            guard accented != oldValue else { return }
            alphaValue = (active || accented) ? 0.90 : 0.30
            needsDisplay = true
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        alphaValue = 0.30
    }

    required init?(coder: NSCoder) { nil }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let color: NSColor = accented ? DotistDesign.accent : (active ? DotistDesign.muted : DotistDesign.faint)
        ctx.setFillColor(DotistDesign.resolve(color, in: effectiveAppearance))
        let dotDiameter: CGFloat = 1.8
        let colGap: CGFloat = 3.2
        let rowGap: CGFloat = 3.2
        let totalW = dotDiameter * 2 + colGap
        let totalH = dotDiameter * 3 + rowGap * 2
        let startX = (bounds.width - totalW) / 2
        let startY = (bounds.height - totalH) / 2
        for col in 0..<2 {
            for row in 0..<3 {
                let x = startX + CGFloat(col) * (dotDiameter + colGap)
                let y = startY + CGFloat(row) * (dotDiameter + rowGap)
                ctx.fillEllipse(in: CGRect(x: x, y: y, width: dotDiameter, height: dotDiameter))
            }
        }
    }
}

struct ManagerDragState {
    var id: String?
    var source = 0
    var target = 0
    var translation: CGFloat = 0
}
