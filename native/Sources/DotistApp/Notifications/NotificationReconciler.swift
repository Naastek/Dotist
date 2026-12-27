import AppKit
import Combine
import DotistCore
import Foundation

enum NotificationPlan {
    static let maxPendingNotifications = 60
    static let taskCategoryID = SystemNotificationScheduler.taskCategoryID
    static let digestCategoryID = SystemNotificationScheduler.digestCategoryID
    static let taskIDPrefix = "task:"
    static let digestIDPrefix = "daily-summary:"

    static func isManagedIdentifier(_ identifier: String) -> Bool {
        identifier.hasPrefix(taskIDPrefix) || identifier.hasPrefix(digestIDPrefix)
    }

    static func build(
        tasks: [DotistTask],
        groups: [DotistGroup],
        settings: DotistSettings,
        now: Date = Date(),
        calendar: Calendar = .current,
        localize: (String) -> String
    ) -> [ScheduledNotificationPayload] {
        guard settings.notificationsEnabled else { return [] }

        let groupsByID = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        var scheduled: [(fireDate: Date, payload: ScheduledNotificationPayload)] = []

        for task in tasks where !task.completed && task.deletedAt == nil {
            guard let reminder = task.parsedReminder,
                  let fireDate = reminder.fireDate(in: calendar),
                  fireDate > now else { continue }
            let subtitle: String? = (task.category == DotistGroup.inboxID) ? nil : groupsByID[task.category]?.name
            let title = task.title.isEmpty ? localize("未命名任务") : task.title
            let body = localize("{time} 提醒").replacingOccurrences(of: "{time}", with: reminder.timeString)
            let payload = ScheduledNotificationPayload(
                id: taskIDPrefix + task.id,
                title: title,
                subtitle: subtitle,
                body: body,
                fireDateComponents: reminder.dateComponents(),
                sound: settings.notificationSound,
                categoryIdentifier: taskCategoryID,
                userInfo: ["task_id": task.id]
            )
            scheduled.append((fireDate, payload))
        }

        if settings.dailyDigestEnabled, let (hour, minute) = parseHHMM(settings.dailyDigestTime) {
            var civil = Calendar(identifier: .gregorian)
            civil.timeZone = calendar.timeZone
            civil.firstWeekday = calendar.firstWeekday
            civil.minimumDaysInFirstWeek = calendar.minimumDaysInFirstWeek

            let startOfToday = civil.startOfDay(for: now)
            for offset in 0..<7 {
                guard let dayStart = civil.date(byAdding: .day, value: offset, to: startOfToday) else { continue }
                let dayParts = civil.dateComponents([.year, .month, .day], from: dayStart)
                guard let year = dayParts.year, let month = dayParts.month, let day = dayParts.day else { continue }

                let fireComponents = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
                guard let fireDate = civil.date(from: fireComponents), fireDate > now else { continue }
                guard let dayNoon = civil.date(from: DateComponents(year: year, month: month, day: day, hour: 12, minute: 0)) else { continue }

                let openCount = TaskFiltering(tasks, now: dayNoon, calendar: civil).todaySections().openCount
                guard openCount > 0 else { continue }

                let dayString = String(format: "%04d-%02d-%02d", year, month, day)
                let body = localize("今天还有 {n} 件未完成任务（含逾期）").replacingOccurrences(of: "{n}", with: "\(openCount)")
                let payload = ScheduledNotificationPayload(
                    id: digestIDPrefix + dayString,
                    title: localize("今日待办提醒"),
                    subtitle: nil,
                    body: body,
                    fireDateComponents: fireComponents,
                    sound: settings.notificationSound,
                    categoryIdentifier: digestCategoryID,
                    userInfo: ["digest_day": dayString]
                )
                scheduled.append((fireDate, payload))
            }
        }

        scheduled.sort { lhs, rhs in
            if lhs.fireDate != rhs.fireDate { return lhs.fireDate < rhs.fireDate }
            return lhs.payload.id < rhs.payload.id
        }

        return Array(scheduled.prefix(maxPendingNotifications).map(\.payload))
    }

    static func parseHHMM(_ raw: String) -> (hour: Int, minute: Int)? {
        TaskReminder.parseTimeHHMM(raw)
    }
}

