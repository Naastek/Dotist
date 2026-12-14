import AppKit

/// Perimeter resize zones on borderless rounded floating panels.
enum PanelResizeEdge: Equatable, CaseIterable {
    case top
    case bottom
    case left
    case right
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight

    var cursorPosition: NSCursor.FrameResizePosition {
        switch self {
        case .top: return .top
        case .bottom: return .bottom
        case .left: return .left
        case .right: return .right
        case .topLeft: return .topLeft
        case .topRight: return .topRight
        case .bottomLeft: return .bottomLeft
        case .bottomRight: return .bottomRight
        }
    }

    var includesLeft: Bool { self == .left || self == .topLeft || self == .bottomLeft }
    var includesRight: Bool { self == .right || self == .topRight || self == .bottomRight }
    var includesTop: Bool { self == .top || self == .topLeft || self == .topRight }
    var includesBottom: Bool { self == .bottom || self == .bottomLeft || self == .bottomRight }
}

/// Pure geometry helpers for borderless rounded-corner window resize detection and clamping.
enum PanelResizeGeometry {
    static let edgeThickness: CGFloat = 6
    static let cornerRadius: CGFloat = DotistDesign.windowCornerRadius
    /// Concentric inner boundary (panel R=20, content inset=8 -> inner R=12) leaves a 7.5pt curved corner bezel.
    static let innerCornerRadius: CGFloat = 12.5

    /// Determines which edge or rounded corner `point` (in flipped bounds coordinates: y=0 at top) lies on.
    static func edge(
        at point: CGPoint,
        in bounds: CGRect,
        edgeThickness: CGFloat = edgeThickness,
        cornerRadius: CGFloat = cornerRadius,
        innerCornerRadius: CGFloat = innerCornerRadius
    ) -> PanelResizeEdge? {
        let w = bounds.width
        let h = bounds.height
        guard w >= cornerRadius * 2, h >= cornerRadius * 2, bounds.contains(point) else { return nil }

        let x = point.x - bounds.minX
        let y = point.y - bounds.minY

        // 4 rounded corner quadrants (20x20 each) using concentric radial distance so the entire visible
        // curved glass rim responds without stealing clicks from corner controls or the bottom composer pill.
        if x < cornerRadius && y < cornerRadius {
            if hypot(x - cornerRadius, y - cornerRadius) >= innerCornerRadius { return .topLeft }
        } else if x > w - cornerRadius && y < cornerRadius {
            if hypot(x - (w - cornerRadius), y - cornerRadius) >= innerCornerRadius { return .topRight }
        } else if x < cornerRadius && y > h - cornerRadius {
            if hypot(x - cornerRadius, y - (h - cornerRadius)) >= innerCornerRadius { return .bottomLeft }
        } else if x > w - cornerRadius && y > h - cornerRadius {
            if hypot(x - (w - cornerRadius), y - (h - cornerRadius)) >= innerCornerRadius { return .bottomRight }
        }

        // 4 straight edge strips.
        if y <= edgeThickness { return .top }
        if y >= h - edgeThickness { return .bottom }
        if x <= edgeThickness { return .left }
        if x >= w - edgeThickness { return .right }
        return nil
    }

    /// Computes the next window frame in macOS screen coordinates (+y upward) for a drag delta from startFrame.
    static func resizedFrame(
        from startFrame: NSRect,
        edge: PanelResizeEdge,
        delta: CGPoint,
        minSize: NSSize,
        maxSize: NSSize = NSSize(width: 10000, height: 10000),
        visibleFrame: NSRect? = nil
    ) -> NSRect {
        let minW = max(1, minSize.width)
        let minH = max(1, minSize.height)
        let maxW = max(minW, maxSize.width)
        let maxH = max(minH, maxSize.height)

        var x = startFrame.minX
        var y = startFrame.minY
        var w = startFrame.width
        var h = startFrame.height

        if edge.includesRight {
            w = min(maxW, max(minW, startFrame.width + delta.x))
        } else if edge.includesLeft {
            w = min(maxW, max(minW, startFrame.width - delta.x))
            x = startFrame.maxX - w
        }

        if edge.includesTop {
            var nextH = min(maxH, max(minH, startFrame.height + delta.y))
            if let visibleFrame {
                let topLimit = max(minH, visibleFrame.maxY - startFrame.minY)
                nextH = min(nextH, topLimit)
            }
            h = nextH
        } else if edge.includesBottom {
            h = min(maxH, max(minH, startFrame.height - delta.y))
            y = startFrame.maxY - h
        }

        return NSRect(x: x.rounded(), y: y.rounded(), width: w.rounded(), height: h.rounded())
    }
}

/// Transparent perimeter overlay for borderless floating glass panels.
/// Displays native macOS 15+ edge/corner frame-resize cursors (even on non-activating panels)
/// and handles smooth drag-resizing along all 4 edges and 4 rounded corners.
@MainActor
final class PanelResizeBorderView: FlippedView {
    var isResizable = true {
        didSet {
            guard isResizable != oldValue else { return }
            if !isResizable {
                resetResizeCursorIfNeeded()
            }
            updateTrackingAreas()
        }
    }

    var onLiveResizeChange: ((Bool) -> Void)?

    private var perimeterAreas: [NSTrackingArea] = []
    private var isShowingResizeCursor = false
    private var isDragging = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        isResizable
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isResizable, !isHidden, window?.styleMask.contains(.resizable) == true else { return nil }
        let local = convert(point, from: superview)
        guard PanelResizeGeometry.edge(at: local, in: bounds) != nil else { return nil }
        return self
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in perimeterAreas {
            removeTrackingArea(area)
        }
        perimeterAreas.removeAll()

