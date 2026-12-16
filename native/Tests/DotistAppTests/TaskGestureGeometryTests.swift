import AppKit
import DotistCore
import XCTest
@testable import DotistApp

@MainActor
final class TaskGestureGeometryTests: XCTestCase {
    private func allSubviews(in root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap(allSubviews(in:))
    }

    func testDragPresentationPreservesInitialRowsAndScrolledDocument() async throws {
        try await checkDragPresentation(scope: "all")
    }

    func testFilteredDragDoesNotAppendEmptyGroupsOrMoveExistingRows() async throws {
        try await checkDragPresentation(scope: "today")
    }

    func testZeroHeightRowLeavesGeometryNativePickupAndAccessibilityTogether() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-zero-row-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        let group = try store.addGroup(name: "Collapsible")
        let task = try store.addTask(title: "Sized task", category: group.id)

        // 1. Direct pickup runtime filtering: a registered NSView whose height collapses to 0
        //    leaves TaskReorderRuntime.pickupFrames immediately and returns when restored to 32.
        let panelContainer = FlippedView(frame: CGRect(x: 0, y: 0, width: 240, height: 80))
        let rowView = FlippedView(frame: CGRect(x: 0, y: 0, width: 200, height: 32))
        rowView.setAccessibilityIdentifier("sized-row")
        panelContainer.addSubview(rowView)
        let probeWindow = NSWindow(contentRect: panelContainer.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        probeWindow.isReleasedWhenClosed = false
        probeWindow.contentView = panelContainer
        defer { probeWindow.close() }

        let probeRuntime = TaskReorderRuntime()
        let rowFrame = TaskListRowFrame(task: task, frame: rowView.frame)
        probeRuntime.registerPickup(panelContainer, role: .panel)
        probeRuntime.registerPickup(rowView, role: .row(.before(task.id)), row: rowFrame)
        XCTAssertEqual(probeRuntime.pickupFrames([rowFrame]).count, 1)

        rowView.frame.size.height = 0
        XCTAssertTrue(probeRuntime.pickupFrames([rowFrame]).isEmpty, "Zero-height registered view must be excluded from pickup frames")

        rowView.frame.size.height = 32
        XCTAssertEqual(probeRuntime.pickupFrames([rowFrame]).count, 1)

        // 2. Mounted MainPanelView: collapsing a group removes its task row from rowFrames,
        //    native pickup registration, and mounted row subviews/AX together; expanding restores all three.
        let model = try AppModel(store: store)
        let defaults = try makeTestDefaults(prefix: "zero-row")
        let state = TaskPanelState(scope: "all", collapseStore: TaskGroupCollapseStore(defaults: defaults))
        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        panel.frame = CGRect(x: 0, y: 0, width: 364, height: 320)
        let window = NSWindow(contentRect: panel.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = panel
        defer { window.close() }

        func flushPanel() async throws {
            try await Task.sleep(for: .milliseconds(50))
            panel.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
            _ = renderAppKitView(panel, size: panel.bounds.size, scale: 1)
            panel.refreshCachedFramesFromTable()
        }

        try await flushPanel()
        let stale = panel.rowFrames
        XCTAssertEqual(panel.rowFrames.filter { $0.task.id == task.id }.count, 1)
        XCTAssertEqual(panel.reorderRuntime.pickupFrames(panel.rowFrames).filter { $0.task.id == task.id }.count, 1)
        XCTAssertNotNil(allSubviews(in: panel).first { $0.accessibilityIdentifier() == "task-row:\(task.id)" })

        state.setGroupCollapsed(true, id: group.id)
        try await flushPanel()
        XCTAssertTrue(panel.rowFrames.filter { $0.task.id == task.id }.isEmpty)
        XCTAssertTrue(panel.reorderRuntime.pickupFrames(stale).filter { $0.task.id == task.id }.isEmpty)
        XCTAssertNil(allSubviews(in: panel).first { $0.accessibilityIdentifier() == "task-row:\(task.id)" })

        state.setGroupCollapsed(false, id: group.id)
        try await flushPanel()
        XCTAssertEqual(panel.rowFrames.filter { $0.task.id == task.id }.count, 1)
        XCTAssertEqual(panel.reorderRuntime.pickupFrames(panel.rowFrames).filter { $0.task.id == task.id }.count, 1)
        XCTAssertNotNil(allSubviews(in: panel).first { $0.accessibilityIdentifier() == "task-row:\(task.id)" })
        XCTAssertFalse(window.isVisible)
    }

    func testLegacyScrollerStyleDoesNotWidenRowsOnDragBegin() async throws {
        try await checkDragPresentation(scope: "all", forceLegacyScroller: true)
    }

    private func checkDragPresentation(scope: String, forceLegacyScroller: Bool = false) async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-wJ2-gesture-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        let tasks = try (0..<24).map { try store.addTask(title: "Task \($0)", category: DotistGroup.inboxID, dueDate: Date().dotistDay) }
        let model = try AppModel(store: store)
        let state = TaskPanelState(scope: scope)
        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        panel.frame = CGRect(x: 0, y: 0, width: 364, height: 620)
        let window = NSWindow(contentRect: panel.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = panel
        defer { window.close() }

        panel.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        _ = renderAppKitView(panel, size: panel.bounds.size, scale: 1)
        try await Task.sleep(for: .milliseconds(100))
        panel.layoutSubtreeIfNeeded()
        panel.refreshCachedFramesFromTable()

        let scroll = panel.taskScrollView
        if forceLegacyScroller {
            scroll.scrollerStyle = .legacy
            scroll.autohidesScrollers = false
            panel.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
            panel.refreshCachedFramesFromTable()
        }
        XCTAssertGreaterThan(scroll.documentView?.frame.height ?? 0, 620)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 96))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await Task.sleep(for: .milliseconds(80))
        panel.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        panel.refreshCachedFramesFromTable()

