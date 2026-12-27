import AppKit
import Combine
import DotistCore
import QuartzCore

@MainActor
final class OnDemandTimerDriver: ObservableObject {
    private var timer: Timer?
    private var interval: TimeInterval = 0
    var action: (() -> Void)?
    var isRunning: Bool { timer != nil }

    func setActive(_ active: Bool, every interval: TimeInterval) {
        guard active else {
            stop()
            return
        }
        if timer != nil, self.interval == interval { return }
        stop()
        self.interval = interval
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.action?() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    isolated deinit { stop() }
}

/// Pure AppKit + Core Animation main task panel view (replaces SwiftUI MainWindow).
@MainActor
final class MainPanelView: FlippedView {
    let model: AppModel
    let state: TaskPanelState
    let updater: NativeUpdater?
    let showViews: () -> Void
    let showSearch: () -> Void
    let showSettings: () -> Void
    let showGroupPanel: (String) -> Void
    let collapse: () -> Void
    let close: (() -> Void)?
    let primary: Bool
    let isCompactOrAnimating: () -> Bool
    let sideTabDropTarget: ((CGPoint) -> String?)?
    let endSideTabDrop: (() -> Void)?

    let toolbarConfig = ToolbarConfig.shared
    let filterPresentation = DateFilterPresentation()
    let filterPushdownMotion = DateFilterSelectionMotion(selected: false)
    let reorderRuntime = TaskReorderRuntime()
    let dragMotion = TaskDragMotion()
    let selection = TaskSelectionController()
    let hold = TaskHoldTracker()

    // MARK: - Panel State
    var panelHovered = false {
        didSet {
            if panelHovered != oldValue {
                cancelPendingToolbarHoverReveal()
                if !panelHovered {
                    resetAllToolbarHoverStates()
                    if hoveredTaskID != nil {
                        hoveredTaskID = nil
                        reconcileVisibleTaskRowHover()
                    }
                }
                updateToolbarVisibility(animated: true)
            }
        }
    }
    var toolbarRevealGeneration: UInt64 = 0
    private var toolbarHoverRevealWorkItem: DispatchWorkItem?
    private var pendingToolbarHoverRevealDeadline: CFTimeInterval = 0
    static let headerToolbarHoverDelay: TimeInterval = 0.06
    static let bodyToolbarHoverDelay: TimeInterval = 0.15
    var composerHovered = false { didSet { if composerHovered != oldValue { updateComposerBar(); updateComposerGlassState(animated: true) } } }
    var composerFocused = false { didSet { if composerFocused != oldValue { handleComposerFocusChanged() } } }
    var composerCueVisible = false { didSet { updateComposerCue() } }
    var composerCueGeneration = UUID()

    var toolbarDrag: ToolbarDragSession?
    var toolbarFrames: [ToolbarItem: CGRect] = [:]
    var activePopover: NSPopover?
    var activePopoverKind: PopoverKind?
    var isContextMenuOpen = false
    var lastClosedPopover: (kind: PopoverKind, at: TimeInterval)?
    enum PopoverKind: Equatable { case color, calendar, composerDue, taskDue(String), draftDue }

    var shelfTarget: String?
    var sideTabTarget: String?
    var shelfFrames: [String: CGRect] = [:]

    var composerText = ""
    var composerComposing = false
    var composerSubmitting = false
    var selectedSuggestion = -1
    var tagSuggestionsDismissed = false
    var category = DotistGroup.inboxID
    var composerDate = TaskEntryDate()
    var composerReminderAt: String? = nil
    var composerRepeatRule: TaskRecurrence? = nil
    var composerWillFocus = false

    var addingToGroup: String?
    var groupTitles: [String: String] = [:]
    var savingGroupDraftSessionToken: UInt64?
    var groupSubmitting: Bool { savingGroupDraftSessionToken == draftSessionToken }
    var editingTaskID: String?
    var pinnedFilteredTaskID: String?
    var draftAfterTaskID: String?
    var draftTitle = ""
    var draftParentID: String?
    var draftHeight: CGFloat = 32
    var draftDueDate: String? = nil
    var draftReminderAt: String? = nil
    var draftRepeatRule: TaskRecurrence? = nil
    var draftFocused = false
    var savingDraftSessionToken: UInt64?
    var draftSaving: Bool { savingDraftSessionToken == draftSessionToken }
    var editedTitle = ""
    var editSaving = false
    var editHeight: CGFloat = 32
    var editClickWindowPoint: CGPoint?
    var pendingEdit: DotistTask?
    struct FailedDraftSnapshot {
        let sessionToken: UInt64
        let anchorID: String?
        let groupID: String?
        let title: String
        let parentID: String?
        let height: CGFloat
        let dueDate: String?
        let reminderAt: String?
        let repeatRule: TaskRecurrence?
        let focused: Bool
    }
    var failedDraftRecoveryQueue: [FailedDraftSnapshot] = []
    var failedDraftRecovery: FailedDraftSnapshot? { failedDraftRecoveryQueue.first }
    var draftSessionToken: UInt64 = 0
    var tagPopupVisibilityToken = 0
    var toastVisibilityToken = 0

    var manageGroups = false { didSet { if manageGroups != oldValue { updateManagerOverlay() } } }
    var manageTags = false { didSet { if manageTags != oldValue { updateManagerOverlay() } } }

    struct CompletedUndoEntry: Equatable {
        let id: UUID
        let taskIDs: [String]
        let title: String
        let rootCount: Int
    }

    @MainActor
    final class TaskRowFoldBatch {
        let id = UUID()
        var taskIDs: Set<String>
        let expanding: Bool
        let motion: DisclosureMotion

        init(taskIDs: Set<String>, expanding: Bool, initialFraction: CGFloat? = nil) {
            self.taskIDs = taskIDs
            self.expanding = expanding
            if let initialFraction {
                self.motion = DisclosureMotion(initialFraction: initialFraction)
            } else {
                self.motion = DisclosureMotion(expanded: !expanding)
            }
        }
    }

    static let completedArchiveGraceDuration: TimeInterval = 0.5
    var recentlyCompletedTaskIDs: [String: TimeInterval] = [:]
    private var knownCompletedTaskIDs: Set<String> = []
    private var panelInitiatedCompletionIDs: Set<String> = []
    private var completedArchiveTimer: Timer?
    var taskFoldBatches: [TaskRowFoldBatch] = []
    var pendingExpandTaskIDs: Set<String> = []
    var isFinalizingArchiveFold = false
    var previousScopeBeforeDone: String = "all"
    var previousCustomRangeBeforeDone: (String, String)? = nil
    var hoveredTaskID: String?
    var hoveredGroupID: String?
    var upcomingOpen = false

