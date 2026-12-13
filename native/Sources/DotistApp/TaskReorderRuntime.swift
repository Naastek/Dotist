import AppKit
import Combine
import DotistCore

enum TaskInsertionSlot: Hashable {
    case before(String, region: String = ""), after(String, region: String = ""), empty(String)
    var region: String {
        switch self {
        case .before(_, let region), .after(_, let region), .empty(let region): region
        }
    }
}

@MainActor
final class TaskReorderRuntime: ObservableObject {
    enum Input {
        case begin(String, CGPoint), move(String, CGPoint), end(String, CGPoint), cancel
    }
    enum Role: Equatable {
        case panel, viewport, row(TaskInsertionSlot), group(String)
    }

    var handleInput: ((Input) -> Void)?
    func send(_ input: Input) { handleInput?(input) }
    @Published var drag: TaskListDrag?
    weak var scrollView: NSScrollView?
    var scrollOriginY: CGFloat { scrollView?.contentView.bounds.minY ?? 0 }

    private weak var pickupPanel: NSView?
    private weak var pickupViewport: NSView?
    private final class WeakPickupView {
        weak var view: NSView?
        let row: TaskListRowFrame?
        let group: TaskListGroupFrame?
        init(_ view: NSView, row: TaskListRowFrame? = nil, group: TaskListGroupFrame? = nil) {
            self.view = view; self.row = row; self.group = group
        }
    }
    private var pickupRows: [TaskInsertionSlot: WeakPickupView] = [:]
    private var pickupGroups: [String: WeakPickupView] = [:]
    private var validRowSlots: Set<TaskInsertionSlot>?

    func setValidRowSlots(_ slots: Set<TaskInsertionSlot>) {
        validRowSlots = slots
    }

    func registerPickup(_ view: NSView, role: Role, row: TaskListRowFrame? = nil, group: TaskListGroupFrame? = nil) {
        switch role {
        case .panel: pickupPanel = view
        case .viewport: pickupViewport = view
        case .row(let slot): pickupRows[slot] = WeakPickupView(view, row: row)
        case .group(let region): pickupGroups[region] = WeakPickupView(view, group: group)
        }
    }

    func removePickup(_ view: NSView, role: Role) {
        switch role {
        case .panel: if pickupPanel === view { pickupPanel = nil }
        case .viewport: if pickupViewport === view { pickupViewport = nil }
        case .row(let slot): if pickupRows[slot]?.view === view { pickupRows[slot] = nil }
        case .group(let region): if pickupGroups[region]?.view === view { pickupGroups[region] = nil }
        }
    }

    func clearRegisteredRows() {
        pickupRows.removeAll(keepingCapacity: true)
        pickupGroups.removeAll(keepingCapacity: true)
    }

    private func pickupFrame(_ view: NSView?) -> CGRect? {
        guard let view, let panel = pickupPanel, panel.window != nil,
              view.window === panel.window else { return nil }
        return panel.convert(view.bounds, from: view)
    }

    var pickupViewportFrame: CGRect? { pickupFrame(pickupViewport) }

    func screenPoint(forListPoint point: CGPoint) -> CGPoint? {
        guard let panel = pickupPanel, let window = panel.window else { return nil }
        let windowPoint = panel.convert(point, to: nil)
        return window.convertPoint(toScreen: windowPoint)
    }

    func pickupFrames(_ cached: [TaskListRowFrame]) -> [TaskListRowFrame] {
        let cached = cached.filter { TaskRowVisibility.hasUsableFrame($0.frame) }
        guard pickupPanel != nil else { return cached }
        var seen: Set<TaskInsertionSlot> = []
        return cached.compactMap { old in
            let slot = TaskInsertionSlot.before(old.task.id, region: old.region)
            guard seen.insert(slot).inserted else { return nil }
            if let validRowSlots, !validRowSlots.contains(slot) { return nil }
            if let source = pickupRows[slot], let view = source.view, view.window != nil {
                guard let frame = pickupFrame(view), TaskRowVisibility.hasUsableFrame(frame) else { return nil }
                var live = source.row ?? old
                live.frame = frame
                return live
            }
            return old
        }
    }

    func pickupGroupFrames(_ cached: [TaskListGroupFrame]) -> [TaskListGroupFrame] {
        guard pickupPanel != nil else { return cached }
        var seen: Set<String> = []
        var result: [TaskListGroupFrame] = []
        for old in cached where seen.insert(old.region).inserted {
            if let source = pickupGroups[old.region], let view = source.view, view.window != nil,
               let frame = pickupFrame(view) {
                let group = source.group ?? old
                result.append(.init(id: group.id, region: group.region, frame: frame, date: group.date))
            } else {
                result.append(old)
            }
        }
        for (region, source) in pickupGroups where seen.insert(region).inserted {
            if let group = source.group, let frame = pickupFrame(source.view) {
                result.append(.init(id: group.id, region: group.region, frame: frame, date: group.date))
            }
        }
        return result
    }

    @discardableResult func scroll(by delta: CGFloat) -> Bool {
        guard let scrollView, let document = scrollView.documentView else { return false }
        let clip = scrollView.contentView
        let old = clip.bounds.origin
        let limit = max(0, document.bounds.height - clip.bounds.height)
        let y = min(limit, max(0, old.y + (document.isFlipped ? delta : -delta)))
        guard abs(y - old.y) > 0.1 else { return false }
        clip.scroll(to: NSPoint(x: old.x, y: y))
        scrollView.reflectScrolledClipView(clip)
        return true
    }
}