@MainActor
final class NotificationCoordinator: ObservableObject {
    static let catchUpWindowSeconds: TimeInterval = 300

    @Published private(set) var authStatus: NotificationAuthStatus = .notDetermined
    @Published private(set) var pendingReminderTaskIDs: [String] = []
    @Published private(set) var peekingTaskID: String? = nil

    var onReminderTriggered: ((DotistTask) -> Void)?
    var isFloatingBubbleVisibleForTask: ((DotistTask) -> Bool)?
    var onAction: ((NotificationActionEvent) -> Void)?

    private let scheduler: any NotificationScheduling
    private var latestTasks: [DotistTask] = []
    private var latestSettings: DotistSettings?
    private var latestCalendar: Calendar = .current
    private var firedReminderKeys: [String: Date] = [:]
    private var nextReminderTimer: Timer?
    private var reconcileTask: Task<Void, Never>?
    private var testReminderTask: Task<Void, Never>?
    private var reconcileGeneration: UInt64 = 0
    private var lastScheduledPayloads: [String: ScheduledNotificationPayload] = [:]
    private var lastRegisteredCategoryTitles: (complete: String, snooze15: String, snooze60: String)?

    init(scheduler: any NotificationScheduling = SystemNotificationScheduler()) {
        self.scheduler = scheduler
        scheduler.onAction = { [weak self] event in
            self?.onAction?(event)
        }
        scheduler.shouldPresentSystemBanner = { [weak self] taskID in
            self?.shouldPresentBanner(forTaskID: taskID) ?? true
        }
    }

    isolated deinit {
        nextReminderTimer?.invalidate()
        reconcileTask?.cancel()
        testReminderTask?.cancel()
    }

    func shouldPresentBanner(forTaskID taskID: String?) -> Bool {
        if latestSettings?.notificationsAlwaysSystem == true {
            return true
        }
        guard let taskID,
              let task = latestTasks.first(where: { $0.id == taskID }) else {
            return true
        }
        if isFloatingBubbleVisibleForTask?(task) == true {
            return false
        }
        return true
    }

