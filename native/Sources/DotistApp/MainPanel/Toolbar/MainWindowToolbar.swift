import AppKit
import DotistCore
import QuartzCore

extension MainPanelView {
    var sortableToolbarItems: [ToolbarItem] {
        toolbarConfig.order.filter { $0 != .collapse && toolbarConfig.visibility(of: $0) != .hidden }
    }

    var dropGroupIDs: [String] { [DotistGroup.inboxID] + model.visibleGroups.map(\.id) }

    var customDateRange: TaskDateRange? {
        customStart.map { TaskDateRange($0, customEnd ?? $0) }
    }

    var rangeBounds: (String, String) {
        let range = customDateRange ?? model.dateFilterRange(scope: state.scope)
        return (range.start, range.end)
    }

    func dateFilterResult(completed: Bool = false, range: TaskDateRange? = nil) -> TaskFilterResult {
        model.filteredTasks(
            scope: state.scope,
            groupID: state.groupID,
            tag: state.activeTag,
            customRange: range ?? customDateRange,
            completed: completed
        )
    }

    func setupToolbar() {
        headerDragBackground.onClick = { [weak self] in self?.dismissActiveFocus() }
        headerContainer.addSubview(headerDragBackground)

        activeFilterLabel.alignment = .left
        activeFilterLabel.setAccessibilityIdentifier("active-filter-line")
        todayCountLabel.monospacedDigits = true
        todayCountLabel.setAccessibilityIdentifier("today-agenda-count")
        activeFilterLineView.wantsLayer = true
        activeFilterLineView.addSubview(activeFilterLabel)
        activeFilterLineView.addSubview(todayCountLabel)
        headerContainer.addSubview(activeFilterLineView)

        contentClickObserver.dismiss = { [weak self] in self?.filterPresentation.contentClicked() }
        composerClickObserver.dismiss = { [weak self] in self?.filterPresentation.contentClicked() }
    }

    func setupFilterStrip() {
        filterStripClipView.wantsLayer = true
        filterStripClipView.layer?.masksToBounds = true

        filterStripGlass.cornerRadius = TaskDateFilterMetrics.rowHeight / 2
        filterStripGlass.nestedInGlass = true
        filterStripClipView.addSubview(filterStripGlass)

        filterStripScroll.drawsBackground = false
        filterStripScroll.borderType = .noBorder
        filterStripScroll.hasHorizontalScroller = false
        filterStripScroll.hasVerticalScroller = false
        filterStripScroll.wantsLayer = true
        filterStripScroll.layer?.mask = filterStripMaskLayer
        filterStripScroll.documentView = filterStripDoc
        filterStripClipView.addSubview(filterStripScroll)

        filterStripHoverView.changed = { [weak self] inside in
            self?.filterPresentation.hoverChanged(inside)
        }
        filterStripClipView.addSubview(filterStripHoverView)
    }

    var hasToolbarPopoverOpen: Bool {
        guard activePopover?.isShown == true else { return false }
        return activePopoverKind == .calendar || activePopoverKind == .color
    }

    func refreshPanelHoverFromPointer() {
        guard let window, window.isVisible else { return }
        if isCompactOrAnimating() {
            panelHovered = false
            return
        }
        let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let local = convert(windowPoint, from: nil)
        panelHovered = bounds.contains(local)
    }

    private func isToolbarItemActive(_ item: ToolbarItem, filterOpenOverride: Bool? = nil) -> Bool {
        switch item {
        case .filter:
            return (filterOpenOverride ?? filterPresentation.isOpen) || state.dateFilterActive
        case .completion:
            return isViewingCompletedArchive
        case .calendar:
            return activePopoverKind == .calendar || customStart != nil
        case .color:
            return activePopoverKind == .color
        case .pin:
            return model.settings.alwaysOnTop
        case .lock:
            return model.settings.locked
        default:
            return false
        }
    }

    func rebuildToolbarControls() {
        let items = sortableToolbarItems
        let hasClose = !primary && close != nil
        let key = items.map(\.rawValue).joined(separator: ",") + "|close:\(hasClose)"
        if key == lastToolbarKey && !toolbarItemViews.isEmpty {
            updateToolbarButtonStates()
            updateToolbarVisibility(animated: false)
            layoutToolbar()
            return
        }
        lastToolbarKey = key

        for (_, view) in toolbarItemViews { view.removeFromSuperview() }
        toolbarItemViews.removeAll()
        closePanelButton?.removeFromSuperview()
        closePanelButton = nil

        for item in items {
            let btn = makeToolbarControl(item)
            headerContainer.addSubview(btn)
            toolbarItemViews[item] = btn
        }
        if hasClose, let close {
            let btn = ToolbarIconButton(item: nil, symbol: "xmark", label: model.text("关闭面板"))
            btn.onAction = close
            btn.onToolbarHoverNotice = { [weak self] hovering in
                self?.noteToolbarControlHovered(hovering)
            }
            headerContainer.addSubview(btn)
            closePanelButton = btn
        }
        let collapseBtn = makeToolbarControl(.collapse)
        headerContainer.addSubview(collapseBtn)
        toolbarItemViews[.collapse] = collapseBtn

        updateToolbarButtonStates()
        updateToolbarVisibility(animated: false)
        layoutToolbar()
    }

