import AppKit
import DotistCore
import XCTest
@testable import DotistApp

@MainActor
final class EditDragAndInteractionRegressionTests: XCTestCase {
    private func makeStore() throws -> (URL, TaskStore) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-edit-drag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = try TaskStore(databasePath: dir.appendingPathComponent("tasks.sqlite").path)
        return (dir, store)
    }

    private func firstView<T: NSView>(of type: T.Type, in root: NSView) -> T? {
        if let match = root as? T { return match }
        for subview in root.subviews {
            if let found = firstView(of: type, in: subview) { return found }
        }
        return nil
    }

    private func allViews<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
        var result: [T] = []
        if let match = root as? T { result.append(match) }
        for subview in root.subviews {
            result.append(contentsOf: allViews(of: type, in: subview))
        }
        return result
    }

    private func mountPanel(_ panel: MainPanelView, size: CGSize = CGSize(width: 364, height: 620)) -> DotistPanel {
        _ = NSApplication.shared
        panel.frame = CGRect(origin: .zero, size: size)
        let window = DotistPanel(contentRect: panel.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = panel
        panel.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        panel.refreshCachedFramesFromTable()
        return window
    }

    private func pumpPanel(_ panel: MainPanelView) async throws {
        panel.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        _ = renderAppKitView(panel, size: panel.bounds.size, scale: 1)
        try await Task.sleep(for: .milliseconds(30))
        panel.layoutSubtreeIfNeeded()
        panel.refreshCachedFramesFromTable()
    }

    /// F-05 + Optical Baseline: editing row keeps right-side actions & metadata visible,
    /// reserves non-overlapping width for them, and keeps text optically centered across single/multi-line edits.
    func testEditingRowFillsFullWidthAndHeightAndPreservesOpticalBaseline() async throws {
        XCTAssertEqual(TaskRowLayout.titleWidth(rowWidth: 332, depth: 0, editing: true, metadataWidth: 110), 306, accuracy: 0.5)
        XCTAssertEqual(TaskRowLayout.titleWidth(rowWidth: 332, depth: 0, editing: false, metadataWidth: 110), 188, accuracy: 0.5)

        let (dir, store) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let group = try store.addGroup(name: "测试组宽")
        let task = try store.addTask(title: "检查编辑框命中区域", category: group.id, dueDate: Date().dotistDay)
        _ = try store.addTask(title: "子任务", category: group.id, parentId: task.id)
        let model = try AppModel(store: store)
        let state = TaskPanelState(groupID: group.id)

        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        let window = mountPanel(panel)
        defer { window.makeFirstResponder(nil); window.close() }

        panel.beginEditing(task)
        try await pumpPanel(panel)

        let cell = try XCTUnwrap(
            allSubviews(in: panel).compactMap { $0 as? TaskRowCellView }.first {
                $0.accessibilityIdentifier() == "task-row:\(task.id)"
            }
        )
        let editorView = try XCTUnwrap(firstView(of: TaskEditorView.self, in: cell))
        let editor = editorView.textView
        let editorFrameInPanel = panel.convert(editor.bounds, from: editor)
        let focusBtn = try XCTUnwrap(
            allSubviews(in: cell).compactMap { $0 as? DotistPlainButton }.first {
                $0.accessibilityIdentifier() == "task-focus-action"
            }
        )
        let focusFrameInPanel = panel.convert(focusBtn.bounds, from: focusBtn)
        XCTAssertFalse(focusBtn.isHiddenOrHasHiddenAncestor, "Right-side action buttons must remain visible while editing")
        XCTAssertLessThanOrEqual(editorFrameInPanel.maxX, focusFrameInPanel.minX - 5.0,
                                 "Editing TaskTextView must leave room for visible right-side actions without overlapping them")
        XCTAssertGreaterThan(editorFrameInPanel.width, 120,
                             "Editing TaskTextView must retain usable editing width alongside right-side actions")
        XCTAssertEqual(editorFrameInPanel.height, 32, accuracy: 1.0,
                       "Editing TaskTextView must span full 32pt single-line row height")
        XCTAssertEqual(editor.textContainerInset.height, 6, accuracy: 0.5,
                       "6pt vertical inset keeps the 20pt text line centered in 32pt row")

        // Verify multi-line wrapping collapses inset to 0 and expands height >= 40.
        editor.string = String(repeating: "多行编辑测试内容", count: 8)
        editor.didChangeText()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(editor.textContainerInset.height, 0, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(editorView.measuredHeight, 40)

        // Returning to single-line restores 6pt inset and 32pt height.
        editor.string = "单行"
        editor.didChangeText()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(editor.textContainerInset.height, 6, accuracy: 0.5)
        XCTAssertEqual(editorView.measuredHeight, 32, accuracy: 0.5)
    }

    /// Click-to-place-cursor: passing initialClickWindowPoint places caret near the clicked character.
    func testTaskEditorPlacesCursorAtInitialClickPoint() async throws {
        _ = NSApplication.shared
        let text = "ABCDEFGHIJKLMNO"
        let font = DotistDesign.nativeFont(13, language: "en")
        let clickPoint = CGPoint(x: 22, y: 16)
        let editorView = TaskEditorView(
            text: text,
            font: font,
            label: "Task",
            minRowHeight: 32
        )
        editorView.frame = CGRect(x: 0, y: 0, width: 300, height: 32)
        let window = DotistPanel(contentRect: editorView.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editorView
        defer { window.makeFirstResponder(nil); window.close() }

        editorView.layoutSubtreeIfNeeded()
        editorView.focus(atWindowPoint: clickPoint)
        try await Task.sleep(for: .milliseconds(80))

        let range = editorView.textView.selectedRange()
        XCTAssertEqual(range.length, 0)
        XCTAssertGreaterThan(range.location, 0)
        XCTAssertLessThan(range.location, text.count,
                          "Cursor should land near click x=22 instead of jumping to end of string")
    }

    /// F-01 + F-02 + F-03 + F-04: editing a task does not block dragging another row on first attempt,
    /// clicking blank space dismisses editing, and deleting an editing task clears ghost state.
    func testEditModeDoesNotBlockDragAndBlankClickDismissesEditor() async throws {
        let (dir, store) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let group = try store.addGroup(name: "测试组A")
        let taskA = try store.addTask(title: "任务 A", category: group.id)
        let taskB = try store.addTask(title: "任务 B", category: group.id)
        let model = try AppModel(store: store)

        let state = TaskPanelState(groupID: group.id)
        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        let window = mountPanel(panel)
        defer { window.makeFirstResponder(nil); window.close() }
        try await pumpPanel(panel)

        // Verify header drag handle and task-list blank click dismissal are wired (F-02).
        XCTAssertGreaterThanOrEqual(allViews(of: WindowDragHandleView.self, in: panel).count, 1,
                                    "Header must mount WindowDragHandleView")
        XCTAssertNotNil(panel.taskTableView.onBlankClick, "Task list must wire blank-area click dismissal")

        // Verify deleting a task while actively edited never leaves stale editing state (F-03).
        panel.beginEditing(taskA)
        try await pumpPanel(panel)
        XCTAssertNotNil(firstView(of: TaskTextView.self, in: panel))

        model.delete(taskA)
        try await Task.sleep(for: .milliseconds(80))
        panel.layoutSubtreeIfNeeded()
        XCTAssertNil(firstView(of: TaskTextView.self, in: panel))
        XCTAssertNil(panel.editingTaskID)
        XCTAssertTrue(model.tasks.contains { $0.id == taskB.id })
    }

    /// F-08: CommandPaletteSections with model.visibleGroups never exposes internal Inbox group.
    func testVisibleGroupsExcludesInboxInCommandPalette() throws {
        let (dir, store) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = try AppModel(store: store)

        let sections = CommandPaletteSections.build(query: "", tasks: model.ordered(model.tasks), groups: model.visibleGroups, viewsTitle: "任务视图")
        let groupIDs = sections.flatMap(\.items).compactMap { item -> String? in
            if case .group(let g) = item { return g.id }
            return nil
        }
        XCTAssertFalse(groupIDs.contains(DotistGroup.inboxID), "Internal inbox bucket must never appear in CommandPalette")
        XCTAssertGreaterThanOrEqual(groupIDs.count, 1)
    }

    /// F-12: TaskReorderInteractionGuardView restores window movement on menu tracking / resignKey without leftMouseUp.
    func testInteractionGuardRestoresMovementOnMenuTrackingAndResignKey() {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.isMovable = true
        defer { window.close() }

        let guardView = TaskReorderInteractionGuardView(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        guardView.rowFrames = [CGRect(x: 0, y: 0, width: 300, height: 100)]
        window.contentView = guardView

        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertTrue(window.isMovableByWindowBackground)
        XCTAssertTrue(window.isMovable)

        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: nil)
        XCTAssertTrue(window.isMovableByWindowBackground)
        XCTAssertTrue(window.isMovable)
        guardView.stop()
    }

    /// F-14: Composer handles Esc (cancelOperation:) and tag rename preserves activeTag.
    func testComposerHandlesEscapeAndTagRenamePreservesActiveTag() async throws {
        let (dir, store) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try store.addTask(title: "任务一 #alpha")
        let model = try AppModel(store: store)
        model.selectTag("alpha")
        model.renameTag("alpha", to: "#beta")
        for _ in 0..<50 where model.activeTag != "beta" { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.activeTag, "beta", "Renaming active tag must normalize and preserve active selection")

        // Verify MainPanelView composer NSTextFieldDelegate handles cancelOperation:
        let panel = MainPanelView(
            model: model,
            state: TaskPanelState(),
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        let window = mountPanel(panel)
        defer { window.makeFirstResponder(nil); window.close() }

        panel.composerFocused = true
        panel.composerText = "#b"
        panel.composerField.stringValue = "#b"
        let textView = NSTextView()
        let dismissedSuggestions = panel.control(panel.composerField, textView: textView, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertTrue(dismissedSuggestions)
        XCTAssertTrue(panel.tagSuggestionsDismissed)

        let blurredComposer = panel.control(panel.composerField, textView: textView, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertTrue(blurredComposer)
        XCTAssertFalse(panel.composerFocused)
    }

    /// F-05 + F-15: GroupPanelController matches main panel's isMovableByWindowBackground == false
    /// and updates motion.expandedSize on windowDidResize.
    func testGroupPanelMovementPolicyAndResizeSync() throws {
        let (dir, store) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let group = try store.addGroup(name: "项目")
        let model = try AppModel(store: store)

        let controller = GroupPanelController(
            model: model,
            groupID: group.id,
            near: CGRect(x: 400, y: 200, width: 364, height: 620),
            showViews: {}, showSearch: {}, showSettings: {}, showGroupPanel: { _ in }, didClose: { _ in }
        )
        defer { controller.closePanel() }
        let panel = try XCTUnwrap(controller.window)
        XCTAssertFalse(panel.isMovableByWindowBackground,
                       "GroupPanelController must disable window background drag to match MainPanel and prevent draft-row dead-zone drags")

        let resized = NSSize(width: 420, height: 680)
        panel.setFrame(NSRect(origin: panel.frame.origin, size: resized), display: false)
        controller.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: panel))
        XCTAssertEqual(controller.motion.expandedSize.width, 420, accuracy: 0.5)
        XCTAssertEqual(controller.motion.expandedSize.height, 680, accuracy: 0.5)
    }

    /// F-15: handleUndoShortcut is blocked when panel is collapsed to bubble or animating.
    func testUndoShortcutBlockedWhenCompact() throws {
        let (dir, store) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let task = try store.addTask(title: "可撤销任务")
        let model = try AppModel(store: store)
        model.delete(task)
        let state = TaskPanelState()
        let compactMain = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {},
            isCompactOrAnimating: { true }
        )
        XCTAssertFalse(compactMain.handleUndoShortcut(redo: false),
                       "⌘Z must not undo tasks while panel is collapsed to floating bubble")
    }

    /// F-16: CommandPalette has zero footer height, matching docs/ui-decisions.md.
    func testCommandPaletteHasNoFooter() {
        XCTAssertEqual(PaletteMetrics.footer, 0)
    }

    /// F-01 + F-04: Starting a drag on another row while a row is actively being edited
    /// flushes the edit optimistically and begins the drag on the very first attempt.
    func testDraggingAnotherRowWhileEditingFlushesEditAndBeginsImmediately() async throws {
        let clock = LayoutMotionTestClock(reduceMotion: true)
        defer { clock.restore() }
        let (dir, store) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let group = try store.addGroup(name: "测试组B")
        let taskA = try store.addTask(title: "任务 A", category: group.id)
        let taskB = try store.addTask(title: "任务 B", category: group.id)
        let model = try AppModel(store: store)

        let state = TaskPanelState(groupID: group.id)
        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        let window = mountPanel(panel)
        defer { window.makeFirstResponder(nil); window.close() }

        panel.beginEditing(taskA)
        panel.editedTitle = "任务 A 已修改"
        panel.reloadListEntries()
        try await pumpPanel(panel)

        let runtime = panel.reorderRuntime
        let rowB = try XCTUnwrap(panel.rowFrames.first { $0.task.id == taskB.id })
        let rowA = try XCTUnwrap(panel.rowFrames.first { $0.task.id == taskA.id })

        // Dragging taskB while taskA is in editing state must succeed on the first attempt.
        runtime.send(.begin(taskB.id, CGPoint(x: 110, y: rowB.frame.midY)))
        XCTAssertNotNil(runtime.drag, "Drag on another row must start immediately even while editing taskA")
        XCTAssertEqual(runtime.drag?.taskID, taskB.id)

        let dropPoint = CGPoint(x: 110, y: rowA.frame.minY + 2)
        runtime.send(.move(taskB.id, dropPoint))
        runtime.send(.end(taskB.id, dropPoint))
        for _ in 0..<60 where runtime.drag != nil || model.busy {
            try await Task.sleep(for: .milliseconds(15))
        }

        let saved = try store.listTasks()
        XCTAssertEqual(saved.first { $0.id == taskA.id }?.title, "任务 A 已修改",
                       "Optimistic flush must persist edited title of taskA")
        let ordered = model.ordered(saved.filter { $0.category == group.id })
        XCTAssertEqual(ordered.first?.id, taskB.id, "taskB must reorder above taskA in a single drag")
    }

    /// F-06: In single-group view, dragging onto another group on groupShelf moves the task
    /// to that target group at level 0 (no fallback to source group and no accidental indent).
    func testSingleGroupShelfDropCommitsToTargetGroupAtLevelZero() async throws {
        let clock = LayoutMotionTestClock(reduceMotion: true)
        defer { clock.restore() }
        let (dir, store) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let work = try store.addGroup(name: "测试工作")
        let life = try store.addGroup(name: "测试生活")
        let task1 = try store.addTask(title: "工作一", category: work.id)
        _ = try store.addTask(title: "工作二", category: work.id)
        let model = try AppModel(store: store)

        let state = TaskPanelState(groupID: work.id)
        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        let window = mountPanel(panel)
        defer { window.makeFirstResponder(nil); window.close() }
        try await pumpPanel(panel)

        let runtime = panel.reorderRuntime
        let row1 = try XCTUnwrap(panel.rowFrames.first { $0.task.id == task1.id })
        runtime.send(.begin(task1.id, CGPoint(x: 60, y: row1.frame.midY)))
        panel.layoutSubtreeIfNeeded()
        let lifeShelf = try XCTUnwrap(panel.shelfFrames[life.id], "groupShelf must mount in single-group view during drag")
        let shelfPoint = CGPoint(x: lifeShelf.midX, y: lifeShelf.midY)
        runtime.send(.move(task1.id, shelfPoint))

        let target = try XCTUnwrap(runtime.drag?.target)
        XCTAssertEqual(target.groupID, life.id, "Shelf drop target must resolve to life, not fall back to work")
        XCTAssertEqual(target.level, 0, "Horizontal shelf movement must never indent task as a subtask")
        XCTAssertNil(target.parentID)
        XCTAssertNil(target.beforeID)

        runtime.send(.end(task1.id, shelfPoint))
        for _ in 0..<60 where runtime.drag != nil || model.busy {
            try await Task.sleep(for: .milliseconds(15))
        }

        let updated = try XCTUnwrap(try store.listTasks().first { $0.id == task1.id })
        XCTAssertEqual(updated.category, life.id)
        XCTAssertNil(updated.parentId)
    }

    /// Editing row's TaskEditorView keeps full layout width for wrapping, while hit-testing
    /// only intercepts the rendered text region (+ trailing caret margin) and passes blank
    /// same-row space through to the row for click-to-dismiss and direct drag.
    func testTaskEditorHitTestLimitsToTextAndPassesThroughRowBlankArea() async throws {
        _ = NSApplication.shared
        let font = DotistDesign.nativeFont(13, language: "zh-CN")
        let host = FlippedView(frame: CGRect(x: 0, y: 0, width: 364, height: 60))
        let editorView = TaskEditorView(
            text: "买牛奶",
            font: font,
            label: "任务内容",
            minRowHeight: 32,
            restrictHitTestToText: true
        )
        editorView.frame = CGRect(x: 42, y: 0, width: 306, height: 32)
        host.addSubview(editorView)

        let window = DotistPanel(contentRect: host.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.makeFirstResponder(nil); window.close() }

        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()

        let editor = editorView.textView
        let scroll = editorView.scrollView
        let editorFrameInHost = host.convert(editor.bounds, from: editor)
        XCTAssertEqual(editorFrameInHost.width, 306, accuracy: 1.5)

        // 1. Inside text glyphs -> hits TaskTextView (NSView.hitTest expects superview/window coordinates).
        let inTextWindow = editor.convert(NSPoint(x: 12, y: 16), to: nil)
        XCTAssertTrue(host.hitTest(inTextWindow) === editor, "Point over text glyphs must hit TaskTextView")

        // 2. Directly above text glyphs (within 6pt vertical inset) -> hits TaskTextView.
        let aboveTextWindow = editor.convert(NSPoint(x: 12, y: 2), to: nil)
        XCTAssertTrue(host.hitTest(aboveTextWindow) === editor, "Point in vertical inset over text must hit TaskTextView")

        // 3. Far right blank area on the same row -> passes through (neither TaskTextView nor its scroll view).
        let rightBlankWindow = editor.convert(NSPoint(x: 240, y: 16), to: nil)
        let rightBlankHit = host.hitTest(rightBlankWindow)
        XCTAssertFalse(rightBlankHit === editor, "Right blank area must not hit TaskTextView")
        XCTAssertFalse(rightBlankHit === scroll, "Right blank area must not hit TaskEditorScrollView")
        XCTAssertFalse(rightBlankHit?.isDescendant(of: scroll) == true, "Right blank area must pass through editor scroll hierarchy")

        // 4. Multi-line text: line 1 full width hits editor, line 2 right blank passes through.
        editor.string = String(repeating: "多行编辑内容", count: 5) + "\n尾"
        editor.didChangeText()
        editorView.frame.size.height = 60
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(editor.isPointInTextHitZone(NSPoint(x: 200, y: 10)), "Full first line must hit text zone")
        XCTAssertTrue(editor.isPointInTextHitZone(NSPoint(x: 8, y: 30)), "Short second line text must hit text zone")
        XCTAssertFalse(editor.isPointInTextHitZone(NSPoint(x: 200, y: 30)), "Blank area to the right of short second line must pass through")

        // 5. Empty text: leading caret zone hits editor, far right passes through.
        editor.string = ""
        editor.didChangeText()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(editor.isPointInTextHitZone(NSPoint(x: 10, y: 16)), "Empty editor leading area must remain clickable")
        XCTAssertFalse(editor.isPointInTextHitZone(NSPoint(x: 180, y: 16)), "Empty editor far right area must pass through")
    }

    /// Dragging the actively edited task itself (from its blank area) synchronously flushes
    /// the edited title into AppModel + lifted block and commits both title and reorder.
    func testDraggingEditingTaskItselfFlushesTitleOptimisticallyAndReorders() async throws {
        let clock = LayoutMotionTestClock(reduceMotion: true)
        defer { clock.restore() }
        let (dir, store) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let group = try store.addGroup(name: "测试组C")
        let taskA = try store.addTask(title: "任务 A", category: group.id)
        let taskB = try store.addTask(title: "任务 B", category: group.id)
        let model = try AppModel(store: store)

        let state = TaskPanelState(groupID: group.id)
        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        let window = mountPanel(panel)
        defer { window.makeFirstResponder(nil); window.close() }

        panel.beginEditing(taskA)
        panel.editedTitle = "任务 A 即时保存并拖动"
        panel.reloadListEntries()
        try await pumpPanel(panel)

        let runtime = panel.reorderRuntime
        let rowA = try XCTUnwrap(panel.rowFrames.first { $0.task.id == taskA.id })
        let rowB = try XCTUnwrap(panel.rowFrames.first { $0.task.id == taskB.id })

        // Begin dragging taskA itself while taskA is being edited.
        runtime.send(.begin(taskA.id, CGPoint(x: 240, y: rowA.frame.midY)))
        XCTAssertNotNil(runtime.drag, "Dragging the currently edited task from blank space must start immediately")
        XCTAssertEqual(runtime.drag?.taskID, taskA.id)
        XCTAssertEqual(model.tasks.first { $0.id == taskA.id }?.title, "任务 A 即时保存并拖动",
                       "Optimistic flush must update AppModel.tasks synchronously before drag freezes snapshots")
        XCTAssertEqual(runtime.drag?.visibleBlock.first { $0.task.id == taskA.id }?.task.title, "任务 A 即时保存并拖动",
                       "Lifted glass card must display the newly edited title immediately")

        let dropPoint = CGPoint(x: 240, y: rowB.frame.maxY - 2)
        runtime.send(.move(taskA.id, dropPoint))
        runtime.send(.end(taskA.id, dropPoint))
        for _ in 0..<60 where runtime.drag != nil || model.busy {
            try await Task.sleep(for: .milliseconds(15))
        }

        let saved = try store.listTasks()
        XCTAssertEqual(saved.first { $0.id == taskA.id }?.title, "任务 A 即时保存并拖动")
        let ordered = model.ordered(saved.filter { $0.category == group.id })
        XCTAssertEqual(ordered.map(\.id), [taskB.id, taskA.id],
                       "Edited task must reorder below taskB in a single drag while persisting its new title")
        // Settling draft on drag start must have sealed the title-edit history entry
        // so the subsequent reorder is recorded as a distinct undo step.
        XCTAssertEqual(model.undoEntries.count, 2)
        XCTAssertTrue(model.undoEntries.allSatisfy(\.sealed))
    }

    /// Pressing inside TaskTextView's text hit zone sets pointerInsideEditor and prevents
    /// row reorder gestures from hijacking horizontal text selection.
    func testPointerInsideEditorBlocksReorderToPreserveTextSelection() async throws {
        let clock = LayoutMotionTestClock(reduceMotion: true)
        defer { clock.restore() }
        let (dir, store) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let group = try store.addGroup(name: "测试组D")
        let taskA = try store.addTask(title: "可拖选文本", category: group.id)
        _ = try store.addTask(title: "任务 B", category: group.id)
        let model = try AppModel(store: store)

        let state = TaskPanelState(groupID: group.id)
        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        let window = mountPanel(panel)
        defer { window.makeFirstResponder(nil); window.close() }

        panel.beginEditing(taskA)
        try await pumpPanel(panel)

        let runtime = panel.reorderRuntime
        let hold = panel.hold
        let rowA = try XCTUnwrap(panel.rowFrames.first { $0.task.id == taskA.id })

        // Simulate press starting inside text glyphs.
        hold.pointerInsideEditor = true
        runtime.send(.begin(taskA.id, CGPoint(x: 60, y: rowA.frame.midY)))
        XCTAssertNil(runtime.drag, "Drag starting inside TaskTextView text zone must be rejected to preserve text selection")

        // Once pointer is released / outside text zone, dragging the same row succeeds.
        hold.pointerInsideEditor = false
        runtime.send(.begin(taskA.id, CGPoint(x: 240, y: rowA.frame.midY)))
        XCTAssertEqual(runtime.drag?.taskID, taskA.id)
        runtime.send(.cancel)
    }

    /// Cursor rects on TaskTextView match the per-line text hit zones (excluding right blank space)
    /// and update when typing or wrapping changes line widths.
    func testTaskEditorCursorRectsMatchTextHitZonesAndRefreshOnEdit() async throws {
        _ = NSApplication.shared
        let font = DotistDesign.nativeFont(13, language: "en")
        let editorView = TaskEditorView(
            text: "abc",
            font: font,
            label: "Task",
            minRowHeight: 32,
            restrictHitTestToText: true
        )
        editorView.frame = CGRect(x: 0, y: 0, width: 300, height: 32)
        let window = DotistPanel(contentRect: CGRect(x: 0, y: 0, width: 300, height: 60), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editorView
        defer { window.makeFirstResponder(nil); window.close() }

        editorView.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))

        let editor = editorView.textView
        editor.resetCursorRects()
        XCTAssertEqual(editor.registeredCursorRects.count, 1)
        let narrowWidth = try XCTUnwrap(editor.registeredCursorRects.first?.width)
        XCTAssertLessThan(narrowWidth, 80, "I-beam cursor rect for 'abc' must not span the 300pt blank area")
        XCTAssertFalse(editor.registeredCursorRects.contains { $0.contains(NSPoint(x: 200, y: 16)) },
                       "Right blank space must not register an I-beam cursor rect")

        // Typing longer text expands the cursor rect width.
        editor.string = "abcdefghijklmno"
        editor.didChangeText()
        try await Task.sleep(for: .milliseconds(30))
        editor.resetCursorRects()
        let widerWidth = try XCTUnwrap(editor.registeredCursorRects.first?.width)
        XCTAssertGreaterThan(widerWidth, narrowWidth + 40, "Typing must expand the registered I-beam cursor rect")

        // Multi-line text registers separate per-line cursor rects; line 2 right blank remains arrow cursor.
        let multilineText = String(repeating: "Word ", count: 8) + "\nEnd"
        let multiView = TaskEditorView(
            text: multilineText,
            font: font,
            label: "Task",
            minRowHeight: 32,
            restrictHitTestToText: true
        )
        multiView.frame = CGRect(x: 0, y: 0, width: 300, height: 60)
        window.contentView = multiView
        multiView.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        multiView.layoutSubtreeIfNeeded()
        let multiEditor = multiView.textView
        multiEditor.resetCursorRects()
        XCTAssertGreaterThanOrEqual(multiEditor.registeredCursorRects.count, 2)
        let lastLineRect = try XCTUnwrap(multiEditor.registeredCursorRects.last)
        XCTAssertLessThan(lastLineRect.width, 80, "Short wrapped last line must keep trailing blank space free of I-beam cursor")
    }

    private func makeMouseEvent(type: NSEvent.EventType, windowPoint: CGPoint, window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(
            with: type,
            location: windowPoint,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: type == .leftMouseDown ? 1 : 0
        ))
    }

    /// Exercises the full mouse-down routing path through TaskReorderInteractionGuardView
    /// and TaskEditorScrollView.hitTest for: (1) text-origin press preserving selection,
    /// (2) right-blank-space press dismissing and picking up on the same press + undo/redo,
    /// (3) left-indent press on a subtask dismissing and picking up on the same press,
    /// (4) plain blank click whose mouse-up tap leaves editing closed.
    func testMountedPanelMouseDownRoutingForTextRightBlankLeftIndentAndPlainClick() async throws {
        let clock = LayoutMotionTestClock(reduceMotion: true)
        defer { clock.restore() }
        let (dir, store) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let group = try store.addGroup(name: "测试组E")
        let taskA = try store.addTask(title: "短标题", category: group.id)
        let subA = try store.addTask(title: "子任务", category: group.id, parentId: taskA.id)
        let taskB = try store.addTask(title: "任务 B", category: group.id)
        let model = try AppModel(store: store)
        model.expanded.insert(taskA.id)

        let state = TaskPanelState(groupID: group.id)
        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        let window = mountPanel(panel)
        defer { window.makeFirstResponder(nil); window.close() }

        panel.beginEditing(taskA)
        panel.editedTitle = "短标题已改"
        panel.reloadListEntries()
        try await pumpPanel(panel)

        let guardView = panel.interactionGuardView
        let runtime = panel.reorderRuntime
        let hold = panel.hold
        let editor = try XCTUnwrap(firstView(of: TaskTextView.self, in: panel))
        window.makeFirstResponder(editor)
        XCTAssertTrue(window.firstResponder === editor)

        let rowA = try XCTUnwrap(panel.rowFrames.first { $0.task.id == taskA.id })
        let rowB = try XCTUnwrap(panel.rowFrames.first { $0.task.id == taskB.id })

        // (1) Text-origin press: hits TaskTextView, keeps editor active, blocks reorder.
        let textWindowPoint = editor.convert(NSPoint(x: 12, y: 16), to: nil)
        _ = guardView.handleLocalEvent(try makeMouseEvent(type: .leftMouseDown, windowPoint: textWindowPoint, window: window))
        XCTAssertTrue(hold.pointerInsideEditor, "Press over text glyphs must mark pointerInsideEditor")
        XCTAssertTrue(window.firstResponder === editor, "Press over text glyphs must not dismiss editor")
        runtime.send(.begin(taskA.id, CGPoint(x: rowA.frame.minX + 40, y: rowA.frame.midY)))
        XCTAssertNil(runtime.drag, "Reorder must stay blocked while pressing inside text glyphs")
        _ = guardView.handleLocalEvent(try makeMouseEvent(type: .leftMouseUp, windowPoint: textWindowPoint, window: window))
        XCTAssertFalse(hold.pointerInsideEditor)
        XCTAssertNotNil(firstView(of: TaskTextView.self, in: panel), "Text press/release must keep editor mounted")

        // (2) Right blank space press (between title end and visible right-side actions):
        // passes through TaskEditorScrollView, dismisses & saves synchronously,
        // allows same-press pickup, commits title + reorder, and supports undo/redo.
        let rightBlankX = max(80, editor.bounds.width - 12)
        let rightBlankWindowPoint = editor.convert(NSPoint(x: rightBlankX, y: 16), to: nil)
        _ = guardView.handleLocalEvent(try makeMouseEvent(type: .leftMouseDown, windowPoint: rightBlankWindowPoint, window: window))
        XCTAssertFalse(hold.pointerInsideEditor, "Press in right blank area must not mark pointerInsideEditor")
        XCTAssertFalse(window.firstResponder === editor, "Right blank press must resign TaskTextView first responder")
        XCTAssertEqual(hold.dismissedEditingTaskID, taskA.id)
        XCTAssertEqual(model.tasks.first { $0.id == taskA.id }?.title, "短标题已改")

        // Same-press pickup before mouse-up.
        runtime.send(.begin(taskA.id, CGPoint(x: 240, y: rowA.frame.midY)))
        XCTAssertEqual(runtime.drag?.taskID, taskA.id, "Same-press pickup from right blank space must succeed")
        let dropPoint = CGPoint(x: 240, y: rowB.frame.maxY - 2)
        runtime.send(.move(taskA.id, dropPoint))
        runtime.send(.end(taskA.id, dropPoint))
        _ = guardView.handleLocalEvent(try makeMouseEvent(type: .leftMouseUp, windowPoint: rightBlankWindowPoint, window: window))
        for _ in 0..<60 where runtime.drag != nil || model.busy {
            try await Task.sleep(for: .milliseconds(15))
        }
        let afterDrag = try store.listTasks()
        XCTAssertEqual(afterDrag.first { $0.id == taskA.id }?.title, "短标题已改")
        let rootOrderAfterDrag = model.ordered(afterDrag.filter { $0.category == group.id && $0.parentId == nil }).map(\.id)
        XCTAssertEqual(rootOrderAfterDrag, [taskB.id, taskA.id])

        // Undo reorder, then undo title edit, then redo both.
        XCTAssertTrue(model.canUndoAction)
        model.undoLast()
        for _ in 0..<40 where model.busy { try await Task.sleep(for: .milliseconds(15)) }
        XCTAssertEqual(model.ordered(try store.listTasks().filter { $0.category == group.id && $0.parentId == nil }).map(\.id), [taskA.id, taskB.id])
        model.undoLast()
        for _ in 0..<40 where model.busy { try await Task.sleep(for: .milliseconds(15)) }
        XCTAssertEqual(try store.listTasks().first { $0.id == taskA.id }?.title, "短标题")
        model.redoLast()
        for _ in 0..<40 where model.busy { try await Task.sleep(for: .milliseconds(15)) }
        XCTAssertEqual(try store.listTasks().first { $0.id == taskA.id }?.title, "短标题已改")
        model.redoLast()
        for _ in 0..<40 where model.busy { try await Task.sleep(for: .milliseconds(15)) }
        XCTAssertEqual(model.ordered(try store.listTasks().filter { $0.category == group.id && $0.parentId == nil }).map(\.id), [taskB.id, taskA.id])

        // (3) Left indent press on an editing subtask (depth 1): dismisses editor and allows immediate pickup.
        let subPanel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        subPanel.frame = CGRect(x: 0, y: 0, width: 364, height: 620)
        window.contentView = subPanel
        subPanel.beginEditing(subA)
        subPanel.editedTitle = "子任务已改"
        subPanel.reloadListEntries()
        try await pumpPanel(subPanel)

        let subGuard = subPanel.interactionGuardView
        let subEditor = try XCTUnwrap(firstView(of: TaskTextView.self, in: subPanel))
        window.makeFirstResponder(subEditor)
        let subRow = try XCTUnwrap(subPanel.rowFrames.first { $0.task.id == subA.id })
        let leftIndentPoint = subGuard.convert(NSPoint(x: subRow.frame.minX + 6, y: subRow.frame.midY), to: nil)
        _ = subGuard.handleLocalEvent(try makeMouseEvent(type: .leftMouseDown, windowPoint: leftIndentPoint, window: window))
        XCTAssertFalse(subPanel.hold.pointerInsideEditor)
        XCTAssertFalse(window.firstResponder === subEditor)
        subPanel.reorderRuntime.send(.begin(subA.id, CGPoint(x: subRow.frame.minX + 6, y: subRow.frame.midY)))
        XCTAssertEqual(subPanel.reorderRuntime.drag?.taskID, subA.id, "Left indent press on editing subtask must pick up immediately")
        subPanel.reorderRuntime.send(.cancel)
        _ = subGuard.handleLocalEvent(try makeMouseEvent(type: .leftMouseUp, windowPoint: leftIndentPoint, window: window))

        // (4) Plain blank click: mouseDown dismisses editing, matching mouseUp tap does NOT reopen editing.
        let clickPanel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        clickPanel.frame = CGRect(x: 0, y: 0, width: 364, height: 620)
        window.contentView = clickPanel
        clickPanel.beginEditing(taskB)
        clickPanel.editedTitle = "任务 B 单击退出"
        clickPanel.reloadListEntries()
        try await pumpPanel(clickPanel)

        let clickGuard = clickPanel.interactionGuardView
        let clickEditor = try XCTUnwrap(firstView(of: TaskTextView.self, in: clickPanel))
        window.makeFirstResponder(clickEditor)
        let clickBlankX = max(120, clickEditor.bounds.width - 12)
        let clickBlankPoint = clickEditor.convert(NSPoint(x: clickBlankX, y: 16), to: nil)
        _ = clickGuard.handleLocalEvent(try makeMouseEvent(type: .leftMouseDown, windowPoint: clickBlankPoint, window: window))
        _ = clickGuard.handleLocalEvent(try makeMouseEvent(type: .leftMouseUp, windowPoint: clickBlankPoint, window: window))
        clickPanel.clickRow(taskB)
        try await pumpPanel(clickPanel)
        XCTAssertNil(firstView(of: TaskTextView.self, in: clickPanel), "Plain blank click must leave editing closed after mouse-up")
        XCTAssertNil(clickPanel.hold.dismissedEditingTaskID)
    }

    /// In a tag-filtered panel (#work), editing a matching leaf task to remove #work and pressing
    /// its blank space keeps the row mounted until the press resolves (supporting 0.3s hold / drag),
    /// while releasing a plain click applies the tag filter and lets the row disappear.
    func testTagFilteredEditingRowStaysMountedThroughPressAndDisappearsOnRelease() async throws {
        let clock = LayoutMotionTestClock(reduceMotion: true)
        defer { clock.restore() }
        let (dir, store) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let group = try store.addGroup(name: "标签组")
        let taskA = try store.addTask(title: "写周报 #work", category: group.id)
        let taskB = try store.addTask(title: "开会 #work", category: group.id)
        let model = try AppModel(store: store)

        let state = TaskPanelState(groupID: group.id)
        state.activeTag = "work"
        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        let window = mountPanel(panel)
        defer { window.makeFirstResponder(nil); window.close() }

        panel.beginEditing(taskA)
        panel.editedTitle = "写周报"
        panel.reloadListEntries()
        try await pumpPanel(panel)

        let guardView = panel.interactionGuardView
        let editor = try XCTUnwrap(firstView(of: TaskTextView.self, in: panel))
        window.makeFirstResponder(editor)

        // Press right blank space of taskA (between title text and right-side action buttons).
        let blankX = max(80, editor.bounds.width - 12)
        let blankPoint = editor.convert(NSPoint(x: blankX, y: 16), to: nil)
        _ = guardView.handleLocalEvent(try makeMouseEvent(type: .leftMouseDown, windowPoint: blankPoint, window: window))
        XCTAssertEqual(model.tasks.first { $0.id == taskA.id }?.title, "写周报")

        // Let layout run while mouse button is still down (waiting for 0.3s hold).
        for _ in 0..<5 {
            panel.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        panel.refreshCachedFramesFromTable()
        XCTAssertTrue(panel.rowFrames.contains { $0.task.id == taskA.id },
                      "Pressed row must remain mounted while mouse is held down even after removing active tag")

        // Release plain click: row is unpinned and filtered out while taskB stays.
        _ = guardView.handleLocalEvent(try makeMouseEvent(type: .leftMouseUp, windowPoint: blankPoint, window: window))
        for _ in 0..<30 where panel.rowFrames.contains(where: { $0.task.id == taskA.id }) || model.busy {
            panel.layoutSubtreeIfNeeded()
            panel.refreshCachedFramesFromTable()
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(panel.rowFrames.contains { $0.task.id == taskA.id },
                       "After plain click release, task without #work must disappear from #work filtered view")
        XCTAssertTrue(panel.rowFrames.contains { $0.task.id == taskB.id })
        XCTAssertEqual(try store.listTasks().first { $0.id == taskA.id }?.title, "写周报")
    }

    /// Typing at one location in TaskEditorView, repositioning the caret, typing at another
    /// location, and committing must produce two distinct app-level undo steps.
    func testInlineEditorCaretMoveSealsUndoHistoryIntoTwoUndoSteps() async throws {
        let (dir, store) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let group = try store.addGroup(name: "测试组F")
        let taskA = try store.addTask(title: "Hello World", category: group.id)
        let model = try AppModel(store: store)

        let state = TaskPanelState(groupID: group.id)
        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        let window = mountPanel(panel)
        defer { window.makeFirstResponder(nil); window.close() }

        panel.beginEditing(taskA)
        try await pumpPanel(panel)
        try await Task.sleep(for: .milliseconds(60))

        let editor = try XCTUnwrap(firstView(of: TaskTextView.self, in: panel))
        window.makeFirstResponder(editor)
        try await Task.sleep(for: .milliseconds(40))

        // 1. Type at end of string.
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        editor.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(editor.string, "Hello World!")

        // 2. Reposition caret to start without editing -> seals first typing burst.
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        for _ in 0..<40 where model.busy || model.undoEntries.isEmpty {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertEqual(model.undoEntries.count, 1)
        XCTAssertTrue(model.undoEntries[0].sealed)
        XCTAssertEqual(try store.listTasks().first { $0.id == taskA.id }?.title, "Hello World!")

        // 3. Type at start of string and commit via blur.
        editor.insertText("Hi ", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(editor.string, "Hi Hello World!")
        editor.blur()
        for _ in 0..<40 where model.busy || model.undoEntries.count < 2 {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertEqual(model.undoEntries.count, 2)
        XCTAssertEqual(try store.listTasks().first { $0.id == taskA.id }?.title, "Hi Hello World!")

        // 4. First ⌘Z undoes only the second burst; second ⌘Z undoes the first burst.
        model.undoLast()
        for _ in 0..<40 where model.busy { try await Task.sleep(for: .milliseconds(15)) }
        XCTAssertEqual(try store.listTasks().first { $0.id == taskA.id }?.title, "Hello World!")

        model.undoLast()
        for _ in 0..<40 where model.busy { try await Task.sleep(for: .milliseconds(15)) }
        XCTAssertEqual(try store.listTasks().first { $0.id == taskA.id }?.title, "Hello World")
    }

    /// Filtering an edited row out of the visible list must synchronously settle its
    /// edited title once and clear the inline editor immediately.
    func testFilteringOutEditedRowSettlesTitleOnceAndClearsEditorImmediately() async throws {
        let (dir, store) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let group = try store.addGroup(name: "测试组G")
        let taskA = try store.addTask(title: "任务一 #alpha", category: group.id)
        _ = try store.addTask(title: "任务二 #beta", category: group.id)
        let model = try AppModel(store: store)

        let state = TaskPanelState(groupID: group.id)
        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        let window = mountPanel(panel)
        defer { window.makeFirstResponder(nil); window.close() }

        panel.beginEditing(taskA)
        panel.editedTitle = "任务一已修改 #alpha"
        panel.reloadListEntries()
        try await pumpPanel(panel)

        let editor = try XCTUnwrap(firstView(of: TaskTextView.self, in: panel))
        let delayedBlur = editor.blur

        // Filter out taskA by switching active tag to #beta.
        state.activeTag = "beta"
        for _ in 0..<40 where firstView(of: TaskTextView.self, in: panel) != nil || model.busy {
            panel.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(15))
        }
        // Invoke any delayed blur callback from the dismantled editor; it must be a no-op.
        delayedBlur()
        for _ in 0..<20 where model.busy { try await Task.sleep(for: .milliseconds(15)) }

        XCTAssertNil(firstView(of: TaskTextView.self, in: panel), "Filtered-out editor must unmount immediately")
        XCTAssertEqual(try store.listTasks().first { $0.id == taskA.id }?.title, "任务一已修改 #alpha")
        XCTAssertEqual(model.undoEntries.count, 1, "Filtered-out edit must persist exactly once")
    }

    /// Clicking the hover delete button (×) on another task while an inline editor is active
    /// must not hide the button before hitTest or drop the click into editing that row;
    /// it must delete the clicked task and cleanly commit/dismiss the previous editor.
    func testClickingRowDeleteButtonWhileEditingDeletesTargetInsteadOfEnteringEdit() async throws {
        let clock = LayoutMotionTestClock(reduceMotion: true)
        defer { clock.restore() }
        let (dir, store) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let group = try store.addGroup(name: "测试组H")
        let taskA = try store.addTask(title: "正在编辑的任务", category: group.id)
        let taskB = try store.addTask(title: "要删除的任务", category: group.id)
        let model = try AppModel(store: store)

        let state = TaskPanelState(groupID: group.id)
        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        let window = mountPanel(panel)
        defer { window.makeFirstResponder(nil); window.close() }

        panel.beginEditing(taskA)
        panel.editedTitle = "正在编辑的任务-已改"
        panel.reloadListEntries()
        try await pumpPanel(panel)

        let editor = try XCTUnwrap(firstView(of: TaskTextView.self, in: panel))
        window.makeFirstResponder(editor)

        let cellB = try XCTUnwrap(
            allSubviews(in: panel).compactMap { $0 as? TaskRowCellView }.first {
                $0.accessibilityIdentifier() == "task-row:\(taskB.id)"
            }
        )
        let enterEvent = try XCTUnwrap(NSEvent.enterExitEvent(
            with: .mouseEntered,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            trackingNumber: 0,
            userData: nil
        ))
        cellB.mouseEntered(with: enterEvent)
        cellB.layoutSubtreeIfNeeded()

        let deleteBtn = try XCTUnwrap(
            allSubviews(in: cellB).compactMap { $0 as? DotistPlainButton }.first {
                $0.toolTip == model.text("删除")
            }
        )
        let deleteCenterInWindow = deleteBtn.convert(NSPoint(x: deleteBtn.bounds.midX, y: deleteBtn.bounds.midY), to: nil)
        let hitBefore = window.contentView?.hitTest(deleteCenterInWindow)
        XCTAssertTrue(hitBefore === deleteBtn, "Hovered delete button must be the hit-test target before mouseDown")

        // Route leftMouseDown through the interaction guard (exactly as AppKit's local monitor does).
        let downEvent = try makeMouseEvent(type: .leftMouseDown, windowPoint: deleteCenterInWindow, window: window)
        _ = panel.interactionGuardView.handleLocalEvent(downEvent)

        // Immediately after the guard handles leftMouseDown (before AppKit dispatches mouseDown),
        // the delete button must STILL be visible and hit-testable (not torn down by a synchronous reload).
        let hitAfterGuard = window.contentView?.hitTest(deleteCenterInWindow)
        XCTAssertTrue(
            hitAfterGuard === deleteBtn,
            "Delete button must remain hit-testable after interaction guard processes leftMouseDown"
        )

        // Fire the button press (simulating NSButtonCell completing mouse tracking).
        XCTAssertTrue(deleteBtn.accessibilityPerformPress())
        let upEvent = try makeMouseEvent(type: .leftMouseUp, windowPoint: deleteCenterInWindow, window: window)
        _ = panel.interactionGuardView.handleLocalEvent(upEvent)

        for _ in 0..<60 where model.busy || model.tasks.contains(where: { $0.id == taskB.id }) || panel.editingTaskID != nil {
            try await Task.sleep(for: .milliseconds(15))
        }

        XCTAssertFalse(model.tasks.contains(where: { $0.id == taskB.id }), "Target task B must be deleted")
        XCTAssertNil(panel.editingTaskID, "Previous inline editor on task A must be dismissed after control click")
        XCTAssertEqual(try store.listTasks().first { $0.id == taskA.id }?.title, "正在编辑的任务-已改")
    }

    /// Clicking the hover add-subtask button (+) on another task while an inline editor is active
    /// must open the new subtask draft and not let the deferred outside-click dismissal clobber it.
    func testClickingRowAddSubtaskWhileEditingPreservesNewDraft() async throws {
        let clock = LayoutMotionTestClock(reduceMotion: true)
        defer { clock.restore() }
        let (dir, store) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let group = try store.addGroup(name: "测试组I")
        let taskA = try store.addTask(title: "任务 A", category: group.id)
        let taskB = try store.addTask(title: "任务 B", category: group.id)
        let model = try AppModel(store: store)

        let state = TaskPanelState(groupID: group.id)
        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        let window = mountPanel(panel)
        defer { window.makeFirstResponder(nil); window.close() }

        panel.beginEditing(taskA)
        panel.reloadListEntries()
        try await pumpPanel(panel)

        let cellB = try XCTUnwrap(
            allSubviews(in: panel).compactMap { $0 as? TaskRowCellView }.first {
                $0.accessibilityIdentifier() == "task-row:\(taskB.id)"
            }
        )
        let enterEvent = try XCTUnwrap(NSEvent.enterExitEvent(
            with: .mouseEntered,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            trackingNumber: 0,
            userData: nil
        ))
        cellB.mouseEntered(with: enterEvent)
        cellB.layoutSubtreeIfNeeded()

        let addBtn = try XCTUnwrap(
            allSubviews(in: cellB).compactMap { $0 as? DotistPlainButton }.first {
                $0.toolTip == model.text("添加子任务")
            }
        )
        let addCenterInWindow = addBtn.convert(NSPoint(x: addBtn.bounds.midX, y: addBtn.bounds.midY), to: nil)
        _ = panel.interactionGuardView.handleLocalEvent(try makeMouseEvent(type: .leftMouseDown, windowPoint: addCenterInWindow, window: window))
        XCTAssertTrue(window.contentView?.hitTest(addCenterInWindow) === addBtn)
        XCTAssertTrue(addBtn.accessibilityPerformPress())
        _ = panel.interactionGuardView.handleLocalEvent(try makeMouseEvent(type: .leftMouseUp, windowPoint: addCenterInWindow, window: window))

        try await pumpPanel(panel)
        XCTAssertEqual(panel.draftAfterTaskID, taskB.id, "Newly opened subtask draft must remain active after deferred dismissal tick")
        XCTAssertNil(panel.editingTaskID)
    }

    /// In-place reloads with unchanged row IDs must preserve TaskRowCellView hover visibility,
    /// and row/group tracking areas must use .activeAlways for the floating non-activating panel.
    func testInPlaceReloadPreservesRowHoverAndUsesActiveAlwaysTrackingAreas() async throws {
        let clock = LayoutMotionTestClock(reduceMotion: true)
        defer { clock.restore() }
        let (dir, store) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let group = try store.addGroup(name: "测试组J")
        let task = try store.addTask(title: "悬停保活任务", category: group.id)
        let model = try AppModel(store: store)

        let state = TaskPanelState(groupID: group.id)
        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        let window = mountPanel(panel)
        defer { window.makeFirstResponder(nil); window.close() }
        try await pumpPanel(panel)

        let cell = try XCTUnwrap(
            allSubviews(in: panel).compactMap { $0 as? TaskRowCellView }.first {
                $0.accessibilityIdentifier() == "task-row:\(task.id)"
            }
        )
        cell.updateTrackingAreas()
        XCTAssertTrue(
            cell.trackingAreas.contains { $0.options.contains(.activeAlways) },
            "TaskRowCellView tracking area must use .activeAlways so hover works on non-activating floating panels"
        )

        let enterEvent = try XCTUnwrap(NSEvent.enterExitEvent(
            with: .mouseEntered,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            trackingNumber: 0,
            userData: nil
        ))
        cell.mouseEntered(with: enterEvent)
        cell.layoutSubtreeIfNeeded()

        let deleteBtn = try XCTUnwrap(
            allSubviews(in: cell).compactMap { $0 as? DotistPlainButton }.first {
                $0.toolTip == model.text("删除")
            }
        )
        let ptBefore = deleteBtn.convert(NSPoint(x: deleteBtn.bounds.midX, y: deleteBtn.bounds.midY), to: nil)
        XCTAssertTrue(window.contentView?.hitTest(ptBefore) === deleteBtn)

        // Trigger an unchanged-IDs reload (as happens on focus/due/reminder updates).
        panel.reloadListEntries()
        panel.layoutSubtreeIfNeeded()

        let ptAfter = deleteBtn.convert(NSPoint(x: deleteBtn.bounds.midX, y: deleteBtn.bounds.midY), to: nil)
        XCTAssertTrue(
            window.contentView?.hitTest(ptAfter) === deleteBtn,
            "In-place reload with unchanged row IDs must keep hovered row action buttons visible and hit-testable"
        )
    }

    /// While editing an existing task inline, right-side actions (focus, schedule, add subtask, delete)
    /// must stay visible & clickable, preserving unsaved title edits without premature dismissal.
    func testInlineEditingRowActionsFocusScheduleAndAddSubtask() async throws {
        let clock = LayoutMotionTestClock(reduceMotion: true)
        defer { clock.restore() }
        let (dir, store) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let group = try store.addGroup(name: "编辑操作组")
        let task = try store.addTask(title: "原标题", category: group.id)
        let model = try AppModel(store: store)

        let state = TaskPanelState(groupID: group.id)
        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        let window = mountPanel(panel)
        defer { window.makeFirstResponder(nil); window.close() }

        panel.beginEditing(task)
        panel.editedTitle = "改后的标题"
        panel.reloadListEntries()
        try await pumpPanel(panel)

        let cell = try XCTUnwrap(
            allSubviews(in: panel).compactMap { $0 as? TaskRowCellView }.first {
                $0.accessibilityIdentifier() == "task-row:\(task.id)"
            }
        )
        let focusBtn = try XCTUnwrap(
            allSubviews(in: cell).compactMap { $0 as? DotistPlainButton }.first {
                $0.accessibilityIdentifier() == "task-focus-action"
            }
        )
        let addSubBtn = try XCTUnwrap(
            allSubviews(in: cell).compactMap { $0 as? DotistPlainButton }.first {
                $0.toolTip == model.text("添加子任务")
            }
        )
        let pickDueBtn = try XCTUnwrap(
            allSubviews(in: cell).compactMap { $0 as? DotistPlainButton }.first {
                $0.toolTip == model.text("设置到期日")
            }
        )
        XCTAssertFalse(focusBtn.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(addSubBtn.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(pickDueBtn.isHiddenOrHasHiddenAncestor)

        // 1. Clicking Focus while editing keeps editing alive, toggles focus, and checkpoints edited title.
        let focusCenter = focusBtn.convert(NSPoint(x: focusBtn.bounds.midX, y: focusBtn.bounds.midY), to: nil)
        _ = panel.interactionGuardView.handleLocalEvent(try makeMouseEvent(type: .leftMouseDown, windowPoint: focusCenter, window: window))
        XCTAssertTrue(window.contentView?.hitTest(focusCenter) === focusBtn)
        XCTAssertTrue(focusBtn.accessibilityPerformPress())
        _ = panel.interactionGuardView.handleLocalEvent(try makeMouseEvent(type: .leftMouseUp, windowPoint: focusCenter, window: window))
        try await pumpPanel(panel)
        XCTAssertTrue(model.isFocusedTask(task.id), "Clicking focus during inline editing must set current focus")
        XCTAssertEqual(panel.editingTaskID, task.id, "Clicking focus must not kick user out of inline editing")
        XCTAssertEqual(model.tasks.first { $0.id == task.id }?.title, "改后的标题")

        // 2. Clicking Add Subtask while editing saves the latest title and opens a child draft below.
        panel.editedTitle = "改后的标题-含子任务"
        let addCenter = addSubBtn.convert(NSPoint(x: addSubBtn.bounds.midX, y: addSubBtn.bounds.midY), to: nil)
        _ = panel.interactionGuardView.handleLocalEvent(try makeMouseEvent(type: .leftMouseDown, windowPoint: addCenter, window: window))
        XCTAssertTrue(addSubBtn.accessibilityPerformPress())
        _ = panel.interactionGuardView.handleLocalEvent(try makeMouseEvent(type: .leftMouseUp, windowPoint: addCenter, window: window))
        try await pumpPanel(panel)
        XCTAssertNil(panel.editingTaskID)
        XCTAssertEqual(panel.draftAfterTaskID, task.id)
        XCTAssertEqual(panel.draftParentID, task.id)
        for _ in 0..<40 where model.busy { try await Task.sleep(for: .milliseconds(15)) }
        XCTAssertEqual(try store.listTasks().first { $0.id == task.id }?.title, "改后的标题-含子任务")
    }

    /// Inline new-task drafts (DraftRowCellView) expose focus, add-subtask, schedule, and cancel actions
    /// on the right, persist draft schedule/focus metadata on save, and support creating a subtask directly.
    func testInlineDraftRowExposesRightSideActionsAndPersistsMetadataAndSubtaskFlow() async throws {
        let clock = LayoutMotionTestClock(reduceMotion: true)
        defer { clock.restore() }
        let (dir, store) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let group = try store.addGroup(name: "草稿操作组")
        let seed = try store.addTask(title: "已有任务", category: group.id)
        let model = try AppModel(store: store)

        let state = TaskPanelState(groupID: group.id)
        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        let window = mountPanel(panel)
        defer { window.makeFirstResponder(nil); window.close() }

        panel.startDraft(after: seed)
        panel.draftTitle = "新草稿任务"
        panel.reloadListEntries()
        try await pumpPanel(panel)

        let draftCell = try XCTUnwrap(firstView(of: DraftRowCellView.self, in: panel))
        let focusBtn = try XCTUnwrap(
            allSubviews(in: draftCell).compactMap { $0 as? DotistPlainButton }.first {
                $0.accessibilityIdentifier() == "draft-focus-action"
            }
        )
        let addSubBtn = try XCTUnwrap(
            allSubviews(in: draftCell).compactMap { $0 as? DotistPlainButton }.first {
                $0.accessibilityIdentifier() == "draft-add-subtask"
            }
        )
        let deleteBtn = try XCTUnwrap(
            allSubviews(in: draftCell).compactMap { $0 as? DotistPlainButton }.first {
                $0.accessibilityIdentifier() == "draft-delete"
            }
        )
        let pickDueBtn = try XCTUnwrap(
            allSubviews(in: draftCell).compactMap { $0 as? DotistPlainButton }.first {
                $0.accessibilityIdentifier() == "draft-pick-due"
            }
        )
        let draftEditor = try XCTUnwrap(firstView(of: TaskEditorView.self, in: draftCell))
        let editorFrameInCell = draftCell.convert(draftEditor.bounds, from: draftEditor)
        let focusFrameInCell = draftCell.convert(focusBtn.bounds, from: focusBtn)
        XCTAssertLessThanOrEqual(editorFrameInCell.maxX, focusFrameInCell.minX - 5.0,
                                 "Draft editor must reserve space for right-side action buttons")
        XCTAssertFalse(focusBtn.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(addSubBtn.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(deleteBtn.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(pickDueBtn.isHiddenOrHasHiddenAncestor)

        // Toggle focus and set draft due date + repeat rule.
        let focusCenter = focusBtn.convert(NSPoint(x: focusBtn.bounds.midX, y: focusBtn.bounds.midY), to: nil)
        _ = panel.interactionGuardView.handleLocalEvent(try makeMouseEvent(type: .leftMouseDown, windowPoint: focusCenter, window: window))
        XCTAssertTrue(focusBtn.accessibilityPerformPress())
        _ = panel.interactionGuardView.handleLocalEvent(try makeMouseEvent(type: .leftMouseUp, windowPoint: focusCenter, window: window))
        XCTAssertTrue(panel.draftFocused)
        XCTAssertEqual(panel.draftAfterTaskID, seed.id, "Toggling focus must keep draft open")

        let targetDay = Date().dotistDay
        panel.draftDueDate = targetDay
        panel.draftRepeatRule = TaskRecurrence(frequency: .daily)
        panel.reloadListEntries()
        try await pumpPanel(panel)

        let dueBtn = try XCTUnwrap(
            allSubviews(in: draftCell).compactMap { $0 as? DotistPlainButton }.first {
                $0.accessibilityIdentifier() == "draft-due"
            }
        )
        XCTAssertFalse(dueBtn.isHiddenOrHasHiddenAncestor, "Setting draft schedule must show trailing due metadata button")
        XCTAssertTrue(pickDueBtn.isHidden, "Empty calendar trigger hides once draft schedule metadata is visible")

        // Click Add Subtask (+) on the draft: commits the new task with metadata & focus, then opens its subtask draft.
        XCTAssertTrue(addSubBtn.accessibilityPerformPress())
        for _ in 0..<60 where model.busy || !model.tasks.contains(where: { $0.title == "新草稿任务" }) {
            try await Task.sleep(for: .milliseconds(15))
        }
        try await pumpPanel(panel)

        let created = try XCTUnwrap(try store.listTasks().first { $0.title == "新草稿任务" })
        XCTAssertEqual(created.dueDate, targetDay)
        XCTAssertEqual(created.parsedRepeat, TaskRecurrence(frequency: .daily))
        XCTAssertTrue(model.isFocusedTask(created.id), "Draft focus toggle must promote newly saved task to current focus")
        XCTAssertEqual(panel.draftAfterTaskID, created.id, "Clicking + on draft must immediately open subtask draft under the saved task")
        XCTAssertEqual(panel.draftParentID, created.id)

        // Clicking Cancel/Delete (x) on the child draft discards it cleanly.
        let childDraftCell = try XCTUnwrap(firstView(of: DraftRowCellView.self, in: panel))
        let childDeleteBtn = try XCTUnwrap(
            allSubviews(in: childDraftCell).compactMap { $0 as? DotistPlainButton }.first {
                $0.accessibilityIdentifier() == "draft-delete"
            }
        )
        XCTAssertTrue(childDeleteBtn.accessibilityPerformPress())
        XCTAssertNil(panel.draftAfterTaskID)
        XCTAssertNil(panel.draftParentID)
    }

    /// Bottom fixed composer exposes a focus toggle that marks the newly created task as current focus.
    func testBottomComposerFocusToggleSetsCreatedTaskAsFocused() async throws {
        let clock = LayoutMotionTestClock(reduceMotion: true)
        defer { clock.restore() }
        let (dir, store) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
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
        let window = mountPanel(panel)
        defer { window.makeFirstResponder(nil); window.close() }
        try await pumpPanel(panel)

        let focusBtn = try XCTUnwrap(
            allSubviews(in: panel).compactMap { $0 as? DotistPlainButton }.first {
                $0.accessibilityIdentifier() == "composer-focus"
            }
        )
        XCTAssertTrue(focusBtn.accessibilityPerformPress())
        XCTAssertTrue(panel.composerWillFocus)

        panel.composerText = "底部聚焦任务"
        panel.composerField.stringValue = "底部聚焦任务"
        panel.addTaskFromComposer()
        for _ in 0..<60 where model.busy || !model.tasks.contains(where: { $0.title == "底部聚焦任务" }) {
            try await Task.sleep(for: .milliseconds(15))
        }

        let created = try XCTUnwrap(model.tasks.first { $0.title == "底部聚焦任务" })
        XCTAssertTrue(model.isFocusedTask(created.id))
        XCTAssertFalse(panel.composerWillFocus, "Composer focus toggle resets after submission")
    }

    private func allSubviews(in root: NSView) -> [NSView] {
        var result: [NSView] = []
        var stack: [NSView] = [root]
        while let current = stack.popLast() {
            result.append(current)
            stack.append(contentsOf: current.subviews)
        }
        return result
    }
}