    func reconcile(
        tasks: [DotistTask],
        groups: [DotistGroup],
        settings: DotistSettings,
        localize: (String) -> String,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        let prepared = prepareReconcile(
            tasks: tasks,
            groups: groups,
            settings: settings,
            localize: localize,
            now: now,
            calendar: calendar
        )
        reconcileTask?.cancel()
        reconcileTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.syncScheduler(prepared)
        }
    }

    func reconcileNow(
        tasks: [DotistTask],
        groups: [DotistGroup],
        settings: DotistSettings,
        localize: (String) -> String,
        now: Date = Date(),
        calendar: Calendar = .current
    ) async {
        reconcileTask?.cancel()
        reconcileTask = nil
        let prepared = prepareReconcile(
            tasks: tasks,
            groups: groups,
            settings: settings,
            localize: localize,
            now: now,
            calendar: calendar
        )
        await syncScheduler(prepared)
    }

    private struct PreparedReconcile {
        let generation: UInt64
        let desired: [ScheduledNotificationPayload]
        let completeTitle: String
        let snooze15Title: String
        let snooze60Title: String
    }

    private func prepareReconcile(
        tasks: [DotistTask],
        groups: [DotistGroup],
        settings: DotistSettings,
        localize: (String) -> String,
        now: Date,
        calendar: Calendar
    ) -> PreparedReconcile {
        latestTasks = tasks
        latestSettings = settings
        latestCalendar = calendar

        prunePendingReminders(tasks: tasks, now: now, calendar: calendar)
        handleDueReminders(tasks: tasks, groups: groups, settings: settings, now: now, calendar: calendar)
        scheduleNextReminderTimer(tasks: tasks, settings: settings, now: now, calendar: calendar)

        let desired = NotificationPlan.build(
            tasks: tasks,
            groups: groups,
            settings: settings,
            now: now,
            calendar: calendar,
            localize: localize
        )

        reconcileGeneration &+= 1
        return PreparedReconcile(
            generation: reconcileGeneration,
            desired: desired,
            completeTitle: localize("完成"),
            snooze15Title: localize("推迟 15 分钟"),
            snooze60Title: localize("推迟 1 小时")
        )
    }

    private func syncScheduler(_ prepared: PreparedReconcile) async {
        let nextTitles = (prepared.completeTitle, prepared.snooze15Title, prepared.snooze60Title)
        if lastRegisteredCategoryTitles.map({ $0 != nextTitles }) ?? true {
            scheduler.registerCategories(
                completeTitle: prepared.completeTitle,
                snooze15Title: prepared.snooze15Title,
                snooze60Title: prepared.snooze60Title
            )
            lastRegisteredCategoryTitles = nextTitles
        }
        let currentIDs = await scheduler.pendingRequestIdentifiers()
        guard !Task.isCancelled, prepared.generation == reconcileGeneration else { return }

        let currentSet = Set(currentIDs)
        let desiredIDs = Set(prepared.desired.map(\.id))
        let staleIDs = currentIDs.filter { NotificationPlan.isManagedIdentifier($0) && !desiredIDs.contains($0) }
        if !staleIDs.isEmpty {
            scheduler.removePending(identifiers: staleIDs)
            scheduler.removeDelivered(identifiers: staleIDs)
        }

        lastScheduledPayloads = lastScheduledPayloads.filter { desiredIDs.contains($0.key) }

        for payload in prepared.desired {
            guard !Task.isCancelled, prepared.generation == reconcileGeneration else { return }
            if currentSet.contains(payload.id), lastScheduledPayloads[payload.id] == payload {
                continue
            }
            await scheduler.add(payload)
            lastScheduledPayloads[payload.id] = payload
        }
    }

    private func prunePendingReminders(tasks: [DotistTask], now: Date, calendar: Calendar) {
        let tasksByID = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
        let nextPending = pendingReminderTaskIDs.filter { taskID in
            guard let task = tasksByID[taskID],
                  !task.completed,
                  task.deletedAt == nil,
                  let reminder = task.parsedReminder,
                  let fireDate = reminder.fireDate(in: calendar),
                  fireDate <= now else {
                return false
            }
            return true
        }
        if nextPending != pendingReminderTaskIDs {
            pendingReminderTaskIDs = nextPending
        }
        if let peeking = peekingTaskID, !nextPending.contains(peeking) {
            peekingTaskID = nil
        }
    }

    func handleDueReminders(
        tasks: [DotistTask],
        groups: [DotistGroup],
        settings: DotistSettings,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        _ = groups
        guard settings.notificationsEnabled else { return }

        let todayISO = TaskRecurrence.civilDateString(for: now, calendar: calendar)
        let startOfToday = calendar.startOfDay(for: now)
        let pruneCutoff = min(startOfToday, now.addingTimeInterval(-(Self.catchUpWindowSeconds * 2)))
        firedReminderKeys = firedReminderKeys.filter { $0.value >= pruneCutoff }

        let windowStart = now.addingTimeInterval(-Self.catchUpWindowSeconds)
        var due: [(fireDate: Date, reminderRaw: String, task: DotistTask, shouldPeek: Bool)] = []
        for task in tasks where !task.completed && task.deletedAt == nil {
            guard let reminder = task.parsedReminder,
                  let fireDate = reminder.fireDate(in: calendar),
                  fireDate <= now else { continue }
            let withinCatchUpWindow = fireDate >= windowStart
            let isSameDayMissed = reminder.date == todayISO
            guard withinCatchUpWindow || isSameDayMissed else { continue }
            due.append((fireDate, reminder.rawValue, task, withinCatchUpWindow))
        }
        due.sort { lhs, rhs in
            if lhs.fireDate != rhs.fireDate { return lhs.fireDate < rhs.fireDate }
            return lhs.task.id < rhs.task.id
        }

        for entry in due {
            let key = "\(entry.task.id)|\(entry.reminderRaw)"
            guard firedReminderKeys[key] == nil else { continue }
            firedReminderKeys[key] = entry.fireDate
            if !pendingReminderTaskIDs.contains(entry.task.id) {
                pendingReminderTaskIDs.append(entry.task.id)
            }
            if entry.shouldPeek {
                peekingTaskID = entry.task.id
                onReminderTriggered?(entry.task)
            }
        }
    }

    private func scheduleNextReminderTimer(
        tasks: [DotistTask],
        settings: DotistSettings,
        now: Date,
        calendar: Calendar
    ) {
        nextReminderTimer?.invalidate()
        nextReminderTimer = nil
        guard settings.notificationsEnabled else { return }

        var earliest: Date?
        for task in tasks where !task.completed && task.deletedAt == nil {
            guard let reminder = task.parsedReminder,
                  let fireDate = reminder.fireDate(in: calendar),
                  fireDate > now else { continue }
            if let current = earliest {
                if fireDate < current { earliest = fireDate }
            } else {
                earliest = fireDate
            }
        }

        guard let targetDate = earliest else { return }
        let interval = max(0.25, targetDate.timeIntervalSince(now))
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let settings = self.latestSettings else { return }
                let firedNow = Date()
                self.handleDueReminders(
                    tasks: self.latestTasks,
                    groups: [],
                    settings: settings,
                    now: firedNow,
                    calendar: self.latestCalendar
                )
                self.scheduleNextReminderTimer(
                    tasks: self.latestTasks,
                    settings: settings,
                    now: firedNow,
                    calendar: self.latestCalendar
                )
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        nextReminderTimer = timer
    }

    func triggerTestReminder(task: DotistTask?, sound: Bool, localize: @escaping (String) -> String) {
        let title = task?.title.isEmpty == false ? task!.title : localize("测试提醒")
        let body = localize("Dotist 通知工作正常。")
        let fireDate = Date().addingTimeInterval(1)
        let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fireDate)
        var info = task.map { ["task_id": $0.id] } ?? [:]
        info["dotist_test"] = "1"
        let payload = ScheduledNotificationPayload(
            id: "dotist-test-\(UUID().uuidString)",
            title: title,
            subtitle: nil,
            body: body,
            fireDateComponents: components,
            fireAfterSeconds: 1.0,
            sound: sound,
            categoryIdentifier: task != nil ? NotificationPlan.taskCategoryID : NotificationPlan.digestCategoryID,
            userInfo: info
        )
        let completeTitle = localize("完成")
        let snooze15Title = localize("推迟 15 分钟")
        let snooze60Title = localize("推迟 1 小时")

        testReminderTask?.cancel()
        testReminderTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let status = await self.requestAuthorizationIfNeeded()
            if status == .authorized {
                if self.lastRegisteredCategoryTitles == nil {
                    self.scheduler.registerCategories(
                        completeTitle: completeTitle,
                        snooze15Title: snooze15Title,
                        snooze60Title: snooze60Title
                    )
                    self.lastRegisteredCategoryTitles = (completeTitle, snooze15Title, snooze60Title)
                }
                await self.scheduler.add(payload)
            }
        }

        let previewTask = task ?? Self.makeSyntheticTestTask(title: title)
        onReminderTriggered?(previewTask)
    }

    func dismissPeek(taskID: String) {
        if peekingTaskID == taskID {
            peekingTaskID = nil
        }
    }

    func acknowledgeReminder(taskID: String) {
        pendingReminderTaskIDs.removeAll { $0 == taskID }
        if peekingTaskID == taskID {
            peekingTaskID = nil
        }
        scheduler.removeDelivered(identifiers: [NotificationPlan.taskIDPrefix + taskID])
    }

    func refreshAuthorizationStatus() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.authStatus = await self.scheduler.authorizationStatus()
        }
    }

    @discardableResult
    func requestAuthorizationIfNeeded() async -> NotificationAuthStatus {
        let current = await scheduler.authorizationStatus()
        authStatus = current
        if current == .notDetermined {
            let updated = await scheduler.requestAuthorization()
            authStatus = updated
            return updated
        }
        return current
    }

    func openSystemNotificationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    private static func makeSyntheticTestTask(title: String) -> DotistTask {
        let stamp = ISO8601DateFormatter().string(from: Date())
        return DotistTask(
            id: "dotist-test-preview",
            title: title,
            category: DotistGroup.inboxID,
            createdAt: stamp,
            updatedAt: stamp
        )
    }
}
