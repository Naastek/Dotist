import AppKit
import CoreText
import DotistCore

/// One source for the strip's task, metadata, count and measured width. Group identity
/// is an ID, never a display name (names can be empty, duplicated or renamed).
@MainActor
struct BubbleContent {
    static let titleFontSize: CGFloat = 13.5
    static let metaFontSize: CGFloat = 11.5
    static let inlineMetaGap: CGFloat = 18

    let task: DotistTask?
    let title: String
    let group: String?
    let due: String?
    let scaleTimeOrDate: String?
    let dueIsOverdue: Bool
    let overdueCount: Int
    let repeatSummary: String?
    let remaining: Int
    let isFocusedTask: Bool
    let isReminder: Bool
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
        let overdueTotal = open.filter { !$0.completed && ($0.dueDate.map { $0 < todayISO } ?? false) }.count
        overdueCount = overdueTotal
        let nextIsOverdue = next.map { !$0.completed && ($0.dueDate.map { $0 < todayISO } ?? false) } ?? false
        dueIsOverdue = nextIsOverdue
        repeatSummary = next?.parsedRepeat.map { model.repeatSummary(for: $0) }
        // A selected empty group must not borrow the global next task's title,
        // nor duplicate the group name already shown in the collapsed filter label.
        let emptyTitle = groupID != nil ? model.text("没有待办") : (Self.clean(fallbackTitle) ?? model.bubbleTitle)
        title = filteredEmpty ? model.text("没有符合筛选的任务") : Self.clean(next?.title) ?? (next == nil ? emptyTitle : model.text("未命名任务"))
        group = next.flatMap { model.group(for: $0) }.flatMap { Self.clean($0.name) }
        let rawDue = next?.dueDate.flatMap(Self.clean)
        due = rawDue.flatMap { Self.clean(model.dueLabel($0)) }
        scaleTimeOrDate = rawDue.flatMap(Self.compactDateScale) ?? due
        isReminder = false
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
        overdueCount = open.filter { !$0.completed && ($0.dueDate.map { $0 < todayISO } ?? false) }.count
        dueIsOverdue = false
        repeatSummary = remindedTask.parsedRepeat.map { model.repeatSummary(for: $0) }
        title = Self.clean(remindedTask.title) ?? model.text("未命名任务")
        group = model.group(for: remindedTask).flatMap { Self.clean($0.name) }
        let rawDue = remindedTask.dueDate.flatMap(Self.clean)
        let timeOrDate: String?
        if let parsed = remindedTask.parsedReminder {
            timeOrDate = parsed.timeString
        } else {
            timeOrDate = rawDue.flatMap(Self.compactDateScale)
        }
        let extra = max(0, extraPendingCount)
        if extra > 0 {
            if let timeOrDate {
                scaleTimeOrDate = "\(timeOrDate) +\(extra)"
            } else {
                scaleTimeOrDate = "+\(extra)"
            }
        } else {
            scaleTimeOrDate = timeOrDate
        }
        due = scaleTimeOrDate
        isReminder = true
    }

    static func clean(_ value: String?) -> String? {
        let text = value?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
        return text.isEmpty ? nil : text
    }

    /// Formats `YYYY-MM-DD` into compact instrument scale `MM.dd` (e.g. `12.20`) so dates never truncate in the monoline strip.
    static func compactDateScale(_ isoDate: String) -> String? {
        let parts = isoDate.split(separator: "-")
        guard parts.count == 3,
              parts[1].count == 2,
              parts[2].count == 2,
              parts[1].allSatisfy(\.isNumber),
              parts[2].allSatisfy(\.isNumber) else {
            return nil
        }
        return "\(parts[1]).\(parts[2])"
    }

    func inlineMetadata(excluding filter: [String] = []) -> String? {
        let visibleGroup = group.flatMap { (!isReminder && filter.contains($0)) ? nil : $0 }
        let parts = [visibleGroup, scaleTimeOrDate].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func metaFont(language: String) -> NSFont {
        let base = DotistDesign.nativeFont(metaFontSize, weight: .regular, language: language)
        let features: [[NSFontDescriptor.FeatureKey: Int]] = [[
            .typeIdentifier: kNumberSpacingType,
            .selectorIdentifier: kMonospacedNumbersSelector,
        ]]
        let descriptor = base.fontDescriptor.addingAttributes([.featureSettings: features])
        return NSFont(descriptor: descriptor, size: metaFontSize) ?? base
    }

    static func typographicWidth(of attributed: NSAttributedString) -> CGFloat {
        guard attributed.length > 0 else { return 0 }
        let line = CTLineCreateWithAttributedString(attributed)
        return ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
    }

    func textWidth(language: String, excluding filter: [String] = []) -> CGFloat {
        let titleFont = DotistDesign.nativeFont(Self.titleFontSize, weight: .medium, language: language)
        let titleAttr = NSAttributedString(string: title, attributes: [.font: titleFont])
        let titleWidth = Self.typographicWidth(of: titleAttr)
        guard let meta = inlineMetadata(excluding: filter) else {
            return titleWidth + 2
        }
        let metaAttr = NSAttributedString(string: meta, attributes: [.font: Self.metaFont(language: language)])
        let metaWidth = Self.typographicWidth(of: metaAttr)
        return titleWidth + Self.inlineMetaGap + metaWidth + 2
    }
}
