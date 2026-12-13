import AppKit
import DotistCore
import XCTest
@testable import DotistApp

@MainActor
final class SearchDragTests: XCTestCase {
    private func descendants(_ view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }

    func testExpandedTaskPanelDoesNotHitItsWarmedInvisibleBubblePointer() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-warm-pointer-hit-\(UUID().uuidString)")
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        _ = try store.addTask(title: "QA-warm-pointer-hit", category: DotistGroup.inboxID)
        let model = try AppModel(store: store)
        let defaults = try makeTestDefaults(prefix: "warm-pointer")
        let state = TaskPanelState(collapseStore: TaskGroupCollapseStore(defaults: defaults))
        let size = NSSize(width: 364, height: 620)
        let window = DotistPanel(contentRect: NSRect(origin: NSPoint(x: 200, y: 200), size: size),
            styleMask: [.borderless, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = false
        let motion = PanelMotion(model: model, panel: window, size: size, title: { model.bubbleTitle })
        defer { motion.stop(); window.close(); try? FileManager.default.removeItem(at: directory) }
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        let content = MainPanelView(model: model, state: state, showViews: {}, showSearch: {}, showSettings: {},
            showGroupPanel: { _ in }, collapse: motion.toggleBubble)
        let host = FloatingPanelHostView(
            model: model,
            motion: motion,
            colorState: state,
            title: { model.bubbleTitle },
            groupName: nil,
            contextMenu: { _, _ in },
            content: content
        )
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        window.contentView = container
        host.layoutSubtreeIfNeeded()
        await Task.yield()
        host.layoutSubtreeIfNeeded()

        XCTAssertFalse(motion.bubble)
        // The expanded toolbar and task-list backdrop share the AppKit drag
        // view. Only the warmed bubble keeps the compact 48 pt bounds.
        let pointers = descendants(container).compactMap { $0 as? BubblePointerView }
            .filter { $0.bounds.size == NSSize(width: 48, height: 48) }
        XCTAssertEqual(pointers.count, 1, "The real bubble should remain mounted and warm")
        for pointer in pointers {
            var ancestor = pointer.superview
            var frames: [String] = []
            while let view = ancestor {
                frames.append("\(type(of: view)) frame=\(view.frame) inPanel=\(view.convert(view.bounds, to: container)) hidden=\(view.isHidden) alpha=\(view.alphaValue)")
                ancestor = view.superview
            }
            print("WARM_BUBBLE_POINTER frame=\(pointer.frame) inPanel=\(pointer.convert(pointer.bounds, to: container)) hidden=\(pointer.isHidden) ancestorHidden=\(pointer.isHiddenOrHasHiddenAncestor) alpha=\(pointer.alphaValue) ancestors=\(frames)")
        }
        // Header (44), active filter line (22), then the first 32pt task row.
        let taskTitlePoint = NSPoint(x: 90, y: 450)
        let taskHit = try XCTUnwrap(container.hitTest(taskTitlePoint))
        print("WARM_BUBBLE_TASK_HIT \(type(of: taskHit)) at \(taskTitlePoint)")
        XCTAssertFalse(taskHit is BubblePointerView, "The invisible bubble must not intercept the task title")
        let collapseButtonPoint = NSPoint(x: 340, y: 598)
        let headerHit = try XCTUnwrap(container.hitTest(collapseButtonPoint))
        print("WARM_BUBBLE_HEADER_HIT \(type(of: headerHit)) at \(collapseButtonPoint)")
        XCTAssertFalse(headerHit is BubblePointerView, "The invisible bubble must not intercept expanded header controls")
    }

    func testSearchShortcutTogglesVisibility() {
        XCTAssertEqual(CommandPaletteVisibility.action(isVisible: false), .show)
        XCTAssertEqual(CommandPaletteVisibility.action(isVisible: true), .hide)
    }
}
