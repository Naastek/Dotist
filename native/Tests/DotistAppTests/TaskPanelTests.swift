import AppKit
import DotistCore
import XCTest
@testable import DotistApp

@MainActor
final class TaskPanelTests: XCTestCase {
    func testDragStaysActiveUntilItsSessionEndsAndThenAppliesQueuedChanges() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-drag-test-\(UUID().uuidString)")
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        defer { try? FileManager.default.removeItem(at: directory) }
        let task = try store.addTask(title: "拖动中的任务", category: DotistGroup.inboxID)
        let model = try AppModel(store: store)
        model.beginDrag(task.id, scope: "group:inbox:false")
        _ = try store.patchTask(id: task.id, title: "另一个面板的修改")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(model.dragId, task.id, "A drag ends with its session, not a global mouse-button poll")
        XCTAssertEqual(model.tasks.first?.title, "拖动中的任务")
        model.endDrag()
        XCTAssertNil(model.dragId)
        XCTAssertNil(model.dragScope)
        XCTAssertEqual(model.tasks.first?.title, "另一个面板的修改")
    }

    func testGroupPanelsKeepNavigationAndCompactGeometryIndependent() throws {
        guard NSScreen.main != nil else { throw XCTSkip("Group-panel placement requires a WindowServer display") }
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-panel-test-\(UUID().uuidString)")
        let model = try AppModel(store: TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path))
        var closed = 0
        let work = GroupPanelController(model: model, groupID: "work", near: NSRect(x: 700, y: 100, width: 364, height: 620),
            showViews: {}, showSearch: {}, showSettings: {}, showGroupPanel: { _ in }, didClose: { _ in closed += 1 })
        let life = GroupPanelController(model: model, groupID: "life", near: NSRect(x: 1100, y: 100, width: 364, height: 620),
            showViews: {}, showSearch: {}, showSettings: {}, showGroupPanel: { _ in }, didClose: { _ in closed += 1 })
        defer {
            if work.window?.contentView != nil { work.close() }
            if life.window?.contentView != nil { life.close() }
            try? FileManager.default.removeItem(at: directory)
        }
        let input = PanelMotionTestEnvironment(area: try XCTUnwrap(NSScreen.main?.visibleFrame))
        work.motion.environment = input.environment
        life.motion.environment = input.environment
        work.state.scope = "today"
        work.state.groupID = "study"
        XCTAssertEqual(life.state.groupID, "life")
        XCTAssertEqual(life.state.scope, "all")
        XCTAssertEqual(model.scope, "all")
        let expanded = try XCTUnwrap(work.window).frame.size
        work.toggleCompact()
        life.toggleCompact()
        XCTAssertTrue(work.motion.animationInProgress)
        XCTAssertTrue(life.motion.animationInProgress)
        XCTAssertEqual(input.pendingFrameAnimationCount, 2)
        try input.completeFrameAnimation(for: try XCTUnwrap(life.window))
        XCTAssertFalse(life.motion.animationInProgress)
        XCTAssertTrue(work.motion.animationInProgress, "Each panel must receive its own completion")
        try input.completeFrameAnimation(for: try XCTUnwrap(work.window))
        XCTAssertFalse(work.motion.animationInProgress)
        XCTAssertEqual(work.window?.frame.size, NSSize(width: 48, height: 48))
        XCTAssertEqual(life.window?.frame.size, NSSize(width: 48, height: 48))
        work.toggleCompact()
        XCTAssertTrue(work.motion.animationInProgress)
        try input.completeFrameAnimation(for: try XCTUnwrap(work.window))
        XCTAssertFalse(work.motion.animationInProgress)
        XCTAssertEqual(work.window?.frame.size, expanded)
        XCTAssertFalse(work.compact)
        XCTAssertTrue(life.compact)
        XCTAssertEqual(input.pendingFrameAnimationCount, 0)
        work.close()
        life.close()
        XCTAssertEqual(closed, 2)
        XCTAssertNil(work.window?.contentView)
        XCTAssertNil(life.window?.contentView)
    }

    func testDateRangeLabelNeverMixesAbsoluteDateAndRelativeWeekday() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-range-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = try TaskStore(databasePath: tempDir.appendingPathComponent("tasks.sqlite").path)
        var patch = DotistSettingsPatch()
        patch.language = "zh-CN"
        _ = try store.updateSettings(patch)
        let model = try AppModel(store: store)
        let now = try XCTUnwrap(Date.dotistDay("2026-12-14"))

        // Range whose end falls within the next 6 days must NOT render "12月1日 – 周五"
        let range = model.dateRangeLabel(start: "2026-12-01", end: "2026-12-18", now: now)
        XCTAssertFalse(range.contains("周"), "Date range must not mix weekday names: \(range)")
        XCTAssertTrue(range.contains("12") && range.contains("1") && range.contains("18"), "Unexpected zh-CN range: \(range)")

        // Single day 4 days away uses explicit calendar date, not ambiguous weekday
        let singleFuture = model.dateRangeLabel(start: "2026-12-18", end: "2026-12-18", now: now)
        XCTAssertFalse(singleFuture.contains("周"), "Single calendar date 4 days out should be explicit: \(singleFuture)")
        XCTAssertTrue(singleFuture.contains("18"), "Unexpected single future date: \(singleFuture)")

        // Today/tomorrow stay concise
        XCTAssertEqual(model.dateRangeLabel(start: "2026-12-14", end: "2026-12-14", now: now), "今天")
        XCTAssertEqual(model.dateRangeLabel(start: "2026-12-15", end: "2026-12-15", now: now), "明天")
    }

    func testSwitchingFromAllToFirstGroupWithEmptyInboxCausesZeroVerticalShift() throws {
        _ = NSApplication.shared
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-shift-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = try TaskStore(databasePath: tempDir.appendingPathComponent("tasks.sqlite").path)
        let work = try XCTUnwrap(try store.listGroups().first { $0.id != DotistGroup.inboxID })
        _ = try store.addTask(title: "FSDI", category: work.id)
        let model = try AppModel(store: store)
        let state = TaskPanelState()

        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {},
            close: nil,
            primary: true,
            isCompactOrAnimating: { false },
            sideTabDropTarget: nil,
            endSideTabDrop: nil
        )
        panel.frame = CGRect(x: 0, y: 0, width: 364, height: 620)
        panel.layoutSubtreeIfNeeded()
        panel.reloadListEntries()

        let allWorkHeader = try XCTUnwrap(panel.groupFrames.first { $0.id == work.id })
        let allFirstRow = try XCTUnwrap(panel.rowFrames.first { $0.task.title == "FSDI" })

        state.groupID = work.id
        panel.reloadListEntries()

        let singleWorkHeader = try XCTUnwrap(panel.groupFrames.first { $0.id == work.id })
        let singleFirstRow = try XCTUnwrap(panel.rowFrames.first { $0.task.title == "FSDI" })

        XCTAssertEqual(allWorkHeader.frame.minY, singleWorkHeader.frame.minY, accuracy: 0.01, "Group header must not shift vertically when switching from All to first group")
        XCTAssertEqual(allFirstRow.frame.minY, singleFirstRow.frame.minY, accuracy: 0.01, "First task row must not shift vertically when switching from All to first group")
    }
}
