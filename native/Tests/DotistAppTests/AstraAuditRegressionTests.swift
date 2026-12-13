import AppKit
import DotistCore
import XCTest
@testable import DotistApp

/// Targeted regression tests covering every P0 and critical P1 finding from the
/// independent GPT-6.3-Astra audit before merging/installing the pure AppKit rewrite.
@MainActor
final class AstraAuditRegressionTests: XCTestCase {
    private func makeModel() throws -> (AppModel, TaskStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-astra-audit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let store = try TaskStore(databasePath: dir.appendingPathComponent("tasks.sqlite").path)
        let model = try AppModel(store: store)
        return (model, store, dir)
    }

    private func makePanel(_ model: AppModel, scope: String = "all") throws -> (MainPanelView, NSWindow) {
        _ = NSApplication.shared
        let defaults = try makeTestDefaults(prefix: "astra")
        let state = TaskPanelState(scope: scope, collapseStore: TaskGroupCollapseStore(defaults: defaults))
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
        panel.layoutSubtreeIfNeeded()
        panel.reloadListEntries()
        return (panel, window)
    }

    // MARK: - P0-01: Main panel drag survives cell recycling & clears model.dragId

    func testMainPanelDragCompletesAndClearsModelDragIdAfterTableReload() async throws {
        let (model, store, _) = try makeModel()
        let t1 = try store.addTask(title: "First task", category: "work")
        let t2 = try store.addTask(title: "Second task", category: "work")
        model.refresh()
        try await Task.sleep(for: .milliseconds(80))

        let (panel, window) = try makePanel(model)
        defer { window.close() }
        panel.reloadListEntries()
        panel.layoutSubtreeIfNeeded()

        let row1 = try XCTUnwrap(panel.rowFrames.first { $0.task.id == t1.id })
        let row2 = try XCTUnwrap(panel.rowFrames.first { $0.task.id == t2.id })
        let startWinPt = panel.convert(CGPoint(x: row1.frame.midX, y: row1.frame.midY), to: nil)
        let dragWinPt = panel.convert(CGPoint(x: row2.frame.midX, y: row2.frame.maxY + 2), to: nil)

        panel.beginRowPointerDown(task: t1, windowPoint: startWinPt)
        panel.handleRowPointerDragged(windowPoint: dragWinPt)
        XCTAssertNotNil(panel.drag)
        XCTAssertEqual(model.dragId, t1.id)

        // Force full table reload mid-drag to simulate aggressive NSTableView cell recycling.
        panel.taskTableView.reloadData()
        panel.taskTableView.layoutSubtreeIfNeeded()

        // Release via panel-level pointer handler must still commit/finish cleanly and clear dragId.
        panel.handleRowPointerUp(windowPoint: dragWinPt)
        for _ in 0..<50 where model.dragId != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(panel.drag)
        XCTAssertNil(model.dragId, "AppModel.dragId must clear after drag ends even when cells recycled")

        // Verify subsequent task mutations still flow into AppModel and undo remains unlocked.
        _ = try store.addTask(title: "Post-drag task", category: "work")
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(model.tasks.contains { $0.title == "Post-drag task" })
    }

    // MARK: - P0-02: ViewsWindow drag cancel clears model.dragId even if card deallocates

    func testViewsWindowDragCancelClearsModelDragIdEvenAfterModelChange() async throws {
        let (model, store, _) = try makeModel()
        let task = try store.addTask(title: "Board card", category: "work")
        model.refresh()
        try await Task.sleep(for: .milliseconds(80))

        let views = ViewsWindowView(model: model)
        views.selectViewMode("board")
        views.frame = CGRect(x: 0, y: 0, width: 980, height: 680)
        views.layoutSubtreeIfNeeded()

        func findDragSource(in view: NSView) -> TaskDragSourceView? {
            if let source = view as? TaskDragSourceView, source.taskID == task.id { return source }
            for sub in view.subviews {
                if let found = findDragSource(in: sub) { return found }
            }
            return nil
        }

        let dragSource = try XCTUnwrap(findDragSource(in: views))
        dragSource.begin()
        XCTAssertEqual(model.dragId, task.id)

        // Mutate store while dragging; ViewsWindow must defer rebuild and drag.finish must stay valid.
        _ = try store.addTask(title: "Concurrent task", category: "work")
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(model.dragId, task.id)

        // Cancel drag (finish callback invoked without drop target performing operation).
        dragSource.finish()
        XCTAssertNil(model.dragId, "Cancelled ViewsWindow drag must clear AppModel.dragId")
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(model.tasks.contains { $0.title == "Concurrent task" })
    }

