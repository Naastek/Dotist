import AppKit
import Combine
import CoreText
import QuartzCore

/// All measurements use the midpoint of the first/last occupied pixel rows,
/// rather than an alpha-weighted centroid (which moves with a symbol's shape).
/// Values are generated on this OS with the registered font, at 4 pixels/pt via CoreGraphics.
@MainActor enum OpticalMetrics {
    enum Script: String, CaseIterable {
        case cjk, latin, digits
        var sample: String {
            switch self {
            case .cjk: return "中文任务"
            case .latin: return "Inbox"
            case .digits: return "0123456789"
            }
        }
        static func forText(_ text: String) -> Script {
            if text.unicodeScalars.contains(where: { $0.value >= 0x2e80 }) { return .cjk }
            if !text.isEmpty && text.allSatisfy({ $0.isNumber || "/:-. ".contains($0) }) { return .digits }
            return .latin
        }
    }

    struct Measurement {
        let inkOffsetX: CGFloat
        let inkOffset: CGFloat
        init(inkOffset: CGFloat, inkOffsetX: CGFloat = 0) {
            self.inkOffsetX = inkOffsetX
            self.inkOffset = inkOffset
        }
        var correctionX: CGFloat { -inkOffsetX }
        var correction: CGFloat { -inkOffset }
    }

    private static let table: NSCache<NSString, NSValue> = {
        let cache = NSCache<NSString, NSValue>()
        cache.countLimit = 512
        return cache
    }()
    static func reset() { table.removeAllObjects() }

    static func inkBounds(of image: CGImage, threshold: UInt8 = 24) -> CGRect? {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &pixels, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var left = width, right = -1, top = height, bottom = -1
        for y in 0..<height {
            for x in 0..<width where pixels[(y * width + x) * 4 + 3] > threshold {
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
            }
        }
        guard right >= left else { return nil }
        return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
    }

    /// Pure CoreGraphics/AppKit raster measurement in a 64pt-tall flipped canvas.
    private static func measureCanvas(
        key: String,
        width: CGFloat = 64,
        height: CGFloat = 64,
        scale: CGFloat = 4,
        draw: (CGContext, CGRect) -> Void
    ) -> Measurement {
        let nsKey = key as NSString
        if let cached = table.object(forKey: nsKey) {
            let pt = cached.pointValue
            return Measurement(inkOffset: pt.y, inkOffsetX: pt.x)
        }
        let pxW = max(1, Int(ceil(width * scale)))
        let pxH = max(1, Int(ceil(height * scale)))
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pxW,
            pixelsHigh: pxH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else {
            return Measurement(inkOffset: 0)
        }
        NSGraphicsContext.saveGraphicsState()
        let cg = graphics.cgContext
        cg.clear(CGRect(x: 0, y: 0, width: pxW, height: pxH))
        cg.translateBy(x: 0, y: CGFloat(pxH))
        cg.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        draw(cg, CGRect(x: 0, y: 0, width: width, height: height))
        graphics.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()

        var offsetX: CGFloat = 0
        var offsetY: CGFloat = 0
        if let data = bitmap.bitmapData {
            let bpr = bitmap.bytesPerRow
            var left = pxW
            var right = -1
            var top = pxH
            var bottom = -1
            for y in 0..<pxH {
                let row = y * bpr
                for x in 0..<pxW where data[row + x * 4 + 3] > 24 {
                    if x < left { left = x }
                    if x > right { right = x }
                    if y < top { top = y }
                    if y > bottom { bottom = y }
                }
            }
            if right >= left {
                let midX = CGFloat(left + right + 1) * 0.5
                offsetX = midX / scale - width / 2
            }
            if bottom >= top {
                let midY = CGFloat(top + bottom + 1) * 0.5
                offsetY = midY / scale - height / 2
            }
        }
        let result = Measurement(inkOffset: offsetY, inkOffsetX: offsetX)
        table.setObject(NSValue(point: NSPoint(x: offsetX, y: offsetY)), forKey: nsKey)
        return result
    }

    static func text(_ font: NSFont, script: Script) -> Measurement { text(font, sample: script.sample) }

