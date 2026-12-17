import DotistCore
import Foundation

@MainActor
extension AppModel {
    // MARK: - Single Active Focus Task

    var focusedTask: DotistTask? {
        guard let id = settings.hoverPreviewTaskId, !id.isEmpty else { return nil }
        return tasks.first { $0.id == id && !$0.completed && $0.deletedAt == nil }
    }

    var focusedTaskID: String? { focusedTask?.id }

    func isFocusedTask(_ taskID: String) -> Bool { focusedTaskID == taskID }

    func setFocusedTask(_ taskID: String?) {
        let normalized: String?
        if let taskID,
           tasks.contains(where: { $0.id == taskID && !$0.completed && $0.deletedAt == nil }) {
            normalized = taskID
        } else {
            normalized = nil
        }
        guard settings.hoverPreviewTaskId != normalized else { return }
        setSettingsOptimistically { $0.hoverPreviewTaskId = normalized }
        var patch = DotistSettingsPatch()
        patch.hoverPreviewTaskId = normalized ?? ""
        updateSettings(patch)
    }

    @discardableResult
    func toggleFocusedTask(_ task: DotistTask) -> Bool {
        if isFocusedTask(task.id) {
            setFocusedTask(nil)
            return false
        }
        guard !task.completed, task.deletedAt == nil else { return false }
        setFocusedTask(task.id)
        return true
    }

    func clearStaleFocusedTaskIfNeeded() {
        guard let id = settings.hoverPreviewTaskId, !id.isEmpty else { return }
        guard !tasks.contains(where: { $0.id == id && !$0.completed && $0.deletedAt == nil }) else { return }
        setSettingsOptimistically { $0.hoverPreviewTaskId = nil }
        var patch = DotistSettingsPatch()
        patch.hoverPreviewTaskId = ""
        updateSettings(patch)
    }

    // MARK: - Today Top-3 Priorities & Yesterday Carryover Badges

    enum TodayFocusToggleResult: Equatable {
        case added
        case removed
        case full
        case ineligible
    }

    private func currentRetainedYesterdayFocusIDs(for today: String) -> [String]? {
        guard let retained = retainedYesterdayFocus, retained.day == today else { return nil }
        return retained.ids
    }

    private func captureYesterdayFocusBeforeWritingToday(today: String, now: Date, calendar: Calendar) {
        if retainedYesterdayFocus?.day != today {
            let yesterdayIDs = TodayFocusPolicy.yesterdayFocusTaskIDs(in: tasks, settings: settings, now: now, calendar: calendar)
            retainedYesterdayFocus = (day: today, ids: yesterdayIDs)
        }
    }

    private func dropFromRetainedYesterdayFocus(_ taskID: String, today: String, now: Date, calendar: Calendar) {
        if retainedYesterdayFocus?.day == today {
            retainedYesterdayFocus?.ids.removeAll { $0 == taskID }
        } else {
            let remaining = TodayFocusPolicy.yesterdayFocusTaskIDs(in: tasks, settings: settings, now: now, calendar: calendar)
                .filter { $0 != taskID }
            retainedYesterdayFocus = (day: today, ids: remaining)
        }
        if let stored = settings.todayFocusDate, !stored.isEmpty, stored < today,
           settings.todayFocusTaskIds.contains(taskID) {
            let remaining = settings.todayFocusTaskIds.filter { $0 != taskID }
            setSettingsOptimistically { $0.todayFocusTaskIds = remaining }
            var patch = DotistSettingsPatch()
            patch.todayFocusTaskIds = remaining
            updateSettings(patch)
        }
    }