    // MARK: - P0-03: Draft blur save failure restores text and displays error banner immediately

    func testDraftBlurSaveFailureRestoresInputAndShowsErrorBanner() async throws {
        let (model, store, _) = try makeModel()
        let anchor = try store.addTask(title: "Anchor", category: "work")
        model.refresh()
        try await Task.sleep(for: .milliseconds(80))

        let (panel, window) = try makePanel(model)
        defer { window.close() }
        panel.reloadListEntries()
        panel.startDraft(after: anchor)

        let overlong = String(repeating: "字", count: 501)
        panel.draftTitle = overlong
        _ = panel.settleDraftRow(after: anchor.id, sealHistory: true)

        for _ in 0..<50 where panel.draftAfterTaskID == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(panel.draftAfterTaskID, anchor.id, "Failed draft blur must restore active draft row")
        XCTAssertEqual(panel.draftTitle, overlong, "Failed draft blur must preserve the user's original text")
        XCTAssertFalse(panel.errorLabel.isHidden, "Error banner must become visible immediately on first error")
    }

    // MARK: - P1-09 & P1-10: TaskAdjustmentPopoverController releases cleanly & avoids stale overwrite

    func testTaskAdjustmentPopoverDeallocatesWithoutRetainCycle() async throws {
        let (model, store, _) = try makeModel()
        let task = try store.addTask(title: "Original", category: "work")
        model.refresh()
        try await Task.sleep(for: .milliseconds(80))

        weak var weakController: TaskAdjustmentPopoverController?
        weak var weakRootView: NSView?
        do {
            let controller = TaskAdjustmentPopoverController(
                model: model,
                task: task,
                previous: nil,
                next: nil,
                dismiss: {}
            )
            weakController = controller
            let rootView = controller.view
            weakRootView = rootView
            controller.viewWillDisappear()
            controller.viewDidDisappear()
        }
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertNil(weakController, "TaskAdjustmentPopoverController must not leak via retain cycle")
        XCTAssertNil(weakRootView, "TaskAdjustmentPopoverController root view must not leak via onHeightChanged")
    }

    func testTaskAdjustmentPopoverDoesNotOverwriteExternalTitleUpdateOnClose() async throws {
        let (model, store, _) = try makeModel()
        let task = try store.addTask(title: "Initial", category: "work")
        model.refresh()
        try await Task.sleep(for: .milliseconds(80))

        let controller = TaskAdjustmentPopoverController(
            model: model,
            task: task,
            previous: nil,
            next: nil,
            dismiss: {}
        )
        let root = controller.view
        func findTitleField(in view: NSView) -> NSTextField? {
            if let f = view as? NSTextField, f.isEditable { return f }
            for sub in view.subviews {
                if let found = findTitleField(in: sub) { return found }
            }
            return nil
        }
        let field = try XCTUnwrap(findTitleField(in: root))
        field.stringValue = "Edited Once"
        _ = controller.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.tasks.first(where: { $0.id == task.id })?.title, "Edited Once")

        // External source (e.g. MCP) updates title while popover stays open.
        _ = try store.patchTask(id: task.id, title: "MCP External Update")
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(model.tasks.first(where: { $0.id == task.id })?.title, "MCP External Update")

