import AppKit
import DotistCore

/// Display copy and creation defaults share the exact filter semantics.
struct TaskEmptyState: Equatable {
    let title: String
    let hint: String?
    let allowsAdding: Bool
    let groupID: String
    let dueDate: String?
    static let addTitle = "添加任务"
    static let addAccessibilityLabel = "在这里添加任务"

    init(scope: String, groupID: String?, customRange: TaskDateRange? = nil,
         now: Date = Date(), calendar: Calendar = .current) {
        self.groupID = groupID ?? DotistGroup.inboxID
        allowsAdding = customRange != nil || !["done", "overdue"].contains(scope)
        hint = allowsAdding ? "写下一件小事，或在下方输入栏添加。" : nil
        if customRange != nil { title = "这个日期范围内没有任务" }
        else {
            switch scope {
            case "today": title = "今天没有安排"
            case TaskPlanScope.today.rawValue: title = "没有今日计划"
            case TaskPlanScope.week.rawValue: title = "没有本周计划"
            case "tomorrow": title = "明天没有任务"
            case "week": title = "本周没有任务"
            case "nextweek": title = "下周没有任务"
            case "next7": title = "未来 7 天没有任务"
            case "overdue": title = "没有已逾期的任务"
            case "undated": title = "没有无日期的任务"
            case "done": title = "还没有已完成的任务"
            default: title = groupID == nil ? "这里什么都没有" : "这个分组还没有任务"
            }
        }
        if let customRange { dueDate = customRange.start }
        else if ["today", "tomorrow", "week", "nextweek", "next7"].contains(scope) {
            dueDate = TaskFiltering([], now: now, calendar: calendar).range(scope: scope).start
        } else { dueDate = nil }
    }
}

/// Pure CoreGraphics vertical placement helper: positions the empty-state block at 38% of the list viewport.
enum TaskEmptyStateLayout {
    static func top(height: CGFloat, contentHeight: CGFloat, minimumTop: CGFloat = 0) -> CGFloat {
        max(minimumTop, min(height - contentHeight, height * 0.38 - contentHeight / 2))
    }
}
