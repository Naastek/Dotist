import Foundation

/// Inclusive Gregorian civil dates, in the same YYYY-MM-DD format as dueDate.
public struct TaskDateRange: Hashable, Sendable {
    public let start: String
    public let end: String
    public init(_ start: String, _ end: String) {
        self.start = min(start, end)
        self.end = max(start, end)
    }
    public func contains(_ day: String) -> Bool { day >= start && day <= end }
}

public struct TaskFilterResult: Sendable {
    /// Only these tasks count toward the filter; ancestors never inflate counts.
    public let matches: [DotistTask]
    /// Matches and their ancestor paths, in outline order.
    public let tasks: [DotistTask]
    public let contextIDs: Set<String>
    public var roots: [DotistTask] {
        let ids = Set(tasks.map(\.id))
        return tasks.filter { $0.parentId.map { !ids.contains($0) } ?? true }
    }

    /// Keeps a pressed or dragged task (and its ancestor chain) mounted in the
    /// current filtered result until the pointer gesture finishes or releases.
    public func including(pinnedID: String, in allTasks: [DotistTask]) -> TaskFilterResult {
        guard !tasks.contains(where: { $0.id == pinnedID }),
              let target = allTasks.first(where: { $0.id == pinnedID }) else { return self }
        let hierarchy = TaskHierarchy(allTasks)
        let ancestors = hierarchy.ancestors(of: pinnedID)
        var existing = Set(tasks.map(\.id))
        var nextTasks = tasks
        var nextContext = contextIDs
        for ancestor in ancestors where existing.insert(ancestor.id).inserted {
            nextTasks.append(ancestor)
            nextContext.insert(ancestor.id)
        }
        nextTasks.append(target)
        let nextMatches = matches.contains(where: { $0.id == pinnedID }) ? matches : matches + [target]
        return TaskFilterResult(matches: nextMatches, tasks: nextTasks, contextIDs: nextContext)
    }

    /// Removes promoted task IDs (e.g. Today's Top 3) while preserving ancestor context for remaining matches.
    public func excluding(_ excludedIDs: Set<String>) -> TaskFilterResult {
        guard !excludedIDs.isEmpty else { return self }
        let remainingMatches = matches.filter { !excludedIDs.contains($0.id) }
        guard remainingMatches.count != matches.count else { return self }
        guard !remainingMatches.isEmpty else {
            return TaskFilterResult(matches: [], tasks: [], contextIDs: [])
        }
        let hierarchy = TaskHierarchy(tasks)
        let matchIDs = Set(remainingMatches.map(\.id))
        var included = matchIDs
        for task in remainingMatches {
            included.formUnion(hierarchy.ancestors(of: task.id).map(\.id))
        }
        let remainingTasks = tasks.filter { included.contains($0.id) }
        return TaskFilterResult(matches: remainingMatches, tasks: remainingTasks, contextIDs: included.subtracting(matchIDs))
    }
}

public struct TaskTodaySections: Sendable {
    public let overdue: TaskFilterResult
    public let today: TaskFilterResult
    public let upcoming: TaskFilterResult
    public let completed: TaskFilterResult
    public var openMatches: [DotistTask] { overdue.matches + today.matches }
    public var openCount: Int { overdue.matches.count + today.matches.count }
}

/// Shared by AppModel and tests. Every task matches its own date/status, and a
/// matching descendant brings only its ancestors, never unrelated siblings.
/// Tag selection deliberately retains TaskTags' existing family semantics first.
public struct TaskFiltering {
    private let tasks: [DotistTask]
    private let now: Date
    private let calendar: Calendar
    private let dayFormatter: DateFormatter
    private let timestampFormatter: ISO8601DateFormatter
    private let fractionalTimestampFormatter: ISO8601DateFormatter

