import AppKit
import XCTest
@testable import DotistApp

/// Sample painted pixels across animated gap frames to verify group heading ink
/// and the following task row move in lockstep without overlapping.
@MainActor
final class TaskDragFlowTests: XCTestCase {
    private final class SolidView: NSView {
        let fillColor: NSColor
        init(color: NSColor) {
            self.fillColor = color
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }
        override var isOpaque: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            fillColor.setFill()
            bounds.fill()
        }
    }

    private final class FlowHostView: FlippedView {
        let header: GroupCollapseHeaderView
        let taskBar = SolidView(color: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        var gap: CGFloat = 64 { didSet { needsLayout = true; layout() } }

        override init(frame frameRect: NSRect) {
            header = GroupCollapseHeaderView(title: "work", language: "en", collapsed: false, hovered: false, toggle: {})
            super.init(frame: frameRect)
            addSubview(header)
            addSubview(taskBar)
        }

        required init?(coder: NSCoder) { nil }
        override var isOpaque: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.white.setFill()
            bounds.fill()
        }

        override func layout() {
            super.layout()
            header.frame = CGRect(x: 0, y: gap, width: bounds.width, height: 32)
            taskBar.frame = CGRect(x: 0, y: gap + 32, width: bounds.width, height: 32)
        }
    }

    private func capture(_ view: NSView) throws -> NSBitmapImageRep {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(view.bounds.width),
            pixelsHigh: Int(view.bounds.height),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    func testHeaderInkAndTaskPixelsShareEveryAnimationFrame() async throws {
        _ = NSApplication.shared
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        DotistDesign.registerFonts(in: repo.appendingPathComponent(".cache/native-migration/fonts"))

        let host = FlowHostView(frame: CGRect(x: 0, y: 0, width: 240, height: 200))
        host.appearance = NSAppearance(named: .aqua)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        defer { window.close() }

        _ = try capture(host)
        let evidence = TestArtifacts.optionalDirectory(env: "DOTIST_DRAG_EVIDENCE", subdir: "drag-renderings")
        var samples = ["frame\theaderY\ttaskY"]
        let steps = 24
        for index in 0..<steps {
            let progress = CGFloat(index) / CGFloat(steps - 1)
            host.gap = 64 * (1 - progress)
            let image = try capture(host)
            if let evidence {
                try image.representation(using: .png, properties: [:])?.write(to: evidence.appendingPathComponent("flow-current.png"))
            }
            var ink: [Int] = [], task: [Int] = []
            for y in 0..<image.pixelsHigh {
                for x in 0..<60 {
                    guard let c = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    if c.redComponent - c.greenComponent > 0.5 && c.redComponent - c.blueComponent > 0.5 { task.append(y) }
                    if max(c.redComponent, c.greenComponent, c.blueComponent) < 0.5 { ink.append(y) }
                }
            }
            let top = try XCTUnwrap(ink.min()), bottom = try XCTUnwrap(ink.max())
            let row = try XCTUnwrap(task.min())
            samples.append("\(index)\t\(top)\t\(row)")
            XCTAssertLessThan(bottom, row, "Heading ink must never overlap the following task")
            XCTAssertEqual(CGFloat(top + bottom) / 2, CGFloat(row) - 15.5, accuracy: 1.5,
                           "The heading and task must share their presentation displacement")
            if (index == 2 || index == 12), let evidence {
                try image.representation(using: .png, properties: [:])?.write(to:
                    evidence.appendingPathComponent("header-flow-\(index).png"))
            }
        }
        if let evidence {
            try samples.joined(separator: "\n").write(to: evidence.appendingPathComponent("header-flow.tsv"), atomically: true, encoding: .utf8)
        }
        XCTAssertFalse(window.isVisible)
    }
}
