import AppKit
import DotistCore
import QuartzCore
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

    func testZeroGapContinuousSDFHoverReusesSingleGlassHostAndNineSliceRimPlate() throws {
        let fullSize = CGSize(width: 240, height: 48)
        let baseWidth: CGFloat = 48
        let surface = FloatingSurfaceView(frame: CGRect(origin: .zero, size: fullSize))
        surface.reduceTransparencyOverride = false
        surface.increasedContrastOverride = false
        surface.schemeOverride = .light

        var firstRimImage: AnyObject?
        var expandedContentsCenter: CGRect?
        let initialGlassHost = surface.glassHost
        let initialMask = surface.layer?.mask

        for reveal: CGFloat in [0.0, 0.15, 0.42, 0.75, 1.0, 0.5, 0.0] {
            surface.batchUpdate(
                frame: CGRect(origin: .zero, size: fullSize),
                compact: true,
                transitioning: false,
                onRight: true,
                reveal: reveal,
                baseWidth: baseWidth,
                frameInsets: nil
            )
            surface.layoutSubtreeIfNeeded()

            // Single persistent glassHost, never hidden or swapped during compact hover.
            XCTAssertTrue(surface.glassHost === initialGlassHost)
            XCTAssertFalse(surface.glassHost.isHidden, "Glass host must never swap/hide at reveal=\(reveal)")
            XCTAssertTrue(surface.layer?.mask === initialMask, "Silhouette mask must never toggle during hover")
            XCTAssertEqual(surface.subviews.count, 1, "Zero auxiliary droplet subviews may be inserted")

            // Compact rim uses 9-slice contentsCenter from one cached pill plate across 44pt -> 236pt.
            let rim = surface.glassHost.rimView
            XCTAssertTrue(rim.usesCompactNineSlice, "Compact pill must use 9-slice stretching at reveal=\(reveal)")
            let contents = try XCTUnwrap(rim.debugRimImageLayer.contents as AnyObject?)
            let cc = rim.debugRimImageLayer.contentsCenter
            XCTAssertGreaterThan(cc.minX, 0.4)
            XCTAssertLessThan(cc.width, 0.2)
            if let existing = firstRimImage {
                XCTAssertTrue(contents === existing, "Must reuse identical cached CGImage plate across all hover widths")
            } else {
                firstRimImage = contents
            }
            if reveal > 0.1 {
                if let existingCC = expandedContentsCenter {
                    XCTAssertEqual(cc, existingCC, "Guard-banded contentsCenter must stay constant across expanded pill widths")
                } else {
                    expandedContentsCenter = cc
                }
            }
        }

        // Unified compact optics: .bubble and .strip render identical parameters at matching geometry.
        let bubbleCG = try XCTUnwrap(LiquidGlassOpticsRenderer.rimImage(
            size: CGSize(width: 44, height: 44), cornerRadius: 22, form: .bubble, dark: false, scale: 2
        ))
        let stripCG = try XCTUnwrap(LiquidGlassOpticsRenderer.rimImage(
            size: CGSize(width: 44, height: 44), cornerRadius: 22, form: .strip, dark: false, scale: 2
        ))
        XCTAssertTrue(bubbleCG === stripCG, ".bubble and .strip must share unified compact optical parameters")

        // Accessibility fallback hides glass cleanly and keeps solid layer visible.
        surface.reduceTransparencyOverride = true
        XCTAssertTrue(surface.glassHost.isHidden)
    }

    func testExpandedPanelResizeReusesSingleNineSliceRimAndInteriorMaskPlates() throws {
        let sizes = [
            CGSize(width: 320, height: 440),
            CGSize(width: 364, height: 620),
            CGSize(width: 480, height: 700),
            CGSize(width: 720, height: 860),
        ]
        let surface = FloatingSurfaceView(frame: CGRect(origin: .zero, size: sizes[0]))
        surface.reduceTransparencyOverride = false
        surface.increasedContrastOverride = false
        surface.schemeOverride = .light
        surface.groupColor = DotistGroupColor.allCases.first { $0 != .none } ?? .none

        var sharedRimPlate: AnyObject?
        var sharedMaskPlate: AnyObject?

        for size in sizes {
            surface.batchUpdate(
                frame: CGRect(origin: .zero, size: size),
                compact: false,
                transitioning: false,
                onRight: true,
                reveal: 0,
                baseWidth: 48,
                frameInsets: nil
            )
            surface.layoutSubtreeIfNeeded()

            let rim = surface.glassHost.rimView
            XCTAssertTrue(rim.usesExpandedNineSlice, "Expanded panel must stretch a 2D 9-slice rim plate at size=\(size)")
            let rimContents = try XCTUnwrap(rim.debugRimImageLayer.contents as AnyObject?)
            let maskContents = try XCTUnwrap(surface.glassHost.pigmentView.tintMaskLayer.contents as AnyObject?)

            if let existingRim = sharedRimPlate {
                XCTAssertTrue(rimContents === existingRim, "Live window resize must reuse identical 9-slice rim CGImage (0 CPU rerasterization)")
            } else {
                sharedRimPlate = rimContents
            }
            if let existingMask = sharedMaskPlate {
                XCTAssertTrue(maskContents === existingMask, "Live window resize must reuse identical 9-slice interior mask CGImage")
            } else {
                sharedMaskPlate = maskContents
            }
        }
    }

    func testEffectIsInteractiveOnlyOnCompactAndDisabledOnExpandedPanel() throws {
        let host = NativeFloatingGlassHostView(frame: CGRect(x: 0, y: 0, width: 360, height: 600))
        host.compact = false
        host.radius = 18
        host.updateAppearance()
        XCTAssertFalse(host.isInteractiveEffectEnabled, "Expanded panel must disable interactive glass hover shimmer")
        if #available(macOS 27.0, *) {
            if host.glassView.responds(to: NSSelectorFromString("effectIsInteractive")) {
                XCTAssertEqual(host.glassView.value(forKey: "effectIsInteractive") as? Bool, false)
            }
        }

        host.compact = true
        host.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        host.radius = 22
        host.updateAppearance()
        XCTAssertTrue(host.isInteractiveEffectEnabled, "Compact bubble must enable interactive glass")
        if #available(macOS 27.0, *) {
            if host.glassView.responds(to: NSSelectorFromString("effectIsInteractive")) {
                XCTAssertEqual(host.glassView.value(forKey: "effectIsInteractive") as? Bool, true)
            }
        }

        // Bubble luminous press glow illuminates on compact press and clears on release or expand.
        host.setPressed(true, animated: false)
        XCTAssertTrue(host.isPressed)
        XCTAssertEqual(host.pressGlowLayer.opacity, 1.0, accuracy: 0.001)
        XCTAssertGreaterThan(host.pressGlowLayer.backgroundColor?.alpha ?? 0, 0.4)

        host.setPressed(false, animated: false)
        XCTAssertFalse(host.isPressed)
        XCTAssertEqual(host.pressGlowLayer.opacity, 0.0, accuracy: 0.001)
    }

    func testSynchronousHoverTriggerAsymmetricTimingAndReduceMotionCompliance() throws {
        // Asymmetric Emil Kowalski timing: enter 0.22s, exit 0.16s, zero overshoot.
        XCTAssertEqual(FloatingPanelHostView.hoverEnterDuration, 0.22, accuracy: 0.001)
        XCTAssertEqual(FloatingPanelHostView.hoverExitDuration, 0.16, accuracy: 0.001)
        for step in 0...40 {
            let t = Double(step) / 40.0
            let enterVal = DotistUnitCurve.hoverEnter(t)
            let exitVal = DotistUnitCurve.hoverExit(t)
            XCTAssertGreaterThanOrEqual(enterVal, 0.0)
            XCTAssertLessThanOrEqual(enterVal, 1.0001, "Hover enter curve must never overshoot")
            XCTAssertGreaterThanOrEqual(exitVal, 0.0)
            XCTAssertLessThanOrEqual(exitVal, 1.0001, "Hover exit curve must never overshoot")
        }

        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("scheme5-hover-sync-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        var settings = DotistSettingsPatch()
        settings.hoverExpand = true
        _ = try store.updateSettings(settings)
        let model = try AppModel(store: store)

        let panel = DotistPanel(
            contentRect: NSRect(x: 900, y: 100, width: 364, height: 620),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        let input = PanelMotionTestEnvironment()
        let motion = PanelMotion(model: model, panel: panel, size: panel.frame.size, title: { "" }, environment: input.environment)
        defer { motion.stop(); panel.close() }
        let state = TaskPanelState()
        let host = FloatingPanelHostView(
            model: model,
            motion: motion,
            colorState: state,
            title: { "" },
            groupName: nil,
            contextMenu: { _, _ in },
            content: NSView()
        )
        host.frame = NSRect(origin: .zero, size: panel.frame.size)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        motion.toggleBubble(in: input.area, animated: false)
        host.layoutSubtreeIfNeeded()

        // Normal motion: hover animation starts synchronously on the exact same runloop turn as setHover(true).
        let savedMotionOverride = LayoutMotionInputs.testOverride
        defer { LayoutMotionInputs.testOverride = savedMotionOverride }
        LayoutMotionInputs.testOverride = .init(now: { ProcessInfo.processInfo.systemUptime }, reduceMotion: false)

        motion.setHover(true, in: input.area)
        XCTAssertTrue(motion.hovering)
        XCTAssertTrue(host.debugHoverAnimationRunning, "Hover reveal animation must begin synchronously without async hop")

        // Reduce Motion: hover enter and exit complete synchronously in one turn with zero animation timer.
        motion.finishHover(true)
        motion.setHover(false, in: input.area)
        motion.finishHover(false)
        LayoutMotionInputs.testOverride = .init(now: { ProcessInfo.processInfo.systemUptime }, reduceMotion: true)

        let collapsedFrame = panel.frame
        motion.setHover(true, in: input.area)
        XCTAssertFalse(host.debugHoverAnimationRunning, "Reduce Motion must not schedule hover animation timers")
        XCTAssertFalse(motion.hoverAnimating, "Reduce Motion hover enter must complete synchronously")
        XCTAssertEqual(host.debugHoverReveal, 1.0, accuracy: 0.001)
        XCTAssertGreaterThan(panel.frame.width, collapsedFrame.width)

        motion.setHover(false, in: input.area)
        XCTAssertFalse(motion.hoverAnimating, "Reduce Motion hover exit must complete synchronously")
        XCTAssertEqual(host.debugHoverReveal, 0.0, accuracy: 0.001)
        XCTAssertEqual(panel.frame.width, collapsedFrame.width, accuracy: 0.5)
    }

    func testPopAgentLuminousButtonFeedbackAndSolidAccessibilityFallback() throws {
        // Asymmetric tactile durations
        XCTAssertEqual(DotistButtonFeedback.pressInDuration, 0.06, accuracy: 0.001)
        XCTAssertEqual(DotistButtonFeedback.releaseDuration, 0.18, accuracy: 0.001)
        XCTAssertEqual(DotistButtonFeedback.defaultPressScale, 0.97, accuracy: 0.001)

        for isDark in [false, true] {
            // 1. Glass mode: Press brightness > Hover brightness > Rest, alphaValue == 1.0 always.
            let rest = DotistButtonFeedback.resolve(state: .rest, isDark: isDark, solid: false)
            let hover = DotistButtonFeedback.resolve(state: .hover, isDark: isDark, solid: false)
            let press = DotistButtonFeedback.resolve(state: .press, isDark: isDark, solid: false)

            XCTAssertEqual(rest.fill.alphaComponent, 0.0, accuracy: 0.001)
            XCTAssertGreaterThan(hover.fill.alphaComponent, rest.fill.alphaComponent)
            XCTAssertGreaterThan(press.fill.alphaComponent, hover.fill.alphaComponent)
            XCTAssertGreaterThan(press.borderColor.alphaComponent, hover.borderColor.alphaComponent)
            XCTAssertGreaterThan(press.topSheenColor.alphaComponent, hover.topSheenColor.alphaComponent)
            XCTAssertEqual(rest.contentAlpha, 1.0)
            XCTAssertEqual(hover.contentAlpha, 1.0)
            XCTAssertEqual(press.contentAlpha, 1.0)
            XCTAssertEqual(press.scale, 0.97, accuracy: 0.001)

            // 2. Solid / Accessibility mode: distinct high-legibility tonal steps without top glass sheen.
            let solidRest = DotistButtonFeedback.resolve(state: .rest, isDark: isDark, solid: true)
            let solidHover = DotistButtonFeedback.resolve(state: .hover, isDark: isDark, solid: true)
            let solidPress = DotistButtonFeedback.resolve(state: .press, isDark: isDark, solid: true)
            XCTAssertEqual(solidRest.fill.alphaComponent, 0.0, accuracy: 0.001)
            XCTAssertGreaterThan(solidHover.fill.alphaComponent, solidRest.fill.alphaComponent)
            XCTAssertGreaterThan(solidPress.fill.alphaComponent, solidHover.fill.alphaComponent)
            XCTAssertGreaterThan(solidPress.borderColor.alphaComponent, solidHover.borderColor.alphaComponent)
            XCTAssertEqual(solidPress.topSheenColor.alphaComponent, 0.0, accuracy: 0.001)
            XCTAssertEqual(solidPress.contentAlpha, 1.0)
        }

        // 3. Live DotistPlainButton verification: never dims alphaValue to 0.72, illuminates on press, respects solid mode.
        let button = DotistPlainButton(frame: CGRect(x: 0, y: 0, width: 28, height: 28))
        button.appearance = NSAppearance(named: .aqua)
        button.solidSurfaceOverride = false
        button.layoutSubtreeIfNeeded()

        button.setInteractionStateForTesting(hovered: false, pressed: false)
        XCTAssertEqual(button.alphaValue, 1.0, accuracy: 0.001)
        let restFillAlpha = button.feedbackLayer.backgroundColor?.alpha ?? 0

        button.setInteractionStateForTesting(hovered: true, pressed: false)
        XCTAssertEqual(button.alphaValue, 1.0, accuracy: 0.001)
        let hoverFillAlpha = button.feedbackLayer.backgroundColor?.alpha ?? 0
        XCTAssertGreaterThan(hoverFillAlpha, restFillAlpha)
        XCTAssertEqual(button.topSheenLayer.opacity, 1.0, accuracy: 0.001)

        button.setInteractionStateForTesting(hovered: true, pressed: true)
        XCTAssertEqual(button.alphaValue, 1.0, accuracy: 0.001, "Press must NEVER dim button alpha to 0.72")
        let pressFillAlpha = button.feedbackLayer.backgroundColor?.alpha ?? 0
        XCTAssertGreaterThan(pressFillAlpha, hoverFillAlpha, "Press must illuminate brighter than hover")
        XCTAssertEqual(button.topSheenLayer.opacity, 1.0, accuracy: 0.001)

        // Solid accessibility fallback on live button disables glass sheen and uses high-legibility border.
        button.solidSurfaceOverride = true
        XCTAssertEqual(button.alphaValue, 1.0, accuracy: 0.001)
        XCTAssertEqual(button.topSheenLayer.opacity, 0.0, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(button.feedbackLayer.borderWidth, 1.0)
    }

    func testTransitioningRimWhitePurityChromaBoundAndPerimeterContinuity() throws {
        let specimens: [(size: CGSize, radius: CGFloat, form: LiquidGlassOpticsRenderer.FormKind, compact: Bool)] = [
            (CGSize(width: 48, height: 48), 24, .bubble, true),
            (CGSize(width: 240, height: 48), 24, .strip, true),
            (CGSize(width: 364, height: 620), 20, .expanded, false)
        ]

        for scheme in [DotistColorScheme.light, .dark] {
            let isDark = scheme == .dark
            for spec in specimens {
                // 1. Transitioning pure-white hairline rim must stay > 0.95 white pigment.
                let rim = PhysicalLiquidGlassRimView(frame: NSRect(origin: .zero, size: spec.size))
                rim.cornerRadius = spec.radius
                rim.compact = spec.compact
                rim.transitioning = true
                rim.isDark = isDark
                let transRep = try XCTUnwrap(renderAppKitView(rim, size: spec.size, scale: 2, appearance: isDark ? .darkAqua : .aqua))
                let transBuf = try XCTUnwrap(FastPixelBuffer(transRep, colorSpace: .sRGB))
                var checkedTrans = 0
                for y in stride(from: 0, to: transBuf.height, by: 2) {
                    for x in stride(from: 0, to: transBuf.width, by: 2) {
                        guard transBuf.alphaByte(x: x, y: y) >= 26 else { continue }
                        let px = transBuf.rgba(x: x, y: y)
                        checkedTrans += 1
                        XCTAssertGreaterThan(px.r, 0.95)
                        XCTAssertGreaterThan(px.g, 0.95)
                        XCTAssertGreaterThan(px.b, 0.95)
                    }
                }
                XCTAssertGreaterThan(checkedTrans, 0)

                // 2. Full physical rim stays low-chroma with bright top specular and continuous flanks.
                let cg = try XCTUnwrap(LiquidGlassOpticsRenderer.rimImage(
                    size: spec.size, cornerRadius: spec.radius, form: spec.form, dark: isDark, scale: 2
                ))
                let buf = try XCTUnwrap(FastPixelBuffer(NSBitmapImageRep(cgImage: cg)))
                let minChannel: CGFloat = isDark ? 0.30 : 0.65
                let minTopSpecular: CGFloat = isDark ? 0.88 : 0.95
                var topPeak: CGFloat = 0
                var leftPeak: CGFloat = 0
                var rightPeak: CGFloat = 0
                let midY = buf.height / 2
                for y in stride(from: 0, to: buf.height, by: 2) {
                    for x in stride(from: 0, to: buf.width, by: 2) {
                        guard buf.alphaByte(x: x, y: y) >= 26 else { continue }
                        let px = buf.rgba(x: x, y: y)
                        let lo = min(px.r, px.g, px.b)
                        let hi = max(px.r, px.g, px.b)
                        XCTAssertGreaterThan(lo, minChannel)
                        XCTAssertLessThanOrEqual(hi - lo, 0.20)
                        if y < 4 && abs(x - buf.width / 2) <= 6 { topPeak = max(topPeak, lo) }
                    }
                }
                for dx in 0..<8 {
                    let lp = buf.rawBytes(x: dx, y: midY)
                    leftPeak = max(leftPeak, CGFloat(min(lp.r, lp.g, lp.b)) / 255.0)
                    let rp = buf.rawBytes(x: buf.width - 1 - dx, y: midY)
                    rightPeak = max(rightPeak, CGFloat(min(rp.r, rp.g, rp.b)) / 255.0)
                }
                XCTAssertGreaterThan(topPeak, minTopSpecular)
                XCTAssertGreaterThanOrEqual(leftPeak, 0.05, "Continuous left perimeter must stay visible")
                XCTAssertGreaterThanOrEqual(rightPeak, 0.05, "Continuous right perimeter must stay visible")
                XCTAssertEqual(buf.alphaByte(x: buf.width / 2, y: midY), 0, "Rim interior must remain crystal clear")
            }
        }
    }

    func testHDRAndSDRBrightnessAdaptationAcrossTintsAndInteriorGlow() throws {
        func luminance(_ color: NSColor) throws -> CGFloat {
            let c = try XCTUnwrap(color.usingColorSpace(.displayP3) ?? color.usingColorSpace(.sRGB))
            return 0.22897 * c.redComponent + 0.69174 * c.greenComponent + 0.07929 * c.blueComponent
        }

        for color in DotistGroupColor.allCases where color != .none {
            // Light mode: SDR chroma alpha > HDR airy alpha, while both remain bright and sunlit.
            let lightHDR = DotistTheme.tint(color, .light, profile: .standardHDR, largeSurface: true)
            let lightSDR = DotistTheme.tint(color, .light, profile: .standardSDR, largeSurface: true)
            XCTAssertGreaterThan(lightSDR.alphaComponent, lightHDR.alphaComponent)
            XCTAssertGreaterThan(try luminance(lightSDR), try luminance(lightHDR), "Light SDR tint adds brightness lift to resist dullness")

            // Interior glow brightens above raw swatch so Light glass never dims from overlaying pigment.
            let rawSwatch = DotistTheme.swatch(color, scheme: .light)
            let glowHDR = DotistTheme.interiorGlow(color, .light, profile: .standardHDR)
            let glowSDR = DotistTheme.interiorGlow(color, .light, profile: .standardSDR)
            XCTAssertGreaterThan(try luminance(glowHDR), try luminance(rawSwatch))
            XCTAssertGreaterThan(try luminance(glowSDR), try luminance(glowHDR))

            // Dark mode: SDR IPS gets firmer chroma + brightness lift over HDR Mini-LED.
            let darkHDR = DotistTheme.tint(color, .dark, profile: .standardHDR, largeSurface: true)
            let darkSDR = DotistTheme.tint(color, .dark, profile: .standardSDR, largeSurface: true)
            XCTAssertGreaterThan(darkSDR.alphaComponent, darkHDR.alphaComponent)
            XCTAssertGreaterThan(try luminance(darkSDR), try luminance(darkHDR))
        }
    }
}