    public init(_ tasks: [DotistTask], now: Date = Date(), calendar: Calendar = .current) {
        self.tasks = tasks.filter { $0.deletedAt == nil }
        self.now = now
        // Storage uses Gregorian dates even with a Buddhist/Japanese system calendar.
        // Preserve the user's time zone and first weekday, independently of UI language.
        var civil = Calendar(identifier: .gregorian)
        civil.timeZone = calendar.timeZone
        civil.firstWeekday = calendar.firstWeekday
        civil.minimumDaysInFirstWeek = calendar.minimumDaysInFirstWeek
        self.calendar = civil
        let formatter = DateFormatter()
        formatter.calendar = civil
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = civil.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        dayFormatter = formatter
        timestampFormatter = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        fractionalTimestampFormatter = fractional
    }

    private func day(_ date: Date) -> String { dayFormatter.string(from: date) }
    private func timestamp(_ value: String) -> Date? {
        fractionalTimestampFormatter.date(from: value) ?? timestampFormatter.date(from: value)
    }

    public func range(scope: String) -> TaskDateRange {
        let today = calendar.startOfDay(for: now)
        let weekday = calendar.component(.weekday, from: today)
        let weekStart = calendar.date(byAdding: .day, value: -((weekday - calendar.firstWeekday + 7) % 7), to: today)!
        func add(_ date: Date, _ days: Int) -> String { day(calendar.date(byAdding: .day, value: days, to: date)!) }
        switch scope {
        case "tomorrow": return TaskDateRange(add(today, 1), add(today, 1))
        case "week": return TaskDateRange(day(weekStart), add(weekStart, 6))
        case "nextweek": return TaskDateRange(add(weekStart, 7), add(weekStart, 13))
        case "next7": return TaskDateRange(day(today), add(today, 6))
        default: return TaskDateRange(day(today), day(today))
        }
    }

    func planDates(for scope: TaskPlanScope?) -> (day: String?, weekStart: String?) {
        guard let scope else { return (nil, nil) }
        return (scope == .today ? day(now) : nil, range(scope: "week").start)
    }

    public func planScope(for task: DotistTask) -> TaskPlanScope? {
        planScope(for: task, today: day(now), earliestWeekStart: earliestActiveWeekStart)
    }

    private var earliestActiveWeekStart: String { day(calendar.date(byAdding: .day, value: -6, to: now)!) }

    private func planScope(for task: DotistTask, today: String, earliestWeekStart: String) -> TaskPlanScope? {
        guard !task.completed, task.deletedAt == nil else { return nil }
        if task.plannedDay == today { return .today }
        // Evaluate on read so a missed midnight, sleep or restart needs no write.
        // The stored start anchors the selected week even if system preferences change.
        guard let start = task.plannedWeekStart, start >= earliestWeekStart, start <= today,
              task.plannedDay.map({ $0 < today }) ?? true else { return nil }
        return .week
    }

    private func candidates(groupID: String?, tag: String?) -> [DotistTask] {
        let family = tag.map { TaskTags.filter(tasks, tag: $0) } ?? tasks
        return family.filter { groupID == nil || $0.category == groupID }
    }

    private func result(_ matches: [DotistTask], within candidates: [DotistTask], newestFirst: Bool = false) -> TaskFilterResult {
        let hierarchy = TaskHierarchy(candidates)
        let matchIDs = Set(matches.map(\.id))
        var included = matchIDs
        for task in matches { included.formUnion(hierarchy.ancestors(of: task.id).map(\.id)) }
        let updated = newestFirst ? Dictionary(uniqueKeysWithValues: matches.map { ($0.id, timestamp($0.updatedAt) ?? .distantPast) }) : [:]
        let orderedMatches = matches.sorted {
            if newestFirst {
                let a = updated[$0.id]!, b = updated[$1.id]!
                if a != b { return a > b }
            }
            return $0.position == $1.position ? $0.id < $1.id : $0.position < $1.position
        }
        let outline: [DotistTask]
        if newestFirst {
            // Emit each ancestor before its first matching descendant, preserving
            // the completion ordering without repeating an ancestor identity.
            var seen: Set<String> = []
            outline = orderedMatches.flatMap { task in
                (Array(hierarchy.ancestors(of: task.id).reversed()) + [task]).filter { seen.insert($0.id).inserted }
            }
        } else {
            outline = TaskHierarchy(candidates.filter { included.contains($0.id) }).outline()
        }
        return TaskFilterResult(matches: orderedMatches, tasks: outline, contextIDs: included.subtracting(matchIDs))
    }

