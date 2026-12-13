import AppKit
import DotistCore
import QuartzCore
import XCTest
@testable import DotistApp

@MainActor
final class ExpandedGlassMaterialTests: XCTestCase {
    private func renderInWindow(_ view: NSView, size: CGSize, scale: CGFloat = 2, scheme: DotistColorScheme = .light) throws -> NSBitmapImageRep {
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
        window.hasShadow = false
        window.appearance = scheme.nsAppearance
        view.frame = NSRect(origin: .zero, size: size)
        view.appearance = scheme.nsAppearance
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        defer { window.close() }
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: max(1, Int(ceil(size.width * scale))),
            pixelsHigh: max(1, Int(ceil(size.height * scale))),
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
        return rep
    }

    private func continuousMask(size: CGSize, cornerRadius: CGFloat, scale: CGFloat) throws -> NSBitmapImageRep {
        let w = max(1, Int(ceil(size.width * scale)))
        let h = max(1, Int(ceil(size.height * scale)))
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        ctx.addPath(DotistContinuousPath.roundedRect(in: CGRect(origin: .zero, size: size), cornerRadius: cornerRadius))
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fillPath()
        return NSBitmapImageRep(cgImage: try XCTUnwrap(ctx.makeImage()))
    }

    func testThreeFloatingShapesPreserveNativeGlassAcrossMaterialModes() throws {
        _ = NSApplication.shared
        let forms = [(CGSize(width: 260, height: 140), false),
                     (CGSize(width: 44, height: 44), true),
                     (CGSize(width: 178, height: 44), true)]
        for scheme in [DotistColorScheme.light, .dark] {
            for material in DotistPanelMaterial.allCases {
                let expectedStyle: NSGlassEffectView.Style = material == .clear ? .clear : .regular
                for (size, compact) in forms {
                    let surface = FloatingSurfaceView(frame: NSRect(origin: .zero, size: size))
                    surface.material = material
                    surface.compact = compact
                    surface.transitioning = false
                    surface.onRight = true
                    surface.reveal = 1
                    surface.groupColor = .none
                    surface.schemeOverride = scheme
                    surface.reduceTransparencyOverride = false
                    surface.increasedContrastOverride = false
                    _ = try renderInWindow(surface, size: size, scale: 2, scheme: scheme)
                    XCTAssertFalse(surface.glassHost.isHidden)
                    XCTAssertEqual(surface.glassHost.glassView.style, expectedStyle)
                    XCTAssertEqual(surface.glassHost.glassView.alphaValue, 1.0, accuracy: 0.001)
                    XCTAssertGreaterThan(surface.glassHost.glassView.bounds.width, 0)
                    XCTAssertGreaterThan(surface.glassHost.glassView.bounds.height, 0)
                    XCTAssertFalse(surface.glassHost.rimView.isHidden)
                }
            }
        }
    }

    func testExpandedGlassProfileResolvesTwoNativeStylesAndGroupTint() {
        for dark in [false, true] {
            let clearNoColor = ExpandedGlassProfile.resolve(material: .clear, dark: dark, hasGroupColor: false)
            XCTAssertEqual(clearNoColor.glassStyle, .clear)
            XCTAssertEqual(clearNoColor.tintAlpha, 0, accuracy: 0.001)

            let clearWithColor = ExpandedGlassProfile.resolve(material: .clear, dark: dark, hasGroupColor: true)
            XCTAssertEqual(clearWithColor.glassStyle, .clear)
            XCTAssertEqual(clearWithColor.tintAlpha, dark ? 0.035 : 0.025, accuracy: 0.001)

            let regularNoColor = ExpandedGlassProfile.resolve(material: .regular, dark: dark, hasGroupColor: false)
            XCTAssertEqual(regularNoColor.glassStyle, .regular)
            XCTAssertEqual(regularNoColor.tintAlpha, 0, accuracy: 0.001)

            let regularWithColor = ExpandedGlassProfile.resolve(material: .regular, dark: dark, hasGroupColor: true)
            XCTAssertEqual(regularWithColor.glassStyle, .regular)
            XCTAssertEqual(regularWithColor.tintAlpha, dark ? GlassTintMaterial.expandedDarkTint : GlassTintMaterial.expandedLightTint, accuracy: 0.001)
        }
    }