    private static func textKey(_ font: NSFont, sample: String) -> String {
        let cascade = (font.fontDescriptor.object(forKey: .cascadeList) as? [NSFontDescriptor] ?? []).map { String(describing: $0.object(forKey: .family)) }.joined(separator: ",")
        return "\(DotistDesign.fontCacheKey)|\(font.fontName)|\(font.pointSize)|\(String(describing: CTFontCopyVariation(font as CTFont)))|\(String(describing: font.fontDescriptor.object(forKey: .traits)))|\(cascade)|\(sample)"
    }

    static func text(_ font: NSFont, sample: String) -> Measurement {
        let width = min(320, max(8, ceil((sample as NSString).size(withAttributes: [.font: font]).width) + 4))
        return measureCanvas(key: "text|\(textKey(font, sample: sample))", width: width, height: 64, scale: 4) { _, rect in
            let attr = NSAttributedString(string: sample, attributes: [.font: font, .foregroundColor: NSColor.white])
            let size = attr.size()
            let origin = CGPoint(x: (rect.width - size.width) / 2, y: (rect.height - size.height) / 2)
            attr.draw(at: origin)
        }
    }

    static func attributedBaseline(_ font: NSFont, sample: String) -> CGFloat {
        let menuAdjustment: CGFloat = ["Newsreader", "Source Serif 4"].contains(font.familyName ?? "") ? -0.25 : 0
        return text(font, sample: sample).inkOffset + menuAdjustment
    }

    static func baselineText(_ font: NSFont, sample: String, baseline: CGFloat) -> Measurement {
        let width = min(320, max(8, ceil((sample as NSString).size(withAttributes: [.font: font]).width) + 4))
        return measureCanvas(key: "baseline|2|\(baseline)|\(textKey(font, sample: sample))", width: width, height: 64, scale: 2) { _, rect in
            let attr = NSAttributedString(string: sample, attributes: [
                .font: font,
                .foregroundColor: NSColor.white,
                .baselineOffset: baseline
            ])
            let size = attr.size()
            let origin = CGPoint(x: (rect.width - size.width) / 2, y: (rect.height - size.height) / 2)
            attr.draw(at: origin)
        }
    }

    static func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight = .regular) -> Measurement {
        measureCanvas(key: "symbol|\(name)|\(size)|\(weight.rawValue)", width: 64, height: 64, scale: 4) { _, rect in
            guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: size, weight: weight)) else { return }
            let drawRect = CGRect(
                x: (rect.width - image.size.width) / 2,
                y: (rect.height - image.size.height) / 2,
                width: image.size.width,
                height: image.size.height
            )
            image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSColor.white.setFill()
            drawRect.fill(using: .sourceIn)
        }
    }

    static func svgIcon(_ name: String, size: CGFloat) -> Measurement {
        measureCanvas(key: "svg|\(name)|\(size)", width: 64, height: 64, scale: 4) { cg, rect in
            guard let doc = SVGIconDocument.load(named: name) else { return }
            let drawRect = CGRect(
                x: (rect.width - size) / 2,
                y: (rect.height - size) / 2,
                width: size,
                height: size
            )
            doc.draw(in: cg, rect: drawRect, color: NSColor.white.cgColor)
        }
    }
}

/// Pure AppKit optically-centered text view (replaces SwiftUI OpticalText).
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

private enum NativeRasterScale {
    static func current(fallback: CGFloat) -> CGFloat {
        guard let context = NSGraphicsContext.current?.cgContext else { return max(1, fallback) }
        let transform = context.userSpaceToDeviceSpaceTransform
        return max(1, max(hypot(transform.a, transform.b), hypot(transform.c, transform.d)))
    }
}

