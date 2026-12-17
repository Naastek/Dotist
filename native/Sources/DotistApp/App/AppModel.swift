import AppKit
import Combine
import DotistCore
import Foundation
import GRDB
import ServiceManagement

@MainActor
final class AppModel: ObservableObject {
    struct UndoEntry { let id: String; let title: String; let group: Bool }

    private struct FilterKey: Hashable {
        let scope: String
        let agenda: TodayKey
        let range: TaskDateRange?
        let completed: Bool
        let firstWeekday: Int
    }

    private struct TodayKey: Hashable {
        let groupID: String?
        let tag: String?
        let dayStart: Date
        let timeZone: TimeZone
    }

    @Published private(set) var tasks: [DotistTask] { didSet { invalidateDateFilters() } }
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
    @Published var scope = "all"
    @Published var scopeNavigation = 0
    @Published private(set) var launchAtLogin: Bool

    var undoEntries: [TaskHistoryEntry] = []
    var redoEntries: [TaskHistoryEntry] = []
    var pendingAgentHistory: [(patch: TaskMutationPatch, label: String?)] = []
    var undoHistory: [TaskMutationPatch] { undoEntries.map(\.patch) }
    var redoHistory: [TaskMutationPatch] { redoEntries.map(\.patch) }
    var historyGroupDelay: TimeInterval = 0.8
    var historyClock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var historyActionInFlight = false

    let databasePath: String
    let core: TaskStore
    let mcp: MCPService
    let notifications: NotificationCoordinator

    private let queue = DispatchQueue(label: "dev.dotist.native.store", qos: .userInitiated)
    private var observation: (any DatabaseCancellable)?
    private var pendingSnapshot: TaskSnapshot?
    private var appliedWriteSequence: UInt64 = 0
    private var filterCache: [FilterKey: TaskFilterResult] = [:]
    private var todayCache: [TodayKey: TaskTodaySections] = [:]
    private var groupsByID: [String: DotistGroup] = [:]
    private var hierarchy = TaskHierarchy([])
    private var childrenByParent: [String: [DotistTask]] = [:]
    private var tagsByID: [String: DotistTaskTags] = [:]
    private var roots: [DotistTask] = []
    private var remaining = 0
    private var next: DotistTask?
    private var sortedTags: [DotistTagCount] = []
    private var pendingChanges = 0
    private var dateFilterObservers = Set<AnyCancellable>()

    var dictionary: [String: [String: String]] = [:]
    /// Retains unfinished yesterday focus task IDs for the current civil day once
    /// today's focus list begins being populated so cherry-picking never drops siblings.
    var retainedYesterdayFocus: (day: String, ids: [String])? = nil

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
        loadLocalizations()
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

    private func loadLocalizations() {
        if let url = AppResources.url(forResource: "locales", withExtension: "json"),
           let data = try? Data(contentsOf: url) {
            dictionary = (try? JSONDecoder().decode([String: [String: String]].self, from: data)) ?? [:]
        }
    }

    static func civilDateChanges() -> Publishers.MergeMany<NotificationCenter.Publisher> {
        let dateChanges = [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange,
                           .NSSystemClockDidChange, NSLocale.currentLocaleDidChangeNotification]
            .map { NotificationCenter.default.publisher(for: $0) }
        let wake = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
        return Publishers.MergeMany(dateChanges + [wake])
    }

    // MARK: - Indexed Queries

    func group(for task: DotistTask) -> DotistGroup? {
        task.category == DotistGroup.inboxID ? nil : groupsByID[task.category]
    }

    var visibleGroups: [DotistGroup] {
        groups.filter { $0.id != DotistGroup.inboxID }.sorted {
            $0.position == $1.position ? $0.id < $1.id : $0.position < $1.position
        }
    }

    /// Root rows for the unheaded section in All; descendants are rendered with their parent.
    var ungroupedTasks: [DotistTask] {
        ordered(displayTasks.filter { $0.category == DotistGroup.inboxID && $0.parentId == nil })
    }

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