    var activePointerTask: DotistTask?
    var activePointerStartInPanel: CGPoint?
    var activePointerStartWindowPoint: CGPoint?
    var activePointerDragStarted = false
    var activePointerHoldTimer: Timer?
    var lastPointerDragTimestamp: TimeInterval?
    var lastPointerUpTimestamp: TimeInterval?
    var activeDragBaseEntries: [TaskListEntry]?
    var isFinalizingGroupCollapse = false
    var lastToolbarKey: String = ""
    var lastTagBarKey: String = ""
    var lastComposerCueKey: String = ""
    var drag: TaskListDrag? {
        get { reorderRuntime.drag }
        set { reorderRuntime.drag = newValue }
    }
    var ghostFrame = CGRect.zero
    var rowFrames: [TaskListRowFrame] = []
    var groupFrames: [TaskListGroupFrame] = []
    var listViewport = CGRect.zero
    var presentedEntries: [TaskListEntry] = [] {
        didSet { rebuildGroupRowPositionCache() }
    }
    var groupRowPositionCache: [Int: (index: Int, count: Int)] = [:]
    var lastRenderedListContext: String = ""
    var lastRenderedGroupID: String? = nil
    var lastRenderedScopeKey: String = ""
    var groupCollapseMotions: [String: DisclosureMotion] = [:]
    var lastCollapsedGroups: Set<String> = []

    var notice: String?
    var noticeLifetime = PausableToastLifetime(duration: 2)
    var undoToastLifetime = PausableToastLifetime(duration: 7)
    var undoToastVisible = false
    var completedUndoEntry: CompletedUndoEntry?
    var completedUndoToastLifetime = PausableToastLifetime(duration: 2.0)
    var repeatNoticeLifetime = PausableToastLifetime(duration: 7)
    var repeatNoticeVisible = false
    var activeReminderToastTask: DotistTask? = nil
    var reminderToastLifetime = PausableToastLifetime(duration: 8)

    // MARK: - Subviews
    let errorLabel = OpticalTextView(title: "", size: 12, language: "en", color: DotistDesign.danger)
    let headerContainer = FlippedView()
    let headerDragBackground = WindowDragHandleView()
    var toolbarItemViews: [ToolbarItem: NSView] = [:]
    var closePanelButton: DotistPlainButton?

    let filterStripClipView = FlippedView()
    let filterStripGlass = TransientGlassView()
    let filterStripScroll = NSScrollView()
    let filterStripDoc = FlippedView()
    let filterStripMaskLayer = CAGradientLayer()
    let filterStripHoverView = DateFilterHoverView()
    var filterButtons: [DraggableFilterButtonView] = []

    let contentBelowFilterView = FlippedView()
    let contentClickObserver = DateFilterContentClickView()
    let composerClickObserver = DateFilterContentClickView()
    let activeFilterLineView = HeaderTitleContainerView()
    let activeFilterLabel = OpticalTextView(title: "", size: 13, weight: .medium, language: "en", color: DotistDesign.muted)
    let todayCountLabel = OpticalTextView(title: "", size: 12, language: "en", color: DotistDesign.faint)

    let focusBarContainer = FlippedView()
    let focusDeckView = FocusDeckView()

    let tagBarView = FlippedView()
    let listHostView = FlippedView()
    let taskScrollView = NSScrollView()
    let taskTableView = DotistTaskTableView()
    let contentTransitionOpacity = TaskContentTransitionOpacity()
    let contentTransitionView = TaskContentTransitionView()
    let emptyStateView = TaskEmptyStateView()

    let composerAreaView = FlippedView()
    let composerBarView = FlippedView()
    let composerTopRule = CALayer()
    let composerFocusGlass = TransientGlassView()
    let composerGlassHost = FlippedView()
    let composerGroupDivider = CALayer()
    let composerCueLayer = CAShapeLayer()
    let composerGroupButton = DotistPlainButton()
    let composerGroupLabel = ComposerGroupLabelView()
    let composerField = ComposerTextField()
    let composerFocusButton = DotistPlainButton()
    let composerFocusIcon = OpticalSymbolView(name: "scope", size: 12, weight: .medium, color: DotistDesign.muted)
    let composerDueButton = DotistPlainButton()
    let composerDueLabel = OpticalTextView(title: "", size: 12, language: "en", color: DotistDesign.muted)
    let composerCalendarIcon = OpticalSymbolView(name: "calendar", size: ComposerMetrics.calendarSize, color: DotistDesign.muted)
    let tagSuggestionsPopup = FlippedView()
    let tagSuggestionsGlass = TransientGlassView()

    let groupShelfScroll = NSScrollView()
    let groupShelfDoc = FlippedView()
    var groupShelfLabels: [(id: String, view: OpticalTextView)] = []

    let toastContainer = FlippedView()
    let toastGlass = TransientGlassView()
    let toastContentHost = FlippedView()
    let toastLabel = OpticalTextView(title: "", size: 13, language: "en", color: DotistDesign.muted)
    let toastUndoButton = DotistPlainButton()
    let toastUndoLabel = OpticalTextView(title: "", size: 13, weight: .medium, language: "en", color: DotistDesign.accent)
    let toastSecondaryButton = DotistPlainButton()
    let toastSecondaryLabel = OpticalTextView(title: "", size: 13, weight: .medium, language: "en", color: DotistDesign.muted)
    let toastCloseButton = DotistPlainButton()
    let updatePillButton = UpdatePillButton()
    var toastTrackingArea: NSTrackingArea?

    let ghostConnectorView = TaskGhostConnectorView()
    let liftedBlockView = TaskLiftedBlockView()
    let interactionGuardView = TaskReorderInteractionGuardView()

    var groupManagerView: GroupManagerView?
    var tagManagerView: TagManagerView?

    let autoScrollTimer = OnDemandTimerDriver()
    let toastTimer = OnDemandTimerDriver()
    private var panelTrackingArea: NSTrackingArea?
    private var headerTrackingArea: NSTrackingArea?
    var composerTrackingArea: NSTrackingArea?
    private var subscriptions: Set<AnyCancellable> = []
    private var pendingReloadScheduled = false
    private var syncingScope = false

    var customStart: String? {
        get { state.customStart }
        set { state.customStart = newValue }
    }
    var customEnd: String? {
        get { state.customEnd }
        set { state.customEnd = newValue }
    }

    var panelTasks: [DotistTask] {
        var tasks = state.activeTag.map { TaskTags.filter(model.tasks, tag: $0, description: model.tagDescription) } ?? model.tasks
        if let pinned = pinnedFilteredTaskID ?? drag?.taskID,
           !tasks.contains(where: { $0.id == pinned }),
           let task = model.tasks.first(where: { $0.id == pinned }) {
            let hierarchy = TaskHierarchy(model.tasks)
            var existing = Set(tasks.map(\.id))
            for item in hierarchy.ancestors(of: pinned) + [task] where existing.insert(item.id).inserted {
                tasks.append(item)
            }
        }
        return tasks.filter { state.groupID == nil || $0.category == state.groupID }
    }