/// Pure AppKit inline group header view with exact ink-cropped title and rotating disclosure chevron.
final class GroupHeaderInkView: NSView {
    struct InkRaster {
        let image: CGImage
        let size: CGSize
        var alignmentRect: CGRect
    }
    private var title = ""
    private var titleFont = NSFont.systemFont(ofSize: 15)
    private var symbol = "chevron.right"
    private var showsChevron = true
    private var titleColor = NSColor.labelColor
    private var titleImage: InkRaster?
    private var symbolImages: [String: InkRaster] = [:]
    private var symbolImage: InkRaster? { symbolImages["chevron.right"] }
    private(set) var disclosureProgress: CGFloat = 0
    private var rotationKey = ""
    private var rotatedSymbol: InkRaster?
    private var symbolSlotWidth: CGFloat { symbolImages.values.map { ceil(hypot($0.size.width, $0.size.height)) }.max() ?? 0 }
    private var rasterScale: CGFloat = 0
    private var rasterColorSpace: NSColorSpace?
    private(set) var titleInkFrame = CGRect.zero
    private(set) var symbolInkFrame = CGRect.zero
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(title: String, font: NSFont, symbol: String, showsChevron: Bool, titleColor: NSColor, disclosureProgress: CGFloat? = nil) {
        let changed = self.title != title || titleFont != font || self.titleColor != titleColor
        self.title = title; titleFont = font; self.symbol = symbol
        self.showsChevron = showsChevron; self.titleColor = titleColor
        self.disclosureProgress = disclosureProgress ?? (symbol == "chevron.down" ? 1 : 0)
        if changed { invalidateRasters() }
        needsDisplay = true
    }

    private func invalidateRasters() {
        rasterScale = 0
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        invalidateRasters()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        invalidateRasters()
    }

    override var intrinsicContentSize: NSSize {
        prepareRasters()
        let advance = (title as NSString).size(withAttributes: [.font: titleFont]).width
        let titleWidth = ceil(max(advance, titleImage?.size.width ?? 0))
        return NSSize(width: titleWidth + 6 + symbolSlotWidth, height: 30)
    }

