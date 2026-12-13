import AppKit
import DotistCore
import XCTest
@testable import DotistApp

/// Full production surfaces and full foreground/background compositions. These
/// checks deliberately do not infer the final contract from isolated paint.
@MainActor
final class ExpandedOpacityContractTests: XCTestCase {
    private let size = CGSize(width: 300, height: 120)

    private final class WindowFixture {
        let window: NSWindow
        let content: NSView

        init(_ view: NSView, size: CGSize, scheme: DotistColorScheme) {
            _ = NSApplication.shared
            content = view
            view.frame = NSRect(origin: .zero, size: size)
            view.appearance = scheme.nsAppearance
            window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.appearance = scheme.nsAppearance
            window.contentView = view
            view.layoutSubtreeIfNeeded()
        }

        func close() { window.close() }

        func descendants<T: NSView>(_ type: T.Type) -> [T] {
            func visit(_ view: NSView) -> [T] {
                ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap(visit)
            }
            return visit(content)
        }

        func capture(scale: CGFloat) async throws -> NSBitmapImageRep {
            await Task.yield()
            content.layoutSubtreeIfNeeded()
            content.displayIfNeeded()
            let rep = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(content.bounds.width * scale),
                pixelsHigh: Int(content.bounds.height * scale),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ))
            rep.size = content.bounds.size
            rep.bitmapData?.initialize(repeating: 0, count: rep.bytesPerRow * rep.pixelsHigh)
            content.cacheDisplay(in: content.bounds, to: rep)
            return rep
        }
    }

    private func makeSurface(
        material: DotistPanelMaterial,
        color: DotistGroupColor,
        scheme: DotistColorScheme,
        reduceTransparency: Bool = false,
        increasedContrast: Bool = false
    ) -> FloatingSurfaceView {
        let surface = FloatingSurfaceView(frame: NSRect(origin: .zero, size: size))
        surface.material = material
        surface.compact = false
        surface.transitioning = false
        surface.onRight = true
        surface.reveal = 1
        surface.groupColor = color
        surface.schemeOverride = scheme
        surface.reduceTransparencyOverride = reduceTransparency
        surface.increasedContrastOverride = increasedContrast
        surface.syncAll()
        return surface
    }

    func testCompleteBackgroundUsesNativeGlassStylesWithoutFrostSlab() async throws {
        _ = NSApplication.shared
        for scheme in [DotistColorScheme.light, .dark] {
            for color in [DotistGroupColor.none, .orange, .pink] {
                for material in DotistPanelMaterial.allCases {
                    let surface = makeSurface(material: material, color: color, scheme: scheme)
                    let fixture = WindowFixture(surface, size: size, scheme: scheme)
                    _ = try await fixture.capture(scale: 1)
                    defer { fixture.close() }
                    let glass = try XCTUnwrap(fixture.descendants(NSGlassEffectView.self).first)
                    let host = try XCTUnwrap(glass.superview as? NativeFloatingGlassHostView)
                    XCTAssertTrue(host.subviews.compactMap { $0 as? NSVisualEffectView }.isEmpty,
                        "Expanded native glass must not stack a separate NSVisualEffectView")
                    let sublayers = try XCTUnwrap(host.pigmentView.layer?.sublayers)
                    let washLayer = try XCTUnwrap(sublayers.first { $0.name == "dotist.wash" })
                    let tintLayer = try XCTUnwrap(sublayers.first { $0.name == "dotist.tint" })
                    let washColor = try XCTUnwrap(washLayer.backgroundColor)
                    let tintColor = try XCTUnwrap(tintLayer.backgroundColor)
                    let expected = ExpandedGlassProfile.resolve(
                        material: material,
                        dark: scheme == .dark,
                        hasGroupColor: color != .none
                    )
                    XCTAssertEqual(glass.style, expected.glassStyle)
                    XCTAssertEqual(Double(glass.alphaValue), 1.0, accuracy: 0.001)
                    XCTAssertEqual(Double(washColor.alpha), 0.0, accuracy: 0.001)
                    XCTAssertEqual(Double(tintColor.alpha), expected.tintAlpha, accuracy: 0.001)
                }
            }
        }
    }

    /// Exercise the center composition across both native glass styles with independent foreground ink.
    func testNativeWindowCompositionKeepsTextOpaqueAcrossMaterialModes() async throws {
        _ = NSApplication.shared
        for scheme in [DotistColorScheme.light, .dark] {
            for material in DotistPanelMaterial.allCases {
                let referenceSurface = makeSurface(material: material, color: .pink, scheme: scheme)
                let reference = WindowFixture(referenceSurface, size: size, scheme: scheme)
                let expected = try await reference.capture(scale: 1)
                reference.close()

                let composed = FlippedView(frame: NSRect(origin: .zero, size: size))
                composed.wantsLayer = true
                composed.appearance = scheme.nsAppearance
                let background = makeSurface(material: material, color: .pink, scheme: scheme)
                composed.addSubview(background)
                let label = NSTextField(labelWithString: "Readable sample text")
                label.font = NSFont.systemFont(ofSize: 16)
                label.textColor = DotistDesign.ink
                label.alignment = .center
                label.sizeToFit()
                label.frame = NSRect(
                    x: (size.width - label.bounds.width) / 2,
                    y: (size.height - label.bounds.height) / 2,
                    width: label.bounds.width,
                    height: label.bounds.height
                )
                composed.addSubview(label)

                let fixture = WindowFixture(composed, size: size, scheme: scheme)
                let actual = try await fixture.capture(scale: 1)
                fixture.close()
                for (x, y) in [(60, 25), (150, 25), (240, 95)] {
                    let a = try XCTUnwrap(actual.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                    let b = try XCTUnwrap(expected.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                    XCTAssertEqual(a.alphaComponent, b.alphaComponent, accuracy: 0.015, "Center alpha at \(scheme), material=\(material)")
                    for (aa, bb) in [(a.redComponent, b.redComponent), (a.greenComponent, b.greenComponent), (a.blueComponent, b.blueComponent)] {
                        XCTAssertEqual(aa * a.alphaComponent, bb * b.alphaComponent, accuracy: 0.015,
                            "Center pigment at \(scheme), material=\(material)")
                    }
                }
                var maxInk: CGFloat = 0
                for y in 45..<75 { for x in 60..<240 { maxInk = max(maxInk, actual.colorAt(x: x, y: y)?.alphaComponent ?? 0) } }
                XCTAssertGreaterThan(maxInk, 0.9, "Background material must not fade foreground text")
            }
        }
    }

    func testAccessibilityKeepsWholeBackgroundOpaqueInBothMaterialModes() throws {
        for scheme in [DotistColorScheme.light, .dark] {
            for material in DotistPanelMaterial.allCases {
                for protection in 1...2 {
                    let surface = makeSurface(
                        material: material,
                        color: .pink,
                        scheme: scheme,
                        reduceTransparency: protection == 1,
                        increasedContrast: protection == 2
                    )
                    let image = try XCTUnwrap(renderAppKitView(
                        surface,
                        size: size,
                        scale: 2,
                        appearance: scheme == .dark ? .darkAqua : .aqua
                    ))
                    XCTAssertEqual(try XCTUnwrap(image.colorAt(x: 300, y: 120)).alphaComponent, 1, accuracy: 0.01)
                }
            }
        }
    }
}