    var bubbleTitle: String {
        let displayTask = focusedTask ?? nextTask
        guard let displayTask else { return text(topLevelTasks.isEmpty ? "把要做的事，放在这里。" : "今天的事都做完了") }
        return BubbleContent.clean(displayTask.title) ?? text("未命名任务")
    }

    func ordered(_ values: [DotistTask]) -> [DotistTask] {
        values.sorted { $0.position == $1.position ? $0.id < $1.id : $0.position < $1.position }
    }

    func filteredTasks(
        scope: String,
        groupID: String? = nil,
        tag: String? = nil,
        customRange: TaskDateRange? = nil,
        completed: Bool = false,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> TaskFilterResult {
        let day = TodayKey(groupID: groupID, tag: tag, dayStart: calendar.startOfDay(for: now), timeZone: calendar.timeZone)
        let key = FilterKey(scope: scope, agenda: day, range: customRange, completed: completed, firstWeekday: calendar.firstWeekday)
        if let hit = filterCache[key] { return hit }
        let result = TaskFiltering(tasks, now: now, calendar: calendar).filter(
            scope: scope,
            groupID: groupID,
            tag: tag,
            customRange: customRange,
            completed: completed
        )
        if filterCache.count > 64 { filterCache.removeAll(keepingCapacity: true) }
        filterCache[key] = result
        return result
    }

    func todayTaskSections(
        groupID: String? = nil,
        tag: String? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> TaskTodaySections {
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

    // MARK: - Snapshot & Tag Synchronization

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

    func applyOptimisticTaskTitle(id: String, title: String) {
        guard let index = tasks.firstIndex(where: { $0.id == id }), tasks[index].title != title else { return }
        var updated = tasks
        updated[index] = updated[index].withTitle(title)
        tasks = updated
        tagDescription = TaskTags.describe(updated)
        rebuildIndexes()
        if let tag = activeTag {
            taggedTasks = TaskTags.filter(tasks, tag: tag, description: tagDescription)
        }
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
            if !tagCounts.contains(where: { $0.tag == tag && $0.open > 0 }) {
                activeTag = nil
                taggedTasks = []
            } else {
                taggedTasks = TaskTags.filter(tasks, tag: tag, description: tagDescription)
            }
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

    // MARK: - Drag Freeze & Store Mutation Pipeline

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

    func change(
        recordHistory: Bool = true,
        historyGroupKey: String? = nil,
        sealHistory: Bool = false,
        completed: (() -> Void)? = nil,
        failed: (() -> Void)? = nil,
        _ operation: @escaping (TaskStore) throws -> Void
    ) {
        changeWithValue(
            recordHistory: recordHistory,
            historyGroupKey: historyGroupKey,
            sealHistory: sealHistory,
            completed: { _, _ in completed?() },
            failed: failed,
            operation
        )
    }

    func changeWithValue<Value: Sendable>(
        recordHistory: Bool = true,
        historyGroupKey: String? = nil,
        sealHistory: Bool = false,
        completed: ((TaskSnapshot, Value) -> Void)? = nil,
        failed: (() -> Void)? = nil,
        _ operation: @escaping (TaskStore) throws -> Value
    ) {
        pendingChanges += 1
        busy = true
        updateHistoryAvailability()
        let core = core
        queue.async { [weak self] in
            do {
                var produced: Value!
                let result = try core.performAndSnapshot(recordHistory: recordHistory) { store in
                    produced = try operation(store)
                }
                let settings = try? core.settings()
                let value = produced!
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.pendingChanges -= 1
                    self.busy = self.pendingChanges > 0
                    self.error = nil
                    if let patch = result.patch {
                        self.recordHistory(patch, source: .user, groupKey: historyGroupKey, sealAfterRecord: sealHistory)
                    }
                    if let settings, self.settings != settings {
                        self.settings = settings
                        self.reconcileNotifications()
                    }
                    self.apply(result.snapshot, writeSequence: result.writeSequence)
                    completed?(result.snapshot, value)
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

    // MARK: - Settings & Login Item

    func setSettingsOptimistically(_ mutate: (inout DotistSettings) -> Void) {
        mutate(&settings)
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