    private func prepareRasters(scale requestedScale: CGFloat? = nil) {
        let scale = requestedScale ?? window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        let colorSpace = window?.colorSpace ?? .sRGB
        guard rasterScale != scale || rasterColorSpace != colorSpace else { return }
        rasterScale = scale; rasterColorSpace = colorSpace
        rotationKey = ""
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let text = NSAttributedString(string: title, attributes: [.font: titleFont, .foregroundColor: titleColor])
            titleImage = Self.inkImage(size: text.size(), scale: scale, colorSpace: colorSpace) { text.draw(at: $0) }
            symbolImages.removeAll(keepingCapacity: true)
            for name in ["chevron.right", "chevron.down"] {
                let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
                symbolImages[name] = image.flatMap { image in
                    Self.inkImage(size: image.size, scale: scale, colorSpace: colorSpace) { point in
                        image.draw(at: point, from: .zero, operation: .sourceOver, fraction: 1)
                        DotistDesign.faint.setFill()
                        NSRect(origin: point, size: image.size).fill(using: .sourceIn)
                    }
                }
            }
        }
    }

    static func inkImage(size: CGSize, scale: CGFloat, colorSpace: NSColorSpace = .sRGB, draw: (CGPoint) -> Void) -> InkRaster? {
        let padding: CGFloat = 4
        let width = max(1, Int(ceil((size.width + padding * 2) * scale)))
        let height = max(1, Int(ceil((size.height + padding * 2) * scale)))
        guard let raw = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        let bitmap = raw.retagging(with: colorSpace) ?? raw
        guard let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        graphics.cgContext.clear(CGRect(x: 0, y: 0, width: width, height: height))
        graphics.cgContext.scaleBy(x: scale, y: scale)
        draw(CGPoint(x: padding, y: padding))
        graphics.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        var left = width, right = -1, top = height, bottom = -1
        let dark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        for y in 0..<height {
            for x in 0..<width {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.alphaComponent > 24.0 / 255 else { continue }
                left = min(left, x); right = max(right, x)
                top = min(top, y); bottom = max(bottom, y)
            }
        }
        guard right >= left,
              let cropped = bitmap.cgImage?.cropping(to: CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)) else { return nil }
        let size = CGSize(width: CGFloat(cropped.width) / scale, height: CGFloat(cropped.height) / scale)
        var image = InkRaster(image: cropped, size: size, alignmentRect: CGRect(origin: .zero, size: size))
        if let rawOpaque = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: cropped.width, pixelsHigh: cropped.height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) {
            let opaque = rawOpaque.retagging(with: colorSpace) ?? rawOpaque
            guard let graphics = NSGraphicsContext(bitmapImageRep: opaque) else { return image }
            NSGraphicsContext.saveGraphicsState()
            let context = graphics.cgContext
            context.translateBy(x: 0, y: CGFloat(cropped.height))
            context.scaleBy(x: 1, y: -1)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            let bounds = CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height)
            (dark ? NSColor.black : NSColor.white).setFill()
            bounds.fill()
            drawInkImage(image, in: bounds)
            NSGraphicsContext.restoreGraphicsState()
            var x0 = cropped.width, x1 = -1, y0 = cropped.height, y1 = -1
            for y in 0..<cropped.height {
                for x in 0..<cropped.width {
                    guard let rawColor = opaque.colorAt(x: x, y: y),
                          let c = rawColor.colorSpace.colorSpaceModel == .rgb ? rawColor : rawColor.usingColorSpace(.deviceRGB) else { continue }
                    let contrast = dark ? min(c.redComponent, c.greenComponent, c.blueComponent) : 1 - max(c.redComponent, c.greenComponent, c.blueComponent)
                    if contrast > 0.2 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) }
                }
            }
            if x1 >= x0 {
                image.alignmentRect = CGRect(
                    x: CGFloat(x0) / scale,
                    y: CGFloat(cropped.height - y1 - 1) / scale,
                    width: CGFloat(x1 - x0 + 1) / scale,
                    height: CGFloat(y1 - y0 + 1) / scale
                )
            }
        }
        return image
    }

    static func drawInkImage(_ image: InkRaster, in rect: CGRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.interpolationQuality = .none
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image.image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    override func draw(_ dirtyRect: NSRect) {
        prepareRasters(scale: NativeRasterScale.current(fallback: window?.backingScaleFactor ?? 1))
        guard let titleImage else { return }
        let available = max(0, bounds.width - symbolSlotWidth - 6)
        let displayedTitle: InkRaster
        if titleImage.size.width > available, available > 0 {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            let text = NSAttributedString(string: title, attributes: [.font: titleFont, .foregroundColor: titleColor, .paragraphStyle: paragraph])
            let size = CGSize(width: available, height: NSLayoutManager().defaultLineHeight(for: titleFont))
            displayedTitle = Self.inkImage(size: size, scale: rasterScale, colorSpace: window?.colorSpace ?? .sRGB) { point in
                text.draw(with: CGRect(origin: point, size: size), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            } ?? titleImage
        } else { displayedTitle = titleImage }
        func frames(_ image: InkRaster, x: CGFloat, center: CGFloat, upperTie: Bool = false) -> (drawing: CGRect, ink: CGRect) {
            let ink = image.alignmentRect
            let top = image.size.height - ink.maxY
            let pixels = (center - ink.height / 2 - top) * rasterScale
            let y = (upperTie ? ceil(pixels - 0.5) : pixels.rounded()) / rasterScale
            let drawing = CGRect(origin: CGPoint(x: x - ink.minX, y: y), size: image.size)
            return (drawing, CGRect(x: x, y: y + top, width: ink.width, height: ink.height))
        }
        let titleFrames = frames(displayedTitle, x: 0, center: bounds.midY)
        titleInkFrame = titleFrames.ink
        Self.drawInkImage(displayedTitle, in: titleFrames.drawing)
        guard let symbolImage else { return }
        let activeSymbol: InkRaster?
        if disclosureProgress <= 0.001 {
            activeSymbol = symbolImage
        } else if disclosureProgress >= 0.999, let downImage = symbolImages["chevron.down"] {
            activeSymbol = downImage
        } else {
            let key = "\(rasterScale)|\(disclosureProgress)"
            if key != rotationKey {
                rotationKey = key
                let extent = symbolSlotWidth
                let angle = disclosureProgress * .pi / 2
                rotatedSymbol = Self.inkImage(size: CGSize(width: extent, height: extent), scale: rasterScale,
                                              colorSpace: window?.colorSpace ?? .sRGB) { origin in
                    guard let context = NSGraphicsContext.current?.cgContext else { return }
                    context.saveGState()
                    context.translateBy(x: origin.x + extent / 2, y: origin.y + extent / 2)
                    context.rotate(by: -angle)
                    NSImage(cgImage: symbolImage.image, size: symbolImage.size)
                        .draw(in: CGRect(x: -symbolImage.size.width / 2, y: -symbolImage.size.height / 2,
                                         width: symbolImage.size.width, height: symbolImage.size.height))
                    context.restoreGState()
                }
            }
            activeSymbol = rotatedSymbol
        }
        guard let activeSymbol else { return }
        let symbolX = ((titleInkFrame.maxX + 6 + (symbolSlotWidth - activeSymbol.alignmentRect.width) / 2) * rasterScale).rounded() / rasterScale
        let symbolFrames = frames(activeSymbol, x: symbolX, center: titleInkFrame.midY, upperTie: true)
        symbolInkFrame = symbolFrames.ink
        if showsChevron { Self.drawInkImage(activeSymbol, in: symbolFrames.drawing) }
    }
}

/// Pure AppKit disclosure toggle row (e.g., "Upcoming 7 days", "Completed").
/// Uses a compact pill hover/press highlight hugging only the label instead of a full-width luminous plate.
final class DisclosureRowView: DotistPlainButton {
    private let chevronView = OpticalSymbolView(name: "chevron.right", size: 9, weight: .semibold, color: DotistDesign.faint)
    private let titleView = OpticalTextView(title: "", size: 12, weight: .regular, serif: false, language: "en", color: DotistDesign.faint)

    var expanded: Bool = false {
        didSet {
            chevronView.symbolName = expanded ? "chevron.down" : "chevron.right"
            refreshTone()
        }
    }

    init(title: String, expanded: Bool, language: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: 28))
        self.expanded = expanded
        self.title = ""
        self.feedbackStyle = .none
        self.pressScale = 1.0
        self.pressedCornerRadius = 12
        self.feedbackOutset = CGSize(width: 6, height: -2)
        self.hoverBackground = DotistDesign.rule.withAlphaComponent(0.11)
        self.pressedBackground = DotistDesign.rule.withAlphaComponent(0.18)
        self.onHoverChange = { [weak self] _ in
            self?.refreshTone()
        }
        chevronView.symbolName = expanded ? "chevron.down" : "chevron.right"
        titleView.title = title
        titleView.language = language
        addSubview(chevronView)
        addSubview(titleView)
        refreshTone()
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    private func refreshTone() {
        let activeColor: NSColor = isHovered ? DotistDesign.ink : DotistDesign.faint
        chevronView.tintColor = activeColor
        titleView.textColor = activeColor
    }

    func configure(title: String, expanded: Bool, language: String) {
        self.expanded = expanded
        titleView.title = title
        titleView.language = language
        refreshTone()
        setAccessibilityLabel(title)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        chevronView.frame = CGRect(x: 0, y: (bounds.height - 20) / 2, width: 18, height: 20)
        titleView.frame = CGRect(x: 26, y: 0, width: max(0, bounds.width - 26), height: bounds.height)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 26 + titleView.intrinsicContentSize.width, height: 28)
    }
}

