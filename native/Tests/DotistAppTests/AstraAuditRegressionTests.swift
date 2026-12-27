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

        XCTAssertNil(panel.activePointerHoldTimer, "Hold timer must be invalidated on window resignKey")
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
        // Pre-populate bottom composer so recovery cannot rely on composer being empty.
        panel.composerText = "Existing bottom draft"
        panel.composerField.stringValue = "Existing bottom draft"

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
        XCTAssertEqual(panel.composerText, "Existing bottom draft", "Non-empty bottom composer must not be clobbered")
        XCTAssertEqual(panel.failedDraftRecovery?.title, overlong, "Failed draft text must be preserved in recovery storage")

        // An unrelated save completing must not clear the pending failed draft snapshot.
        panel.addTaskFromComposer()
        for _ in 0..<50 where !model.tasks.contains(where: { $0.title == "Existing bottom draft" }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(model.tasks.contains(where: { $0.title == "Existing bottom draft" }), "Unrelated bottom composer save must succeed")
        XCTAssertEqual(panel.failedDraftRecovery?.title, overlong, "Unrelated save must not discard pending failed draft")

        // Once the competing edit finishes, the failed draft must restore inline for the user.
        _ = panel.settleEditing(for: t2.id, sealHistory: true)
        XCTAssertEqual(panel.draftAfterTaskID, t1.id, "Failed draft must restore inline after competing edit ends")
        XCTAssertEqual(panel.draftTitle, overlong, "Restored inline draft must retain full failed text")
        XCTAssertNil(panel.failedDraftRecovery, "Recovery snapshot clears once restored into live draft editor")
    }

    func testGroupDraftFailureRestoresAfterCompetingEditEnds() async throws {
        let (model, store, _) = try makeModel()
        let workGroup = try XCTUnwrap(model.groups.first { $0.id == "work" })
        let otherTask = try store.addTask(title: "Inbox task", category: DotistGroup.inboxID)
        model.refresh()
        try await Task.sleep(for: .milliseconds(80))

        let (panel, window) = try makePanel(model)
        defer { window.close() }
        panel.reloadListEntries()
        panel.composerText = "Keep composer"
        panel.composerField.stringValue = "Keep composer"

        panel.beginGroupDraft(workGroup, after: nil)
        let overlong = String(repeating: "组", count: 501)
        panel.groupTitles[workGroup.id] = overlong
        panel.saveGroupDraft(workGroup, continuing: true)
        panel.beginEditing(otherTask)

        for _ in 0..<50 where panel.failedDraftRecovery == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(panel.editingTaskID, otherTask.id)
        XCTAssertEqual(panel.composerText, "Keep composer")
        XCTAssertEqual(panel.failedDraftRecovery?.title, overlong)

        panel.cancelEditing()
        XCTAssertEqual(panel.addingToGroup, workGroup.id, "Failed group draft must restore after competing edit cancels")
        XCTAssertEqual(panel.groupTitles[workGroup.id], overlong)
        XCTAssertNil(panel.failedDraftRecovery)
    }

    func testInFlightDraftSuccessDoesNotClobberNewTaskEditingSession() async throws {
        let (model, store, _) = try makeModel()
        let t1 = try store.addTask(title: "Anchor 1", category: "work")
        let t2 = try store.addTask(title: "Task B", category: "work")
        model.refresh()
        try await Task.sleep(for: .milliseconds(80))

        let (panel, window) = try makePanel(model)
        defer { window.close() }
        panel.reloadListEntries()

        panel.startDraft(after: t1)
        panel.draftTitle = "Draft A Valid"
        panel.saveDraft(after: t1, continueEditing: true)
        // Before Draft A finishes saving, user switches to edit Task B and types unsaved text.
        panel.beginEditing(t2)
        panel.editedTitle = "Unsaved edit on B"

        for _ in 0..<60 where !model.tasks.contains(where: { $0.title == "Draft A Valid" }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(40))

        XCTAssertTrue(model.tasks.contains(where: { $0.title == "Draft A Valid" }), "In-flight Draft A must have actually persisted")
        XCTAssertEqual(panel.editingTaskID, t2.id, "Old draft completion must not clear active Task B editor")
        XCTAssertEqual(panel.editedTitle, "Unsaved edit on B", "Old draft completion must not wipe Task B unsaved text")
        XCTAssertNil(panel.draftAfterTaskID, "Old draft continueEditing must not open a new draft over Task B")
    }

    func testFailedDraftFixedAndSavedDoesNotReappearAfterLaterCancel() async throws {
        let (model, store, _) = try makeModel()
        let t1 = try store.addTask(title: "Anchor 1", category: "work")
        let t2 = try store.addTask(title: "Task B", category: "work")
        model.refresh()
        try await Task.sleep(for: .milliseconds(80))

        let (panel, window) = try makePanel(model)
        defer { window.close() }
        panel.reloadListEntries()

        panel.startDraft(after: t1)
        panel.draftTitle = String(repeating: "超", count: 501)
        panel.saveDraft(after: t1, continueEditing: true)
        for _ in 0..<50 where panel.draftSaving {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(panel.draftAfterTaskID, t1.id, "Failed draft must remain live in place")
        XCTAssertNil(panel.failedDraftRecovery, "Live failed draft must not enqueue a duplicate recovery ghost")

        panel.draftTitle = "Fixed valid draft"
        panel.saveDraft(after: t1, continueEditing: false)
        for _ in 0..<50 where !model.tasks.contains(where: { $0.title == "Fixed valid draft" }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(model.tasks.contains(where: { $0.title == "Fixed valid draft" }))

        panel.beginEditing(t2)
        panel.cancelEditing()
        XCTAssertNil(panel.draftAfterTaskID, "Fixed draft must never resurrect after cancelling another task")
        XCTAssertNil(panel.failedDraftRecovery)
    }

    func testNewDraftCreatedWhileOldDraftSaveInFlightStillSavesOnBlur() async throws {
        let (model, store, _) = try makeModel()
        let t1 = try store.addTask(title: "Anchor 1", category: "work")
        let t2 = try store.addTask(title: "Task B", category: "work")
        let t3 = try store.addTask(title: "Task D", category: "work")
        model.refresh()
        try await Task.sleep(for: .milliseconds(80))

        let (panel, window) = try makePanel(model)
        defer { window.close() }
        panel.reloadListEntries()

        // Start in-flight save for Draft A.
        panel.startDraft(after: t1)
        panel.draftTitle = "Draft A InFlight"
        panel.saveDraft(after: t1, continueEditing: true)
        XCTAssertTrue(panel.draftSaving)

        // Immediately switch to Task B, then start Draft C, then switch to Task D before A finishes.
        panel.beginEditing(t2)
        panel.startDraft(after: t2)
        panel.draftTitle = "Draft C Must Save"
        XCTAssertFalse(panel.draftSaving, "New draft session must not inherit old draftSaving flag")
        panel.beginEditing(t3)

        for _ in 0..<80 {
            let hasA = model.tasks.contains(where: { $0.title == "Draft A InFlight" })
            let hasC = model.tasks.contains(where: { $0.title == "Draft C Must Save" })
            if hasA && hasC { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(model.tasks.contains(where: { $0.title == "Draft A InFlight" }), "Draft A must save")
        XCTAssertTrue(model.tasks.contains(where: { $0.title == "Draft C Must Save" }), "Draft C must save instead of being cleared by stale draftSaving")
        XCTAssertEqual(panel.editingTaskID, t3.id)
    }

    func testTaskAdjustmentPopoverCommitsShiftedStartAndDueRangeAtomically() async throws {
        let (model, store, _) = try makeModel()
        let task = try store.addTask(title: "Range task", category: "work")
        let seeded = try store.setDateRange(task.id, start: "2026-12-01", due: "2026-12-05")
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

        // Press Enter directly inside startField (previously triggered single-field conflict) AND immediately disappear.
        let handled = startField.delegate?.control?(startField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))) ?? false
        XCTAssertTrue(handled, "Enter in startField must be handled by unified range submit")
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
        XCTAssertEqual(updated.revision, seeded.revision + 1, "Shifted range + disappear must perform exactly ONE atomic DB write")

        // A single undo must revert BOTH dates together.
        model.undoLast()
        for _ in 0..<50 {
            if let reverted = model.tasks.first(where: { $0.id == task.id }),
               reverted.startDate == "2026-12-01", reverted.dueDate == "2026-12-05" { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let reverted = try XCTUnwrap(model.tasks.first { $0.id == task.id })
        XCTAssertEqual(reverted.startDate, "2026-12-01")
        XCTAssertEqual(reverted.dueDate, "2026-12-05")
    }

    func testTaskAdjustmentPopoverPreservesConcurrentExternalUpdateToUnmodifiedDate() async throws {
        let (model, store, _) = try makeModel()
        let task = try store.addTask(title: "Concurrent date task", category: "work")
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
        // User edits ONLY startDate; dueField remains untouched.
        startField.stringValue = "2026-12-02"

        // External write updates dueDate directly in SQLite before model.tasks refreshes.
        _ = try store.setDueDate(task.id, date: "2026-12-20")

        controller.viewWillDisappear()
        controller.viewDidDisappear()

        for _ in 0..<50 {
            if let live = try store.listTasks().first(where: { $0.id == task.id }),
               live.startDate == "2026-12-02" { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let live = try XCTUnwrap(try store.listTasks().first(where: { $0.id == task.id }))
        XCTAssertEqual(live.startDate, "2026-12-02", "Edited startDate must be saved")
        XCTAssertEqual(live.dueDate, "2026-12-20", "Unmodified dueDate must preserve concurrent external update in SQLite")
    }

    func testTaskAdjustmentPopoverDetectsInTransactionDateConflict() async throws {
        let (model, store, _) = try makeModel()
        let task = try store.addTask(title: "Conflict date task", category: "work")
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
        startField.stringValue = "2026-12-02"

        // External write mutates startDate directly in SQLite without refreshing model.tasks.
        _ = try store.setStartDate(task.id, date: "2026-12-03")

        _ = startField.delegate?.control?(startField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        for _ in 0..<50 {
            if model.tasks.first(where: { $0.id == task.id })?.startDate == "2026-12-03" { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        root.layoutSubtreeIfNeeded()
        func allButtons(in view: NSView) -> [NSButton] {
            var list: [NSButton] = []
            if let b = view as? NSButton { list.append(b) }
            for sub in view.subviews { list.append(contentsOf: allButtons(in: sub)) }
            return list
        }
        let useLatestBtn = allButtons(in: root).first { !$0.isHidden && $0.title == model.text("使用最新日期") }
        XCTAssertNotNil(useLatestBtn, "In-transaction conflict must surface the visible conflict recovery button")
        let live = try XCTUnwrap(try store.listTasks().first(where: { $0.id == task.id }))
        XCTAssertEqual(live.startDate, "2026-12-03", "In-transaction baseline conflict must prevent stale startDate overwrite")
    }

    func testDateRangeFailureStillCommitsUpdatedValidRangeQueuedInFlight() async throws {
        let (model, store, _) = try makeModel()
        let task = try store.addTask(title: "Queued range task", category: "work")
        _ = try store.setDateRange(task.id, start: "2026-12-01", due: "2026-12-05")
        model.refresh()
        try await Task.sleep(for: .milliseconds(80))

        let latestTask = try XCTUnwrap(model.tasks.first { $0.id == task.id })
        var controller: TaskAdjustmentPopoverController? = TaskAdjustmentPopoverController(
            model: model,
            task: latestTask,
            previous: nil,
            next: nil,
            dismiss: {}
        )
        let root = try XCTUnwrap(controller).view
        func allTextFields(in view: NSView) -> [NSTextField] {
            var list: [NSTextField] = []
            if let f = view as? NSTextField, f.isEditable { list.append(f) }
            for sub in view.subviews { list.append(contentsOf: allTextFields(in: sub)) }
            return list
        }
        let fields = allTextFields(in: root)
        let startField = try XCTUnwrap(fields.first { $0.stringValue == "2026-12-01" })
        let dueField = try XCTUnwrap(fields.first { $0.stringValue == "2026-12-05" })

        // First submit an invalid range (start > due) via Enter.
        startField.stringValue = "2026-12-10"
        _ = startField.delegate?.control?(startField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))

        // Before the invalid write fails back on main, user fixes dueDate and closes the popover.
        dueField.stringValue = "2026-12-15"
        controller?.viewWillDisappear()
        controller?.viewDidDisappear()
        controller = nil

        for _ in 0..<80 {
            if let live = try store.listTasks().first(where: { $0.id == task.id }),
               live.startDate == "2026-12-10", live.dueDate == "2026-12-15" { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let live = try XCTUnwrap(try store.listTasks().first(where: { $0.id == task.id }))
        XCTAssertEqual(live.startDate, "2026-12-10", "Valid queued startDate must still commit after earlier invalid attempt fails")
        XCTAssertEqual(live.dueDate, "2026-12-15", "Valid queued dueDate must still commit even after popover dismissed")
    }

    func testClosingGroupRowsExcludedFromDisplayOrderAndFocusDuringAnimation() async throws {
        let (model, store, _) = try makeModel()
        let workTask = try store.addTask(title: "Work item", category: "work")
        let inboxTask = try store.addTask(title: "Inbox item", category: DotistGroup.inboxID)
        model.refresh()
        try await Task.sleep(for: .milliseconds(80))

        let (panel, window) = try makePanel(model)
        defer { window.close() }
        panel.reloadListEntries()
        XCTAssertTrue(panel.displayOrder.contains(workTask.id))

        var focusRequested = false
        let sub = panel.selection.row(workTask.id).focusRequest.sink { focusRequested = true }
        defer { sub.cancel() }

        panel.state.setGroupCollapsed(true, id: "work")
        panel.reloadAll()
        // Verify even while the closing row is still presented as paint-only (expanded == false),
        // it is excluded from displayOrder and focusTaskRow does not emit focusRequest.
        if !DotistMotion.shouldReduceMotion {
            let closingEntry = panel.presentedEntries.first { $0.row?.task.id == workTask.id }
            XCTAssertEqual(closingEntry?.expanded, false, "Closing row should be in paint-only collapsed state during animation")
        }
        XCTAssertFalse(panel.displayOrder.contains(workTask.id), "Closing paint-only rows must not stay in keyboard displayOrder")
        panel.focusTaskRow(workTask.id)
        XCTAssertFalse(focusRequested, "focusTaskRow must not emit focusRequest for a closing/collapsed row")
        XCTAssertTrue(panel.displayOrder.contains(inboxTask.id))
    }

    func testPlainButtonRuleOpacityAndColorSwatchVisualDefaults() {
        let btn = DotistPlainButton()
        XCTAssertEqual(btn.title, "", "DotistPlainButton must clear AppKit's default 'Button' title")
        XCTAssertEqual(btn.alternateTitle, "")

        let light = NSAppearance(named: .aqua)
        let multiplied = DotistDesign.resolve(DotistDesign.rule, opacity: 0.65, in: light)
        XCTAssertLessThan(multiplied.alpha, 0.25, "Multiplied rule opacity must stay faint rather than replacing alpha with 0.65")
        XCTAssertGreaterThan(multiplied.alpha, 0.03)

        let swatch = DotistColorPaletteView.ColorSwatchButton(color: .none, selected: false)
        XCTAssertEqual(swatch.frame.size, CGSize(width: 24, height: 24))
    }

    func testShiftTabInDraftRowUpdatesVisualIndentationImmediately() async throws {
        let (model, store, _) = try makeModel()
        let parent = try store.addTask(title: "Parent", category: DotistGroup.inboxID)
        model.refresh()
        try await Task.sleep(for: .milliseconds(80))

        let (panel, window) = try makePanel(model)
        defer { window.close() }
        panel.reloadListEntries()
        panel.startDraft(after: parent, asChild: false)
        try await Task.sleep(for: .milliseconds(60))

        let draftIdx = try XCTUnwrap(panel.presentedEntries.firstIndex {
            if case .draftRow = $0.kind { return true }
            return false
        })
        let draftCell = try XCTUnwrap(panel.taskTableView.view(atColumn: 0, row: draftIdx, makeIfNecessary: false) as? DraftRowCellView)
        let editor0 = try XCTUnwrap(draftCell.subviews.compactMap { $0 as? TaskEditorView }.first)
        XCTAssertEqual(editor0.frame.minX, TaskRowMetrics.textX(0), accuracy: 0.5)

        // Press Tab inside draft -> indents immediately to depth 1
        editor0.textView.doCommand(by: #selector(NSResponder.insertTab(_:)))
        XCTAssertEqual(panel.draftParentID, parent.id)
        XCTAssertEqual(editor0.frame.minX, TaskRowMetrics.textX(1), accuracy: 0.5, "Draft row must visually indent on Tab while protected")

        // Press Shift+Tab inside draft -> outdents immediately back to depth 0
        editor0.textView.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
        XCTAssertNil(panel.draftParentID)
        XCTAssertEqual(editor0.frame.minX, TaskRowMetrics.textX(0), accuracy: 0.5, "Draft row must visually outdent on Shift+Tab while protected")
    }

    func testShiftTabWhileEditingTaskPreservesTitleOutdentsAndKeepsEditing() async throws {
        let (model, store, _) = try makeModel()
        let parent = try store.addTask(title: "Parent", category: DotistGroup.inboxID)
        let child = try store.addTask(title: "Child", category: DotistGroup.inboxID, parentId: parent.id)
        _ = try store.addTask(title: "Second Child", category: DotistGroup.inboxID, parentId: parent.id)
        model.refresh()
        try await Task.sleep(for: .milliseconds(80))

        let (panel, window) = try makePanel(model)
        defer { window.close() }
        panel.reloadListEntries()
        panel.beginEditing(child)
        try await Task.sleep(for: .milliseconds(60))

        panel.editedTitle = "Child Renamed"
        panel.indentEditingTask(child.id, reverse: true)
        for _ in 0..<100 {
            if !model.busy && model.tasks.first(where: { $0.id == child.id })?.parentId == nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(60))

        let updated = try XCTUnwrap(model.tasks.first(where: { $0.id == child.id }))
        XCTAssertEqual(updated.title, "Child Renamed", "Shift+Tab while editing must preserve modified title atomically")
        XCTAssertNil(updated.parentId, "Shift+Tab while editing must outdent child to root")
        XCTAssertEqual(panel.editingTaskID, child.id, "Shift+Tab while editing must keep inline editing active without stale blur teardown")
    }

    func testDotistTabBarConcentricPillGeometry() {
        let bar = DotistTabBarView()
        bar.style = .glassSlider
        bar.options = [("calendar", "日历"), ("board", "看板"), ("gantt", "甘特")]
        bar.selection = "calendar"
        let size = bar.intrinsicContentSize
        bar.frame = CGRect(origin: .zero, size: size)
        bar.layoutSubtreeIfNeeded()
        XCTAssertEqual(size.height, 34, accuracy: 0.1)
        let firstButton = bar.subviews.compactMap { $0 as? NSButton }.first
        XCTAssertEqual(firstButton?.frame.minY ?? -1, 3, accuracy: 0.1, "Uniform 3pt concentric inset")
        XCTAssertEqual(firstButton?.frame.height ?? -1, 28, accuracy: 0.1, "Inner pill height 28 -> R=14 == 17-3")
    }

    func testPolishFixesComposerNoNestingCompactRepeatMetadataAndStableViewsLayout() async throws {
        let (model, store, _) = try makeModel()
        let cal = Calendar.current
        let yesterdayISO = cal.date(byAdding: .day, value: -1, to: Date())!.dotistDay
        let t1 = try store.addTask(title: "Work repeat", category: "work", dueDate: yesterdayISO)
        _ = try store.setSchedule(t1.id, dueDate: yesterdayISO, reminderAt: nil, repeatRule: TaskRecurrence(frequency: .daily))
        let t2 = try store.addTask(title: "Life task", category: "life")
        model.refresh()
        try await Task.sleep(for: .milliseconds(80))

        let (panel, window) = try makePanel(model)
        defer { window.close() }
        panel.reloadAll()
        panel.layoutSubtreeIfNeeded()

        // 1. Composer buttons inside the composer glass pill must not render a nested glass capsule.
        XCTAssertEqual(panel.composerGroupButton.feedbackStyle, .none)
        XCTAssertEqual(panel.composerDueButton.feedbackStyle, .none)

        func allSubviews(_ root: NSView) -> [NSView] {
            var result: [NSView] = [root]
            for child in root.subviews {
                result.append(contentsOf: allSubviews(child))
            }
            return result
        }

        // 2. Repeating task with visible due date shows compact due date paired with repeat icon (no "每天 · 昨天" duplication).
        let workCell = try XCTUnwrap(
            allSubviews(panel.taskTableView)
                .compactMap { $0 as? TaskRowCellView }
                .first { $0.accessibilityIdentifier() == "task-row:\(t1.id)" }
        )
        let dueBtn = try XCTUnwrap(
            allSubviews(workCell)
                .compactMap { $0 as? DotistPlainButton }
                .first { $0.accessibilityIdentifier() == "task-due:\(t1.id)" }
        )
        let dueText = try XCTUnwrap(allSubviews(dueBtn).compactMap { $0 as? OpticalTextView }.first)
        XCTAssertEqual(dueText.title, model.dueLabel(yesterdayISO))
        XCTAssertFalse(dueText.title.contains("·"))

        // 3. Switching group clears previous row keyboard focus so idle rows never display hover action buttons.
        panel.focusTaskRow(t1.id)
        panel.state.groupID = "life"
        try await Task.sleep(for: .milliseconds(100))
        panel.layoutSubtreeIfNeeded()
        XCTAssertFalse(window.firstResponder is TaskRowCellView, "Switching group must clear prior row focus")
        _ = t2

        // 4. ToolbarIconButton clears stuck hover state when marked non-interactable.
        let toolBtn = ToolbarIconButton(item: .pin, symbol: "pin", label: "Pin")
        toolBtn.setInteractionStateForTesting(hovered: true, pressed: false)
        XCTAssertEqual(toolBtn.currentInteractionState, .hover)
        toolBtn.isInteractable = false
        XCTAssertEqual(toolBtn.currentInteractionState, .rest)

        // 5. ViewsWindow documentView height stays identical across repeated layout passes (no 52pt jump).
        let views = ViewsWindowView(model: model)
        views.frame = CGRect(x: 0, y: 0, width: 980, height: 680)
        views.selectViewMode("board")
        views.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(views.subviews.compactMap { $0 as? NSScrollView }.first)
        let initialDocHeight = try XCTUnwrap(scroll.documentView).frame.height
        views.needsLayout = true
        views.layoutSubtreeIfNeeded()
        XCTAssertEqual(try XCTUnwrap(scroll.documentView).frame.height, initialDocHeight, accuracy: 0.5)

        // 6. Filter strip, composer glass, and toolbar hover tint track the active panel theme color.
        panel.state.groupID = "life"
        panel.reloadAll()
        let lifeColor = model.themeColor(forGroup: "life")
        XCTAssertEqual(panel.filterStripGlass.groupColor, lifeColor)
        XCTAssertEqual(panel.composerFocusGlass.groupColor, lifeColor)
        let pinBtn = try XCTUnwrap(panel.toolbarItemViews[.pin] as? ToolbarIconButton)
        XCTAssertEqual(pinBtn.glassTintColor, lifeColor)

        // 7. Due dates 2-6 days ahead format as actual calendar dates (no weekday abbreviations).
        let threeDaysOut = cal.date(byAdding: .day, value: 3, to: Date())!.dotistDay
        let dueThree = model.dueLabel(threeDaysOut)
        XCTAssertFalse(dueThree.hasPrefix("周"), "Due date must display calendar date rather than weekday: \(dueThree)")
        XCTAssertTrue(dueThree.contains(where: \.isNumber), "Due date should include numeric day: \(dueThree)")

        // 8. Toolbar hover reveal uses responsive, calibrated dwell delays (body gently slower than header).
        XCTAssertGreaterThanOrEqual(MainPanelView.headerToolbarHoverDelay, 0.05)
        XCTAssertLessThanOrEqual(MainPanelView.headerToolbarHoverDelay, 0.12)
        XCTAssertGreaterThan(MainPanelView.bodyToolbarHoverDelay, MainPanelView.headerToolbarHoverDelay)
        XCTAssertLessThanOrEqual(MainPanelView.bodyToolbarHoverDelay, 0.20)
    }

    func testRecessedComposerWellMCPClientsFilterModesNotificationTestAndKeyboardDelete() async throws {
        let (model, store, dir) = try makeModel()
        let first = try store.addTask(title: "Delete me via Backspace", category: "work")
        let second = try store.addTask(title: "Remain after delete", category: "work")
        model.refresh()
        try await Task.sleep(for: .milliseconds(80))

        let (panel, window) = try makePanel(model)
        defer { window.close() }
        panel.layoutSubtreeIfNeeded()

        // 1. Composer uses Option A physical recessed well + concentric 10pt corner radius + zero group chevron
        XCTAssertTrue(panel.composerFocusGlass.recessedWell)
        XCTAssertTrue(panel.composerFocusGlass.debugUsesRecessedWell)
        XCTAssertEqual(panel.composerFocusGlass.cornerRadius, 10, accuracy: 0.01)
        XCTAssertEqual(panel.composerFocusGlass.frame.minX, 10, accuracy: 0.01)
        XCTAssertEqual(panel.bounds.maxY - panel.composerAreaView.frame.minY - panel.composerFocusGlass.frame.maxY, 10, accuracy: 0.01)
        XCTAssertEqual(panel.composerGroupButton.subviews.count, 1, "Composer group button must not render a chevron")

        // 2. Filter strip mode (`auto` -> `always` -> `manual`) controls DateFilterPresentation live
        XCTAssertFalse(panel.filterPresentation.isOpen)
        var modePatch = DotistSettingsPatch()
        modePatch.filterStripMode = "always"
        let savedAlways = await withCheckedContinuation { cont in
            model.updateSettings(modePatch) { cont.resume(returning: $0) }
        }
        XCTAssertTrue(savedAlways)
        panel.reloadAll()
        XCTAssertEqual(panel.filterPresentation.mode, .always)
        XCTAssertTrue(panel.filterPresentation.isOpen)
        XCTAssertFalse(panel.handleEscapeKey(), "Always-visible filter strip must not dismiss on Escape")

        modePatch.filterStripMode = "manual"
        let savedManual = await withCheckedContinuation { cont in
            model.updateSettings(modePatch) { cont.resume(returning: $0) }
        }
        XCTAssertTrue(savedManual)
        panel.reloadAll()
        XCTAssertEqual(panel.filterPresentation.mode, .manual)
        XCTAssertFalse(panel.filterPresentation.isOpen)
        panel.filterPresentation.toggle()
        XCTAssertTrue(panel.filterPresentation.isOpen)
        panel.filterPresentation.contentClicked()
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertTrue(panel.filterPresentation.isOpen, "Manual filter strip stays open on content click until toggled or Esc")
        XCTAssertTrue(panel.handleEscapeKey())
        XCTAssertFalse(panel.filterPresentation.isOpen)

        // 3. `focusComposerForNewTask` (`⌘N`) focuses bottom composerField, and `⌫` (`keyCode == 51`) deletes selected row with Undo
        panel.focusComposerForNewTask()
        await flushMainQueue()
        XCTAssertTrue(panel.composerFocused)
        window.makeFirstResponder(nil)
        await flushMainQueue()

        panel.reloadListEntries()
        let firstRow = try XCTUnwrap(panel.rowFrames.first { $0.task.id == first.id })
        let backspaceEvent = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "\u{7F}",
            charactersIgnoringModifiers: "\u{7F}",
            isARepeat: false,
            keyCode: 51
        ))
        XCTAssertTrue(panel.handleRowKeyDown(backspaceEvent, row: firstRow))
        try await waitUntil(timeout: 2) { model.tasks.first(where: { $0.id == first.id }) == nil }
        XCTAssertNotNil(model.tasks.first(where: { $0.id == second.id }))
        model.restore()
        try await waitUntil(timeout: 2) { model.tasks.first(where: { $0.id == first.id }) != nil }

        // 4. MCP settings offers PopAgent, Antigravity, Codex (no Claude Code) and merges mcp_config.json safely
        let tempAntigravityConfig = dir.appendingPathComponent("antigravity_mcp_config.json")
        try Data(#"{"mcpServers":{"existing":{"command":"/usr/bin/true","args":[]}}}"#.utf8).write(to: tempAntigravityConfig)
        let mcpView = MCPSettingsView(
            model: model,
            service: model.mcp,
            selectedClient: "antigravity",
            antigravityConfigURLOverride: tempAntigravityConfig
        )
        _ = mcpView.layoutToWidth(560)
        func findSeg(in v: NSView) -> NSSegmentedControl? {
            if let s = v as? NSSegmentedControl { return s }
            return v.subviews.lazy.compactMap(findSeg).first
        }
        let seg = try XCTUnwrap(findSeg(in: mcpView))
        XCTAssertEqual(seg.segmentCount, 3)
        let labels = (0..<seg.segmentCount).compactMap { seg.label(forSegment: $0) }
        XCTAssertEqual(labels, ["PopAgent", "Antigravity", "Codex"])
        XCTAssertFalse(labels.contains("Claude Code"))

        XCTAssertTrue(mcpView.installIntoAntigravityConfig())
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempAntigravityConfig.appendingPathExtension("bak").path))
        let merged = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: tempAntigravityConfig)) as? [String: Any])
        let servers = try XCTUnwrap(merged["mcpServers"] as? [String: Any])
        XCTAssertNotNil(servers["existing"], "Existing MCP servers must be preserved")
        let dotistServer = try XCTUnwrap(servers["dotist"] as? [String: Any])
        XCTAssertEqual(dotistServer["args"] as? [String], ["--mcp"])

        // 5. Test notification requests auth when notDetermined and uses 1-second relative trigger
        let fakeScheduler = FakeNotificationScheduler()
        fakeScheduler.authStatus = .notDetermined
        fakeScheduler.requestAuthResult = .authorized
        let coordinator = NotificationCoordinator(scheduler: fakeScheduler)
        coordinator.triggerTestReminder(task: second, sound: true, localize: { $0 })
        try await waitUntil(timeout: 2) { !fakeScheduler.addedPayloads.isEmpty }
        XCTAssertEqual(fakeScheduler.requestedAuthCount, 1)
        let testPayload = try XCTUnwrap(fakeScheduler.addedPayloads.first)
        XCTAssertEqual(testPayload.fireAfterSeconds, 1.0)
        XCTAssertEqual(testPayload.userInfo["dotist_test"], "1")

        // 6. Bubble 1C monoline gallery never truncates CJK titles ("薪资考核体系") below the 440pt strip cap
        let cjkTask = try store.addTask(title: "薪资考核体系", category: "work", dueDate: "2026-12-21")
        model.refresh()
        try await Task.sleep(for: .milliseconds(60))
        model.setFocusedTask(cjkTask.id)
        let bubblePanel = DotistPanel(contentRect: NSRect(x: 900, y: 200, width: 364, height: 620),
                                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        bubblePanel.isReleasedWhenClosed = false
        let env = PanelMotionTestEnvironment(area: NSRect(x: 0, y: 0, width: 1440, height: 900))
        let bubbleMotion = PanelMotion(model: model, panel: bubblePanel, size: bubblePanel.frame.size, title: { model.bubbleTitle }, environment: env.environment)
        defer { bubbleMotion.stop(); bubblePanel.close() }
        bubbleMotion.toggleBubble(in: env.area, animated: false)
        for onRight in [true, false] {
            bubbleMotion.bubbleOnRight = onRight
            bubbleMotion.setHover(true, in: env.area)
            bubbleMotion.finishHover(true)
            let bv = FloatingBubbleView(model: model, motion: bubbleMotion, details: BubbleContent(model: model), groupName: nil, contextMenu: { _, _ in })
            bv.frame = NSRect(origin: .zero, size: bubblePanel.frame.size)
            bv.reveal = 1.0
            bv.updateLayout()
            XCTAssertFalse(bv.detailTextView.isTruncatingFirstLine, "CJK title must never truncate below 440pt cap (onRight=\(onRight))")
            XCTAssertFalse(bv.sideMetaTextView.isTruncatingFirstLine, "Inline metadata must never truncate (onRight=\(onRight))")
            bubbleMotion.setHover(false, in: env.area)
            bubbleMotion.finishHover(false)
        }
    }
}
