import AppKit

/// Base top-down flipped NSView.
class FlippedView: NSView {
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Pure AppKit window drag background region.
/// Uses manual window origin dragging for borderless panels so edge tiling is never triggered.
final class WindowDragHandleView: NSView {
    var onClick: () -> Void = {}
    var allowsManualDrag = true
    private var down: (mouse: NSPoint, origin: NSPoint)?
    private var dragged = false

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        guard allowsManualDrag, let window else {
            onClick()
            return
        }
        down = (NSEvent.mouseLocation, window.frame.origin)
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down, let window else { return }
        let point = NSEvent.mouseLocation
        let dx = point.x - down.mouse.x
        let dy = point.y - down.mouse.y
        guard dragged || hypot(dx, dy) > 3 else { return }
        dragged = true
        window.setFrameOrigin(NSPoint(x: down.origin.x + dx, y: down.origin.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        guard down != nil else { return }
        down = nil
        let wasDragged = dragged
        dragged = false
        if !wasDragged, bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick()
        }
    }
}
