import AppKit
import Combine
import DotistCore
import Foundation
import GRDB
import ServiceManagement

@MainActor
final class AppModel: ObservableObject {
    struct UndoEntry { let id: String; let title: String; let group: Bool }
    @Published private(set) var tasks: [DotistTask] { didSet { invalidateDateFilters() } }
    /// Rendering asks for the same per-group filters on every frame of a drag.
    private struct FilterKey: Hashable {
        let scope: String
        let agenda: TodayKey
        let range: TaskDateRange?
        let completed: Bool
        let firstWeekday: Int
    }
    private var filterCache: [FilterKey: TaskFilterResult] = [:]
    private struct TodayKey: Hashable {
        let groupID: String?
        let tag: String?
        let dayStart: Date
        let timeZone: TimeZone
    }
    private var todayCache: [TodayKey: TaskTodaySections] = [:]
    @Published private(set) var groups: [DotistGroup]
    @Published private(set) var settings: DotistSettings {
        didSet {
            DotistDesign.fontPreferences = settings.fontPreferences
            DotistDesign.accentPreference = DotistAccentColor(rawValueOrDefault: settings.accentColor)
        }
    }
    @Published private(set) var tagDescription: DotistTagDescription
    @Published private(set) var activeTag: String?
    @Published private var taggedTasks: [DotistTask] = []
    @Published var error: String?
    @Published var busy = false
    @Published var expanded: Set<String> = []
    @Published var folded: Set<String> = []
    @Published private(set) var dragId: String?
    @Published private(set) var dragScope: String?
    @Published var focusId: String?
    @Published var focusNavigation = 0
    @Published var gotoGroup: String?
    @Published var undo: UndoEntry?
    @Published var repeatNotice: (id: UUID, title: String, nextDueDate: String)? = nil
    @Published var canUndoAction = false
    @Published var canRedoAction = false
    @Published var canUndoAgentAction = false
    var undoEntries: [TaskHistoryEntry] = []
    var redoEntries: [TaskHistoryEntry] = []
    var pendingAgentHistory: [(patch: TaskMutationPatch, label: String?)] = []
    var undoHistory: [TaskMutationPatch] { undoEntries.map(\.patch) }
    var redoHistory: [TaskMutationPatch] { redoEntries.map(\.patch) }
    var historyGroupDelay: TimeInterval = 0.8
    var historyClock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var historyActionInFlight = false
    @Published var scope = "all"
    @Published var scopeNavigation = 0
    @Published private(set) var launchAtLogin: Bool
    let databasePath: String
    let core: TaskStore
    let mcp: MCPService
    let notifications: NotificationCoordinator
    private let queue = DispatchQueue(label: "dev.dotist.native.store", qos: .userInitiated)
    private var observation: (any DatabaseCancellable)?
    private var pendingSnapshot: TaskSnapshot?
    private var appliedWriteSequence: UInt64 = 0
    private var groupsByID: [String: DotistGroup] = [:]
    private var hierarchy = TaskHierarchy([])
    private var childrenByParent: [String: [DotistTask]] = [:]
    private var tagsByID: [String: DotistTaskTags] = [:]
    private var roots: [DotistTask] = []
    private var remaining = 0
    private var next: DotistTask?
    private var sortedTags: [DotistTagCount] = []
    private var pendingChanges = 0
    private var dictionary: [String: [String: String]] = [:]
    private var dateFilterObservers = Set<AnyCancellable>()
    /// Retains unfinished yesterday focus task IDs for the current civil day once
    /// today's focus list begins being populated so cherry-picking never drops siblings.
    private var retainedYesterdayFocus: (day: String, ids: [String])? = nil

