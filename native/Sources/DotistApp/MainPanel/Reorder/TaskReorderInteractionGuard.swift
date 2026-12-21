import AppKit
import DotistCore

/// Pure AppKit event monitor guarding window background drags, Escape cancel, undo/redo, and outside-editor dismissal.
final class TaskReorderInteractionGuardView: NSView {
    var rowFrames: [CGRect] = []
    var dragging = false
    var cancel: () -> Void = {}
    var undoRedo: (Bool) -> Bool = { _ in false }
    var dismissEditor: () -> Void = {}
    var dismissEditorAfterControlClick: () -> Void = {}
    var onPointerDown: (Bool) -> Void = { _ in }
    var onPointerDragged: (NSEvent) -> Void = { _ in }
    var onPointerEnded: (NSEvent) -> Void = { _ in }
    var onPointerUp: () -> Void = {}

    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private weak var guardedWindow: NSWindow?
    private var originalBackgroundMovement: Bool?
    private var originalMovable: Bool?
    private var pointerActive = false

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard let window else { return }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleSessionInterrupted() }
            },
            center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleSessionInterrupted() }
            },
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleSessionInterrupted() }
            },
            center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.restoreWindowMovement() }
            }
        ]
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .keyDown]) { [weak self] event in
            guard let self else { return event }
            return self.handleLocalEvent(event)
        }
        TaskDragDiagnostics.record("native.guard-installed", fields: ["windowNumber": "\(window.windowNumber)"])
    }

    private func handleSessionInterrupted() {
        cancel()
        restoreWindowMovement()
    }

    private func hitTestWindowPoint(_ locationInWindow: NSPoint) -> NSView? {
        guard let content = self.window?.contentView else { return nil }
        let pointInSuperview = content.superview.map { $0.convert(locationInWindow, from: nil) } ?? locationInWindow
        return content.hitTest(pointInSuperview)
    }

    func handleLocalEvent(_ event: NSEvent) -> NSEvent? {
        if TaskDragDiagnostics.enabled, event.window === self.window,
           [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type) {
            let point = self.convert(event.locationInWindow, from: nil)
            let hit = hitTestWindowPoint(event.locationInWindow)
            TaskDragDiagnostics.record("native.\(event.type)", fields: [
                "windowNumber": "\(event.windowNumber)", "windowPoint": "\(event.locationInWindow)",
                "guardPoint": "\(point)", "guardFrame": "\(frame)", "windowFrame": "\(String(describing: self.window?.frame))",
                "rowHits": "\(rowFrames.filter { $0.contains(point) }.count)", "rowCount": "\(rowFrames.count)",
                "hitClass": hit.map { String(describing: type(of: $0)) } ?? "nil",
                "dragging": "\(dragging)", "movableByBackground": "\(self.window?.isMovableByWindowBackground == true)"
            ])
        }
        if event.type == .leftMouseDragged, event.window === self.window {
            onPointerDragged(event)
            return event
        }
        if event.type == .leftMouseUp {
            if event.window === self.window || dragging || pointerActive {
                onPointerEnded(event)
                restoreWindowMovement()
            }
            return event
        }
        guard event.window === self.window else { return event }
        if let redo = TaskPanelUndoShortcut.redo(for: event, responder: self.window?.firstResponder), undoRedo(redo) {
            return nil
        }
        if event.type == .keyDown, event.keyCode == 53, dragging {
            TaskDragDiagnostics.record("native.escape-cancel")
            cancel()
            restoreWindowMovement()
            return nil
        }
        if event.type == .leftMouseDown {
            restoreWindowMovement()
            pointerActive = true
            let hit = hitTestWindowPoint(event.locationInWindow)
            let activeEditor = self.window?.firstResponder as? TaskTextView
            let hitTaskEditor = (hit is TaskTextView) || (activeEditor.map { hit === $0 || hit?.isDescendant(of: $0) == true } ?? false)
            let hitInteractiveControl = (hit is NSButton) || (hit is TaskCheckmarkView)
            let hitActiveEditorRowAction: Bool = {
                guard let button = hit as? NSButton else { return false }
                var ancestor: NSView? = button.superview
                while let current = ancestor {
                    if let rowCell = current as? TaskRowCellView, rowCell.hasActiveInlineEditor { return true }
                    if let draftCell = current as? DraftRowCellView, draftCell.hasActiveEditor { return true }
                    ancestor = current.superview
                }
                return false
            }()
            onPointerDown(hitTaskEditor)
            if !hitTaskEditor {
                if hitActiveEditorRowAction {
                    // Right-side controls on the actively edited/draft row manage their own
                    // focus/save/popover lifecycle without prematurely tearing down the editor.
                } else if hitInteractiveControl {
                    // Defer editor/draft dismissal until after the button/checkmark tracks and fires
                    // its own click action; synchronous table reload here would hide hover actions
                    // or shift rows before AppKit's hitTest dispatches mouseDown to the control.
                    dismissEditorAfterControlClick()
                } else {
                    dismissEditor()
                    if activeEditor != nil, !(hit is NSTextField), !(hit is NSTextView) {
                        self.window?.makeFirstResponder(nil)
                    }
                }
            }
            if rowFrames.contains(where: { $0.contains(self.convert(event.locationInWindow, from: nil)) }) {
                guardedWindow = self.window
                originalBackgroundMovement = self.window?.isMovableByWindowBackground
                originalMovable = self.window?.isMovable
                self.window?.isMovableByWindowBackground = false
                if event.modifierFlags.contains(.command) { self.window?.isMovable = false }
                TaskDragDiagnostics.record("native.disable-background-movement")
            }
        }
        return event
    }

    private func restoreWindowMovement() {
        let wasActive = pointerActive
        pointerActive = false
        if wasActive { onPointerUp() }
        if let originalBackgroundMovement { guardedWindow?.isMovableByWindowBackground = originalBackgroundMovement }
        if let originalMovable { guardedWindow?.isMovable = originalMovable }
        originalMovable = nil
        originalBackgroundMovement = nil
        guardedWindow = nil
    }

    func stop() {
        if monitor != nil { TaskDragDiagnostics.record("native.guard-stopped") }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        restoreWindowMovement()
    }

    isolated deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }
}

enum TaskPanelUndoShortcut {
    static func redo(for event: NSEvent, responder: NSResponder?) -> Bool? {
        guard event.type == .keyDown,
              event.charactersIgnoringModifiers?.lowercased() == "z" else { return nil }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags == [.command] || flags == [.command, .shift] else { return nil }
        if let editor = responder as? NSTextView, editor.isEditable { return nil }
        if let field = responder as? NSTextField, field.isEditable { return nil }
        return flags.contains(.shift)
    }
}