/// Native text geometry, in flipped (top-down) coordinates.
struct TextLineGeometry {
    let lineRect: CGRect
    let baseline: CGFloat
    let inkBounds: CGRect

    init(font: NSFont, in rect: CGRect, sample: String = "中文任务") {
        let reference = sample.isEmpty ? "中文任务" : OpticalMetrics.Script.forText(sample).sample
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: reference, attributes: [.font: font]))
        let measured = CTLineGetImageBounds(line, nil)
        let ink = measured.isNull || measured.isEmpty ? CGRect(x: 0, y: font.descender, width: 0, height: font.ascender - font.descender) : measured
        let height = NSLayoutManager().defaultLineHeight(for: font)
        baseline = rect.midY + ink.midY
        lineRect = CGRect(x: rect.minX, y: baseline - NSLayoutManager().defaultBaselineOffset(for: font), width: rect.width, height: height)
        inkBounds = CGRect(x: rect.minX + ink.minX, y: baseline - ink.maxY, width: ink.width, height: ink.height)
    }
}

/// Native magnifying-glass icon rasterized with identical pixel edge snapping as ComposerTextField.
final class NativeSearchIconView: NSView {
    var pointSize: CGFloat = 12 {
        didSet { if pointSize != oldValue { raster = nil; needsDisplay = true } }
    }
    private var raster: GroupHeaderInkView.InkRaster?
    private var rasterScale: CGFloat = 0
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        raster = nil; needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        raster = nil; needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let scale = NativeRasterScale.current(fallback: window?.backingScaleFactor ?? 1)
        if raster == nil || rasterScale != scale {
            rasterScale = scale
            if let symbol = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: pointSize, weight: .regular)) {
                raster = GroupHeaderInkView.inkImage(size: symbol.size, scale: scale) { point in
                    symbol.draw(at: point, from: .zero, operation: .sourceOver, fraction: 1)
                    DotistDesign.faint.setFill()
                    NSRect(origin: point, size: symbol.size).fill(using: .sourceIn)
                }
            }
        }
        guard let raster else { return }
        let ink = raster.alignmentRect
        let top = raster.size.height - ink.maxY
        let y = floor((bounds.midY - ink.height / 2 - top) * scale) / scale
        GroupHeaderInkView.drawInkImage(raster, in: CGRect(x: bounds.midX - raster.size.width / 2, y: y, width: raster.size.width, height: raster.size.height))
    }
}

