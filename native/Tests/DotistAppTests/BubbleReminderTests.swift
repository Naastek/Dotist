import AppKit
import DotistCore
import XCTest
@testable import DotistApp

@MainActor
final class BubbleReminderTests: XCTestCase {
    private let area = NSRect(x: 0, y: 0, width: 1440, height: 900)

    private func makeStoreAndModel(hoverExpand: Bool = false) throws -> (TaskStore, AppModel) {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("dotist-bubble-reminder-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        var patch = DotistSettingsPatch()
        patch.hoverExpand = hoverExpand
        patch.idleFade = false
        patch.autoCollapse = false
        patch.notificationsEnabled = true
        _ = try store.updateSettings(patch)
        let model = try AppModel(store: store)
        return (store, model)
    }

    private func allSubviews(in root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap(allSubviews(in:))
    }

    private func makeCompactMotion(model: AppModel, input: PanelMotionTestEnvironment) -> (DotistPanel, PanelMotion) {
        let panel = DotistPanel(
            contentRect: NSRect(x: 900, y: 200, width: 364, height: 620),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        let motion = PanelMotion(
            model: model,
            panel: panel,
            size: panel.frame.size,
            title: { model.bubbleTitle },
            environment: input.environment
        )
        addTeardownBlock {
            motion.stop()
            panel.close()
        }
        motion.toggleBubble(in: input.area, animated: false)
        return (panel, motion)
    }

    // MARK: - 1. PanelMotion Reminder State Machine

    func testPanelMotionReminderStateMachineBypassesHoverExpandAndCapsWidth() throws {
        let (store, _) = try makeStoreAndModel(hoverExpand: false)
        let longTitle = "Prepare quarterly product review deck and send reminder follow-up notes to all stakeholders across teams"
        let task = try store.addTask(
            title: longTitle,
            category: "work",
            dueDate: "2026-12-15",
            reminderAt: "2026-12-15T09:30"
        )
        let refreshedModel = try AppModel(store: store)
        let input = PanelMotionTestEnvironment(area: area)
        let (panel, motion) = makeCompactMotion(model: refreshedModel, input: input)
        motion.filterLines = ["工作", "今天"]
        motion.reminderPeekDuration = 5.0
        motion.bubbleContent = {
            if let id = motion.reminderState.activeTaskID,
               let active = refreshedModel.tasks.first(where: { $0.id == id }) {
                return BubbleContent(remindedTask: active, model: refreshedModel, extraPendingCount: 1)
            }
            return BubbleContent(model: refreshedModel)
        }

        // Hovering normally does not expand when hoverExpand == false.
        XCTAssertFalse(refreshedModel.settings.hoverExpand)
        input.mouseLocation = NSPoint(x: 10, y: 10)
        motion.setHover(false)
        motion.setHover(true)
        XCTAssertFalse(motion.hovering)
        XCTAssertEqual(motion.reminderState, .idle)

        // Dim panel to verify presentReminderPeek restores alpha to 1.
        panel.alphaValue = 0.4

        var timedOutTaskIDs: [String] = []
        motion.onReminderPeekDidTimeout = { timedOutTaskIDs.append($0) }

        // .idle -> .peeking (bypasses hoverExpand == false)
        motion.presentReminderPeek(taskID: task.id, pendingIDs: [task.id])
        XCTAssertEqual(motion.reminderState, .peeking(taskID: task.id))
        XCTAssertTrue(motion.hovering)
        XCTAssertEqual(panel.alphaValue, 1.0, accuracy: 0.01)
        XCTAssertGreaterThan(panel.frame.width, 48)
        XCTAssertLessThanOrEqual(panel.frame.width, 440, "Reminder strip must obey 440 pt width cap")
        motion.finishHover(true)

        // updateIdleState while peeking must NOT prematurely retract strip even when pointer is outside.
        motion.updateIdleState()
        XCTAssertTrue(motion.hovering)
        XCTAssertEqual(motion.reminderState, .peeking(taskID: task.id))

        // Timeout transitions .peeking -> .pending and retracts strip.
        input.advance(by: 5.0)
        XCTAssertEqual(motion.reminderState, .pending(taskIDs: [task.id]))
        XCTAssertFalse(motion.hovering)
        XCTAssertEqual(timedOutTaskIDs, [task.id])
        motion.finishHover(false)
        XCTAssertEqual(panel.frame.width, motion.baseWidth, accuracy: 0.5)

        // External completion clears pending IDs -> .idle.
        motion.syncReminderState(pendingIDs: [], peekingTaskID: nil)
        XCTAssertEqual(motion.reminderState, .idle)
    }

    func testPanelMotionPeekPausesWhilePointerHoversAndRetractsOnExternalCompletion() throws {
        let (store, _) = try makeStoreAndModel(hoverExpand: false)
        let task = try store.addTask(title: "Standup sync", dueDate: "2026-12-15", reminderAt: "2026-12-15T10:00")
        let model = try AppModel(store: store)
        let input = PanelMotionTestEnvironment(area: area)
        let (panel, motion) = makeCompactMotion(model: model, input: input)
        motion.reminderPeekDuration = 4.0

        motion.presentReminderPeek(taskID: task.id, pendingIDs: [task.id])
        motion.finishHover(true)
        XCTAssertEqual(motion.reminderState, .peeking(taskID: task.id))

        // Pointer enters strip before timeout.
        input.mouseLocation = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        input.advance(by: 4.0)
        XCTAssertEqual(motion.reminderState, .peeking(taskID: task.id), "Peek must stay active while hovered")
        XCTAssertTrue(motion.hovering)

        // Pointer leaves strip -> retracts after 0.22s delay into .pending.
        input.mouseLocation = NSPoint(x: 5, y: 5)
        motion.setHover(false)
        XCTAssertTrue(motion.hovering)
        input.advance(by: 0.22)
        XCTAssertEqual(motion.reminderState, .pending(taskIDs: [task.id]))
        XCTAssertFalse(motion.hovering)
        motion.finishHover(false)

        // Present again and verify external completion retracts immediately to .idle.
        motion.presentReminderPeek(taskID: task.id, pendingIDs: [task.id])
        motion.finishHover(true)
        XCTAssertTrue(motion.hovering)
        motion.syncReminderState(pendingIDs: [], peekingTaskID: nil)
        XCTAssertEqual(motion.reminderState, .idle)
        XCTAssertFalse(motion.hovering)
    }

    // MARK: - 2. FloatingBubbleView Bell Cross-Fade & Action Buttons

    func testFloatingBubbleReminderBellCrossFadeAndActionCallbacks() throws {
        let (store, _) = try makeStoreAndModel(hoverExpand: true)
        let task = try store.addTask(title: "Take medicine", dueDate: "2026-12-15", reminderAt: "2026-12-15T20:00")
        let model = try AppModel(store: store)
        let input = PanelMotionTestEnvironment(area: area)
        let (_, motion) = makeCompactMotion(model: model, input: input)
        motion.environment.pointerEventsEnabled = true
        motion.bubbleOnRight = true

        let bubbleView = FloatingBubbleView(
            model: model,
            motion: motion,
            details: BubbleContent(model: model),
            groupName: nil,
            contextMenu: { _, _ in }
        )
        bubbleView.frame = CGRect(x: 0, y: 0, width: 280, height: 48)
        bubbleView.layoutSubtreeIfNeeded()

        // Idle: count visible, bell hidden, action buttons hidden.
        XCTAssertTrue(bubbleView.reminderBellView.isHidden)
        XCTAssertEqual(bubbleView.countTextView.alphaValue, 1, accuracy: 0.01)
        XCTAssertTrue(bubbleView.reminderCompleteBtn.isHidden)
        XCTAssertTrue(bubbleView.reminderSnoozeBtn.isHidden)

        // Peeking: bell visible, count faded out.
        motion.presentReminderPeek(taskID: task.id, pendingIDs: [task.id])
        bubbleView.details = BubbleContent(remindedTask: task, model: model, extraPendingCount: 0)
        bubbleView.reveal = 0.4
        bubbleView.updateLayout()
        XCTAssertFalse(bubbleView.reminderBellView.isHidden)
        XCTAssertEqual(bubbleView.reminderBellView.alphaValue, 1, accuracy: 0.01)
        XCTAssertEqual(bubbleView.countTextView.alphaValue, 0, accuracy: 0.01)
        XCTAssertTrue(bubbleView.reminderCompleteBtn.isHidden, "Action buttons stay hidden below reveal 0.55")

        // Reveal > 0.55 exposes complete and snooze buttons on inner edge (left when bubbleOnRight).
        bubbleView.reveal = 1.0
        bubbleView.updateLayout()
        XCTAssertFalse(bubbleView.reminderCompleteBtn.isHidden)
        XCTAssertFalse(bubbleView.reminderSnoozeBtn.isHidden)
        XCTAssertEqual(bubbleView.reminderCompleteBtn.frame.minX, 10, accuracy: 0.5)
        XCTAssertEqual(bubbleView.reminderSnoozeBtn.frame.minX, 40, accuracy: 0.5)

        var completedID: String?
        var snoozed: (String, Int)?
        var openedID: String?
        bubbleView.onCompleteReminder = { completedID = $0.id }
        bubbleView.onSnoozeReminder = { snoozed = ($0.id, $1) }
        bubbleView.onOpenReminder = { openedID = $0.id }

        XCTAssertTrue(bubbleView.reminderCompleteBtn.accessibilityPerformPress())
        XCTAssertEqual(completedID, task.id)

        XCTAssertTrue(bubbleView.reminderSnoozeBtn.accessibilityPerformPress())
        XCTAssertEqual(snoozed?.0, task.id)
        XCTAssertEqual(snoozed?.1, 15)

        XCTAssertTrue(bubbleView.accessibilityPerformPress())
        XCTAssertEqual(openedID, task.id)

        // Flip to left side: action buttons move to right inner edge.
        motion.bubbleOnRight = false
        bubbleView.updateLayout()
        XCTAssertEqual(bubbleView.reminderCompleteBtn.frame.minX, 280 - 64, accuracy: 0.5)
        XCTAssertEqual(bubbleView.reminderSnoozeBtn.frame.minX, 280 - 34, accuracy: 0.5)

        // Pending: bell hides, count returns (tinted accent).
        motion.syncReminderState(pendingIDs: [task.id], peekingTaskID: nil)
        XCTAssertTrue(bubbleView.reminderBellView.isHidden)
        XCTAssertEqual(bubbleView.countTextView.alphaValue, 1, accuracy: 0.01)
    }

    // MARK: - 3. Unified Schedule Popover (RangeCalendarViewController + TaskScheduleConfig)

    func testSchedulePopoverRendersReminderAndRepeatAndFiresOnScheduleChange() throws {
        let (_, model) = try makeStoreAndModel()
        var lastChange: (due: String?, reminder: String?, rule: TaskRecurrence?)?
        let config = TaskScheduleConfig(
            reminderAt: nil,
            repeatRule: nil,
            allowsRepeat: true,
            onScheduleChange: { due, reminder, rule in
                lastChange = (due, reminder, rule)
            }
        )
        let controller = RangeCalendarViewController(
            model: model,
            start: "2026-12-15",
            end: "2026-12-15",
            single: true,
            choose: { _, _ in },
            close: {},
            clear: {},
            scheduleConfig: config
        )
        let root = controller.view

        // Reminder and Repeat buttons exist.
        let reminderBtn = try XCTUnwrap(
            allSubviews(in: root).compactMap { $0 as? NSButton }.first { $0.accessibilityIdentifier() == "schedule-reminder-btn" }
        )
        _ = try XCTUnwrap(
            allSubviews(in: root).compactMap { $0 as? NSButton }.first { $0.accessibilityIdentifier() == "schedule-repeat-btn" }
        )

        // Trigger reminder menu and choose "当天 09:00".
        var capturedReminderMenu: NSMenu?
        controller.testScheduleMenuInterceptor = { capturedReminderMenu = $0 }
        XCTAssertTrue(reminderBtn.accessibilityPerformPress())
        let rMenu = try XCTUnwrap(capturedReminderMenu)
        let nineItem = try XCTUnwrap(rMenu.items.first { $0.title.contains("09:00") })
        _ = nineItem.target?.perform(nineItem.action, with: nineItem)

        XCTAssertEqual(lastChange?.due, "2026-12-15")
        XCTAssertEqual(lastChange?.reminder, "2026-12-15T09:00")
        XCTAssertNotNil(
            allSubviews(in: root).first { $0.accessibilityIdentifier() == "schedule-reminder-time" },
            "Setting a reminder must reveal the compact time picker"
        )
        XCTAssertNotNil(
            allSubviews(in: root).first { $0.accessibilityIdentifier() == "schedule-reminder-clear" }
        )

        // Picking another calendar day updates reminderAt's date part while preserving 09:00.
        let day20 = try XCTUnwrap(
            allSubviews(in: root).compactMap { $0 as? NSButton }.first { $0.accessibilityIdentifier() == "calendar-day:2026-12-20" }
        )
        XCTAssertTrue(day20.accessibilityPerformPress())
        XCTAssertEqual(lastChange?.due, "2026-12-20")
        XCTAssertEqual(lastChange?.reminder, "2026-12-20T09:00")

        // Trigger repeat menu and choose "自定义…", then increment interval & switch anchor.
        var capturedRepeatMenu: NSMenu?
        controller.testScheduleMenuInterceptor = { capturedRepeatMenu = $0 }
        let refreshedRepeatBtn = try XCTUnwrap(
            allSubviews(in: root).compactMap { $0 as? NSButton }.first { $0.accessibilityIdentifier() == "schedule-repeat-btn" }
        )
        XCTAssertTrue(refreshedRepeatBtn.accessibilityPerformPress())
        let repMenu = try XCTUnwrap(capturedRepeatMenu)
        let customItem = try XCTUnwrap(repMenu.items.first { $0.title == model.text("自定义…") })
        _ = customItem.target?.perform(customItem.action, with: customItem)

        let plusBtn = try XCTUnwrap(
            allSubviews(in: root).compactMap { $0 as? NSButton }.first { $0.accessibilityIdentifier() == "schedule-repeat-interval-plus" }
        )
        XCTAssertTrue(plusBtn.accessibilityPerformPress())
        XCTAssertEqual(lastChange?.rule?.interval, 2)

        let completionAnchorBtn = try XCTUnwrap(
            allSubviews(in: root).compactMap { $0 as? NSButton }.first { $0.accessibilityIdentifier() == "schedule-repeat-anchor-completion" }
        )
        XCTAssertTrue(completionAnchorBtn.accessibilityPerformPress())
        XCTAssertEqual(lastChange?.rule?.anchor, .completion)

        // Verify allowsRepeat == false omits repeat row.
        let subConfig = TaskScheduleConfig(
            reminderAt: nil,
            repeatRule: nil,
            allowsRepeat: false,
            onScheduleChange: { _, _, _ in }
        )
        let subController = RangeCalendarViewController(
            model: model,
            start: "",
            end: "",
            single: true,
            choose: { _, _ in },
            close: {},
            scheduleConfig: subConfig
        )
        XCTAssertNil(
            allSubviews(in: subController.view).first { $0.accessibilityIdentifier() == "schedule-repeat-btn" }
        )
    }

    // MARK: - 4. TaskRowCellView Reminder & Repeat Glyphs + Geometry

    func testTaskRowDisplaysReminderAndRepeatGlyphsWhilePreservingMetadataRightEdge() throws {
        let (store, _) = try makeStoreAndModel()
        let scheduled = try store.addTask(
            title: "Weekly review",
            category: DotistGroup.inboxID,
            dueDate: "2026-12-20",
            reminderAt: "2026-12-20T09:00",
            repeatRule: TaskRecurrence(frequency: .weekly)
        )
        let reminderOnly = try store.addTask(
            title: "Call dentist",
            category: DotistGroup.inboxID,
            reminderAt: "2026-12-20T14:30"
        )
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

        // Row 1: due + reminder + repeat
        let scheduledCell = try XCTUnwrap(
            allSubviews(in: panel).compactMap { $0 as? TaskRowCellView }.first {
                $0.accessibilityIdentifier() == "task-row:\(scheduled.id)"
            }
        )
        let dueBtn1 = try XCTUnwrap(
            allSubviews(in: scheduledCell).compactMap { $0 as? DotistPlainButton }.first {
                $0.accessibilityIdentifier() == "task-due:\(scheduled.id)"
            }
        )
        XCTAssertFalse(dueBtn1.isHidden)
        let repeatGlyph1 = try XCTUnwrap(allSubviews(in: dueBtn1).first { $0.accessibilityIdentifier() == "task-repeat-glyph" })
        let reminderGlyph1 = try XCTUnwrap(allSubviews(in: dueBtn1).first { $0.accessibilityIdentifier() == "task-reminder-glyph" })
        XCTAssertFalse(repeatGlyph1.isHidden)
        XCTAssertFalse(reminderGlyph1.isHidden)
        let metaContainer1 = try XCTUnwrap(dueBtn1.superview)
        let rightEdgeInCell1 = scheduledCell.convert(metaContainer1.bounds, from: metaContainer1).maxX
        XCTAssertEqual(rightEdgeInCell1, 348, accuracy: 0.5, "Metadata must remain right-aligned at 348 pt")

        // Row 2: reminder only (no due date)
        let reminderCell = try XCTUnwrap(
            allSubviews(in: panel).compactMap { $0 as? TaskRowCellView }.first {
                $0.accessibilityIdentifier() == "task-row:\(reminderOnly.id)"
            }
        )
        let dueBtn2 = try XCTUnwrap(
            allSubviews(in: reminderCell).compactMap { $0 as? DotistPlainButton }.first {
                $0.accessibilityIdentifier() == "task-due:\(reminderOnly.id)"
            }
        )
        XCTAssertFalse(dueBtn2.isHidden)
        let repeatGlyph2 = try XCTUnwrap(allSubviews(in: dueBtn2).first { $0.accessibilityIdentifier() == "task-repeat-glyph" })
        let reminderGlyph2 = try XCTUnwrap(allSubviews(in: dueBtn2).first { $0.accessibilityIdentifier() == "task-reminder-glyph" })
        XCTAssertTrue(repeatGlyph2.isHidden)
        XCTAssertFalse(reminderGlyph2.isHidden)
        let metaContainer2 = try XCTUnwrap(dueBtn2.superview)
        let rightEdgeInCell2 = reminderCell.convert(metaContainer2.bounds, from: metaContainer2).maxX
        XCTAssertEqual(rightEdgeInCell2, 348, accuracy: 0.5)
    }

    // MARK: - 5. Circular Icon Buttons, Adaptive Due Pill, Repeat Visibility & Overdue Indicators

    func testTaskRowCircularActionButtonsAdaptiveDuePillRepeatVisibilityAndOverdueIndicators() throws {
        let (store, _) = try makeStoreAndModel()
        let cal = Calendar.current
        let now = Date()
        let todayISO = now.dotistDay
        let yesterdayISO = cal.date(byAdding: .day, value: -1, to: now)!.dotistDay
        let tomorrowISO = cal.date(byAdding: .day, value: 1, to: now)!.dotistDay

        let overdueTask = try store.addTask(
            title: "Overdue invoice",
            category: DotistGroup.inboxID,
            dueDate: yesterdayISO
        )
        let expiredReminderTask = try store.addTask(
            title: "Missed call",
            category: DotistGroup.inboxID,
            dueDate: tomorrowISO,
            reminderAt: "\(yesterdayISO)T09:00"
        )
        let repeatTodayTask = try store.addTask(
            title: "Daily standup",
            category: "work",
            dueDate: todayISO,
            repeatRule: TaskRecurrence(frequency: .daily)
        )
        let completionRepeatTask = try store.addTask(
            title: "Water plants",
            category: DotistGroup.inboxID,
            repeatRule: TaskRecurrence(frequency: .daily, interval: 3, anchor: .completion)
        )
        let futureTask = try store.addTask(
            title: "Future milestone",
            category: DotistGroup.inboxID,
            dueDate: tomorrowISO
        )
        let model = try AppModel(store: store)

        // Test in "all" scope first
        let allPanel = MainPanelView(
            model: model,
            state: TaskPanelState(),
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        allPanel.frame = NSRect(x: 0, y: 0, width: 364, height: 520)
        let window = NSWindow(contentRect: allPanel.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = allPanel
        defer { window.makeFirstResponder(nil); window.close() }

        allPanel.layoutSubtreeIfNeeded()
        allPanel.displayIfNeeded()
        _ = renderAppKitView(allPanel, size: allPanel.bounds.size, scale: 1)

        // Check circular action buttons & adaptive dueButton pill on overdue row
        let overdueCell = try XCTUnwrap(
            allSubviews(in: allPanel).compactMap { $0 as? TaskRowCellView }.first {
                $0.accessibilityIdentifier() == "task-row:\(overdueTask.id)"
            }
        )
        let actionButtons = allSubviews(in: overdueCell).compactMap { $0 as? DotistPlainButton }.filter {
            $0.toolTip == model.text("添加子任务") || $0.toolTip == model.text("设置到期日") || $0.toolTip == model.text("删除")
        }
        XCTAssertEqual(actionButtons.count, 3)
        for btn in actionButtons {
            XCTAssertEqual(btn.pressedCornerRadius, 11, "22x22 row action buttons must use circular radius 11")
        }

        // Check group header + button is also circular
        let groupAddBtn = try XCTUnwrap(
            allSubviews(in: allPanel).compactMap { $0 as? DotistPlainButton }.first {
                $0.accessibilityIdentifier() == "group-add:work"
            }
        )
        XCTAssertEqual(groupAddBtn.pressedCornerRadius, 11, "22x22 group header + button must use circular radius 11")

        let overdueDueBtn = try XCTUnwrap(
            allSubviews(in: overdueCell).compactMap { $0 as? DotistPlainButton }.first {
                $0.accessibilityIdentifier() == "task-due:\(overdueTask.id)"
            }
        )
        XCTAssertEqual(overdueDueBtn.feedbackOutset, CGSize(width: 7, height: 2))
        XCTAssertEqual(overdueDueBtn.pressedCornerRadius, 12)
        XCTAssertEqual(overdueDueBtn.feedbackLayer.frame.width, overdueDueBtn.bounds.width + 14, accuracy: 0.5)
        XCTAssertEqual(overdueDueBtn.feedbackLayer.frame.height, overdueDueBtn.bounds.height + 4, accuracy: 0.5)
        let overdueGlyph1 = try XCTUnwrap(allSubviews(in: overdueDueBtn).first { $0.accessibilityIdentifier() == "task-overdue-glyph" })
        XCTAssertTrue(overdueGlyph1.isHidden, "Overdue due date communicates overdue via danger text color without a redundant badge")
        XCTAssertTrue(overdueDueBtn.toolTip?.hasPrefix(model.text("已逾期")) == true)
        let overdueMeta = try XCTUnwrap(overdueDueBtn.superview)
        XCTAssertEqual(overdueCell.convert(overdueMeta.bounds, from: overdueMeta).maxX, 348, accuracy: 0.5)

        // Expired reminder with future due date must also show overdue glyph & "提醒已过期" tooltip
        let expiredCell = try XCTUnwrap(
            allSubviews(in: allPanel).compactMap { $0 as? TaskRowCellView }.first {
                $0.accessibilityIdentifier() == "task-row:\(expiredReminderTask.id)"
            }
        )
        let expiredDueBtn = try XCTUnwrap(
            allSubviews(in: expiredCell).compactMap { $0 as? DotistPlainButton }.first {
                $0.accessibilityIdentifier() == "task-due:\(expiredReminderTask.id)"
            }
        )
        let overdueGlyph2 = try XCTUnwrap(allSubviews(in: expiredDueBtn).first { $0.accessibilityIdentifier() == "task-overdue-glyph" })
        XCTAssertFalse(overdueGlyph2.isHidden, "Expired reminder must show overdue glyph")
        XCTAssertTrue(expiredDueBtn.toolTip?.hasPrefix(model.text("提醒已过期")) == true)

        // Future non-overdue task hides overdue glyph
        let futureCell = try XCTUnwrap(
            allSubviews(in: allPanel).compactMap { $0 as? TaskRowCellView }.first {
                $0.accessibilityIdentifier() == "task-row:\(futureTask.id)"
            }
        )
        let futureDueBtn = try XCTUnwrap(
            allSubviews(in: futureCell).compactMap { $0 as? DotistPlainButton }.first {
                $0.accessibilityIdentifier() == "task-due:\(futureTask.id)"
            }
        )
        let overdueGlyph3 = try XCTUnwrap(allSubviews(in: futureDueBtn).first { $0.accessibilityIdentifier() == "task-overdue-glyph" })
        XCTAssertTrue(overdueGlyph3.isHidden, "Future task must not show overdue glyph")

        // Completion-anchored undated repeat task displays repeat summary text
        let completionRepeatCell = try XCTUnwrap(
            allSubviews(in: allPanel).compactMap { $0 as? TaskRowCellView }.first {
                $0.accessibilityIdentifier() == "task-row:\(completionRepeatTask.id)"
            }
        )
        let completionDueBtn = try XCTUnwrap(
            allSubviews(in: completionRepeatCell).compactMap { $0 as? DotistPlainButton }.first {
                $0.accessibilityIdentifier() == "task-due:\(completionRepeatTask.id)"
            }
        )
        let completionLabel = try XCTUnwrap(allSubviews(in: completionDueBtn).compactMap { $0 as? OpticalTextView }.first)
        XCTAssertFalse(completionLabel.isHidden)
        XCTAssertEqual(completionLabel.title, model.repeatSummary(for: TaskRecurrence(frequency: .daily, interval: 3, anchor: .completion)))

        // In Today view (where hideDue == true), daily repeat task still displays repeat summary ("每天" / "Daily")
        let todayPanel = MainPanelView(
            model: model,
            state: TaskPanelState(scope: "today"),
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        todayPanel.frame = NSRect(x: 0, y: 0, width: 364, height: 420)
        window.contentView = todayPanel
        todayPanel.layoutSubtreeIfNeeded()
        todayPanel.displayIfNeeded()
        _ = renderAppKitView(todayPanel, size: todayPanel.bounds.size, scale: 1)

        let repeatTodayCell = try XCTUnwrap(
            allSubviews(in: todayPanel).compactMap { $0 as? TaskRowCellView }.first {
                $0.accessibilityIdentifier() == "task-row:\(repeatTodayTask.id)"
            }
        )
        let repeatTodayDueBtn = try XCTUnwrap(
            allSubviews(in: repeatTodayCell).compactMap { $0 as? DotistPlainButton }.first {
                $0.accessibilityIdentifier() == "task-due:\(repeatTodayTask.id)"
            }
        )
        let repeatTodayLabel = try XCTUnwrap(allSubviews(in: repeatTodayDueBtn).compactMap { $0 as? OpticalTextView }.first)
        XCTAssertFalse(repeatTodayLabel.isHidden)
        XCTAssertEqual(repeatTodayLabel.title, model.repeatSummary(for: TaskRecurrence(frequency: .daily)))
    }

    func testTaskRowActionOrderKeepsScheduleAlwaysOnRight() throws {
        let (store, _) = try makeStoreAndModel()
        let cal = Calendar.current
        let tomorrowISO = cal.date(byAdding: .day, value: 1, to: Date())!.dotistDay

        let undatedTask = try store.addTask(title: "Undated action order", category: DotistGroup.inboxID)
        let datedTask = try store.addTask(title: "Dated action order", category: DotistGroup.inboxID, dueDate: tomorrowISO)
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

        // Undated row: + -> × -> calendar
        let undatedCell = try XCTUnwrap(
            allSubviews(in: panel).compactMap { $0 as? TaskRowCellView }.first {
                $0.accessibilityIdentifier() == "task-row:\(undatedTask.id)"
            }
        )
        let undatedAdd = try XCTUnwrap(allSubviews(in: undatedCell).compactMap { $0 as? DotistPlainButton }.first {
            $0.toolTip == model.text("添加子任务")
        })
        let undatedDelete = try XCTUnwrap(allSubviews(in: undatedCell).compactMap { $0 as? DotistPlainButton }.first {
            $0.toolTip == model.text("删除")
        })
        let undatedPickDue = try XCTUnwrap(allSubviews(in: undatedCell).compactMap { $0 as? DotistPlainButton }.first {
            $0.toolTip == model.text("设置到期日")
        })
        XCTAssertFalse(undatedAdd.isHidden)
        XCTAssertFalse(undatedDelete.isHidden)
        XCTAssertFalse(undatedPickDue.isHidden)
        XCTAssertLessThan(undatedAdd.frame.minX, undatedDelete.frame.minX, "Undated row must place + before ×")
        XCTAssertLessThan(undatedDelete.frame.minX, undatedPickDue.frame.minX, "Undated row must place × before calendar")

        // Dated row: + -> × -> dueButton (to their right in the row)
        let datedCell = try XCTUnwrap(
            allSubviews(in: panel).compactMap { $0 as? TaskRowCellView }.first {
                $0.accessibilityIdentifier() == "task-row:\(datedTask.id)"
            }
        )
        let datedAdd = try XCTUnwrap(allSubviews(in: datedCell).compactMap { $0 as? DotistPlainButton }.first {
            $0.toolTip == model.text("添加子任务")
        })
        let datedDelete = try XCTUnwrap(allSubviews(in: datedCell).compactMap { $0 as? DotistPlainButton }.first {
            $0.toolTip == model.text("删除")
        })
        let datedPickDue = try XCTUnwrap(allSubviews(in: datedCell).compactMap { $0 as? DotistPlainButton }.first {
            $0.toolTip == model.text("设置到期日")
        })
        let datedDueBtn = try XCTUnwrap(allSubviews(in: datedCell).compactMap { $0 as? DotistPlainButton }.first {
            $0.accessibilityIdentifier() == "task-due:\(datedTask.id)"
        })
        XCTAssertFalse(datedAdd.isHidden)
        XCTAssertFalse(datedDelete.isHidden)
        XCTAssertTrue(datedPickDue.isHidden)
        XCTAssertFalse(datedDueBtn.isHidden)
        XCTAssertLessThan(datedAdd.frame.minX, datedDelete.frame.minX, "Dated row must place + before ×")

        let datedDeleteInCell = datedCell.convert(datedDelete.bounds, from: datedDelete)
        let datedDueInCell = datedCell.convert(datedDueBtn.bounds, from: datedDueBtn)
        XCTAssertLessThan(datedDeleteInCell.minX, datedDueInCell.minX, "Dated row must position dueButton to the right of + and ×")
        XCTAssertLessThanOrEqual(datedDeleteInCell.maxX, datedDueInCell.minX, "Hover actions must sit left of dueButton")
    }

    func testBubbleContentAndFloatingBubbleOverdueAndRepeatIndicators() throws {
        let (store, _) = try makeStoreAndModel(hoverExpand: true)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 10, minute: 0))!

        // Case 1: Future non-overdue task -> dueIsOverdue == false, overdueCount == 0, ink count tint
        _ = try store.addTask(title: "Future task", category: "work", dueDate: "2027-02-12")
        let futureModel = try AppModel(store: store)
        let futureContent = BubbleContent(model: futureModel, now: now, calendar: cal)
        XCTAssertFalse(futureContent.dueIsOverdue)
        XCTAssertEqual(futureContent.overdueCount, 0)
        XCTAssertNil(futureContent.repeatSummary)

        let input = PanelMotionTestEnvironment(area: area)
        let (_, motion) = makeCompactMotion(model: futureModel, input: input)
        let bubbleView = FloatingBubbleView(
            model: futureModel,
            motion: motion,
            details: futureContent,
            groupName: nil,
            contextMenu: { _, _ in }
        )
        let futureCountColor = bubbleView.countTextView.lines.first?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        XCTAssertEqual(futureCountColor, DotistDesign.ink)

        // Case 2: Overdue repeating task -> dueIsOverdue == true, overdueCount == 1, repeatSummary populated, danger count tint
        let overdueRepeat = try store.addTask(
            title: "Pay rent",
            category: DotistGroup.inboxID,
            dueDate: "2026-12-10",
            repeatRule: TaskRecurrence(frequency: .monthly)
        )
        let overdueModel = try AppModel(store: store)
        let overdueContent = BubbleContent(model: overdueModel, now: now, calendar: cal)
        XCTAssertEqual(overdueContent.task?.id, overdueRepeat.id)
        XCTAssertTrue(overdueContent.dueIsOverdue)
        XCTAssertEqual(overdueContent.overdueCount, 1)
        XCTAssertEqual(overdueContent.repeatSummary, overdueModel.repeatSummary(for: TaskRecurrence(frequency: .monthly)))
        XCTAssertGreaterThan(overdueContent.textWidth(language: overdueModel.language), futureContent.textWidth(language: futureModel.language))

        bubbleView.details = overdueContent
        let overdueCountColor = bubbleView.countTextView.lines.first?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        XCTAssertEqual(overdueCountColor, DotistDesign.danger, "Idle bubble count must tint danger when overdue tasks exist")
        XCTAssertTrue(bubbleView.accessibilityLabel()?.contains(overdueModel.text("有 {n} 件已逾期任务").replacingOccurrences(of: "{n}", with: "1")) == true)

        // Pending reminder overrides count tint to accent
        motion.syncReminderState(pendingIDs: [overdueRepeat.id], peekingTaskID: nil)
        let pendingCountColor = bubbleView.countTextView.lines.first?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        XCTAssertEqual(pendingCountColor, DotistDesign.accent, "Pending reminder state takes priority over overdue danger tint")
    }

    func testNotificationCoordinatorSameDayMissedReminderQuietCatchUp() async throws {
        let (store, _) = try makeStoreAndModel()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 12, minute: 0))!

        let quietMissed = try store.addTask(title: "Morning standup", reminderAt: "2026-12-15T09:00")
        let recentDue = try store.addTask(title: "Lunch break", reminderAt: "2026-12-15T11:58")
        let yesterdayMissed = try store.addTask(title: "Yesterday call", reminderAt: "2026-12-14T15:00")

        let scheduler = FakeNotificationScheduler()
        let coordinator = NotificationCoordinator(scheduler: scheduler)
        var triggeredIDs: [String] = []
        coordinator.onReminderTriggered = { triggeredIDs.append($0.id) }

        let settings = try store.settings()
        await coordinator.reconcileNow(
            tasks: try store.listTasks(),
            groups: try store.listGroups(),
            settings: settings,
            localize: { $0 },
            now: now,
            calendar: cal
        )

        XCTAssertEqual(Set(coordinator.pendingReminderTaskIDs), [quietMissed.id, recentDue.id])
        XCTAssertFalse(coordinator.pendingReminderTaskIDs.contains(yesterdayMissed.id))
        XCTAssertEqual(triggeredIDs, [recentDue.id], "Same-day missed reminder >5m ago must land quietly without spamming auto-peek")
        XCTAssertEqual(coordinator.peekingTaskID, recentDue.id)

        // Acknowledging the quiet missed reminder keeps it dismissed on subsequent reconciles today
        coordinator.acknowledgeReminder(taskID: quietMissed.id)
        await coordinator.reconcileNow(
            tasks: try store.listTasks(),
            groups: try store.listGroups(),
            settings: settings,
            localize: { $0 },
            now: now.addingTimeInterval(60),
            calendar: cal
        )
        XCTAssertFalse(coordinator.pendingReminderTaskIDs.contains(quietMissed.id))
    }
}
