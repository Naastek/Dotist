import AppKit
import DotistCore
import Foundation
import MCP
import UserNotifications
import XCTest
@testable import DotistApp

final class FakeNotificationScheduler: NotificationScheduling {
    var onAction: (@MainActor (NotificationActionEvent) -> Void)?
    var shouldPresentSystemBanner: (@MainActor (String?) -> Bool)?

    var authStatus: NotificationAuthStatus = .authorized
    var requestedAuthCount = 0
    var requestAuthResult: NotificationAuthStatus = .authorized
    var pending: [String: ScheduledNotificationPayload] = [:]
    var addedPayloads: [ScheduledNotificationPayload] = []
    var removedPendingIDs: [[String]] = []
    var removedDeliveredIDs: [[String]] = []
    var registeredCategories: [(complete: String, snooze15: String, snooze60: String)] = []

    func authorizationStatus() async -> NotificationAuthStatus {
        authStatus
    }

    func requestAuthorization() async -> NotificationAuthStatus {
        requestedAuthCount += 1
        authStatus = requestAuthResult
        return authStatus
    }

    func pendingRequestIdentifiers() async -> [String] {
        Array(pending.keys).sorted()
    }

    func add(_ request: ScheduledNotificationPayload) async {
        pending[request.id] = request
        addedPayloads.append(request)
    }

    func removePending(identifiers: [String]) {
        removedPendingIDs.append(identifiers)
        for id in identifiers {
            pending.removeValue(forKey: id)
        }
    }

    func removeDelivered(identifiers: [String]) {
        removedDeliveredIDs.append(identifiers)
    }

    func registerCategories(completeTitle: String, snooze15Title: String, snooze60Title: String) {
        registeredCategories.append((completeTitle, snooze15Title, snooze60Title))
    }
}

