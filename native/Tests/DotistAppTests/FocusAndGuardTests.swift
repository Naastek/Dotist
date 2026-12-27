import AppKit
import DotistCore
import XCTest
@testable import DotistApp

@MainActor
final class FocusAndGuardTests: XCTestCase {
    private let area = NSRect(x: 0, y: 0, width: 1440, height: 1000)

    private func makeStore(_ prefix: String) throws -> TaskStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return try TaskStore(databasePath: dir.appendingPathComponent("tasks.sqlite").path)
    }

    private func allSubviews(in root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap(allSubviews(in:))
    }

    // MARK: - Markdown Checkbox Prefix Stripping

    func testNewTaskNormalizationStripsUncheckedMarkdownCheckboxPrefixesOnly() {
        XCTAssertEqual(TaskTitleInput.normalizeNewTaskTitle("- [ ] 买牛奶"), "买牛奶")
        XCTAssertEqual(TaskTitleInput.normalizeNewTaskTitle("* [ ] 交周报"), "交周报")
        XCTAssertEqual(TaskTitleInput.normalizeNewTaskTitle("[ ] 整理桌面"), "整理桌面")
        XCTAssertEqual(TaskTitleInput.normalizeNewTaskTitle("[] 写总结"), "写总结")
        XCTAssertEqual(TaskTitleInput.normalizeNewTaskTitle("  -[ ]   修边界情况  "), "修边界情况")

        // Must not corrupt non-checkbox brackets, plain bullets, or checked syntax.
        XCTAssertEqual(TaskTitleInput.normalizeNewTaskTitle("[紧急] 修复崩溃"), "[紧急] 修复崩溃")
        XCTAssertEqual(TaskTitleInput.normalizeNewTaskTitle("- 普通条目"), "- 普通条目")
        XCTAssertEqual(TaskTitleInput.normalizeNewTaskTitle("- [x] 已完成"), "- [x] 已完成")
        XCTAssertEqual(TaskTitleInput.normalizeNewTaskTitle("   "), "")
        XCTAssertNil(TaskDraftFlow.newTaskTitleToSave("   "))
        XCTAssertEqual(TaskDraftFlow.newTaskTitleToSave("- [ ] 随手记一条"), "随手记一条")
        // Editing existing tasks keeps raw text intact.
        XCTAssertEqual(TaskDraftFlow.titleToSave("- [ ] 保留原样"), "- [ ] 保留原样")
    }

    func testTaskEntryDateStripsCheckboxBeforeRecognizingDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 10))!
        let entry = TaskEntryDate().resolve("- [ ] 明天 提交方案", now: now, timeZone: calendar.timeZone)
        XCTAssertEqual(entry.title, "提交方案")
        XCTAssertEqual(entry.day, "2026-12-17")
    }

    // MARK: - Focus Shortcut, Row Indicator & Bubble Quick Complete

    func testRowFocusShortcutAndIndicatorToggleAndClear() async throws {
        _ = NSApplication.shared
        let store = try makeStore("dotist-focus-row")
        let task = try store.addTask(title: "Focus target", category: DotistGroup.inboxID)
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
        let window = DotistPanel(contentRect: panel.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = panel
        defer { window.makeFirstResponder(nil); window.close() }

        panel.layoutSubtreeIfNeeded()
        panel.refreshCachedFramesFromTable()
        let row = try XCTUnwrap(panel.rowFrames.first { $0.task.id == task.id })

        let fEvent = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "f",
            charactersIgnoringModifiers: "f",
            isARepeat: false,
            keyCode: 3
        ))

        // Initially no focused task -> bottom focus bar is hidden.
        XCTAssertTrue(panel.focusBarContainer.isHidden)

        // Hover row action exposes direct focus button and reveals bottom focus bar.
        let initialCell = try XCTUnwrap(allSubviews(in: panel).compactMap { $0 as? TaskRowCellView }.first {
            $0.accessibilityIdentifier() == "task-row:\(task.id)"
        })
        let hoverFocusBtn = try XCTUnwrap(allSubviews(in: initialCell).compactMap { $0 as? DotistPlainButton }.first {
            $0.accessibilityIdentifier() == "task-focus-action"
        })
        XCTAssertFalse(hoverFocusBtn.isHidden)
        hoverFocusBtn.onAction?()
        XCTAssertEqual(model.focusedTaskID, task.id)
        panel.reloadAll()
        panel.layoutSubtreeIfNeeded()
        XCTAssertFalse(panel.focusBarContainer.isHidden, "Bottom focus bar must appear when a focused task is active")

        // Pressing F toggles focus off, then back on.
        XCTAssertTrue(panel.handleRowKeyDown(fEvent, row: row))
        XCTAssertNil(model.focusedTaskID)
        XCTAssertTrue(panel.handleRowKeyDown(fEvent, row: row))
        XCTAssertEqual(model.focusedTaskID, task.id)

        // Focused task is promoted to the top focus bar and omitted from the list below (no duplication).
        panel.reloadAll()
        panel.layoutSubtreeIfNeeded()
        XCTAssertNil(
            allSubviews(in: panel).compactMap { $0 as? TaskRowCellView }.first {
                $0.accessibilityIdentifier() == "task-row:\(task.id)"
            },
            "Focused task shown in FocusDeckView must not duplicate in the task list below"
        )

        // Clicking the crosshair clear button in FocusDeckView clears focus and restores the row below.
        let clearBtn = try XCTUnwrap(allSubviews(in: panel.focusDeckView).compactMap { $0 as? DotistPlainButton }.first {
            $0.accessibilityIdentifier() == "panel-focus-clear"
        })
        clearBtn.onAction?()
        XCTAssertNil(model.focusedTaskID)
        panel.reloadAll()
        panel.layoutSubtreeIfNeeded()
        XCTAssertTrue(panel.focusBarContainer.isHidden)
        let updatedCell = try XCTUnwrap(allSubviews(in: panel).compactMap { $0 as? TaskRowCellView }.first {
            $0.accessibilityIdentifier() == "task-row:\(task.id)"
        })
        let updatedIndicator = try XCTUnwrap(allSubviews(in: updatedCell).compactMap { $0 as? DotistPlainButton }.first {
            $0.accessibilityIdentifier() == "task-focus-indicator"
        })
        XCTAssertTrue(updatedIndicator.isHidden)

        // Focusing a parent task deduplicates only the parent while preserving visible subtasks,
        // and clicking the FocusDeck title from another group navigates back to the task's group.
        let workParent = try store.addTask(title: "Work parent", category: "work")
        let workChild = try store.addTask(title: "Child step", category: "work", parentId: workParent.id)
        _ = try store.addTask(title: "Life errand", category: "life")
        model.refresh()
        try await Task.sleep(for: .milliseconds(120))
        model.setFocusedTask(workParent.id)
        panel.state.groupID = "life"
        panel.reloadAll()
        panel.layoutSubtreeIfNeeded()

        let jumpBtn = try XCTUnwrap(allSubviews(in: panel.focusDeckView).compactMap { $0 as? DotistPlainButton }.first {
            $0.accessibilityIdentifier() == "panel-focus-jump"
        })
        jumpBtn.onAction?()
        XCTAssertEqual(panel.state.groupID, "work", "Clicking FocusDeck title must navigate to the focused task's group")
        XCTAssertNil(panel.presentedEntries.first { $0.row?.task.id == workParent.id }, "Focused parent stays deduplicated")
        XCTAssertNotNil(panel.presentedEntries.first { $0.row?.task.id == workChild.id }, "Visible subtasks of a focused parent must stay visible")
    }

    func testBubbleHighlightsConcentricDialForFocusedTaskAndClearsOnCompletion() async throws {
        _ = NSApplication.shared
        let store = try makeStore("dotist-focus-bubble")
        let first = try store.addTask(title: "First task", category: DotistGroup.inboxID)
        let focused = try store.addTask(title: "Deep work", category: "work")
        let model = try AppModel(store: store)
        model.setFocusedTask(focused.id)

        let state = TaskPanelState()
        let panel = DotistPanel(contentRect: NSRect(x: 100, y: 100, width: 364, height: 620),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        let motion = PanelMotion(
            model: model,
            panel: panel,
            size: panel.frame.size,
            title: { model.bubbleTitle },
            environment: PanelMotionTestEnvironment(area: area).environment
        )
        defer { motion.stop(); panel.close() }

        let host = FloatingPanelHostView(
            model: model,
            motion: motion,
            colorState: state,
            title: { model.bubbleTitle },
            groupName: nil,
            contextMenu: { _, _ in },
            content: FlippedView()
        )
        panel.contentView = host
        motion.toggleBubble(in: area, animated: false)
        motion.setHover(true, in: area)
        host.bubbleView.details = host.bubbleContent
        host.bubbleView.reveal = 1
        host.bubbleView.frame = NSRect(origin: .zero, size: panel.frame.size)
        host.bubbleView.updateLayout()

        XCTAssertTrue(host.bubbleView.details.isFocusedTask)
        XCTAssertTrue(host.bubbleView.dialWellView.emphasizedFocus)
        XCTAssertEqual(host.bubbleView.dialWellView.alphaValue, 1, accuracy: 0.01)

        host.bubbleView.onCompleteFocusedTask?(focused)
        try await waitUntil(timeout: 3) { model.focusedTaskID == nil }
        let completedTask = try XCTUnwrap(model.tasks.first { $0.id == focused.id })
        XCTAssertTrue(completedTask.completed)
        XCTAssertEqual(host.bubbleContent.task?.id, first.id)
        XCTAssertFalse(host.bubbleContent.isFocusedTask)
    }

    // MARK: - Auto-Collapse Protection

    func testAutoCollapsePausesDuringActiveDraftEditingOrPopover() throws {
        _ = NSApplication.shared
        let store = try makeStore("dotist-autocollapse-guard")
        var patch = DotistSettingsPatch()
        patch.autoCollapse = true
        patch.autoCollapseSecs = 1
        patch.locked = false
        _ = try store.updateSettings(patch)
        let model = try AppModel(store: store)

        let panel = DotistPanel(contentRect: NSRect(x: 100, y: 100, width: 364, height: 620),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        let mainView = MainPanelView(
            model: model,
            state: TaskPanelState(),
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        panel.contentView = mainView

        var env = PanelMotionTestEnvironment(area: area).environment
        env.mouseLocation = { NSPoint(x: 1200, y: 900) } // outside panel
        let motion = PanelMotion(model: model, panel: panel, size: panel.frame.size, title: { "" }, environment: env)
        motion.preventsAutoCollapse = { mainView.hasActiveInteractionPreventingAutoCollapse }
        defer { motion.stop(); panel.close() }

        // Unsubmitted composer draft blocks auto-collapse.
        mainView.composerText = "Draft in progress"
        XCTAssertTrue(mainView.hasActiveInteractionPreventingAutoCollapse)
        motion.updateIdleState()
        XCTAssertFalse(motion.bubble)

        // Inline editing blocks auto-collapse.
        mainView.composerText = ""
        mainView.editingTaskID = "some-task"
        XCTAssertTrue(mainView.hasActiveInteractionPreventingAutoCollapse)
        motion.updateIdleState()
        XCTAssertFalse(motion.bubble)

        // Context menu open blocks auto-collapse.
        mainView.editingTaskID = nil
        mainView.isContextMenuOpen = true
        XCTAssertTrue(mainView.hasActiveInteractionPreventingAutoCollapse)
        motion.updateIdleState()
        XCTAssertFalse(motion.bubble)

        mainView.isContextMenuOpen = false
        XCTAssertFalse(mainView.hasActiveInteractionPreventingAutoCollapse)
    }

    // MARK: - Hierarchical Escape Unwinding

    func testEscapeUnwindsOneLayerAtATimeAndNeverCollapsesPanel() throws {
        _ = NSApplication.shared
        let store = try makeStore("dotist-escape-chain")
        let task = try store.addTask(title: "Escape task", category: DotistGroup.inboxID)
        let model = try AppModel(store: store)

        var collapsed = false
        let panel = MainPanelView(
            model: model,
            state: TaskPanelState(),
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: { collapsed = true }
        )
        panel.frame = NSRect(x: 0, y: 0, width: 364, height: 480)
        let window = DotistPanel(contentRect: panel.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = panel
        defer { window.makeFirstResponder(nil); window.close() }
        panel.layoutSubtreeIfNeeded()

        // Layer 1: management overlay closes first.
        panel.manageGroups = true
        panel.filterPresentation.toggle()
        panel.selection.update { $0.click(task.id, order: [task.id], shift: false, command: true) }
        XCTAssertTrue(panel.handleEscapeKey())
        XCTAssertFalse(panel.manageGroups)
        XCTAssertTrue(panel.filterPresentation.isOpen, "Should only unwind one layer per Escape")

        // Layer 2: date filter strip closes next.
        XCTAssertTrue(panel.handleEscapeKey())
        XCTAssertFalse(panel.filterPresentation.isOpen)

        // Layer 3: inline edit cancels next.
        panel.beginEditing(task)
        XCTAssertNotNil(panel.editingTaskID)
        XCTAssertTrue(panel.handleEscapeKey())
        XCTAssertNil(panel.editingTaskID)

        // Layer 4: composer blurs while preserving draft text.
        panel.composerText = "Keep my draft"
        panel.composerFocused = true
        XCTAssertTrue(panel.handleEscapeKey())
        XCTAssertFalse(panel.composerFocused)
        XCTAssertEqual(panel.composerText, "Keep my draft")

        // Layer 5: row selection clears.
        XCTAssertFalse(panel.selection.value.ids.isEmpty)
        XCTAssertTrue(panel.handleEscapeKey())
        XCTAssertTrue(panel.selection.value.ids.isEmpty)

        // Bottom layer: returns false and never collapses panel.
        XCTAssertFalse(panel.handleEscapeKey())
        XCTAssertFalse(collapsed)
    }
}
