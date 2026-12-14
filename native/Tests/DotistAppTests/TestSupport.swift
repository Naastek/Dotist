import AppKit
import DotistCore
import Foundation
import XCTest
@testable import DotistApp

/// Renders any AppKit `NSView` into an offscreen `NSBitmapImageRep` at the requested backing scale and appearance.
@MainActor
func renderAppKitView(
    _ view: NSView,
    size: CGSize,
    scale: CGFloat = 2,
    appearance: NSAppearance.Name = .aqua
) -> NSBitmapImageRep? {
    _ = NSApplication.shared
    view.frame = NSRect(origin: .zero, size: size)
    view.appearance = NSAppearance(named: appearance)
    view.layoutSubtreeIfNeeded()
    let pixelsWide = max(1, Int(ceil(size.width * scale)))
    let pixelsHigh = max(1, Int(ceil(size.height * scale)))
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelsWide,
        pixelsHigh: pixelsHigh,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }
    rep.size = size
    view.cacheDisplay(in: view.bounds, to: rep)
    return rep
}

/// Controls whether visual regression matrices run representative fast sweeps (default)
/// or full exhaustive Cartesian sweeps (`DOTIST_FULL_VISUAL_MATRIX=1`).
enum TestMatrix {
    static var exhaustive: Bool {
        ProcessInfo.processInfo.environment["DOTIST_FULL_VISUAL_MATRIX"] == "1"
    }
}

/// Registers bundled fonts once per test process instead of wiping caches before every test method.
@MainActor
enum TestFonts {
    private static var registered = false

    static func ensureRegistered() {
        guard !registered else { return }
        registered = true
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        DotistDesign.registerFonts(in: repo.appendingPathComponent(".cache/native-migration/fonts"))
    }
}

/// Fast zero-ObjC RGBA8 / Alpha8 pixel reader replacing `NSBitmapImageRep.colorAt(x:y:)` in tight loops.
/// Converts colorspace at most once per bitmap instead of once per pixel.
struct FastPixelBuffer {
    let width: Int
    let height: Int
    let bytesPerRow: Int
    let samplesPerPixel: Int
    let premultiplied: Bool
    let alphaFirst: Bool
    private let backing: NSBitmapImageRep
    private let base: UnsafePointer<UInt8>

    init?(_ rep: NSBitmapImageRep, colorSpace: NSColorSpace? = nil) {
        let resolved: NSBitmapImageRep
        if let target = colorSpace,
           rep.samplesPerPixel >= 3,
           rep.colorSpace != target,
           let converted = rep.converting(to: target, renderingIntent: .default) {
            resolved = converted
        } else {
            resolved = rep
        }
        guard !resolved.isPlanar,
              resolved.bitsPerSample == 8,
              resolved.samplesPerPixel == 1 || resolved.samplesPerPixel == 2 || resolved.samplesPerPixel >= 4,
              let ptr = resolved.bitmapData else { return nil }
        self.backing = resolved
        self.width = resolved.pixelsWide
        self.height = resolved.pixelsHigh
        self.bytesPerRow = resolved.bytesPerRow
        self.samplesPerPixel = resolved.samplesPerPixel
        self.premultiplied = !resolved.bitmapFormat.contains(.alphaNonpremultiplied)
        self.alphaFirst = resolved.bitmapFormat.contains(.alphaFirst)
        self.base = UnsafePointer(ptr)
    }

    @inline(__always)
    func alphaByte(x: Int, y: Int) -> UInt8 {
        if samplesPerPixel == 1 {
            return base[y * bytesPerRow + x]
        }
        if samplesPerPixel == 2 {
            let idx = y * bytesPerRow + x * 2
            return alphaFirst ? base[idx] : base[idx + 1]
        }
        let idx = y * bytesPerRow + x * samplesPerPixel
        return alphaFirst ? base[idx] : base[idx + 3]
    }

