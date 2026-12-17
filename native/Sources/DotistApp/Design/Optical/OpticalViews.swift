import AppKit
import Combine
import CoreGraphics
import CoreText
import DotistCore

/// Pure AppKit optically-centered text view.
final class OpticalTextView: NSView {
    var title: String { didSet { if title != oldValue { invalidateText() } } }
    var fontSize: CGFloat { didSet { if fontSize != oldValue { invalidateText() } } }
    var weight: NSFont.Weight { didSet { if weight != oldValue { invalidateText() } } }
    var serif: Bool { didSet { if serif != oldValue { invalidateText() } } }
    var language: String { didSet { if language != oldValue { invalidateText() } } }
    var textColor: NSColor { didSet { if textColor != oldValue { needsDisplay = true } } }
    var strikethrough: Bool = false { didSet { if strikethrough != oldValue { needsDisplay = true } } }
    var alignment: NSTextAlignment = .left { didSet { if alignment != oldValue { needsDisplay = true } } }
    var monospacedDigits: Bool = false { didSet { if monospacedDigits != oldValue { invalidateText() } } }
    var lineLimit: Int = 1 { didSet { if lineLimit != oldValue { invalidateText() } } }

    private var typographyObserver: AnyCancellable?

    init(
        title: String = "",
        size: CGFloat = 13,
        weight: NSFont.Weight = .regular,
        serif: Bool = false,
        language: String = "en",
        color: NSColor = DotistDesign.ink
    ) {
        self.title = title
        self.fontSize = size
        self.weight = weight
        self.serif = serif
        self.language = language
        self.textColor = color
        super.init(frame: .zero)
        setAccessibilityRole(.staticText)
        setAccessibilityValue(title)
        typographyObserver = DotistTypography.shared.$preferences.dropFirst().sink { [weak self] _ in
            self?.invalidateText()
        }
    }

    required init?(coder: NSCoder) { nil }

    func configure(
        title: String,
        size: CGFloat,
        weight: NSFont.Weight = .regular,
        serif: Bool = false,
        language: String = "en",
        color: NSColor = DotistDesign.ink
    ) {
        self.title = title
        self.fontSize = size
        self.weight = weight
        self.serif = serif
        self.language = language
        self.textColor = color
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var resolvedFont: NSFont {
        let base = DotistDesign.nativeFont(fontSize, weight: weight, serif: serif, language: language)
        guard monospacedDigits else { return base }
        let descriptor = base.fontDescriptor.addingAttributes([
            .featureSettings: [[
                NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector
            ]]
        ])
        return NSFont(descriptor: descriptor, size: fontSize) ?? base
    }

    private func invalidateText() {
        setAccessibilityValue(title)
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
        let font = resolvedFont
        let size = (title as NSString).size(withAttributes: [.font: font])
        return NSSize(width: ceil(size.width), height: max(ceil(size.height), ceil(fontSize + 4)))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !title.isEmpty, bounds.width > 0 else { return }
        let font = resolvedFont
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = lineLimit == 1 ? .byTruncatingTail : .byWordWrapping

        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor,
            .paragraphStyle: paragraph
        ]
        if strikethrough {
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            attributes[.strikethroughColor] = DotistDesign.faint
        }

        let attr = NSAttributedString(string: title, attributes: attributes)
        if lineLimit == 1 {
            let measured = attr.size()
            // Align by script cap-to-baseline body (e.g. "Inbox" for Latin) rather than per-word
            // descender tails ("p", "g", "y") so sibling labels share one exact baseline and align
            // optically with adjacent icons and badges.
            let correction = OpticalMetrics.text(font, script: OpticalMetrics.Script.forText(title)).correction
            let scale = window?.backingScaleFactor ?? 2
            let y = (((bounds.height - measured.height) / 2 + correction) * scale).rounded() / scale
            let drawRect = CGRect(x: 0, y: y, width: bounds.width, height: measured.height + 2)
            attr.draw(with: drawRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        } else {
            attr.draw(with: bounds, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }
}

/// Pure AppKit optically-centered SF Symbol view (replaces SwiftUI OpticalSymbol).
final class OpticalSymbolView: NSView {
    var symbolName: String { didSet { if symbolName != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } } }
    var pointSize: CGFloat { didSet { if pointSize != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } } }
    var weight: NSFont.Weight { didSet { if weight != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } } }
    var tintColor: NSColor { didSet { if tintColor != oldValue { needsDisplay = true } } }

    init(name: String = "", size: CGFloat = 11, weight: NSFont.Weight = .regular, color: NSColor = DotistDesign.muted) {
        self.symbolName = name
        self.pointSize = size
        self.weight = weight
        self.tintColor = color
        super.init(frame: .zero)
    }

    func configure(name: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = DotistDesign.muted) {
        self.symbolName = name
        self.pointSize = size
        self.weight = weight
        self.tintColor = color
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override var intrinsicContentSize: NSSize {
        if let image = configuredImage {
            return NSSize(width: ceil(image.size.width), height: ceil(image.size.height))
        }
        return NSSize(width: pointSize, height: pointSize)
    }

    private var configuredImage: NSImage? {
        NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: weight))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let image = configuredImage else { return }
        let metrics = OpticalMetrics.symbol(symbolName, size: pointSize, weight: weight)
        let opticalNudgeX: CGFloat = symbolName == "play.fill" ? 0.5 : 0
        let scale = window?.backingScaleFactor ?? 2
        let x = (((bounds.width - image.size.width) / 2 + metrics.correctionX + opticalNudgeX) * scale).rounded() / scale
        let y = (((bounds.height - image.size.height) / 2 + metrics.correction) * scale).rounded() / scale
        let rect = CGRect(origin: CGPoint(x: x, y: y), size: image.size)
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        // Draw into transparency layer so sourceIn only tints the symbol itself.
        context.beginTransparencyLayer(in: rect, auxiliaryInfo: nil)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        tintColor.setFill()
        rect.fill(using: .sourceIn)
        context.endTransparencyLayer()
    }
}

/// Pure AppKit optically-centered bundled SVG icon view (replaces SwiftUI OpticalSVGIcon).
final class OpticalSVGIconView: NSView {
    var iconName: String { didSet { if iconName != oldValue { iconView.iconName = iconName; updateOffset() } } }
    var iconSize: CGFloat { didSet { if iconSize != oldValue { iconView.iconSize = iconSize; updateOffset(); invalidateIntrinsicContentSize() } } }
    var tintColor: NSColor {
        get { iconView.tintColor }
        set { iconView.tintColor = newValue }
    }
    private let iconView: SVGIconView

    init(name: String, size: CGFloat = 15, color: NSColor = DotistDesign.muted) {
        self.iconName = name
        self.iconSize = size
        self.iconView = SVGIconView(name: name, size: size, tintColor: color)
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        addSubview(iconView)
        updateOffset()
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override var intrinsicContentSize: NSSize { NSSize(width: iconSize, height: iconSize) }

    override func layout() {
        super.layout()
        iconView.frame = bounds
    }

    private func updateOffset() {
        iconView.opticalVerticalOffset = OpticalMetrics.svgIcon(iconName, size: iconSize).correction
    }
}
