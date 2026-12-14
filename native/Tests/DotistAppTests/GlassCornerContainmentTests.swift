import AppKit
import DotistCore
import XCTest
@testable import DotistApp

@MainActor
final class GlassCornerContainmentTests: XCTestCase {
    func testEffectiveScalePreservesFractionalAndIntegerMonitorScales() {
        XCTAssertEqual(LiquidGlassOpticsRenderer.effectiveScale(for: 0.5), 1.0)
        XCTAssertEqual(LiquidGlassOpticsRenderer.effectiveScale(for: 1.0), 1.0)
        XCTAssertEqual(LiquidGlassOpticsRenderer.effectiveScale(for: 1.25), 1.25)
        XCTAssertEqual(LiquidGlassOpticsRenderer.effectiveScale(for: 1.5), 1.5)
        XCTAssertEqual(LiquidGlassOpticsRenderer.effectiveScale(for: 2.0), 2.0)
        XCTAssertEqual(LiquidGlassOpticsRenderer.effectiveScale(for: 2.5), 2.5)
        XCTAssertEqual(LiquidGlassOpticsRenderer.effectiveScale(for: 3.0), 3.0)
        XCTAssertEqual(LiquidGlassOpticsRenderer.effectiveScale(for: 4.0), 3.0)
        XCTAssertEqual(LiquidGlassOpticsRenderer.effectiveScale(for: .nan), 1.0)
    }

    func testPhysicalRimHasZeroPixelsOutsideContinuousCornerAcrossAllScales() throws {
        let specs: [(LiquidGlassOpticsRenderer.FormKind, CGSize, CGFloat)] = TestMatrix.exhaustive
            ? [
                (.bubble, CGSize(width: 44, height: 44), 22),
                (.strip, CGSize(width: 236, height: 44), 22),
                (.expanded, CGSize(width: 360, height: 616), 18),
                (.expanded, CGSize(width: 556, height: 108), 18),
                (.expanded, CGSize(width: 636, height: 436), 18),
            ]
            : [
                (.bubble, CGSize(width: 44, height: 44), 22),
                (.strip, CGSize(width: 236, height: 44), 22),
                (.expanded, CGSize(width: 360, height: 616), 18),
            ]
        let scales: [CGFloat] = TestMatrix.exhaustive ? [1.0, 1.25, 1.5, 2.0, 3.0] : [1.0, 2.0]

        for scale in scales {
            for dark in [false, true] {
                for (form, size, radius) in specs {
                    let cg = try XCTUnwrap(LiquidGlassOpticsRenderer.rimImage(
                        size: size, cornerRadius: radius, form: form, dark: dark, scale: scale
                    ))
                    let expectedW = Int((size.width * scale).rounded())
                    let expectedH = Int((size.height * scale).rounded())
                    XCTAssertEqual(cg.width, expectedW, "Width mismatch for scale=\(scale) form=\(form)")
                    XCTAssertEqual(cg.height, expectedH, "Height mismatch for scale=\(scale) form=\(form)")

                    let buf = try XCTUnwrap(FastPixelBuffer(NSBitmapImageRep(cgImage: cg)))
                    let rect = CGRect(origin: .zero, size: size)
                    let path = DotistContinuousPath.roundedRect(in: rect, cornerRadius: radius)
                    let invScale = 1.0 / scale
                    let cornerZone = Int(ceil((radius * 1.6 + 2) * scale))

                    var exteriorLeakCount = 0
                    var maxLeakAlpha: CGFloat = 0
                    for py in 0..<buf.height {
                        if py >= cornerZone && py < buf.height - cornerZone { continue }
                        let yPt = (CGFloat(py) + 0.5) * invScale
                        for px in 0..<buf.width {
                            if px >= cornerZone && px < buf.width - cornerZone { continue }
                            let aByte = buf.alphaByte(x: px, y: py)
                            guard aByte > 0 else { continue }
                            let xPt = (CGFloat(px) + 0.5) * invScale
                            if !path.contains(CGPoint(x: xPt, y: yPt)) {
                                exteriorLeakCount += 1
                                maxLeakAlpha = max(maxLeakAlpha, CGFloat(aByte) / 255.0)
                            }
                        }
                    }
                    XCTAssertEqual(exteriorLeakCount, 0,
                        "Rim leaked \(exteriorLeakCount) pixels (max alpha \(maxLeakAlpha)) outside continuous corner: form=\(form), dark=\(dark), scale=\(scale), size=\(size)")
                }
            }
        }
    }