    /// An independent plain silhouette supplies the raster allowance. Any alpha
    /// beyond its one-pixel neighborhood is a real exterior plate, not rounding.
    private func exteriorAlpha(_ image: NSBitmapImageRep, size: CGSize, compact: Bool, transitioning: Bool = false, scale: CGFloat) throws -> CGFloat {
        let radius = FloatingSurface.outerCornerRadius(for: size, compact: compact, transitioning: transitioning)
        let mask = try continuousMask(size: size, cornerRadius: radius, scale: scale)
        var maximum: CGFloat = 0
        for y in 0..<image.pixelsHigh {
            for x in 0..<image.pixelsWide {
                // Check the corner areas; the middle of each straight edge is
                // inside the expected silhouette at every transition size.
                if x > Int(25 * scale), x < image.pixelsWide - Int(25 * scale) { continue }
                if y > Int(25 * scale), y < image.pixelsHigh - Int(25 * scale) { continue }
                var inside = false
                for dy in -1...1 { for dx in -1...1 {
                    let xx = x + dx, yy = y + dy
                    if xx >= 0, yy >= 0, xx < mask.pixelsWide, yy < mask.pixelsHigh,
                       (mask.colorAt(x: xx, y: yy)?.alphaComponent ?? 0) > 0 { inside = true }
                } }
                if !inside { maximum = max(maximum, try XCTUnwrap(image.colorAt(x: x, y: y)).alphaComponent) }
            }
        }
        return maximum
    }

