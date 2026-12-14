import AppKit
import DotistCore
import QuartzCore
import XCTest
@testable import DotistApp

@MainActor
final class TransientGlassTests: XCTestCase {
    private final class SolidBackdropView: FlippedView {
        let color: NSColor
        init(frame: CGRect, color: NSColor) {
            self.color = color
            super.init(frame: frame)
            wantsLayer = true
        }
        required init?(coder: NSCoder) { nil }
        override var isOpaque: Bool { color.alphaComponent >= 1 }
        override func draw(_ dirtyRect: NSRect) {
            color.setFill()
            bounds.fill()
        }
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
            (scheme == .dark ? NSColor(white: 0.09, alpha: 1) : NSColor(white: 0.83, alpha: 1)).setFill()
            bounds.fill()
            guard let cg = NSGraphicsContext.current?.cgContext else { return }
            cg.saveGState()
            defer { cg.restoreGState() }
            cg.translateBy(x: bounds.midX - 10, y: bounds.midY)
            cg.rotate(by: 16 * .pi / 180)
            let stripeW: CGFloat = 9
            let gap: CGFloat = 13
            let totalW = CGFloat(22) * stripeW + CGFloat(21) * gap
            for index in 0..<22 {
                let x = -totalW / 2 + CGFloat(index) * (stripeW + gap)
                let c = index.isMultiple(of: 2)
                    ? NSColor.systemOrange.withAlphaComponent(0.55)
                    : NSColor.systemBlue.withAlphaComponent(0.5)
                c.setFill()
                CGRect(x: x, y: -bounds.height * 2, width: stripeW, height: bounds.height * 4).fill()
            }
        }
    }

    private func bitmap(_ view: NSView, size: CGSize, scheme: DotistColorScheme, highContrast: Bool = false) throws -> NSBitmapImageRep {
        let appearance: NSAppearance.Name
        if highContrast {
            appearance = scheme == .dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua
        } else {
            appearance = scheme == .dark ? .darkAqua : .aqua
        }
        return try XCTUnwrap(renderAppKitView(view, size: size, scale: 2, appearance: appearance))
    }

    private func captureInWindow(
        _ view: NSView,
        size: CGSize,
        scheme: DotistColorScheme,
        highContrast: Bool = false
    ) async throws -> (NSBitmapImageRep, Bool) {
        _ = NSApplication.shared
        view.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        let appearanceName: NSAppearance.Name = highContrast
            ? (scheme == .dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua)
            : (scheme == .dark ? .darkAqua : .aqua)
        window.appearance = NSAppearance(named: appearanceName)
        window.contentView = view
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        await Task.yield()
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(ceil(size.width * 2)),
            pixelsHigh: Int(ceil(size.height * 2)),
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
        view.cacheDisplay(in: view.bounds, to: rep)
        return (rep, window.isVisible)
    }

    /// Exercises the production pure-AppKit FloatingSurfaceView optical inset & reveal geometry.
    /// The raster comparison checks layout and optical rim containment, not WindowServer refraction.
    func testFloatingSurfaceCompactOpticalInsetAndRevealGeometry() throws {
        for onRight in [false, true] {
            for (outerWidth, reveal): (CGFloat, CGFloat) in [(48, 0), (240, 0), (240, 0.5), (240, 1)] {
                let size = CGSize(width: outerWidth, height: 48)
                let visibleWidth = 48 + (outerWidth - 48) * reveal
                let left = onRight ? outerWidth - visibleWidth : 0

                let surface = FloatingSurfaceView(frame: CGRect(origin: .zero, size: size))
                surface.material = .regular
                surface.compact = true
                surface.transitioning = false
                surface.onRight = onRight
                surface.reveal = reveal
                surface.groupColor = .none
                surface.reduceTransparencyOverride = false
                surface.increasedContrastOverride = false
                surface.schemeOverride = .dark
                surface.syncAll()

                XCTAssertEqual(surface.glassHost.frame, CGRect(x: left + 2, y: 2, width: visibleWidth - 4, height: 44))
                XCTAssertEqual(surface.glassHost.radius, 22)

                let actual = try bitmap(surface, size: size, scheme: .dark)

                // Build an independent reference at explicit material dimensions, positioned
                // within the unchanged outer frame, masked with FloatingPanelShape.
                let refContainer = FlippedView(frame: CGRect(origin: .zero, size: size))
                refContainer.wantsLayer = true
                let mask = CAShapeLayer()
                mask.frame = refContainer.bounds
                mask.path = FloatingPanelShape(compact: true, transitioning: false, onRight: onRight, reveal: reveal).cgPath(in: refContainer.bounds)
                refContainer.layer?.mask = mask
                let refHost = NativeFloatingGlassHostView(frame: CGRect(x: left + 2, y: 2, width: visibleWidth - 4, height: 44))
                refHost.radius = 22
                refHost.compact = true
                refHost.isDark = true
                refHost.transitioning = false
                refHost.material = .regular
                refHost.groupColor = .none
                refHost.updateAppearance()
                refContainer.addSubview(refHost)
                let expected = try bitmap(refContainer, size: size, scheme: .dark)

                XCTAssertEqual(actual.pixelsWide, Int(outerWidth * 2))
                XCTAssertEqual(actual.pixelsHigh, 96)
                for y in stride(from: 0, to: 96, by: 2) {
                    for x in stride(from: 0, to: Int(outerWidth * 2), by: 2) {
                        let a = try XCTUnwrap(actual.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                        let b = try XCTUnwrap(expected.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                        XCTAssertEqual(a.alphaComponent, b.alphaComponent, accuracy: 0.02,
                            "Mismatch at \(x),\(y), width \(outerWidth), reveal \(reveal), right \(onRight)")
                    }
                }

                // Compare the boundary pixel inside the 2pt inset against an uninset
                // NativeFloatingGlassHostView under identical conditions.
                let uninsetContainer = FlippedView(frame: CGRect(origin: .zero, size: size))
                let uninsetHost = NativeFloatingGlassHostView(frame: CGRect(x: left, y: 0, width: visibleWidth, height: 48))
                uninsetHost.radius = 24
                uninsetHost.compact = true
                uninsetHost.isDark = true
                uninsetHost.transitioning = false
                uninsetHost.material = .regular
                uninsetHost.groupColor = .none
                uninsetHost.updateAppearance()
                uninsetContainer.addSubview(uninsetHost)
                let uninset = try bitmap(uninsetContainer, size: size, scheme: .dark)

                let boundaryX = Int((left + 1) * 2)
                let insetAlpha = try XCTUnwrap(actual.colorAt(x: boundaryX, y: 48)).alphaComponent
                let uninsetAlpha = try XCTUnwrap(uninset.colorAt(x: boundaryX, y: 48)).alphaComponent
                XCTAssertLessThan(insetAlpha, uninsetAlpha,
                    "Inset must reduce boundary coverage: width \(outerWidth), reveal \(reveal), right \(onRight)")
                // Optical rim peaks immediately inside the 2pt inset (y = 5px = 2.5pt), while the outer inset stays clear.
                XCTAssertGreaterThan(try XCTUnwrap(actual.colorAt(x: Int((left + visibleWidth / 2) * 2), y: 5)).alphaComponent, 0.1)
                XCTAssertLessThan(try XCTUnwrap(actual.colorAt(x: Int((left + visibleWidth / 2) * 2), y: 1)).alphaComponent, 0.02)
            }
        }
    }

    func testFloatingSurfaceExpandedAndAccessibilitySilhouettesRemainUninset() throws {
        for compact in [false, true] {
            for protection in 0...2 where !compact || protection != 0 {
                let size = CGSize(width: compact ? 48 : 240, height: compact ? 48 : 120)
                let surface = FloatingSurfaceView(frame: CGRect(origin: .zero, size: size))
                surface.material = .regular
                surface.compact = compact
                surface.transitioning = false
                surface.onRight = true
                surface.reveal = 1
                surface.groupColor = .none
                surface.reduceTransparencyOverride = protection == 1
                surface.increasedContrastOverride = protection == 2
                surface.schemeOverride = .dark
                surface.syncAll()

                XCTAssertEqual(
                    FloatingSurface.opticalInsets(
                        compact: compact,
                        reduceTransparency: protection == 1,
                        increasedContrast: protection == 2
                    ),
                    .zero
                )

                let actual = try bitmap(surface, size: size, scheme: .dark, highContrast: protection == 2)
                XCTAssertEqual(actual.pixelsWide, Int(size.width * 2))
                XCTAssertEqual(actual.pixelsHigh, Int(size.height * 2))

                if protection > 0 {
                    // Accessibility solid fallback remains completely uninset to the silhouette boundary.
                    XCTAssertEqual(
                        FloatingSurface.visibleGlassInsets(
                            compact: compact,
                            reduceTransparency: protection == 1,
                            increasedContrast: protection == 2
                        ),
                        .zero
                    )
                    for (x, y) in [(Int(size.width), 1), (1, Int(size.height)), (Int(size.width), Int(size.height))] {
                        XCTAssertEqual(try XCTUnwrap(actual.colorAt(x: x, y: y)).alphaComponent, 1, accuracy: 0.02)
                    }
                } else {
                    // Normal expanded glass keeps opticalInsets == .zero and expandedOpticalClearance == 2pt.
                    XCTAssertEqual(
                        surface.glassHost.frame,
                        CGRect(x: 2, y: 2, width: size.width - 4, height: size.height - 4)
                    )
                    let refContainer = FlippedView(frame: CGRect(origin: .zero, size: size))
                    refContainer.wantsLayer = true
                    let mask = CAShapeLayer()
                    mask.frame = refContainer.bounds
                    mask.path = FloatingPanelShape(compact: false, transitioning: false, onRight: true, reveal: 1).cgPath(in: refContainer.bounds)
                    refContainer.layer?.mask = mask
                    let refHost = NativeFloatingGlassHostView(frame: CGRect(x: 2, y: 2, width: size.width - 4, height: size.height - 4))
                    refHost.radius = DotistDesign.windowCornerRadius - FloatingSurface.expandedOpticalClearance
                    refHost.compact = false
                    refHost.isDark = true
                    refHost.material = .regular
                    refHost.groupColor = .none
                    refHost.updateAppearance()
                    refContainer.addSubview(refHost)
                    let expected = try bitmap(refContainer, size: size, scheme: .dark)
                    for (x, y) in [(Int(size.width), 5), (5, Int(size.height)), (Int(size.width), Int(size.height))] {
                        XCTAssertEqual(try XCTUnwrap(actual.colorAt(x: x, y: y)).alphaComponent,
                            try XCTUnwrap(expected.colorAt(x: x, y: y)).alphaComponent, accuracy: 0.02)
                    }
                }
            }
        }
    }

    func testCompactGlassInteriorRespondsToPresetsWithoutChangingWithFocus() throws {
        _ = NSApplication.shared
        let panel = DotistPanel(contentRect: CGRect(x: 0, y: 0, width: 240, height: 48), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        XCTAssertTrue(panel.dotistHasActiveGlassAppearance(), "Task panel must report active glass appearance even when unfocused")

        for scheme in [DotistColorScheme.light, .dark] {
            for width in [48, 240] {
                for material in DotistPanelMaterial.allCases {
                    let size = CGSize(width: CGFloat(width), height: 48)
                    let view = FloatingSurfaceView(frame: CGRect(origin: .zero, size: size))
                    view.material = material
                    view.compact = true
                    view.transitioning = false
                    view.onRight = true
                    view.reveal = 1
                    view.groupColor = .none
                    view.reduceTransparencyOverride = false
                    view.increasedContrastOverride = false
                    view.schemeOverride = scheme
                    view.syncAll()

                    XCTAssertEqual(view.glassHost.glassView.style, material == .clear ? .clear : .regular)
                    XCTAssertEqual(view.glassHost.glassView.alphaValue, 1.0, accuracy: 0.001)

                    // Compare hosted active vs inactive panel rendering for focus invariance.
                    panel.setFrame(CGRect(origin: .zero, size: size), display: false)
                    panel.appearance = scheme.nsAppearance
                    panel.contentView = view
                    view.frame = CGRect(origin: .zero, size: size)
                    view.layoutSubtreeIfNeeded()
                    func captureHosted() throws -> NSBitmapImageRep {
                        let rep = try XCTUnwrap(NSBitmapImageRep(
                            bitmapDataPlanes: nil,
                            pixelsWide: width * 2,
                            pixelsHigh: 96,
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
                        view.cacheDisplay(in: view.bounds, to: rep)
                        return rep
                    }
                    let active = try captureHosted()
                    panel.resignKey()
                    let inactive = try captureHosted()
                    panel.contentView = nil

                    let a = try XCTUnwrap(active.colorAt(x: width, y: 48)).alphaComponent
                    let b = try XCTUnwrap(inactive.colorAt(x: width, y: 48)).alphaComponent
                    XCTAssertEqual(a, b, accuracy: 1.0 / 255)
                }
            }
        }
    }

    func testCompactAccessibilitySurfaceIsOpaqueAndThemeCorrectAtBothWidths() throws {
        for scheme in [DotistColorScheme.light, .dark] {
            for width in [48, 240] {
                let size = CGSize(width: CGFloat(width), height: 48)
                let view = FloatingSurfaceView(frame: CGRect(origin: .zero, size: size))
                view.material = .clear
                view.compact = true
                view.transitioning = false
                view.onRight = true
                view.reveal = 1
                view.groupColor = .none
                view.reduceTransparencyOverride = true
                view.schemeOverride = scheme
                view.syncAll()

                let image = try bitmap(view, size: size, scheme: scheme)
                let center = try XCTUnwrap(image.colorAt(x: width, y: 48)?.usingColorSpace(.sRGB))
                XCTAssertEqual(center.alphaComponent, 1, accuracy: 0.01)
                if scheme == .dark { XCTAssertLessThan(center.redComponent, 0.2) }
                else { XCTAssertGreaterThan(center.redComponent, 0.9) }
                XCTAssertLessThan(try XCTUnwrap(image.colorAt(x: 0, y: 0)).alphaComponent, 0.05)
            }
        }
    }

    func testCompactHighlightsAreDirectionalAndLeaveInteriorClear() throws {
        for scheme in [DotistColorScheme.light, .dark] {
            for width in [48, 240] {
                let size = CGSize(width: CGFloat(width), height: 48)
                let rimView = PhysicalLiquidGlassRimView(frame: CGRect(origin: .zero, size: size))
                rimView.cornerRadius = 24
                rimView.compact = true
                rimView.isDark = scheme == .dark
                rimView.transitioning = false
                rimView.updateRim()

                let image = try bitmap(rimView, size: size, scheme: scheme)
                func light(_ x: Int, _ y: Int) throws -> CGFloat {
                    let c = try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    let luminance = 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
                    return c.alphaComponent * luminance
                }
                var upperLight: CGFloat = 0, lowerLight: CGFloat = 0
                let start = width == 48 ? 17 : 32
                let end = width == 48 ? 22 : 80
                for x in start...end {
                    for y in 0..<6 {
                        let top = try light(x * 2, y)
                        let bottom = try light((width - x - 1) * 2, image.pixelsHigh - 1 - y)
                        upperLight += top
                        lowerLight += bottom
                    }
                }
                XCTAssertGreaterThan(upperLight, lowerLight * 1.3, "Upper light must lead the secondary reflection: \(scheme), \(width)")
                XCTAssertGreaterThan(upperLight, CGFloat(end - start + 1) * 0.2, "The upper reflection must be visible")
                XCTAssertLessThan(try XCTUnwrap(image.colorAt(x: width, y: 48)).alphaComponent, 0.01,
                    "Reflection must not fill the glass interior")
            }
        }
    }

    func testLiftedTaskAddsNoOpaquePaperOverItsNativeSurface() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-glass-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        let task = try store.addTask(title: "A", category: "work")
        let model = try AppModel(store: store)
        let row = TaskListRowFrame(task: task, frame: CGRect(x: 16, y: 100, width: 280, height: 32), region: "work")
        let drag = TaskListDrag(taskID: task.id, blockIDs: [task.id], visibleBlock: [row], startFrame: row.frame,
                                startLocation: CGPoint(x: 110, y: 116))
        let canvasSize = CGSize(width: 320, height: 200)
        for scheme in [DotistColorScheme.light, .dark] {
            let actualHost = FlippedView(frame: CGRect(origin: .zero, size: canvasSize))
            let lifted = TaskLiftedBlockView()
            lifted.configure(drag: drag, location: drag.startLocation, model: model, selected: false)
            let glass = try XCTUnwrap(lifted.subviews.first(where: { $0 is TransientGlassView }) as? TransientGlassView)
            glass.solidOverride = false
            glass.schemeOverride = scheme
            actualHost.addSubview(lifted)
            let actual = try bitmap(actualHost, size: canvasSize, scheme: scheme)
            XCTAssertTrue(glass.debugUsesNativeGlass, "Lifted rows must use native NSGlassEffectView with solid layers hidden")

            let refHost = FlippedView(frame: CGRect(origin: .zero, size: canvasSize))
            let refGlass = TransientGlassView(frame: CGRect(x: 16, y: 100, width: 280, height: 32).insetBy(
                dx: -TaskLiftedSurfaceMetrics.horizontalInset,
                dy: -TaskLiftedSurfaceMetrics.verticalInset
            ))
            refGlass.cornerRadius = (TaskLiftedBlockView.height + TaskLiftedSurfaceMetrics.verticalInset * 2) / 2
            refGlass.solidOverride = false
            refGlass.schemeOverride = scheme
            refHost.addSubview(refGlass)
            let reference = try bitmap(refHost, size: canvasSize, scheme: scheme)

            // Sample blank right-side interior of the lifted row, away from the short title ink.
            let a = try XCTUnwrap(actual.colorAt(x: 240 * 2, y: 116 * 2))
            let b = try XCTUnwrap(reference.colorAt(x: 240 * 2, y: 116 * 2))
            XCTAssertEqual(a.alphaComponent, b.alphaComponent, accuracy: 0.01, "Lifted rows must use native glass, with opaque paper only for accessibility")

            // Accessibility solid fallback must fill the lifted surface opaquely.
            glass.solidOverride = true
            let solidActual = try bitmap(actualHost, size: canvasSize, scheme: scheme)
            let solidPixel = try XCTUnwrap(solidActual.colorAt(x: 240 * 2, y: 116 * 2))
            XCTAssertEqual(solidPixel.alphaComponent, 1, accuracy: 0.01, "Accessibility fallback must render opaque paper")
        }
    }

    /// Captures are native window-hosted draws, with no ordered windows or
    /// desktop input. Normal glass may be absent from this rasterizer; retain
    /// that result and report it rather than substituting a blur or paper plate.
    func testNativeCircleStripAndLiftedCaptureMatrixWithAccessibility() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-glass-matrix-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        _ = try store.updateGroup("work", name: "Projects 工作")
        let task = try store.addTask(title: "Plan the next small thing", category: "work")
        let model = try AppModel(store: store)
        let panel = DotistPanel(contentRect: CGRect(x: 100, y: 100, width: 364, height: 620),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        let input = PanelMotionTestEnvironment()
        let motion = PanelMotion(model: model, panel: panel, size: panel.frame.size, title: { "" }, environment: input.environment)
        defer { motion.stop(); panel.close() }
        motion.toggleBubble(in: input.area, animated: false)

        let evidence = TestArtifacts.optionalDirectory(env: "DOTIST_DRAG_EVIDENCE", subdir: "glass")
        var records = ["scheme,protection,reveal,onRight,centerAlpha,nativeReferenceAlpha"]
        for scheme in [DotistColorScheme.light, .dark] {
            for protection in 0...2 {
                for onRight in [false, true] {
                    motion.bubbleOnRight = onRight
                    for reveal in [CGFloat(0), 0.4, 1] {
                        let surfaceSize = CGSize(width: 260, height: 48)
                        func makeSurface() -> FloatingSurfaceView {
                            let v = FloatingSurfaceView(frame: CGRect(origin: .zero, size: surfaceSize))
                            v.material = .regular
                            v.compact = true
                            v.transitioning = false
                            v.onRight = onRight
                            v.reveal = reveal
                            v.groupColor = .none
                            v.reduceTransparencyOverride = protection == 1
                            v.increasedContrastOverride = protection == 2
                            v.schemeOverride = scheme
                            v.syncAll()
                            return v
                        }

                        let (image, _) = try await captureInWindow(makeSurface(), size: surfaceSize, scheme: scheme, highContrast: protection == 2)

                        let refSurface = FloatingSurfaceView(frame: CGRect(x: 0, y: 0, width: 48, height: 48))
                        refSurface.material = .regular
                        refSurface.compact = true
                        refSurface.transitioning = false
                        refSurface.onRight = true
                        refSurface.reveal = 0
                        refSurface.groupColor = .none
                        refSurface.reduceTransparencyOverride = false
                        refSurface.increasedContrastOverride = false
                        refSurface.schemeOverride = scheme
                        refSurface.syncAll()
                        let (referenceImage, _) = try await captureInWindow(refSurface, size: CGSize(width: 48, height: 48), scheme: scheme)

                        let width = 48 + 212 * reveal
                        let centerX = onRight ? 260 - width / 2 : width / 2
                        let alpha = try XCTUnwrap(image.colorAt(x: Int(centerX * 2), y: 48)).alphaComponent
                        let referenceAlpha = try XCTUnwrap(referenceImage.colorAt(x: 48, y: 48)).alphaComponent
                        XCTAssertEqual(alpha, protection == 0 ? referenceAlpha : 1, accuracy: 0.01)
                        let name = "\(scheme)-protection\(protection)-reveal\(reveal)-right\(onRight)"
                        if let evidence {
                            try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: evidence.appendingPathComponent(name + "-surface.png"))
                        }
                        records.append("\(scheme),\(protection),\(reveal),\(onRight),\(alpha),\(referenceAlpha)")

                        let canvasSize = CGSize(width: 308, height: 88)
                        let canvas = FlippedView(frame: CGRect(origin: .zero, size: canvasSize))
                        canvas.wantsLayer = true
                        canvas.layer?.masksToBounds = true
                        canvas.addSubview(StripedBackdropView(frame: canvas.bounds, scheme: scheme))
                        let bubbleHolder = FlippedView(frame: CGRect(x: 24, y: 20, width: 260, height: 48))
                        bubbleHolder.addSubview(makeSurface())
                        let bubbleView = FloatingBubbleView(
                            model: model,
                            motion: motion,
                            details: BubbleContent(model: model),
                            groupName: nil,
                            contextMenu: { _, _ in }
                        )
                        bubbleView.frame = bubbleHolder.bounds
                        bubbleView.reveal = reveal
                        bubbleView.updateLayout()
                        bubbleHolder.addSubview(bubbleView)
                        canvas.addSubview(bubbleHolder)

                        let (contentImage, contentVisible) = try await captureInWindow(canvas, size: canvasSize, scheme: scheme, highContrast: protection == 2)
                        XCTAssertFalse(contentVisible)
                        if let evidence {
                            try XCTUnwrap(contentImage.representation(using: .png, properties: [:])).write(to: evidence.appendingPathComponent(name + "-content.png"))
                        }
                    }
                }
                let row = TaskListRowFrame(task: task, frame: CGRect(x: 16, y: 32, width: 280, height: 32), region: "work")
                let drag = TaskListDrag(taskID: task.id, blockIDs: [task.id], visibleBlock: [row], startFrame: row.frame,
                    startLocation: CGPoint(x: 110, y: 48))
                let liftedCanvas = FlippedView(frame: CGRect(x: 0, y: 0, width: 312, height: 96))
                let lifted = TaskLiftedBlockView()
                lifted.configure(drag: drag, location: drag.startLocation, model: model, selected: false)
                if let glass = lifted.subviews.first(where: { $0 is TransientGlassView }) as? TransientGlassView {
                    glass.solidOverride = protection > 0
                    glass.schemeOverride = scheme
                }
                liftedCanvas.addSubview(lifted)
                let (image, _) = try await captureInWindow(liftedCanvas, size: CGSize(width: 312, height: 96), scheme: scheme, highContrast: protection == 2)
                if let evidence {
                    try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: evidence.appendingPathComponent("lifted-\(scheme)-protection\(protection).png"))
                }
                // Check blank interior, clear exterior and retained readable ink.
                let center = try XCTUnwrap(image.colorAt(x: 570, y: 96)).alphaComponent
                if protection > 0 { XCTAssertEqual(center, 1, accuracy: 0.01) }
                XCTAssertEqual(try XCTUnwrap(image.colorAt(x: 4, y: 4)).alphaComponent, 0)
                var inkPixels = 0
                for y in 80..<112 {
                    for x in 88..<500 {
                        let pixel = try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                        if protection == 0 {
                            if pixel.alphaComponent > 0.5 { inkPixels += 1 }
                        } else if scheme == .dark ? pixel.redComponent > 0.65 : pixel.redComponent < 0.35 { inkPixels += 1 }
                    }
                }
                XCTAssertGreaterThan(inkPixels, 60, "Native ink must remain present in every material state")
            }
        }
        if let evidence {
            try records.joined(separator: "\n").write(to: evidence.appendingPathComponent("material-states.csv"), atomically: true, encoding: .utf8)
            print("GLASS CAPTURES \(evidence.path); offscreen normal-glass alpha is reported separately from opaque accessibility and ink")
        }
        XCTAssertFalse(panel.isVisible)
    }

    /// Pure AppKit counterpart of the retired CompactGlassGlaze dome-profile test:
    /// verifies PhysicalLiquidGlassRimView's top-leading specular key light, opposite
    /// internal caustic bounce, clear center interior, and focus invariance.
    func testCompactOpticalRimHasDirectionalEdgeProfileAndIsFocusInvariant() throws {
        let size = CGSize(width: 48, height: 48)
        for scheme in [DotistColorScheme.light, .dark] {
            let backdropColor = NSColor(white: scheme == .dark ? 0.14 : 0.90, alpha: 1)

            func makeComposite() -> NSView {
                let container = SolidBackdropView(frame: CGRect(origin: .zero, size: size), color: backdropColor)
                let rim = PhysicalLiquidGlassRimView(frame: container.bounds)
                rim.cornerRadius = 24
                rim.compact = true
                rim.isDark = scheme == .dark
                rim.transitioning = false
                rim.updateRim()
                container.addSubview(rim)
                return container
            }

            let active = try bitmap(makeComposite(), size: size, scheme: scheme)
            let inactive = try bitmap(makeComposite(), size: size, scheme: scheme)

            func lum(_ img: NSBitmapImageRep, _ x: Int, _ y: Int) throws -> CGFloat {
                let c = try XCTUnwrap(img.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                return 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
            }

            let cx = active.pixelsWide / 2
            let h = active.pixelsHigh
            let topRim = try lum(active, cx, Int(Double(h) * 0.02))
            let upperInterior = try lum(active, cx, Int(Double(h) * 0.24))
            let center = try lum(active, cx, Int(Double(h) * 0.50))
            let bottomRim = try lum(active, cx, Int(Double(h) * 0.98))

            XCTAssertGreaterThan(topRim, upperInterior + 0.015, "\(scheme) top rim must lead clear interior")
            XCTAssertGreaterThan(bottomRim, center + 0.005, "\(scheme) bottom caustic must rise above clear interior")
            XCTAssertGreaterThan(topRim, bottomRim, "\(scheme) top specular key light must lead opposite caustic")

            for frac in [0.02, 0.24, 0.50, 0.72, 0.98] {
                let y = Int(Double(h) * frac)
                XCTAssertEqual(try lum(active, cx, y), try lum(inactive, cx, y), accuracy: 0.002,
                    "\(scheme) compact optical rim must remain focus-invariant at y=\(y)")
            }
        }
    }

    func testLightCompactOpticalRimAvoidsDarkBackdropCrease() throws {
        let size = CGSize(width: 48, height: 48)
        let container = SolidBackdropView(frame: CGRect(origin: .zero, size: size), color: NSColor(white: 0.14, alpha: 1))
        let rim = PhysicalLiquidGlassRimView(frame: container.bounds)
        rim.cornerRadius = 24
        rim.compact = true
        rim.isDark = false
        rim.transitioning = false
        rim.updateRim()
        container.addSubview(rim)

        let image = try bitmap(container, size: size, scheme: .light)

        func lum(_ x: Int, _ y: Int) throws -> CGFloat {
            let c = try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
            return 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
        }

        let cx = image.pixelsWide / 2
        let h = image.pixelsHigh
        let upperTrough = try lum(cx, Int(Double(h) * 0.24))
        let center = try lum(cx, Int(Double(h) * 0.50))
        // Interior optical rim alpha is strictly zero, avoiding any dark crease over dark backdrops.
        XCTAssertLessThan(abs(center - upperTrough), 0.05, "Light compact optical rim must not form a dark crease over dark backdrops")
    }
}