    init(
        model: AppModel,
        state: TaskPanelState,
        showViews: @escaping () -> Void,
        showSearch: @escaping () -> Void,
        showSettings: @escaping () -> Void,
        showGroupPanel: @escaping (String) -> Void,
        collapse: @escaping () -> Void,
        close: (() -> Void)? = nil,
        primary: Bool = true,
        isCompactOrAnimating: @escaping () -> Bool = { false },
        sideTabDropTarget: ((CGPoint) -> String?)? = nil,
        endSideTabDrop: (() -> Void)? = nil,
        initialUpcomingOpen: Bool = false,
        updater: NativeUpdater? = nil
    ) {
        self.model = model
        self.state = state
        self.updater = updater
        self.showViews = showViews
        self.showSearch = showSearch
        self.showSettings = showSettings
        self.showGroupPanel = showGroupPanel
        self.collapse = collapse
        self.close = close
        self.primary = primary
        self.isCompactOrAnimating = isCompactOrAnimating
        self.sideTabDropTarget = sideTabDropTarget
        self.endSideTabDrop = endSideTabDrop
        self.upcomingOpen = initialUpcomingOpen
        self.category = state.groupID ?? DotistGroup.inboxID
        self.lastCollapsedGroups = state.collapsedGroups
        self.knownCompletedTaskIDs = Set(model.tasks.filter(\.completed).map(\.id))
        if state.scope != "done" {
            self.previousScopeBeforeDone = state.scope
        }
        super.init(frame: NSRect(x: 0, y: 0, width: 364, height: 620))
        wantsLayer = true

        setupHierarchy()
        setupToolbar()
        setupFilterStrip()
        setupTaskList()
        setupFocusBar()
        setupComposerArea()
        setupOverlaysAndGuard()
        bindState()
        reloadAll()
    }

    required init?(coder: NSCoder) { nil }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
        activePointerHoldTimer?.invalidate()
        activePointerHoldTimer = nil
        cancelPendingToolbarHoverReveal()
        completedArchiveTimer?.invalidate()
        completedArchiveTimer = nil
        if drag != nil { model.endDrag() }
        for motion in groupCollapseMotions.values { motion.stop() }
        groupCollapseMotions.removeAll()
        for batch in taskFoldBatches { batch.motion.stop() }
        taskFoldBatches.removeAll()
        autoScrollTimer.stop()
        toastTimer.stop()
        filterPushdownMotion.stop()
        filterStripHoverView.stop()
        contentClickObserver.stop()
        composerClickObserver.stop()
        contentTransitionView.stop(publishOpacity: false)
        interactionGuardView.stop()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if window == nil {
            toolbarDrag = nil
            resetAllToolbarHoverStates()
            resetPointerDragState()
            if drag != nil && drag?.committing == false {
                cancelReorder()
            }
        } else {
            if let window {
                NotificationCenter.default.addObserver(
                    self,
                    selector: #selector(handleHostWindowResignedKey),
                    name: NSWindow.didResignKeyNotification,
                    object: window
                )
            }
            refreshPanelHoverFromPointer()
        }
    }

    @objc private func handleHostWindowResignedKey() {
        let pointerInsidePanel: Bool = {
            guard let window, window.isVisible, !isCompactOrAnimating() else { return false }
            let local = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
            return bounds.contains(local)
        }()
        if !pointerInsidePanel {
            cancelPendingToolbarHoverReveal()
        } else if !panelHovered {
            scheduleToolbarHoverReveal(delay: Self.headerToolbarHoverDelay)
        }
        syncAllToolbarHoverStates()
        if activePopover == nil, !isContextMenuOpen, window?.firstResponder is TaskRowCellView {
            window?.makeFirstResponder(nil)
        }
        reconcileVisibleTaskRowHover()
    }

    private func setupHierarchy() {
        addSubview(interactionGuardView)
        addSubview(errorLabel)
        addSubview(headerContainer)
        addSubview(filterStripClipView)

        contentBelowFilterView.addSubview(contentClickObserver)
        contentBelowFilterView.addSubview(tagBarView)
        contentBelowFilterView.addSubview(focusBarContainer)
        contentBelowFilterView.addSubview(listHostView)
        addSubview(contentBelowFilterView)

        composerAreaView.addSubview(composerClickObserver)
        addSubview(composerAreaView)
        addSubview(ghostConnectorView)
        addSubview(liftedBlockView)
        addSubview(toastContainer)
        addSubview(tagSuggestionsPopup)
        updatePillButton.isHidden = true
        updatePillButton.alphaValue = 0
        updatePillButton.onAction = { [weak self] in
            self?.updater?.install()
        }
        addSubview(updatePillButton)
    }

    private func setupOverlaysAndGuard() {
        reorderRuntime.registerPickup(self, role: .panel)
        reorderRuntime.handleInput = { [weak self] input in
            self?.handleReorderInput(input)
        }
        selection.onFocusTargetChanged = { [weak model] _, _ in
            model?.sealUndoHistory()
        }
        selection.onSelectionChanged = { [weak self] _ in
            self?.refreshVisibleTaskRowAppearance()
        }
        selection.onKeyboardFocusRequested = { [weak self] id in
            self?.focusTaskRow(id)
        }
        selection.navigation.sink { [weak self] id in
            self?.scrollToTaskID(id)
        }.store(in: &subscriptions)

        interactionGuardView.cancel = { [weak self] in self?.cancelReorder() }
        interactionGuardView.undoRedo = { [weak self] redo in self?.handleUndoShortcut(redo: redo) ?? false }
        interactionGuardView.dismissEditor = { [weak self] in self?.dismissEditorFromOutsideClick() }
        interactionGuardView.dismissEditorAfterControlClick = { [weak self] in self?.dismissEditorAfterControlClick() }
        interactionGuardView.onPointerDown = { [weak self] hitEditor in
            self?.hold.pointerInsideEditor = hitEditor
            self?.hold.dismissedEditingTaskID = nil
        }
        interactionGuardView.onPointerDragged = { [weak self] event in
            self?.handleRowPointerDragged(windowPoint: event.locationInWindow, eventTimestamp: event.timestamp)
        }
        interactionGuardView.onPointerEnded = { [weak self] event in
            self?.handleRowPointerUp(windowPoint: event.locationInWindow, eventTimestamp: event.timestamp)
        }
        interactionGuardView.onPointerUp = { [weak self] in
            self?.hold.pointerInsideEditor = false
            if self?.pinnedFilteredTaskID != nil {
                self?.pinnedFilteredTaskID = nil
                self?.scheduleReload()
            }
        }

        autoScrollTimer.action = { [weak self] in
            self?.autoScrollReorder()
        }
        toastTimer.action = { [weak self] in
            self?.tickToasts()
        }
    }