/// Shared pure AppKit search row combining NativeSearchIconView and ComposerTextField.
@MainActor
final class SearchRowView: FlippedView, NSTextFieldDelegate {
    let iconView = NativeSearchIconView()
    let textField = ComposerTextField()

    var onTextChange: ((String) -> Void)?
    var onCommit: (() -> Void)?
    var onNavigate: ((Int) -> Bool)?
    var onCancel: (() -> Void)?
    var onFocusChange: ((Bool) -> Void)?

    private var fontSize: CGFloat
    private var language: String
    private var placeholderText: String
    private var typographyObserver: AnyCancellable?

    var text: String {
        get { textField.stringValue }
        set {
            if textField.stringValue != newValue && (textField.currentEditor() as? NSTextView)?.hasMarkedText() != true {
                textField.stringValue = newValue
            }
        }
    }

    init(
        placeholder: String,
        language: String,
        size: CGFloat = 13,
        iconSize: CGFloat = 12,
        identifier: String? = nil
    ) {
        self.placeholderText = placeholder
        self.language = language
        self.fontSize = size
        super.init(frame: .zero)
        iconView.pointSize = iconSize
        textField.rowHeight = max(24, size * 1.5)
        textField.delegate = self
        textField.setAccessibilityLabel(placeholder)
        if let identifier { textField.setAccessibilityIdentifier(identifier) }
        addSubview(iconView)
        addSubview(textField)
        refreshTypography()
        typographyObserver = DotistTypography.shared.$preferences.dropFirst().sink { [weak self] _ in
            self?.refreshTypography()
        }
    }

    required init?(coder: NSCoder) { nil }

    func configure(placeholder: String, language: String) {
        self.placeholderText = placeholder
        self.language = language
        textField.setAccessibilityLabel(placeholder)
        refreshTypography()
    }

    func focusField() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.textField)
        }
    }

    private func refreshTypography() {
        let font = DotistDesign.nativeFont(fontSize, language: language)
        textField.configure(font: font, reference: textField.stringValue.isEmpty ? placeholderText : textField.stringValue)
        textField.placeholderAttributedString = NSAttributedString(
            string: placeholderText,
            attributes: [.font: font, .foregroundColor: DotistDesign.faint]
        )
    }

    override func layout() {
        super.layout()
        let iconH: CGFloat = 24
        iconView.frame = CGRect(x: 0, y: (bounds.height - iconH) / 2, width: 20, height: iconH)
        let fieldH = max(24, fontSize * 1.5)
        let fieldAlignRect = CGRect(x: 32, y: (bounds.height - fieldH) / 2, width: max(0, bounds.width - 32), height: fieldH)
        textField.frame = textField.frame(forAlignmentRect: fieldAlignRect)
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
        if let editor = notification.userInfo?["NSFieldEditor"] as? NSTextView {
            editor.insertionPointColor = DotistDesign.accent
            editor.allowsUndo = true
        }
        onFocusChange?(true)
    }

    func controlTextDidChange(_ notification: Notification) {
        onTextChange?(textField.stringValue)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        onFocusChange?(false)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        if selector == #selector(NSResponder.moveUp(_:)) { return onNavigate?(-1) ?? false }
        if selector == #selector(NSResponder.moveDown(_:)) { return onNavigate?(1) ?? false }
        if selector == #selector(NSResponder.cancelOperation(_:)), let onCancel {
            onCancel()
            return true
        }
        if selector == #selector(NSResponder.insertNewline(_:)) {
            onCommit?()
            return true
        }
        return false
    }
}

