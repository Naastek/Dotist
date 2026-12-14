import AppKit
import DotistCore
import XCTest
@testable import DotistApp

@MainActor
final class NativeFloatingGlassTests: XCTestCase {
    private func descendants<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
        ((root as? T).map { [$0] } ?? []) + root.subviews.flatMap { descendants(type, in: $0) }
    }

    private func capture(_ view: NSView, scale: CGFloat) throws -> NSBitmapImageRep {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: max(1, Int(ceil(view.bounds.width * scale))),
            pixelsHigh: max(1, Int(ceil(view.bounds.height * scale))),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        rep.size = view.bounds.size
        rep.bitmapData?.initialize(repeating: 0, count: rep.bytesPerRow * rep.pixelsHigh)
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    func testPanelReusesSystemGlassAcrossAllThreeForms() async throws {
        _ = NSApplication.shared
        let size = CGSize(width: 364, height: 440)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        defer { window.close() }

        let surface = FloatingSurfaceView(frame: NSRect(origin: .zero, size: size))
        surface.material = .regular
        surface.compact = false
        surface.transitioning = false
        surface.onRight = true
        surface.reveal = 0
        surface.groupColor = .orange
        surface.reduceTransparencyOverride = false
        surface.increasedContrastOverride = false
        surface.schemeOverride = .light
        window.contentView = surface
        surface.syncAll()

        func installedGlass() throws -> NSGlassEffectView {
            let views = descendants(NSGlassEffectView.self, in: surface)
            XCTAssertEqual(views.count, 1)
            return try XCTUnwrap(views.first)
        }

        await Task.yield()
        _ = try capture(surface, scale: 1)
        let glass = try installedGlass()
        XCTAssertEqual(glass.style, .regular)
        XCTAssertNotNil(glass.tintColor)
        XCTAssertNil(glass.hitTest(CGPoint(x: 20, y: 20)))

        let middle = CGSize(width: 180, height: 230)
        let ball = CGSize(width: 48, height: 48)
        let strip = CGSize(width: 182, height: 48)
        let forms: [(CGSize, DotistPanelMaterial, Bool, CGFloat, Bool, NSGlassEffectView.Style)] = [
            (middle, .regular, true, 0, true, .regular),
            (ball, .regular, true, 0, false, .regular),
            (strip, .regular, true, 1, false, .regular),
            (ball, .clear, true, 0, false, .clear),
            (strip, .clear, true, 1, false, .clear),
            (middle, .regular, false, 0, true, .regular),
            (size, .regular, false, 0, false, .regular),
            (size, .clear, false, 0, false, .clear),
        ]
        for (bounds, material, compact, reveal, transitioning, expectedStyle) in forms {
            window.setContentSize(bounds)
            surface.frame = NSRect(origin: .zero, size: bounds)
            surface.material = material
            surface.compact = compact
            surface.reveal = reveal
            surface.transitioning = transitioning
            surface.syncAll()
            await Task.yield()
            _ = try capture(surface, scale: 1)
            XCTAssertTrue(try installedGlass() === glass)
            XCTAssertEqual(glass.style, expectedStyle)
            XCTAssertEqual(glass.bounds.width, bounds.width - 4, accuracy: 0.5)
            XCTAssertEqual(glass.bounds.height, bounds.height - 4, accuracy: 0.5)
        }
    }

    func testCalendarKeepsItsOpaquePaperWithoutPanelGlass() async throws {
        _ = NSApplication.shared
        let model = try AppModel(store: TaskStore(databasePath: ":memory:"))
        let controller = RangeCalendarViewController(
            model: model,
            start: "2026-11-23",
            end: "2026-11-23",
            choose: { _, _ in },
            close: {}
        )
        let size = CGSize(width: 344, height: 360)
        let calendarView = controller.view
        calendarView.frame = NSRect(origin: .zero, size: size)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = calendarView
        defer { window.close() }

        await Task.yield()
        let image = try capture(calendarView, scale: 1)
        XCTAssertTrue(descendants(NSGlassEffectView.self, in: calendarView).isEmpty)
        for x in [4, 340] {
            XCTAssertEqual(try XCTUnwrap(image.colorAt(x: x, y: image.pixelsHigh / 2)).alphaComponent,
                1, accuracy: 0.01)
        }
    }

    func testRangeCalendarPreservesPopoverInsetOriginOnRebuildAndOmitsDoneFooter() throws {
        _ = NSApplication.shared
        let model = try AppModel(store: TaskStore(databasePath: ":memory:"))
        let controller = RangeCalendarViewController(
            model: model,
            start: "2026-12-14",
            end: "2026-12-14",
            choose: { _, _ in },
            close: {}
        )
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 370, height: 320))
        let calendarView = controller.view
        let popoverInset = CGPoint(x: 13, y: 13)
        calendarView.frame = NSRect(origin: popoverInset, size: controller.preferredContentSize)
        host.addSubview(calendarView)

        // Ensure no redundant Done button remains in the popover
        func allButtons(_ root: NSView) -> [NSButton] {
            root.subviews.flatMap { ($0 as? NSButton).map { [$0] } ?? [] } + root.subviews.flatMap(allButtons)
        }
        let buttons = allButtons(calendarView)
        XCTAssertFalse(buttons.contains { $0.accessibilityLabel() == model.text("完成") })

        // Triggering a day click rebuilds the calendar; NSPopoverFrame's inset origin must never reset to .zero
        let dayButton = try XCTUnwrap(buttons.first { $0.accessibilityLabel()?.contains("20") == true })
        dayButton.performClick(nil)
        XCTAssertEqual(calendarView.frame.origin, popoverInset, "Rebuilding calendar must preserve NSPopover inset origin")
    }
}