        let ordered = panel.rowFrames.sorted { $0.frame.minY < $1.frame.minY }
        let source = try XCTUnwrap(ordered.first { $0.frame.minY > 150 && $0.frame.maxY < 450 })
        let before = Dictionary(uniqueKeysWithValues: panel.rowFrames.map { ($0.task.id, $0.frame) })
        let offset = scroll.contentView.bounds.origin
        let documentHeight = try XCTUnwrap(scroll.documentView).bounds.height

        let runtime = panel.reorderRuntime
        runtime.send(.begin(source.task.id, CGPoint(x: 200, y: source.frame.midY)))
        try await Task.sleep(for: .milliseconds(80))
        panel.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        panel.refreshCachedFramesFromTable()

        XCTAssertEqual(scroll.contentView.bounds.origin, offset)
        XCTAssertEqual(scroll.documentView?.bounds.height, documentHeight)
        for row in panel.rowFrames {
            if row.task.id == source.task.id { XCTAssertEqual(row.frame.height, 32) }
            else { XCTAssertEqual(row.frame, before[row.task.id], "One gap replaces only the carried source height") }
        }
        XCTAssertEqual(panel.ghostFrame.height, source.frame.height)

        let sourceIndex = try XCTUnwrap(ordered.firstIndex(of: source))
        let destination = ordered[sourceIndex + 3]
        runtime.send(.move(source.task.id, CGPoint(x: 200, y: destination.frame.midY)))
        try await Task.sleep(for: .milliseconds(80))
        panel.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        panel.refreshCachedFramesFromTable()

        XCTAssertEqual(panel.ghostFrame.height, source.frame.height)
        XCTAssertEqual(panel.rowFrames.first { $0.task.id == source.task.id }?.frame.height, 32,
                       "The source itself is the single mounted placeholder")
        XCTAssertEqual(scroll.contentView.bounds.origin, offset)
        XCTAssertEqual(Set(model.tasks.map(\.id)), Set(tasks.map(\.id)))

        runtime.send(.cancel)
        try await Task.sleep(for: .milliseconds(80))
        panel.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        _ = renderAppKitView(panel, size: panel.bounds.size, scale: 1)
        XCTAssertEqual(scroll.documentView?.bounds.height, documentHeight)
        XCTAssertEqual(scroll.contentView.bounds.origin, offset)
    }
}
