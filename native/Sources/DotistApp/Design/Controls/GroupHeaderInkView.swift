import AppKit
import Combine
import CoreGraphics
import CoreText
import DotistCore
import QuartzCore

enum NativeRasterScale {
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