        guard isResizable, bounds.width >= PanelResizeGeometry.cornerRadius * 2,
              bounds.height >= PanelResizeGeometry.cornerRadius * 2 else { return }

        let w = bounds.width
        let h = bounds.height
        let c = PanelResizeGeometry.cornerRadius
        let t = PanelResizeGeometry.edgeThickness
        let options: NSTrackingArea.Options = [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways]

        let rects: [CGRect] = [
            // 4 corner quadrants
            CGRect(x: 0, y: 0, width: c, height: c),
            CGRect(x: w - c, y: 0, width: c, height: c),
            CGRect(x: 0, y: h - c, width: c, height: c),
            CGRect(x: w - c, y: h - c, width: c, height: c),
            // 4 straight edge strips between corners
            CGRect(x: c, y: 0, width: max(0, w - c * 2), height: t),
            CGRect(x: c, y: h - t, width: max(0, w - c * 2), height: t),
            CGRect(x: 0, y: c, width: t, height: max(0, h - c * 2)),
            CGRect(x: w - t, y: c, width: t, height: max(0, h - c * 2)),
        ]

        for rect in rects where rect.width > 0 && rect.height > 0 {
            let area = NSTrackingArea(rect: rect, options: options, owner: self, userInfo: nil)
            addTrackingArea(area)
            perimeterAreas.append(area)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        updateCursor(for: event)
    }

    override func mouseMoved(with event: NSEvent) {
        updateCursor(for: event)
    }

    override func cursorUpdate(with event: NSEvent) {
        updateCursor(for: event)
    }

    override func mouseExited(with event: NSEvent) {
        guard !isDragging else { return }
        let local = convert(event.locationInWindow, from: nil)
        if let edge = currentEdge(at: local) {
            cursor(for: edge).set()
            isShowingResizeCursor = true
        } else {
            resetResizeCursorIfNeeded()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isResizable, let window, window.styleMask.contains(.resizable) else {
            super.mouseDown(with: event)
            return
        }
        let local = convert(event.locationInWindow, from: nil)
        guard let edge = PanelResizeGeometry.edge(at: local, in: bounds) else {
            super.mouseDown(with: event)
            return
        }

        isDragging = true
        var didResize = false
        let startFrame = window.frame
        let startMouse = NSEvent.mouseLocation
        let minSize = window.minSize
        let maxSize = window.maxSize
        let visibleFrame = (window.screen ?? NSScreen.main)?.visibleFrame

        cursor(for: edge).set()
        isShowingResizeCursor = true

        window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .infinity, mode: .eventTracking) { [weak self, weak window] tracked, stop in
            guard let self, let window, let tracked else {
                stop.pointee = true
                return
            }
            switch tracked.type {
            case .leftMouseDragged:
                let now = NSEvent.mouseLocation
                let delta = CGPoint(x: now.x - startMouse.x, y: now.y - startMouse.y)
                let nextFrame = PanelResizeGeometry.resizedFrame(
                    from: startFrame,
                    edge: edge,
                    delta: delta,
                    minSize: minSize,
                    maxSize: maxSize,
                    visibleFrame: visibleFrame
                )
                if nextFrame != window.frame {
                    if !didResize {
                        didResize = true
                        self.onLiveResizeChange?(true)
                        NotificationCenter.default.post(name: NSWindow.willStartLiveResizeNotification, object: window)
                    }
                    window.setFrame(nextFrame, display: true)
                }
                self.cursor(for: edge).set()
            case .leftMouseUp:
                stop.pointee = true
            default:
                break
            }
        }

        isDragging = false
        if didResize {
            onLiveResizeChange?(false)
            NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: window)
        }

        let screenPoint = NSEvent.mouseLocation
        let winPoint = window.convertPoint(fromScreen: screenPoint)
        let endLocal = convert(winPoint, from: nil)
        if let endEdge = currentEdge(at: endLocal) {
            cursor(for: endEdge).set()
            isShowingResizeCursor = true
        } else {
            resetResizeCursorIfNeeded()
        }
    }

    private func currentEdge(at localPoint: NSPoint) -> PanelResizeEdge? {
        guard isResizable, !isHidden, window?.styleMask.contains(.resizable) == true else { return nil }
        return PanelResizeGeometry.edge(at: localPoint, in: bounds)
    }

    private func updateCursor(for event: NSEvent) {
        guard !isDragging else { return }
        let local = convert(event.locationInWindow, from: nil)
        if let edge = currentEdge(at: local) {
            cursor(for: edge).set()
            isShowingResizeCursor = true
        } else {
            resetResizeCursorIfNeeded()
        }
    }

    private func resetResizeCursorIfNeeded() {
        guard isShowingResizeCursor else { return }
        isShowingResizeCursor = false
        NSCursor.arrow.set()
    }

    private func cursor(for edge: PanelResizeEdge) -> NSCursor {
        var directions: NSCursor.FrameResizeDirection.Set = .all
        if let window {
            let atMinW = window.frame.width <= window.minSize.width + 0.5
            let atMinH = window.frame.height <= window.minSize.height + 0.5
            if (edge == .left || edge == .right) && atMinW {
                directions = .outward
            } else if (edge == .top || edge == .bottom) && atMinH {
                directions = .outward
            } else if (edge.includesLeft || edge.includesRight) && (edge.includesTop || edge.includesBottom) && atMinW && atMinH {
                directions = .outward
            }
        }
        return NSCursor.frameResize(position: edge.cursorPosition, directions: directions)
    }
}