    func testFeatheredInteriorMaskScalesDynamicallyAndStaysInsideContinuousCorner() throws {
        let size = CGSize(width: 360, height: 616)
        let radius: CGFloat = 18
        let rect = CGRect(origin: .zero, size: size)
        let path = DotistContinuousPath.roundedRect(in: rect, cornerRadius: radius)

        let scales: [CGFloat] = TestMatrix.exhaustive ? [1.0, 1.5, 2.0, 3.0] : [1.5, 2.0]
        for scale in scales {
            let cg = try XCTUnwrap(LiquidGlassOpticsRenderer.featheredInteriorMask(
                size: size, cornerRadius: radius, insetPt: 1.75, featherPt: 10.0, scale: scale
            ))
            XCTAssertEqual(cg.width, Int((size.width * scale).rounded()), "Mask must scale with display scale \(scale)")
            XCTAssertEqual(cg.height, Int((size.height * scale).rounded()))

            let buf = try XCTUnwrap(FastPixelBuffer(NSBitmapImageRep(cgImage: cg)))
            let invScale = 1.0 / scale
            let cornerZone = Int(ceil((radius * 1.6 + 2) * scale))
            for py in 0..<buf.height {
                if py >= cornerZone && py < buf.height - cornerZone { continue }
                let yPt = (CGFloat(py) + 0.5) * invScale
                for px in 0..<buf.width {
                    if px >= cornerZone && px < buf.width - cornerZone { continue }
                    let aByte = buf.alphaByte(x: px, y: py)
                    guard aByte > 0 else { continue }
                    let xPt = (CGFloat(px) + 0.5) * invScale
                    if !path.contains(CGPoint(x: xPt, y: yPt)) {
                        XCTFail("Interior mask leaked outside continuous corner at (\(px), \(py)) scale=\(scale) alpha=\(aByte)")
                        return
                    }
                }
            }
        }
    }

    func testGlassCornerRadiusIsConcentricAndNeverExceedsInnerHalfSide() {
        XCTAssertEqual(FloatingSurface.glassCornerRadius(
            for: CGSize(width: 48, height: 48), compact: true, transitioning: false, solid: false), 22)
        XCTAssertEqual(FloatingSurface.glassCornerRadius(
            for: CGSize(width: 240, height: 48), compact: true, transitioning: false, solid: false), 22)
        XCTAssertEqual(FloatingSurface.glassCornerRadius(
            for: CGSize(width: 48, height: 48), compact: true, transitioning: false, solid: true), 24)
        XCTAssertEqual(FloatingSurface.glassCornerRadius(
            for: CGSize(width: 364, height: 620), compact: false, transitioning: false, solid: false), 18)
        XCTAssertEqual(FloatingSurface.glassCornerRadius(
            for: CGSize(width: 364, height: 620), compact: false, transitioning: false, solid: true), 20)

        // Transition sizes must stay strictly concentric and <= innerMinSide / 2.
        for side: CGFloat in [48, 64, 96, 128, 240, 364] {
            let r = FloatingSurface.glassCornerRadius(
                for: CGSize(width: side, height: side), compact: false, transitioning: true, solid: false)
            XCTAssertLessThanOrEqual(r, (side - 4) * 0.5)
            XCTAssertGreaterThanOrEqual(r, 18)
            XCTAssertLessThanOrEqual(r, 22)
        }
    }

    func testNativeGlassHostPreservesRefractiveRimAndSyncsMaterialAcrossForms() async throws {
        _ = NSApplication.shared
        let initialSize = CGSize(width: 364, height: 440)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .aqua)
        defer { window.close() }

        let surfaceView = FloatingSurfaceView(frame: NSRect(origin: .zero, size: initialSize))
        surfaceView.groupColor = .orange
        surfaceView.schemeOverride = .light
        surfaceView.reduceTransparencyOverride = false
        surfaceView.increasedContrastOverride = false
        surfaceView.onRight = true
        surfaceView.transitioning = false
        surfaceView.appearance = NSAppearance(named: .aqua)
        window.contentView = surfaceView

