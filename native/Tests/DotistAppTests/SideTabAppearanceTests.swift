import AppKit
import DotistCore
import QuartzCore
import XCTest
@testable import DotistApp

@MainActor
final class SideTabAppearanceTests: XCTestCase {
    func testOpacityControlsBackgroundAndLeavesExpandedTextOpaque() throws {
        for scheme in [DotistColorScheme.light, .dark] {
            for inward in [false, true] {
                for opacity: UInt8 in [0, 4, 10, 47, 85, 100] {
                    let background = try bitmap(scheme: scheme, inward: inward, opacity: opacity, labels: false)
                    let labeled = try bitmap(scheme: scheme, inward: inward, opacity: opacity, labels: true)
                    let center = try XCTUnwrap(background.colorAt(x: background.pixelsWide / 2, y: 3))
                    XCTAssertEqual(center.alphaComponent, CGFloat(opacity) / 100, accuracy: 0.015)
                    var opaqueTextPixels = 0
                    for y in 8..<26 {
                        for x in 10..<(labeled.pixelsWide - 10) {
                            if (labeled.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.98,
                               (background.colorAt(x: x, y: y)?.alphaComponent ?? 0) < 0.9 {
                                opaqueTextPixels += 1
                            }
                        }
                    }
                    if opacity < 85 { XCTAssertGreaterThan(opaqueTextPixels, 10, "Opacity must apply to the background alone") }
                }
            }
        }
    }

    func testReducedTransparencyAndIncreasedContrastOverrideLowBackgroundOpacity() throws {
        for scheme in [DotistColorScheme.light, .dark] {
            for inward in [false, true] {
                for reduceTransparency in [false, true] {
                    for contrast in [DotistColorContrast.standard, .increased] {
                        let sample = try XCTUnwrap(SideTabsSnapshot.render(names: ["Work projects"], language: "en", scheme: scheme,
                            inward: inward, expanded: true, showLabels: false, opacity: 10,
                            reduceTransparency: reduceTransparency, contrast: contrast))
                        let pixels = NSBitmapImageRep(cgImage: sample.image)
                        let center = try XCTUnwrap(pixels.colorAt(x: pixels.pixelsWide / 2, y: pixels.pixelsHigh / 2))
                        XCTAssertEqual(center.alphaComponent, reduceTransparency || contrast == .increased ? 1 : 0.1, accuracy: 0.015)
                    }
                }
            }
        }
    }

    func testThemeColorIsResolvedAgainForEveryRenderIncludingAllFallback() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-side-tab-colors-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        let neutral = try store.addGroup(name: "Neutral")
        let model = try AppModel(store: store)
        func surface(_ id: String?) throws -> NSColor {
            let sample = try XCTUnwrap(SideTabsSnapshot.render(names: ["Work projects"], language: "en", scheme: .light,
                inward: true, expanded: true, showLabels: false, color: { _ in model.themeColor(forGroup: id) }))
            let pixels = NSBitmapImageRep(cgImage: sample.image)
            return try XCTUnwrap(pixels.colorAt(x: pixels.pixelsWide / 2, y: pixels.pixelsHigh / 2)?.usingColorSpace(.deviceRGB))
        }
        func setAllColor(_ value: String) async throws {
            var patch = DotistSettingsPatch()
            patch.allColor = value
            let succeeded = await withCheckedContinuation { continuation in
                model.updateSettings(patch) { continuation.resume(returning: $0) }
            }
            XCTAssertTrue(succeeded)
            XCTAssertNil(model.error)
        }
        try await setAllColor("red")
        let red = try surface(nil)
        let neutralRed = try surface(neutral.id)
        XCTAssertEqual(red.redComponent, neutralRed.redComponent, accuracy: 0.005)
        try await setAllColor("blue")
        let blue = try surface(nil)
        let neutralBlue = try surface(neutral.id)
        XCTAssertGreaterThan(red.redComponent - blue.redComponent, 0.015)
        XCTAssertGreaterThan(blue.blueComponent - red.blueComponent, 0.015)
        XCTAssertEqual(blue.blueComponent, neutralBlue.blueComponent, accuracy: 0.005)

        model.setGroupColor(neutral.id, .green)
        let deadline = Date().addingTimeInterval(5)
        while model.themeColor(forGroup: neutral.id) != .green && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.themeColor(forGroup: neutral.id), .green)
        let green = try surface(neutral.id)
        XCTAssertGreaterThan(blue.blueComponent - green.blueComponent, 0.015)
        XCTAssertEqual(try surface(nil).blueComponent, blue.blueComponent, accuracy: 0.005)
    }

    private func renderCanvasView(_ view: NSView, size: CGSize, scheme: DotistColorScheme) throws -> NSBitmapImageRep {
        let appearance = scheme.nsAppearance
        view.appearance = appearance
        view.frame = CGRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: max(1, Int(ceil(size.width))),
            pixelsHigh: max(1, Int(ceil(size.height))),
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
        appearance?.performAsCurrentDrawingAppearance {
            view.cacheDisplay(in: view.bounds, to: rep)
        }
        return rep
    }

    /// Independent shape rendered with the same AppKit rasterizer and appearance
    /// as the full canvas. It intentionally uses no production SideTabItemView code.
    private func paperReference(size: CGSize, inward: Bool, scheme: DotistColorScheme, selected: Bool,
                                opacity: UInt8, protection: Int, legacyStroke: Bool = false) throws -> NSBitmapImageRep {
        let radius = min(8, size.width / 2, size.height / 2)
        let rect = CGRect(origin: .zero, size: size)
        let path = DotistContinuousPath.unevenRoundedRect(
            in: rect,
            topLeading: inward ? 0 : radius,
            bottomLeading: inward ? 0 : radius,
            bottomTrailing: inward ? radius : 0,
            topTrailing: inward ? radius : 0,
            flipped: true
        )
        let alpha: Float = protection == 0 ? Float(opacity) / 100 : 1
        var fillCG = NSColor.clear.cgColor
        var strokeCG = NSColor.clear.cgColor
        scheme.nsAppearance?.performAsCurrentDrawingAppearance {
            let fraction: CGFloat = selected ? (protection == 2 ? 0.42 : 0.30) : 0.06
            fillCG = DotistTheme.mix(DotistDesign.paper, with: DotistDesign.ink, by: fraction).cgColor
            strokeCG = DotistDesign.faint.withAlphaComponent(0.45).cgColor
        }
        let view = FlippedView(frame: rect)
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        let group = CALayer()
        group.frame = rect
        group.opacity = alpha
        let shapeLayer = CAShapeLayer()
        shapeLayer.frame = rect
        shapeLayer.path = path
        shapeLayer.fillColor = fillCG
        group.addSublayer(shapeLayer)
        if legacyStroke {
            let strokeLayer = CAShapeLayer()
            strokeLayer.frame = rect
            strokeLayer.path = path
            strokeLayer.fillColor = nil
            strokeLayer.strokeColor = strokeCG
            strokeLayer.lineWidth = 0.75
            group.addSublayer(strokeLayer)
        }
        view.layer?.addSublayer(group)
        return try renderCanvasView(view, size: size, scheme: scheme)
    }

    /// Independent literal shapes in a canvas matching the snapshot's extent
    /// and absolute origins. A cropped tile can rasterize a corner differently.
    private func canvasReference(size: CGSize, tabs: [CGRect], inward: Bool, scheme: DotistColorScheme,
                                 opacity: UInt8, protection: Int, legacyStroke: Bool = false) throws -> NSBitmapImageRep {
        let alpha: Float = protection == 0 ? Float(opacity) / 100 : 1
        let canvas = FlippedView(frame: CGRect(origin: .zero, size: size))
        canvas.wantsLayer = true
        canvas.layer?.backgroundColor = NSColor.clear.cgColor
        canvas.layer?.masksToBounds = false

        var strokeCG = NSColor.clear.cgColor
        scheme.nsAppearance?.performAsCurrentDrawingAppearance {
            strokeCG = DotistDesign.faint.withAlphaComponent(0.45).cgColor
        }

        for (index, rect) in tabs.enumerated() {
            let localBounds = CGRect(origin: .zero, size: rect.size)
            let radius = min(8, rect.width / 2, rect.height / 2)
            let path = DotistContinuousPath.unevenRoundedRect(
                in: localBounds,
                topLeading: inward ? 0 : radius,
                bottomLeading: inward ? 0 : radius,
                bottomTrailing: inward ? radius : 0,
                topTrailing: inward ? radius : 0,
                flipped: true
            )
            var fillCG = NSColor.clear.cgColor
            scheme.nsAppearance?.performAsCurrentDrawingAppearance {
                let fraction: CGFloat = index == 0 ? (protection == 2 ? 0.42 : 0.30) : 0.06
                fillCG = DotistTheme.mix(DotistDesign.paper, with: DotistDesign.ink, by: fraction).cgColor
            }
            let item = FlippedView(frame: rect)
            item.wantsLayer = true
            item.layer?.masksToBounds = true
            let group = CALayer()
            group.frame = localBounds
            group.opacity = alpha
            let shapeLayer = CAShapeLayer()
            shapeLayer.frame = localBounds
            shapeLayer.path = path
            shapeLayer.fillColor = fillCG
            group.addSublayer(shapeLayer)
            if legacyStroke {
                let strokeLayer = CAShapeLayer()
                strokeLayer.frame = localBounds
                strokeLayer.path = path
                strokeLayer.fillColor = nil
                strokeLayer.strokeColor = strokeCG
                strokeLayer.lineWidth = 0.75
                group.addSublayer(strokeLayer)
            }
            item.layer?.addSublayer(group)
            canvas.addSubview(item)
        }
        return try renderCanvasView(canvas, size: size, scheme: scheme)
    }

    /// Capture the actual live AppKit tab tree. Interior coverage must have exactly
    /// the same color at the perimeter; a stroked outline adds differing pixels.
    func testNoOutlinePixelsAndFlushCornersAcrossTransparencyAndAccessibility() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".cache/integration-install/pixel-evidence/side-tabs")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var measurements = ["scheme,inward,expanded,opacity,protection,tab,backgroundAlpha,outlinePixels"]
        var pixelEvidence = ["name,tab,x,y,rectMinX,rectMinY,rectMaxX,rectMaxY,expectedAlpha,red,green,blue,alpha,referenceRed,referenceGreen,referenceBlue,referenceAlpha,visibleDifference"]
        for scheme in [DotistColorScheme.light, .dark] {
            for inward in [false, true] {
                for expanded in [false, true] {
                    for opacity: UInt8 in [0, 4, 85, 100] {
                        for protection in 0...2 {
                            let snapshot = try XCTUnwrap(SideTabsSnapshot.render(names: ["All", "Long project name 工作"], language: "zh-CN",
                                scheme: scheme, inward: inward, expanded: expanded, showLabels: false, opacity: opacity,
                                reduceTransparency: protection == 1, contrast: protection == 2 ? .increased : .standard,
                                color: { _ in .none }))
                            let bitmap = NSBitmapImageRep(cgImage: snapshot.image)
                            let name = "\(scheme)-inward\(inward)-expanded\(expanded)-opacity\(opacity)-protection\(protection)"
                            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent(name + ".png"))
                            let expected = protection == 0 ? CGFloat(opacity) / 100 : 1
                            let reference = try canvasReference(size: CGSize(width: bitmap.pixelsWide, height: bitmap.pixelsHigh),
                                tabs: snapshot.tabs, inward: inward && expanded, scheme: scheme, opacity: opacity, protection: protection)
                            XCTAssertEqual(reference.pixelsWide, bitmap.pixelsWide)
                            XCTAssertEqual(reference.pixelsHigh, bitmap.pixelsHigh)
                            for (index, rect) in snapshot.tabs.enumerated() {
                                let connectionX = Int(inward && expanded ? rect.minX : rect.maxX - 1)
                                let outerX = Int(inward && expanded ? rect.maxX - 1 : rect.minX)
                                let center = try XCTUnwrap(bitmap.colorAt(x: Int(rect.midX), y: Int(rect.midY))?.usingColorSpace(.deviceRGB))
                                XCTAssertEqual(center.alphaComponent, expected, accuracy: 0.005, name)
                                for y in Int(rect.minY)..<Int(rect.maxY) {
                                    XCTAssertEqual(bitmap.colorAt(x: connectionX, y: y)?.alphaComponent ?? 0, expected,
                                                   accuracy: 0.005, "\(name): connection edge must stay square")
                                }
                                for y in [Int(rect.minY), Int(rect.maxY - 1)] {
                                    XCTAssertEqual(bitmap.colorAt(x: outerX, y: y)?.alphaComponent ?? 0, 0, name)
                                }
                                var outlinePixels = 0
                                for y in Int(rect.minY)..<Int(rect.maxY) {
                                    for x in Int(rect.minX)..<Int(rect.maxX) {
                                        let pixel = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                                        if expected == 0 { XCTAssertEqual(pixel.alphaComponent, 0, name); continue }
                                        // Exclude the outer corner's antialias coverage, but
                                        // retain every fully covered boundary pixel.
                                        guard abs(pixel.alphaComponent - expected) < 0.001 else { continue }
                                        let referencePixel = try XCTUnwrap(reference.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                                        let difference = visibleDifference(pixel, referencePixel)
                                        if difference > 1.0 / 255 {
                                            outlinePixels += 1
                                            pixelEvidence.append("\(name),\(index),\(x),\(y),\(rect.minX),\(rect.minY),\(rect.maxX),\(rect.maxY),\(expected),\(pixel.redComponent),\(pixel.greenComponent),\(pixel.blueComponent),\(pixel.alphaComponent),\(referencePixel.redComponent),\(referencePixel.greenComponent),\(referencePixel.blueComponent),\(referencePixel.alphaComponent),\(difference)")
                                        }
                                    }
                                }
                                XCTAssertEqual(outlinePixels, 0, "\(name): no colored outline in selected or unselected tabs")
                                measurements.append("\(scheme),\(inward),\(expanded),\(opacity),\(protection),\(index),\(center.alphaComponent),\(outlinePixels)")
                            }
                        }
                    }
                }
            }
        }
        try measurements.joined(separator: "\n").write(to: directory.appendingPathComponent("pixels.csv"), atomically: true, encoding: .utf8)
        try pixelEvidence.joined(separator: "\n").write(to: directory.appendingPathComponent("outline-pixels.csv"), atomically: true, encoding: .utf8)

        // A panel backdrop makes the two attachment directions inspectable.
        // The tab image is the same full live tree used by the pixel matrix;
        // the rectangle is an illustration, not an activated desktop window.
        for scheme in [DotistColorScheme.light, .dark] {
            for inward in [false, true] {
                for expanded in [false, true] {
                    let tabs = try XCTUnwrap(SideTabsSnapshot.render(names: ["全部", "Work projects 工作计划"], language: "zh-CN",
                        scheme: scheme, inward: inward, expanded: expanded, opacity: 100, color: { _ in .teal }))
                    let panelX: CGFloat = 220
                    let clearance = FloatingSurface.expandedOpticalClearance
                    let canvasSize = CGSize(width: 604, height: 180)
                    let image = try XCTUnwrap(NSBitmapImageRep(
                        bitmapDataPlanes: nil,
                        pixelsWide: Int(canvasSize.width),
                        pixelsHigh: Int(canvasSize.height),
                        bitsPerSample: 8,
                        samplesPerPixel: 4,
                        hasAlpha: true,
                        isPlanar: false,
                        colorSpaceName: .deviceRGB,
                        bytesPerRow: 0,
                        bitsPerPixel: 0
                    ))
                    image.size = canvasSize
                    try XCTUnwrap(image.bitmapData).initialize(repeating: 0, count: image.bytesPerRow * image.pixelsHigh)
                    let graphics = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: image))
                    NSGraphicsContext.saveGraphicsState()
                    let cg = graphics.cgContext
                    cg.translateBy(x: 0, y: canvasSize.height)
                    cg.scaleBy(x: 1, y: -1)
                    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)

                    let panelRect = CGRect(x: panelX + clearance, y: 0, width: 364, height: 180)
                    let panelColor = scheme == .dark ? NSColor(white: 0.2, alpha: 1) : NSColor(white: 0.97, alpha: 1)
                    let tabRect = CGRect(
                        x: panelX + tabs.panelOffsetX,
                        y: SideTabGeometry.topInset,
                        width: CGFloat(tabs.image.width),
                        height: CGFloat(tabs.image.height)
                    )
                    func drawPanel() {
                        cg.setFillColor(panelColor.cgColor)
                        cg.addPath(DotistContinuousPath.roundedRect(in: panelRect, cornerRadius: 20))
                        cg.fillPath()
                    }
                    func drawTabs() {
                        NSImage(cgImage: tabs.image, size: tabRect.size)
                            .draw(in: tabRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                    }
                    if inward && expanded {
                        drawPanel()
                        drawTabs()
                    } else {
                        drawTabs()
                        drawPanel()
                    }
                    graphics.flushGraphics()
                    NSGraphicsContext.restoreGraphicsState()

                    for x in Int(panelX)..<Int(panelX + clearance) {
                        let pixel = try XCTUnwrap(image.colorAt(x: x, y: Int(SideTabGeometry.topInset + SideTabGeometry.height / 2)))
                        XCTAssertEqual(pixel.alphaComponent, 1, accuracy: 1.0 / 255.0, "The glass clearance must not expose the desktop")
                    }
                    try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent("connection-\(scheme)-inward\(inward)-expanded\(expanded).png"))
                }
            }
        }
        print("SIDE TAB FIVE evidence=\(directory.path), screens=\(NSScreen.screens.count); pure AppKit snapshots, no desktop window ordering")
    }

    /// Compare final color over black AND white. Unassociated RGB magnifies
    /// one low-alpha quantization step by 1/alpha; that is not visible contrast.
    /// The existing 1/255 threshold and zero-outline assertion stay unchanged.
    private func visibleDifference(_ a: NSColor, _ b: NSColor) -> CGFloat {
        let lhs = [a.redComponent, a.greenComponent, a.blueComponent]
        let rhs = [b.redComponent, b.greenComponent, b.blueComponent]
        var maximum: CGFloat = 0
        for backdrop: CGFloat in [0, 1] {
            for index in lhs.indices {
                let left: CGFloat = lhs[index] * a.alphaComponent + backdrop * (1 - a.alphaComponent)
                let right: CGFloat = rhs[index] * b.alphaComponent + backdrop * (1 - b.alphaComponent)
                let difference: CGFloat = abs(left - right)
                maximum = max(maximum, difference)
            }
        }
        return maximum
    }

    func testVisibleColorComparisonRetainsLegacyStrokeCounterexample() throws {
        for scheme in [DotistColorScheme.light, .dark] {
            for opacity in [0.85, 1.0] {
                let size = CGSize(width: 120, height: 34)
                let rect = CGRect(origin: .zero, size: size)
                let path = DotistContinuousPath.roundedRect(in: rect, cornerRadius: 8)
                var fillCG = NSColor.clear.cgColor
                var strokeCG = NSColor.clear.cgColor
                scheme.nsAppearance?.performAsCurrentDrawingAppearance {
                    fillCG = DotistDesign.paper.cgColor
                    strokeCG = DotistDesign.faint.withAlphaComponent(0.45).cgColor
                }
                let view = FlippedView(frame: rect)
                view.wantsLayer = true
                view.layer?.masksToBounds = true
                let group = CALayer()
                group.frame = rect
                group.opacity = Float(opacity)
                let fillLayer = CAShapeLayer()
                fillLayer.frame = rect
                fillLayer.path = path
                fillLayer.fillColor = fillCG
                let strokeLayer = CAShapeLayer()
                strokeLayer.frame = rect
                strokeLayer.path = path
                strokeLayer.fillColor = nil
                strokeLayer.strokeColor = strokeCG
                strokeLayer.lineWidth = 0.75
                group.addSublayer(fillLayer)
                group.addSublayer(strokeLayer)
                view.layer?.addSublayer(group)

                let image = try renderCanvasView(view, size: size, scheme: scheme)
                let center = try XCTUnwrap(image.colorAt(x: 60, y: 17)?.usingColorSpace(.deviceRGB))
                var count = 0
                for x in 12..<108 {
                    let pixel = try XCTUnwrap(image.colorAt(x: x, y: 0)?.usingColorSpace(.deviceRGB))
                    if visibleDifference(pixel, center) > 1.0 / 255 { count += 1 }
                }
                XCTAssertGreaterThan(count, 0, "The original 0.75pt stroke must still be rejected at the original threshold")
                print("LEGACY STROKE \(scheme), opacity=\(opacity), visible outline pixels=\(count)")
            }
        }
        // The same reference comparison must reject the old stroke; it cannot
        // merely compare every corner against a center-colored pixel.
        for scheme in [DotistColorScheme.light, .dark] {
            let reference = try paperReference(size: CGSize(width: 120, height: 34), inward: false,
                scheme: scheme, selected: false, opacity: 100, protection: 0)
            let legacy = try paperReference(size: CGSize(width: 120, height: 34), inward: false,
                scheme: scheme, selected: false, opacity: 100, protection: 0, legacyStroke: true)
            var differences = 0
            for y in 0..<34 {
                for x in 0..<120 {
                    let a = try XCTUnwrap(reference.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                    let b = try XCTUnwrap(legacy.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                    if a.alphaComponent == 1 && b.alphaComponent == 1 && visibleDifference(a, b) > 1.0 / 255 { differences += 1 }
                }
            }
            XCTAssertGreaterThan(differences, 0, "Same-path reference must detect a legacy stroke")
        }
        // Exercise the full-canvas comparator at nonzero tab origins as well.
        let controlTabs = [CGRect(x: 72, y: 0, width: 48, height: 34), CGRect(x: 0, y: 40, width: 120, height: 34)]
        for scheme in [DotistColorScheme.light, .dark] {
            let reference = try canvasReference(size: CGSize(width: 120, height: 74), tabs: controlTabs,
                inward: false, scheme: scheme, opacity: 100, protection: 0)
            let legacy = try canvasReference(size: CGSize(width: 120, height: 74), tabs: controlTabs,
                inward: false, scheme: scheme, opacity: 100, protection: 0, legacyStroke: true)
            var differences = 0
            for rect in controlTabs {
                for y in Int(rect.minY)..<Int(rect.maxY) {
                    for x in Int(rect.minX)..<Int(rect.maxX) {
                        let a = try XCTUnwrap(reference.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                        let b = try XCTUnwrap(legacy.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                        if b.alphaComponent == 1 && visibleDifference(a, b) > 1.0 / 255 { differences += 1 }
                    }
                }
            }
            XCTAssertGreaterThan(differences, 0, "Full-canvas reference must detect the legacy stroke")
        }
        // Exact host outlier replay: unassociated RGB differs by 0.0785653,
        // while composited RGB differs by 0.003081, below 1/255.
        let a = NSColor(deviceRed: 0.9214347, green: 0.9214347, blue: 0.9214347, alpha: 10.0 / 255)
        let b = NSColor(deviceRed: 1, green: 1, blue: 1, alpha: 10.0 / 255)
        XCTAssertGreaterThan(abs(a.redComponent - b.redComponent), 1.0 / 255)
        XCTAssertLessThan(visibleDifference(a, b), 1.0 / 255)
    }

    private func bitmap(scheme: DotistColorScheme, inward: Bool, opacity: UInt8, labels: Bool) throws -> NSBitmapImageRep {
        let sample = try XCTUnwrap(SideTabsSnapshot.render(names: ["Work projects"], language: "en", scheme: scheme,
            inward: inward, expanded: true, showLabels: labels, opacity: opacity))
        return NSBitmapImageRep(cgImage: sample.image)
    }
}
