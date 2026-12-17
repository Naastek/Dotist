import AppKit
import Combine
import DotistCore

struct TaskSelection: Equatable {
    var ids: Set<String> = []
    var anchor: String?
    mutating func click(_ id: String, order: [String], shift: Bool, command: Bool) {
        if shift, let anchor, let a = order.firstIndex(of: anchor), let b = order.firstIndex(of: id) {
            ids = Set(order[min(a, b)...max(a, b)])
        } else if command {
            if !ids.insert(id).inserted { ids.remove(id) }
            anchor = id
        } else { ids = []; anchor = id }
    }
    mutating func clear() { ids = []; anchor = nil }
    func last(in order: [String]) -> String? { order.last { ids.contains($0) } }
}

@MainActor final class TaskRowSelection: ObservableObject {
    let id: String
    @Published var selected = false
    @Published var focusable = false
    let focusRequest = PassthroughSubject<Void, Never>()
    private var focusRequestObserver: AnyCancellable?
    fileprivate var onFocusRequested: ((String) -> Void)?
    fileprivate var onFocusStateChanged: ((String, Bool) -> Void)?

    init(
        id: String = "",
        focusable: Bool = false,
        onFocusRequested: ((String) -> Void)? = nil,
        onFocusStateChanged: ((String, Bool) -> Void)? = nil
    ) {
        self.id = id
        self.focusable = focusable
        self.onFocusRequested = onFocusRequested
        self.onFocusStateChanged = onFocusStateChanged
        focusRequestObserver = focusRequest.sink { [weak self] in
            guard let self else { return }
            self.onFocusRequested?(self.id)
        }
    }

    func notifyFocusChanged(_ focused: Bool) {
        onFocusStateChanged?(id, focused)
    }
}

/// Roving focus and per-row selection controller without global list invalidation.
@MainActor final class TaskSelectionController: ObservableObject {
    private struct PendingKeepFocus {
        let id: String
        let assertKeyboardFocus: Bool
        let scroll: Bool
    }

    private(set) var value = TaskSelection()
    private(set) var focusTargetID: String?
    private(set) var activeFocusedID: String?
    private var lastVisibleOrder: [String] = []
    private var pendingKeepFocus: PendingKeepFocus?
    var onFocusTargetChanged: ((String?, String?) -> Void)?
    var onSelectionChanged: ((Set<String>) -> Void)?
    var onKeyboardFocusRequested: ((String) -> Void)?
    let navigation = PassthroughSubject<String, Never>()
    private var rows: [String: TaskRowSelection] = [:]

    func row(_ id: String) -> TaskRowSelection {
        if let row = rows[id] { return row }
        let isInitialTarget = focusTargetID == nil || focusTargetID == id
        if isInitialTarget { focusTargetID = id }
        let row = TaskRowSelection(
            id: id,
            focusable: isInitialTarget,
            onFocusRequested: { [weak self] target in
                self?.setFocusTarget(target)
            },
            onFocusStateChanged: { [weak self] target, focused in
                guard let self else { return }
                if focused {
                    self.activeFocusedID = target
                } else if self.activeFocusedID == target {
                    self.activeFocusedID = nil
                }
            }
        )
        row.selected = value.ids.contains(id)
        rows[id] = row
        return row
    }

    func setFocusTarget(_ id: String?) {
        guard focusTargetID != id else {
            if let id, let row = rows[id], !row.focusable { row.focusable = true }
            return
        }
        let previous = focusTargetID
        if let previous, let row = rows[previous], row.focusable {
            row.focusable = false
        }
        focusTargetID = id
        if let id, let row = rows[id], !row.focusable {
            row.focusable = true
        }
        onFocusTargetChanged?(previous, id)
    }

    static func recoverFocusTarget(
        previousTarget: String?,
        previousOrder: [String],
        currentOrder: [String]
    ) -> String? {
        guard !currentOrder.isEmpty else { return nil }
        if let previousTarget, currentOrder.contains(previousTarget) {
            return previousTarget
        }
        let currentSet = Set(currentOrder)
        if let previousTarget, let oldIndex = previousOrder.firstIndex(of: previousTarget) {
            if oldIndex + 1 < previousOrder.count {
                for candidate in previousOrder[(oldIndex + 1)...] where currentSet.contains(candidate) {
                    return candidate
                }
            }
            if oldIndex > 0 {
                for candidate in previousOrder[..<oldIndex].reversed() where currentSet.contains(candidate) {
                    return candidate
                }
            }
        }
        return currentOrder.first
    }

    func keepFocus(on id: String, assertKeyboardFocus: Bool = false, scroll: Bool = false) {
        pendingKeepFocus = PendingKeepFocus(id: id, assertKeyboardFocus: assertKeyboardFocus, scroll: scroll)
        if lastVisibleOrder.contains(id) || rows[id] != nil {
            setFocusTarget(id)
        }
    }

    func ensureValidFocusTarget(in order: [String], restoreFocusIfNeeded: Bool = false) {
        let validIDs = Set(order)
        if rows.count > validIDs.count + 32 {
            rows = rows.filter { key, _ in
                validIDs.contains(key) || value.ids.contains(key) || key == focusTargetID || key == pendingKeepFocus?.id
            }
        }
        if let pending = pendingKeepFocus {
            if order.contains(pending.id) {
                pendingKeepFocus = nil
                setFocusTarget(pending.id)
                lastVisibleOrder = order
                if pending.scroll {
                    navigation.send(pending.id)
                }
                if pending.assertKeyboardFocus, !(NSApp?.keyWindow?.firstResponder is NSTextView) {
                    row(pending.id).focusRequest.send()
                    onKeyboardFocusRequested?(pending.id)
                }
                return
            } else if order != lastVisibleOrder || order.isEmpty {
                pendingKeepFocus = nil
            }
        }
        let previousTarget = focusTargetID
        let hadActiveFocus = restoreFocusIfNeeded || (previousTarget != nil && activeFocusedID == previousTarget)
        let recovered = Self.recoverFocusTarget(
            previousTarget: previousTarget,
            previousOrder: lastVisibleOrder,
            currentOrder: order
        )
        setFocusTarget(recovered)
        lastVisibleOrder = order
        if hadActiveFocus,
           let recovered,
           recovered != previousTarget,
           !(NSApp?.keyWindow?.firstResponder is NSTextView) {
            navigation.send(recovered)
            row(recovered).focusRequest.send()
            onKeyboardFocusRequested?(recovered)
        }
    }

    func update(_ operation: (inout TaskSelection) -> Void) {
        let old = value.ids
        operation(&value)
        let changed = old.symmetricDifference(value.ids)
        for id in changed { rows[id]?.selected = value.ids.contains(id) }
        if !changed.isEmpty { onSelectionChanged?(changed) }
    }
}
