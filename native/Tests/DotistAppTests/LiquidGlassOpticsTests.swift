import AppKit
import XCTest
@testable import DotistApp

@MainActor
final class LiquidGlassOpticsTests: XCTestCase {
    func testPhysicalRimLeavesInteriorCrystalClearAndExhibitsDualLobeGlare() throws {
        let specs: [(LiquidGlassOpticsRenderer.FormKind, CGSize, CGFloat)] = [
            (.bubble, CGSize(width: 44, height: 44), 22),
            (.strip, CGSize(width: 236, height: 44), 22),
            (.expanded, CGSize(width: 360, height: 616), 18),
        ]
        for dark in [false, true] {
            for (form, size, radius) in specs {
                let cg = try XCTUnwrap(LiquidGlassOpticsRenderer.rimImage(
                    size: size, cornerRadius: radius, form: form, dark: dark, scale: 2
                ))
                let rep = NSBitmapImageRep(cgImage: cg)
                // Interior center must be 100% transparent (zero milky backing)
                let center = try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB))
                XCTAssertEqual(center.alphaComponent, 0, accuracy: 0.002,
                    "Center must stay crystal clear for form=\(form) dark=\(dark)")

                // Top-leading glare peak must be visibly brighter than quiet side flanks
                func peakLuminance(xs: ClosedRange<Int>, ys: ClosedRange<Int>) throws -> CGFloat {
                    var best: CGFloat = 0
                    for y in ys {
                        for x in xs {
                            guard x >= 0, x < rep.pixelsWide, y >= 0, y < rep.pixelsHigh else { continue }
                            let c = try XCTUnwrap(rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                            let lum = (0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent) * c.alphaComponent
                            best = max(best, lum)
                        }
                    }
                    return best
                }

                let topPeak = try peakLuminance(xs: (rep.pixelsWide / 2 - 8)...(rep.pixelsWide / 2 + 8), ys: 0...8)
                let bottomPeak = try peakLuminance(xs: (rep.pixelsWide / 2 - 8)...(rep.pixelsWide / 2 + 8), ys: (rep.pixelsHigh - 9)...(rep.pixelsHigh - 1))
                let rightFlank = try peakLuminance(xs: (rep.pixelsWide - 9)...(rep.pixelsWide - 1), ys: (rep.pixelsHigh / 2 - 8)...(rep.pixelsHigh / 2 + 8))

                XCTAssertGreaterThan(topPeak, 0.25, "Top specular rim must be visible for form=\(form) dark=\(dark)")
                XCTAssertGreaterThan(bottomPeak, 0.14, "Opposite-side caustic bounce must be visible for form=\(form) dark=\(dark)")
                XCTAssertGreaterThan(topPeak, bottomPeak * 1.1, "Primary top-leading glare should lead opposite-side caustic")
                XCTAssertGreaterThan(bottomPeak, rightFlank * 1.15, "Caustic rim should lead quiet perpendicular flank")
            }
        }
    }

    func testFeatheredInteriorMaskTransitionsSmoothlyWithoutHardSeam() throws {
        let size = CGSize(width: 360, height: 616)
        let cg = try XCTUnwrap(LiquidGlassOpticsRenderer.featheredInteriorMask(
            size: size, cornerRadius: 18, insetPt: 1.75, featherPt: 10.5, scale: 1
        ))
        let rep = NSBitmapImageRep(cgImage: cg)
        let midY = rep.pixelsHigh / 2
        // Outer refractive rim (x = 0, 1) must be completely clear (0)
        XCTAssertEqual(try XCTUnwrap(rep.colorAt(x: 0, y: midY)).alphaComponent, 0, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(rep.colorAt(x: 1, y: midY)).alphaComponent, 0, accuracy: 0.01)
        // Mid-feather zone (x = 6) must be strictly intermediate (smooth ramp, no hard step)
        let midFeather = try XCTUnwrap(rep.colorAt(x: 6, y: midY)).alphaComponent
        XCTAssertGreaterThan(midFeather, 0.20)
        XCTAssertLessThan(midFeather, 0.85)
        // Deep interior (x = 24) must be fully opaque (1)
        XCTAssertEqual(try XCTUnwrap(rep.colorAt(x: 24, y: midY)).alphaComponent, 1.0, accuracy: 0.01)
    }

    func testSDRLightRimProvidesVisibleOuterMeniscusOnWhiteWithoutInteriorHaze() throws {
        let size = CGSize(width: 360, height: 616)
        let hdrCG = try XCTUnwrap(LiquidGlassOpticsRenderer.rimImage(
            size: size, cornerRadius: 18, form: .expanded, dark: false, scale: 2, sdr: false
        ))
        let sdrCG = try XCTUnwrap(LiquidGlassOpticsRenderer.rimImage(
            size: size, cornerRadius: 18, form: .expanded, dark: false, scale: 2, sdr: true
        ))
        let hdrRep = NSBitmapImageRep(cgImage: hdrCG)
        let sdrRep = NSBitmapImageRep(cgImage: sdrCG)

        // Interior center must remain 100% transparent on SDR too
        let center = try XCTUnwrap(sdrRep.colorAt(x: sdrRep.pixelsWide / 2, y: sdrRep.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        XCTAssertEqual(center.alphaComponent, 0, accuracy: 0.002)

        // When composited over pure #FFFFFF white, SDR's top outer lip must stay visibly darker than HDR's white clip
        func minWhiteCompositeLum(_ rep: NSBitmapImageRep) throws -> CGFloat {
            let cx = rep.pixelsWide / 2
            var lowest: CGFloat = 1.0
            for y in 0...3 {
                let c = try XCTUnwrap(rep.colorAt(x: cx, y: y)?.usingColorSpace(.sRGB))
                // NSBitmapImageRep.colorAt returns unpremultiplied channels; composite over pure #FFFFFF white:
                let a = c.alphaComponent
                let r = c.redComponent * a + (1 - a)
                let g = c.greenComponent * a + (1 - a)
                let b = c.blueComponent * a + (1 - a)
                let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
                lowest = min(lowest, lum)
            }
            return lowest
        }

        let hdrTopOverWhite = try minWhiteCompositeLum(hdrRep)
        let sdrTopOverWhite = try minWhiteCompositeLum(sdrRep)
        XCTAssertLessThan(sdrTopOverWhite, hdrTopOverWhite, "SDR Light rim must preserve visible outer meniscus contrast over pure white")
        XCTAssertNotNil(DotistDisplayOptics.neutralGlassTint(isDark: false, profile: .standardSDR))
        XCTAssertNotNil(DotistDisplayOptics.neutralGlassTint(isDark: true, profile: .standardSDR), "SDR IPS Dark should receive subtle obsidian anti-wash tint")
        XCTAssertNil(DotistDisplayOptics.neutralGlassTint(isDark: true, profile: .standardHDR), "HDR Mini-LED Dark should stay clear")
    }

    func testContinuousHeadroomProfileAndNestedOpticalLensOptionA() throws {
        let sdrTint = try XCTUnwrap(DotistDisplayOptics.neutralGlassTint(isDark: false, profile: .standardSDR))
        let midXDRTint = try XCTUnwrap(DotistDisplayOptics.neutralGlassTint(isDark: false, profile: DisplayOpticsProfile(headroom: 0.25, isHDRCapable: true)))
        let hdrTint = try XCTUnwrap(DotistDisplayOptics.neutralGlassTint(isDark: false, profile: .standardHDR))
        XCTAssertGreaterThan(sdrTint.alphaComponent, midXDRTint.alphaComponent)
        XCTAssertGreaterThan(midXDRTint.alphaComponent, hdrTint.alphaComponent)

        let nested = TransientGlassView(frame: CGRect(x: 0, y: 0, width: 240, height: 34))
        nested.solidOverride = false
        nested.cornerRadius = 17
        nested.nestedInGlass = true
        nested.layoutSubtreeIfNeeded()
        XCTAssertTrue(nested.debugUsesNestedOpticalLens, "Option A: L3 nested controls must use optical lens layers instead of glass-on-glass")
    }

    func testCompactLiquidDropletHoverGeometryAndSurfaceActivation() throws {
        let size = CGSize(width: 250, height: 48)
        let baseWidth: CGFloat = 96

        let start = CompactLiquidDropletGeometry.compute(in: size, baseWidth: baseWidth, onRight: true, reveal: 0)
        XCTAssertEqual(start.cornerRadius, 22, accuracy: 0.01)
        XCTAssertTrue(start.anchor.contains(start.detail), "At reveal=0 the secondary droplet starts nested inside the anchor pill")
        XCTAssertEqual(start.bridgeGap, 0, accuracy: 0.01)

        let midRight = CompactLiquidDropletGeometry.compute(in: size, baseWidth: baseWidth, onRight: true, reveal: 0.42)
        XCTAssertGreaterThan(midRight.bridgeGap, 8, "Mid-hover must separate the budding droplet across a visible liquid bridge")
        XCTAssertLessThan(midRight.bridgeGap, CompactLiquidDropletGeometry.mergeSpacing, "Bridge gap must stay within NSGlassEffectContainerView merge spacing")
        XCTAssertGreaterThanOrEqual(midRight.detail.width, 44, "Droplet width must never collapse below a full pill circle")
        XCTAssertLessThan(midRight.detail.minX, start.anchor.minX, "Right-anchored pill buds leftward")

        // Left-anchored pill must be the exact horizontal mirror.
        let midLeft = CompactLiquidDropletGeometry.compute(in: size, baseWidth: baseWidth, onRight: false, reveal: 0.42)
        XCTAssertEqual(midLeft.bridgeGap, midRight.bridgeGap, accuracy: 0.01)
        XCTAssertEqual(midLeft.detail.minX, size.width - midRight.detail.maxX, accuracy: 0.01)
        XCTAssertEqual(midLeft.anchor.minX, size.width - midRight.anchor.maxX, accuracy: 0.01)

        let end = CompactLiquidDropletGeometry.compute(in: size, baseWidth: baseWidth, onRight: true, reveal: 1.0)
        XCTAssertEqual(end.bridgeGap, 0, accuracy: 0.01)
        XCTAssertEqual(end.detail.minX, FloatingSurface.compactOpticalInset, accuracy: 0.01)
        XCTAssertEqual(end.detail.maxX, size.width - FloatingSurface.compactOpticalInset, accuracy: 0.01)

        // Surface activation uses NSGlassEffectContainerView during live liquid hover and falls back cleanly under Reduce Transparency.
        let surface = FloatingSurfaceView(frame: CGRect(origin: .zero, size: size))
        surface.reduceTransparencyOverride = false
        surface.increasedContrastOverride = false
        surface.batchUpdate(
            frame: CGRect(origin: .zero, size: size),
            compact: true,
            transitioning: false,
            liquidHoverMorph: true,
            onRight: true,
            reveal: 0.42,
            baseWidth: baseWidth,
            frameInsets: nil
        )
        let droplets = try XCTUnwrap(surface.dropletSurface)
        XCTAssertFalse(droplets.isHidden)
        XCTAssertTrue(surface.glassHost.isHidden)
        XCTAssertEqual(droplets.containerView.spacing, CompactLiquidDropletGeometry.mergeSpacing)

        surface.reduceTransparencyOverride = true
        XCTAssertTrue(droplets.isHidden, "Reduce Transparency must disable droplet glass and use solid fallback")
    }
}