    private func bindState() {
        model.$tasks.dropFirst().sink { [weak self] tasks in
            self?.syncRecentlyCompletedTasks(from: tasks)
            self?.scheduleReload()
        }.store(in: &subscriptions)

        model.$groups.dropFirst().sink { [weak self] groups in
            guard let self else { return }
            if let id = self.state.groupID, !groups.contains(where: { $0.id == id }) { self.state.groupID = nil }
            if !groups.contains(where: { $0.id == self.category }) { self.category = self.state.groupID ?? DotistGroup.inboxID }
            self.scheduleReload()
        }.store(in: &subscriptions)

        model.$settings.dropFirst().sink { [weak self] _ in
            self?.updateUpdatePill(animated: false)
            self?.scheduleReload()
        }.store(in: &subscriptions)

        updater?.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateUpdatePill(animated: true)
            }.store(in: &subscriptions)

        model.$tagDescription.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let tag = self.state.activeTag, !self.model.tagCounts.contains(where: { $0.tag == tag && $0.open > 0 }) {
                    self.state.activeTag = nil
                }
                self.scheduleReload()
            }
        }.store(in: &subscriptions)

        AppModel.civilDateChanges().sink { [weak self] _ in
            self?.scheduleReload()
        }.store(in: &subscriptions)

        model.$error.dropFirst().sink { [weak self] error in
            self?.updateErrorBanner(error: error)
            self?.needsLayout = true
        }.store(in: &subscriptions)

        model.$undo.dropFirst().sink { [weak self] entry in
            guard let self else { return }
            if entry != nil {
                self.completedUndoEntry = nil
            }
            self.undoToastVisible = entry != nil
            self.undoToastLifetime.restart(at: ProcessInfo.processInfo.systemUptime)
            self.updateToastVisibility()
        }.store(in: &subscriptions)

        model.$repeatNotice.dropFirst().sink { [weak self] entry in
            guard let self else { return }
            if entry != nil {
                self.completedUndoEntry = nil
            }
            self.repeatNoticeVisible = entry != nil
            self.repeatNoticeLifetime.restart(at: ProcessInfo.processInfo.systemUptime)
            self.updateToastVisibility()
        }.store(in: &subscriptions)

        model.notifications.$pendingReminderTaskIDs.dropFirst().sink { [weak self] pendingIDs in
            guard let self else { return }
            if let toastTask = self.activeReminderToastTask,
               !pendingIDs.contains(toastTask.id),
               toastTask.id != "dotist-test-preview" {
                self.activeReminderToastTask = nil
                self.updateToastVisibility()
            }
            self.scheduleReload()
        }.store(in: &subscriptions)

        model.$scope.dropFirst().sink { [weak self] scope in
            guard let self, self.primary, !self.syncingScope else { return }
            if self.state.scope != scope {
                self.syncingScope = true
                self.state.scope = scope
                self.syncingScope = false
            }
        }.store(in: &subscriptions)

        model.$scopeNavigation.dropFirst().sink { [weak self] _ in
            guard let self, self.primary else { return }
            self.state.activeTag = nil
            self.customStart = nil
            self.customEnd = nil
            self.manageGroups = false
            self.manageTags = false
            self.scheduleReload()
        }.store(in: &subscriptions)

        model.$gotoGroup.dropFirst().sink { [weak self] id in
            guard let id else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.primary, self.model.gotoGroup == id else { return }
                self.state.groupID = id == DotistGroup.inboxID ? nil : id
                self.reloadListEntries()
                self.scrollToGroupID(id)
                self.model.gotoGroup = nil
            }
        }.store(in: &subscriptions)

        model.$focusNavigation.dropFirst().sink { [weak self] _ in
            guard let self, self.primary, let id = self.model.focusId else { return }
            if let task = self.model.tasks.first(where: { $0.id == id }),
               task.completed,
               (self.state.scope != "done" || self.customDateRange != nil),
               !self.isRecentlyCompleted(task.id) {
                if self.state.scope != "done" {
                    self.previousScopeBeforeDone = self.state.scope
                    self.previousCustomRangeBeforeDone = self.customDateRange.map { ($0.start, $0.end) }
                }
                self.customStart = nil
                self.customEnd = nil
                self.state.scope = "done"
            }
            self.reloadListEntries()
            self.selection.setFocusTarget(id)
            self.scrollToTaskID(id)
        }.store(in: &subscriptions)

        state.$groupID.dropFirst().sink { [weak self] id in
            guard let self else { return }
            self.stopAllTaskFoldBatches()
            self.cancelReorder()
            self.category = id ?? DotistGroup.inboxID
            self.leaveInputs()
            self.clearRowFocusAndHover()
            self.selection.update { $0.clear() }
            self.scheduleReload()
        }.store(in: &subscriptions)

        state.$scope.dropFirst().sink { [weak self] scope in
            guard let self else { return }
            self.stopAllTaskFoldBatches()
            if scope != "done" {
                self.previousScopeBeforeDone = scope
            }
            if self.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.composerDate.contextDay = nil
            }
            self.cancelReorder()
            self.leaveInputs()
            self.clearRowFocusAndHover()
            self.selection.update { $0.clear() }
            if self.primary && !self.syncingScope && self.model.scope != scope {
                self.syncingScope = true
                self.model.scope = scope
                self.syncingScope = false
            }
            self.updateToolbarButtonStates()
            self.updateToolbarVisibility(animated: true)
            self.scheduleReload()
        }.store(in: &subscriptions)

        state.$activeTag.dropFirst().sink { [weak self] _ in
            self?.clearRowFocusAndHover()
            self?.scheduleReload()
        }.store(in: &subscriptions)

        state.$customStart.dropFirst().sink { [weak self] _ in
            self?.scheduleReload()
        }.store(in: &subscriptions)

        state.$customEnd.dropFirst().sink { [weak self] _ in
            self?.scheduleReload()
        }.store(in: &subscriptions)

        state.$collapsedGroups.dropFirst().sink { [weak self] nextCollapsed in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.handleCollapsedGroupsChanged(to: nextCollapsed)
            }
        }.store(in: &subscriptions)

        toolbarConfig.$order.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.rebuildToolbarControls() }
        }.store(in: &subscriptions)

        toolbarConfig.$visibility.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.rebuildToolbarControls() }
        }.store(in: &subscriptions)

        filterPresentation.$isOpen.dropFirst().sink { [weak self] open in
            guard let self else { return }
            self.filterPushdownMotion.setSelected(open, reduceMotion: DotistMotion.shouldReduceMotion)
            self.filterStripHoverView.enabled = open
            self.contentClickObserver.enabled = open
            self.composerClickObserver.enabled = open
            self.updateToolbarButtonStates(filterOpenOverride: open)
            self.updateToolbarVisibility(animated: !DotistMotion.shouldReduceMotion, filterOpenOverride: open)
            self.needsLayout = true
        }.store(in: &subscriptions)

        filterPushdownMotion.onFractionChanged = { [weak self] _ in
            self?.layoutForFilterFraction()
        }

        DotistTypography.shared.$preferences.dropFirst().sink { [weak self] _ in
            self?.scheduleReload()
        }.store(in: &subscriptions)
    }

    private func clearRowFocusAndHover() {
        hoveredTaskID = nil
        if window?.firstResponder is TaskRowCellView {
            window?.makeFirstResponder(nil)
        }
        reconcileVisibleTaskRowHover()
    }

    func reconcileVisibleTaskRowHover() {
        let range = taskTableView.rows(in: taskTableView.visibleRect)
        guard range.length > 0 else { return }
        for rowIndex in range.location..<(range.location + range.length) {
            if let cell = taskTableView.view(atColumn: 0, row: rowIndex, makeIfNecessary: false) as? TaskRowCellView {
                cell.syncHoverFromPointer()
            }
        }
    }

    func scheduleReload() {
        guard !pendingReloadScheduled else { return }
        pendingReloadScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingReloadScheduled = false
            self.reloadAll()
        }
    }

    func syncPanelThemeTint() {
        let activeColor = model.themeColor(forGroup: state.groupID)
        filterStripGlass.groupColor = activeColor
        composerFocusGlass.groupColor = activeColor
        focusDeckView.glassTintColor = activeColor
        for view in toolbarItemViews.values {
            (view as? DotistPlainButton)?.glassTintColor = activeColor
        }
        closePanelButton?.glassTintColor = activeColor
    }

    func reloadAll() {
        pruneStaleInputState()
        updateErrorBanner()
        let desiredFilterMode = DateFilterPresentation.Mode(rawValue: model.settings.filterStripMode) ?? .auto
        if filterPresentation.mode != desiredFilterMode {
            filterPresentation.mode = desiredFilterMode
        }
        rebuildToolbarControls()
        syncPanelThemeTint()
        rebuildFilterStripButtons()
        updateActiveFilterLine()
        rebuildTagBar()
        reloadListEntries()
        updateFocusBar()
        updateComposerBar()
        updateToastVisibility()
        needsLayout = true
        layout()
        selection.ensureValidFocusTarget(in: displayOrder)
    }

    private func updateErrorBanner(error overrideError: String?? = nil) {
        let currentError = overrideError ?? model.error
        if let err = currentError {
            errorLabel.isHidden = false
            errorLabel.title = model.text(err)
            errorLabel.language = model.language
        } else {
            errorLabel.isHidden = true
        }
    }

    private func updateManagerOverlay() {
        groupManagerView?.removeFromSuperview()
        groupManagerView = nil
        tagManagerView?.removeFromSuperview()
        tagManagerView = nil

        let showingManager = manageGroups || manageTags
        if showingManager {
            toolbarDrag = nil
            activePopover?.close()
        }
        headerContainer.isHidden = showingManager
        filterStripClipView.isHidden = showingManager
        contentBelowFilterView.isHidden = showingManager
        updateFocusBar()
        composerAreaView.isHidden = showingManager
        updateUpdatePill(animated: false)

        if manageTags {
            let view = TagManagerView(
                model: model,
                close: { [weak self] in self?.manageTags = false },
                groups: { [weak self] in self?.manageTags = false; self?.manageGroups = true },
                select: { [weak self] tag in self?.state.activeTag = tag; self?.state.scope = "all" },
                onRename: { [weak self] old, new in
                    if self?.state.activeTag == old { self?.state.activeTag = new }
                }
            )
            addSubview(view)
            tagManagerView = view
        } else if manageGroups {
            let view = GroupManagerView(
                model: model,
                close: { [weak self] in self?.manageGroups = false },
                tags: { [weak self] in self?.manageGroups = false; self?.manageTags = true }
            )
            addSubview(view)
            groupManagerView = view
        }
        needsLayout = true
        layout()
        if !showingManager {
            refreshPanelHoverFromPointer()
        }
    }

    func cancelPendingToolbarHoverReveal() {
        toolbarHoverRevealWorkItem?.cancel()
        toolbarHoverRevealWorkItem = nil
        pendingToolbarHoverRevealDeadline = 0
    }

    private func scheduleToolbarHoverReveal(delay: TimeInterval) {
        guard !panelHovered else { return }
        if DotistMotion.shouldReduceMotion {
            panelHovered = true
            return
        }
        let now = CACurrentMediaTime()
        let desiredDeadline = now + delay
        if toolbarHoverRevealWorkItem != nil && pendingToolbarHoverRevealDeadline <= desiredDeadline + 0.01 {
            return
        }
        cancelPendingToolbarHoverReveal()
        pendingToolbarHoverRevealDeadline = desiredDeadline
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.toolbarHoverRevealWorkItem = nil
            self.pendingToolbarHoverRevealDeadline = 0
            guard let window = self.window, window.isVisible, !self.isCompactOrAnimating() else { return }
            let winPt = window.convertPoint(fromScreen: NSEvent.mouseLocation)
            let local = self.convert(winPt, from: nil)
            if self.bounds.contains(local) {
                self.panelHovered = true
            }
        }
        toolbarHoverRevealWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func noteToolbarControlHovered(_ hovering: Bool) {
        guard hovering, !panelHovered, !isCompactOrAnimating() else { return }
        scheduleToolbarHoverReveal(delay: Self.headerToolbarHoverDelay)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let panelTrackingArea { removeTrackingArea(panelTrackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        panelTrackingArea = area

        if let headerTrackingArea { removeTrackingArea(headerTrackingArea) }
        let headerRect = CGRect(x: 0, y: 0, width: bounds.width, height: min(bounds.height, 56))
        let hArea = NSTrackingArea(rect: headerRect, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(hArea)
        headerTrackingArea = hArea
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard !panelHovered, !isCompactOrAnimating() else { return }
        let local = convert(event.locationInWindow, from: nil)
        if local.y <= 56 && bounds.contains(local) {
            scheduleToolbarHoverReveal(delay: Self.headerToolbarHoverDelay)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        if event.trackingArea === headerTrackingArea {
            scheduleToolbarHoverReveal(delay: Self.headerToolbarHoverDelay)
        } else if event.trackingArea === panelTrackingArea {
            let local = convert(event.locationInWindow, from: nil)
            let delay = local.y <= 56 ? Self.headerToolbarHoverDelay : Self.bodyToolbarHoverDelay
            scheduleToolbarHoverReveal(delay: delay)
        } else if event.trackingArea === composerTrackingArea {
            composerHovered = true
        } else if event.trackingArea === toastTrackingArea {
            let now = ProcessInfo.processInfo.systemUptime
            noticeLifetime.setHovered(true, at: now)
            undoToastLifetime.setHovered(true, at: now)
            completedUndoToastLifetime.setHovered(true, at: now)
            repeatNoticeLifetime.setHovered(true, at: now)
            reminderToastLifetime.setHovered(true, at: now)
        }
    }

    override func mouseExited(with event: NSEvent) {
        if event.trackingArea === panelTrackingArea {
            cancelPendingToolbarHoverReveal()
            panelHovered = false
        } else if event.trackingArea === headerTrackingArea {
            return
        } else if event.trackingArea === composerTrackingArea {
            composerHovered = false
        } else if event.trackingArea === toastTrackingArea {
            let now = ProcessInfo.processInfo.systemUptime
            noticeLifetime.setHovered(false, at: now)
            undoToastLifetime.setHovered(false, at: now)
            completedUndoToastLifetime.setHovered(false, at: now)
            repeatNoticeLifetime.setHovered(false, at: now)
            reminderToastLifetime.setHovered(false, at: now)
        }
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0 else { return }

        interactionGuardView.frame = bounds

        if let gm = groupManagerView {
            gm.frame = bounds
            return
        }
        if let tm = tagManagerView {
            tm.frame = bounds
            return
        }

        var y: CGFloat = 0
        if !errorLabel.isHidden {
            errorLabel.frame = CGRect(x: 16, y: y + 4, width: max(0, w - 32), height: 18)
            y += 22
        }

        headerContainer.frame = CGRect(x: 0, y: y, width: w, height: 44)
        layoutToolbar()
        y += 44

        let filterFraction = filterPushdownMotion.fraction
        let filterH = (TaskDateFilterMetrics.rowHeight * filterFraction).rounded()
        let filterBottomGap = (8 * filterFraction).rounded()
        filterStripClipView.frame = CGRect(x: 0, y: y, width: w, height: filterH)
        filterStripClipView.alphaValue = filterFraction
        filterStripClipView.isHidden = filterFraction <= 0.001
        layoutFilterStrip(width: w)
        y += filterH + filterBottomGap

        let composerH = ComposerMetrics.barHeight
        let belowH = max(0, h - y - composerH)
        contentBelowFilterView.frame = CGRect(x: 0, y: y, width: w, height: belowH)
        contentClickObserver.frame = contentBelowFilterView.bounds
        composerClickObserver.frame = composerAreaView.bounds

        var by: CGFloat = 0

        let hasTags = state.activeTag != nil && model.tagCounts.contains { $0.open > 0 }
        tagBarView.isHidden = !hasTags
        if hasTags {
            tagBarView.frame = CGRect(x: 0, y: by, width: w, height: 24)
            layoutTagBar()
            by += 24
        }

        if !focusBarContainer.isHidden {
            let deckH = focusDeckView.requiredHeight
            focusBarContainer.frame = CGRect(x: 0, y: by, width: w, height: deckH)
            layoutFocusBar()
            by += deckH
        }

        let listH = max(0, belowH - by)
        let savedScrollOrigin = taskScrollView.contentView.bounds.origin
        listHostView.frame = CGRect(x: 0, y: by, width: w, height: listH)
        taskScrollView.frame = listHostView.bounds
        if savedScrollOrigin == .zero && taskScrollView.contentView.bounds.origin != .zero {
            taskScrollView.contentView.setBoundsOrigin(.zero)
            taskScrollView.reflectScrolledClipView(taskScrollView.contentView)
        }
        contentTransitionView.frame = listHostView.bounds
        syncEmptyStateFrame()
        taskScrollView.layoutSubtreeIfNeeded()
        if let col = taskTableView.tableColumns.first {
            let contentW = taskScrollView.contentSize.width
            let colW = max(100, contentW > 0 ? contentW : w)
            if abs(col.width - colW) > 0.5 { col.width = colW }
        }
        taskTableView.layoutSubtreeIfNeeded()
        listViewport = convert(listHostView.bounds, from: listHostView)

        composerAreaView.frame = CGRect(x: 0, y: h - composerH, width: w, height: composerH)
        layoutComposerArea()

        ghostConnectorView.frame = bounds
        layoutToastAndSuggestions()
        layoutUpdatePill()
        updateGuardRowFrames()
    }

    /// Lightweight per-frame geometry update during 120Hz filter-strip pushdown (avoids full toolbar/composer/suggestions rebuild).
    func layoutForFilterFraction() {
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0, groupManagerView == nil, tagManagerView == nil else { return }

        var y: CGFloat = errorLabel.isHidden ? 44 : 66
        let filterFraction = filterPushdownMotion.fraction
        let filterH = (TaskDateFilterMetrics.rowHeight * filterFraction).rounded()
        let filterBottomGap = (8 * filterFraction).rounded()
        filterStripClipView.frame = CGRect(x: 0, y: y, width: w, height: filterH)
        filterStripClipView.alphaValue = filterFraction
        filterStripClipView.isHidden = filterFraction <= 0.001
        y += filterH + filterBottomGap

        let composerH = ComposerMetrics.barHeight
        let belowH = max(0, h - y - composerH)
        contentBelowFilterView.frame = CGRect(x: 0, y: y, width: w, height: belowH)
        contentClickObserver.frame = contentBelowFilterView.bounds

        var by: CGFloat = tagBarView.isHidden ? 0 : 24
        if !focusBarContainer.isHidden {
            let deckH = focusDeckView.requiredHeight
            focusBarContainer.frame = CGRect(x: 0, y: by, width: w, height: deckH)
            by += deckH
        }
        let listH = max(0, belowH - by)
        listHostView.frame = CGRect(x: 0, y: by, width: w, height: listH)
        taskScrollView.frame = listHostView.bounds
        contentTransitionView.frame = listHostView.bounds
        syncEmptyStateFrame()
        listViewport = convert(listHostView.bounds, from: listHostView)
        if filterFraction <= 0.001 || filterFraction >= 0.999 {
            refreshCachedFramesFromTable()
            updateGuardRowFrames()
        }
    }

    var hasActiveInteractionPreventingAutoCollapse: Bool {
        if editingTaskID != nil || draftAfterTaskID != nil || addingToGroup != nil { return true }
        if composerFocused || !composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if drag != nil || model.dragId != nil { return true }
        if activePopover?.isShown == true || isContextMenuOpen { return true }
        if manageGroups || manageTags { return true }
        return false
    }

    func focusComposerForNewTask() {
        if manageGroups || manageTags {
            manageGroups = false
            manageTags = false
        }
        if editingTaskID != nil {
            flushInputsOptimistically()
        }
        if draftAfterTaskID != nil || addingToGroup != nil {
            clearInputs()
            reloadListEntries()
        }
        selection.update { $0.clear() }
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(composerField)
        syncComposerFieldFocus()
    }

    /// Hierarchical Escape unwinding (never collapses the panel to bubble at the bottom layer).
    @discardableResult
    func handleEscapeKey() -> Bool {
        if let textView = window?.firstResponder as? NSTextView, textView.hasMarkedText() {
            return false
        }
        if drag != nil {
            cancelReorder()
            return true
        }
        if manageGroups || manageTags {
            manageGroups = false
            manageTags = false
            return true
        }
        if let popover = activePopover, popover.isShown {
            popover.close()
            return true
        }
        if filterPresentation.isOpen && filterPresentation.mode != .always {
            filterPresentation.dismiss()
            return true
        }
        if editingTaskID != nil {
            cancelEditing()
            return true
        }
        if draftAfterTaskID != nil || addingToGroup != nil {
            clearInputs()
            reloadListEntries()
            return true
        }
        if !tagSuggestionsPopup.isHidden && !tagSuggestions.isEmpty && !tagSuggestionsDismissed {
            tagSuggestionsDismissed = true
            selectedSuggestion = -1
            updateTagSuggestionsPopup()
            return true
        }
        if composerFocused || composerField.currentEditor() != nil {
            window?.makeFirstResponder(nil)
            composerFocused = false
            return true
        }
        if !selection.value.ids.isEmpty || window?.firstResponder is TaskRowCellView {
            selection.update { $0.clear() }
            if window?.firstResponder is TaskRowCellView {
                window?.makeFirstResponder(nil)
            }
            reloadListEntries()
            return true
        }
        return false
    }

    override func cancelOperation(_ sender: Any?) {
        _ = handleEscapeKey()
    }

    func setupFocusBar() {
        focusBarContainer.wantsLayer = true
        focusBarContainer.isHidden = true
        focusBarContainer.setAccessibilityIdentifier("panel-focus-bar")

        focusDeckView.onComplete = { [weak self] task in
            guard let self else { return }
            if !task.completed {
                self.panelInitiatedCompletionIDs.insert(task.id)
            }
            self.model.complete(task)
        }
        focusDeckView.onJump = { [weak self] task in
            self?.jumpToTask(task)
        }
        focusDeckView.onClearFocus = { [weak self] in
            self?.model.setFocusedTask(nil)
            self?.showNotice("已取消当前聚焦")
        }
        focusBarContainer.addSubview(focusDeckView)
    }

    func updateFocusBar() {
        let showingManager = manageGroups || manageTags
        let activeFocused = model.focusedTask
        guard !showingManager, activeFocused != nil else {
            focusBarContainer.isHidden = true
            focusDeckView.update(activeFocusedTask: nil, model: model)
            return
        }
        focusBarContainer.isHidden = false
        focusDeckView.update(activeFocusedTask: activeFocused, model: model)
        layoutFocusBar()
    }

    func layoutFocusBar() {
        guard !focusBarContainer.isHidden else { return }
        focusDeckView.frame = focusBarContainer.bounds
        focusDeckView.layoutSubtreeIfNeeded()
    }

    func jumpToFocusedTask() {
        guard let task = model.focusedTask else { return }
        jumpToTask(task)
    }

    func jumpToTask(_ task: DotistTask) {
        if task.id == hiddenFocusedTaskID {
            let targetGroupID: String? = task.category == DotistGroup.inboxID ? nil : task.category
            let needsNav = state.groupID != targetGroupID
                || state.activeTag != nil
                || customStart != nil
                || customEnd != nil
                || state.scope != "all"
                || state.collapsedGroups.contains(task.category)
            if needsNav {
                state.groupID = targetGroupID
                state.activeTag = nil
                customStart = nil
                customEnd = nil
                state.scope = "all"
                state.setGroupCollapsed(false, id: task.category)
                reloadAll()
            }
            return
        }
        if !presentedEntries.contains(where: { $0.row?.task.id == task.id }) {
            state.groupID = task.category == DotistGroup.inboxID ? nil : task.category
            state.activeTag = nil
            customStart = nil
            customEnd = nil
            state.scope = "all"
            state.setGroupCollapsed(false, id: task.category)
            reloadAll()
        }
        selection.setFocusTarget(task.id)
        focusTaskRow(task.id)
        scrollToTaskID(task.id)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateFocusBar()
    }

    var isViewingCompletedArchive: Bool {
        customDateRange == nil && state.scope == "done"
    }

    func isRecentlyCompleted(_ taskID: String) -> Bool {
        recentlyCompletedTaskIDs[taskID] != nil
    }

    var archivingTaskIDs: Set<String> {
        var ids: Set<String> = []
        for batch in taskFoldBatches where !batch.expanding {
            ids.formUnion(batch.taskIDs)
        }
        return ids
    }

    func isArchivingTask(_ taskID: String) -> Bool {
        taskFoldBatches.contains { !$0.expanding && $0.taskIDs.contains(taskID) }
    }

    func taskFoldFraction(for taskID: String) -> CGFloat? {
        taskFoldBatches.last { $0.taskIDs.contains(taskID) }?.motion.fraction
    }

    func stopAllTaskFoldBatches() {
        for batch in taskFoldBatches { batch.motion.stop() }
        taskFoldBatches.removeAll()
        pendingExpandTaskIDs.removeAll()
    }

    func removeTaskIDsFromFoldBatches(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        for batch in taskFoldBatches {
            batch.taskIDs.subtract(ids)
            if batch.taskIDs.isEmpty {
                batch.motion.stop()
            }
        }
        taskFoldBatches.removeAll { $0.taskIDs.isEmpty }
    }

    func startTaskFoldBatch(taskIDs: Set<String>, expanding: Bool, initialFraction: CGFloat? = nil) {
        guard !taskIDs.isEmpty else { return }
        removeTaskIDsFromFoldBatches(taskIDs)
        let batch = TaskRowFoldBatch(taskIDs: taskIDs, expanding: expanding, initialFraction: initialFraction)
        batch.motion.onFractionChanged = { [weak self, weak batch] _ in
            guard let self, let batch else { return }
            self.applyTaskFoldMotionTick(for: batch)
        }
        taskFoldBatches.append(batch)
        batch.motion.setExpanded(expanding, reduceMotion: DotistMotion.shouldReduceMotion || window?.isVisible != true)
    }

    func syncRecentlyCompletedTasks(from tasks: [DotistTask], now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let currentCompleted = Set(tasks.filter(\.completed).map(\.id))
        let newlyCompleted = currentCompleted.subtracting(knownCompletedTaskIDs)
        let newlyReopened = knownCompletedTaskIDs.subtracting(currentCompleted)
        knownCompletedTaskIDs = currentCompleted

        for id in Array(recentlyCompletedTaskIDs.keys) where !currentCompleted.contains(id) {
            recentlyCompletedTaskIDs.removeValue(forKey: id)
            panelInitiatedCompletionIDs.remove(id)
        }

        if !newlyReopened.isEmpty {
            let existingFractions = newlyReopened.compactMap { taskFoldFraction(for: $0) }
            removeTaskIDsFromFoldBatches(newlyReopened)
            let requestedExpand = pendingExpandTaskIDs.intersection(newlyReopened)
            pendingExpandTaskIDs.subtract(newlyReopened)
            let shouldExpandIDs = requestedExpand.isEmpty
                ? (existingFractions.isEmpty ? Set<String>() : newlyReopened)
                : requestedExpand
            if !shouldExpandIDs.isEmpty,
               !isViewingCompletedArchive,
               !DotistMotion.shouldReduceMotion,
               window?.isVisible == true {
                let startFraction = existingFractions.min() ?? 0
                startTaskFoldBatch(taskIDs: shouldExpandIDs, expanding: true, initialFraction: startFraction)
            }
        }

        if let activeCompletedUndo = completedUndoEntry {
            let remainingCompletedIDs = activeCompletedUndo.taskIDs.filter { currentCompleted.contains($0) }
            if remainingCompletedIDs.isEmpty {
                completedUndoEntry = nil
                updateToastVisibility()
            } else if remainingCompletedIDs.count != activeCompletedUndo.taskIDs.count {
                completedUndoEntry = CompletedUndoEntry(
                    id: activeCompletedUndo.id,
                    taskIDs: remainingCompletedIDs,
                    title: activeCompletedUndo.title,
                    rootCount: activeCompletedUndo.rootCount
                )
            }
        }

        if !isViewingCompletedArchive {
            let expiry = now + Self.completedArchiveGraceDuration
            for id in newlyCompleted {
                recentlyCompletedTaskIDs[id] = expiry
            }
            if !newlyCompleted.isEmpty {
                removeTaskIDsFromFoldBatches(newlyCompleted)
            }
        }
        pruneAndScheduleCompletedArchiveTimer(now: now)
    }

    func pruneAndScheduleCompletedArchiveTimer(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        completedArchiveTimer?.invalidate()
        completedArchiveTimer = nil

        var expiredIDs: [String] = []
        for (id, expiry) in recentlyCompletedTaskIDs where expiry <= now {
            recentlyCompletedTaskIDs.removeValue(forKey: id)
            expiredIDs.append(id)
        }
        if !expiredIDs.isEmpty {
            let initiatedIDs = panelInitiatedCompletionIDs
            for id in expiredIDs { panelInitiatedCompletionIDs.remove(id) }
            var startedAnimatedFold = false
            if !isViewingCompletedArchive {
                let presentedTaskIDs = Set(presentedEntries.compactMap { $0.row?.task.id })
                let scopedPanelTaskIDs = Set(panelTasks.map(\.id))
                let expiredSet = Set(expiredIDs)
                let visibleExpired = model.tasks.filter { task in
                    expiredSet.contains(task.id)
                        && task.completed
                        && task.deletedAt == nil
                        && (presentedTaskIDs.contains(task.id) || scopedPanelTaskIDs.contains(task.id) || initiatedIDs.contains(task.id))
                }
                if !visibleExpired.isEmpty {
                    let visibleIDSet = Set(visibleExpired.map(\.id))
                    let batchRoots = visibleExpired.filter { task in
                        task.parentId.map { !visibleIDSet.contains($0) } ?? true
                    }
                    let effectiveRoots = batchRoots.isEmpty ? visibleExpired : batchRoots
                    let coveredByRepeatNotice = repeatNoticeVisible
                        && model.repeatNotice != nil
                        && effectiveRoots.allSatisfy { $0.repeatNextId != nil }
                    if !coveredByRepeatNotice {
                        completedUndoEntry = CompletedUndoEntry(
                            id: UUID(),
                            taskIDs: visibleExpired.map(\.id),
                            title: effectiveRoots[0].title,
                            rootCount: effectiveRoots.count
                        )
                        completedUndoToastLifetime.restart(at: now)
                        undoToastVisible = false
                        updateToastVisibility()
                    }
                    let mountedExpiredIDs = visibleIDSet.intersection(presentedTaskIDs)
                    if !mountedExpiredIDs.isEmpty, !DotistMotion.shouldReduceMotion, window?.isVisible == true {
                        startTaskFoldBatch(taskIDs: mountedExpiredIDs, expanding: false)
                        startedAnimatedFold = true
                    }
                }
            }
            if startedAnimatedFold {
                // Refresh group headers in place so any group whose last active task just began
                // folding starts its smooth ink -> faint transition in lockstep with the row fold.
                reloadListEntries()
            } else {
                scheduleReload()
            }
        }
        if let nextExpiry = recentlyCompletedTaskIDs.values.min() {
            let delay = max(0.05, nextExpiry - now)
            completedArchiveTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.pruneAndScheduleCompletedArchiveTimer()
                }
            }
        }
    }

    func toggleCompletedArchive() {
        stopAllTaskFoldBatches()
        if isViewingCompletedArchive {
            let targetScope = previousScopeBeforeDone == "done" ? "all" : previousScopeBeforeDone
            if let range = previousCustomRangeBeforeDone {
                customStart = range.0
                customEnd = range.1
                previousCustomRangeBeforeDone = nil
            }
            state.scope = targetScope
        } else {
            previousScopeBeforeDone = state.scope
            previousCustomRangeBeforeDone = customDateRange.map { ($0.start, $0.end) }
            customStart = nil
            customEnd = nil
            completedUndoEntry = nil
            state.scope = "done"
        }
        pruneStaleInputState()
        reloadListEntries()
        updateToastVisibility()
        updateToolbarButtonStates()
        updateToolbarVisibility(animated: true)
    }

    func updateUpdatePill(animated: Bool = true) {
        guard let updater, primary else {
            updatePillButton.isHidden = true
            updatePillButton.alphaValue = 0
            return
        }
        let blockedByOverlay = manageGroups || manageTags || !toastContainer.isHidden || !tagSuggestionsPopup.isHidden
        let shouldShow = updater.hasPromptableUpdate && !blockedByOverlay
        if shouldShow {
            updatePillButton.update(state: updater.state, version: updater.version, progress: updater.progress, model: model)
            layoutUpdatePill()
            if updatePillButton.isHidden {
                updatePillButton.isHidden = false
                if animated && !DotistMotion.shouldReduceMotion && window?.isVisible == true {
                    DotistMotion.animate(duration: 0.16, timing: .easeOut) {
                        self.updatePillButton.animator().alphaValue = 1
                    }
                } else {
                    updatePillButton.alphaValue = 1
                }
            } else {
                updatePillButton.alphaValue = 1
            }
        } else if !updatePillButton.isHidden {
            if animated && !DotistMotion.shouldReduceMotion && window?.isVisible == true {
                DotistMotion.animate(duration: 0.14, timing: .easeOut, changes: {
                    self.updatePillButton.animator().alphaValue = 0
                }, completion: { [weak self] in
                    guard let self, self.updatePillButton.alphaValue < 0.01 else { return }
                    self.updatePillButton.isHidden = true
                })
            } else {
                updatePillButton.alphaValue = 0
                updatePillButton.isHidden = true
            }
        }
    }

    func layoutUpdatePill() {
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0 else { return }
        let size = updatePillButton.intrinsicContentSize
        let x = max(TaskRowMetrics.inset, w - TaskRowMetrics.inset - size.width)
        let y = h - ComposerMetrics.barHeight - size.height - 8
        updatePillButton.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    func updateGuardRowFrames() {
        let clippedRows = rowFrames.compactMap { row -> CGRect? in
            guard !listViewport.isEmpty else { return row.frame }
            let clipped = row.frame.intersection(listViewport)
            return clipped.isNull || clipped.isEmpty ? nil : clipped
        }
        interactionGuardView.rowFrames = clippedRows + Array(toolbarFrames.values)
        interactionGuardView.dragging = drag != nil
    }
}

/// Pass-through container for the top-left view title so dragging over the title still moves the window.
@MainActor
final class HeaderTitleContainerView: FlippedView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