    public func filter(scope: String, groupID: String? = nil, tag: String? = nil,
                       customRange: TaskDateRange? = nil, completed: Bool = false) -> TaskFilterResult {
        let candidates = candidates(groupID: groupID, tag: tag)
        let today = day(now)
        if customRange == nil, let plan = TaskPlanScope(rawValue: scope) {
            let earliest = earliestActiveWeekStart
            let matches = completed ? [] : candidates.filter { planScope(for: $0, today: today, earliestWeekStart: earliest) == plan }
            return result(matches, within: candidates)
        }
        let bounds = customRange ?? range(scope: scope)
        let matches = candidates.filter { task in
            // An explicit calendar range always takes precedence over a preset.
            if customRange != nil { return task.completed == completed && task.dueDate.map(bounds.contains) == true }
            switch scope {
            case "all": return task.completed == completed
            case "done": return task.completed
            case "overdue": return !task.completed && task.dueDate.map { $0 < today } == true
            case "undated": return !task.completed && task.dueDate == nil
            default: return task.completed == completed && task.dueDate.map(bounds.contains) == true
            }
        }
        return result(matches, within: candidates, newestFirst: (customRange == nil && scope == "done") || completed)
    }

    /// Today is an agenda: overdue + today, with tomorrow...today+7 and completed
    /// folded separately. Its completed section includes tasks due today OR
    /// completed/updated today, including undated and early-completed tasks.
    public func todaySections(groupID: String? = nil, tag: String? = nil) -> TaskTodaySections {
        let candidates = candidates(groupID: groupID, tag: tag)
        let today = day(now)
        let upcoming = TaskDateRange(day(calendar.date(byAdding: .day, value: 1, to: now)!), day(calendar.date(byAdding: .day, value: 7, to: now)!))
        let done = candidates.filter { $0.completed && ($0.dueDate == today || timestamp($0.updatedAt).map(day) == today) }
        let overdue = candidates.filter { !$0.completed && $0.dueDate.map { $0 < today } == true }
        let dueToday = candidates.filter { !$0.completed && $0.dueDate == today }
        let dueUpcoming = candidates.filter { !$0.completed && $0.dueDate.map(upcoming.contains) == true }
        return TaskTodaySections(overdue: result(overdue, within: candidates),
                                 today: result(dueToday, within: candidates),
                                 upcoming: result(dueUpcoming, within: candidates),
                                 completed: result(done, within: candidates, newestFirst: true))
    }

    public func timeBucket(forCompleted task: DotistTask) -> CompletedTimeBucket {
        let today = day(now)
        let yesterday = day(calendar.date(byAdding: .day, value: -1, to: now)!)
        let weekStart = calendar.dateInterval(of: .weekOfYear, for: now).map { day($0.start) } ?? today
        guard let completedDay = timestamp(task.updatedAt).map(day) ?? task.dueDate else {
            return .earlier
        }
        if completedDay >= today { return .today }
        if completedDay == yesterday { return .yesterday }
        if completedDay >= weekStart && completedDay < yesterday { return .thisWeek }
        return .earlier
    }