/// Keep the live accessibility policy and uptime clock together.
@MainActor
enum LayoutMotionInputs {
    #if DEBUG
    struct Override {
        var now: @MainActor () -> TimeInterval
        var reduceMotion: Bool
    }
    static var testOverride: Override?
    #endif

    static var now: TimeInterval {
        #if DEBUG
        if let testOverride { return testOverride.now() }
        #endif
        return ProcessInfo.processInfo.systemUptime
    }

    static func shouldReduceMotion(_ environmentValue: Bool) -> Bool {
        #if DEBUG
        if let testOverride { return testOverride.reduceMotion }
        #endif
        return environmentValue || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
}

/// A run-loop clock advancing group disclosure smoothly with retargeting support.
@MainActor
final class DisclosureMotion {
    #if DEBUG
    struct Sample {
        let id: ObjectIdentifier
        let event: String
        let uptime: TimeInterval
        let fraction: CGFloat
        let target: CGFloat
        let animating: Bool
    }
    static var trace: ((Sample) -> Void)?
    private static let activeMotions = NSHashTable<DisclosureMotion>.weakObjects()
    static func tickAllActiveForTests() {
        for motion in activeMotions.allObjects {
            motion.timer?.fire()
        }
    }
    private func record(_ event: String, target: CGFloat) {
        Self.trace?(Sample(id: ObjectIdentifier(self), event: event, uptime: ProcessInfo.processInfo.systemUptime,
                           fraction: fraction, target: target, animating: timer != nil))
    }
    #endif

    private(set) var fraction: CGFloat
    var onFractionChanged: ((CGFloat) -> Void)?
    private var timer: Timer?

    init(expanded: Bool) {
        fraction = expanded ? 1 : 0
        #if DEBUG
        Self.activeMotions.add(self)
        #endif
    }

    init(initialFraction: CGFloat) {
        fraction = max(0, min(1, initialFraction))
        #if DEBUG
        Self.activeMotions.add(self)
        #endif
    }

    func setExpanded(_ expanded: Bool, reduceMotion: Bool) {
        let target: CGFloat = expanded ? 1 : 0
        #if DEBUG
        record("retarget", target: target)
        #endif
        timer?.invalidate(); timer = nil
        guard !reduceMotion, abs(target - fraction) > 0.001 else {
            fraction = target
            onFractionChanged?(target)
            #if DEBUG
            record("snap", target: target)
            #endif
            return
        }
        let start = fraction
        let began = LayoutMotionInputs.now
        let duration = 0.22 * Double(abs(target - start))
        let clock = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                let t = min(1, (LayoutMotionInputs.now - began) / duration)
                let eased = t * t * (3 - 2 * t)
                let next = start + (target - start) * eased
                self.fraction = next
                self.onFractionChanged?(next)
                if t >= 1 { timer.invalidate(); self.timer = nil }
                #if DEBUG
                self.record(t >= 1 ? "finish" : "tick", target: target)
                #endif
            }
        }
        timer = clock
        #if DEBUG
        record("start", target: target)
        #endif
        RunLoop.main.add(clock, forMode: .common)
    }

    func stop() { timer?.invalidate(); timer = nil }
    isolated deinit { timer?.invalidate() }
}

/// One visibility contract for painted collapse rows, input geometry and AX.
struct TaskRowVisibility {
    let expanded: Bool
    let fraction: CGFloat
    var interactive: Bool { expanded && fraction >= 1 }
    static func hasUsableFrame(_ frame: CGRect) -> Bool {
        frame.width > 0 && frame.height >= 1 && !frame.isInfinite && !frame.isNull
    }
}
