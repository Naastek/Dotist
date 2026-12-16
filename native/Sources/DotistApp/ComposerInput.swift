import AppKit
import Combine
import CoreText

enum ComposerMetrics {
    static let rowHeight: CGFloat = 24
    static let barHeight: CGFloat = 52
    static let fontSize: CGFloat = 13
    static let calendarSize: CGFloat = 13
    static let glassLeadingInset: CGFloat = 6

    static func baselineSample(containing text: String) -> String {
        text.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) } ? "中文任务" : "Hx"
    }

    static func baselineSample(language: String) -> String {
        ["zh"].contains { language.hasPrefix($0) } ? "中文任务" : "Hx"
    }

    static func textOpticalOffset(font: NSFont?) -> CGFloat {
        guard let font else { return 0 }
        return TextLineGeometry(font: font, in: CGRect(x: 0, y: 0, width: 100, height: rowHeight)).lineRect.midY - rowHeight / 2
    }
}

/// Renders the serif composer group label on the exact text baseline shared with ComposerTextField.
@MainActor
final class ComposerGroupLabelView: NSView {
    private static let maximumLabelWidth: CGFloat = 124
    private static let images: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 128
        return cache
    }()

    var title: String = "" { didSet { if title != oldValue { invalidateLabel() } } }
    var language: String = "en" { didSet { if language != oldValue { invalidateLabel() } } }
    var tintColor: NSColor = DotistDesign.muted { didSet { if tintColor != oldValue { needsDisplay = true } } }
    private var typographyObserver: AnyCancellable?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        typographyObserver = DotistTypography.shared.$preferences.dropFirst().sink { [weak self] _ in
            self?.invalidateLabel()
        }
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    private func invalidateLabel() {
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        invalidateLabel()
    }

    func renderedTemplateImage() -> NSImage {
        let font = DotistDesign.nativeFont(ComposerMetrics.fontSize, weight: .semibold, serif: false, language: language)
        let ctxScale = NSGraphicsContext.current.map { abs($0.cgContext.userSpaceToDeviceSpaceTransform.a) }
        let scale = max(1, ctxScale ?? window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
        let scheme = DotistColorScheme.from(effectiveAppearance)
        let key = "\(DotistDesign.fontCacheKey)|\(font.fontDescriptor)|\(title)|\(scale)|\(scheme)" as NSString
        if let image = Self.images.object(forKey: key) { return image }

        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: DotistDesign.muted]
        let text = NSAttributedString(string: title, attributes: attributes)
        let fullLine = CTLineCreateWithAttributedString(text)
        let fullWidth = ceil(text.size().width)
        let line: CTLine
        let width: CGFloat
        if fullWidth > Self.maximumLabelWidth {
            let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
            line = CTLineCreateTruncatedLine(fullLine, Double(Self.maximumLabelWidth), .end, ellipsis) ?? ellipsis
            width = ceil(CTLineGetTypographicBounds(line, nil, nil, nil))
        } else {
            line = fullLine
            width = fullWidth
        }

        let inputFont = DotistDesign.nativeFont(ComposerMetrics.fontSize, language: language)
        let inputCell = ComposerTextFieldCell(textCell: "")
        inputCell.font = inputFont
        inputCell.opticalSample = "Hx"
        inputCell.placeholderAttributedString = NSAttributedString(string: "Hx", attributes: [
            .font: inputFont, .foregroundColor: DotistDesign.faint
        ])
        var baseline: CGFloat = 0
        scheme.nsAppearance?.performAsCurrentDrawingAppearance {
            baseline = inputCell.textBaseline(in: CGRect(x: 0, y: 0, width: 100, height: ComposerMetrics.rowHeight), scale: scale)
        }
        let size = CGSize(width: max(1, width), height: ComposerMetrics.rowHeight)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: max(1, Int(ceil(size.width * scale))),
            pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { return NSImage(size: size) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        graphics.cgContext.clear(CGRect(x: 0, y: 0, width: bitmap.pixelsWide, height: bitmap.pixelsHigh))
        graphics.cgContext.scaleBy(x: scale, y: scale)
        graphics.cgContext.textMatrix = .identity
        graphics.cgContext.textPosition = CGPoint(x: 0, y: size.height - baseline)
        scheme.nsAppearance?.performAsCurrentDrawingAppearance {
            CTLineDraw(line, graphics.cgContext)
        }
        NSGraphicsContext.restoreGraphicsState()
        let image = bitmap.cgImage.map { NSImage(cgImage: $0, size: size) } ?? NSImage(size: size)
        image.isTemplate = true
        Self.images.setObject(image, forKey: key)
        return image
    }

    override var intrinsicContentSize: NSSize {
        let img = renderedTemplateImage()
        return NSSize(width: ceil(img.size.width), height: ComposerMetrics.rowHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        let image = renderedTemplateImage()
        let rect = CGRect(x: 0, y: (bounds.height - image.size.height) / 2, width: min(bounds.width, image.size.width), height: image.size.height)
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.beginTransparencyLayer(in: rect, auxiliaryInfo: nil)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        tintColor.setFill()
        rect.fill(using: .sourceIn)
        context.endTransparencyLayer()
    }
}

private final class ComposerInkCanvas: NSView {
    var background = NSColor.white
    override var isOpaque: Bool { true }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) { background.setFill(); bounds.fill() }
}

