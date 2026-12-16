import AppKit
import CoreText
import DotistCore

/// One source for the strip's task, metadata, count and measured width. Group identity
/// is an ID, never a display name (names can be empty, duplicated or renamed).
@MainActor
struct BubbleContent {
    let task: DotistTask?
    let title: String
    let group: String?
    let due: String?
    let dueIsOverdue: Bool
    let overdueCount: Int
    let repeatSummary: String?
    let remaining: Int
    let isFocusedTask: Bool
    let isReminder: Bool
    let reminderTimeLabel: String?
    let extraPendingReminders: Int
    private let focusPrefixLabel: String?
    private let overduePrefixLabel: String
    private let overdueCountLabel: String?
    var subtitle: String { [group, due].compactMap { $0 }.joined(separator: " · ") }

    init(model: AppModel, groupID: String? = nil, fallbackTitle: String? = nil, state: TaskPanelState? = nil,
         now: Date = Date(), calendar: Calendar = .current) {
        let groupID = groupID ?? state?.groupID
        let todayISO = TaskRecurrence.civilDateString(for: now, calendar: calendar)
        var open = model.topLevelTasks.filter { $0.parentId == nil && !$0.completed && (groupID == nil || $0.category == groupID) }
        var next = groupID == nil ? model.nextTask : model.ordered(open).first
        var filteredEmpty = false
        // The bubble counts what the panel shows when a date or tag filter is active.
        if let state, state.scope != "done", state.dateFilterActive || state.activeTag != nil {
            let range = state.customStart.map { TaskDateRange($0, state.customEnd ?? $0) }
            let matches = state.isTodayAgenda
                ? model.todayTaskSections(groupID: groupID, tag: state.activeTag, now: now, calendar: calendar).openMatches
                : model.ordered(model.filteredTasks(scope: state.scope, groupID: groupID, tag: state.activeTag,
                                                    customRange: range, now: now, calendar: calendar).matches)
            open = matches
            next = matches.first
            filteredEmpty = matches.isEmpty
        }
        var focused = false
        if let activeFocus = model.focusedTask {
            next = activeFocus
            focused = true
            filteredEmpty = false
        }
        task = next
        remaining = open.count
        isFocusedTask = focused
        focusPrefixLabel = focused ? model.text("聚焦中") : nil
        let overdueTotal = open.filter { !$0.completed && ($0.dueDate.map { $0 < todayISO } ?? false) }.count
        overdueCount = overdueTotal
        let nextIsOverdue = next.map { !$0.completed && ($0.dueDate.map { $0 < todayISO } ?? false) } ?? false
        dueIsOverdue = nextIsOverdue
        repeatSummary = next?.parsedRepeat.map { model.repeatSummary(for: $0) }
        overduePrefixLabel = model.text("已逾期")
        overdueCountLabel = (!nextIsOverdue && overdueTotal > 0)
            ? model.text("有 {n} 件已逾期任务").replacingOccurrences(of: "{n}", with: "\(overdueTotal)")
            : nil
        // A selected empty group must not borrow the global next task's title,
        // nor duplicate the group name already shown in the collapsed filter label.
        let emptyTitle = groupID != nil ? model.text("没有待办") : (Self.clean(fallbackTitle) ?? model.bubbleTitle)
        title = filteredEmpty ? model.text("没有符合筛选的任务") : Self.clean(next?.title) ?? (next == nil ? emptyTitle : model.text("未命名任务"))
        group = next.flatMap { model.group(for: $0) }.flatMap { Self.clean($0.name) }
        due = next?.dueDate.flatMap(Self.clean).flatMap { Self.clean(model.dueLabel($0)) }
        isReminder = false
        reminderTimeLabel = nil
        extraPendingReminders = 0
    }

    init(remindedTask: DotistTask, model: AppModel, groupID: String? = nil, state: TaskPanelState? = nil,
         extraPendingCount: Int = 0, now: Date = Date(), calendar: Calendar = .current) {
        let resolvedGroupID = groupID ?? state?.groupID
        let todayISO = TaskRecurrence.civilDateString(for: now, calendar: calendar)
        var open = model.topLevelTasks.filter { $0.parentId == nil && !$0.completed && (resolvedGroupID == nil || $0.category == resolvedGroupID) }
        if let state, state.scope != "done", state.dateFilterActive || state.activeTag != nil {
            let range = state.customStart.map { TaskDateRange($0, state.customEnd ?? $0) }
            open = state.isTodayAgenda
                ? model.todayTaskSections(groupID: resolvedGroupID, tag: state.activeTag, now: now, calendar: calendar).openMatches
                : model.ordered(model.filteredTasks(scope: state.scope, groupID: resolvedGroupID, tag: state.activeTag,
                                                    customRange: range, now: now, calendar: calendar).matches)
        }
        task = remindedTask
        remaining = open.count
        isFocusedTask = false
        focusPrefixLabel = nil
        overdueCount = open.filter { !$0.completed && ($0.dueDate.map { $0 < todayISO } ?? false) }.count
        dueIsOverdue = false
        repeatSummary = remindedTask.parsedRepeat.map { model.repeatSummary(for: $0) }
        overduePrefixLabel = model.text("已逾期")
        overdueCountLabel = nil
        title = Self.clean(remindedTask.title) ?? model.text("未命名任务")
        group = model.group(for: remindedTask).flatMap { Self.clean($0.name) }
        let baseLabel: String
        if let parsed = remindedTask.parsedReminder {
            baseLabel = model.text("{time} 提醒").replacingOccurrences(of: "{time}", with: parsed.timeString)
        } else {
            baseLabel = model.text("到点提醒")
        }
        reminderTimeLabel = baseLabel
        let extra = max(0, extraPendingCount)
        extraPendingReminders = extra
        if extra > 0 {
            let more = model.text("还有 {n} 条提醒").replacingOccurrences(of: "{n}", with: "\(extra)")
            due = "\(baseLabel) · \(more)"
        } else {
            due = baseLabel
        }
        isReminder = true
    }

    static func clean(_ value: String?) -> String? {
        let text = value?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
        return text.isEmpty ? nil : text
    }

    func textWidth(language: String) -> CGFloat {
        let titleWidth = (title as NSString).size(withAttributes: [.font: DotistDesign.nativeFont(13, weight: .medium, language: language)]).width
        let groupWidth = ((group ?? "") as NSString).size(withAttributes: [.font: DotistDesign.nativeFont(12, weight: .semibold, serif: false, language: language)]).width
        var detailParts: [String] = []
        if !isReminder, let focusPrefixLabel {
            detailParts.append(focusPrefixLabel)
        }
        if let due {
            detailParts.append(dueIsOverdue ? "\(overduePrefixLabel) · \(due)" : due)
        }
        if !isReminder, let repeatSummary {
            detailParts.append(repeatSummary)
        }
        if !isReminder, let overdueCountLabel {
            detailParts.append(overdueCountLabel)
        }
        let joinedDetail = detailParts.joined(separator: " · ")
        let detail = (group != nil && !joinedDetail.isEmpty ? " · " : "") + joinedDetail
        let detailWidth = (detail as NSString).size(withAttributes: [.font: DotistDesign.nativeFont(12, language: language)]).width
        return max(titleWidth, groupWidth + detailWidth)
    }
}