    private func makeToolbarControl(_ item: ToolbarItem) -> ToolbarIconButton {
        let symbol = toolbarSymbol(for: item)
        let label = model.text(toolbarLabelKey(for: item))
        let btn = ToolbarIconButton(item: item, symbol: symbol, label: label)
        btn.setAccessibilityIdentifier(toolbarAccessibilityIdentifier(for: item))
        btn.onToolbarHoverNotice = { [weak self] hovering in
            self?.noteToolbarControlHovered(hovering)
        }
        btn.onAction = { [weak self, weak btn] in
            guard let self, let btn else { return }
            if self.toolbarDrag != nil {
                // Recover cleanly if a previous ⌘-drag lost mouseUp due to focus loss/interruption.
                if (NSEvent.pressedMouseButtons & 1) == 0 {
                    self.toolbarDrag = nil
                    self.layoutToolbar()
                    self.updateToolbarVisibility(animated: false)
                } else {
                    return
                }
            }
            self.handleToolbarTap(item, anchor: btn)
        }
        if item != .collapse {
            btn.onCommandDragBegin = { [weak self] in
                guard let self else { return }
                self.toolbarDrag = ToolbarDragSession(item: item, items: self.sortableToolbarItems)
                self.updateToolbarVisibility(animated: false)
            }
            btn.onCommandDragChange = { [weak self] dx in
                guard let self, self.toolbarDrag?.item == item else { return }
                self.toolbarDrag?.translation = dx
                self.layoutToolbar(animatedNeighbors: true)
            }
            btn.onCommandDragEnd = { [weak self] in
                guard let self, let session = self.toolbarDrag, session.item == item else { return }
                if session.items.indices.contains(session.target) {
                    self.toolbarConfig.move(item, onto: session.items[session.target])
                }
                self.toolbarDrag = nil
                self.rebuildToolbarControls()
            }
            btn.onCommandDragCancel = { [weak self] in
                guard let self, self.toolbarDrag?.item == item else { return }
                self.toolbarDrag = nil
                self.layoutToolbar()
                self.updateToolbarVisibility(animated: true)
            }
        }
        return btn
    }

    private func toolbarSymbol(for item: ToolbarItem) -> String {
        switch item {
        case .filter: return "line.3.horizontal.decrease"
        case .completion: return isViewingCompletedArchive ? "checkmark.circle.fill" : "checkmark.circle"
        case .calendar: return "calendar"
        case .views: return "rectangle.split.2x1"
        case .pin: return model.settings.alwaysOnTop ? "pin.fill" : "pin"
        case .lock: return model.settings.locked ? "lock.fill" : "lock.open"
        case .color: return "circle"
        case .collapse: return "arrow.down.right.and.arrow.up.left"
        }
    }

    private func toolbarLabelKey(for item: ToolbarItem) -> String {
        switch item {
        case .filter: return "日期筛选"
        case .completion: return isViewingCompletedArchive ? "返回待办" : "查看已完成"
        case .calendar: return "日历"
        case .views: return "任务视图"
        case .pin: return "置顶窗口"
        case .lock: return "保持展开"
        case .color: return "颜色"
        case .collapse: return "收起为悬浮球"
        }
    }

    private func toolbarAccessibilityIdentifier(for item: ToolbarItem) -> String {
        switch item {
        case .filter: return "date-filter-current"
        case .completion: return "completion-filter"
        default: return "toolbar:\(item.rawValue)"
        }
    }

    private func handleToolbarTap(_ item: ToolbarItem, anchor: NSView) {
        switch item {
        case .filter:
            filterPresentation.toggle()
        case .completion:
            toggleCompletedArchive()
        case .calendar:
            togglePopover(.calendar, anchor: anchor) { [weak self] pop in
                guard let self else { return nil }
                return RangeCalendarViewController(
                    model: self.model,
                    start: self.customStart ?? "",
                    end: self.customEnd ?? "",
                    single: false,
                    choose: { [weak self] s, e in
                        self?.customStart = s
                        self?.customEnd = e
                    },
                    close: { [weak self, weak pop] in
                        pop?.close()
                        self?.filterPresentation.dateControlsChanged(false)
                    },
                    clear: { [weak self, weak pop] in
                        self?.customStart = nil
                        self?.customEnd = nil
                        pop?.close()
                        self?.filterPresentation.dateControlsChanged(false)
                    }
                )
            }
            filterPresentation.dateControlsChanged(activePopoverKind == .calendar)
        case .views:
            showViews()
        case .color:
            togglePopover(.color, anchor: anchor) { [weak self] pop in
                guard let self else { return nil }
                return ColorPalettePopoverController(
                    model: self.model,
                    selected: self.state.selectedColor(in: self.model),
                    identifierPrefix: "panel-color"
                ) { [weak self, weak pop] color in
                    guard let self else { return }
                    self.state.selectColor(color, in: self.model)
                    pop?.close()
                    self.syncPanelThemeTint()
                    self.updateToolbarButtonStates()
                }
            }
        case .pin:
            var patch = DotistSettingsPatch()
            patch.alwaysOnTop = !model.settings.alwaysOnTop
            model.updateSettings(patch)
        case .lock:
            var patch = DotistSettingsPatch()
            patch.locked = !model.settings.locked
            model.updateSettings(patch)
        case .collapse:
            collapse()
        }
    }