    /// Organizes completed tasks into outer time buckets (Today / Yesterday / This week / Earlier)
    /// and inner group sections ordered by `groupOrder`, with newest-completed tasks first.
    public func completedArchiveSections(from completed: TaskFilterResult, groupOrder: [String]) -> [CompletedArchiveSection] {
        guard !completed.matches.isEmpty else { return [] }
        let byBucket = Dictionary(grouping: completed.matches, by: timeBucket(forCompleted:))
        var sections: [CompletedArchiveSection] = []
        for bucket in CompletedTimeBucket.allCases {
            guard let bucketMatches = byBucket[bucket], !bucketMatches.isEmpty else { continue }
            let byGroup = Dictionary(grouping: bucketMatches, by: \.category)
            var orderedGroupIDs = groupOrder.filter { byGroup[$0] != nil }
            let known = Set(orderedGroupIDs)
            let extra = byGroup.keys.filter { !known.contains($0) }.sorted()
            orderedGroupIDs.append(contentsOf: extra)

            var groups: [CompletedArchiveGroup] = []
            for groupID in orderedGroupIDs {
                guard let groupMatches = byGroup[groupID], !groupMatches.isEmpty else { continue }
                let groupCandidates = completed.tasks.filter { $0.category == groupID }
                let groupResult = result(groupMatches, within: groupCandidates, newestFirst: true)
                groups.append(CompletedArchiveGroup(groupID: groupID, result: groupResult))
            }
            if !groups.isEmpty {
                sections.append(CompletedArchiveSection(bucket: bucket, groups: groups))
            }
        }
        return sections
    }

    /// Merges recently completed tasks (within the auto-archive grace window) back into an active
    /// filter result while preserving manual ordering and ancestor context.
    public func mergingRecentlyCompleted(
        into active: TaskFilterResult,
        from completed: TaskFilterResult,
        graceIDs: Set<String>
    ) -> TaskFilterResult {
        guard !graceIDs.isEmpty else { return active }
        let existingIDs = Set(active.matches.map(\.id))
        let extra = completed.matches.filter { graceIDs.contains($0.id) && !existingIDs.contains($0.id) }
        guard !extra.isEmpty else { return active }
        var byID: [String: DotistTask] = [:]
        for task in active.tasks { byID[task.id] = task }
        for task in completed.tasks { byID[task.id] = task }
        return result(active.matches + extra, within: Array(byID.values), newestFirst: false)
    }
}

public enum CompletedTimeBucket: String, CaseIterable, Equatable, Sendable {
    case today
    case yesterday
    case thisWeek
    case earlier

    public var titleKey: String {
        switch self {
        case .today: return "今天"
        case .yesterday: return "昨天"
        case .thisWeek: return "本周"
        case .earlier: return "更早"
        }
    }
}

public struct CompletedArchiveGroup: Sendable {
    public let groupID: String
    public let result: TaskFilterResult

    public init(groupID: String, result: TaskFilterResult) {
        self.groupID = groupID
        self.result = result
    }
}

public struct CompletedArchiveSection: Sendable {
    public let bucket: CompletedTimeBucket
    public let groups: [CompletedArchiveGroup]

    public init(bucket: CompletedTimeBucket, groups: [CompletedArchiveGroup]) {
        self.bucket = bucket
        self.groups = groups
    }
}

public struct MorningCarryoverItem: Identifiable, Equatable, Sendable {
    public var id: String { task.id }
    public let task: DotistTask
    public let fromYesterdayFocus: Bool

    public init(task: DotistTask, fromYesterdayFocus: Bool) {
        self.task = task
        self.fromYesterdayFocus = fromYesterdayFocus
    }
}

/// Deterministic rules for today's top priorities (max 3, no empty slots, midnight rollover)
/// and gentle morning carryover triage for unfinished yesterday priorities & overdue tasks.
public enum TodayFocusPolicy {
    public static let maxCount = 3

    public static func todayDateKey(now: Date = Date(), calendar: Calendar = .current) -> String {
        TaskRecurrence.civilDateString(for: now, calendar: calendar)
    }