        let cases: [(CGSize, Bool, CGFloat, CGFloat)] = [
            (CGSize(width: 364, height: 440), false, 0, 18),
            (CGSize(width: 48, height: 48), true, 0, 22),
            (CGSize(width: 240, height: 48), true, 1, 22),
        ]
        for material in DotistPanelMaterial.allCases {
            let expectedProfile = ExpandedGlassProfile.resolve(material: material, dark: false, hasGroupColor: true)
            for (bounds, compact, reveal, expectedRadius) in cases {
                window.setContentSize(bounds)
                surfaceView.frame = NSRect(origin: .zero, size: bounds)
                surfaceView.material = material
                surfaceView.compact = compact
                surfaceView.reveal = reveal
                surfaceView.syncAll()
                surfaceView.layoutSubtreeIfNeeded()
                await Task.yield()

                let hostView = surfaceView.glassHost
                let glass = hostView.glassView
                let hostLayer = try XCTUnwrap(hostView.layer)
                let pigmentView = hostView.pigmentView
                let pigmentLayer = try XCTUnwrap(pigmentView.layer)
                let sublayers = try XCTUnwrap(pigmentLayer.sublayers)
                let washLayer = try XCTUnwrap(sublayers.first { $0.name == "dotist.wash" })
                let tintLayer = try XCTUnwrap(sublayers.first { $0.name == "dotist.tint" })

                XCTAssertEqual(glass.cornerRadius, expectedRadius, accuracy: 0.01,
                    "NSGlassEffectView cornerRadius mismatch for compact=\(compact) bounds=\(bounds)")
                XCTAssertEqual(glass.style, expectedProfile.glassStyle,
                    "Compact bubble/strip and expanded panel must share native glass style for material=\(material)")
                XCTAssertFalse(hostLayer.masksToBounds,
                    "Host layer must stay unclipped so WindowServer renders 3D refractive edges in the 2pt optical clearance")
                XCTAssertEqual(pigmentLayer.cornerRadius, expectedRadius, accuracy: 0.01)
                XCTAssertEqual(pigmentLayer.cornerCurve, .continuous)
                XCTAssertTrue(pigmentLayer.masksToBounds, "Pigment layer must remain clipped to the inner continuous corner")
                XCTAssertEqual(Double(try XCTUnwrap(washLayer.backgroundColor).alpha), 0.0, accuracy: 0.001,
                    "Hover strip and other forms must not paint a flat wash veil")
                XCTAssertEqual(Double(try XCTUnwrap(tintLayer.backgroundColor).alpha), expectedProfile.tintAlpha, accuracy: 0.001,
                    "All three forms must use unified group tint alpha for material=\(material)")
            }
        }
    }

    func testPhysicalRimRetainsOuterLipHighlightPeakAcrossScales() throws {
        let specs: [(LiquidGlassOpticsRenderer.FormKind, CGSize, CGFloat)] = [
            (.bubble, CGSize(width: 44, height: 44), 22),
            (.strip, CGSize(width: 236, height: 44), 22),
            (.expanded, CGSize(width: 360, height: 616), 18),
        ]
        for scale: CGFloat in [1.0, 2.0] {
            for (form, size, radius) in specs {
                let cg = try XCTUnwrap(LiquidGlassOpticsRenderer.rimImage(
                    size: size, cornerRadius: radius, form: form, dark: false, scale: scale
                ))
                let rep = NSBitmapImageRep(cgImage: cg)
                var topEdgePeak: CGFloat = 0
                let midX = rep.pixelsWide / 2
                let sampleRows = max(1, Int(ceil(1.5 * scale)))
                for py in 0..<sampleRows {
                    let alpha = try XCTUnwrap(rep.colorAt(x: midX, y: py)).alphaComponent
                    topEdgePeak = max(topEdgePeak, alpha)
                }
                XCTAssertGreaterThan(topEdgePeak, 0.72,
                    "Outer lip highlight peak must remain strong at scale=\(scale) form=\(form)")
            }
        }
    }

    func testViewsWindowShadowProfileMatchesVisibleGlassSilhouette() {
        let frameSize = CGSize(width: 1096, height: 816) // 1000x720 + 48pt margin on each side
        let glassProfile = ViewsWindowShadow.shadowProfile(
            frameSize: frameSize, reduceTransparency: false, increasedContrast: false)
        XCTAssertEqual(glassProfile.cornerRadius, 20)
        XCTAssertEqual(glassProfile.rect, CGRect(x: 48, y: 48, width: 1000, height: 720))

        let solidProfile = ViewsWindowShadow.shadowProfile(
            frameSize: frameSize, reduceTransparency: true, increasedContrast: false)
        XCTAssertEqual(solidProfile.cornerRadius, 20)
        XCTAssertEqual(solidProfile.rect, CGRect(x: 48, y: 48, width: 1000, height: 720))
    }

    func testSecondaryGlassWindowsClipCleanlyToContinuousCornerAt1xAnd2x() throws {
        _ = NSApplication.shared
        let model = try AppModel(store: TaskStore(databasePath: ":memory:"))

        func makeWindows() -> [(String, CGSize, NSView)] {
            [
                ("quick-add", CGSize(width: 560, height: 112), QuickAddView(model: model, close: {})),
                ("command-palette", CGSize(width: 640, height: 220), CommandPaletteView(model: model, close: {}, reveal: { _ in }, revealGroup: { _ in }, showViews: {})),
                ("views", CGSize(width: 720, height: 500), ViewsWindowView(model: model)),
            ]
        }

        func continuousMask(size: CGSize, scale: CGFloat) throws -> NSBitmapImageRep {
            let w = Int(ceil(size.width * scale))
            let h = Int(ceil(size.height * scale))
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let ctx = try XCTUnwrap(CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.scaleBy(x: scale, y: scale)
            ctx.addPath(DotistContinuousPath.roundedRect(in: CGRect(origin: .zero, size: size), cornerRadius: DotistDesign.windowCornerRadius))
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fillPath()
            return NSBitmapImageRep(cgImage: try XCTUnwrap(ctx.makeImage()))
        }

        for scale: CGFloat in [1.0, 2.0] {
            for (name, size, view) in makeWindows() {
                if let surface = view.subviews.first(where: { $0 is FloatingSurfaceView }) as? FloatingSurfaceView {
                    surface.reduceTransparencyOverride = true
                    surface.schemeOverride = .light
                    surface.syncAll()
                }
                let window = NSWindow(
                    contentRect: NSRect(origin: .zero, size: size),
                    styleMask: [.borderless],
                    backing: .buffered,
                    defer: false
                )
                window.isReleasedWhenClosed = false
                window.isOpaque = false
                window.backgroundColor = .clear
                window.appearance = NSAppearance(named: .aqua)
                view.frame = NSRect(origin: .zero, size: size)
                view.appearance = NSAppearance(named: .aqua)
                window.contentView = view
                view.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
                defer { window.close() }

                let rep = try XCTUnwrap(NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: Int(ceil(size.width * scale)),
                    pixelsHigh: Int(ceil(size.height * scale)),
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ))
                rep.size = size
                rep.bitmapData?.initialize(repeating: 0, count: rep.bytesPerRow * rep.pixelsHigh)
                view.cacheDisplay(in: view.bounds, to: rep)

                let mask = try continuousMask(size: size, scale: scale)

                let repBuf = try XCTUnwrap(FastPixelBuffer(rep))
                let maskBuf = try XCTUnwrap(FastPixelBuffer(mask))

                let cornerZone = Int(ceil(28 * scale))
                var maxExteriorAlpha: CGFloat = 0
                for py in 0..<repBuf.height {
                    if py >= cornerZone && py < repBuf.height - cornerZone { continue }
                    for px in 0..<repBuf.width {
                        if px >= cornerZone && px < repBuf.width - cornerZone { continue }
                        let aByte = repBuf.alphaByte(x: px, y: py)
                        guard aByte > 0 else { continue }
                        var hasMaskNeighbor = false
                        for dy in -1...1 where !hasMaskNeighbor {
                            for dx in -1...1 {
                                let mx = px + dx, my = py + dy
                                if mx >= 0 && my >= 0 && mx < maskBuf.width && my < maskBuf.height && maskBuf.alphaByte(x: mx, y: my) > 0 {
                                    hasMaskNeighbor = true
                                    break
                                }
                            }
                        }
                        if !hasMaskNeighbor {
                            maxExteriorAlpha = max(maxExteriorAlpha, CGFloat(aByte) / 255.0)
                        }
                    }
                }
                XCTAssertEqual(maxExteriorAlpha, 0,
                    "\(name) leaked exterior corner pixels at scale=\(scale)")
            }
        }
    }
}