    func togglePopover(_ kind: PopoverKind, anchor: NSView, makeController: (NSPopover) -> NSViewController?) {
        if activePopoverKind == kind {
            let pop = activePopover
            lastClosedPopover = nil
            pop?.close()
            clearPopoverState(closedKind: kind, recordRecentClose: false)
            return
        }
        // When clicking the anchor button of an already-open transient popover, macOS closes the
        // popover on mouseDown (firing popoverWillClose/DidClose) right before mouseUp triggers
        // this button action. Treat that second click as a clean close instead of reopening.
        if let recent = lastClosedPopover,
           recent.kind == kind,
           CACurrentMediaTime() - recent.at < 0.30 {
            lastClosedPopover = nil
            return
        }
        lastClosedPopover = nil
        activePopover?.close()
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = !DotistMotion.shouldReduceMotion
        pop.delegate = self
        guard let vc = makeController(pop) else { return }
        pop.contentViewController = vc
        activePopover = pop
        activePopoverKind = kind
        pop.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        updateToolbarButtonStates()
        updateToolbarVisibility(animated: true)
    }

    func clearPopoverState(closedKind: PopoverKind?, recordRecentClose: Bool = true) {
        let wasCalendar = closedKind == .calendar
        let closedTaskDueID: String?
        if case .taskDue(let id) = closedKind { closedTaskDueID = id } else { closedTaskDueID = nil }
        let wasTaskDue = closedTaskDueID != nil
        let wasDraftDue = closedKind == .draftDue
        if recordRecentClose, let closedKind {
            lastClosedPopover = (closedKind, CACurrentMediaTime())
        } else if !recordRecentClose {
            lastClosedPopover = nil
        }
        activePopover = nil
        activePopoverKind = nil
        if wasCalendar {
            filterPresentation.dateControlsChanged(false)
        }
        refreshPanelHoverFromPointer()
        syncAllToolbarHoverStates()
        updateToolbarButtonStates()
        updateToolbarVisibility(animated: true)
        if wasTaskDue {
            refreshVisibleTaskRowAppearance()
            if let closedTaskDueID, editingTaskID == closedTaskDueID {
                focusActiveInlineEditor()
            }
        } else if wasDraftDue, draftAfterTaskID != nil || addingToGroup != nil {
            focusActiveInlineEditor()
        }
    }

    func updateToolbarButtonStates(filterOpenOverride: Bool? = nil) {
        let isFilterOpen = filterOpenOverride ?? filterPresentation.isOpen
        let activeColor = model.themeColor(forGroup: state.groupID)
        for (item, view) in toolbarItemViews {
            guard let btn = view as? ToolbarIconButton else { continue }
            btn.glassTintColor = activeColor
            let label = model.text(toolbarLabelKey(for: item))
            btn.toolTip = label
            btn.setAccessibilityLabel(label)
            if item == .color {
                btn.swatchColor = state.selectedColor(in: model)
            } else {
                btn.symbolName = toolbarSymbol(for: item)
            }
            switch item {
            case .filter:
                let active = state.dateFilterActive || isFilterOpen
                btn.iconColor = active ? DotistDesign.accent : DotistDesign.muted
                btn.setAccessibilityValue(currentScopeLabel)
            case .completion:
                btn.iconColor = isViewingCompletedArchive ? DotistDesign.accent : DotistDesign.muted
                btn.setAccessibilityValue(model.text(isViewingCompletedArchive ? "已打开已完成" : "待办列表"))
            case .calendar:
                btn.iconColor = customStart == nil ? DotistDesign.muted : DotistDesign.accent
            default:
                btn.iconColor = DotistDesign.muted
            }
        }
    }

    private func isToolbarHoverRevealed() -> Bool {
        panelHovered || hasToolbarPopoverOpen || toolbarDrag != nil
    }

    private func isToolbarItemVisible(_ item: ToolbarItem, revealHoverItems: Bool, filterOpenOverride: Bool? = nil) -> Bool {
        toolbarConfig.visibility(of: item) == .always
            || revealHoverItems
            || isToolbarItemActive(item, filterOpenOverride: filterOpenOverride)
    }