    public static func activeFocusIDs(
        in tasks: [DotistTask],
        settings: DotistSettings,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [String] {
        let today = todayDateKey(now: now, calendar: calendar)
        guard settings.todayFocusDate == today else { return [] }
        let openByID = Dictionary(
            uniqueKeysWithValues: tasks
                .filter { !$0.completed && $0.deletedAt == nil }
                .map { ($0.id, $0) }
        )
        var seen: Set<String> = []
        var ids: [String] = []
        for id in settings.todayFocusTaskIds where openByID[id] != nil && seen.insert(id).inserted {
            ids.append(id)
            if ids.count >= maxCount { break }
        }
        return ids
    }

    public static func activeFocusTasks(
        in tasks: [DotistTask],
        settings: DotistSettings,
        groupID: String? = nil,
        tag: String? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [DotistTask] {
        let ids = activeFocusIDs(in: tasks, settings: settings, now: now, calendar: calendar)
        guard !ids.isEmpty else { return [] }
        let scoped: [DotistTask]
        if let tag {
            scoped = TaskTags.filter(tasks, tag: tag)
        } else {
            scoped = tasks
        }
        let allowedByID = Dictionary(
            uniqueKeysWithValues: scoped
                .filter { !$0.completed && $0.deletedAt == nil && (groupID == nil || $0.category == groupID) }
                .map { ($0.id, $0) }
        )
        return ids.compactMap { allowedByID[$0] }
    }

    public static func yesterdayFocusTaskIDs(
        in tasks: [DotistTask],
        settings: DotistSettings,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [String] {
        let today = todayDateKey(now: now, calendar: calendar)
        guard let storedDate = settings.todayFocusDate, !storedDate.isEmpty, storedDate < today else { return [] }
        let openIDs = Set(tasks.filter { !$0.completed && $0.deletedAt == nil }.map(\.id))
        var seen: Set<String> = []
        return settings.todayFocusTaskIds.filter { openIDs.contains($0) && seen.insert($0).inserted }
    }

    public static func morningCarryoverItems(
        in tasks: [DotistTask],
        settings: DotistSettings,
        retainedYesterdayFocusIDs: [String]? = nil,
        groupID: String? = nil,
        tag: String? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [MorningCarryoverItem] {
        let today = todayDateKey(now: now, calendar: calendar)
        guard settings.morningCarryoverHandledDate != today else { return [] }

        let activeFocusSet = Set(activeFocusIDs(in: tasks, settings: settings, now: now, calendar: calendar))
        let scoped = tag.map { TaskTags.filter(tasks, tag: $0) } ?? tasks
        let eligible = scoped.filter {
            !$0.completed && $0.deletedAt == nil && (groupID == nil || $0.category == groupID)
        }
        let eligibleByID = Dictionary(uniqueKeysWithValues: eligible.map { ($0.id, $0) })

        let yesterdayIDs = retainedYesterdayFocusIDs
            ?? yesterdayFocusTaskIDs(in: tasks, settings: settings, now: now, calendar: calendar)

        var seen: Set<String> = []
        var items: [MorningCarryoverItem] = []

        for id in yesterdayIDs where !activeFocusSet.contains(id) {
            guard let task = eligibleByID[id] else { continue }
            // Once rescheduled to today or later, it has already been triaged out of carryover.
            if let due = task.dueDate, due >= today { continue }
            if seen.insert(id).inserted {
                items.append(MorningCarryoverItem(task: task, fromYesterdayFocus: true))
            }
        }

        let overdue = eligible
            .filter { task in
                guard !activeFocusSet.contains(task.id), !seen.contains(task.id) else { return false }
                return task.dueDate.map { $0 < today } == true
            }
            .sorted { a, b in
                let ad = a.dueDate ?? ""
                let bd = b.dueDate ?? ""
                if ad != bd { return ad < bd }
                return a.position == b.position ? a.id < b.id : a.position < b.position
            }

        for task in overdue where seen.insert(task.id).inserted {
            items.append(MorningCarryoverItem(task: task, fromYesterdayFocus: false))
        }
        return items
    }
}