    init(store: TaskStore? = nil, notificationScheduler: (any NotificationScheduling)? = nil) throws {
        core = try store ?? TaskStore()
        mcp = MCPService(store: core)
        notifications = NotificationCoordinator(scheduler: notificationScheduler ?? SystemNotificationScheduler())
        let snapshot = try core.snapshot()
        tasks = snapshot.tasks
        groups = snapshot.groups
        let loadedSettings = try core.settings()
        settings = loadedSettings
        tagDescription = snapshot.tags
        databasePath = try core.databasePath()
        launchAtLogin = SMAppService.mainApp.status == .enabled
        DotistDesign.accentPreference = DotistAccentColor(rawValueOrDefault: loadedSettings.accentColor)
        scope = loadedSettings.defaultFilter
        if let url = AppResources.url(forResource: "locales", withExtension: "json"),
           let data = try? Data(contentsOf: url) {
            dictionary = (try? JSONDecoder().decode([String: [String: String]].self, from: data)) ?? [:]
        }
        if let url = AppResources.url(forResource: "native-locales", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let extra = try? JSONDecoder().decode([String: [String: String]].self, from: data) {
            for (language, values) in extra { dictionary[language, default: [:]].merge(values) { _, new in new } }
        }
        DotistDesign.fontPreferences = settings.fontPreferences
        rebuildIndexes()
        clearStaleFocusedTaskIfNeeded()
        clearStaleTodayFocusIfNeeded()
        reconcileNotifications()
        notifications.refreshAuthorizationStatus()
        // A stationary panel must recompute relative filters at midnight and
        // when the system changes its time zone or calendar preferences.
        Self.civilDateChanges().sink { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.invalidateDateFilters()
                self?.reconcileNotifications()
                self?.objectWillChange.send()
            }
        }.store(in: &dateFilterObservers)
        observation = core.observeVersioned(onError: { [weak self] error in
            Task { @MainActor in self?.error = error.localizedDescription }
        }, onChange: { [weak self] snapshot, sequence in
            MainActor.assumeIsolated { self?.apply(snapshot, writeSequence: sequence) }
        })
        mcp.onMutation = { [weak self] patch, toolName in
            self?.recordAgentHistory(patch, label: toolName)
        }
    }

    deinit { observation?.cancel() }

    var language: String {
        let setting = settings.language
        let code = setting == "system" ? (Locale.preferredLanguages.first ?? "en") : setting
        let lower = code.lowercased()
        if lower.hasPrefix("zh") { return "zh-CN" }
        if lower.hasPrefix("fr") { return "fr" }
        return "en"
    }

    func text(_ source: String) -> String { dictionary[language]?[source] ?? source }
    func todayCountLabel(_ count: Int) -> String {
        text("今天还有 {n} 件未完成任务（含逾期）").replacingOccurrences(of: "{n}", with: "\(count)")
    }

