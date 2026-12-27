import AppKit
import CoreGraphics
import CoreText
import DotistCore
import QuartzCore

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
    fileprivate static let sharedLayoutManager = NSLayoutManager()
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

    /// Sub-pixel vector ink bounds measurement via CoreText (`CTLineGetImageBounds`),
    /// eliminating 4x bitmap allocation and 65,536-pixel main-thread scans.
    static func text(_ font: NSFont, sample: String) -> Measurement {
        let nsKey = "text|\(textKey(font, sample: sample))" as NSString
        if let cached = table.object(forKey: nsKey) {
            let pt = cached.pointValue
            return Measurement(inkOffset: pt.y, inkOffsetX: pt.x)
        }
        guard !sample.isEmpty else { return Measurement(inkOffset: 0) }
        let attr = NSAttributedString(string: sample, attributes: [.font: font])
        let boxSize = attr.size()
        let line = CTLineCreateWithAttributedString(attr)
        let ink = CTLineGetImageBounds(line, nil)
        guard !ink.isNull, !ink.isEmpty, boxSize.height > 0 else {
            return Measurement(inkOffset: 0)
        }
        let baselineFromTop = sharedLayoutManager.defaultBaselineOffset(for: font)
        let offsetY = (baselineFromTop - ink.midY) - boxSize.height * 0.5
        let offsetX = ink.midX - boxSize.width * 0.5
        let result = Measurement(inkOffset: offsetY, inkOffsetX: offsetX)
        table.setObject(NSValue(point: NSPoint(x: offsetX, y: offsetY)), forKey: nsKey)
        return result
    }

    static func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight = .regular) -> Measurement {
        let canvas = max(28, ceil(size * 1.8))
        return measureCanvas(key: "symbol|\(name)|\(size)|\(weight.rawValue)", width: canvas, height: canvas, scale: 4) { _, rect in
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
        let canvas = max(28, ceil(size * 1.8))
        return measureCanvas(key: "svg|\(name)|\(size)", width: canvas, height: canvas, scale: 4) { cg, rect in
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

/// Native text geometry, in flipped (top-down) coordinates.
struct TextLineGeometry {
    private final class CachedFontLineMetrics: NSObject {
        let lineHeight: CGFloat
        let baselineOffset: CGFloat
        init(lineHeight: CGFloat, baselineOffset: CGFloat) {
            self.lineHeight = lineHeight
            self.baselineOffset = baselineOffset
        }
    }

    private static let metricsLock = NSLock()
    nonisolated(unsafe) private static let sharedLM = NSLayoutManager()
    nonisolated(unsafe) private static let lineMetricsCache: NSCache<NSString, CachedFontLineMetrics> = {
        let cache = NSCache<NSString, CachedFontLineMetrics>()
        cache.countLimit = 256
        return cache
    }()

    private static func lineMetrics(for font: NSFont) -> (height: CGFloat, baseline: CGFloat) {
        let key = "\(font.fontName)|\(font.pointSize)" as NSString
        if let cached = lineMetricsCache.object(forKey: key) {
            return (cached.lineHeight, cached.baselineOffset)
        }
        let pair = metricsLock.withLock {
            (sharedLM.defaultLineHeight(for: font), sharedLM.defaultBaselineOffset(for: font))
        }
        lineMetricsCache.setObject(CachedFontLineMetrics(lineHeight: pair.0, baselineOffset: pair.1), forKey: key)
        return pair
    }

    let lineRect: CGRect
    let baseline: CGFloat
    let inkBounds: CGRect

    init(font: NSFont, in rect: CGRect, sample: String = "中文任务") {
        let isCJK = sample.isEmpty || sample.unicodeScalars.contains(where: { $0.value >= 0x2e80 })
        let isDigits = !isCJK && !sample.isEmpty && sample.allSatisfy({ $0.isNumber || "/:-. ".contains($0) })
        let reference = isCJK ? "中文任务" : (isDigits ? "0123456789" : "Inbox")
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: reference, attributes: [.font: font]))
        let measured = CTLineGetImageBounds(line, nil)
        let ink = measured.isNull || measured.isEmpty ? CGRect(x: 0, y: font.descender, width: 0, height: font.ascender - font.descender) : measured
        let metrics = Self.lineMetrics(for: font)
        baseline = rect.midY + ink.midY
        lineRect = CGRect(x: rect.minX, y: baseline - metrics.baseline, width: rect.width, height: metrics.height)
        inkBounds = CGRect(x: rect.minX + ink.minX, y: baseline - ink.maxY, width: ink.width, height: ink.height)
    }
}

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
