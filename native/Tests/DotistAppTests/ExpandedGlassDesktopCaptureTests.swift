import AppKit
import CoreGraphics
import DotistCore
import QuartzCore
import XCTest
@testable import DotistApp

/// Opt-in WindowServer experiment. Every image contains only synthetic fixture content.
@MainActor
final class ExpandedGlassDesktopCaptureTests: XCTestCase {
    nonisolated private static var artifactRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".cache/expanded-glass")
    }

    /// Synchronous stderr and JSONL records survive XCTest's buffered output and
    /// identify the exact call boundary even if the runner fails during teardown.
    private final class Trace {
        let directory: URL
        private let file: FileHandle
        private var sequence = 0
        init(kind: String) throws {
            directory = ExpandedGlassDesktopCaptureTests.artifactRoot
                .appendingPathComponent(kind + "/" + UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let path = directory.appendingPathComponent("events.jsonl")
            guard FileManager.default.createFile(atPath: path.path, contents: nil) else {
                throw CompactGlassDesktopEvidence.Failure("Cannot create fixture trace")
            }
            file = try FileHandle(forWritingTo: path)
            mark("trace.started", facts: ["directory": directory.path,
                "os": ProcessInfo.processInfo.operatingSystemVersionString])
        }
        func mark(_ stage: String, facts: [String: String] = [:]) {
            sequence += 1
            let record: [String: Any] = ["sequence": sequence, "time": Date().timeIntervalSince1970,
                "stage": stage, "mainThread": Thread.isMainThread, "facts": facts]
            if let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) {
                var line = data; line.append(0x0a)
                try? file.write(contentsOf: line)
                try? file.synchronize()
                try? FileHandle.standardError.write(contentsOf: line)
            }
        }
        deinit { try? file.close() }
    }

    /// Isolates Foundation.Process from SwiftUI, WindowServer and capture TCC.
    /// Running this under both build systems tests the runner hypothesis.
    func testChildProcessExecution() throws {
        let trace = try Trace(kind: "process-smoke")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        trace.mark("process.run.begin")
        do {
            try process.run()
            trace.mark("process.run.end")
            process.waitUntilExit()
            trace.mark("process.wait.end", facts: ["status": String(process.terminationStatus)])
            XCTAssertEqual(process.terminationStatus, 0)
        } catch {
            trace.mark("process.failed", facts: ["error": String(reflecting: error), "type": String(reflecting: type(of: error))])
            throw error
        }
    }

    /// Separates the throwing async clock used for material settling from both
    /// window creation and child-process execution.
    func testAsyncSettleExecution() async throws {
        let trace = try Trace(kind: "async-smoke")
        trace.mark("settle.begin")
        do {
            try await Task.sleep(for: .milliseconds(500))
            trace.mark("settle.end")
        } catch {
            trace.mark("settle.failed", facts: ["error": String(reflecting: error), "type": String(reflecting: type(of: error))])
            throw error
        }
    }

    /// Exercises the exact native hosting/order/ownership path independently of
    /// capture permission. This is a lifecycle diagnostic, never glass evidence.
    func testWindowLifecycleWithoutCapture() async throws {
        guard ProcessInfo.processInfo.environment["DOTIST_EXPANDED_GLASS_DESKTOP"] == "1" else {
            throw XCTSkip("Set DOTIST_EXPANDED_GLASS_DESKTOP=1 on the visual-review host")
        }
        let trace = try Trace(kind: "window-smoke")
        do {
            try await captureComparisons(trace: trace, capturesEnabled: false)
            trace.mark("window-smoke.completed")
        } catch {
            trace.mark("window-smoke.failed", facts: ["error": String(reflecting: error), "type": String(reflecting: type(of: error))])
            throw error
        }
    }

    private enum Variant: String, CaseIterable {
        case original, reconstructed, noReadingOverlays, noWholeOpacity, noClips, noReadingOverlaysOrClips, productionCandidate
        case productionLowOpacity, productionLowFrost, productionHighFrost, productionNeutral
        case productionTransparent, productionOpaque, backdropControl
        case focusNoManualEdge, focusNativeOnly, focusUniformNativeOpacity
        var focusControl: Bool { self == .focusNoManualEdge || self == .focusNativeOnly || self == .focusUniformNativeOpacity }
        var renderLabel: String {
            switch self {
            case .original: return "frozen-original"
            case .productionCandidate: return "production-current-not-final"
            default: return rawValue
            }
        }
        var overlays: Bool { self == .original || self == .reconstructed || self == .noClips || self == .noWholeOpacity }
        var clips: Bool { self == .original || self == .reconstructed || self == .noReadingOverlays || self == .noWholeOpacity }
        var productionInputs: (opacity: UInt8, frost: UInt8, color: DotistGroupColor)? {
            switch self {
            case .productionCandidate: return (80, 40, .pink)
            case .productionLowOpacity: return (20, 40, .pink)
            case .productionLowFrost: return (20, 0, .pink)
            case .productionHighFrost: return (20, 100, .pink)
            case .productionNeutral: return (80, 40, .none)
            case .productionTransparent: return (0, 40, .pink)
            case .productionOpaque: return (100, 40, .pink)
            default: return nil
            }
        }
    }

    private enum FocusState: String, CaseIterable {
        case unchanged, activeKey = "active-key", activeNonKey = "active-non-key", inactive = "inactive-non-key"
        @MainActor
        func matches(app: NSApplication, panel: NSWindow) -> Bool {
            switch self {
            case .unchanged: return true
            case .activeKey: return app.isActive && panel.isKeyWindow
            case .activeNonKey: return app.isActive && !panel.isKeyWindow
            case .inactive: return !app.isActive && !panel.isKeyWindow
            }
        }
    }

    /// Diagnostic controls only. Production captures always use FloatingSurfaceView.
    /// Reconstruct the current composition to remove one contributor at a time.
    private final class FocusControlSurfaceView: FlippedView {
        let variant: Variant
        let scheme: DotistColorScheme
        private let backdrop = FloatingGlassBackdropView()
        private let tintLayer = CALayer()
        private let rimView = PhysicalLiquidGlassRimView()
        private let clipMask = CAShapeLayer()
        private let outerClipMask = CAShapeLayer()

        init(variant: Variant, scheme: DotistColorScheme, frame: NSRect = NSRect(x: 0, y: 0, width: 364, height: 620)) {
            self.variant = variant
            self.scheme = scheme
            super.init(frame: frame)
            wantsLayer = true
            appearance = scheme.nsAppearance
            layer?.mask = outerClipMask

            backdrop.wantsLayer = true
            backdrop.layer?.mask = clipMask
            tintLayer.cornerCurve = .continuous
            backdrop.layer?.addSublayer(tintLayer)
            addSubview(backdrop)

            if variant != .focusNativeOnly && variant != .focusNoManualEdge {
                addSubview(rimView)
            }
            updateAppearance()
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            updateAppearance()
        }

        private func updateAppearance() {
            let clearance = FloatingSurface.expandedOpticalClearance
            let radius = DotistDesign.windowCornerRadius - clearance
            let innerRect = bounds.insetBy(dx: clearance, dy: clearance)
            let amount: CGFloat = 0.8

            DotistMotion.disableActions {
                outerClipMask.frame = bounds
                outerClipMask.path = FloatingPanelShape(compact: false, transitioning: false, onRight: true, reveal: 1).cgPath(in: bounds)

                backdrop.frame = innerRect
                clipMask.frame = backdrop.bounds
                clipMask.path = DotistContinuousPath.roundedRect(in: backdrop.bounds, cornerRadius: radius)
                tintLayer.frame = backdrop.bounds
                tintLayer.cornerRadius = radius
                tintLayer.backgroundColor = DotistDesign.resolve(DotistTheme.tint(.pink, scheme), in: effectiveAppearance)

                if variant == .focusUniformNativeOpacity || variant == .focusNoManualEdge {
                    backdrop.alphaValue = amount
                } else {
                    backdrop.alphaValue = 1.0
                }

                rimView.frame = innerRect
                rimView.cornerRadius = radius
                rimView.compact = false
                rimView.isDark = scheme == .dark
                rimView.transitioning = false
                rimView.updateRim()
            }
        }
    }

    /// Frozen from FloatingSurface.swift before the material change. Keep the
    /// captured original available when productionCandidate evolves.
    private final class OriginalExpandedSurfaceView: FlippedView {
        let scheme: DotistColorScheme
        private let glass = NSGlassEffectView()
        private let paperLayer = CALayer()
        private let frostLayer = CALayer()
        private let swatchLayer = CALayer()
        private let rimView = PhysicalLiquidGlassRimView()
        private let clipMask = CAShapeLayer()

        init(scheme: DotistColorScheme, frame: NSRect = NSRect(x: 0, y: 0, width: 364, height: 620)) {
            self.scheme = scheme
            super.init(frame: frame)
            wantsLayer = true
            appearance = scheme.nsAppearance
            alphaValue = 0.8
            layer?.mask = clipMask

            glass.style = .regular
            glass.cornerRadius = DotistDesign.windowCornerRadius
            addSubview(glass)
            layer?.addSublayer(paperLayer)
            layer?.addSublayer(frostLayer)
            layer?.addSublayer(swatchLayer)
            addSubview(rimView)
            updateAppearance()
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            updateAppearance()
        }

        private func updateAppearance() {
            let radius = DotistDesign.windowCornerRadius
            DotistMotion.disableActions {
                clipMask.frame = bounds
                clipMask.path = DotistContinuousPath.roundedRect(in: bounds, cornerRadius: radius)
                glass.frame = bounds
                glass.cornerRadius = radius
                glass.tintColor = DotistTheme.tint(.pink, scheme)
                paperLayer.frame = bounds
                paperLayer.backgroundColor = DotistDesign.resolve(DotistDesign.paper.withAlphaComponent(0.8), in: effectiveAppearance)
                frostLayer.frame = bounds
                frostLayer.backgroundColor = DotistDesign.resolve(DotistDesign.paper.withAlphaComponent(0.4 * 0.12), in: effectiveAppearance)
                swatchLayer.frame = bounds
                let tintAlpha = scheme == .dark ? GlassTintMaterial.expandedDarkTint : GlassTintMaterial.expandedLightTint
                swatchLayer.backgroundColor = DotistTheme.swatch(.pink).withAlphaComponent(tintAlpha).cgColor
                rimView.frame = bounds
                rimView.cornerRadius = radius
                rimView.compact = false
                rimView.isDark = scheme == .dark
                rimView.transitioning = false
                rimView.updateRim()
            }
        }
    }

    private final class SyntheticBackdropView: FlippedView {
        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.clip(to: bounds)

            let gradient = NSGradient(colors: [.systemBlue, .systemPurple, .systemOrange])
            gradient?.draw(in: bounds, angle: -45)

            ctx.saveGState()
            ctx.translateBy(x: bounds.midX, y: bounds.midY)
            ctx.rotate(by: 18 * .pi / 180)
            ctx.translateBy(x: -bounds.midX, y: -bounds.midY)
            NSColor.white.withAlphaComponent(0.22).setFill()
            let stripeW: CGFloat = 10
            let spacing: CGFloat = 25
            let totalW = CGFloat(20) * stripeW + CGFloat(19) * spacing
            var x = bounds.midX - totalW / 2
            for _ in 0..<20 {
                NSRect(x: x, y: -bounds.height, width: stripeW, height: bounds.height * 3).fill()
                x += stripeW + spacing
            }
            ctx.restoreGState()

            // Four 32x32 sRGB corner markers in top-down FlippedView coordinates.
            NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: 32, height: 32).fill()
            NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1).setFill()
            NSRect(x: bounds.width - 32, y: 0, width: 32, height: 32).fill()
            NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1).setFill()
            NSRect(x: 0, y: bounds.height - 32, width: 32, height: 32).fill()
            NSColor(srgbRed: 1, green: 1, blue: 0, alpha: 1).setFill()
            NSRect(x: bounds.width - 32, y: bounds.height - 32, width: 32, height: 32).fill()
        }
    }

    /// Fixed top-left bitmap coordinates, expressed in backdrop points. These
    /// are unchanged from the original 2x capture guard, including its tolerance.
    private let markerPoints: [(name: String, point: CGPoint, rgb: [CGFloat])] = [
        ("top-left", CGPoint(x: 8, y: 8), [1, 0, 0]),
        ("top-right", CGPoint(x: 512, y: 8), [0, 1, 0]),
        ("bottom-left", CGPoint(x: 8, y: 712), [0, 0, 1]),
        ("bottom-right", CGPoint(x: 512, y: 712), [1, 1, 0])
    ]

    /// colorAt returns NSCalibratedRGBColorSpace even for an sRGB bitmap on
    /// this SDK. Converting that NSColor again applies the wrong source profile.
    /// Convert the actual tagged CGImage pixel into explicit sRGB bytes instead.
    private func sRGBPixel(_ image: CGImage, x: Int, y: Int) throws -> [CGFloat] {
        let pixel = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: space, bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<4).map { CGFloat(bytes[$0]) / 255 }
    }

    func testBackdropMarkerLayoutAtCaptureCoordinates() throws {
        let trace = try Trace(kind: "layout-calibration")
        let size = CGSize(width: 520, height: 720)
        for scale: CGFloat in [1, 2] {
            let backdropView = SyntheticBackdropView(frame: NSRect(origin: .zero, size: size))
            let rendered = try XCTUnwrap(renderAppKitView(backdropView, size: size, scale: scale))
            let data = try XCTUnwrap(rendered.representation(using: .png, properties: [:]))
            try data.write(to: trace.directory.appendingPathComponent("synthetic-layout-\(Int(scale))x.png"))
            // Use the same PNG decode path as the desktop capture, rather than
            // assuming an in-memory render and a tagged screenshot sample alike.
            let image = try XCTUnwrap(NSBitmapImageRep(data: data))
            trace.mark("layout.profiles", facts: ["cgImage": String(describing: image.cgImage?.colorSpace), "bitmap": image.colorSpace.localizedName ?? "unknown"])
            for marker in markerPoints {
                let x = Int(marker.point.x * scale), y = Int(marker.point.y * scale)
                let actual = try sRGBPixel(try XCTUnwrap(image.cgImage), x: x, y: y)
                trace.mark("layout.sample", facts: ["marker": marker.name, "x": String(x), "y": String(y), "scale": String(describing: scale),
                    "actualSRGB": String(describing: actual), "expectedSRGB": String(describing: marker.rgb), "raw": String(describing: image.colorAt(x: x, y: y))])
                for channel in 0..<3 {
                    XCTAssertLessThan(abs(actual[channel] - marker.rgb[channel]), 0.12,
                        "Marker \(marker.name) is not at its fixed capture coordinate \(x),\(y), \(scale)x; actual sRGB \(actual)")
                }
                XCTAssertGreaterThan(actual[3], 0.98)
            }
        }
    }

    /// Reconstructs the existing expanded branch so each switch changes only
    /// one of the two suspected causes. The baseline is the frozen original.
    private final class ExperimentSurfaceView: FlippedView {
        let variant: Variant
        let scheme: DotistColorScheme
        private let glass = NSGlassEffectView()
        private let paperLayer = CALayer()
        private let frostLayer = CALayer()
        private let swatchLayer = CALayer()
        private let rimView = PhysicalLiquidGlassRimView()
        private let clipMask = CAShapeLayer()

        init(variant: Variant, scheme: DotistColorScheme, frame: NSRect = NSRect(x: 0, y: 0, width: 364, height: 620)) {
            self.variant = variant
            self.scheme = scheme
            super.init(frame: frame)
            wantsLayer = true
            appearance = scheme.nsAppearance
            alphaValue = variant == .noWholeOpacity ? 1.0 : 0.8
            if variant.clips { layer?.mask = clipMask }

            glass.style = .regular
            glass.cornerRadius = DotistDesign.windowCornerRadius
            addSubview(glass)
            if variant.overlays {
                layer?.addSublayer(paperLayer)
                layer?.addSublayer(frostLayer)
                layer?.addSublayer(swatchLayer)
            }
            addSubview(rimView)
            updateAppearance()
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            updateAppearance()
        }

        private func updateAppearance() {
            let radius = DotistDesign.windowCornerRadius
            DotistMotion.disableActions {
                if variant.clips {
                    clipMask.frame = bounds
                    clipMask.path = DotistContinuousPath.roundedRect(in: bounds, cornerRadius: radius)
                }
                glass.frame = bounds
                glass.cornerRadius = radius
                glass.tintColor = DotistTheme.tint(.pink, scheme)
                if variant.overlays {
                    paperLayer.frame = bounds
                    paperLayer.backgroundColor = DotistDesign.resolve(DotistDesign.paper.withAlphaComponent(0.8), in: effectiveAppearance)
                    frostLayer.frame = bounds
                    frostLayer.backgroundColor = DotistDesign.resolve(DotistDesign.paper.withAlphaComponent(0.4 * 0.12), in: effectiveAppearance)
                    swatchLayer.frame = bounds
                    let tintAlpha = scheme == .dark ? GlassTintMaterial.expandedDarkTint : GlassTintMaterial.expandedLightTint
                    swatchLayer.backgroundColor = DotistTheme.swatch(.pink).withAlphaComponent(tintAlpha).cgColor
                }
                rimView.frame = bounds
                rimView.cornerRadius = radius
                rimView.compact = false
                rimView.isDark = scheme == .dark
                rimView.transitioning = false
                rimView.updateRim()
            }
        }
    }

    /// Checks that the experimental control preserves the original reading
    /// composition. Offscreen AppKit capture is useful for this equality only;
    /// it cannot establish WindowServer glass refraction or the optical edge.
    func testReconstructedControlMatchesOriginalComposition() throws {
        let size = CGSize(width: 364, height: 620)
        for scheme in [DotistColorScheme.light, .dark] {
            let appearanceName: NSAppearance.Name = scheme == .dark ? .darkAqua : .aqua
            let original = try XCTUnwrap(renderAppKitView(
                OriginalExpandedSurfaceView(scheme: scheme, frame: NSRect(origin: .zero, size: size)),
                size: size, scale: 2, appearance: appearanceName
            ))
            let reconstructed = try XCTUnwrap(renderAppKitView(
                ExperimentSurfaceView(variant: .reconstructed, scheme: scheme, frame: NSRect(origin: .zero, size: size)),
                size: size, scale: 2, appearance: appearanceName
            ))
            var maximum: CGFloat = 0
            for y in stride(from: 0, to: 1240, by: 3) {
                for x in stride(from: 0, to: 728, by: 3) {
                    let a = try XCTUnwrap(original.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    let b = try XCTUnwrap(reconstructed.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    maximum = max(maximum, abs(a.redComponent - b.redComponent), abs(a.greenComponent - b.greenComponent),
                        abs(a.blueComponent - b.blueComponent), abs(a.alphaComponent - b.alphaComponent))
                }
            }
            XCTAssertLessThanOrEqual(maximum, 1.0 / 255, "Experimental control changed the frozen original composition: \(scheme)")
        }
    }

    func testSyntheticExpandedWindowComparisons() async throws {
        guard ProcessInfo.processInfo.environment["DOTIST_EXPANDED_GLASS_DESKTOP"] == "1" else {
            throw XCTSkip("Set DOTIST_EXPANDED_GLASS_DESKTOP=1 on the visual-review host")
        }
        let trace = try Trace(kind: "production-no-shadow")
        do {
            try await captureComparisons(trace: trace)
            trace.mark("test.completed")
        } catch {
            trace.mark("test.failed", facts: ["error": String(reflecting: error), "type": String(reflecting: type(of: error))])
            throw error
        }
    }

    func testProductionExpandedRealFocusStatesWithoutWindowShadow() async throws {
        guard ProcessInfo.processInfo.environment["DOTIST_EXPANDED_GLASS_FOCUS"] == "1" else {
            throw XCTSkip("Set DOTIST_EXPANDED_GLASS_FOCUS=1 on the desktop host")
        }
        let trace = try Trace(kind: "expanded-focus-no-shadow")
        do {
            try await captureComparisons(trace: trace, focusMode: true)
            trace.mark("focus-captures.completed", facts: ["acceptance": "diagnostic evidence only; current material is not final"])
        } catch {
            trace.mark("focus-captures.failed", facts: ["error": String(reflecting: error)])
            throw error
        }
    }

    private func captureComparisons(trace: Trace, capturesEnabled: Bool = true, focusMode: Bool = false) async throws {
        trace.mark("application.init.begin")
        let app = NSApplication.shared
        let initiallyActive = app.isActive
        defer { if focusMode && !initiallyActive { app.deactivate() } }
        trace.mark("application.init.end")
        if capturesEnabled {
            trace.mark("capture.preflight.begin")
            guard CGPreflightScreenCaptureAccess() else { throw CompactGlassDesktopEvidence.Failure("Screen Recording permission unavailable; no permission request was made") }
            trace.mark("capture.preflight.passed")
        }
        if focusMode, NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
            throw CompactGlassDesktopEvidence.Failure("System accessibility requests an opaque fallback; native-glass focus comparison unavailable. No settings were changed")
        }
        trace.mark("screen.query.begin")
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let primary = try XCTUnwrap(NSScreen.screens.first)
        trace.mark("screen.query.end", facts: ["frame": NSStringFromRect(screen.frame), "visibleFrame": NSStringFromRect(screen.visibleFrame),
            "scale": String(describing: screen.backingScaleFactor)])
        let area = NSRect(x: (screen.visibleFrame.midX - 260).rounded(.down), y: (screen.visibleFrame.midY - 360).rounded(.down), width: 520, height: 720)
        guard screen.visibleFrame.contains(area), screen.backingScaleFactor == 2 else {
            throw CompactGlassDesktopEvidence.Failure("A visible 520x720 point area on a 2x primary display is required")
        }
        let output = trace.directory
        let scheme = DotistColorScheme.from(NSApp.effectiveAppearance)
        print("EXPANDED_GLASS output=\(output.path) capturesEnabled=\(capturesEnabled) systemScheme=\(scheme) opacity=80 frost=40 color=pink displayScale=2")
        trace.mark("conditions", facts: ["scheme": String(describing: scheme), "opacity": "80", "frost": "40", "color": "pink", "scale": "2",
            "reduceTransparency": String(NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency),
            "increaseContrast": String(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast),
            "reduceMotion": String(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)])
        trace.mark("backdrop.window.init.begin")
        let background = NSPanel(contentRect: area, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        trace.mark("backdrop.window.init.end")
        background.isReleasedWhenClosed = false
        background.hasShadow = false
        defer { trace.mark("backdrop.window.close.begin"); background.close(); trace.mark("backdrop.window.close.end") }
        trace.mark("backdrop.host.init.begin")
        let backdrop = SyntheticBackdropView(frame: NSRect(origin: .zero, size: area.size))
        trace.mark("backdrop.host.init.end")
        trace.mark("backdrop.host.attach.begin")
        background.contentView = backdrop
        CompactGlassDesktopEvidence.configure(background, frame: area)
        trace.mark("backdrop.host.attach.end")
        let rect = NSRect(x: area.midX - 182, y: area.midY - 310, width: 364, height: 620)
        trace.mark("foreground.window.init.begin")
        let panel = DotistPanel(contentRect: rect, styleMask: [.borderless, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        trace.mark("foreground.window.init.end")
        panel.isReleasedWhenClosed = false; panel.isOpaque = false; panel.backgroundColor = .clear
        panel.title = "Synthetic expanded glass fixture (not a Dotist instance)"
        panel.minSize = NSSize(width: 320, height: 440)
        panel.isMovableByWindowBackground = true
        let productionHidesOnDeactivate = panel.hidesOnDeactivate
        let store = try TaskStore(databasePath: trace.directory.appendingPathComponent("synthetic-fixture.sqlite").path)
        let model = try AppModel(store: store)
        let originalActivationPolicy = app.activationPolicy()
        let productionActivationPolicy: NSApplication.ActivationPolicy = model.settings.showDock ? .regular : .accessory
        if focusMode {
            // Match DotistDelegate's isolated-default policy, never a running
            // Dotist instance's preferences. This changes this test process only.
            guard app.setActivationPolicy(productionActivationPolicy) else {
                throw CompactGlassDesktopEvidence.Failure("Cannot establish the fixture process's production activation policy")
            }
        }
        defer { if focusMode { app.setActivationPolicy(originalActivationPolicy) } }
        var motionEnvironment = PanelMotion.Environment()
        motionEnvironment.pointerEventsEnabled = false
        motionEnvironment.mouseLocation = { NSPoint(x: -10000, y: -10000) }
        let motion = PanelMotion(model: model, panel: panel, size: rect.size, title: { "Synthetic fixture" }, environment: motionEnvironment)
        defer { motion.stop() }
        let productionLevel: NSWindow.Level = model.settings.alwaysOnTop ? .floating : .normal
        XCTAssertFalse(panel.hasShadow, "Use PanelMotion's actual production shadow policy")
        let keySink = DotistPanel(contentRect: NSRect(x: screen.visibleFrame.minX + 12, y: screen.visibleFrame.minY + 12, width: 140, height: 60),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        keySink.isReleasedWhenClosed = false; keySink.hasShadow = false
        keySink.title = "Synthetic focus control"
        keySink.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .fullScreenDisallowsTiling]
        keySink.ignoresMouseEvents = true
        let keySinkContent = FlippedView(frame: NSRect(x: 0, y: 0, width: 140, height: 60))
        let keySinkLabel = NSTextField(labelWithString: "Focus control")
        keySinkLabel.frame = NSRect(x: 16, y: 20, width: 108, height: 20)
        keySinkContent.addSubview(keySinkLabel)
        keySink.contentView = keySinkContent
        defer { keySink.close() }
        if focusMode, keySink.frame.intersects(area) {
            throw CompactGlassDesktopEvidence.Failure("Display needs space outside the evidence region for an owned focus-control window")
        }
        func configureProductionPanel() {
            CompactGlassDesktopEvidence.configure(panel, frame: rect)
            // The generic capture helper forces test-only focus defaults. Restore
            // the real DotistPanel defaults and production foreground behavior.
            panel.hidesOnDeactivate = productionHidesOnDeactivate
            panel.ignoresMouseEvents = false
            panel.level = productionLevel
            background.level = productionLevel
        }
        configureProductionPanel()
        trace.mark("production-window-configuration", facts: ["class": "DotistPanel", "windowShadow": String(panel.hasShadow),
            "hidesOnDeactivate": String(panel.hidesOnDeactivate), "canBecomeKey": String(panel.canBecomeKey),
            "canBecomeMain": String(panel.canBecomeMain), "becomesKeyOnlyIfNeeded": String(panel.becomesKeyOnlyIfNeeded),
            "isFloatingPanel": String(panel.isFloatingPanel), "level": String(panel.level.rawValue), "styleMask": String(panel.styleMask.rawValue),
            "role": "production configuration; current rendering not final", "activationPolicy": String(app.activationPolicy().rawValue)])
        defer { trace.mark("foreground.window.close.begin"); panel.close(); trace.mark("foreground.window.close.end") }
        let surfaceSize = rect.size
        var nativeMeans: [Variant: [CGFloat]] = [:]
        var nativePixels: [Variant: [[CGFloat]]] = [:]
        var focusMeasurements: [String: Any] = [:]
        let variants: [Variant] = focusMode ? [.original, .productionCandidate, .focusNoManualEdge, .focusNativeOnly, .focusUniformNativeOpacity]
            : Variant.allCases.filter { !$0.focusControl }
        for variant in variants {
            trace.mark("variant.begin", facts: ["variant": variant.rawValue])
            let surfaceView: NSView
            switch variant {
            case .original:
                surfaceView = OriginalExpandedSurfaceView(scheme: scheme, frame: NSRect(origin: .zero, size: surfaceSize))
            case .focusNoManualEdge, .focusNativeOnly, .focusUniformNativeOpacity:
                surfaceView = FocusControlSurfaceView(variant: variant, scheme: scheme, frame: NSRect(origin: .zero, size: surfaceSize))
            case .backdropControl:
                surfaceView = NSView(frame: NSRect(origin: .zero, size: surfaceSize))
            case .productionCandidate, .productionLowOpacity, .productionLowFrost, .productionHighFrost, .productionNeutral, .productionTransparent, .productionOpaque:
                let inputs = try XCTUnwrap(variant.productionInputs)
                trace.mark("variant.production-inputs", facts: ["opacity": String(inputs.opacity), "frost": String(inputs.frost), "color": inputs.color.rawValue])
                let fs = FloatingSurfaceView(frame: NSRect(origin: .zero, size: surfaceSize))
                fs.material = DotistPanelMaterial.inferredFromLegacy(opacity: inputs.opacity, frost: inputs.frost)
                fs.compact = false
                fs.transitioning = false
                fs.onRight = true
                fs.reveal = 1
                fs.groupColor = inputs.color
                fs.schemeOverride = scheme
                fs.syncAll()
                surfaceView = fs
            default:
                surfaceView = ExperimentSurfaceView(variant: variant, scheme: scheme, frame: NSRect(origin: .zero, size: surfaceSize))
            }
            trace.mark("foreground.host.init.begin")
            let host = FlippedView(frame: NSRect(origin: .zero, size: rect.size))
            host.wantsLayer = true
            host.appearance = scheme.nsAppearance
            surfaceView.autoresizingMask = [.width, .height]
            host.addSubview(surfaceView)

            var y: CGFloat = 24
            let heading = NSTextField(labelWithString: "Reading list")
            heading.font = NSFont.systemFont(ofSize: 25, weight: .semibold)
            heading.textColor = DotistDesign.ink
            heading.frame = NSRect(x: 24, y: y, width: rect.width - 48, height: 32)
            host.addSubview(heading)
            y += 50

            let subtitle = NSTextField(labelWithString: "A quiet place for the next small things")
            subtitle.font = NSFont.systemFont(ofSize: 13)
            subtitle.textColor = DotistDesign.ink
            subtitle.frame = NSRect(x: 24, y: y, width: rect.width - 48, height: 18)
            host.addSubview(subtitle)
            y += 36

            let rule = NSBox(frame: NSRect(x: 24, y: y, width: rect.width - 48, height: 1))
            rule.boxType = .separator
            host.addSubview(rule)
            y += 19

            for title in ["Review the project notes", "Read a chapter", "Plan the next step", "Send the weekly update"] {
                let row = NSTextField(labelWithString: "○  " + title)
                row.font = NSFont.systemFont(ofSize: 14)
                row.textColor = DotistDesign.ink
                row.frame = NSRect(x: 24, y: y, width: rect.width - 48, height: 24)
                host.addSubview(row)
                y += 36
            }

            let footer = NSTextField(labelWithString: "Synthetic fixture · no personal tasks")
            footer.font = NSFont.systemFont(ofSize: 11)
            footer.textColor = DotistDesign.ink
            footer.frame = NSRect(x: 24, y: rect.height - 40, width: rect.width - 48, height: 16)
            host.addSubview(footer)
            trace.mark("foreground.host.init.end")
            trace.mark("foreground.host.attach.begin")
            let container = NSView(frame: NSRect(origin: .zero, size: rect.size))
            host.autoresizingMask = [.width, .height]
            container.addSubview(host)
            panel.contentView = container
            configureProductionPanel()
            trace.mark("foreground.host.attach.end")
            for focus in focusMode ? [FocusState.activeKey, .activeNonKey, .inactive] : [.unchanged] {
                let captureName = focusMode ? "\(variant.renderLabel)-\(focus.rawValue)-no-shadow" : variant.rawValue
                trace.mark("backdrop.order.begin")
                background.orderFrontRegardless()
                trace.mark("backdrop.order.end")
                trace.mark("foreground.order.begin")
                panel.orderFrontRegardless(); panel.invalidateShadow()
                trace.mark("foreground.order.end")
                if focusMode {
                    // Only this XCTest process and its owned windows are activated,
                    // resigned or deactivated. Never target another running app/PID.
                    trace.mark("focus.transition.begin", facts: ["requested": focus.rawValue, "variant": variant.renderLabel])
                    switch focus {
                    case .activeKey:
                        keySink.orderOut(nil)
                        app.activate(ignoringOtherApps: true); panel.makeKeyAndOrderFront(nil)
                    case .activeNonKey:
                        app.activate(ignoringOtherApps: true); keySink.makeKeyAndOrderFront(nil)
                    case .inactive:
                        panel.resignKey(); keySink.resignKey(); keySink.orderOut(nil); app.deactivate()
                    case .unchanged: break
                    }
                    for _ in 0..<20 {
                        if focus.matches(app: app, panel: panel), focus != .activeNonKey || keySink.isKeyWindow { break }
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    trace.mark("focus.transition.end", facts: ["requested": focus.rawValue, "appActive": String(app.isActive),
                        "panelKey": String(panel.isKeyWindow), "focusControlKey": String(keySink.isKeyWindow),
                        "frontmostPID": String(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1)])
                    guard focus.matches(app: app, panel: panel), focus != .activeNonKey || keySink.isKeyWindow else {
                        throw CompactGlassDesktopEvidence.Failure("Could not establish actual native focus state \(focus.rawValue); no environment override was used")
                    }
                }
                trace.mark("render.flush.begin")
                backdrop.layoutSubtreeIfNeeded(); host.layoutSubtreeIfNeeded()
                background.displayIfNeeded(); panel.displayIfNeeded()
                CATransaction.flush()
                trace.mark("render.flush.end")
                trace.mark("settle.begin")
                try await Task.sleep(for: .milliseconds(500))
                trace.mark("settle.end")
                let captureRect = CompactGlassDesktopEvidence.screenRect(area, primaryFrame: primary.frame)
                func checkWindows() throws {
                    guard !panel.hasShadow, panel.alphaValue == 1, background.alphaValue == 1 else {
                        throw CompactGlassDesktopEvidence.Failure("Production no-shadow/alpha configuration changed")
                    }
                    guard focus.matches(app: app, panel: panel), focus != .activeNonKey || keySink.isKeyWindow else {
                        throw CompactGlassDesktopEvidence.Failure("Actual native focus state changed during capture")
                    }
                    guard background.frame == area, panel.frame == rect, background.isVisible, panel.isVisible,
                          background.isOnActiveSpace, panel.isOnActiveSpace,
                          let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else {
                        trace.mark("ownership.fixture-unavailable", facts: ["backgroundVisible": String(background.isVisible),
                            "panelVisible": String(panel.isVisible), "hidesOnDeactivate": String(panel.hidesOnDeactivate),
                            "requestedFocus": focus.rawValue, "appActive": String(app.isActive), "panelKey": String(panel.isKeyWindow)])
                        throw CompactGlassDesktopEvidence.Failure("Fixture windows unavailable or moved")
                    }
                    func number(_ item: [String: Any], _ key: CFString) -> Int { (item[key as String] as? NSNumber)?.intValue ?? -1 }
                    func bounds(_ item: [String: Any]) -> CGRect? {
                        guard let b = item[kCGWindowBounds as String] as? [String: Any] else { return nil }
                        return CGRect(dictionaryRepresentation: b as CFDictionary)
                    }
                    guard let back = windows.firstIndex(where: { number($0, kCGWindowNumber) == background.windowNumber }),
                          let front = windows.firstIndex(where: { number($0, kCGWindowNumber) == panel.windowNumber }), front < back,
                          bounds(windows[back]) == captureRect,
                          bounds(windows[front]) == CompactGlassDesktopEvidence.screenRect(rect, primaryFrame: primary.frame),
                          [back, front].allSatisfy({ number(windows[$0], kCGWindowOwnerPID) == Int(ProcessInfo.processInfo.processIdentifier) }) else {
                        throw CompactGlassDesktopEvidence.Failure("WindowServer fixture geometry, ownership or ordering differs")
                    }
                    let blockers = windows[..<back].filter { item in
                        number(item, kCGWindowNumber) != panel.windowNumber &&
                        ((item[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) != 0 &&
                        (bounds(item)?.intersects(captureRect) ?? true)
                    }
                    guard blockers.isEmpty else {
                        trace.mark("ownership.external-occlusion", facts: ["blockers": blockers.map {
                            "id=\(number($0, kCGWindowNumber)) pid=\(number($0, kCGWindowOwnerPID)) layer=\(number($0, kCGWindowLayer)) bounds=\(bounds($0).map(NSStringFromRect) ?? "unknown")"
                        }.joined(separator: "; "), "action": "clear external interference and rerun on host; capture rejected"])
                        throw CompactGlassDesktopEvidence.Failure("External window interference occludes the synthetic region; capture rejected. Clear the region and rerun on host")
                    }
                }
                trace.mark("ownership.preCapture.begin")
                try checkWindows()
                trace.mark("ownership.preCapture.passed", facts: ["backgroundID": String(background.windowNumber), "foregroundID": String(panel.windowNumber),
                    "backgroundFrame": NSStringFromRect(area), "foregroundFrame": NSStringFromRect(rect), "key": String(panel.isKeyWindow), "active": String(NSApp.isActive),
                    "windowShadow": String(panel.hasShadow)])
                if !capturesEnabled { trace.mark("window-smoke.variant.completed"); continue }
                let path = output.appendingPathComponent(captureName + ".png")
                let pending = output.appendingPathComponent(captureName + ".pending.png")
                defer { try? FileManager.default.removeItem(at: pending) }
                let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                process.arguments = ["-x", "-R\(Int(captureRect.minX)),\(Int(captureRect.minY)),520,720", pending.path]
                trace.mark("capture.process.run.begin")
                try process.run()
                trace.mark("capture.process.run.end")
                process.waitUntilExit()
                trace.mark("capture.process.wait.end", facts: ["status": String(process.terminationStatus)])
                do {
                    guard process.terminationStatus == 0 else { throw CompactGlassDesktopEvidence.Failure("screencapture failed") }
                    trace.mark("ownership.postCapture.begin")
                    try checkWindows()
                    trace.mark("ownership.postCapture.passed")
                    let image = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: pending)))
                    guard image.pixelsWide == 1040, image.pixelsHigh == 1440 else { throw CompactGlassDesktopEvidence.Failure("Unexpected screenshot dimensions") }
                    let cgImage = try XCTUnwrap(image.cgImage)
                    var samples: [[String: Any]] = []
                    var invalid: [String] = []
                    for marker in markerPoints {
                        let x = Int(marker.point.x * 2), y = Int(marker.point.y * 2)
                        let actual = try sRGBPixel(cgImage, x: x, y: y)
                        let flipped = try sRGBPixel(cgImage, x: x, y: image.pixelsHigh - 1 - y)
                        let matches = (0..<3).allSatisfy { abs(actual[$0] - marker.rgb[$0]) < 0.12 } && actual[3] > 0.98
                        if !matches { invalid.append(marker.name) }
                        samples.append(["marker": marker.name, "bitmapX": x, "bitmapY": y,
                            "backdropPointX": marker.point.x, "backdropPointY": marker.point.y,
                            "expectedSRGB": marker.rgb, "actualSRGBA": actual, "flippedYSRGBA": flipped, "matches": matches])
                        trace.mark("capture.marker.sample", facts: ["marker": marker.name, "x": String(x), "y": String(y),
                            "expectedSRGB": String(describing: marker.rgb), "actualSRGBA": String(describing: actual),
                            "flippedYSRGBA": String(describing: flipped), "matches": String(matches)])
                    }
                    let report: [String: Any] = ["status": invalid.isEmpty ? "verified" : "rejected-not-visual-acceptance",
                        "variant": variant.rawValue, "renderRole": variant.renderLabel,
                        "actualFocus": focus.rawValue, "appActive": app.isActive, "panelKey": panel.isKeyWindow,
                        "windowShadow": panel.hasShadow, "coordinateOrigin": "bitmap-top-left", "scale": 2,
                        "imageWidth": image.pixelsWide, "imageHeight": image.pixelsHigh,
                        "bitmapProfile": image.colorSpace.localizedName ?? "unknown",
                        "cgImageProfile": cgImage.colorSpace?.name.map { $0 as String } ?? "unknown",
                        "screenProfile": screen.colorSpace?.localizedName ?? "unknown", "samples": samples]
                    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                        .write(to: output.appendingPathComponent(captureName + "-marker-samples.json"))
                    if !invalid.isEmpty {
                        // Retain only four 32pt corner crops, wholly inside the
                        // synthetic backdrop and outside the foreground/shadow.
                        // Recheck ownership immediately before retaining them.
                        try checkWindows()
                        for (name, x, y) in [("top-left", 0, 0), ("top-right", 976, 0),
                                             ("bottom-left", 0, 1376), ("bottom-right", 976, 1376)] {
                            let crop = try XCTUnwrap(cgImage.cropping(to: CGRect(x: x, y: y, width: 64, height: 64)))
                            let data = try XCTUnwrap(NSBitmapImageRep(cgImage: crop).representation(using: .png, properties: [:]))
                            try data.write(to: output.appendingPathComponent("rejected-not-visual-acceptance-\(captureName)-\(name).png"))
                        }
                        trace.mark("capture.marker.rejected", facts: ["invalidMarkers": invalid.joined(separator: ","),
                            "diagnostics": "four synthetic corner crops only; not visual acceptance"])
                        throw CompactGlassDesktopEvidence.Failure("Backdrop marker missing at \(invalid.joined(separator: ",")); capture rejected; see marker-samples.json")
                    }
                    if focusMode || variant.productionInputs != nil || variant == .backdropControl {
                        // Blank interior ROI, in top-left backdrop points: avoids
                        // text, rim and shadow. Compare RGB, never composite alpha.
                        var sum = [CGFloat](repeating: 0, count: 3), count: CGFloat = 0
                        var pixels: [[CGFloat]] = []
                        for y in stride(from: 400, to: 560, by: 20) {
                            for x in stride(from: 150, to: 370, by: 20) {
                                let pixel = try sRGBPixel(cgImage, x: x * 2, y: y * 2)
                                pixels.append(Array(pixel.prefix(3)))
                                for channel in 0..<3 { sum[channel] += pixel[channel] }
                                count += 1
                            }
                        }
                        let mean = sum.map { $0 / count }
                        nativeMeans[variant] = mean
                        nativePixels[variant] = pixels
                        if focusMode {
                            var edgeRows: [[String: Any]] = []
                            for offset in [-6, 0, 1, 2, 3, 4, 6, 8, 12] {
                                var row = [CGFloat](repeating: 0, count: 3)
                                for x in stride(from: 150, to: 370, by: 20) {
                                    let pixel = try sRGBPixel(cgImage, x: x * 2, y: (50 + offset) * 2)
                                    for channel in 0..<3 { row[channel] += pixel[channel] / 11 }
                                }
                                edgeRows.append(["pointsFromWindowTop": offset, "meanSRGB": row])
                            }
                            let luminance = pixels.map { $0[0] * 0.2126 + $0[1] * 0.7152 + $0[2] * 0.0722 }
                            let average = luminance.reduce(0, +) / CGFloat(luminance.count)
                            let deviation = sqrt(luminance.reduce(0) { $0 + pow($1 - average, 2) } / CGFloat(luminance.count))
                            let measurement: [String: Any] = ["interiorMeanSRGB": mean, "interiorLuminanceDeviation": deviation,
                                "topEdgeProfile": edgeRows, "appActive": app.isActive, "panelKey": panel.isKeyWindow,
                                "windowShadow": panel.hasShadow, "role": variant.renderLabel]
                            focusMeasurements[captureName] = measurement
                            // Preserve each validated case's measurements if a
                            // later focus transition encounters interference.
                            try JSONSerialization.data(withJSONObject: measurement, options: [.prettyPrinted, .sortedKeys])
                                .write(to: output.appendingPathComponent(captureName + "-measurements.json"))
                        }
                        trace.mark("capture.production-interior-rgb", facts: ["variant": variant.rawValue,
                            "meanSRGB": String(describing: mean), "samples": String(describing: count)])
                    }
                    try FileManager.default.moveItem(at: pending, to: path)
                    trace.mark("capture.validated", facts: ["image": path.lastPathComponent])
                } catch { try? FileManager.default.removeItem(at: pending); throw error }
            }
        }
        if capturesEnabled && focusMode {
            try JSONSerialization.data(withJSONObject: ["acceptance": "diagnostic only; current production is not final",
                "purpose": "Separate native focus policy, manual edge and optical-band masking under production no-shadow window semantics",
                "cases": focusMeasurements], options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent("production-focus-measurements.json"))
        }
        if capturesEnabled && !focusMode {
            func distance(_ a: Variant, _ b: Variant) throws -> CGFloat {
                let a = try XCTUnwrap(nativeMeans[a]), b = try XCTUnwrap(nativeMeans[b])
                return zip(a, b).reduce(0) { $0 + abs($1.0 - $1.1) }
            }
            let opacity = try distance(.productionCandidate, .productionLowOpacity)
            let frost = try distance(.productionLowFrost, .productionHighFrost)
            let tint = try distance(.productionCandidate, .productionNeutral)
            let transparentPixels = try XCTUnwrap(nativePixels[.productionTransparent])
            let backdropPixels = try XCTUnwrap(nativePixels[.backdropControl])
            XCTAssertEqual(transparentPixels.count, 88); XCTAssertEqual(backdropPixels.count, 88)
            let clearDifference = zip(transparentPixels, backdropPixels).reduce(CGFloat(0)) { total, pair in
                total + zip(pair.0, pair.1).reduce(CGFloat(0)) { $0 + abs($1.0 - $1.1) }
            } / CGFloat(transparentPixels.count)
            let opaquePixels = try XCTUnwrap(nativePixels[.productionOpaque])
            XCTAssertEqual(opaquePixels.count, 88)
            let spreads = try (0..<3).map { channel -> CGFloat in
                let values = opaquePixels.map { $0[channel] }
                return try XCTUnwrap(values.max()) - XCTUnwrap(values.min())
            }
            let opaqueSpread = try XCTUnwrap(spreads.max())
            let report: [String: Any] = ["meanSRGB": Dictionary(uniqueKeysWithValues: nativeMeans.map { ($0.key.rawValue, $0.value) }),
                "opacityRGBDistance": opacity, "frostRGBDistance": frost, "tintRGBDistance": tint,
                "zeroOpacityBackdropPixelDifference": clearDifference, "opaqueInteriorRGBSpread": opaqueSpread,
                "roiInBackdropPoints": [150, 400, 220, 160], "note": "Full native WindowServer composite; alpha is intentionally not the density oracle"]
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                .write(to: output.appendingPathComponent("production-preference-appearance.json"))
            XCTAssertGreaterThan(opacity, 0.03, "Opacity must change the final native appearance")
            XCTAssertGreaterThan(frost, 0.01, "Frost must change the final native appearance")
            XCTAssertGreaterThan(tint, 0.01, "Group tint must change the final native appearance")
            XCTAssertLessThan(clearDifference, 0.015, "Zero-opacity interior must match the bare synthetic backdrop, including its stripes")
            XCTAssertLessThan(opaqueSpread, 0.015, "Full-opacity interior must suppress the patterned backdrop")
        }
    }
}