    private func assertNoExteriorPlate(_ image: NSBitmapImageRep, size: CGSize, compact: Bool,
                                       transitioning: Bool, scale: CGFloat, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try exteriorAlpha(image, size: size, compact: compact, transitioning: transitioning, scale: scale), 0,
            "Exterior alpha: compact=\(compact), transition=\(transitioning), size=\(size), scale=\(scale)", file: file, line: line)
    }

    func testBoundaryOracleDetectsAnUnmaskedReadingPlate() throws {
        let size = CGSize(width: 171, height: 273)
        for scale: CGFloat in [1, 2] {
            let unmasked = FlippedView(frame: NSRect(origin: .zero, size: size))
            unmasked.wantsLayer = true
            unmasked.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.8).cgColor
            let wrong = try renderInWindow(unmasked, size: size, scale: scale)
            XCTAssertGreaterThan(try exteriorAlpha(wrong, size: size, compact: false, scale: scale), 0.7)

            let masked = FlippedView(frame: NSRect(origin: .zero, size: size))
            masked.wantsLayer = true
            masked.layer?.backgroundColor = NSColor.white.cgColor
            let clip = CAShapeLayer()
            clip.frame = masked.bounds
            clip.path = DotistContinuousPath.roundedRect(in: masked.bounds, cornerRadius: 20)
            masked.layer?.mask = clip
            let correct = try renderInWindow(masked, size: size, scale: scale)
            XCTAssertEqual(try exteriorAlpha(correct, size: size, compact: false, scale: scale), 0)
        }
    }

    func testExpandedAndTransitionBoundaryAlphaWithAccessibilityAndMotion() throws {
        let savedOverride = LayoutMotionInputs.testOverride
        defer { LayoutMotionInputs.testOverride = savedOverride }
        for scale: CGFloat in [1, 2] {
            for protection in 0...2 {
                for reduced in [false, true] {
                    LayoutMotionInputs.testOverride = .init(now: { ProcessInfo.processInfo.systemUptime }, reduceMotion: reduced)
                    for compact in [false, true] {
                        for size in [CGSize(width: 48, height: 48), CGSize(width: 171, height: 273), CGSize(width: 364, height: 620)] {
                            let insets = DotistEdgeInsets(top: 1, leading: 1, bottom: 1, trailing: 1)
                            let surface = FloatingSurfaceView(frame: NSRect(origin: .zero, size: size))
                            surface.material = .regular
                            surface.compact = compact
                            surface.transitioning = true
                            surface.onRight = true
                            surface.reveal = 1
                            surface.groupColor = .pink
                            surface.frameInsets = insets
                            surface.reduceTransparencyOverride = (protection == 1)
                            surface.increasedContrastOverride = (protection == 2)
                            surface.schemeOverride = .light
                            let image = try renderInWindow(surface, size: size, scale: scale)
                            try assertNoExteriorPlate(image, size: size, compact: compact, transitioning: true, scale: scale)
                            if protection > 0 {
                                XCTAssertEqual(try XCTUnwrap(image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)).alphaComponent, 1)
                            }
                        }
                    }
                }
            }
        }
    }

    func testRealPanelMotionKeepsMaterialContainedAtNormalAndReducedDurations() throws {
        _ = NSApplication.shared
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".cache/expanded-glass/motion-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try TaskStore(databasePath: root.appendingPathComponent("fixture.sqlite").path)
        let model = try AppModel(store: store)
        for (reduced, initialX, expectedRight): (Bool, CGFloat, Bool) in [
            (false, 300, false), (false, 900, true), (true, 300, false), (true, 900, true)
        ] {
            let area = NSRect(x: 0, y: 0, width: 1400, height: 1000)
            let initial = NSRect(x: initialX, y: 200, width: 364, height: 620)
            let panel = DotistPanel(contentRect: initial, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            var environment = PanelMotion.Environment()
            environment.pointerEventsEnabled = false
            environment.visibleFrame = { _ in area }
            environment.mouseLocation = { NSPoint(x: -1000, y: -1000) }
            environment.frameAnimationDuration = { compact in reduced ? 0 : (compact ? 0.28 : 0.34) }
            let motion = PanelMotion(model: model, panel: panel, size: initial.size, title: { "Synthetic fixture" }, environment: environment)
            defer { motion.stop(); panel.close() }
            var checkedFrames = 0
            motion.environment.animateFrame = { panel, target, duration, complete in
                XCTAssertTrue(motion.animationInProgress)
                XCTAssertEqual(duration, reduced ? 0 : (motion.bubble ? 0.28 : 0.34))
                let start = panel.frame
                for fraction: CGFloat in reduced ? [1] : [0, 0.25, 0.5, 0.75, 1] {
                    func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * fraction }
                    panel.setFrame(NSRect(x: mix(start.minX, target.minX), y: mix(start.minY, target.minY),
                        width: mix(start.width, target.width), height: mix(start.height, target.height)), display: false)
                    let size = panel.frame.size
                    XCTAssertGreaterThanOrEqual(motion.surfaceInsets.top, 0)
                    XCTAssertLessThanOrEqual(motion.surfaceInsets.top, 2)
                    do {
                        let savedOverride = LayoutMotionInputs.testOverride
                        LayoutMotionInputs.testOverride = .init(now: { ProcessInfo.processInfo.systemUptime }, reduceMotion: reduced)
                        defer { LayoutMotionInputs.testOverride = savedOverride }
                        let surface = FloatingSurfaceView(frame: NSRect(origin: .zero, size: size))
                        surface.material = .regular
                        surface.compact = motion.bubble
                        surface.transitioning = motion.animationInProgress
                        surface.onRight = motion.bubbleOnRight
                        surface.reveal = 1
                        surface.groupColor = .pink
                        surface.frameInsets = motion.surfaceInsets
                        surface.schemeOverride = .light
                        let image = try self.renderInWindow(surface, size: size, scale: 2)
                        try self.assertNoExteriorPlate(image, size: size, compact: motion.bubble, transitioning: true, scale: 2)
                        checkedFrames += 1
                    } catch { XCTFail("Transition render failed: \(error)") }
                }
                XCTAssertEqual(motion.surfaceInsets.top, motion.bubble ? 2 : 0)
                complete()
            }
            motion.toggleBubble(in: area)
            XCTAssertTrue(motion.bubble); XCTAssertFalse(motion.animationInProgress)
            XCTAssertEqual(motion.bubbleOnRight, expectedRight)
            motion.toggleBubble(in: area)
            XCTAssertFalse(motion.bubble); XCTAssertFalse(motion.animationInProgress)
            XCTAssertEqual(panel.frame.size, initial.size)
            XCTAssertEqual(checkedFrames, reduced ? 2 : 10)
        }
    }
}