/// AppKit owns the resting label, placeholder and active field editor.
final class ComposerTextFieldCell: NSTextFieldCell, NSLayoutManagerDelegate {
    fileprivate static let metricLayoutManager = NSLayoutManager()
    private let composerEditor = ComposerFieldEditor()
    var opticalSample = "中文任务"
    private var measurementKey = ""
    private var inkOffset: CGFloat = 0

    func textBaseline(in rect: CGRect, scale: CGFloat) -> CGFloat {
        lineGeometry(in: rect, rasterScale: scale).baseline
    }

    private func lineGeometry(in rect: CGRect, rasterScale: CGFloat? = nil) -> (rect: CGRect, baseline: CGFloat) {
        guard let font else { return (rect, rect.midY) }
        let scale = rasterScale ?? controlView?.window?.backingScaleFactor ?? 1
        let color = stringValue.isEmpty
            ? (placeholderAttributedString.flatMap { $0.length > 0 ? $0.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor : nil } ?? DotistDesign.faint)
            : (textColor ?? DotistDesign.ink)
        let appearance = controlView?.effectiveAppearance ?? NSAppearance.currentDrawing()
        let colorSpace = controlView?.window?.colorSpace ?? .sRGB
        let key = "\(font.hash)|\(opticalSample)|\(color.hash)|\(appearance.name.rawValue)|\(colorSpace.hash)|\(scale)"
        if key != measurementKey {
            measurementKey = key
            appearance.performAsCurrentDrawingAppearance {
                let width = min(2048, max(8, ceil((opticalSample as NSString).size(withAttributes: [.font: font]).width) + 8))
                let height = Self.metricLayoutManager.defaultLineHeight(for: font)
                let canvas = ComposerInkCanvas(frame: CGRect(x: 0, y: 0, width: width, height: height + 16))
                let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                canvas.background = dark ? .black : .white
                canvas.appearance = appearance
                let label = NSTextField(frame: CGRect(x: 0, y: 0, width: width, height: height))
                label.isBordered = false; label.isBezeled = false; label.drawsBackground = false
                label.usesSingleLineMode = false; label.cell?.wraps = false; label.cell?.isScrollable = true
                label.maximumNumberOfLines = 1; label.lineBreakMode = .byClipping; label.font = font; label.textColor = color
                if stringValue.isEmpty {
                    label.placeholderAttributedString = NSAttributedString(string: opticalSample, attributes: [.font: font, .foregroundColor: color])
                } else { label.stringValue = opticalSample }
                canvas.addSubview(label)
                canvas.layoutSubtreeIfNeeded()
                func offset(at rasterScale: CGFloat) -> CGFloat? {
                    guard let raw = NSBitmapImageRep(
                        bitmapDataPlanes: nil,
                        pixelsWide: Int(ceil(width * rasterScale)),
                        pixelsHigh: Int(ceil(canvas.bounds.height * rasterScale)),
                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                    ) else { return nil }
                    let bitmap = raw.retagging(with: colorSpace) ?? raw
                    bitmap.size = canvas.bounds.size
                    canvas.cacheDisplay(in: canvas.bounds, to: bitmap)
                    var first = bitmap.pixelsHigh, last = -1
                    for y in 0..<bitmap.pixelsHigh {
                        for x in 0..<bitmap.pixelsWide {
                            guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                            let contrast = dark ? min(c.redComponent, c.greenComponent, c.blueComponent) : 1 - max(c.redComponent, c.greenComponent, c.blueComponent)
                            if contrast > 0.2 { first = min(first, y); last = max(last, y) }
                        }
                    }
                    guard last >= first else { return nil }
                    return Self.metricLayoutManager.defaultBaselineOffset(for: font) - CGFloat(first + last + 1) / (2 * rasterScale)
                }
                let fallback = TextLineGeometry(font: font, in: .zero, sample: opticalSample).baseline
                let fine = offset(at: max(2, scale)) ?? fallback
                let coarse = offset(at: 1) ?? fine
                inkOffset = (coarse + fine) / 2
            }
        }
        let baseline = ((rect.midY + inkOffset) * scale).rounded() / scale
        let nativeBaseline = Self.metricLayoutManager.defaultBaselineOffset(for: font)
        return (CGRect(x: rect.minX, y: baseline - nativeBaseline, width: rect.width,
                       height: Self.metricLayoutManager.defaultLineHeight(for: font)), baseline)
    }