    private static let toolbarSilkTiming = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)
    private static let toolbarRevealDuration: TimeInterval = 0.24
    private static let toolbarHideDuration: TimeInterval = 0.18
    private static let toolbarStaggerStep: TimeInterval = 0.012
    private static let toolbarHiddenDriftX: CGFloat = 4

    func updateToolbarVisibility(animated: Bool, filterOpenOverride: Bool? = nil) {
        toolbarRevealGeneration &+= 1
        let revealHoverItems = isToolbarHoverRevealed()
        let shouldAnimate = animated && !DotistMotion.shouldReduceMotion && window?.isVisible == true
        let duration = revealHoverItems ? Self.toolbarRevealDuration : Self.toolbarHideDuration

        // Precompute revealed slot X for every item so hidden buttons materialize smoothly
        // right beside their final slot with zero flight across the header.
        let layout = computeToolbarLayout(revealHoverItems: revealHoverItems, filterOpenOverride: filterOpenOverride)
        let items = sortableToolbarItems

        // Tight right-to-left GPU timeline stagger (12ms step -> unified liquid ripple, zero main-thread timer jitter).
        var revealOrder = 0
        var staggerDelays: [ToolbarItem: TimeInterval] = [:]
        if shouldAnimate && revealHoverItems {
            for item in items.reversed() {
                guard let view = toolbarItemViews[item] else { continue }
                let visible = isToolbarItemVisible(item, revealHoverItems: revealHoverItems, filterOpenOverride: filterOpenOverride)
                let currentAlpha = CGFloat(view.layer?.presentation()?.opacity ?? Float(view.alphaValue))
                if visible && currentAlpha < 0.95 {
                    staggerDelays[item] = Double(revealOrder) * Self.toolbarStaggerStep
                    revealOrder += 1
                }
            }
        }

        // Apply static chrome (collapse, close) and active filter title immediately.
        applyToolbarStaticLayout(layout, animated: shouldAnimate, duration: duration)

        let now = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        for item in items {
            guard let view = toolbarItemViews[item] else { continue }
            let visible = isToolbarItemVisible(item, revealHoverItems: revealHoverItems, filterOpenOverride: filterOpenOverride)
            let targetAlpha: CGFloat = visible ? 1 : 0
            let targetFrame = layout.frames[item] ?? view.frame
            view.setAccessibilityHidden(!visible)
            if let btn = view as? ToolbarIconButton {
                btn.isInteractable = visible
                if !visible {
                    btn.resetInteractionState()
                }
            }

            if shouldAnimate, let layer = view.layer {
                let pres = layer.presentation()
                let fromOpacity = pres?.opacity ?? Float(view.alphaValue)
                let fromPos = pres?.position ?? layer.position
                let fromTransform = pres?.transform ?? layer.transform

                layer.removeAnimation(forKey: "dotist.toolbar.opacity")
                layer.removeAnimation(forKey: "dotist.toolbar.position")
                layer.removeAnimation(forKey: "dotist.toolbar.transform")

                view.frame = targetFrame
                view.alphaValue = targetAlpha
                layer.opacity = Float(targetAlpha)
                let toPos = layer.position
                let delay = staggerDelays[item] ?? 0
                let beginTime = delay > 0 ? (now + delay) : 0

                if abs(fromOpacity - Float(targetAlpha)) > 0.002 {
                    let opacityAnim = CABasicAnimation(keyPath: "opacity")
                    opacityAnim.fromValue = fromOpacity
                    opacityAnim.toValue = Float(targetAlpha)
                    opacityAnim.duration = duration
                    opacityAnim.timingFunction = Self.toolbarSilkTiming
                    if beginTime > 0 {
                        opacityAnim.beginTime = beginTime
                        opacityAnim.fillMode = .backwards
                    }
                    opacityAnim.isRemovedOnCompletion = true
                    layer.add(opacityAnim, forKey: "dotist.toolbar.opacity")

                    let scaleAnim = CABasicAnimation(keyPath: "transform")
                    if visible {
                        let startTransform = fromOpacity < 0.05
                            ? CATransform3D.centeredScale(0.86, in: view.bounds)
                            : fromTransform
                        scaleAnim.fromValue = NSValue(caTransform3D: startTransform)
                        scaleAnim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                    } else {
                        scaleAnim.fromValue = NSValue(caTransform3D: fromTransform)
                        scaleAnim.toValue = NSValue(caTransform3D: CATransform3D.centeredScale(0.90, in: view.bounds))
                    }
                    scaleAnim.duration = duration
                    scaleAnim.timingFunction = Self.toolbarSilkTiming
                    if beginTime > 0 {
                        scaleAnim.beginTime = beginTime
                        scaleAnim.fillMode = .backwards
                    }
                    scaleAnim.isRemovedOnCompletion = true
                    layer.add(scaleAnim, forKey: "dotist.toolbar.transform")
                }

                if hypot(fromPos.x - toPos.x, fromPos.y - toPos.y) > 0.25 {
                    let posAnim = CABasicAnimation(keyPath: "position")
                    posAnim.fromValue = NSValue(point: fromPos)
                    posAnim.toValue = NSValue(point: toPos)
                    posAnim.duration = duration
                    posAnim.timingFunction = Self.toolbarSilkTiming
                    if beginTime > 0 {
                        posAnim.beginTime = beginTime
                        posAnim.fillMode = .backwards
                    }
                    posAnim.isRemovedOnCompletion = true
                    layer.add(posAnim, forKey: "dotist.toolbar.position")
                }
            } else {
                view.layer?.removeAnimation(forKey: "dotist.toolbar.opacity")
                view.layer?.removeAnimation(forKey: "dotist.toolbar.position")
                view.layer?.removeAnimation(forKey: "dotist.toolbar.transform")
                view.alphaValue = targetAlpha
                view.layer?.opacity = Float(targetAlpha)
                if view.frame != targetFrame {
                    view.frame = targetFrame
                }
            }
        }
        CATransaction.commit()
    }

    func syncAllToolbarHoverStates() {
        for view in toolbarItemViews.values {
            (view as? ToolbarIconButton)?.syncHoverFromPointer()
        }
        closePanelButton?.syncHoverFromPointer()
    }

    func resetAllToolbarHoverStates() {
        for view in toolbarItemViews.values {
            (view as? ToolbarIconButton)?.resetInteractionState()
        }
        closePanelButton?.resetInteractionState()
    }

    private struct ToolbarComputedLayout {
        var collapseFrame: CGRect?
        var closeFrame: CGRect?
        var frames: [ToolbarItem: CGRect] = [:]
        var baseFrames: [ToolbarItem: CGRect] = [:]
        var leftmostVisibleX: CGFloat = 0
    }

    private func computeToolbarLayout(revealHoverItems: Bool, filterOpenOverride: Bool? = nil) -> ToolbarComputedLayout {
        let w = headerContainer.bounds.width
        var result = ToolbarComputedLayout()

        // Keep the top-right collapse button strictly inside the curved corner resize bezel
        // (corner center (w-20, 20), innerCornerRadius 12.5 -> top-right corner (w-13, 10) is 12.2pt < 12.5pt).
        var right = w - 13
        let btnSize: CGFloat = 28
        let spacing: CGFloat = 4
        let y: CGFloat = 10

        if toolbarItemViews[.collapse] != nil {
            let f = CGRect(x: right - btnSize, y: y, width: btnSize, height: btnSize)
            result.collapseFrame = f
            right -= btnSize + spacing
        }
        if closePanelButton != nil {
            result.closeFrame = CGRect(x: right - btnSize, y: y, width: btnSize, height: btnSize)
            right -= btnSize + spacing
        }

        let items = sortableToolbarItems
        // Compute each item's full expanded slot first so hidden buttons can rest 6pt to the right
        // of their true slot and fade in gently instead of flying from the far right edge.
        var expandedSlots: [ToolbarItem: CGFloat] = [:]
        var expandedRight = right
        for item in items.reversed() {
            expandedSlots[item] = expandedRight - btnSize
            expandedRight -= btnSize + spacing
        }

        var leftmostVisibleX = right + spacing
        for item in items.reversed() {
            let visible = isToolbarItemVisible(item, revealHoverItems: revealHoverItems, filterOpenOverride: filterOpenOverride)
            let dx = toolbarDrag?.offset(for: item) ?? 0
            let targetX: CGFloat
            if revealHoverItems || visible {
                targetX = right - btnSize
                right -= btnSize + spacing
                if visible {
                    leftmostVisibleX = min(leftmostVisibleX, targetX)
                }
            } else {
                targetX = (expandedSlots[item] ?? (right - btnSize)) + Self.toolbarHiddenDriftX
            }
            let baseFrame = CGRect(x: targetX, y: y, width: btnSize, height: btnSize)
            result.baseFrames[item] = baseFrame
            result.frames[item] = baseFrame.offsetBy(dx: dx, dy: 0)
        }
        result.leftmostVisibleX = leftmostVisibleX
        return result
    }

    private func applyToolbarStaticLayout(_ layout: ToolbarComputedLayout, animated: Bool, duration: TimeInterval) {
        headerDragBackground.frame = headerContainer.bounds
        toolbarFrames.removeAll()

        if let collapseView = toolbarItemViews[.collapse], let f = layout.collapseFrame {
            collapseView.frame = f
            toolbarFrames[.collapse] = convert(f, from: headerContainer)
        }
        if let closeBtn = closePanelButton, let f = layout.closeFrame {
            closeBtn.frame = f
        }
        for (item, baseFrame) in layout.baseFrames {
            if let view = toolbarItemViews[item] {
                view.layer?.zPosition = toolbarDrag?.item == item ? 1 : 0
            }
            toolbarFrames[item] = convert(baseFrame, from: headerContainer)
        }

        if animated && !DotistMotion.shouldReduceMotion {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = duration
                ctx.timingFunction = Self.toolbarSilkTiming
                ctx.allowsImplicitAnimation = true
                layoutActiveFilterLine(leftmostButtonX: layout.leftmostVisibleX, animated: true)
            }
        } else {
            layoutActiveFilterLine(leftmostButtonX: layout.leftmostVisibleX, animated: false)
        }
    }

    func layoutToolbar(animatedNeighbors: Bool = false, animated: Bool = false, filterOpenOverride: Bool? = nil) {
        let revealHoverItems = isToolbarHoverRevealed()
        let shouldAnimateFrames = animated && !DotistMotion.shouldReduceMotion
        let duration = revealHoverItems ? Self.toolbarRevealDuration : Self.toolbarHideDuration
        let layout = computeToolbarLayout(revealHoverItems: revealHoverItems, filterOpenOverride: filterOpenOverride)

        applyToolbarStaticLayout(layout, animated: shouldAnimateFrames, duration: duration)

        for item in sortableToolbarItems {
            guard let view = toolbarItemViews[item], let shifted = layout.frames[item] else { continue }
            if (shouldAnimateFrames || (animatedNeighbors && toolbarDrag?.item != item)) && !DotistMotion.shouldReduceMotion {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = animatedNeighbors ? 0.16 : duration
                    ctx.timingFunction = Self.toolbarSilkTiming
                    ctx.allowsImplicitAnimation = true
                    view.animator().frame = shifted
                }
            } else {
                if view.frame != shifted {
                    view.layer?.removeAnimation(forKey: "dotist.toolbar.position")
                    view.frame = shifted
                }
            }
        }
    }

    var currentScopeLabel: String {
        if let start = customStart {
            let end = customEnd ?? start
            return model.dateRangeLabel(start: start, end: end)
        }
        return model.text(TaskPanelState.scopeLabel(state.scope))
    }

    func rebuildFilterStripButtons() {
        let filters = model.settings.filters.filter { $0 != "done" }

        if filterButtons.map(\.filterID) == filters {
            for (index, id) in filters.enumerated() {
                let btn = filterButtons[index]
                let selected = customStart == nil && state.scope == id
                let dist = TaskDateFilterMetrics.distance(of: id, selected: customStart == nil ? state.scope : nil, in: filters)
                btn.title = model.text(TaskPanelState.scopeLabel(id))
                btn.language = model.language
                btn.distance = dist
                btn.selected = selected
            }
            layoutFilterStrip(width: bounds.width)
            return
        }

        filterButtons.forEach { $0.removeFromSuperview() }
        filterButtons.removeAll()

        for id in filters {
            let selected = customStart == nil && state.scope == id
            let dist = TaskDateFilterMetrics.distance(of: id, selected: customStart == nil ? state.scope : nil, in: filters)
            let btn = DraggableFilterButtonView(
                id: id,
                title: model.text(TaskPanelState.scopeLabel(id)),
                selected: selected,
                language: model.language,
                distance: dist
            ) { [weak self] in
                guard let self else { return }
                self.state.scope = id
                self.customStart = nil
                self.customEnd = nil
            }
            filterStripDoc.addSubview(btn)
            filterButtons.append(btn)
        }
        layoutFilterStrip(width: bounds.width)
    }

    func layoutFilterStrip(width: CGFloat) {
        let stripRect = CGRect(
            x: TaskRowMetrics.inset,
            y: 0,
            width: max(0, width - TaskRowMetrics.inset * 2),
            height: TaskDateFilterMetrics.rowHeight
        )
        filterStripGlass.frame = stripRect
        filterStripGlass.updateAppearance()
        filterStripScroll.frame = stripRect
        filterStripHoverView.frame = stripRect
        DateFilterEdgeMask.updateGradientLayer(filterStripMaskLayer, width: stripRect.width, height: stripRect.height)

        var x = DateFilterEdgeMask.contentInset
        for btn in filterButtons {
            let bw = btn.intrinsicContentSize.width
            btn.frame = CGRect(x: x, y: 0, width: bw, height: TaskDateFilterMetrics.rowHeight)
            x += bw + 16
        }
        let docW = max(stripRect.width, x - 16 + DateFilterEdgeMask.contentInset)
        filterStripDoc.frame = CGRect(x: 0, y: 0, width: docW, height: TaskDateFilterMetrics.rowHeight)
    }

    func updateActiveFilterLine() {
        // The left SideTabs pill permanently displays the active group name, so omit group from the top-right summary.
        let summary = state.filterSummary(in: model, includeGroup: false)
        let count = state.todayAgenda(in: model)?.openCount
        activeFilterLabel.title = summary ?? ""
        activeFilterLabel.language = model.language
        activeFilterLineView.setAccessibilityHidden(summary == nil)
        if let count {
            todayCountLabel.isHidden = false
            todayCountLabel.title = "\(count)"
            todayCountLabel.language = model.language
            let label = model.todayCountLabel(count)
            todayCountLabel.toolTip = label
            todayCountLabel.setAccessibilityLabel(label)
        } else {
            todayCountLabel.isHidden = true
        }
        layoutToolbar()
    }

    func layoutActiveFilterLine(leftmostButtonX: CGFloat? = nil, animated: Bool = false) {
        let w = headerContainer.bounds.width
        let rightLimit = (leftmostButtonX ?? (w - 13)) - 10
        let leftX: CGFloat = TaskRowMetrics.inset
        let availableW = max(0, rightLimit - leftX)
        let hasText = !activeFilterLabel.title.isEmpty
        // Yield gracefully when hovering expands all 8 toolbar buttons on a narrow panel.
        let showTitle = hasText && availableW >= 44
        activeFilterLineView.frame = CGRect(x: leftX, y: 10, width: availableW, height: 28)

        let countW = todayCountLabel.isHidden ? 0 : ceil(todayCountLabel.intrinsicContentSize.width)
        let countGap: CGFloat = countW > 0 ? 5 : 0
        let maxLabelW = max(0, availableW - countW - countGap)
        let labelW = min(maxLabelW, ceil(activeFilterLabel.intrinsicContentSize.width))
        activeFilterLabel.frame = CGRect(x: 0, y: 3, width: labelW, height: 22)
        if !todayCountLabel.isHidden {
            todayCountLabel.frame = CGRect(x: labelW + countGap, y: 3, width: countW, height: 22)
        }

        let targetAlpha: CGFloat = showTitle ? 1 : 0
        if animated && !DotistMotion.shouldReduceMotion {
            activeFilterLineView.animator().alphaValue = targetAlpha
        } else {
            activeFilterLineView.alphaValue = targetAlpha
        }
    }

    func rebuildTagBar() {
        let tags = state.activeTag != nil ? model.tagCounts.filter { $0.open > 0 } : []
        let key = tags.map { "\($0.tag):\($0.open)" }.joined(separator: ",")
            + "|active:\(state.activeTag ?? "")|lang:\(model.language)|font:\(DotistDesign.fontCacheKey)"
        if key == lastTagBarKey {
            if !tags.isEmpty { layoutTagBar() }
            return
        }
        lastTagBarKey = key

        tagBarView.subviews.forEach { $0.removeFromSuperview() }
        guard !tags.isEmpty else { return }

        for tag in tags {
            let active = state.activeTag == tag.tag
            let btn = DotistPlainButton()
            btn.title = ""
            let lbl = OpticalTextView(
                title: "#" + tag.tag,
                size: 12,
                weight: active ? .medium : .regular,
                language: model.language,
                color: active ? DotistDesign.ink : DotistDesign.faint
            )
            lbl.autoresizingMask = [.width, .height]
            btn.addSubview(lbl)
            btn.onAction = { [weak self] in
                guard let self else { return }
                self.state.activeTag = self.state.activeTag == tag.tag ? nil : tag.tag
            }
            btn.setAccessibilityLabel("#" + tag.tag)
            btn.frame = CGRect(x: 0, y: 0, width: ceil(lbl.intrinsicContentSize.width), height: 24)
            tagBarView.addSubview(btn)
        }

        let manageBtn = DotistPlainButton()
        manageBtn.title = ""
        let manageLbl = OpticalTextView(title: model.text("管理…"), size: 12, language: model.language, color: DotistDesign.faint)
        manageLbl.autoresizingMask = [.width, .height]
        manageBtn.addSubview(manageLbl)
        manageBtn.onAction = { [weak self] in self?.manageTags = true }
        manageBtn.setAccessibilityLabel(model.text("管理…"))
        manageBtn.identifier = NSUserInterfaceItemIdentifier("tagbar-manage")
        manageBtn.frame = CGRect(x: 0, y: 0, width: ceil(manageLbl.intrinsicContentSize.width), height: 24)
        tagBarView.addSubview(manageBtn)
        layoutTagBar()
    }

    func layoutTagBar() {
        let w = tagBarView.bounds.width
        guard w > 0 else { return }
        var x: CGFloat = 16
        for view in tagBarView.subviews {
            if view.identifier?.rawValue == "tagbar-manage" {
                view.frame = CGRect(x: w - 16 - view.frame.width, y: 0, width: view.frame.width, height: 24)
            } else {
                view.frame = CGRect(x: x, y: 0, width: view.frame.width, height: 24)
                x += view.frame.width + 14
            }
        }
    }

    func colorLabel(_ color: DotistGroupColor) -> String {
        switch color {
        case .none: return "无颜色"
        case .red: return "红色"
        case .orange: return "橙色"
        case .yellow: return "黄色"
        case .green: return "绿色"
        case .teal: return "青色"
        case .blue: return "蓝色"
        case .purple: return "紫色"
        case .pink: return "粉色"
        }
    }

    func buildGroupColorSubmenu(groupID: String) -> NSMenu {
        let menu = NSMenu()
        let current = model.groups.first { $0.id == groupID }.map { DotistGroupColor(rawValue: $0.color) } ?? .none
        for color in DotistGroupColor.allCases {
            let item = ContextMenuActionItem(title: model.text(colorLabel(color))) { [weak self] in
                self?.model.setGroupColor(groupID, color)
            }
            item.state = current == color ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    func toggleGroupCollapsed(_ id: String) {
        leaveInputs()
        state.setGroupCollapsed(!state.collapsedGroups.contains(id), id: id)
    }
}

/// Pure AppKit toolbar icon / color swatch button with optional ⌘-drag reordering.
@MainActor
final class ToolbarIconButton: DotistPlainButton {
    let item: ToolbarItem?
    var isInteractable = true {
        didSet {
            if !isInteractable {
                resetInteractionState()
            }
        }
    }
    var onCommandDragBegin: (() -> Void)?
    var onCommandDragChange: ((CGFloat) -> Void)?
    var onCommandDragEnd: (() -> Void)?
    var onCommandDragCancel: (() -> Void)?

    var symbolName: String {
        didSet {
            symbolView.symbolName = symbolName
            symbolView.isHidden = swatchColor != nil
        }
    }
    var iconColor: NSColor = DotistDesign.muted {
        didSet { updateSymbolColor() }
    }
    var swatchColor: DotistGroupColor? {
        didSet {
            symbolView.isHidden = swatchColor != nil
            swatchView.swatchColor = swatchColor
            swatchView.isHidden = swatchColor == nil
        }
    }

    private final class ColorSwatchView: NSView {
        var swatchColor: DotistGroupColor? { didSet { needsDisplay = true } }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }
        override func draw(_ dirtyRect: NSRect) {
            guard let swatch = swatchColor, let ctx = NSGraphicsContext.current?.cgContext else { return }
            let circle = CGRect(x: (bounds.width - 14) / 2, y: (bounds.height - 14) / 2, width: 14, height: 14)
            if swatch == .none {
                ctx.setStrokeColor(DotistDesign.resolve(DotistDesign.faint, in: effectiveAppearance))
                ctx.setLineWidth(1)
                ctx.strokeEllipse(in: circle.insetBy(dx: 0.5, dy: 0.5))
            } else {
                let base = DotistTheme.swatch(swatch)
                let highlight = DotistTheme.mix(base, with: .white, by: 0.28)
                let colors = [
                    DotistDesign.resolve(highlight, in: effectiveAppearance),
                    DotistDesign.resolve(base, in: effectiveAppearance)
                ] as CFArray
                ctx.saveGState()
                ctx.addEllipse(in: circle)
                ctx.clip()
                if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.displayP3), colors: colors, locations: [0.0, 1.0]) {
                    ctx.drawLinearGradient(
                        gradient,
                        start: CGPoint(x: circle.midX, y: circle.minY),
                        end: CGPoint(x: circle.midX, y: circle.maxY),
                        options: []
                    )
                } else {
                    ctx.setFillColor(DotistDesign.resolve(base, in: effectiveAppearance))
                    ctx.fillEllipse(in: circle)
                }
                ctx.restoreGState()
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.32).cgColor)
                ctx.setLineWidth(0.5)
                ctx.strokeEllipse(in: circle.insetBy(dx: 0.25, dy: 0.25))
            }
        }
    }

    private let symbolView: OpticalSymbolView
    private let swatchView = ColorSwatchView()
    private var iconHovered = false
    private var dragStartX: CGFloat?
    private var isDraggingToolbar = false
    var onToolbarHoverNotice: ((Bool) -> Void)?

    init(item: ToolbarItem?, symbol: String, label: String) {
        self.item = item
        self.symbolName = symbol
        self.symbolView = OpticalSymbolView(name: symbol, size: 14, weight: .regular, color: DotistDesign.muted)
        super.init(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        self.title = ""
        pressedCornerRadius = 14
        pressScale = DotistButtonFeedback.defaultPressScale
        feedbackStyle = .luminous
        onHoverChange = { [weak self] hovering in
            guard let self else { return }
            self.iconHovered = hovering
            self.updateSymbolColor()
            self.onToolbarHoverNotice?(hovering)
        }
        symbolView.autoresizingMask = [.width, .height]
        symbolView.frame = bounds
        addSubview(symbolView)
        swatchView.autoresizingMask = [.width, .height]
        swatchView.frame = bounds
        swatchView.isHidden = true
        addSubview(swatchView)
        toolTip = label
        setAccessibilityLabel(label)
    }

    private func updateSymbolColor() {
        symbolView.tintColor = (iconHovered && iconColor === DotistDesign.muted) ? DotistDesign.ink : iconColor
    }

    required init?(coder: NSCoder) { nil }

    override func mouseEntered(with event: NSEvent) {
        guard isInteractable else { return }
        super.mouseEntered(with: event)
    }

    override func syncHoverFromPointer() {
        guard isInteractable else {
            resetInteractionState()
            return
        }
        super.syncHoverFromPointer()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isInteractable else { return nil }
        if layer?.animation(forKey: "dotist.toolbar.opacity") != nil,
           let pres = layer?.presentation(),
           pres.opacity < 0.15 {
            return nil
        }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        guard isInteractable else { return }
        if item != nil && item != .collapse && event.modifierFlags.contains(.command) {
            dragStartX = event.locationInWindow.x
            isDraggingToolbar = false
            return
        }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startX = dragStartX else { return }
        let dx = event.locationInWindow.x - startX
        if !isDraggingToolbar && abs(dx) >= 3 {
            isDraggingToolbar = true
            onCommandDragBegin?()
        }
        if isDraggingToolbar {
            onCommandDragChange?(dx)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil && (dragStartX != nil || isDraggingToolbar) {
            dragStartX = nil
            isDraggingToolbar = false
            onCommandDragCancel?()
        }
    }

    override func mouseUp(with event: NSEvent) {
        if dragStartX != nil {
            dragStartX = nil
            if isDraggingToolbar {
                isDraggingToolbar = false
                onCommandDragEnd?()
            } else if bounds.contains(convert(event.locationInWindow, from: nil)) {
                onAction?()
            }
            return
        }
        super.mouseUp(with: event)
    }
}

extension MainPanelView: NSPopoverDelegate {
    func popoverWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSPopover, closing === activePopover,
              let kind = activePopoverKind else { return }
        lastClosedPopover = (kind, CACurrentMediaTime())
    }

    func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover, closed === activePopover else { return }
        clearPopoverState(closedKind: activePopoverKind)
    }
}
