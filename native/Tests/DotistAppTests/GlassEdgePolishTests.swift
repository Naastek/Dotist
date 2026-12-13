import AppKit
import DotistCore
import XCTest
@testable import DotistApp

/// Only the actual AppKit / CoreGraphics optical rim pixels are compared here.
/// Offscreen rendering does not establish WindowServer glass refraction or the native window shadow.
@MainActor
final class GlassEdgePolishTests: XCTestCase {
    private struct Specimen: Identifiable {
        let id: String
        let size: CGSize
        let compact: Bool
        var radius: CGFloat { compact ? 24 : DotistDesign.windowCornerRadius }
        var form: LiquidGlassOpticsRenderer.FormKind {
            compact ? (size.width <= 60 ? .bubble : .strip) : .expanded
        }
    }
    private let specimens = [
        Specimen(id: "ball", size: CGSize(width: 48, height: 48), compact: true),
        Specimen(id: "strip", size: CGSize(width: 240, height: 48), compact: true),
        Specimen(id: "panel", size: CGSize(width: 364, height: 620), compact: false)
    ]

    // Exact b079d6a edge treatment rendered in CoreGraphics; the expanded surface had no edge layer.
    private func previousBitmap(_ specimen: Specimen) throws -> NSBitmapImageRep {
        let scale: CGFloat = 2
        let width = Int(specimen.size.width * scale)
        let height = Int(specimen.size.height * scale)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: space, bitmapInfo: info
        ))
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.scaleBy(x: scale, y: scale)
        if specimen.compact {
            let rect = CGRect(origin: .zero, size: specimen.size)
            let insetRect = rect.insetBy(dx: 0.625, dy: 0.625)
            let strokePath = DotistContinuousPath.roundedRect(in: insetRect, cornerRadius: max(0, specimen.radius - 0.625))
            ctx.addPath(strokePath)
            ctx.setLineWidth(1.25)
            ctx.replacePathWithStrokedPath()
            ctx.clip()
            let colors = [
                CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.85),
                CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.55),
                CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.04),
                CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.12),
                CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.38),
            ] as CFArray
            let locations: [CGFloat] = [0, 0.20, 0.52, 0.78, 1]
            if let gradient = CGGradient(colorsSpace: space, colors: colors, locations: locations) {
                ctx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: 0, y: specimen.size.height),
                    end: CGPoint(x: specimen.size.width, y: 0),
                    options: []
                )
            }
        }
        return NSBitmapImageRep(cgImage: try XCTUnwrap(ctx.makeImage()))
    }

    private func currentBitmap(_ specimen: Specimen, _ scheme: DotistColorScheme) throws -> NSBitmapImageRep {
        let cg = try XCTUnwrap(LiquidGlassOpticsRenderer.rimImage(
            size: specimen.size,
            cornerRadius: specimen.radius,
            form: specimen.form,
            dark: scheme == .dark,
            scale: 2
        ))
        return NSBitmapImageRep(cgImage: cg)
    }

    private func sample(_ image: NSBitmapImageRep, x: Int, y: Int) throws -> NSColor {
        XCTAssertTrue((0..<image.pixelsWide).contains(x) && (0..<image.pixelsHigh).contains(y),
            "Sample (\(x), \(y)) outside \(image.pixelsWide)x\(image.pixelsHigh)")
        guard (0..<image.pixelsWide).contains(x), (0..<image.pixelsHigh).contains(y) else {
            throw NSError(domain: "GlassEdgePolishTests.sample", code: 1)
        }
        return try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
    }

    private func renderWindowBitmap(_ view: NSView, size: CGSize, scale: CGFloat = 2, scheme: DotistColorScheme = .light) throws -> NSBitmapImageRep {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = scheme.nsAppearance
        view.frame = NSRect(origin: .zero, size: size)
        view.appearance = scheme.nsAppearance
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        defer { window.close() }
        let width = Int(size.width * scale), height = Int(size.height * scale)
        let image = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        image.size = size
        image.bitmapData?.initialize(repeating: 0, count: image.bytesPerRow * image.pixelsHigh)
        view.cacheDisplay(in: view.bounds, to: image)
        XCTAssertEqual(image.pixelsWide, width)
        XCTAssertEqual(image.pixelsHigh, height)
        XCTAssertTrue(image.hasAlpha)
        return image
    }

    func testTransparentBitmapControlsAndRendererMetadata() throws {
        let size = CGSize(width: 12, height: 10)
        let controls: [(String, NSColor, CGFloat)] = [
            ("clear", .clear, 0),
            ("black-zero", NSColor.black.withAlphaComponent(0), 0),
            ("black-half", NSColor.black.withAlphaComponent(0.5), 0.5),
            ("black-solid", .black, 1)
        ]
        for (name, color, expected) in controls {
            let view = FlippedView(frame: NSRect(origin: .zero, size: size))
            view.wantsLayer = true
            view.layer?.backgroundColor = color.cgColor
            let fixed = try XCTUnwrap(renderAppKitView(view, size: size, scale: 2))
            let pixel = try sample(fixed, x: 12, y: 10)
            XCTAssertEqual(pixel.alphaComponent, expected, accuracy: 0.01, "Fixed RGBA control: \(name)")
            if expected > 0 { XCTAssertLessThan(pixel.redComponent, 0.01, "Black control must remain black") }
        }
    }

    func testProductionEdgesDifferFromBaselineAndLeaveInteriorClear() throws {
        for scheme in [DotistColorScheme.light, .dark] {
            for specimen in specimens {
                let old = try previousBitmap(specimen)
                let new = try currentBitmap(specimen, scheme)
                let center = try sample(new, x: new.pixelsWide / 2, y: new.pixelsHigh / 2)
                XCTAssertLessThan(center.alphaComponent, 0.01, "\(scheme) \(specimen.id) center")
                var difference: CGFloat = 0
                var edgeAlpha: CGFloat = 0
                for y in stride(from: 0, to: new.pixelsHigh, by: 2) {
                    for x in stride(from: 0, to: new.pixelsWide, by: 2) {
                        let a = try sample(old, x: x, y: y)
                        let b = try sample(new, x: x, y: y)
                        difference += abs(a.alphaComponent - b.alphaComponent)
                            + abs(a.redComponent * a.alphaComponent - b.redComponent * b.alphaComponent)
                        edgeAlpha = max(edgeAlpha, b.alphaComponent)
                    }
                }
                XCTAssertGreaterThan(difference, 5, "The production pixels must differ from b079d6a")
                XCTAssertGreaterThan(edgeAlpha, 0.15, "The edge must be visible")
            }
        }
    }

    func testEdgeContainsOnlyWhitePigment() throws {
        // 1. Pure specular white hairline rim (transitioning mode) must remain strictly > 0.95 white pigment.
        for scheme in [DotistColorScheme.light, .dark] {
            for specimen in specimens {
                let rim = PhysicalLiquidGlassRimView(frame: NSRect(origin: .zero, size: specimen.size))
                rim.cornerRadius = specimen.radius
                rim.compact = specimen.compact
                rim.transitioning = true
                rim.isDark = scheme == .dark
                let image = try renderWindowBitmap(rim, size: specimen.size, scale: 2, scheme: scheme)
                var checked = 0
                for y in 0..<image.pixelsHigh {
                    for x in 0..<image.pixelsWide {
                        let pixel = try sample(image, x: x, y: y)
                        guard pixel.alphaComponent >= 0.1 else { continue }
                        checked += 1
                        XCTAssertGreaterThan(pixel.redComponent, 0.95, "Pure white specular rim violated: \(scheme) \(specimen.id) (\(x), \(y))")
                        XCTAssertGreaterThan(pixel.greenComponent, 0.95)
                        XCTAssertGreaterThan(pixel.blueComponent, 0.95)
                    }
                }
                XCTAssertGreaterThan(checked, 0, "Must inspect visible pure-white hairline pixels")
            }
        }

        // 2. Full physical optical rim (LiquidGlassOpticsRenderer.rimImage, which includes the
        //    neutral contact meniscus hairline) must maintain bright white top specular peak and low chroma.
        for scheme in [DotistColorScheme.light, .dark] {
            for specimen in specimens {
                let image = try currentBitmap(specimen, scheme)
                let minChannel: CGFloat = scheme == .dark ? 0.30 : 0.65
                let minTopSpecular: CGFloat = scheme == .dark ? 0.88 : 0.95
                var checked = 0
                var topPeakWhite: CGFloat = 0
                for y in 0..<image.pixelsHigh {
                    for x in 0..<image.pixelsWide {
                        let pixel = try sample(image, x: x, y: y)
                        guard pixel.alphaComponent >= 0.1 else { continue }
                        checked += 1
                        let lo = min(pixel.redComponent, pixel.greenComponent, pixel.blueComponent)
                        let hi = max(pixel.redComponent, pixel.greenComponent, pixel.blueComponent)
                        XCTAssertGreaterThan(lo, minChannel, "Dark smudge: \(scheme) \(specimen.id) (\(x), \(y))")
                        XCTAssertLessThanOrEqual(hi - lo, 0.20, "Excessive chromatic cast: \(scheme) \(specimen.id) (\(x), \(y))")
                        if y < 4 && abs(x - image.pixelsWide / 2) <= 6 {
                            topPeakWhite = max(topPeakWhite, lo)
                        }
                    }
                }
                XCTAssertGreaterThan(checked, 0, "Must inspect visible optical rim pixels")
                XCTAssertGreaterThan(topPeakWhite, minTopSpecular, "Top specular lip must stay bright white: \(scheme) \(specimen.id)")
            }
        }
    }

    func testExpandedMaterialModesAndOpaqueAccessibilityFallback() throws {
        for scheme in [DotistColorScheme.light, .dark] {
            for compact in [false, true] {
                let size = compact ? CGSize(width: 240, height: 48) : CGSize(width: 364, height: 620)
                for material in DotistPanelMaterial.allCases {
                    for solid in [false, true] {
                        let surface = FloatingSurfaceView(frame: NSRect(origin: .zero, size: size))
                        surface.material = material
                        surface.compact = compact
                        surface.transitioning = false
                        surface.onRight = true
                        surface.reveal = 1
                        surface.groupColor = .orange
                        surface.schemeOverride = scheme
                        surface.reduceTransparencyOverride = solid
                        surface.increasedContrastOverride = false
                        let image = try renderWindowBitmap(surface, size: size, scale: 2, scheme: scheme)
                        let center = try sample(image, x: image.pixelsWide / 2, y: image.pixelsHigh / 2)
                        if solid {
                            XCTAssertEqual(center.alphaComponent, 1, accuracy: 0.01)
                        } else if !compact {
                            XCTAssertFalse(surface.glassHost.isHidden)
                            let profile = ExpandedGlassProfile.resolve(material: material,
                                dark: scheme == .dark, hasGroupColor: true)
                            XCTAssertEqual(profile.glassStyle, material == .clear ? .clear : .regular)
                            XCTAssertEqual(surface.glassHost.glassView.style, profile.glassStyle)
                            let tintAlpha = surface.glassHost.pigmentView.tintLayer.backgroundColor?.alpha ?? 0
                            XCTAssertEqual(Double(tintAlpha), profile.tintAlpha, accuracy: 0.001)
                        }
                    }
                }
            }
        }
    }

    func testExpandedNativeGlassOpacityAgainstPreEdgeControl() throws {
        let size = CGSize(width: 364, height: 620)
        for scheme in [DotistColorScheme.light, .dark] {
            let control = NativeFloatingGlassHostView(frame: NSRect(origin: .zero, size: size))
            control.radius = DotistDesign.windowCornerRadius - FloatingSurface.expandedOpticalClearance
            control.compact = false
            control.isDark = scheme == .dark
            control.material = .regular
            control.groupColor = .orange
            control.rimView.isHidden = true
            let expectedAlpha = try sample(try renderWindowBitmap(control, size: size, scale: 2, scheme: scheme), x: 364, y: 620).alphaComponent

            let actual = NativeFloatingGlassHostView(frame: NSRect(origin: .zero, size: size))
            actual.radius = DotistDesign.windowCornerRadius - FloatingSurface.expandedOpticalClearance
            actual.compact = false
            actual.isDark = scheme == .dark
            actual.material = .regular
            actual.groupColor = .orange
            let actualAlpha = try sample(try renderWindowBitmap(actual, size: size, scale: 2, scheme: scheme), x: 364, y: 620).alphaComponent

            print("GLASS OPACITY CONTROL: scheme=\(scheme), material=regular, baseline=\(expectedAlpha), current=\(actualAlpha)")
            XCTAssertEqual(actualAlpha, expectedAlpha, accuracy: 0.01,
                "The added edge must not alter the center; compare native offscreen glass with the pre-edge control")
        }
    }

    func testExpandedEdgeObeysOpacityEndpointsWithoutNativeGlass() throws {
        let size = CGSize(width: 364, height: 620)
        for scheme in [DotistColorScheme.light, .dark] {
            for amount in [0.0, 1.0] {
                let container = FlippedView(frame: NSRect(origin: .zero, size: size))
                container.wantsLayer = true
                let rimView = PhysicalLiquidGlassRimView(frame: container.bounds)
                rimView.cornerRadius = DotistDesign.windowCornerRadius
                rimView.compact = false
                rimView.isDark = scheme == .dark
                rimView.transitioning = false
                rimView.alphaValue = amount
                rimView.updateRim()
                container.addSubview(rimView)
                let image = try renderWindowBitmap(container, size: size, scale: 2, scheme: scheme)
                var peak: CGFloat = 0
                for y in 0..<8 {
                    for x in stride(from: 80, to: 240, by: 2) {
                        peak = max(peak, try sample(image, x: x, y: y).alphaComponent)
                    }
                }
                if amount == 0 { XCTAssertLessThan(peak, 0.01, "The controlled edge must disappear at zero opacity") }
                else { XCTAssertGreaterThan(peak, 0.1, "The controlled edge must be visible at full opacity") }
            }
        }
    }

    func testAccessibilityEnvironmentSelectsOpaqueSurface() throws {
        for scheme in [DotistColorScheme.light, .dark] {
            for compact in [false, true] {
                let size = compact ? CGSize(width: 48, height: 48) : CGSize(width: 364, height: 620)
                for reducedTransparency in [false, true] {
                    let surface = FloatingSurfaceView(frame: NSRect(origin: .zero, size: size))
                    surface.material = .clear
                    surface.compact = compact
                    surface.transitioning = false
                    surface.onRight = true
                    surface.reveal = 1
                    surface.groupColor = .orange
                    surface.schemeOverride = scheme
                    surface.reduceTransparencyOverride = reducedTransparency
                    surface.increasedContrastOverride = !reducedTransparency
                    let image = try renderWindowBitmap(surface, size: size, scale: 2, scheme: scheme)
                    XCTAssertEqual(try sample(image, x: image.pixelsWide / 2, y: image.pixelsHigh / 2).alphaComponent,
                        1, accuracy: 0.01)
                }
            }
        }
    }

    func testWriteBeforeAfterEdgeComparison() throws {
        let boardW = 1400
        let boardH = 1320
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = try XCTUnwrap(CGContext(
            data: nil, width: boardW, height: boardH, bitsPerComponent: 8,
            bytesPerRow: boardW * 4, space: space, bitmapInfo: info
        ))
        ctx.setFillColor(red: 0.85, green: 0.85, blue: 0.85, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: boardW, height: boardH))

        var rowY = boardH - 20
        for scheme in [DotistColorScheme.light, .dark] {
            var x = 20
            let rowHeight = Int(specimens.map(\.size.height).max() ?? 620)
            rowY -= rowHeight
            for specimen in specimens {
                for after in [false, true] {
                    let w = Int(specimen.size.width)
                    let h = Int(specimen.size.height)
                    let cellRect = CGRect(x: x, y: rowY + (rowHeight - h), width: w, height: h)
                    let baseWhite: CGFloat = scheme == .dark ? 0.12 : 0.88
                    ctx.setFillColor(red: baseWhite, green: baseWhite, blue: baseWhite, alpha: 1)
                    ctx.fill(cellRect)
                    ctx.setFillColor(red: 1.0, green: 0.58, blue: 0.0, alpha: 0.30)
                    ctx.fill(CGRect(x: cellRect.minX, y: cellRect.minY, width: cellRect.width / 2, height: cellRect.height))
                    ctx.setFillColor(red: 0.0, green: 0.48, blue: 1.0, alpha: 0.30)
                    ctx.fill(CGRect(x: cellRect.midX, y: cellRect.minY, width: cellRect.width / 2, height: cellRect.height))
                    let overlay = after ? try currentBitmap(specimen, scheme) : try previousBitmap(specimen)
                    if let cg = overlay.cgImage {
                        ctx.draw(cg, in: cellRect)
                    }
                    x += w + 8
                }
                x += 12
            }
            rowY -= 20
        }

        let image = NSBitmapImageRep(cgImage: try XCTUnwrap(ctx.makeImage()))
        XCTAssertEqual(image.pixelsWide, boardW)
        XCTAssertEqual(image.pixelsHigh, boardH)
        if let output = TestArtifacts.optionalDirectory(env: "DOTIST_GLASS_EDGE_ARTIFACTS", subdir: "glass-edge-polish") {
            try XCTUnwrap(image.representation(using: .png, properties: [:]))
                .write(to: output.appendingPathComponent("edge-before-after.png"))
            print("GLASS EDGE POLISH: \(output.path)/edge-before-after.png (offscreen edges only)")
        }
    }
}
