import AppKit
import Combine
import DotistCore

@main
struct DotistApplication {
    static func main() {
        if DotistQAConfig.isQAApp {
            let expected = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("data", isDirectory: true).standardizedFileURL.path
            let selected = ProcessInfo.processInfo.environment["DOTIST_DATA_DIR"].map { URL(fileURLWithPath: $0).standardizedFileURL.path }
            let isLink = (try? URL(fileURLWithPath: expected).resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? false
            guard selected == expected, !isLink else {
                fputs("Dotist QA requires its own DOTIST_DATA_DIR.\n", stderr)
                exit(1)
            }
        }
        if CommandLine.arguments.contains("--mcp") { MCPProxy.run() }
        let app = NSApplication.shared
        let delegate = DotistDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
        withExtendedLifetime(delegate) {}
    }
}

@MainActor
final class DotistDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    struct ShortcutSignature: Equatable {
        let language: String
        let scopes: [String: String]
        let values: [String]

        init(_ settings: DotistSettings) {
            language = settings.language
            scopes = settings.shortcutScopes
            values = DotistShortcutAction.allCases.map { $0.binding(in: settings) }
        }
    }

    private struct WindowSettingsSnapshot: Equatable {
        let theme: String
        let alwaysOnTop: Bool
        let showDock: Bool
        let language: String

        init(_ settings: DotistSettings) {
            theme = settings.theme
            alwaysOnTop = settings.alwaysOnTop
            showDock = settings.showDock
            language = settings.language
        }
    }

    private(set) var motion: PanelMotion!
    var bubble: Bool { motion?.bubble ?? false }
    var animationInProgress: Bool { motion?.animationInProgress ?? false }
    var model: AppModel!
    var updater: NativeUpdater!
    var panel: DotistPanel!
    var mainContent: MainPanelView!
    var mainHostView: FloatingPanelHostView!
    var sideTabs: SideTabsController?
    var viewsWindow: NSWindow?
    var viewsContent: ViewsWindowView?
    var viewsShadow: ViewsWindowShadow?
    var settingsWindow: NSWindow?
    var settingsContent: SettingsWindowView?
    var quickWindow: QuickPanel?
    var searchWindow: QuickPanel?
    let mainState = TaskPanelState()
    var groupPanels: [GroupPanelController] = []
    var menuBar: MenuBarController?
    var shortcuts: GlobalShortcuts?
    var shortcutCaptureActive = false
    var localShortcutMonitor: Any?
    var qaPointerMonitor: Any?
    var suspendedShortcuts: [UInt32: String] = [:]
    var settingsObserver: AnyCancellable?
    var notificationObservers: Set<AnyCancellable> = []
    private var appliedWindowSettings: WindowSettingsSnapshot?
    var appliedShortcutSignature: ShortcutSignature?
    var expandedSize = NSSize(width: 364, height: 620)
    var idleTimer: Timer?
    var moveCheck: DispatchWorkItem?
    var menuStates: [(NSMenuItem, Bool)] = []
    var preferredWindowFrame = NSRect.zero
    var displayOffset = NSPoint.zero
    var userMoveInProgress = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        DotistDesign.registerFonts()
        do { model = try AppModel() }
        catch {
            let alert = NSAlert()
            alert.messageText = "Dotist"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        updater = NativeUpdater(model: model)
        mainState.scope = model.settings.defaultFilter
        if model.settings.windowWidth > 0 && model.settings.windowHeight > 0 {
            expandedSize = NSSize(width: Int(model.settings.windowWidth), height: Int(model.settings.windowHeight))
        }
        panel = DotistPanel(
            contentRect: NSRect(origin: .zero, size: expandedSize),
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "Dotist"
        panel.identifier = NSUserInterfaceItemIdentifier("dotist.main")
        panel.minSize = NSSize(width: 320, height: 440)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // .stationary keeps the panel in place when "click wallpaper to reveal desktop" slides ordinary windows aside.
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .fullScreenDisallowsTiling]
        panel.level = model.settings.alwaysOnTop ? .floating : .normal
        panel.isMovableByWindowBackground = false
        panel.delegate = self
        panel.appearance = DotistDesign.appearance(for: model.settings.theme)
        motion = PanelMotion(
            model: model,
            panel: panel,
            size: expandedSize,
            title: { [model] in model!.bubbleTitle },
            rememberFrame: { [weak self] in self?.rememberWindowFrame($0) }
        )

        let mainContent = MainPanelView(
            model: model,
            state: mainState,
            showViews: { [weak self] in self?.showViews() },
            showSearch: { [weak self] in self?.showSearch() },
            showSettings: { [weak self] in self?.showSettings() },
            showGroupPanel: { [weak self] id in self?.showGroupPanel(id) },
            collapse: { [weak self] in self?.toggleBubble() },
            close: nil,
            primary: true,
            isCompactOrAnimating: { [weak self] in self.map { $0.bubble || $0.animationInProgress } ?? false },
            sideTabDropTarget: { [weak self] point in self?.sideTabs?.updateTaskDrop(at: point) },
            endSideTabDrop: { [weak self] in self?.sideTabs?.endTaskDrop() },
            updater: updater
        )
        let hostView = FloatingPanelHostView(
            model: model,
            motion: motion,
            colorState: mainState,
            title: { [model] in model!.bubbleTitle },
            groupName: nil,
            contextMenu: { [weak self] event, view in self?.showBubbleMenu(event, in: view) },
            content: mainContent
        )
        self.mainContent = mainContent
        self.mainHostView = hostView
        motion.preventsAutoCollapse = { [weak mainContent] in
            mainContent?.hasActiveInteractionPreventingAutoCollapse == true
        }
        panel.onEscapeKey = { [weak mainContent] in
            mainContent?.handleEscapeKey() ?? false
        }
        hostView.onOpenReminder = { [weak self] task in
            guard let self else { return }
            self.model.notifications.acknowledgeReminder(taskID: task.id)
            self.revealTask(task)
        }
        motion.onReminderPeekDidTimeout = { [weak self] taskID in
            self?.model.notifications.dismissPeek(taskID: taskID)
        }
        hostView.frame = NSRect(origin: .zero, size: expandedSize)
        hostView.autoresizingMask = [.width, .height]
        panel.contentView = hostView

        wireNotificationCoordination()

        sideTabs = SideTabsController(parent: panel, model: model, state: mainState, motion: motion)
        installMenu()
        appliedWindowSettings = WindowSettingsSnapshot(model.settings)
        menuBar = MenuBarController(model: model, updater: updater) { [weak self] action in self?.performMenuAction(action) }
        setupShortcutsAndMonitors()

        NSApp.setActivationPolicy(model.settings.showDock ? .regular : .accessory)
        settingsObserver = model.$settings.dropFirst().sink { [weak self] settings in
            self?.handleSettingsUpdate(settings)
        }
        restoreInitialWindowPlacement()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationDidBecomeActiveRefreshNotifications),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
        if !CommandLine.arguments.contains("--background") {
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        model.mcp.focus = { [weak self] task in
            guard let self else { return }
            self.performMenuAction("show")
            if let task { self.revealTask(task) }
        }
        if model.settings.mcpEnabled { model.mcp.start() }
        motion.onIdlePollingChange = { [weak self] in self?.syncIdleTimer() }
        syncIdleTimer()
    }