    nonisolated func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>, lineFragmentUsedRect: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>, in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange) -> Bool {
        MainActor.assumeIsolated {
            guard let font else { return false }
            let height = layoutManager.defaultLineHeight(for: font)
            lineFragmentRect.pointee.size.height = height
            lineFragmentUsedRect.pointee.size.height = height
            baselineOffset.pointee = layoutManager.defaultBaselineOffset(for: font)
            return true
        }
    }

    override func fieldEditor(for view: NSView) -> NSTextView? {
        composerEditor.composer = view
        composerEditor.layoutManager?.delegate = self
        return composerEditor
    }

    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        guard font != nil else { return super.drawingRect(forBounds: rect) }
        let native = super.drawingRect(forBounds: rect)
        let bounds = controlView.flatMap { $0.bounds.isEmpty ? nil : $0.bounds } ?? rect
        var result = lineGeometry(in: bounds).rect
        result.origin.x = native.origin.x
        result.size.width = native.width
        return result
    }

    override func select(withFrame rect: NSRect, in view: NSView, editor: NSText, delegate: Any?, start: Int, length: Int) {
        super.select(withFrame: drawingRect(forBounds: rect), in: view, editor: editor, delegate: delegate, start: start, length: length)
    }

    override func edit(withFrame rect: NSRect, in view: NSView, editor: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: drawingRect(forBounds: rect), in: view, editor: editor, delegate: delegate, event: event)
    }
}

