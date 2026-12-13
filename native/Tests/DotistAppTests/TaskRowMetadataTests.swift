import AppKit
import DotistCore
import XCTest
@testable import DotistApp

@MainActor
final class TaskRowMetadataTests: XCTestCase {
    private final class SolidView: FlippedView {
        let color: NSColor
        init(color: NSColor, frame: NSRect = .zero) {
            self.color = color
            super.init(frame: frame)
        }
        required init?(coder: NSCoder) { nil }
        override var isOpaque: Bool { true }
        override func draw(_ dirtyRect: NSRect) { color.setFill(); bounds.fill() }
    }

    private func allSubviews(in root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap(allSubviews(in:))
    }

    func testMetadataKeepsItsWidthRightEdgeAndTitleGapAtEveryDepth() throws {
        _ = NSApplication.shared
        var metadataWidths: [CGFloat] = []
        let font = NSFont.systemFont(ofSize: 12)
        let dateText = "今天 · 2026-11-01 · 本周"
        let progressText = "1/2"
        let dateW = ceil((dateText as NSString).size(withAttributes: [.font: font]).width)
        let progressW = ceil((progressText as NSString).size(withAttributes: [.font: font]).width)
        let metaSize = CGSize(width: dateW + 8 + progressW + 2 + 8, height: 20)

        for depth in 0...4 {
            let rowHeight = TaskRowLayout.rowHeight(depth: depth, titleHeight: 20)
            let canvas = SolidView(color: .white, frame: CGRect(x: 0, y: 0, width: 364, height: rowHeight))
            let contentBounds = CGRect(x: 16, y: 0, width: 332, height: rowHeight)

            let circle = SolidView(color: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            circle.frame = TaskRowLayout.circleFrame(in: contentBounds, depth: depth)
            canvas.addSubview(circle)

            let titleWidth = TaskRowLayout.titleWidth(rowWidth: contentBounds.width, depth: depth, editing: false, metadataWidth: metaSize.width)
            let title = SolidView(color: NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
            title.frame = TaskRowLayout.titleFrame(in: contentBounds, depth: depth, titleWidth: titleWidth, titleHeight: 20)
            canvas.addSubview(title)

            let meta = SolidView(color: NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
            meta.frame = TaskRowLayout.metadataFrame(in: contentBounds, metadataSize: metaSize)
            canvas.addSubview(meta)

            let rep = try XCTUnwrap(renderAppKitView(canvas, size: canvas.bounds.size, scale: 2, appearance: .aqua))
            if let dir = TestArtifacts.optionalDirectory(subdir: "row-metadata") {
                let path = dir.appendingPathComponent("dotist-wE1-metadata-d\(depth).png")
                try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: path)
            }
            var titleX: [CGFloat] = [], metaX: [CGFloat] = []
            for y in 0..<rep.pixelsHigh {
                for x in 0..<rep.pixelsWide {
                    guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    if color.blueComponent > 0.9 && color.redComponent < 0.1 && color.greenComponent < 0.1 { titleX.append(CGFloat(x) / 2) }
                    if color.greenComponent > 0.9 && color.redComponent < 0.1 && color.blueComponent < 0.1 { metaX.append(CGFloat(x) / 2) }
                }
            }
            let left = try XCTUnwrap(metaX.min()), right = try XCTUnwrap(metaX.max()) + 0.5
            let titleRight = try XCTUnwrap(titleX.max()) + 0.5
            XCTAssertEqual(right, 348, accuracy: 0.5)
            XCTAssertGreaterThanOrEqual(left - titleRight, 7.5)
            metadataWidths.append(right - left)
        }
        XCTAssertGreaterThan(try XCTUnwrap(metadataWidths.first), 332 * 0.4, "Exercise metadata wider than the old compression cap")
        for width in metadataWidths { XCTAssertEqual(width, metadataWidths[0], accuracy: 0.5) }
    }

    func testMainWindowFocusedActionsLeaveProgressPixelsVisible() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-wE1-metadata-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        let task = try store.addTask(title: "A long title which must give its trailing metadata and actions enough space", category: DotistGroup.inboxID, dueDate: Date().dotistDay)
        for index in 0..<2 { _ = try store.addTask(title: "child \(index)", category: task.category, parentId: task.id) }
        let model = try AppModel(store: store)

        let canvas = SolidView(color: .white, frame: NSRect(x: 0, y: 0, width: 364, height: 620))
        let panel = MainPanelView(
            model: model,
            state: TaskPanelState(),
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        panel.frame = canvas.bounds
        canvas.addSubview(panel)
        canvas.appearance = NSAppearance(named: .aqua)

        let window = NSWindow(contentRect: canvas.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = canvas
        defer { window.makeFirstResponder(nil); window.close() }

        canvas.layoutSubtreeIfNeeded()
        canvas.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(120))
        canvas.layoutSubtreeIfNeeded()
        panel.refreshCachedFramesFromTable()

        let row = try XCTUnwrap(panel.rowFrames.first { $0.task.id == task.id })
        func snapshot(_ name: String) throws -> NSBitmapImageRep {
            canvas.layoutSubtreeIfNeeded()
            canvas.displayIfNeeded()
            let rep = try XCTUnwrap(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
            canvas.cacheDisplay(in: canvas.bounds, to: rep)
            if let dir = TestArtifacts.optionalDirectory(subdir: "row-metadata") {
                let path = dir.appendingPathComponent("dotist-wE1-row-\(name).png")
                try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: path)
            }
            return rep
        }

        let idle = try snapshot("idle")
        panel.focusTaskRow(task.id)
        try await Task.sleep(for: .milliseconds(250))
        canvas.layoutSubtreeIfNeeded()
        let focused = try snapshot("focused")

        let scale = CGFloat(idle.pixelsWide) / 364
        var progressChanges = 0, actionChanges = 0
        for y in Int(row.frame.minY * scale)..<Int(row.frame.maxY * scale) {
            for x in Int(210 * scale)..<Int(348 * scale) {
                let before = try XCTUnwrap(idle.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                let after = try XCTUnwrap(focused.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                let delta = abs(before.redComponent - after.redComponent) + abs(before.greenComponent - after.greenComponent) + abs(before.blueComponent - after.blueComponent)
                if delta > 0.05 {
                    if CGFloat(x) / scale >= 320 { progressChanges += 1 }
                    else if CGFloat(x) / scale < 280 { actionChanges += 1 }
                }
            }
        }
        XCTAssertEqual(progressChanges, 0, "Focusing the row must not hide or cover its progress button")
        XCTAssertGreaterThan(actionChanges, 0, "The real focused row must reveal its actions to the left")
    }

    func testRowActionsHideWhenIdleFadeInOnFocusAndHideAfterBlur() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-row-actions-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        let task = try store.addTask(title: "Focus action task", category: DotistGroup.inboxID)
        let model = try AppModel(store: store)

        let panel = MainPanelView(
            model: model,
            state: TaskPanelState(),
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        panel.frame = NSRect(x: 0, y: 0, width: 364, height: 320)
        let window = NSWindow(contentRect: panel.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = panel
        defer { window.makeFirstResponder(nil); window.close() }

        panel.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        _ = renderAppKitView(panel, size: panel.bounds.size, scale: 1)

        let cell = try XCTUnwrap(allSubviews(in: panel).compactMap { $0 as? TaskRowCellView }.first {
            $0.accessibilityIdentifier() == "task-row:\(task.id)"
        })
        let deleteButton = try XCTUnwrap(allSubviews(in: cell).compactMap { $0 as? DotistPlainButton }.first {
            $0.toolTip == model.text("删除")
        })
        let actionsContainer = try XCTUnwrap(deleteButton.superview)

        XCTAssertTrue(actionsContainer.isHidden, "Idle row actions must stay hidden before hover or focus")
        XCTAssertEqual(actionsContainer.alphaValue, 0, accuracy: 0.01)

        panel.focusTaskRow(task.id)
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertFalse(actionsContainer.isHidden, "Focused row must reveal action buttons")
        XCTAssertEqual(actionsContainer.alphaValue, 1, accuracy: 0.05)

        XCTAssertTrue(window.makeFirstResponder(nil))
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(actionsContainer.isHidden, "Blurring row must hide action buttons after fade-out")
        XCTAssertEqual(actionsContainer.alphaValue, 0, accuracy: 0.05)
    }
}