    private func handleSettingsUpdate(_ settings: DotistSettings) {
        updater.apply(settings)
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.shortcutCaptureActive else { return }
            let signature = ShortcutSignature(self.model.settings)
            guard signature != self.appliedShortcutSignature else { return }
            do { try self.shortcuts?.apply(self.shortcutValues()) } catch { self.model.error = error.localizedDescription }
            self.installMenu()
            self.appliedShortcutSignature = signature
        }
        let nextSnapshot = WindowSettingsSnapshot(settings)
        if nextSnapshot != appliedWindowSettings {
            let previous = appliedWindowSettings
            appliedWindowSettings = nextSnapshot
            if previous?.theme != settings.theme {
                let appearance = DotistDesign.appearance(for: settings.theme)
                panel.appearance = appearance
                viewsWindow?.appearance = appearance
                settingsWindow?.appearance = appearance
                quickWindow?.appearance = appearance
                searchWindow?.appearance = appearance
            }
            if previous?.alwaysOnTop != settings.alwaysOnTop {
                let level: NSWindow.Level = settings.alwaysOnTop ? .floating : .normal
                panel.level = level
                viewsWindow?.level = level
            }
            if previous?.theme != settings.theme || previous?.alwaysOnTop != settings.alwaysOnTop {
                viewsShadow?.synchronize()
                groupPanels.forEach { $0.applyAppearance() }
            }
            if previous?.language != settings.language {
                viewsWindow?.title = model.text("任务视图")
                settingsWindow?.title = model.text("Dotist 设置")
            }
            if previous?.showDock != settings.showDock {
                NSApp.setActivationPolicy(settings.showDock || viewsWindow?.isVisible == true ? .regular : .accessory)
            }
        }
        syncIdleTimer()
        let store = model.core
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 4.0) {
            _ = try? store.compactStorage(truncateWAL: false)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if updater?.shouldDelayTermination({ allowed in sender.reply(toApplicationShouldTerminate: allowed) }) == true {
            return .terminateLater
        }
        return .terminateNow
    }

    func applicationDidBecomeActive(_ notification: Notification) { shortcutTrace("application became active") }
    func applicationDidResignActive(_ notification: Notification) { shortcutTrace("application resigned active") }

    func applicationWillTerminate(_ notification: Notification) {
        TaskDragDiagnostics.record("application.terminate")
        TaskDragDiagnostics.flush()
        if let qaPointerMonitor { NSEvent.removeMonitor(qaPointerMonitor) }
        if let localShortcutMonitor { NSEvent.removeMonitor(localShortcutMonitor) }
        sideTabs?.stop()
        motion?.stop()
        groupPanels.forEach { $0.motion?.stop() }
        model?.mcp.stop()
        _ = try? model?.core.compactStorage(truncateWAL: true)
        idleTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Idle Polling

    private var needsIdleTimer: Bool {
        let prefs = model.settings
        let anyExpanded = !bubble || groupPanels.contains { !$0.compact }
        if anyExpanded && !prefs.locked && (prefs.autoCollapse || prefs.idleFade) { return true }
        if motion?.needsIdlePolling == true { return true }
        return groupPanels.contains { $0.motion?.needsIdlePolling == true }
    }

    func syncIdleTimer() {
        if needsIdleTimer {
            guard idleTimer == nil else { return }
            let timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateIdleState() }
            }
            timer.tolerance = 0.15
            idleTimer = timer
        } else {
            idleTimer?.invalidate()
            idleTimer = nil
        }
    }

    private func updateIdleState() {
        motion.updateIdleState()
        groupPanels.forEach { $0.motion?.updateIdleState() }
        syncIdleTimer()
    }

    // MARK: - Menu Actions & Navigation

    func performMenuAction(_ action: String) {
        if action.hasPrefix("filter:") {
            mainState.groupID = nil
            model.scope = String(action.dropFirst("filter:".count))
            model.scopeNavigation += 1
            showMain()
            return
        }
        if action.hasPrefix("group:") {
            let id = String(action.dropFirst("group:".count))
            mainState.groupID = id == "all" ? nil : id
            model.scope = "all"
            model.scopeNavigation += 1
            showMain()
            if id != "all" { DispatchQueue.main.async { self.model.gotoGroup = id } }
            return
        }
        switch action {
        case "toggle", "bubble": toggleBubble()
        case "collapse": if !bubble { toggleBubble() }
        case "show": showMain()
        case "views": showViews()
        case "quick": showQuick()
        case "settings": showSettings()
        case "update": updater.install()
        case "quit": NSApp.terminate(nil)
        default: break
        }
    }

    func showMain() {
        if bubble { toggleBubble() }
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func focusNewTaskComposer() {
        if let activeGroupPanel = groupPanels.first(where: { $0.window === NSApp.keyWindow && !$0.compact }) {
            activeGroupPanel.mainContent?.focusComposerForNewTask()
            return
        }
        showMain()
        DispatchQueue.main.async { [weak self] in
            self?.mainContent?.focusComposerForNewTask()
        }
    }

    @objc private func applicationDidBecomeActiveRefreshNotifications() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let previous = self.model.notifications.authStatus
            self.model.notifications.refreshAuthorizationStatus()
            try? await Task.sleep(for: .milliseconds(60))
            if self.model.notifications.authStatus == .authorized && previous != .authorized {
                self.model.reconcileNotifications()
            }
        }
    }

    func toggleBubble() { motion.toggleBubble() }

    func showBubbleMenu(_ event: NSEvent, in view: NSView) {
        let menu = NSMenu()
        func add(_ title: String, _ action: String, checked: Bool = false) {
            let item = NSMenuItem(title: model.text(title), action: #selector(bubbleMenuAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action
            item.state = checked ? .on : .off
            menu.addItem(item)
        }
        if model.focusedTask != nil {
            add("完成聚焦任务", "completeFocus")
            add("取消当前聚焦", "clearFocus")
            menu.addItem(.separator())
        }
        add("显示窗口", "show")
        add("快速添加", "quick")
        add("任务视图", "views")
        menu.addItem(.separator())
        add(model.settings.alwaysOnTop ? "取消置顶" : "置顶窗口", "top", checked: model.settings.alwaysOnTop)
        add(model.settings.locked ? "取消保持展开" : "保持展开", "locked", checked: model.settings.locked)
        menu.addItem(.separator())
        add("设置…", "settings")
        add("退出 Dotist", "quit")
        motion.showMenu(menu, event: event, in: view)
    }

    @objc private func bubbleMenuAction(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? String else { return }
        if action == "completeFocus" {
            if let focused = model.focusedTask { model.complete(focused) }
            return
        }
        if action == "clearFocus" {
            model.setFocusedTask(nil)
            return
        }
        if action == "top" {
            var patch = DotistSettingsPatch(); patch.alwaysOnTop = !model.settings.alwaysOnTop; model.updateSettings(patch)
            return
        }
        if action == "locked" {
            var patch = DotistSettingsPatch(); patch.locked = !model.settings.locked; model.updateSettings(patch)
            return
        }
        performMenuAction(action)
    }

    func revealGroup(_ group: DotistGroup) {
        performMenuAction("show")
        mainState.groupID = group.id
        model.selectTag(nil)
        model.focusId = nil
        model.scope = "all"
        model.activeGroupNavigation(group.id)
    }

    func revealTask(_ task: DotistTask) {
        performMenuAction("show")
        mainState.groupID = task.category == DotistGroup.inboxID ? nil : task.category
        model.scope = "all"
        model.selectTag(nil)
        mainState.setGroupCollapsed(false, id: task.category)
        for parent in TaskHierarchy(model.tasks).ancestors(of: task.id) {
            mainState.setGroupCollapsed(false, id: parent.category)
        }
        model.gotoGroup = task.category
        model.scopeNavigation += 1
        DispatchQueue.main.async { [weak self] in
            self?.model.focusId = task.id
            self?.model.focusNavigation += 1
        }
    }

    // MARK: - Notification Coordination

    private func wireNotificationCoordination() {
        model.notifications.onAction = { [weak self] event in
            guard let self else { return }
            switch event {
            case .openTask(let id):
                self.model.notifications.acknowledgeReminder(taskID: id)
                if let task = self.model.tasks.first(where: { $0.id == id }) {
                    self.revealTask(task)
                } else {
                    self.performMenuAction("show")
                }
            case .completeTask(let id):
                if let task = self.model.tasks.first(where: { $0.id == id }) {
                    self.model.complete(task)
                }
            case .snoozeTask(let id, let minutes):
                if let task = self.model.tasks.first(where: { $0.id == id }) {
                    self.model.snoozeReminder(task, minutes: minutes)
                }
            case .openToday:
                self.mainState.groupID = nil
                self.model.scope = "today"
                self.model.scopeNavigation += 1
                self.performMenuAction("show")
            }
        }

        model.notifications.isFloatingBubbleVisibleForTask = { [weak self] task in
            guard let self else { return false }
            if let gp = self.groupPanels.first(where: { $0.state.groupID == task.category }),
               let win = gp.window {
                return win.isVisible && win.isOnActiveSpace && gp.compact
            }
            return self.panel.isVisible && self.panel.isOnActiveSpace && self.motion.bubble
        }

        model.notifications.onReminderTriggered = { [weak self] task in
            guard let self else { return }
            if let gp = self.groupPanels.first(where: { $0.state.groupID == task.category }) {
                if gp.compact {
                    let relevant = self.pendingReminderIDs(forGroupID: gp.state.groupID)
                    gp.motion?.presentReminderPeek(taskID: task.id, pendingIDs: relevant, previewTask: task)
                } else {
                    gp.showReminderToast(for: task)
                }
                return
            }
            if self.motion.bubble {
                let relevant = self.pendingReminderIDs(forGroupID: self.mainState.groupID)
                self.motion.presentReminderPeek(taskID: task.id, pendingIDs: relevant, previewTask: task)
            } else {
                self.mainContent.showReminderToast(for: task)
            }
        }

        model.notifications.$pendingReminderTaskIDs.sink { [weak self] _ in
            self?.syncAllPanelReminderStates()
        }.store(in: &notificationObservers)

        model.notifications.$peekingTaskID.sink { [weak self] _ in
            self?.syncAllPanelReminderStates()
        }.store(in: &notificationObservers)

        mainState.$groupID.dropFirst().sink { [weak self] _ in
            self?.syncAllPanelReminderStates()
        }.store(in: &notificationObservers)
    }

    private func pendingReminderIDs(forGroupID groupID: String?) -> [String] {
        let allPending = model.notifications.pendingReminderTaskIDs
        guard let groupID else { return allPending }
        return allPending.filter { id in
            model.tasks.first(where: { $0.id == id })?.category == groupID
        }
    }

    func syncAllPanelReminderStates() {
        let peekingID = model.notifications.peekingTaskID
        let mainPending = pendingReminderIDs(forGroupID: mainState.groupID)
        motion.syncReminderState(
            pendingIDs: mainPending,
            peekingTaskID: peekingID.flatMap { mainPending.contains($0) ? $0 : nil }
        )
        for gp in groupPanels {
            let gpPending = pendingReminderIDs(forGroupID: gp.state.groupID)
            gp.motion?.syncReminderState(
                pendingIDs: gpPending,
                peekingTaskID: peekingID.flatMap { gpPending.contains($0) ? $0 : nil }
            )
        }
    }
}