final class ComposerFieldEditor: NSTextView {
    weak var composer: NSView?
    private let composerStorage: NSTextStorage
    convenience init() { self.init(frame: .zero, textContainer: nil) }
    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        let resolved: NSTextContainer
        if let container, let storage = container.layoutManager?.textStorage {
            resolved = container
            composerStorage = storage
        } else {
            let layout = NSLayoutManager()
            composerStorage = NSTextStorage()
            composerStorage.addLayoutManager(layout)
            resolved = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
            layout.addTextContainer(resolved)
        }
        super.init(frame: frameRect, textContainer: resolved)
        isFieldEditor = true
        allowsUndo = true
        clipsToBounds = false
        insertionPointColor = DotistDesign.accent
    }
    required init?(coder: NSCoder) { nil }
    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        (composer as? ComposerTextField)?.editorFocusChanged?()
        return true
    }
    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        (composer as? ComposerTextField)?.editorFocusChanged?()
        return true
    }
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        reportComposition()
    }
    override func unmarkText() {
        super.unmarkText()
        reportComposition()
    }
    override func insertText(_ string: Any, replacementRange: NSRange) {
        let wasComposing = hasMarkedText()
        super.insertText(string, replacementRange: replacementRange)
        if wasComposing { reportComposition() }
    }
    private func reportComposition() {
        (composer as? ComposerTextField)?.compositionChanged?(hasMarkedText())
    }
    func centeredCaretRect(_ rect: NSRect) -> NSRect {
        guard let composer else { return rect }
        var result = rect
        let bounds = convert(composer.bounds, from: composer)
        let sample = (composer as? NSTextField)?.cell as? ComposerTextFieldCell
        let geometry = TextLineGeometry(font: font ?? NSFont.systemFont(ofSize: ComposerMetrics.fontSize), in: bounds, sample: sample?.opticalSample ?? "中文任务")
        result.origin.y = geometry.inkBounds.midY - rect.height / 2
        return result
    }
    override func setNeedsDisplay(_ invalidRect: NSRect, avoidAdditionalLayout flag: Bool) {
        var expanded = invalidRect
        expanded.size.width += 3
        super.setNeedsDisplay(expanded, avoidAdditionalLayout: flag)
    }
    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        var thick = centeredCaretRect(rect)
        thick.size.width = max(2.2, thick.size.width)
        if flag {
            let drawColor = color.alphaComponent > 0.001 ? color : color
            guard drawColor.alphaComponent > 0.001 else { return }
            NSGraphicsContext.saveGraphicsState()
            drawColor.setFill()
            NSBezierPath(roundedRect: thick, xRadius: 1.1, yRadius: 1.1).fill()
            NSGraphicsContext.restoreGraphicsState()
        } else {
            super.drawInsertionPoint(in: thick, color: color, turnedOn: false)
        }
    }
}

final class ComposerTextField: NSTextField {
    var rowHeight: CGFloat = ComposerMetrics.rowHeight
    var requestFocusWhenAttached: (() -> Void)?
    var editorFocusChanged: (() -> Void)?
    var compositionChanged: ((Bool) -> Void)?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { requestFocusWhenAttached?() }
    }
    private var referenceFont: NSFont?
    private var cachedLinePadding: (ObjectIdentifier, CGFloat)?
    private var linePadding: CGFloat {
        let resolvedFont = font ?? .systemFont(ofSize: ComposerMetrics.fontSize)
        let id = ObjectIdentifier(resolvedFont)
        if let cached = cachedLinePadding, cached.0 == id { return cached.1 }
        let value = ceil(ComposerTextFieldCell.metricLayoutManager.defaultLineHeight(for: resolvedFont))
        cachedLinePadding = (id, value)
        return value
    }

    func configure(font: NSFont, reference: String) {
        guard referenceFont != font else { return }
        if let cell = cell as? ComposerTextFieldCell {
            cell.opticalSample = "Hx"
        }
        referenceFont = font
        self.font = font
    }

    init() {
        super.init(frame: .zero)
        cell = ComposerTextFieldCell(textCell: "")
        isEditable = true
        isSelectable = true
        isBordered = false
        isBezeled = false
        drawsBackground = false
        focusRingType = .none
        maximumNumberOfLines = 1
        usesSingleLineMode = false
        cell?.wraps = false
        cell?.isScrollable = true
        lineBreakMode = .byClipping
        textColor = DotistDesign.ink
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    required init?(coder: NSCoder) { nil }

    override var alignmentRectInsets: NSEdgeInsets {
        let native = super.alignmentRectInsets
        return NSEdgeInsets(top: linePadding, left: native.left, bottom: linePadding, right: native.right)
    }
    override func alignmentRect(forFrame frame: NSRect) -> NSRect {
        let insets = alignmentRectInsets
        return NSRect(x: frame.minX + insets.left, y: frame.minY + insets.bottom,
                      width: frame.width - insets.left - insets.right, height: frame.height - insets.top - insets.bottom)
    }
    override func frame(forAlignmentRect rect: NSRect) -> NSRect {
        let insets = alignmentRectInsets
        return NSRect(x: rect.minX - insets.left, y: rect.minY - insets.bottom,
                      width: rect.width + insets.left + insets.right, height: rect.height + insets.top + insets.bottom)
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard alignmentRect(forFrame: bounds).contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }
    override var intrinsicContentSize: NSSize {
        NSSize(width: super.intrinsicContentSize.width, height: rowHeight)
    }
}
