import AppKit
import Combine
import DotistCore
import QuartzCore

/// Dedicated non-activating panel subclass that opts into active macOS 26/27 Liquid Glass compositing
/// (matching DotistPanel) so NSGlassEffectView never degrades to flat inactive grey.
private final class SideTabPanel: NSPanel {
    @objc(_hasActiveAppearance)
    func dotistHasActiveGlassAppearance() -> Bool { true }

    /// Preserve full transparent optical shadow padding even when the main panel sits flush against screen edges.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Automatically hides at rest when on the default "All" view (`groupID == nil`) and reveals on left-edge hover or task drag.
@MainActor
final class SideTabsController: NSObject {
    struct Environment {
        var time: @MainActor () -> TimeInterval = { CACurrentMediaTime() }
        var mouse: @MainActor () -> CGPoint = { NSEvent.mouseLocation }
        var mouseButtons: @MainActor () -> Int = { NSEvent.pressedMouseButtons }
        var visible: @MainActor (NSPanel) -> Bool = { $0.isVisible && $0.isOnActiveSpace }
        var visibleMinX: @MainActor (NSPanel) -> CGFloat = { ($0.screen ?? NSScreen.main)?.visibleFrame.minX ?? $0.frame.minX }
        var reduceMotion: @MainActor () -> Bool = { DotistMotion.shouldReduceMotion }
        var desktopEvents = true
        var inputMonitors = true
    }

    private let environment: Environment
    private var entrance = SideTabEntrance()
    private(set) var renderedRows: [SideTabLayout] = []
    private(set) var renderedRailFrame: CGRect = .zero
    private let parent: NSPanel
    private let model: AppModel
    private let state: TaskPanelState
    private let motion: PanelMotion
    let window: NSPanel
    private let canvasView = SideTabsCanvasView()
    private var displayTarget: WeakDisplayLinkTarget?
    private(set) var displayLink: CADisplayLink?
    private var observers: [NSObjectProtocol] = []
    private var spaceObserver: NSObjectProtocol?
    private var accessibilityObserver: NSObjectProtocol?
    private var observations: [AnyCancellable] = []
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var pointerInterest = CGRect.null
    private var pointerWasInside = false
    private var pointerAnimationRunning = false
    private var hiddenSynchronized = false
    private var hostVisibleCache: (windowVisible: Bool, value: Bool)?
    var isDisplayLinkPaused: Bool { displayLink?.isPaused ?? true }

    private(set) var expanded = false
    private var collapseWork: DispatchWorkItem?
    private var expansion = SideTabExpansion()
    private var press: (id: String, point: CGPoint, order: [String], expanded: Bool)?
    private var taskDragPoint: CGPoint?
    private(set) var dropTargetID: String?
    private var dragging = false
    private var deltaY: CGFloat = 0
    private var preview: [String]?
    private var pendingOrder: [String]?
    private var measuredWidths: [String: CGFloat] = [:]
    private var stopped = false
    private var placement = SideTabPlacement()
    private var childOrder: NSWindow.OrderingMode = .below