        // Closing the popover must NOT overwrite the external update with "Edited Once".
        controller.viewWillDisappear()
        controller.viewDidDisappear()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.tasks.first(where: { $0.id == task.id })?.title, "MCP External Update")
    }

    // MARK: - P1-11: Popover dismissal clears activePopoverKind

    func testMainPanelPopoverDidCloseClearsActiveState() async throws {
        let (model, _, _) = try makeModel()
        let (panel, window) = try makePanel(model)
        defer { window.close() }
        panel.filterPresentation.toggle()
        let anchor = panel.headerContainer
        panel.togglePopover(.calendar, anchor: anchor) { _ in
            let vc = NSViewController()
            vc.view = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
            return vc
        }
        XCTAssertEqual(panel.activePopoverKind, .calendar)
        let pop = try XCTUnwrap(panel.activePopover)
        panel.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: pop))
        XCTAssertNil(panel.activePopoverKind)
        XCTAssertNil(panel.activePopover)
    }

    // MARK: - P1-16: SettingsWindow preserves MCP client choice across unrelated task updates

    func testSettingsWindowPreservesMCPClientAcrossTaskUpdates() async throws {
        let (model, store, _) = try makeModel()
        let settings = SettingsWindowView(
            model: model,
            updater: NativeUpdater(model: model),
            beginShortcutCapture: {},
            endShortcutCapture: { _, _ in },
            resetWindowSize: {}
        )
        settings.frame = CGRect(x: 0, y: 0, width: 880, height: 660)
        settings.selectModule(.mcp)
        settings.layoutSubtreeIfNeeded()

        func findSegmented(in view: NSView) -> NSSegmentedControl? {
            if let s = view as? NSSegmentedControl { return s }
            for sub in view.subviews {
                if let found = findSegmented(in: sub) { return found }
            }
            return nil
        }

        let picker = try XCTUnwrap(findSegmented(in: settings))
        picker.selectedSegment = 1 // Claude Code
        picker.sendAction(picker.action, to: picker.target)
        try await Task.sleep(for: .milliseconds(40))

        // Unrelated background task write must NOT reset MCP client back to Codex (segment 0).
        _ = try store.addTask(title: "Unrelated task", category: "work")
        try await Task.sleep(for: .milliseconds(120))

        let pickerAfter = try XCTUnwrap(findSegmented(in: settings))
        XCTAssertEqual(pickerAfter.selectedSegment, 1, "Unrelated task mutation must not reset MCP client choice")
    }

    // MARK: - Second-pass Astra audit blockers

    func testHoldTimerCancelledWhenWindowResignsKeyBeforeThreshold() async throws {
        let (model, store, _) = try makeModel()
        let task = try store.addTask(title: "Hold target", category: "work")
        model.refresh()
        try await Task.sleep(for: .milliseconds(80))

        let (panel, window) = try makePanel(model)
        defer { window.close() }
        panel.reloadListEntries()
        let row = try XCTUnwrap(panel.rowFrames.first { $0.task.id == task.id })
        let pt = panel.convert(CGPoint(x: row.frame.midX, y: row.frame.midY), to: nil)

        panel.beginRowPointerDown(task: task, windowPoint: pt)
        try await Task.sleep(for: .milliseconds(50))
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        try await Task.sleep(for: .milliseconds(380))

        XCTAssertNil(panel.drag, "Hold timer must be cancelled on window resignKey before 300ms")
        XCTAssertNil(model.dragId, "Model dragId must remain nil after pre-threshold interruption")
    }

    func testClickToEditWorksAfterScrollingLongList() async throws {
        let (model, store, _) = try makeModel()
        var tasks: [DotistTask] = []
        for i in 0..<35 {
            tasks.append(try store.addTask(title: "Scroll item \(i)", category: "work"))
        }
        model.refresh()
        try await Task.sleep(for: .milliseconds(100))

        let (panel, window) = try makePanel(model)
        defer { window.close() }
        panel.reloadListEntries()
        panel.layoutSubtreeIfNeeded()

        let target = tasks[28]
        panel.scrollToTaskID(target.id)
        panel.taskScrollView.layoutSubtreeIfNeeded()
        panel.taskTableView.layoutSubtreeIfNeeded()

        let rowIdx = try XCTUnwrap(panel.presentedEntries.firstIndex(where: { $0.row?.task.id == target.id }))
        let rectInTable = panel.taskTableView.rect(ofRow: rowIdx)
        let ptInWindow = panel.taskTableView.convert(CGPoint(x: rectInTable.midX, y: rectInTable.midY), to: nil)

        panel.beginRowPointerDown(task: target, windowPoint: ptInWindow)
        panel.handleRowPointerUp(windowPoint: ptInWindow)

        XCTAssertEqual(panel.editingTaskID, target.id, "Clicking a scrolled row must still enter inline edit mode")
    }

    func testDraftFailurePreservesTextEvenWhenSwitchingToAnotherTask() async throws {
        let (model, store, _) = try makeModel()
        let t1 = try store.addTask(title: "Anchor 1", category: "work")
        let t2 = try store.addTask(title: "Other task", category: "work")
        model.refresh()
        try await Task.sleep(for: .milliseconds(80))

        let (panel, window) = try makePanel(model)
        defer { window.close() }
        panel.reloadListEntries()
        panel.startDraft(after: t1)

        let overlong = String(repeating: "文", count: 501)
        panel.draftTitle = overlong
        _ = panel.settleDraftRow(after: t1.id, sealHistory: true)
        // User immediately clicks another task to edit before the async failure returns.
        panel.beginEditing(t2)

        for _ in 0..<50 where panel.failedDraftRecovery == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(panel.editingTaskID, t2.id, "New editing session must remain undisturbed")
        XCTAssertEqual(panel.failedDraftRecovery?.title, overlong, "Failed draft text must be preserved in recovery storage")
        XCTAssertEqual(panel.composerText, overlong, "Failed draft text must also be preserved in empty composer")
    }

    func testTaskAdjustmentPopoverCommitsShiftedStartAndDueRangeAtomically() async throws {
        let (model, store, _) = try makeModel()
        let task = try store.addTask(title: "Range task", category: "work")
        _ = try store.setDateRange(task.id, start: "2026-12-01", due: "2026-12-05")
        model.refresh()
        try await Task.sleep(for: .milliseconds(80))

        let latestTask = try XCTUnwrap(model.tasks.first { $0.id == task.id })
        let controller = TaskAdjustmentPopoverController(
            model: model,
            task: latestTask,
            previous: nil,
            next: nil,
            dismiss: {}
        )
        let root = controller.view
        func allTextFields(in view: NSView) -> [NSTextField] {
            var list: [NSTextField] = []
            if let f = view as? NSTextField, f.isEditable { list.append(f) }
            for sub in view.subviews { list.append(contentsOf: allTextFields(in: sub)) }
            return list
        }
        let fields = allTextFields(in: root)
        let startField = try XCTUnwrap(fields.first { $0.stringValue == "2026-12-01" })
        let dueField = try XCTUnwrap(fields.first { $0.stringValue == "2026-12-05" })
        startField.stringValue = "2026-12-10"
        dueField.stringValue = "2026-12-15"

        controller.viewWillDisappear()
        controller.viewDidDisappear()
        for _ in 0..<50 {
            if let updated = model.tasks.first(where: { $0.id == task.id }),
               updated.startDate == "2026-12-10", updated.dueDate == "2026-12-15" { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let updated = try XCTUnwrap(model.tasks.first { $0.id == task.id })
        XCTAssertEqual(updated.startDate, "2026-12-10", "Shifted startDate must commit atomically with new dueDate")
        XCTAssertEqual(updated.dueDate, "2026-12-15", "Shifted dueDate must commit atomically with new startDate")
    }

    func testClosingGroupRowsExcludedFromDisplayOrderDuringAnimation() async throws {
        let (model, store, _) = try makeModel()
        let workTask = try store.addTask(title: "Work item", category: "work")
        let inboxTask = try store.addTask(title: "Inbox item", category: DotistGroup.inboxID)
        model.refresh()
        try await Task.sleep(for: .milliseconds(80))

        let (panel, window) = try makePanel(model)
        defer { window.close() }
        panel.reloadListEntries()
        XCTAssertTrue(panel.displayOrder.contains(workTask.id))

        panel.state.setGroupCollapsed(true, id: "work")
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertFalse(panel.displayOrder.contains(workTask.id), "Closing paint-only rows must not stay in keyboard displayOrder")
        XCTAssertTrue(panel.displayOrder.contains(inboxTask.id))
    }
}