    static func civilDateChanges() -> Publishers.MergeMany<NotificationCenter.Publisher> {
        let dateChanges = [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange,
                           .NSSystemClockDidChange, NSLocale.currentLocaleDidChangeNotification]
            .map { NotificationCenter.default.publisher(for: $0) }
        let wake = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
        return Publishers.MergeMany(dateChanges + [wake])
    }
    func dueLabel(_ value: String) -> String {
        guard let date = Date.dotistDay(value) else { return value }
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: Date()), to: calendar.startOfDay(for: date)).day ?? 0
        if days == -1 { return text("昨天") }
        if days == 0 { return text("今天") }
        if days == 1 { return text("明天") }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: language)
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: Date())
        formatter.setLocalizedDateFormatFromTemplate(days > 1 && days <= 6 ? "EEE" : sameYear ? "MMMd" : "yyyyMMMd")
        return formatter.string(from: date)
    }

    /// Formats a custom calendar date or date-range filter unambiguously using native locale rules,
    /// avoiding confusing mixed labels like "12月1日 – 周五" when one endpoint falls within the next 6 days.
    func dateRangeLabel(start: String, end: String, now: Date = Date()) -> String {
        guard let startDate = Date.dotistDay(start) else { return start == end ? start : "\(start) – \(end)" }
        let endDate = Date.dotistDay(end) ?? startDate
        let calendar = Calendar.current
        let currentYear = calendar.component(.year, from: now)

        if start == end {
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: startDate)).day ?? 0
            if days == -1 { return text("昨天") }
            if days == 0 { return text("今天") }
            if days == 1 { return text("明天") }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: language)
            let sameYear = calendar.component(.year, from: startDate) == currentYear
            formatter.setLocalizedDateFormatFromTemplate(sameYear ? "MMMd" : "yyyyMMMd")
            return formatter.string(from: startDate)
        }

        let low = min(startDate, endDate)
        let high = max(startDate, endDate)
        let sameYearAsNow = calendar.component(.year, from: low) == currentYear
            && calendar.component(.year, from: high) == currentYear
        let interval = DateIntervalFormatter()
        interval.locale = Locale(identifier: language)
        interval.dateTemplate = sameYearAsNow ? "MMMd" : "yyyyMMMd"
        return interval.string(from: low, to: high)
    }
    func group(for task: DotistTask) -> DotistGroup? { task.category == DotistGroup.inboxID ? nil : groupsByID[task.category] }
    var visibleGroups: [DotistGroup] {
        groups.filter { $0.id != DotistGroup.inboxID }.sorted {
            $0.position == $1.position ? $0.id < $1.id : $0.position < $1.position
        }
    }
    /// Root rows for the unheaded section in All; descendants are rendered with their parent.
    var ungroupedTasks: [DotistTask] { ordered(displayTasks.filter { $0.category == DotistGroup.inboxID && $0.parentId == nil }) }
    func groupDisplayName(_ id: String?) -> String {
        guard let id, id != DotistGroup.inboxID else { return text("无分组") }
        return groupsByID[id]?.name ?? text("无分组")
    }
    /// The composer uses All for its implicit inbox; other surfaces keep No Group.
    func composerGroupDisplayName(_ id: String?) -> String {
        guard let id, id != DotistGroup.inboxID else { return text("全部") }
        return groupDisplayName(id)
    }
    func themeColor(forGroup id: String?) -> DotistGroupColor {
        let fallback = DotistGroupColor(rawValue: settings.allColor)
        guard let id, let group = groupsByID[id] else { return fallback }
        let color = DotistGroupColor(rawValue: group.color)
        return color == .none ? fallback : color
    }
    func activeGroupNavigation(_ id: String) { gotoGroup = id; scopeNavigation += 1 }
    func children(of task: DotistTask) -> [DotistTask] { childrenByParent[task.id] ?? [] }
    func depth(of task: DotistTask) -> Int { depth(of: task.id) }
    func depth(of id: String) -> Int { hierarchy.depth(of: id) }
    func descendants(of task: DotistTask) -> [DotistTask] { descendants(of: task.id) }
    func descendants(of id: String) -> [DotistTask] { hierarchy.descendants(of: id) }
    func subtreeHeight(of task: DotistTask) -> Int { hierarchy.subtreeHeight(of: task.id) }
    func progress(of task: DotistTask) -> (done: Int, total: Int) {
        let children = children(of: task)
        return (children.filter(\.completed).count, children.count)
    }
    var displayTasks: [DotistTask] { activeTag == nil ? tasks : taggedTasks }
    var tagCounts: [DotistTagCount] { sortedTags }
    var orderedTagCounts: [DotistTagCount] { TaskTags.orderedCounts(sortedTags, order: settings.tagOrder) }
    func visibleChildren(of task: DotistTask) -> [DotistTask] { children(of: task) }
    func tags(for task: DotistTask) -> DotistTaskTags? { tagsByID[task.id] }
    var topLevelTasks: [DotistTask] { roots }
    var remainingCount: Int { remaining }
    var nextTask: DotistTask? { next }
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
        settings.hoverPreviewTaskId = normalized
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
    private func clearStaleFocusedTaskIfNeeded() {
        guard let id = settings.hoverPreviewTaskId, !id.isEmpty else { return }
        guard !tasks.contains(where: { $0.id == id && !$0.completed && $0.deletedAt == nil }) else { return }
        settings.hoverPreviewTaskId = nil
        var patch = DotistSettingsPatch()
        patch.hoverPreviewTaskId = ""
        updateSettings(patch)
    }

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
            settings.todayFocusTaskIds = remaining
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
        settings.todayFocusDate = today
        settings.todayFocusTaskIds = next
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
        settings.todayFocusTaskIds = next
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

    private func clearStaleTodayFocusIfNeeded(now: Date = Date(), calendar: Calendar = .current) {
        let today = TodayFocusPolicy.todayDateKey(now: now, calendar: calendar)
        guard settings.todayFocusDate == today else { return }
        let valid = TodayFocusPolicy.activeFocusIDs(in: tasks, settings: settings, now: now, calendar: calendar)
        guard valid != settings.todayFocusTaskIds else { return }
        settings.todayFocusTaskIds = valid
        var patch = DotistSettingsPatch()
        patch.todayFocusDate = today
        patch.todayFocusTaskIds = valid
        updateSettings(patch)
    }

    func morningCarryoverItems(
        groupID: String? = nil,
        tag: String? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [MorningCarryoverItem] {
        let today = TodayFocusPolicy.todayDateKey(now: now, calendar: calendar)
        let retained = currentRetainedYesterdayFocusIDs(for: today)
        return TodayFocusPolicy.morningCarryoverItems(
            in: tasks,
            settings: settings,
            retainedYesterdayFocusIDs: retained,
            groupID: groupID,
            tag: tag,
            now: now,
            calendar: calendar
        )
    }

    func dismissMorningCarryover(now: Date = Date(), calendar: Calendar = .current) {
        let today = TodayFocusPolicy.todayDateKey(now: now, calendar: calendar)
        retainedYesterdayFocus = nil
        guard settings.morningCarryoverHandledDate != today else { return }
        settings.morningCarryoverHandledDate = today
        var patch = DotistSettingsPatch()
        patch.morningCarryoverHandledDate = today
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

    func deferTaskToTomorrow(_ task: DotistTask, now: Date = Date(), calendar: Calendar = .current, completed: (() -> Void)? = nil) {
        let today = TodayFocusPolicy.todayDateKey(now: now, calendar: calendar)
        let tomorrowDate = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        let tomorrow = TodayFocusPolicy.todayDateKey(now: tomorrowDate, calendar: calendar)
        dropFromRetainedYesterdayFocus(task.id, today: today, now: now, calendar: calendar)
        let start = task.startDate.map { min($0, tomorrow) }
        change(completed: completed) { store in
            _ = try store.setDateRange(task.id, start: start, due: tomorrow)
        }
    }

    func clearTaskDueDate(_ task: DotistTask, now: Date = Date(), calendar: Calendar = .current, completed: (() -> Void)? = nil) {
        let today = TodayFocusPolicy.todayDateKey(now: now, calendar: calendar)
        dropFromRetainedYesterdayFocus(task.id, today: today, now: now, calendar: calendar)
        if task.dueDate == nil {
            objectWillChange.send()
            completed?()
            return
        }
        change(completed: completed) { store in
            _ = try store.setDateRange(task.id, start: task.startDate, due: nil)
        }
    }
    var bubbleTitle: String {
        let displayTask = focusedTask ?? nextTask
        guard let displayTask else { return text(topLevelTasks.isEmpty ? "把要做的事，放在这里。" : "今天的事都做完了") }
        return BubbleContent.clean(displayTask.title) ?? text("未命名任务")
    }
    func ordered(_ values: [DotistTask]) -> [DotistTask] {
        values.sorted { $0.position == $1.position ? $0.id < $1.id : $0.position < $1.position }
    }

    func filteredTasks(scope: String, groupID: String? = nil, tag: String? = nil,
                       customRange: TaskDateRange? = nil, completed: Bool = false,
                       now: Date = Date(), calendar: Calendar = .current) -> TaskFilterResult {
        let day = TodayKey(groupID: groupID, tag: tag, dayStart: calendar.startOfDay(for: now), timeZone: calendar.timeZone)
        let key = FilterKey(scope: scope, agenda: day, range: customRange, completed: completed, firstWeekday: calendar.firstWeekday)
        if let hit = filterCache[key] { return hit }
        let result = TaskFiltering(tasks, now: now, calendar: calendar).filter(scope: scope, groupID: groupID, tag: tag,
                                                               customRange: customRange, completed: completed)
        if filterCache.count > 64 { filterCache.removeAll(keepingCapacity: true) }
        filterCache[key] = result
        return result
    }

    func todayTaskSections(groupID: String? = nil, tag: String? = nil,
                           now: Date = Date(), calendar: Calendar = .current) -> TaskTodaySections {
        let key = TodayKey(groupID: groupID, tag: tag, dayStart: calendar.startOfDay(for: now), timeZone: calendar.timeZone)
        if let hit = todayCache[key] { return hit }
        let result = TaskFiltering(tasks, now: now, calendar: calendar).todaySections(groupID: groupID, tag: tag)
        if todayCache.count >= 32 { todayCache.removeAll(keepingCapacity: true) }
        todayCache[key] = result
        return result
    }

    private func invalidateDateFilters() {
        filterCache.removeAll(keepingCapacity: true)
        todayCache.removeAll(keepingCapacity: true)
    }

    func dateFilterRange(scope: String, now: Date = Date(), calendar: Calendar = .current) -> TaskDateRange {
        TaskFiltering([], now: now, calendar: calendar).range(scope: scope)
    }

    func refresh() {
        let core = core
        queue.async { [weak self] in
            do {
                let snapshot = try core.snapshot()
                DispatchQueue.main.async { self?.apply(snapshot) }
            } catch {
                DispatchQueue.main.async { self?.error = error.localizedDescription }
            }
        }
    }

    func selectTag(_ tag: String?) {
        let selected = tag.flatMap { value in tagCounts.contains(where: { $0.tag == value && $0.open > 0 }) ? value : nil }
        activeTag = selected
        guard let tag = selected else { taggedTasks = []; return }
        taggedTasks = TaskTags.filter(tasks, tag: tag, description: tagDescription)
    }

    private func apply(_ snapshot: TaskSnapshot, writeSequence: UInt64? = nil) {
        if let writeSequence {
            guard writeSequence >= appliedWriteSequence else { return }
            appliedWriteSequence = writeSequence
        }
        guard dragId == nil else { pendingSnapshot = snapshot; return }
        guard tasks != snapshot.tasks || groups != snapshot.groups else { return }
        tasks = snapshot.tasks
        groups = snapshot.groups
        tagDescription = snapshot.tags
        rebuildIndexes()
        clearStaleFocusedTaskIfNeeded()
        clearStaleTodayFocusIfNeeded()
        if let tag = activeTag {
            if !tagCounts.contains(where: { $0.tag == tag && $0.open > 0 }) { activeTag = nil; taggedTasks = [] }
            else { taggedTasks = TaskTags.filter(tasks, tag: tag, description: tagDescription) }
        }
        reconcileNotifications()
    }

    func reconcileNotifications(now: Date = Date(), calendar: Calendar = .current) {
        notifications.reconcile(
            tasks: tasks,
            groups: groups,
            settings: settings,
            localize: { text($0) },
            now: now,
            calendar: calendar
        )
    }

    private func rebuildIndexes() {
        hierarchy = TaskHierarchy(tasks)
        groupsByID = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        childrenByParent = Dictionary(grouping: tasks.filter { $0.parentId != nil }, by: { $0.parentId! }).mapValues(ordered)
        tagsByID = Dictionary(uniqueKeysWithValues: tagDescription.tasks.map { ($0.id, $0) })
        roots = tasks.filter { $0.parentId == nil }
        remaining = roots.filter { !$0.completed }.count
        let grouped = Dictionary(grouping: roots.filter { !$0.completed }, by: \.category).mapValues(ordered)
        next = grouped[DotistGroup.inboxID]?.first ?? visibleGroups.lazy.compactMap { grouped[$0.id]?.first }.first
        sortedTags = tagDescription.counts.sorted { $0.open == $1.open ? $0.tag.localizedCompare($1.tag) == .orderedAscending : $0.open > $1.open }
    }

    func beginDrag(_ id: String, scope: String) {
        sealUndoHistory()
        dragId = id
        dragScope = scope
        updateHistoryAvailability()
    }
    func endDrag() {
        dragId = nil
        dragScope = nil
        if let snapshot = pendingSnapshot { pendingSnapshot = nil; apply(snapshot) }
        updateHistoryAvailability()
    }

    func change(recordHistory: Bool = true, historyGroupKey: String? = nil, sealHistory: Bool = false, completed: (() -> Void)? = nil, failed: (() -> Void)? = nil, _ operation: @escaping (TaskStore) throws -> Void) {
        changeWithSnapshot(recordHistory: recordHistory, historyGroupKey: historyGroupKey, sealHistory: sealHistory, completed: { _ in completed?() }, failed: failed, operation)
    }

    private func changeWithSnapshot(recordHistory: Bool = true, historyGroupKey: String? = nil, sealHistory: Bool = false, completed: ((TaskSnapshot) -> Void)? = nil, failed: (() -> Void)? = nil, _ operation: @escaping (TaskStore) throws -> Void) {
        pendingChanges += 1
        busy = true
        updateHistoryAvailability()
        let core = core
        queue.async { [weak self] in
            do {
                let result = try core.performAndSnapshot(recordHistory: recordHistory, operation)
                let settings = try? core.settings()
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.pendingChanges -= 1
                    self.busy = self.pendingChanges > 0
                    self.error = nil
                    if let patch = result.patch { self.recordHistory(patch, source: .user, groupKey: historyGroupKey, sealAfterRecord: sealHistory) }
                    if let settings, self.settings != settings {
                        self.settings = settings
                        self.reconcileNotifications()
                    }
                    self.apply(result.snapshot, writeSequence: result.writeSequence)
                    completed?(result.snapshot)
                    self.updateHistoryAvailability()
                }
            } catch {
                DispatchQueue.main.async {
                    self?.pendingChanges -= 1
                    self?.busy = (self?.pendingChanges ?? 0) > 0
                    self?.error = self?.text(error.localizedDescription) ?? error.localizedDescription
                    failed?()
                    self?.updateHistoryAvailability()
                }
            }
        }
    }

    func complete(_ task: DotistTask) {
        let shouldCheckSpawn = !task.completed && task.repeatRule != nil
        var spawnedNext: DotistTask?
        change(completed: { [weak self] in
            guard let self else { return }
            if !task.completed {
                self.notifications.acknowledgeReminder(taskID: task.id)
            }
            if let next = spawnedNext, let nextDue = next.dueDate {
                self.repeatNotice = (id: UUID(), title: next.title, nextDueDate: nextDue)
            }
            self.reconcileNotifications()
        }) { store in
            let updated = try store.patchTask(id: task.id, completed: !task.completed)
            if shouldCheckSpawn {
                spawnedNext = try store.spawnedNextTask(for: updated)
            }
        }
    }

    func clearRepeatNotice(_ id: UUID? = nil) {
        if id == nil || repeatNotice?.id == id {
            repeatNotice = nil
        }
    }

    func undoCompletion(taskIDs: [String]) {
        let targetIDs = Set(taskIDs)
        guard !targetIDs.isEmpty else { return }
        // Consume the top undo entry directly when it matches this exact completion so
        // ⌘Z and the completion toast stay unified (including auto-completed subtasks).
        if canUndoAction,
           let lastEntry = undoEntries.last,
           lastEntry.source == .user {
            let patch = lastEntry.patch
            let beforeByID = Dictionary(uniqueKeysWithValues: patch.before.tasks.map { ($0.id, $0) })
            let newlyCompletedInPatch = Set(patch.after.tasks.compactMap { after -> String? in
                guard after.completed, let before = beforeByID[after.id], !before.completed else { return nil }
                return after.id
            })
            if newlyCompletedInPatch == targetIDs {
                undoLast()
                return
            }
        }
        let stillCompletedIDs = tasks
            .filter { targetIDs.contains($0.id) && $0.completed && $0.deletedAt == nil }
            .map(\.id)
        guard !stillCompletedIDs.isEmpty else { return }
        change { store in
            for id in stillCompletedIDs {
                _ = try store.patchTask(id: id, completed: false)
            }
        }
    }

    func setSchedule(
        _ task: DotistTask,
        dueDate: String?,
        reminderAt: String?,
        repeatRule: TaskRecurrence?,
        completed: (() -> Void)? = nil
    ) {
        let shouldAutoEnable = reminderAt != nil && !settings.notificationsEnabled
        change(completed: { [weak self] in
            if reminderAt == nil {
                self?.notifications.acknowledgeReminder(taskID: task.id)
            }
            if shouldAutoEnable {
                self?.enableNotificationsForReminderIfNeeded()
            }
            completed?()
        }) { store in
            _ = try store.setSchedule(task.id, dueDate: dueDate, reminderAt: reminderAt, repeatRule: repeatRule)
        }
    }

    func setReminder(_ task: DotistTask, at reminderAt: String?, completed: (() -> Void)? = nil) {
        let shouldAutoEnable = reminderAt != nil && !settings.notificationsEnabled
        change(completed: { [weak self] in
            if reminderAt == nil {
                self?.notifications.acknowledgeReminder(taskID: task.id)
            }
            if shouldAutoEnable {
                self?.enableNotificationsForReminderIfNeeded()
            }
            completed?()
        }) { store in
            _ = try store.setReminder(task.id, at: reminderAt)
        }
    }

    func setRepeat(_ task: DotistTask, rule: TaskRecurrence?, completed: (() -> Void)? = nil) {
        change(completed: completed) { store in
            _ = try store.setRepeat(task.id, rule: rule)
        }
    }

    func snoozeReminder(_ task: DotistTask, minutes: Int, completed: (() -> Void)? = nil) {
        change(completed: { [weak self] in
            self?.notifications.acknowledgeReminder(taskID: task.id)
            completed?()
        }) { store in
            _ = try store.snoozeReminder(task.id, minutes: minutes)
        }
    }

    func enableNotificationsForReminderIfNeeded() {
        if !settings.notificationsEnabled {
            var patch = DotistSettingsPatch()
            patch.notificationsEnabled = true
            updateSettings(patch)
        }
        Task { @MainActor [weak self] in
            _ = await self?.notifications.requestAuthorizationIfNeeded()
        }
    }

    func repeatSummary(for rule: TaskRecurrence) -> String {
        if rule.interval == 1 {
            switch rule.frequency {
            case .daily:
                return text("每天")
            case .weekdays:
                return text("每个工作日")
            case .weekly:
                if let weekdays = rule.weekdays, !weekdays.isEmpty {
                    let formatter = DateFormatter()
                    formatter.locale = Locale(identifier: language)
                    let symbols = formatter.shortWeekdaySymbols ?? []
                    let labels = weekdays.compactMap { day -> String? in
                        let idx = day - 1
                        return symbols.indices.contains(idx) ? symbols[idx] : nil
                    }
                    if !labels.isEmpty {
                        let sep = language.hasPrefix("zh") ? "、" : ", "
                        return text("每周 {days}").replacingOccurrences(of: "{days}", with: labels.joined(separator: sep))
                    }
                }
                return text("每周")
            case .monthly:
                if let day = rule.dayOfMonth {
                    return text("每月 {day} 日").replacingOccurrences(of: "{day}", with: "\(day)")
                }
                return text("每月")
            case .yearly:
                return text("每年")
            }
        }
        let n = "\(rule.interval)"
        switch rule.frequency {
        case .daily:
            return text("每 {n} 天").replacingOccurrences(of: "{n}", with: n)
        case .weekdays:
            return text("每 {n} 个工作日").replacingOccurrences(of: "{n}", with: n)
        case .weekly:
            return text("每 {n} 周").replacingOccurrences(of: "{n}", with: n)
        case .monthly:
            return text("每 {n} 个月").replacingOccurrences(of: "{n}", with: n)
        case .yearly:
            return text("每 {n} 年").replacingOccurrences(of: "{n}", with: n)
        }
    }

    func reminderLabel(_ rawValue: String, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let reminder = TaskReminder(rawValue: rawValue),
              let date = Date.dotistDay(reminder.date) else { return rawValue }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        if days == -1 { return "\(text("昨天")) \(reminder.timeString)" }
        if days == 0 { return "\(text("今天")) \(reminder.timeString)" }
        if days == 1 { return "\(text("明天")) \(reminder.timeString)" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: language)
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        formatter.setLocalizedDateFormatFromTemplate(sameYear ? "MMMd" : "yyyyMMMd")
        return "\(formatter.string(from: date)) \(reminder.timeString)"
    }
    func patchTaskTitleOptimistically(id: String, title: String, historyGroupKey: String? = nil, sealHistory: Bool = false) {
        if let index = tasks.firstIndex(where: { $0.id == id }), tasks[index].title != title {
            var updated = tasks
            updated[index] = updated[index].withTitle(title)
            tasks = updated
            tagDescription = TaskTags.describe(updated)
            rebuildIndexes()
            if let tag = activeTag {
                taggedTasks = TaskTags.filter(tasks, tag: tag, description: tagDescription)
            }
        }
        change(historyGroupKey: historyGroupKey ?? "task-title:\(id)", sealHistory: sealHistory, failed: { [weak self] in self?.refresh() }) { _ = try $0.patchTask(id: id, title: title) }
    }
    func delete(_ task: DotistTask) {
        change(completed: { [weak self] in self?.undo = UndoEntry(id: task.id, title: task.title, group: false) }) { try $0.deleteTask(task.id) }
    }
    func deleteGroup(_ group: DotistGroup) {
        change(completed: { [weak self] in self?.undo = UndoEntry(id: group.id, title: group.name, group: true) }) { try $0.deleteGroup(group.id) }
    }
    func moveGroup(_ id: String, toIndex: Int) { change { try $0.moveGroup(id, toIndex: toIndex) } }
    func setGroupColor(_ id: String, _ color: DotistGroupColor) { change { try $0.setGroupColor(id, color) } }
    func moveTag(_ tag: String, toIndex: Int) { change(recordHistory: false) { try $0.moveTag(tag, toIndex: toIndex) } }
    func deleteTag(_ tag: String) { change { try $0.retag(tag, replacement: nil) } }
    func renameTag(_ tag: String, to name: String) {
        let wasSelected = activeTag == tag
        let normalized = String(name.trimmingCharacters(in: .whitespacesAndNewlines).drop(while: { $0 == "#" }).filter { !$0.isWhitespace }.prefix(24))
        guard !normalized.isEmpty else { return }
        change(completed: { [weak self] in
            if wasSelected { self?.selectTag(normalized) }
        }) { try $0.retag(tag, replacement: name) }
    }
    func restore() {
        guard let item = undo else { return }
        // The deletion banner and ⌘Z consume the same entry when possible.
        // Restoring from the banner must not add an inverse deletion entry.
        if canUndoAction, let patch = undoHistory.last,
           item.group ? patch.after.groups.contains(where: { $0.group.id == item.id && $0.deletedAt != nil })
                      : patch.after.tasks.contains(where: { $0.id == item.id && $0.deletedAt != nil }) {
            undoLast()
            return
        }
        let deletion = item.group ? undoHistory.last(where: {
            $0.after.groups.contains { $0.group.id == item.id && $0.deletedAt != nil }
        }) : nil
        change(completed: { [weak self] in self?.undo = nil }) {
            if let deletion { try $0.apply(patch: deletion.before) }
            else if item.group { _ = try $0.restoreGroup(item.id) }
            else { _ = try $0.restoreTask(item.id) }
        }
    }
    func reorder(_ id: String, relativeTo target: String, after: Bool, allTasks: Bool) {
        guard id != target else { return }
        change { try $0.reorder(id, relativeTo: target, after: after, allTasks: allTasks) }
    }

    /// The active drag remains frozen until the UI ends its session. The store
    /// validates the anchor and commits the complete move in one transaction.
    func commitReorder(taskID: String, to target: TaskReorderEngine.Target, dueDate: String? = nil, completed: (() -> Void)? = nil, failed: (() -> Void)? = nil) {
        changeWithSnapshot(completed: { [weak self] snapshot in
            // The committed snapshot is already applied before releasing the
            // frozen drag; expand moved ancestors from the same snapshot.
            self?.expanded.formUnion(TaskHierarchy(snapshot.tasks).ancestors(of: taskID).map(\.id))
            completed?()
        }, failed: failed) { store in
            try store.commitReorder(taskID, groupID: target.groupID, parentID: target.parentID, beforeID: target.beforeID)
            if let dueDate {
                let start = try store.listTasks().first(where: { $0.id == taskID })?.startDate.map { min($0, dueDate) }
                _ = try store.setDateRange(taskID, start: start, due: dueDate)
            }
        }
    }

    func indent(ids: [String], completed: (() -> Void)? = nil, failed: (() -> Void)? = nil) {
        changeHierarchy(completed: completed, failed: failed) { try $0.indent(ids: ids) }
    }
    func outdent(ids: [String], completed: (() -> Void)? = nil, failed: (() -> Void)? = nil) {
        changeHierarchy(completed: completed, failed: failed) { try $0.outdent(ids: ids) }
    }
    func indent(_ task: DotistTask, completed: (() -> Void)? = nil, failed: (() -> Void)? = nil) {
        indent(ids: [task.id], completed: completed, failed: failed)
    }
    func outdent(_ task: DotistTask, completed: (() -> Void)? = nil, failed: (() -> Void)? = nil) {
        outdent(ids: [task.id], completed: completed, failed: failed)
    }

    private func changeHierarchy(completed: (() -> Void)?, failed: (() -> Void)?, _ operation: @escaping (TaskStore) throws -> [DotistTask]) {
        var movedIDs: [String] = []
        changeWithSnapshot(completed: { [weak self] snapshot in
            let hierarchy = TaskHierarchy(snapshot.tasks)
            var parents: Set<String> = []
            for id in movedIDs { parents.formUnion(hierarchy.ancestors(of: id).map(\.id)) }
            self?.expanded.formUnion(parents)
            completed?()
        }, failed: failed) { store in
            movedIDs = try operation(store).map(\.id)
        }
    }

    func updateSettings(_ patch: DotistSettingsPatch, completed: ((Bool) -> Void)? = nil) {
        let core = core
        queue.async { [weak self] in
            do {
                let settings = try core.updateSettings(patch)
                DispatchQueue.main.async {
                    self?.settings = settings
                    if settings.mcpEnabled { self?.mcp.start() } else { self?.mcp.stop() }
                    self?.reconcileNotifications()
                    completed?(true)
                }
            } catch {
                DispatchQueue.main.async { self?.error = error.localizedDescription; completed?(false) }
            }
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            launchAtLogin = SMAppService.mainApp.status == .enabled
        } catch { self.error = error.localizedDescription }
    }
}

extension Date {
    var dotistDay: String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: self)
    }

    static func dotistDay(_ value: String) -> Date? {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: value)
    }
}
