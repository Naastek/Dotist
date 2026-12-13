import AppKit
import DotistCore
import QuartzCore
import XCTest
@testable import DotistApp

@MainActor
final class TransientGlassEdgeTests: XCTestCase {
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
            (scheme == .dark ? NSColor(white: 0.08, alpha: 1) : NSColor(white: 0.88, alpha: 1)).setFill()
            bounds.fill()
            guard let cg = NSGraphicsContext.current?.cgContext else { return }
            cg.saveGState()
            defer { cg.restoreGState() }
            cg.translateBy(x: bounds.midX, y: bounds.midY)
            cg.rotate(by: 18 * .pi / 180)
            let stripeW: CGFloat = 9
            let gap: CGFloat = 10
            let totalW = CGFloat(18) * stripeW + CGFloat(17) * gap
            for index in 0..<18 {
                let x = -totalW / 2 + CGFloat(index) * (stripeW + gap)
                let color = index.isMultiple(of: 2)
                    ? NSColor.systemOrange.withAlphaComponent(0.6)
                    : NSColor.systemBlue.withAlphaComponent(0.6)
                color.setFill()
                CGRect(x: x, y: -bounds.height * 2, width: stripeW, height: bounds.height * 4).fill()
            }
        }
    }

    private func captureWindow(_ content: NSView, size: CGSize, scheme: DotistColorScheme) async throws -> (NSBitmapImageRep, Bool) {
        _ = NSApplication.shared
        content.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = content
        defer { window.close() }
        content.layoutSubtreeIfNeeded()
        await Task.yield()
        content.layoutSubtreeIfNeeded()
        content.displayIfNeeded()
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
        content.cacheDisplay(in: content.bounds, to: rep)
        return (rep, window.isVisible)
    }

    /// Compositor glass is not guaranteed to appear in cacheDisplay. These are
    /// evidence captures, not a visual acceptance test for desktop refraction.
    func testOffscreenProductionVersusBareNativeGlassMatrix() async throws {
        let phase = ProcessInfo.processInfo.environment["DOTIST_GLASS_PHASE"] ?? "after"
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let output = root.appendingPathComponent(".cache/glass-edge-polish/native-edge").appendingPathComponent(phase)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var records = ["scheme,width,backdrop,tint,variant,centerAlpha"]
        for scheme in [DotistColorScheme.light, .dark] {
            for width in [CGFloat(48), 240] {
                for backdrop in [false, true] {
                    for color in [DotistGroupColor.none, .orange] {
                        for variant in ["production", "legacy-double-clip", "bare-regular", "matched-regular", "bare-clear", "container"] {
                            let size = CGSize(width: width, height: 48)
                            let rect = CGRect(origin: .zero, size: size)
                            let tint: NSColor? = color == .none ? nil : DotistTheme.tint(color, scheme)

                            func makeGlass(style: NSGlassEffectView.Style, tintColor: NSColor?) -> NSGlassEffectView {
                                let glass = NSGlassEffectView(frame: rect)
                                glass.style = style
                                glass.tintColor = tintColor
                                glass.cornerRadius = 24
                                return glass
                            }

                            let material: NSView
                            switch variant {
                            case "production":
                                let view = FloatingSurfaceView(frame: rect)
                                view.material = .regular
                                view.compact = true
                                view.transitioning = false
                                view.onRight = true
                                view.reveal = 1
                                view.groupColor = color
                                view.reduceTransparencyOverride = false
                                view.increasedContrastOverride = false
                                view.schemeOverride = scheme
                                view.syncAll()
                                material = view
                            case "legacy-double-clip":
                                let clip1 = FlippedView(frame: rect)
                                clip1.wantsLayer = true
                                clip1.layer?.cornerRadius = 24
                                clip1.layer?.cornerCurve = .continuous
                                clip1.layer?.masksToBounds = true
                                let clip2 = FlippedView(frame: rect)
                                clip2.wantsLayer = true
                                clip2.layer?.cornerRadius = 24
                                clip2.layer?.cornerCurve = .continuous
                                clip2.layer?.masksToBounds = true
                                clip2.addSubview(makeGlass(style: .regular, tintColor: tint))
                                clip1.addSubview(clip2)
                                material = clip1
                            case "bare-regular":
                                material = makeGlass(style: .regular, tintColor: nil)
                            case "matched-regular":
                                material = makeGlass(style: .regular, tintColor: tint)
                            case "bare-clear":
                                material = makeGlass(style: .clear, tintColor: nil)
                            default:
                                let container = NSGlassEffectContainerView(frame: rect)
                                container.contentView = makeGlass(style: .regular, tintColor: tint)
                                material = container
                            }

                            let canvasSize = CGSize(width: width + 48, height: 96)
                            let canvas = FlippedView(frame: CGRect(origin: .zero, size: canvasSize))
                            canvas.wantsLayer = true
                            canvas.layer?.masksToBounds = true
                            if backdrop {
                                canvas.addSubview(StripedBackdropView(frame: canvas.bounds, scheme: scheme))
                            }
                            let specimen = FlippedView(frame: CGRect(x: 24, y: 24, width: width, height: 48))
                            specimen.addSubview(material)
                            let label = OpticalTextView(
                                title: width == 48 ? "7" : "Review the next small thing   7",
                                size: width == 48 ? 20 : 13,
                                weight: .medium,
                                language: "en",
                                color: scheme == .dark ? .white : .black
                            )
                            label.alignment = .center
                            label.frame = specimen.bounds
                            specimen.addSubview(label)
                            canvas.addSubview(specimen)

                            let (image, isVisible) = try await captureWindow(canvas, size: canvasSize, scheme: scheme)
                            XCTAssertFalse(isVisible)
                            XCTAssertEqual(image.pixelsWide, Int((width + 48) * 2))
                            let name = "\(scheme)-\(Int(width))-backdrop\(backdrop)-\(color)-\(variant).png"
                            try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent(name))
                            // Blank area below the ink, inside the material.
                            let alpha = try XCTUnwrap(image.colorAt(x: Int((24 + width / 2) * 2), y: 124)).alphaComponent
                            records.append("\(scheme),\(width),\(backdrop),\(color),\(variant),\(alpha)")
                        }
                    }
                }
            }
        }
        try records.joined(separator: "\n").write(to: output.appendingPathComponent("captures.csv"), atomically: true, encoding: .utf8)
        print("GLASS EDGE EVIDENCE: \(output.path); not desktop visual acceptance")
    }
}
