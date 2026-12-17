import AppKit
import DotistCore

/// Pure AppKit flat list entry driving NSTableView cell reuse and drag-slot projection.
struct TaskListEntry: Identifiable, Equatable {
    enum Kind: Equatable {
        case taskRow(TaskListRowFrame)
        case groupHeader(group: DotistGroup, region: String, date: String?, empty: Bool, afterTaskID: String?, inset: CGFloat, visible: Bool)
        case sectionHeader(title: String, key: String, danger: Bool, gap: CGFloat, identifier: String, dropGroup: DotistGroup?, dropRegion: String?, dropDate: String?, actionTitle: String? = nil)
        case disclosure(title: String, key: String, upcoming: Bool, expanded: Bool, gap: CGFloat)
        case completedGroupHeader(group: DotistGroup, count: Int, key: String, gap: CGFloat)
        case draftRow(afterTask: DotistTask, depth: Int)
        case groupDraft(group: DotistGroup)
        case spacer(height: CGFloat)
    }

    let id: String
    var expanded = true
    var row: TaskListRowFrame? = nil
    var group: TaskListGroupFrame? = nil
    var kind: Kind

    static func insertionIndex(_ slot: TaskInsertionSlot, in entries: [TaskListEntry]) -> Int {
        switch slot {
        case .before(let id, let region):
            return entries.firstIndex { $0.row?.task.id == id && $0.row?.region == region } ?? entries.count
        case .after(let id, let region):
            return entries.firstIndex { $0.row?.task.id == id && $0.row?.region == region }.map { $0 + 1 } ?? entries.count
        case .empty(let region):
            return entries.lastIndex { $0.row?.region == region || $0.group?.region == region }.map { $0 + 1 } ?? entries.count
        }
    }
}
