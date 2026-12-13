import AppKit
import DotistCore
import QuartzCore
import XCTest
@testable import DotistApp

/// Diagnostic captures, never visual acceptance for WindowServer refraction.
/// Keep each case in its own hidden window: compositor effects can clear the
/// entire cacheDisplay target, contaminating siblings on a single large board.
@MainActor
final class TransientGlassComparisonTests: XCTestCase {
    private enum GlassStyle {
        case regular, clear, identity
    }

    private struct Variant {
        let name: String
        var glass: GlassStyle = .regular
        var tint = "production"
        var interactive = true
        var container = "none"
        var layer = "none"
    }

    private final class StripedBackdropView: FlippedView {
        let scheme: DotistColorScheme

        init(frame: CGRect, scheme: DotistColorScheme) {
            self.scheme = scheme
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
        }

        required init?(coder: NSCoder) { nil }
        override var isOpaque: Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            (scheme == .dark ? NSColor(white: 0.08, alpha: 1) : NSColor(white: 0.90, alpha: 1)).setFill()
            bounds.fill()
            guard let cg = NSGraphicsContext.current?.cgContext else { return }
            cg.saveGState()
            defer { cg.restoreGState() }
            cg.translateBy(x: bounds.midX, y: bounds.midY)
            cg.rotate(by: 18 * .pi / 180)
            let stripeW: CGFloat = 10
            let gap: CGFloat = 14
            let totalW = CGFloat(20) * stripeW + CGFloat(19) * gap
            for index in 0..<20 {
                let x = -totalW / 2 + CGFloat(index) * (stripeW + gap)
                let color = index.isMultiple(of: 2)
                    ? NSColor.systemOrange.withAlphaComponent(0.45)
                    : NSColor.systemBlue.withAlphaComponent(0.45)
                color.setFill()
                CGRect(x: x, y: -bounds.height * 2, width: stripeW, height: bounds.height * 4).fill()
            }
        }
    }

    private final class WindowFixture {
        let window: NSWindow
        let root: NSView

        init(content: NSView, size: CGSize, scheme: DotistColorScheme) {
            _ = NSApplication.shared
            root = content
            root.frame = CGRect(origin: .zero, size: size)
            window = NSWindow(
                contentRect: CGRect(origin: .zero, size: size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = root
            root.layoutSubtreeIfNeeded()
        }

        func capture(scale: CGFloat) async throws -> NSBitmapImageRep {
            await Task.yield()
            root.layoutSubtreeIfNeeded()
            root.displayIfNeeded()
            let rep = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(ceil(root.bounds.width * scale)),
                pixelsHigh: Int(ceil(root.bounds.height * scale)),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ))
            rep.size = root.bounds.size
            try XCTUnwrap(rep.bitmapData).initialize(repeating: 0, count: rep.bytesPerRow * rep.pixelsHigh)
            root.cacheDisplay(in: root.bounds, to: rep)
            return rep
        }

        func descendants<T: NSView>(_ type: T.Type) -> [T] {
            func visit(_ view: NSView) -> [T] {
                ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap(visit)
            }
            return visit(root)
        }

        func close() { window.close() }
    }

    private var variants: [Variant] {
        [Variant(name: "production", layer: "production"),
         Variant(name: "regular"),
         Variant(name: "clear", glass: .clear),
         Variant(name: "identity", glass: .identity),
         Variant(name: "regular-no-tint", tint: "none"),
         Variant(name: "regular-weak-tint", tint: "weak"),
         Variant(name: "regular-strong-tint", tint: "strong"),
         Variant(name: "clear-no-tint", glass: .clear, tint: "none"),
         Variant(name: "clear-weak-tint", glass: .clear, tint: "weak"),
         Variant(name: "clear-strong-tint", glass: .clear, tint: "strong"),
         Variant(name: "regular-not-interactive", interactive: false),
         Variant(name: "clear-not-interactive", glass: .clear, interactive: false),
         Variant(name: "regular-separate-containers", container: "separate"),
         Variant(name: "regular-shared-container", container: "shared"),
         Variant(name: "clear-shared-container", glass: .clear, container: "shared"),
         Variant(name: "identity-shared-container", glass: .identity, container: "shared"),
         Variant(name: "diagnostic-paper-overlay", layer: "paper"),
         Variant(name: "diagnostic-double-glass", layer: "double"),
         Variant(name: "diagnostic-double-clip", layer: "clip")]
    }

    private func makeBareGlass(_ variant: Variant, frame: CGRect, scheme: DotistColorScheme) -> NSView {
        guard variant.glass != .identity else {
            let clear = FlippedView(frame: frame)
            clear.wantsLayer = true
            clear.layer?.cornerRadius = 24
            clear.layer?.cornerCurve = .continuous
            return clear
        }
        let glass = NSGlassEffectView(frame: frame)
        glass.style = variant.glass == .clear ? .clear : .regular
        glass.cornerRadius = 24
        switch variant.tint {
        case "none":
            glass.tintColor = nil
        case "weak":
            let base = DotistTheme.tint(.orange, scheme)
            glass.tintColor = base.withAlphaComponent(base.alphaComponent / 3)
        case "strong":
            glass.tintColor = DotistTheme.tint(.orange, scheme).withAlphaComponent(1)
        default:
            glass.tintColor = DotistTheme.tint(.orange, scheme)
        }
        if #available(macOS 27.0, *) {
            let selector = NSSelectorFromString("setEffectIsInteractive:")
            if glass.responds(to: selector) {
                glass.setValue(variant.interactive, forKey: "effectIsInteractive")
            }
        }
        return glass
    }

    private func surface(_ variant: Variant, width: CGFloat, scheme: DotistColorScheme) -> NSView {
        let rect = CGRect(x: 0, y: 0, width: width, height: 48)
        let container = FlippedView(frame: rect)
        container.wantsLayer = true

        let materialView: NSView
        switch variant.layer {
        case "production":
            let view = FloatingSurfaceView(frame: rect)
            view.material = .regular
            view.compact = true
            view.transitioning = false
            view.onRight = true
            view.reveal = 1
            view.groupColor = .orange
            view.reduceTransparencyOverride = false
            view.increasedContrastOverride = false
            view.schemeOverride = scheme
            view.syncAll()
            materialView = view
        case "paper":
            let wrapper = FlippedView(frame: rect)
            wrapper.wantsLayer = true
            wrapper.addSubview(makeBareGlass(variant, frame: rect, scheme: scheme))
            let overlay = CALayer()
            overlay.frame = rect
            overlay.cornerRadius = 24
            overlay.cornerCurve = .continuous
            overlay.backgroundColor = DotistDesign.resolve(DotistDesign.paper.withAlphaComponent(0.3), in: scheme.nsAppearance)
            wrapper.layer?.addSublayer(overlay)
            materialView = wrapper
        case "double":
            let outer = makeBareGlass(variant, frame: rect, scheme: scheme)
            let inner = makeBareGlass(variant, frame: rect, scheme: scheme)
            outer.addSubview(inner)
            materialView = outer
        case "clip":
            let clip1 = FlippedView(frame: rect)
            clip1.wantsLayer = true
            clip1.layer?.cornerRadius = 24
            clip1.layer?.cornerCurve = .continuous
            clip1.layer?.masksToBounds = true
            let clip2 = FlippedView(frame: rect)
            clip2.wantsLayer = true
            clip2.layer?.cornerRadius = 24
            clip2.layer?.cornerCurve = .continuous
            clip2.layer?.masksToBounds = true
            clip2.addSubview(makeBareGlass(variant, frame: rect, scheme: scheme))
            clip1.addSubview(clip2)
            materialView = clip1
        default:
            materialView = makeBareGlass(variant, frame: rect, scheme: scheme)
        }
        container.addSubview(materialView)

        let label = OpticalTextView(
            title: width == 48 ? "7" : "Review the next small thing   7",
            size: width == 48 ? 20 : 13,
            weight: .medium,
            language: "en",
            color: scheme == .dark ? .white : .black
        )
        label.alignment = .center
        label.frame = rect
        container.addSubview(label)
        return container
    }

    private func pair(_ variant: Variant, scheme: DotistColorScheme) -> NSView {
        let pairSize = CGSize(width: 48 + 12 + 240, height: 48)
        let dot = surface(variant, width: 48, scheme: scheme)
        let strip = surface(variant, width: 240, scheme: scheme)
        if variant.container == "shared" {
            let host = NSGlassEffectContainerView(frame: CGRect(origin: .zero, size: pairSize))
            host.spacing = 24
            let inner = FlippedView(frame: CGRect(origin: .zero, size: pairSize))
            dot.frame.origin = .zero
            strip.frame.origin = CGPoint(x: 60, y: 0)
            inner.addSubview(dot)
            inner.addSubview(strip)
            host.contentView = inner
            return host
        } else if variant.container == "separate" {
            let row = FlippedView(frame: CGRect(origin: .zero, size: pairSize))
            let leftContainer = NSGlassEffectContainerView(frame: CGRect(x: 0, y: 0, width: 48, height: 48))
            leftContainer.spacing = 24
            leftContainer.contentView = dot
            let rightContainer = NSGlassEffectContainerView(frame: CGRect(x: 60, y: 0, width: 240, height: 48))
            rightContainer.spacing = 24
            rightContainer.contentView = strip
            row.addSubview(leftContainer)
            row.addSubview(rightContainer)
            return row
        } else {
            let row = FlippedView(frame: CGRect(origin: .zero, size: pairSize))
            dot.frame.origin = .zero
            strip.frame.origin = CGPoint(x: 60, y: 0)
            row.addSubview(dot)
            row.addSubview(strip)
            return row
        }
    }

    func testNativeMaterialContainerTintInteractionAndLayerComparisons() async throws {
        let output = TestArtifacts.optionalDirectory(subdir: "glass2")
        let captures = output?.appendingPathComponent("captures")
        if let captures {
            try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true)
        }
        var records = ["scheme,layout,backdrop,variant,blankAlpha,visible,hostingVisualEffectViews"]
        let canvasSize = CGSize(width: 348, height: 96)
        for scheme in [DotistColorScheme.light, .dark] {
            for layout in ["pair", "dot", "strip"] {
                var images: [(String, NSBitmapImageRep)] = []
                for variant in variants {
                    for hasBackdrop in [false, true] {
                        let canvas = FlippedView(frame: CGRect(origin: .zero, size: canvasSize))
                        canvas.wantsLayer = true
                        canvas.layer?.masksToBounds = true
                        if hasBackdrop {
                            canvas.addSubview(StripedBackdropView(frame: canvas.bounds, scheme: scheme))
                        }
                        let specimen: NSView
                        if layout == "pair" {
                            specimen = pair(variant, scheme: scheme)
                        } else if variant.container != "none" {
                            let w: CGFloat = layout == "dot" ? 48 : 240
                            let container = NSGlassEffectContainerView(frame: CGRect(x: 0, y: 0, width: w, height: 48))
                            container.spacing = 24
                            container.contentView = surface(variant, width: w, scheme: scheme)
                            specimen = container
                        } else {
                            specimen = surface(variant, width: layout == "dot" ? 48 : 240, scheme: scheme)
                        }
                        specimen.frame.origin = CGPoint(
                            x: (canvasSize.width - specimen.frame.width) / 2,
                            y: (canvasSize.height - specimen.frame.height) / 2
                        )
                        canvas.addSubview(specimen)

                        let fixture = WindowFixture(content: canvas, size: canvasSize, scheme: scheme)
                        let bitmap = try await fixture.capture(scale: 2)
                        XCTAssertFalse(fixture.window.isVisible)
                        XCTAssertEqual(bitmap.pixelsWide, 696)
                        XCTAssertEqual(bitmap.pixelsHigh, 192)
                        let name = "\(scheme)-\(layout)-\(variant.name)-backdrop\(hasBackdrop).png"
                        if let captures {
                            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: captures.appendingPathComponent(name))
                        }
                        // Blank point inside the shape, below the text's baseline.
                        let alpha = try XCTUnwrap(bitmap.colorAt(x: (layout == "pair" ? 228 : 174) * 2, y: 64 * 2)).alphaComponent
                        records.append("\(scheme),\(layout),\(hasBackdrop),\(variant.name),\(alpha),\(fixture.window.isVisible),\(fixture.descendants(NSVisualEffectView.self).count)")
                        fixture.close()
                        if hasBackdrop { images.append((variant.name, bitmap)) }
                    }
                }
                if let output {
                    try contactSheet(images, layout: layout, scheme: scheme, output: output)
                }
            }
        }
        if let output {
            try records.joined(separator: "\n").write(to: output.appendingPathComponent("captures.csv"), atomically: true, encoding: .utf8)
            print("GLASS2: 228 hidden native captures and 6 contact sheets in \(output.path); compositor optics are unverified")
        }
    }

    private func contactSheet(_ images: [(String, NSBitmapImageRep)], layout: String, scheme: DotistColorScheme, output: URL) throws {
        // Arrange already captured, unmodified pixels. Labels and this sheet's
        // background are outside the specimen; they are not replacement glass.
        let columns = 3, cellWidth = 744, cellHeight = 250, header = 88
        let rows = (images.count + columns - 1) / columns
        let sheet = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: columns * cellWidth,
            pixelsHigh: rows * cellHeight + header, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: sheet))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        defer { NSGraphicsContext.restoreGraphicsState() }
        let bounds = NSRect(x: 0, y: 0, width: sheet.pixelsWide, height: sheet.pixelsHigh)
        (scheme == .dark ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.96, alpha: 1)).setFill()
        bounds.fill()
        let ink = scheme == .dark ? NSColor.white : NSColor.black
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 20), .foregroundColor: ink]
        ("\(scheme) / \(layout) | Hidden captures | Glass may be absent; NOT desktop visual acceptance" as NSString)
            .draw(at: NSPoint(x: 24, y: sheet.pixelsHigh - 42), withAttributes: attrs)
        for (index, item) in images.enumerated() {
            let x = (index % columns) * cellWidth + 24
            let y = sheet.pixelsHigh - header - (index / columns + 1) * cellHeight
            (item.0 as NSString).draw(at: NSPoint(x: x, y: y + 214), withAttributes: attrs)
            let captured = NSImage(cgImage: try XCTUnwrap(item.1.cgImage), size: NSSize(width: 696, height: 192))
            captured.draw(in: NSRect(x: x, y: y + 12, width: 696, height: 192),
                from: .zero, operation: .sourceOver, fraction: 1)
        }
        try XCTUnwrap(sheet.representation(using: .png, properties: [:]))
            .write(to: output.appendingPathComponent("comparison-\(layout)-\(scheme).png"))
    }
}
