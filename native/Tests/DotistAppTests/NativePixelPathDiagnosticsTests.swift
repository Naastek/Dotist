import AppKit
import DotistCore
import QuartzCore
import XCTest
@testable import DotistApp

/// Compare the same shapes through independent rendering paths. The CSV is
/// evidence, not a replacement for the strict production pixel assertions.
@MainActor
final class NativePixelPathDiagnosticsTests: XCTestCase {
    private final class ShapePathView: FlippedView {
        let pathProvider: (CGRect) -> CGPath
        let mode: Mode

        enum Mode {
            case fill
            case clip
        }

        init(frame: CGRect, mode: Mode, pathProvider: @escaping (CGRect) -> CGPath) {
            self.mode = mode
            self.pathProvider = pathProvider
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = false
        }

        required init?(coder: NSCoder) { nil }
        override var isOpaque: Bool { false }

        override func draw(_ dirtyRect: NSRect) {
            guard let cg = NSGraphicsContext.current?.cgContext else { return }
            cg.saveGState()
            defer { cg.restoreGState() }
            let path = pathProvider(bounds)
            switch mode {
            case .fill:
                cg.setFillColor(NSColor.white.cgColor)
                cg.addPath(path)
                cg.fillPath()
            case .clip:
                cg.addPath(path)
                cg.clip()
                cg.setFillColor(NSColor.white.cgColor)
                cg.fill(bounds)
            }
        }
    }

    private func renderLayerPath(_ view: NSView, size: CGSize, scale: CGFloat) throws -> NSBitmapImageRep {
        let pixelsWide = max(1, Int(ceil(size.width * scale)))
        let pixelsHigh = max(1, Int(ceil(size.height * scale)))
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelsWide,
            pixelsHigh: pixelsHigh,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        rep.size = size
        try XCTUnwrap(rep.bitmapData).initialize(repeating: 0, count: rep.bytesPerRow * rep.pixelsHigh)
        view.frame = NSRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    func testCompareWindowAndRendererShapePaths() async throws {
        _ = NSApplication.shared
        let output = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".cache/integration-install/pixel-evidence/path-comparison")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var records = ["case,path,width,height,x,y,red,green,blue,alpha,centerRed,centerGreen,centerBlue,centerAlpha"]
        let size = CGSize(width: 280, height: 48)
        let shape = FloatingPanelShape(compact: true, transitioning: false, onRight: false, reveal: 0)
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false; panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        defer { panel.close() }

        func makeProductionSolid() -> FloatingSurfaceView {
            let view = FloatingSurfaceView(frame: CGRect(origin: .zero, size: size))
            view.material = .regular
            view.compact = true
            view.transitioning = false
            view.onRight = false
            view.reveal = 0
            view.groupColor = .orange
            view.reduceTransparencyOverride = true
            view.schemeOverride = .light
            view.syncAll()
            return view
        }

        let candidates: [(String, () -> NSView)] = [
            ("reference-fill", { ShapePathView(frame: CGRect(origin: .zero, size: size), mode: .fill) { shape.cgPath(in: $0) } }),
            ("reference-clip", { ShapePathView(frame: CGRect(origin: .zero, size: size), mode: .clip) { shape.cgPath(in: $0) } }),
            ("production-solid", { makeProductionSolid() })
        ]
        for (name, build) in candidates {
            let host = build()
            panel.contentView = host
            host.frame = CGRect(origin: .zero, size: size); host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(35))
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            try XCTUnwrap(bitmap.bitmapData).initialize(repeating: 0, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
            host.cacheDisplay(in: host.bounds, to: bitmap)

            let offscreen = build()
            let scale = CGFloat(bitmap.pixelsWide) / size.width
            let rendered = try renderLayerPath(offscreen, size: size, scale: scale)

            for (path, image) in [("window", bitmap), ("renderer", rendered)] {
                try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent("panel-\(name)-\(path).png"))
                let imageScale = CGFloat(image.pixelsWide) / size.width
                let center = try XCTUnwrap(image.colorAt(x: Int(24 * imageScale), y: Int(24 * imageScale))?.usingColorSpace(.deviceRGB))
                for y in 0..<image.pixelsHigh {
                    for x in 0..<min(image.pixelsWide, Int(50 * imageScale)) {
                        let pixel = try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                        if pixel.alphaComponent > 0 {
                            records.append("\(name),\(path),\(image.pixelsWide),\(image.pixelsHigh),\(x),\(y),\(pixel.redComponent),\(pixel.greenComponent),\(pixel.blueComponent),\(pixel.alphaComponent),\(center.redComponent),\(center.greenComponent),\(center.blueComponent),\(center.alphaComponent)")
                        }
                    }
                }
            }
        }
        // Recreate the exact uneven shape at the dimensions of the host's
        // unselected expanded tab. Compare an opaque flat fill against the
        // same fill with a compositing group, in both native appearances.
        for scheme in [DotistColorScheme.light, .dark] {
            let tabSize = CGSize(width: 179, height: 34)
            let tabPath = DotistContinuousPath.unevenRoundedRect(
                in: CGRect(origin: .zero, size: tabSize),
                topLeading: 8,
                bottomLeading: 8,
                bottomTrailing: 0,
                topTrailing: 0,
                flipped: true
            )
            var fillCG = NSColor.clear.cgColor
            scheme.nsAppearance?.performAsCurrentDrawingAppearance {
                fillCG = DotistTheme.mix(DotistDesign.paper, with: DotistDesign.ink, by: 0.06).cgColor
            }
            for grouped in [false, true] {
                let image = try XCTUnwrap(NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: Int(tabSize.width),
                    pixelsHigh: Int(tabSize.height),
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ))
                image.size = tabSize
                try XCTUnwrap(image.bitmapData).initialize(repeating: 0, count: image.bytesPerRow * image.pixelsHigh)
                let graphics = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: image))
                NSGraphicsContext.saveGraphicsState()
                let cg = graphics.cgContext
                cg.translateBy(x: 0, y: tabSize.height)
                cg.scaleBy(x: 1, y: -1)
                NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
                scheme.nsAppearance?.performAsCurrentDrawingAppearance {
                    if grouped { cg.beginTransparencyLayer(auxiliaryInfo: nil) }
                    cg.setFillColor(fillCG)
                    cg.addPath(tabPath)
                    cg.fillPath()
                    if grouped { cg.endTransparencyLayer() }
                }
                graphics.flushGraphics()
                NSGraphicsContext.restoreGraphicsState()

                let center = try XCTUnwrap(image.colorAt(x: 89, y: 17)?.usingColorSpace(.deviceRGB))
                try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent("tab-\(scheme)-grouped-\(grouped).png"))
                for y in 0..<image.pixelsHigh {
                    for x in 0..<image.pixelsWide {
                        let pixel = try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                        if pixel.alphaComponent > 0 {
                            records.append("tab-\(scheme)-grouped-\(grouped),renderer,\(image.pixelsWide),\(image.pixelsHigh),\(x),\(y),\(pixel.redComponent),\(pixel.greenComponent),\(pixel.blueComponent),\(pixel.alphaComponent),\(center.redComponent),\(center.greenComponent),\(center.blueComponent),\(center.alphaComponent)")
                        }
                    }
                }
            }
        }
        try records.joined(separator: "\n").write(to: output.appendingPathComponent("paths.csv"), atomically: true, encoding: .utf8)
        print("PIXEL PATH COMPARISON \(output.path), screens=\(NSScreen.screens.count)")
    }
}