@MainActor
final class NotificationReconcilerTests: XCTestCase {
    private func makeStore() throws -> TaskStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-notif-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return try TaskStore(databasePath: dir.appendingPathComponent("tasks.sqlite").path)
    }

    private func makeCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return cal
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    func testNotificationPlanRespectsEnabledFlagFiltersAndCapsAt60() throws {
        let store = try makeStore()
        let cal = makeCalendar()
        let now = date(2026, 12, 15, 10, 0, calendar: cal)

        let group = try store.addGroup(name: "工程")
        let futureInbox = try store.addTask(title: "收件箱提醒", category: DotistGroup.inboxID, reminderAt: "2026-12-15T11:30")
        let futureGrouped = try store.addTask(title: "发版检查", category: group.id, reminderAt: "2026-12-15T10:30")
        _ = try store.addTask(title: "过去提醒", category: DotistGroup.inboxID, reminderAt: "2026-12-15T09:00")
        let completedTask = try store.addTask(title: "已完成提醒", category: DotistGroup.inboxID, reminderAt: "2026-12-15T12:00")
        _ = try store.patchTask(id: completedTask.id, completed: true)

        // Disabled -> empty plan
        var disabledSettings = try store.settings()
        disabledSettings.notificationsEnabled = false
        let disabledPlan = NotificationPlan.build(
            tasks: try store.listTasks(),
            groups: try store.listGroups(),
            settings: disabledSettings,
            now: now,
            calendar: cal,
            localize: { $0 }
        )
        XCTAssertTrue(disabledPlan.isEmpty)

        // Enabled -> only future open reminders, chronologically sorted, with group subtitle
        var enabledSettings = disabledSettings
        enabledSettings.notificationsEnabled = true
        enabledSettings.notificationSound = true
        enabledSettings.dailyDigestEnabled = false

        let plan = NotificationPlan.build(
            tasks: try store.listTasks(),
            groups: try store.listGroups(),
            settings: enabledSettings,
            now: now,
            calendar: cal,
            localize: { $0 }
        )
        XCTAssertEqual(plan.map(\.id), ["task:\(futureGrouped.id)", "task:\(futureInbox.id)"])
        XCTAssertEqual(plan[0].title, "发版检查")
        XCTAssertEqual(plan[0].subtitle, "工程")
        XCTAssertEqual(plan[0].body, "10:30 提醒")
        XCTAssertEqual(plan[0].userInfo["task_id"], futureGrouped.id)
        XCTAssertEqual(plan[0].categoryIdentifier, NotificationPlan.taskCategoryID)
        XCTAssertNil(plan[1].subtitle)
        XCTAssertEqual(plan[1].body, "11:30 提醒")

        // Cap at 60 notifications
        for i in 0..<70 {
            let day = 16 + (i / 10)
            let hour = 8 + (i % 10)
            let stamp = String(format: "2026-12-%02dT%02d:00", day, hour)
            _ = try store.addTask(title: "任务 \(i)", category: DotistGroup.inboxID, reminderAt: stamp)
        }
        let capped = NotificationPlan.build(
            tasks: try store.listTasks(),
            groups: try store.listGroups(),
            settings: enabledSettings,
            now: now,
            calendar: cal,
            localize: { $0 }
        )
        XCTAssertEqual(capped.count, NotificationPlan.maxPendingNotifications)
        XCTAssertEqual(capped.first?.id, "task:\(futureGrouped.id)")
    }

    func testNotificationPlanDailyDigestIncludesOnlyDaysWithOpenTasksAfterNow() throws {
        let store = try makeStore()
        let cal = makeCalendar()
        // Now is 2026-12-15 10:00; digest time is 09:00 -> today (12-15) is already past, so starts from 12-16
        let now = date(2026, 12, 15, 10, 0, calendar: cal)

        // Task due on 2026-12-18 -> openCount is 0 on 12-16, 12-17, and 1 on 12-18, 12-19, 12-20, 12-21
        _ = try store.addTask(title: "周五发布", category: DotistGroup.inboxID, dueDate: "2026-12-18")

        var settings = try store.settings()
        settings.notificationsEnabled = true
        settings.dailyDigestEnabled = true
        settings.dailyDigestTime = "09:00"

        let plan = NotificationPlan.build(
            tasks: try store.listTasks(),
            groups: try store.listGroups(),
            settings: settings,
            now: now,
            calendar: cal,
            localize: { $0 }
        )
        XCTAssertEqual(plan.map(\.id), [
            "daily-summary:2026-12-18",
            "daily-summary:2026-12-19",
            "daily-summary:2026-12-20",
            "daily-summary:2026-12-21",
        ])
        XCTAssertEqual(plan.first?.title, "今日待办提醒")
        XCTAssertEqual(plan.first?.body, "今天还有 1 件未完成任务（含逾期）")
        XCTAssertEqual(plan.first?.categoryIdentifier, NotificationPlan.digestCategoryID)
    }

    func testCoordinatorReconcileIsIdempotentAndClearsStaleAndPendingState() async throws {
        let store = try makeStore()
        let cal = makeCalendar()
        let now = date(2026, 12, 15, 10, 0, calendar: cal)
        let scheduler = FakeNotificationScheduler()
        let coordinator = NotificationCoordinator(scheduler: scheduler)

        var patch = DotistSettingsPatch()
        patch.notificationsEnabled = true
        let settings = try store.updateSettings(patch)

        let taskA = try store.addTask(title: "开会", category: DotistGroup.inboxID, reminderAt: "2026-12-15T10:30")
        let taskB = try store.addTask(title: "喝水", category: DotistGroup.inboxID, reminderAt: "2026-12-15T09:58")

        var triggeredIDs: [String] = []
        coordinator.onReminderTriggered = { triggeredIDs.append($0.id) }

        // First reconcile schedules taskA and catches up taskB (within 5-min window)
        await coordinator.reconcileNow(
            tasks: try store.listTasks(),
            groups: try store.listGroups(),
            settings: settings,
            localize: { $0 },
            now: now,
            calendar: cal
        )
        XCTAssertEqual(Set(scheduler.pending.keys), ["task:\(taskA.id)"])
        XCTAssertEqual(scheduler.addedPayloads.count, 1)
        XCTAssertEqual(triggeredIDs, [taskB.id])
        XCTAssertEqual(coordinator.pendingReminderTaskIDs, [taskB.id])
        XCTAssertEqual(coordinator.peekingTaskID, taskB.id)

        // Second reconcile with identical state is a no-op (idempotent)
        await coordinator.reconcileNow(
            tasks: try store.listTasks(),
            groups: try store.listGroups(),
            settings: settings,
            localize: { $0 },
            now: now,
            calendar: cal
        )
        XCTAssertEqual(scheduler.addedPayloads.count, 1)
        XCTAssertTrue(scheduler.removedPendingIDs.isEmpty)
        XCTAssertEqual(triggeredIDs, [taskB.id], "Catch-up reminder must not fire twice for the same timestamp")

        // dismissPeek hides peek while keeping pendingReminderTaskIDs
        coordinator.dismissPeek(taskID: taskB.id)
        XCTAssertNil(coordinator.peekingTaskID)
        XCTAssertEqual(coordinator.pendingReminderTaskIDs, [taskB.id])

        // Updating taskA reminder re-adds updated payload; snoozing taskB into the future clears pendingReminderTaskIDs
        _ = try store.setReminder(taskA.id, at: "2026-12-15T11:00")
        _ = try store.snoozeReminder(taskB.id, minutes: 15, now: now, calendar: cal)
        await coordinator.reconcileNow(
            tasks: try store.listTasks(),
            groups: try store.listGroups(),
            settings: settings,
            localize: { $0 },
            now: now,
            calendar: cal
        )
        XCTAssertEqual(Set(scheduler.pending.keys), ["task:\(taskA.id)", "task:\(taskB.id)"])
        XCTAssertEqual(scheduler.pending["task:\(taskA.id)"]?.body, "11:00 提醒")
        XCTAssertTrue(coordinator.pendingReminderTaskIDs.isEmpty)

        // Completing taskA and clearing taskB removes both from pending
        _ = try store.patchTask(id: taskA.id, completed: true)
        _ = try store.setReminder(taskB.id, at: nil)
        await coordinator.reconcileNow(
            tasks: try store.listTasks(),
            groups: try store.listGroups(),
            settings: settings,
            localize: { $0 },
            now: now,
            calendar: cal
        )
        XCTAssertTrue(scheduler.pending.isEmpty)
        XCTAssertEqual(Set(scheduler.removedPendingIDs.last ?? []), ["task:\(taskA.id)", "task:\(taskB.id)"])
    }

    func testShouldPresentSystemBannerSuppressesDuplicateWhenBubbleVisible() async throws {
        let store = try makeStore()
        let cal = makeCalendar()
        let now = date(2026, 12, 15, 10, 0, calendar: cal)
        let scheduler = FakeNotificationScheduler()
        let coordinator = NotificationCoordinator(scheduler: scheduler)
        let task = try store.addTask(title: "提交报告", category: DotistGroup.inboxID, reminderAt: "2026-12-15T10:30")

        var bubbleVisible = true
        coordinator.isFloatingBubbleVisibleForTask = { $0.id == task.id && bubbleVisible }

        var patch = DotistSettingsPatch()
        patch.notificationsEnabled = true
        patch.notificationsAlwaysSystem = false
        var settings = try store.updateSettings(patch)

        await coordinator.reconcileNow(
            tasks: try store.listTasks(),
            groups: try store.listGroups(),
            settings: settings,
            localize: { $0 },
            now: now,
            calendar: cal
        )

        let callback = try XCTUnwrap(scheduler.shouldPresentSystemBanner)
        XCTAssertFalse(callback(task.id), "Suppress duplicate system banner when bubble is visible and notificationsAlwaysSystem is false")
        XCTAssertTrue(callback(nil), "Daily digest / test notifications without task_id still present")

        bubbleVisible = false
        XCTAssertTrue(callback(task.id), "Present system banner when floating bubble is hidden")

        bubbleVisible = true
        patch.notificationsAlwaysSystem = true
        settings = try store.updateSettings(patch)
        await coordinator.reconcileNow(
            tasks: try store.listTasks(),
            groups: try store.listGroups(),
            settings: settings,
            localize: { $0 },
            now: now,
            calendar: cal
        )
        XCTAssertTrue(callback(task.id), "Always present system banner when notificationsAlwaysSystem is true")
    }

    func testAppModelAutoEnablesNotificationsAndEmitsRepeatNotice() async throws {
        let store = try makeStore()
        let scheduler = FakeNotificationScheduler()
        scheduler.authStatus = .notDetermined
        scheduler.requestAuthResult = .authorized
        let model = try AppModel(store: store, notificationScheduler: scheduler)

        XCTAssertFalse(model.settings.notificationsEnabled)
        let task = try store.addTask(
            title: "每周复盘",
            category: DotistGroup.inboxID,
            dueDate: "2026-12-15",
            repeatRule: TaskRecurrence(frequency: .weekly, interval: 1)
        )
        model.refresh()
        try await Task.sleep(for: .milliseconds(60))

        let reminderDone = expectation(description: "setReminder completed")
        model.setReminder(task, at: "2026-12-15T18:00") {
            reminderDone.fulfill()
        }
        await fulfillment(of: [reminderDone], timeout: 2)
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertTrue(model.settings.notificationsEnabled)
        XCTAssertEqual(scheduler.requestedAuthCount, 1)
        XCTAssertEqual(model.notifications.authStatus, .authorized)

        // Completing a recurring task sets repeatNotice
        let currentTask = try XCTUnwrap(model.tasks.first { $0.id == task.id })
        model.complete(currentTask)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(model.repeatNotice?.title, "每周复盘")
        XCTAssertEqual(model.repeatNotice?.nextDueDate, "2026-12-22")

        // Localized summaries & reminder labels
        XCTAssertEqual(model.repeatSummary(for: TaskRecurrence(frequency: .daily)), model.text("每天"))
        XCTAssertEqual(model.repeatSummary(for: TaskRecurrence(frequency: .weekdays)), model.text("每个工作日"))
        XCTAssertEqual(
            model.repeatSummary(for: TaskRecurrence(frequency: .weekly, interval: 2)),
            model.text("每 {n} 周").replacingOccurrences(of: "{n}", with: "2")
        )
        let cal = makeCalendar()
        let refNow = date(2026, 12, 15, 8, 0, calendar: cal)
        XCTAssertEqual(model.reminderLabel("2026-12-15T09:00", now: refNow, calendar: cal), "\(model.text("今天")) 09:00")
        XCTAssertEqual(model.reminderLabel("2026-12-16T14:30", now: refNow, calendar: cal), "\(model.text("明天")) 14:30")
    }

    func testSettingsNotificationsModuleRendersCleanlyInAllLanguagesAndAppearances() async throws {
        _ = NSApplication.shared
        let store = try makeStore()
        for language in ["zh-CN", "zh-TW", "en", "fr", "de"] {
            for theme in ["light", "dark"] {
                var patch = DotistSettingsPatch()
                patch.language = language
                patch.theme = theme
                patch.notificationsEnabled = true
                patch.dailyDigestEnabled = true
                patch.dailyDigestTime = "09:30"
                _ = try store.updateSettings(patch)

                let scheduler = FakeNotificationScheduler()
                scheduler.authStatus = .authorized
                let model = try AppModel(store: store, notificationScheduler: scheduler)
                let host = SettingsWindowView(
                    model: model,
                    updater: NativeUpdater(model: model),
                    beginShortcutCapture: {},
                    endShortcutCapture: { _, _ in },
                    resetWindowSize: {},
                    initialModule: .notifications
                )
                host.frame = NSRect(x: 0, y: 0, width: 800, height: 540)
                let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: theme == "dark" ? .darkAqua : .aqua)
                host.appearance = window.appearance
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(60))
                host.layoutSubtreeIfNeeded()

                XCTAssertLessThanOrEqual(host.bounds.width, 800.5, "\(language) \(theme)")
                XCTAssertLessThanOrEqual(host.bounds.height, 540.5, "\(language) \(theme)")

                func descendants(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants($0) } }
                let allViews = descendants(host)
                let groups = allViews.compactMap { $0 as? SettingsGroupView }
                XCTAssertEqual(groups.count, 3, "Notifications module must render 3 section cards: \(language) \(theme)")

                let picker = try XCTUnwrap(allViews.compactMap { $0 as? NSDatePicker }.first)
                let pickerFrame = host.convert(picker.bounds, from: picker)
                XCTAssertLessThanOrEqual(pickerFrame.maxX, host.bounds.maxX - 26, "Time picker overflow: \(language) \(theme)")
                XCTAssertGreaterThanOrEqual(pickerFrame.minX, 240)

                let testBtn = try XCTUnwrap(allViews.compactMap { $0 as? NSButton }.first {
                    $0.accessibilityIdentifier() == "settings-notifications-test"
                })
                let btnFrame = host.convert(testBtn.bounds, from: testBtn)
                XCTAssertLessThanOrEqual(btnFrame.maxX, host.bounds.maxX - 26, "Test button overflow: \(language) \(theme)")

                let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                XCTAssertGreaterThan(png.count, 1000)
                window.close()
            }
        }
    }

    func testMCPReminderAndRepeatToolsRoundTrip() async throws {
        let store = try makeStore()
        let tools = DotistMCPTools(store: store, focus: { _ in XCTFail("Reminder/repeat tools must not steal focus") })

        // Create task with reminder_at and repeat_rule via add_tasks
        let added = await tools.call("add_tasks", [
            "category": "inbox",
            "tasks": [[
                "title": "每日站会",
                "due_date": "2026-12-15",
                "reminder_at": "2026-12-15T09:30",
                "repeat_rule": ["frequency": "weekdays", "interval": 1],
            ]],
        ])
        XCTAssertNotEqual(added.isError, true)
        let created = try XCTUnwrap(store.listTasks().first)
        XCTAssertEqual(created.reminderAt, "2026-12-15T09:30")
        XCTAssertEqual(created.parsedRepeat?.frequency, .weekdays)

        // Update and clear reminder via set_task_reminder
        let updatedRem = await tools.call("set_task_reminder", ["id": .string(created.id), "reminder_at": "2026-12-15T10:15"])
        XCTAssertNotEqual(updatedRem.isError, true)
        XCTAssertEqual(try store.listTasks().first?.reminderAt, "2026-12-15T10:15")

        let clearedRem = await tools.call("set_task_reminder", ["id": .string(created.id), "reminder_at": .null])
        XCTAssertNotEqual(clearedRem.isError, true)
        XCTAssertNil(try store.listTasks().first?.reminderAt)

        // Update and clear repeat via set_task_repeat
        let updatedRep = await tools.call("set_task_repeat", [
            "id": .string(created.id),
            "repeat_rule": ["frequency": "monthly", "interval": 2, "day_of_month": 15, "end_date": "2027-06-15"],
        ])
        XCTAssertNotEqual(updatedRep.isError, true)
        let afterRep = try XCTUnwrap(store.listTasks().first?.parsedRepeat)
        XCTAssertEqual(afterRep.frequency, .monthly)
        XCTAssertEqual(afterRep.interval, 2)
        XCTAssertEqual(afterRep.dayOfMonth, 15)
        XCTAssertEqual(afterRep.endDate, "2027-06-15")

        // Unknown repeat_rule property rejected strictly
        let badProp = await tools.call("set_task_repeat", [
            "id": .string(created.id),
            "repeat_rule": ["frequency": "daily", "unknown_field": true],
        ])
        XCTAssertEqual(badProp.isError, true)

        let clearedRep = await tools.call("set_task_repeat", ["id": .string(created.id), "repeat_rule": .null])
        XCTAssertNotEqual(clearedRep.isError, true)
        XCTAssertNil(try store.listTasks().first?.repeatRule)
    }
}