    init(parent: NSPanel, model: AppModel, state: TaskPanelState, motion: PanelMotion, environment: Environment = Environment()) {
        self.environment = environment
        self.parent = parent; self.model = model; self.state = state; self.motion = motion
        window = SideTabPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        window.identifier = NSUserInterfaceItemIdentifier("dotist.side-tabs")
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.alphaValue = 0
        window.isReleasedWhenClosed = false
        window.isMovable = false
        window.isMovableByWindowBackground = false
        window.collectionBehavior = parent.collectionBehavior

        canvasView.onPointer = { [weak self] id, type, point in
            self?.pointer(id, type: type, at: point)
        }
        canvasView.onSelect = { [weak self] groupID in
            self?.state.groupID = groupID
        }
        window.acceptsMouseMovedEvents = true
        parent.acceptsMouseMovedEvents = true
        window.contentView = canvasView
        parent.addChildWindow(window, ordered: .below)

        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification,
                     NSWindow.didChangeOcclusionStateNotification, NSWindow.didDeminiaturizeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if name != NSWindow.didMoveNotification && name != NSWindow.didResizeNotification {
                        self?.hostVisibleCache = nil
                    }
                    self?.synchronize()
                }
            })
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.synchronize() }
        })
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.hostVisibleCache = nil
                self?.synchronize()
            }
        }
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.synchronize() }
        }
        let target = WeakDisplayLinkTarget { [weak self] _ in
            guard let self else { return false }
            self.synchronize()
            return true
        }
        displayTarget = target
        displayLink = parent.displayLink(target: target, selector: #selector(WeakDisplayLinkTarget.tick(_:)))
        displayLink?.isPaused = true
        displayLink?.add(to: .main, forMode: .common)

        let scheduleSync: () -> Void = { [weak self] in
            DispatchQueue.main.async { [weak self] in self?.synchronize() }
        }
        observations.append(model.$groups.dropFirst().sink { _ in scheduleSync() })
        observations.append(model.$settings.dropFirst().sink { _ in scheduleSync() })
        observations.append(model.$busy.removeDuplicates().dropFirst().sink { _ in scheduleSync() })
        observations.append(state.$groupID.removeDuplicates().dropFirst().sink { _ in scheduleSync() })
        observations.append(motion.$bubble.removeDuplicates().dropFirst().sink { _ in scheduleSync() })
        observations.append(motion.$animationInProgress.removeDuplicates().dropFirst().sink { _ in scheduleSync() })
        motion.idleAlphaDidChange = { [weak self] alpha, duration in
            self?.syncParentAlpha(alpha, duration: duration)
        }

        if environment.desktopEvents && environment.inputMonitors {
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp, .keyDown]) { [weak self] event in
                let eventType = event.type
                let keyCode: UInt16? = eventType == .keyDown ? event.keyCode : nil
                let location = event.locationInWindow
                let eventWindow = event.window
                let consume = MainActor.assumeIsolated { () -> Bool in
                    guard let self else { return false }
                    return self.shouldConsumeLocalEvent(type: eventType, keyCode: keyCode, locationInWindow: location, eventWindow: eventWindow)
                }
                return consume ? nil : event
            }
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp]) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handlePointerEvent(at: NSEvent.mouseLocation)
                }
            }
        }
        synchronize()
    }

    /// Testable entry point mirroring the local NSEvent monitor without invoking `NSEvent.keyCode` on mouse events.
    func handleLocalMonitorEvent(_ event: NSEvent) -> NSEvent? {
        let eventType = event.type
        let keyCode: UInt16? = eventType == .keyDown ? event.keyCode : nil
        let consume = shouldConsumeLocalEvent(
            type: eventType,
            keyCode: keyCode,
            locationInWindow: event.locationInWindow,
            eventWindow: event.window
        )
        return consume ? nil : event
    }

    private func shouldConsumeLocalEvent(
        type eventType: NSEvent.EventType,
        keyCode: UInt16?,
        locationInWindow location: CGPoint,
        eventWindow: NSWindow?
    ) -> Bool {
        if eventType == .keyDown, keyCode == 53, press != nil {
            cancelDrag()
            synchronize()
            return true
        }
        guard eventType != .keyDown else { return false }
        // Avoid redundant synchronize() when SideTabItemView handles clicks/drags on our own panel.
        if eventWindow === window && eventType != .mouseMoved {
            return false
        }
        let point = eventWindow?.convertPoint(toScreen: location) ?? NSEvent.mouseLocation
        handlePointerEvent(at: point)
        return false
    }

    isolated deinit { stop() }

    private func resolveHostVisible() -> Bool {
        guard environment.desktopEvents else { return environment.visible(parent) }
        let windowVisible = parent.isVisible
        if let cache = hostVisibleCache, cache.windowVisible == windowVisible { return cache.value }
        let value = environment.visible(parent)
        hostVisibleCache = (windowVisible, value)
        return value
    }

    private func syncParentAlpha(_ alpha: CGFloat, duration: TimeInterval) {
        guard !stopped else { return }
        let painted = resolveHostVisible() && renderedRows.contains { $0.opacity > 0 }
        guard painted else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            window.animator().alphaValue = alpha
        }
    }

    func handlePointerEvent(at point: CGPoint) {
        guard !stopped, !motion.bubble, !motion.animationInProgress else {
            pointerWasInside = false
            return
        }
        let inside = pointerInterest.contains(point)
        let shouldSynchronize = inside || pointerWasInside || press != nil || taskDragPoint != nil || dragging
            || expanded || collapseWork != nil || pointerAnimationRunning
        pointerWasInside = inside
        if shouldSynchronize { synchronize(mouse: point) }
    }

    @discardableResult
    func updateTaskDrop(at screenPoint: CGPoint) -> String? {
        guard !stopped else { return nil }
        taskDragPoint = screenPoint
        synchronize(mouse: screenPoint)
        guard let dropTargetID else { return nil }
        return dropTargetID == "all" ? DotistGroup.inboxID : dropTargetID
    }

    func endTaskDrop() {
        guard taskDragPoint != nil || dropTargetID != nil else { return }
        taskDragPoint = nil
        dropTargetID = nil
        synchronize()
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        collapseWork?.cancel(); collapseWork = nil
        motion.idleAlphaDidChange = nil
        observations.removeAll()
        displayLink?.invalidate(); displayLink = nil
        observers.forEach(NotificationCenter.default.removeObserver); observers.removeAll()
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }; spaceObserver = nil
        if let accessibilityObserver { NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver) }; accessibilityObserver = nil
        displayTarget = nil
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }; localMonitor = nil
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }; globalMonitor = nil
        parent.removeChildWindow(window); window.close()
    }

    private func cancelDrag() {
        press = nil; dragging = false; deltaY = 0; preview = nil
    }

    private func pointer(_ id: String, type: NSEvent.EventType, at point: CGPoint) {
        switch type {
        case .leftMouseDown:
            press = (id, point, model.visibleGroups.map(\.id), expanded)
        case .leftMouseDragged:
            guard let press else { return }
            let delta = CGPoint(x: point.x - press.point.x, y: point.y - press.point.y)
            if SideTabGeometry.isDrag(delta) { dragging = true }
            if dragging, let source = press.order.firstIndex(of: press.id) {
                expanded = true; collapseWork?.cancel(); collapseWork = nil
                deltaY = min(max(delta.y, -CGFloat(press.order.count - 1 - source) * SideTabGeometry.stride), CGFloat(source) * SideTabGeometry.stride)
                preview = SideTabGeometry.reordered(
                    press.order,
                    id: press.id,
                    to: SideTabGeometry.destination(source: source, screenDeltaY: deltaY, count: press.order.count)
                )
            }
        case .leftMouseUp:
            guard let press else { return }
            if dragging, let preview, let destination = preview.firstIndex(of: press.id), preview != press.order {
                pendingOrder = preview
                model.moveGroup(press.id, toIndex: destination)
            } else if !dragging {
                state.groupID = press.id == "all" ? nil : press.id
            }
            cancelDrag()
            collapseWork?.cancel(); collapseWork = nil
        default: break
        }
        synchronize()
    }

    func synchronize(mouse: CGPoint? = nil) {
        guard !stopped else { return }
        let hidden = motion.bubble || motion.animationInProgress
        if hidden && hiddenSynchronized {
            displayLink?.isPaused = true
            return
        }
        let hostVisible = resolveHostVisible()
        let mouse = taskDragPoint ?? mouse ?? environment.mouse()
        let groups = model.visibleGroups
        let ids = groups.map(\.id)
        if let press, press.order != ids { cancelDrag() }
        if let pendingOrder, pendingOrder == ids || !model.busy { self.pendingOrder = nil }
        let order = preview ?? pendingOrder ?? ids
        let names = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0.name) })
        let items = [(id: "all", groupID: Optional<String>.none, name: model.text("全部"))] + order.compactMap { id in
            names[id].map { (id: id, groupID: Optional(id), name: $0) }
        }
        let widths = items.map { item -> CGFloat in
            let name = item.name
            let key = "\(DotistDesign.fontCacheKey)|\(model.language)|\(name)"
            if let measured = measuredWidths[key] { return measured }
            let measured = SideTabGeometry.expandedWidth(name: name, language: model.language)
            measuredWidths[key] = measured
            return measured
        }
        let maxWidth = max(SideTabGeometry.collapsedWidth, widths.max() ?? SideTabGeometry.collapsedWidth)
        let frame = parent.frame
        let visibleMinX = environment.visibleMinX(parent)
        let now = environment.time()
        placement.update(
            availableSpace: frame.minX - visibleMinX,
            expandedWidth: maxWidth,
            canSwitch: press == nil && taskDragPoint == nil
        )
        let inward = placement.inward
        let baseVisible = hostVisible && !motion.bubble && !motion.animationInProgress
        let isAllSelected = (state.groupID == nil)
        let settleTabs = environment.reduceMotion() || !hostVisible || motion.animationInProgress
        let selectedIndex = items.firstIndex { $0.groupID == state.groupID }
        let collapsedHeights = items.enumerated().map { index, item in
            SideTabVerticalLayout.collapsedHeight(
                name: item.name,
                language: model.language,
                selected: index == selectedIndex
            )
        }
        let itemIDs = items.map(\.id)
        let expansionProgressBefore = expansion.progress(at: now)
        let previouslyHidden = entrance.values(ids: itemIDs, at: now).allSatisfy { $0 <= 0.001 }

        // Compute resting & expanded rail bounds to define clean hover & left-edge reveal zones.
        let restingSnapshot = SideTabGeometry.snapshot(
            panel: frame,
            fullWidths: widths,
            progress: 0,
            inward: inward,
            visibleMinX: visibleMinX,
            selectedIndex: selectedIndex,
            collapsedHeights: collapsedHeights
        )
        let expandedSnapshot = SideTabGeometry.snapshot(
            panel: frame,
            fullWidths: widths,
            progress: 1,
            inward: inward,
            visibleMinX: visibleMinX,
            selectedIndex: selectedIndex,
            collapsedHeights: collapsedHeights
        )
        let current = SideTabGeometry.snapshot(
            panel: frame,
            fullWidths: widths,
            progress: expansionProgressBefore,
            inward: inward,
            visibleMinX: visibleMinX,
            selectedIndex: selectedIndex,
            collapsedHeights: collapsedHeights
        )

        // Left-edge trigger zone used to summon the auto-hidden rail when on default "All",
        // and to bridge the 8pt air gap smoothly when crossing from the panel to the rail.
        let triggerMinX = inward ? max(visibleMinX, frame.minX - 8) : restingSnapshot.window.minX - 6
        let triggerMaxX = inward ? (frame.minX + SideTabGeometry.collapsedWidth + 12) : (frame.minX + 10)
        let revealTrigger = CGRect(
            x: triggerMinX,
            y: min(restingSnapshot.window.minY, expandedSnapshot.window.minY) - 8,
            width: max(0, triggerMaxX - triggerMinX),
            height: max(restingSnapshot.window.height, expandedSnapshot.window.height) + 16
        )

        let bridgeRight = max(current.window.maxX, frame.minX + 4)
        let sensorMinX = expanded ? min(current.window.minX, expandedSnapshot.window.minX) : current.window.minX
        let sensorMaxX = expanded ? max(bridgeRight, expandedSnapshot.window.maxX) : bridgeRight
        let sensor = CGRect(
            x: sensorMinX,
            y: min(current.window.minY, expandedSnapshot.window.minY),
            width: max(0, sensorMaxX - sensorMinX),
            height: max(current.window.height, expandedSnapshot.window.height)
        )

        let overTrigger = revealTrigger.contains(mouse)
        let overRail = current.window.contains(mouse)
        let overTaskBridge = taskDragPoint != nil && (sensor.contains(mouse) || overTrigger)

        func scheduleCollapse() {
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.stopped else { return }
                self.expanded = false
                self.synchronize()
                self.collapseWork = nil
            }
            collapseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + SideTabGeometry.collapseDelay, execute: work)
        }

        if !baseVisible {
            expanded = false; collapseWork?.cancel(); collapseWork = nil; cancelDrag()
            taskDragPoint = nil; dropTargetID = nil
        } else if taskDragPoint != nil {
            if overRail || overTaskBridge || (expanded && sensor.contains(mouse)) {
                expanded = true; collapseWork?.cancel(); collapseWork = nil
            } else if expanded && collapseWork == nil {
                scheduleCollapse()
            }
        } else if press == nil && environment.mouseButtons() != 0 {
            collapseWork?.cancel(); collapseWork = nil
        } else if press != nil
            || (isAllSelected ? overTrigger : overRail)
            || (expanded && sensor.contains(mouse)) {
            expanded = true; collapseWork?.cancel(); collapseWork = nil
        } else if expanded && collapseWork == nil {
            scheduleCollapse()
        }

        // Default "All" view auto-hides the rail at rest so the main glass panel stays minimal;
        // hovering near the left edge or dragging a task reveals it cleanly as a full-width glass capsule
        // with a pure fade + slide (no staggered row height jumps and no collapse-width morph while hiding).
        let railShouldBeVisible = baseVisible && (!isAllSelected || expanded || press != nil || overTaskBridge)
        entrance.update(
            ids: itemIDs,
            visible: railShouldBeVisible,
            at: now,
            reduceMotion: settleTabs,
            stagger: !isAllSelected
        )
        let arrivals = entrance.values(ids: itemIDs, at: now)

        if isAllSelected {
            if railShouldBeVisible {
                // Reveal from hidden directly at full expanded width; if already visible, glide smoothly.
                expansion.setExpanded(true, at: now, reduceMotion: previouslyHidden || settleTabs)
            } else if previouslyHidden || arrivals.allSatisfy({ $0 <= 0.001 }) {
                // Once completely hidden, reset to collapsed so a subsequent non-hover switch to a
                // specific group enters directly as a resting vertical pill without wide-to-narrow squish.
                expansion.setExpanded(false, at: now, reduceMotion: true)
            } else {
                // Keep whatever width we currently have (expanded or collapsed) while fading out on "All"
                // so a collapsed pill never snaps wide mid-fade and an expanded rail never warps narrow.
                expansion.freeze(at: now)
            }
        } else {
            // When appearing from hidden on a non-hover group switch, snap to the resting collapsed width
            // before fade-in rather than animating down from a stale expanded width.
            expansion.setExpanded(expanded, at: now, reduceMotion: previouslyHidden || settleTabs)
        }
        let expansionProgressAfter = expansion.progress(at: now)
        let sample = SideTabGeometry.snapshot(
            panel: frame,
            fullWidths: widths,
            progress: expansionProgressAfter,
            inward: inward,
            visibleMinX: visibleMinX,
            selectedIndex: selectedIndex,
            entrance: arrivals,
            collapsedHeights: collapsedHeights
        )
        // Keep the transparent child window permanently sized to the selection-independent union envelope
        // of the tallest possible resting rail, expanded rail, and entrance-slide offset so hover morphs
        // AND switching between "All" and any group perform ZERO WindowServer setFrame IPC calls.
        let maxSelectedCollapsedH = items.map {
            SideTabVerticalLayout.collapsedHeight(name: $0.name, language: model.language, selected: true)
        }.max() ?? SideTabGeometry.collapsedRowHeight
        let maxCollapsedHeights = items.indices.map {
            $0 == 0 ? maxSelectedCollapsedH : SideTabGeometry.collapsedRowHeight
        }
        let maxRestingSnapshot = SideTabGeometry.snapshot(
            panel: frame,
            fullWidths: widths,
            progress: 0,
            inward: inward,
            visibleMinX: visibleMinX,
            selectedIndex: nil,
            collapsedHeights: maxCollapsedHeights
        )
        let entranceSlideDX: CGFloat = inward ? 0 : 6
        let shadowPad = SideTabGeometry.windowShadowPadding
        let bounds = maxRestingSnapshot.window
            .union(expandedSnapshot.window)
            .union(expandedSnapshot.window.offsetBy(dx: entranceSlideDX, dy: 0))
            .union(maxRestingSnapshot.window.offsetBy(dx: entranceSlideDX, dy: 0))
            .insetBy(dx: -shadowPad, dy: -shadowPad)
        renderedRailFrame = sample.window
        let frameSizeChanged = window.frame.size != bounds.size
        if window.frame != bounds {
            window.setFrame(bounds, display: false)
        }
        if window.appearance != parent.appearance { window.appearance = parent.appearance }
        if window.level != parent.level { window.level = parent.level }

        var hitRects: [CGRect] = []
        let rows = items.enumerated().map { index, item -> SideTabLayout in
            let lifted = dragging && preview != nil && press?.id == item.id
            let slot = lifted ? (press!.order.firstIndex(of: item.id)! + 1) : index
            let rect = sample.tabs[index].offsetBy(
                dx: 0,
                dy: CGFloat(index - slot) * SideTabGeometry.stride + (lifted ? deltaY : 0)
            )
            let interactive = railShouldBeVisible && sample.opacities[index] > 0
            if interactive { hitRects.append(rect) }
            return SideTabLayout(
                id: item.id,
                groupID: item.groupID,
                name: item.name,
                rect: rect.offsetBy(dx: -bounds.minX, dy: -bounds.minY),
                fullWidth: widths[index],
                dragged: lifted,
                opacity: sample.opacities[index],
                interactive: interactive
            )
        }
        pointerInterest = hitRects.reduce(sensor.union(bounds).union(revealTrigger)) { $0.union($1) }
        let hovered = rows.first { $0.interactive && $0.rect.offsetBy(dx: bounds.minX, dy: bounds.minY).contains(mouse) }?.id
        let dropTarget = (baseVisible && taskDragPoint != nil) ? hovered : nil
        dropTargetID = dropTarget
        renderedRows = rows
        canvasView.screenHitRects = hitRects

        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let contrast = DotistColorContrast.from(window.effectiveAppearance)
        let painted = hostVisible && rows.contains { $0.opacity > 0 }
        canvasView.frame = CGRect(origin: .zero, size: bounds.size)
        canvasView.update(
            rows: rows,
            size: bounds.size,
            language: model.language,
            selectedGroupID: state.groupID,
            hovered: hovered,
            dropTarget: dropTarget,
            isInward: inward,
            textOpacity: sample.textOpacity,
            opacity: model.settings.sideTabOpacity,
            material: model.settings.resolvedPanelMaterial,
            reduceMotion: environment.reduceMotion(),
            reduceTransparency: reduceTransparency,
            contrast: contrast,
            color: { [model] in model.themeColor(forGroup: $0) },
            visible: railShouldBeVisible,
            isReordering: dragging && preview != nil,
            appearanceOverride: DotistDesign.appearance(for: model.settings.theme)
        )
        if frameSizeChanged && painted {
            canvasView.layoutSubtreeIfNeeded()
        }

        window.ignoresMouseEvents = !railShouldBeVisible || !painted || taskDragPoint != nil || (press == nil && !sample.window.contains(mouse))
        window.alphaValue = painted ? parent.alphaValue : 0

        let overlapsPanel = sample.window.maxX > frame.minX
        let ordering: NSWindow.OrderingMode = (inward && overlapsPanel)
            ? .above
            : SideTabGeometry.childOrder(inward: inward, expanded: expanded, progress: expansionProgressAfter)

        let entranceMoving = hostVisible && (railShouldBeVisible ? arrivals.contains { $0 < 1 } : arrivals.contains { $0 > 0 })
        let expansionMoving = hostVisible && expansionProgressAfter != expansion.target
        let moving = entranceMoving || expansionMoving
        pointerAnimationRunning = moving
        displayLink?.isPaused = !moving
        hiddenSynchronized = hidden && !moving

        if painted && environment.desktopEvents {
            if window.parent !== parent || childOrder != ordering {
                window.parent?.removeChildWindow(window)
                parent.addChildWindow(window, ordered: ordering)
            }
            if !window.isVisible { window.order(ordering, relativeTo: parent.windowNumber) }
            childOrder = ordering
        } else if !baseVisible {
            expanded = false; collapseWork?.cancel(); collapseWork = nil; cancelDrag()
        }
    }
}