    /// Returns unpremultiplied `(r, g, b, a)` in `[0, 1]`, matching `NSColor` channel semantics.
    @inline(__always)
    func rgba(x: Int, y: Int) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
        if samplesPerPixel == 1 {
            let a = CGFloat(base[y * bytesPerRow + x]) / 255.0
            return (0, 0, 0, a)
        }
        if samplesPerPixel == 2 {
            let idx = y * bytesPerRow + x * 2
            let gByte = alphaFirst ? base[idx + 1] : base[idx]
            let aByte = alphaFirst ? base[idx] : base[idx + 1]
            if aByte == 0 { return (0, 0, 0, 0) }
            let a = CGFloat(aByte) / 255.0
            let g = (premultiplied && aByte < 255) ? min(1, CGFloat(gByte) / CGFloat(aByte)) : CGFloat(gByte) / 255.0
            return (g, g, g, a)
        }
        let idx = y * bytesPerRow + x * samplesPerPixel
        let rOff = alphaFirst ? 1 : 0
        let aOff = alphaFirst ? 0 : 3
        let aByte = base[idx + aOff]
        if aByte == 0 { return (0, 0, 0, 0) }
        let a = CGFloat(aByte) / 255.0
        if premultiplied && aByte < 255 {
            let inv = 1.0 / CGFloat(aByte)
            return (
                min(1, CGFloat(base[idx + rOff]) * inv),
                min(1, CGFloat(base[idx + rOff + 1]) * inv),
                min(1, CGFloat(base[idx + rOff + 2]) * inv),
                a
            )
        }
        return (
            CGFloat(base[idx + rOff]) / 255.0,
            CGFloat(base[idx + rOff + 1]) / 255.0,
            CGFloat(base[idx + rOff + 2]) / 255.0,
            a
        )
    }

    /// Returns raw premultiplied bytes `(r, g, b, a)` in `0...255` without floating-point math.
    @inline(__always)
    func rawBytes(x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        if samplesPerPixel == 1 {
            return (0, 0, 0, base[y * bytesPerRow + x])
        }
        if samplesPerPixel == 2 {
            let idx = y * bytesPerRow + x * 2
            let g = alphaFirst ? base[idx + 1] : base[idx]
            let a = alphaFirst ? base[idx] : base[idx + 1]
            return (g, g, g, a)
        }
        let idx = y * bytesPerRow + x * samplesPerPixel
        if alphaFirst {
            return (base[idx + 1], base[idx + 2], base[idx + 3], base[idx])
        }
        return (base[idx], base[idx + 1], base[idx + 2], base[idx + 3])
    }
}

@MainActor
func flushMainQueue() async {
    await Task.yield()
    await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
    }
}

@MainActor
func waitUntil(
    timeout: TimeInterval = 3.0,
    pollMs: Int = 5,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ condition: @MainActor () -> Bool
) async throws {
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    while !condition() {
        if ProcessInfo.processInfo.systemUptime >= deadline {
            XCTFail("Timed out waiting for condition after \(timeout)s", file: file, line: line)
            return
        }
        try await Task.sleep(for: .milliseconds(pollMs))
    }
}

/// Window-hosted AppKit captures only. Never order/activate a window or send
/// desktop events. Missing glyph pixels are failures, not a passing skip.
@MainActor
final class NativeRenderingFixture<Content: NSView> {
    let host: Content
    let window: NSWindow
    private let captureView = CaptureBackdropView()
    private let scaleProbe = DrawingScaleProbe()
    var lastDrawingScale: CGFloat? { scaleProbe.scale }

    private final class CaptureBackdropView: NSView {
        var backgroundColor: NSColor?
        override var isOpaque: Bool { backgroundColor != nil }
        override func draw(_ dirtyRect: NSRect) {
            if let backgroundColor {
                backgroundColor.setFill()
                bounds.fill()
            }
        }
    }