    func todayFocusTasks(
        groupID: String? = nil,
        tag: String? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [DotistTask] {
        TodayFocusPolicy.activeFocusTasks(in: tasks, settings: settings, groupID: groupID, tag: tag, now: now, calendar: calendar)
    }

    func isTodayFocusTask(_ taskID: String, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        TodayFocusPolicy.activeFocusIDs(in: tasks, settings: settings, now: now, calendar: calendar).contains(taskID)
    }

    func yesterdayFocusTaskIDs(now: Date = Date(), calendar: Calendar = .current) -> Set<String> {
        let today = TodayFocusPolicy.todayDateKey(now: now, calendar: calendar)
        let retained = currentRetainedYesterdayFocusIDs(for: today)
            ?? TodayFocusPolicy.yesterdayFocusTaskIDs(in: tasks, settings: settings, now: now, calendar: calendar)
        let activeFocus = Set(TodayFocusPolicy.activeFocusIDs(in: tasks, settings: settings, now: now, calendar: calendar))
        let openByID = Dictionary(
            uniqueKeysWithValues: tasks
                .filter { !$0.completed && $0.deletedAt == nil }
                .map { ($0.id, $0) }
        )
        return Set(retained.filter { id in
            guard !activeFocus.contains(id), let task = openByID[id] else { return false }
            if let due = task.dueDate, due >= today { return false }
            return true
        })
    }

    func isYesterdayFocusTask(_ taskID: String, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        yesterdayFocusTaskIDs(now: now, calendar: calendar).contains(taskID)
    }

    @discardableResult
    func addToTodayFocus(
        _ task: DotistTask,
        postponeOverdueToToday: Bool = false,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> TodayFocusToggleResult {
        guard !task.completed, task.deletedAt == nil else { return .ineligible }
        let today = TodayFocusPolicy.todayDateKey(now: now, calendar: calendar)
        let current = TodayFocusPolicy.activeFocusIDs(in: tasks, settings: settings, now: now, calendar: calendar)
        if current.contains(task.id) {
            if postponeOverdueToToday, let due = task.dueDate, due < today {
                deferTaskToToday(task, now: now, calendar: calendar)
            }
            return .added
        }
        guard current.count < TodayFocusPolicy.maxCount else { return .full }
        captureYesterdayFocusBeforeWritingToday(today: today, now: now, calendar: calendar)
        retainedYesterdayFocus?.ids.removeAll { $0 == task.id }
        let next = current + [task.id]
        setSettingsOptimistically {
            $0.todayFocusDate = today
            $0.todayFocusTaskIds = next
        }
        var patch = DotistSettingsPatch()
        patch.todayFocusDate = today
        patch.todayFocusTaskIds = next
        updateSettings(patch)
        if postponeOverdueToToday, let due = task.dueDate, due < today {
            deferTaskToToday(task, now: now, calendar: calendar)
        }
        return .added
    }

    func removeFromTodayFocus(_ taskID: String, now: Date = Date(), calendar: Calendar = .current) {
        let today = TodayFocusPolicy.todayDateKey(now: now, calendar: calendar)
        guard settings.todayFocusDate == today else { return }
        let next = TodayFocusPolicy.activeFocusIDs(in: tasks, settings: settings, now: now, calendar: calendar)
            .filter { $0 != taskID }
        guard next != settings.todayFocusTaskIds else { return }
        setSettingsOptimistically { $0.todayFocusTaskIds = next }
        var patch = DotistSettingsPatch()
        patch.todayFocusDate = today
        patch.todayFocusTaskIds = next
        updateSettings(patch)
    }

    @discardableResult
    func toggleTodayFocus(_ task: DotistTask, now: Date = Date(), calendar: Calendar = .current) -> TodayFocusToggleResult {
        if isTodayFocusTask(task.id, now: now, calendar: calendar) {
            removeFromTodayFocus(task.id, now: now, calendar: calendar)
            return .removed
        }
        return addToTodayFocus(task, now: now, calendar: calendar)
    }

    func clearStaleTodayFocusIfNeeded(now: Date = Date(), calendar: Calendar = .current) {
        let today = TodayFocusPolicy.todayDateKey(now: now, calendar: calendar)
        guard settings.todayFocusDate == today else { return }
        let valid = TodayFocusPolicy.activeFocusIDs(in: tasks, settings: settings, now: now, calendar: calendar)
        guard valid != settings.todayFocusTaskIds else { return }
        setSettingsOptimistically { $0.todayFocusTaskIds = valid }
        var patch = DotistSettingsPatch()
        patch.todayFocusDate = today
        patch.todayFocusTaskIds = valid
        updateSettings(patch)
    }

    func deferTaskToToday(_ task: DotistTask, now: Date = Date(), calendar: Calendar = .current, completed: (() -> Void)? = nil) {
        let today = TodayFocusPolicy.todayDateKey(now: now, calendar: calendar)
        dropFromRetainedYesterdayFocus(task.id, today: today, now: now, calendar: calendar)
        let start = task.startDate.map { min($0, today) }
        change(completed: completed) { store in
            _ = try store.setDateRange(task.id, start: start, due: today)
        }
    }

    func deferTasksToToday(_ items: [DotistTask], now: Date = Date(), calendar: Calendar = .current, completed: (() -> Void)? = nil) {
        let today = TodayFocusPolicy.todayDateKey(now: now, calendar: calendar)
        let unique = items.filter { !$0.completed && $0.deletedAt == nil }
        guard !unique.isEmpty else { completed?(); return }
        for task in unique {
            dropFromRetainedYesterdayFocus(task.id, today: today, now: now, calendar: calendar)
        }
        change(sealHistory: true, completed: completed) { store in
            for task in unique {
                let start = task.startDate.map { min($0, today) }
                _ = try store.setDateRange(task.id, start: start, due: today)
            }
        }
    }
}