    private final class DrawingScaleProbe: NSView {
        var scale: CGFloat?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            if let transform = NSGraphicsContext.current?.cgContext.ctm { scale = hypot(transform.a, transform.b) }
        }
    }

    private final class FixtureWindow: NSWindow {
        var simulatedBackingScale: CGFloat?
        override var backingScaleFactor: CGFloat { simulatedBackingScale ?? super.backingScaleFactor }
    }

    init(
        _ content: Content,
        size: CGSize,
        colorSpace: NSColorSpace? = nil,
        simulatedBackingScale: CGFloat? = nil,
        appearance: NSAppearance.Name? = nil,
        backgroundColor: NSColor? = nil
    ) {
        _ = NSApplication.shared
        host = content
        host.frame = CGRect(origin: .zero, size: size)
        let fixtureWindow = FixtureWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false, screen: NSScreen.main)
        fixtureWindow.simulatedBackingScale = simulatedBackingScale
        window = fixtureWindow
        window.isReleasedWhenClosed = false
        if let colorSpace { window.colorSpace = colorSpace }
        if let appearance {
            let resolved = NSAppearance(named: appearance)
            window.appearance = resolved
            captureView.appearance = resolved
        }
        captureView.backgroundColor = backgroundColor
        captureView.frame = host.frame
        window.contentView = captureView
        captureView.addSubview(host)
        host.layoutSubtreeIfNeeded()
        scaleProbe.frame = captureView.bounds
        scaleProbe.autoresizingMask = [.width, .height]
        captureView.addSubview(scaleProbe)
    }

    func close() { window.makeFirstResponder(nil); window.close() }

    func descendants<T: NSView>(_ type: T.Type) -> [T] {
        func visit(_ view: NSView) -> [T] {
            (view as? T).map { [$0] } ?? view.subviews.flatMap(visit)
        }
        return visit(host)
    }

    func capture(scale: CGFloat) async throws -> NSBitmapImageRep {
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        let raw = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: max(1, Int((host.bounds.width * scale).rounded())),
            pixelsHigh: max(1, Int((host.bounds.height * scale).rounded())),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let image = raw.retagging(with: window.colorSpace ?? .sRGB) ?? raw
        image.size = host.bounds.size
        image.bitmapData?.initialize(repeating: 0, count: image.bytesPerRow * image.pixelsHigh)
        scaleProbe.scale = nil
        scaleProbe.needsDisplay = true
        captureView.effectiveAppearance.performAsCurrentDrawingAppearance {
            captureView.cacheDisplay(in: captureView.bounds, to: image)
        }
        return image
    }
}

/// Advances the real layout timers on explicit logical time. Slow AX queries
/// and bitmap captures cannot consume the transition before it is inspected.
@MainActor
final class LayoutMotionTestClock {
    private var time: TimeInterval = 1_000
    private let saved = LayoutMotionInputs.testOverride
    init(reduceMotion: Bool = false) {
        LayoutMotionInputs.testOverride = .init(now: { [unowned self] in self.time }, reduceMotion: reduceMotion)
    }
    func advance(by interval: TimeInterval) async throws {
        advanceTime(by: interval)
        try await Task.sleep(for: .milliseconds(25))
    }
    func advanceTime(by interval: TimeInterval) { time += interval }
    func restore() { LayoutMotionInputs.testOverride = saved }
}

extension XCTestCase {
    /// Creates an isolated in-memory `UserDefaults` so tests never touch `cfprefsd`
    /// or leak plists into `~/Library/Preferences/`.
    func makeTestDefaults(prefix: String = "case", file: StaticString = #filePath, line: UInt = #line) throws -> UserDefaults {
        _ = (prefix, file, line)
        return EphemeralTestDefaults()
    }
}

enum TestArtifacts {
    /// Returns a writable directory only when explicitly requested via `env` or
    /// `DOTIST_SAVE_TEST_ARTIFACTS=1` (placed under `.cache/test-artifacts/<subdir>`).
    static func optionalDirectory(env: String? = nil, subdir: String = "general") -> URL? {
        let environment = ProcessInfo.processInfo.environment
        let target: URL
        if let env, let custom = environment[env], !custom.isEmpty {
            target = URL(fileURLWithPath: custom)
        } else if environment["DOTIST_SAVE_TEST_ARTIFACTS"] == "1" {
            let repo = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            target = repo.appendingPathComponent(".cache/test-artifacts/\(subdir)")
        } else {
            return nil
        }
        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        return target
    }
}
