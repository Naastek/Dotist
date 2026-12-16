import AppKit
import Combine
import DotistCore

// Opt-in QA diagnostics record event routing without task text or user data.
func shortcutTrace(_ message: String) {
    guard Bundle.main.bundleIdentifier == "dev.codex.dotist-native-qa",
          ProcessInfo.processInfo.environment["DOTIST_SHORTCUT_TRACE"] == "1",
          let directory = ProcessInfo.processInfo.environment["DOTIST_DATA_DIR"] else { return }
    let url = URL(fileURLWithPath: directory).appendingPathComponent("shortcut-trace.log")
    let line = "\(Date().timeIntervalSince1970) \(message) active=\(NSApp.isActive) key=\(NSApp.keyWindow?.title ?? "nil") front=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil")\n"
    if !FileManager.default.fileExists(atPath: url.path) { _ = FileManager.default.createFile(atPath: url.path, contents: nil) }
    guard let handle = try? FileHandle(forWritingTo: url) else { return }
    defer { try? handle.close() }
    _ = try? handle.seekToEnd()
    try? handle.write(contentsOf: Data(line.utf8))
}

@main
struct DotistApplication {
    static func main() {
        if Bundle.main.bundleIdentifier == "dev.codex.dotist-native-qa" {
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

final class DotistPanel: NSPanel {
    var onEscapeKey: (@MainActor () -> Bool)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    // Prevent AppKit's key-view loop from hijacking Tab / Shift+Tab before task rows
    // or inline task editors can handle indent/outdent, and route Escape hierarchically
    // without interfering with active IME composition or inline text editors.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 48 {
            if let textView = firstResponder as? TaskTextView, !textView.hasMarkedText() {
                textView.keyDown(with: event)
                return
            }
            if let rowCell = firstResponder as? TaskRowCellView {
                rowCell.keyDown(with: event)
                return
            }
        }
        if event.type == .keyDown, event.keyCode == 53 {
            if let textView = firstResponder as? NSTextView {
                if textView.hasMarkedText() {
                    super.sendEvent(event)
                    return
                }
                if textView is TaskTextView {
                    super.sendEvent(event)
                    return
                }
            }
            if !(firstResponder is NSTextView), onEscapeKey?() == true {
                return
            }
        }
        super.sendEvent(event)
    }

    // AppKit asks this private appearance query when compositing the glass.
    // Keep it local to task panels. Key status and input ownership remain AppKit's.
    @objc(_hasActiveAppearance)
    func dotistHasActiveGlassAppearance() -> Bool { true }
}

final class ActiveGlassWindow: NSWindow {
    @objc(_hasActiveAppearance)
    func dotistHasActiveGlassAppearance() -> Bool { true }
}

final class QuickPanel: NSPanel {
    override init(contentRect: NSRect, styleMask: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
        hasShadow = true
    }
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { orderOut(sender) }

    @objc(_hasActiveAppearance)
    func dotistHasActiveGlassAppearance() -> Bool { true }
}

@MainActor
final class DotistDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation, ObservableObject {
    private struct ShortcutSignature: Equatable {
        let language: String
        let scopes: [String: String]
        let values: [String]

        init(_ settings: DotistSettings) {
            language = settings.language
            scopes = settings.shortcutScopes
            values = [settings.toggleShortcut, settings.quickAddShortcut, settings.settingsShortcut, settings.viewsShortcut, settings.searchShortcut]
        }
    }
    private(set) var motion: PanelMotion!
    var bubble: Bool { motion?.bubble ?? false }
    var animationInProgress: Bool { motion?.animationInProgress ?? false }
    private var model: AppModel!
    private var updater: NativeUpdater!
    private var panel: DotistPanel!
    private var mainContent: MainPanelView!
    private var mainHostView: FloatingPanelHostView!
    var sideTabs: SideTabsController?
    private var viewsWindow: NSWindow?
    private var viewsShadow: ViewsWindowShadow?
    private var settingsWindow: NSWindow?
    private var quickWindow: QuickPanel?
    private var searchWindow: QuickPanel?
    let mainState = TaskPanelState()
    private var groupPanels: [GroupPanelController] = []
    private var menuBar: MenuBarController?
    private var shortcuts: GlobalShortcuts?
    private var shortcutCaptureActive = false
    private var localShortcutMonitor: Any?
    private var qaPointerMonitor: Any?
    private var suspendedShortcuts: [UInt32: String] = [:]
    private var settingsObserver: AnyCancellable?
    private var notificationObservers: Set<AnyCancellable> = []
    private var appliedLanguage: String?
    private var appliedShortcutSignature: ShortcutSignature?
    private(set) var expandedSize = NSSize(width: 364, height: 620)
    private var idleTimer: Timer?
    private var moveCheck: DispatchWorkItem?
    private var menuStates: [(NSMenuItem, Bool)] = []
    private var preferredWindowFrame = NSRect.zero
    private var displayOffset = NSPoint.zero
    private var userMoveInProgress = false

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
        panel = DotistPanel(contentRect: NSRect(origin: .zero, size: expandedSize), styleMask: [.borderless, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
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
        if model.settings.theme == "light" { panel.appearance = NSAppearance(named: .aqua) }
        if model.settings.theme == "dark" { panel.appearance = NSAppearance(named: .darkAqua) }
        motion = PanelMotion(model: model, panel: panel, size: expandedSize, title: { [model] in model!.bubbleTitle }, rememberFrame: { [weak self] in self?.rememberWindowFrame($0) })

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
        appliedLanguage = model.settings.language
        menuBar = MenuBarController(model: model, updater: updater) { [weak self] action in self?.performMenuAction(action) }
        do {
            let manager = try GlobalShortcuts { [weak self] id in self?.performShortcut(id) }
            shortcuts = manager
            var registered: [UInt32: String] = [:]
            for (id, value) in shortcutValues().sorted(by: { $0.key < $1.key }) {
                var next = registered
                next[id] = value
                do { try manager.apply(next); registered = next }
                catch { model.error = error.localizedDescription }
            }
        } catch { model.error = error.localizedDescription }
        shortcutTrace("configured search=\(model.settings.searchShortcut) scope=\(model.settings.shortcutScopes["search"] ?? "nil")")
        appliedShortcutSignature = ShortcutSignature(model.settings)
        localShortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if !event.modifierFlags.intersection([.command, .control]).isEmpty || event.keyCode == 53 {
                shortcutTrace("keyDown code=\(event.keyCode) flags=\(event.modifierFlags.rawValue)")
            }
            guard let self, !self.shortcutCaptureActive else { return event }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
                self.closeWindow(event.window ?? NSApp.keyWindow)
                return nil
            }
            for (id, key, value) in self.allShortcutValues() where self.model.settings.shortcutScopes[key] == "app" {
                // Menu key equivalents and this monitor both see the event; let exactly one of them act.
                guard !self.menuHandles(key: key, value: value) else { continue }
                if GlobalShortcuts.matches(value, event: event) { self.performShortcut(id); return nil }
            }
            return event
        }
        if TaskDragDiagnostics.enabled {
            qaPointerMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { event in
                TaskDragDiagnostics.record("application.mouse", fields: ["type": "\(event.type)",
                    "windowNumber": "\(event.windowNumber)", "point": "\(event.locationInWindow)",
                    "windowID": event.window?.identifier?.rawValue ?? "nil", "active": "\(NSApp.isActive)",
                    "front": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil"])
                return event
            }
            TaskDragDiagnostics.record("application.pointer-monitor-installed")
        }
        NSApp.setActivationPolicy(model.settings.showDock ? .regular : .accessory)
        settingsObserver = model.$settings.dropFirst().sink { [weak self] settings in
            guard let self else { return }
            self.updater.apply(settings)
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.shortcutCaptureActive else { return }
                let signature = ShortcutSignature(self.model.settings)
                guard signature != self.appliedShortcutSignature else { return }
                do { try self.shortcuts?.apply(self.shortcutValues()) } catch { self.model.error = error.localizedDescription }
                self.installMenu()
                self.appliedShortcutSignature = signature
            }
            let appearance: NSAppearance? = settings.theme == "light" ? NSAppearance(named: .aqua) : settings.theme == "dark" ? NSAppearance(named: .darkAqua) : nil
            self.panel.appearance = appearance
            self.panel.level = settings.alwaysOnTop ? .floating : .normal
            self.viewsWindow?.appearance = appearance
            self.viewsWindow?.level = settings.alwaysOnTop ? .floating : .normal
            self.viewsShadow?.synchronize()
            self.settingsWindow?.appearance = appearance
            self.quickWindow?.appearance = appearance
            self.searchWindow?.appearance = appearance
            self.groupPanels.forEach { $0.applyAppearance() }
            if self.appliedLanguage != settings.language {
                self.appliedLanguage = settings.language
                self.viewsWindow?.title = self.model.text("任务视图")
                self.settingsWindow?.title = self.model.text("Dotist 设置")
            }
            NSApp.setActivationPolicy(settings.showDock || self.viewsWindow?.isVisible == true ? .regular : .accessory)
            self.syncIdleTimer()
        }
        if let x = UserDefaults.standard.object(forKey: "dotist.native.window.x") as? Double,
           let y = UserDefaults.standard.object(forKey: "dotist.native.window.y") as? Double,
           let screen = NSScreen.screens.first(where: { $0.visibleFrame.contains(NSPoint(x: x, y: y)) }) {
            let area = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: min(max(x, area.minX), max(area.minX, area.maxX - expandedSize.width)), y: min(max(y, area.minY), max(area.minY, area.maxY - expandedSize.height))))
        } else if let area = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: max(area.minX, area.maxX - expandedSize.width - 16), y: max(area.minY, area.maxY - expandedSize.height - 16)))
        } else { panel.center() }
        preferredWindowFrame = panel.frame
        if let x = UserDefaults.standard.object(forKey: "dotist.native.window.x") as? Double,
           let y = UserDefaults.standard.object(forKey: "dotist.native.window.y") as? Double {
            preferredWindowFrame.origin = NSPoint(x: x, y: y)
            displayOffset = NSPoint(x: panel.frame.minX - x, y: panel.frame.minY - y)
            screensChanged()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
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

    func windowDidResize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === panel,
              !bubble, !animationInProgress, panel.frame.width >= 320, panel.frame.height >= 440 else { return }
        expandedSize = panel.frame.size
        motion.expandedSize = expandedSize
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if updater?.shouldDelayTermination({ allowed in sender.reply(toApplicationShouldTerminate: allowed) }) == true { return .terminateLater }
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
        groupPanels.forEach { $0.motion.stop() }
        model?.mcp.stop()
        idleTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === panel, !bubble, !animationInProgress else { return }
        var patch = DotistSettingsPatch()
        patch.windowWidth = UInt32(max(320, panel.frame.width.rounded()))
        patch.windowHeight = UInt32(max(440, panel.frame.height.rounded()))
        model.updateSettings(patch)
        preferredWindowFrame = panel.frame
        displayOffset = .zero
        UserDefaults.standard.set(panel.frame.minX, forKey: "dotist.native.window.x")
        UserDefaults.standard.set(panel.frame.minY, forKey: "dotist.native.window.y")
    }

    func windowDidResignKey(_ notification: Notification) {
        if let window = notification.object as? NSWindow, window === quickWindow || window === searchWindow {
            shortcutTrace("resign quick/search")
            window.orderOut(nil)
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? NSWindow, window === viewsWindow {
            viewsShadow?.detach()
            NSApp.setActivationPolicy(model.settings.showDock ? .regular : .accessory)
        }
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        if window === viewsWindow { viewsShadow?.didFailToEnterFullScreen() }
    }

    func windowDidMove(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === panel, !animationInProgress, motion?.preparingExpansion != true else { return }
        // Only a user's drag changes the preferred placement. Display rearrangement is temporary.
        guard NSEvent.pressedMouseButtons & 1 != 0 || userMoveInProgress else { return }
        userMoveInProgress = true
        // Follow the pointer's display so adjoining monitors remain reachable.
        let pointer = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? window.screen {
            let area = screen.visibleFrame
            let frame = window.frame
            // Resting floating rail sits to the left of the card with a clean breathing gap.
            let tabInset = motion.bubble ? 0 : SideTabGeometry.selectedWidth + SideTabGeometry.panelGap
            let rightLimit = max(area.minX, area.maxX - frame.width)
            let leftLimit = min(rightLimit, area.minX + tabInset)
            let origin = NSPoint(
                x: min(max(frame.minX, leftLimit), rightLimit),
                y: min(max(frame.minY, area.minY), max(area.minY, area.maxY - frame.height))
            )
            if origin != frame.origin { window.setFrameOrigin(origin) }
        }
        moveCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.finishMove() }
        moveCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func finishMove() {
        guard !animationInProgress else { return }
        if NSEvent.pressedMouseButtons & 1 != 0 {
            let work = DispatchWorkItem { [weak self] in self?.finishMove() }
            moveCheck = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
            return
        }
        userMoveInProgress = false
        if motion.finishBubbleMove() != nil { return }
        rememberWindowFrame(panel.frame)
    }

    private func rememberWindowFrame(_ frame: NSRect) {
        displayOffset = .zero
        UserDefaults.standard.set(frame.minX, forKey: "dotist.native.window.x")
        UserDefaults.standard.set(frame.minY, forKey: "dotist.native.window.y")
        preferredWindowFrame = frame
    }

    static func screenPlacement(for frame: NSRect, screens: [NSRect], main: NSRect) -> NSRect {
        if screens.contains(where: {
            let overlap = $0.intersection(frame)
            return overlap.width >= 80 && overlap.height >= 80
        }) { return frame }
        return NSRect(x: min(max(frame.minX, main.minX), max(main.minX, main.maxX - frame.width)),
                      y: min(max(frame.minY, main.minY), max(main.minY, main.maxY - frame.height)),
                      width: frame.width, height: frame.height)
    }

    @objc private func screensChanged() {
        motion?.cancelExpansionOnPress()
        guard !userMoveInProgress, !animationInProgress, let main = NSScreen.main?.visibleFrame else { return }
        moveCheck?.cancel()
        let target = Self.screenPlacement(for: preferredWindowFrame, screens: NSScreen.screens.map(\.visibleFrame), main: main)
        let offset = NSPoint(x: target.minX - preferredWindowFrame.minX, y: target.minY - preferredWindowFrame.minY)
        panel.setFrameOrigin(NSPoint(x: panel.frame.minX + offset.x - displayOffset.x, y: panel.frame.minY + offset.y - displayOffset.y))
        displayOffset = offset
    }

    private var needsIdleTimer: Bool {
        let prefs = model.settings
        let anyExpanded = !bubble || groupPanels.contains { !$0.compact }
        if anyExpanded && !prefs.locked && (prefs.autoCollapse || prefs.idleFade) { return true }
        if motion?.needsIdlePolling == true { return true }
        return groupPanels.contains { $0.motion.needsIdlePolling }
    }

    private func syncIdleTimer() {
        if needsIdleTimer {
            guard idleTimer == nil else { return }
            idleTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateIdleState() }
            }
        } else {
            idleTimer?.invalidate()
            idleTimer = nil
        }
    }

    private func updateIdleState() {
        motion.updateIdleState()
        groupPanels.forEach { $0.motion.updateIdleState() }
        syncIdleTimer()
    }

    private func installMenu() {
        let menu = NSMenu()
        let application = NSMenuItem()
        menu.addItem(application)
        let appMenu = NSMenu()
        // ⌘, is the conventional settings shortcut and stays available even when
        // the configurable shortcut is cleared or switched to another combination.
        let settings = NSMenuItem(title: model.text("设置…"), action: #selector(openSettingsFromMenu), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        let quick = NSMenuItem(title: model.text("快速添加"), action: #selector(openQuickFromMenu), keyEquivalent: "")
        quick.target = self
        appMenu.addItem(quick)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: model.text("退出 Dotist"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        application.submenu = appMenu
        let fileItem = NSMenuItem()
        menu.addItem(fileItem)
        let fileMenu = NSMenu(title: model.text("文件"))
        let closeWindow = NSMenuItem(title: model.text("关闭窗口"), action: #selector(closeKeyWindowFromMenu), keyEquivalent: "w")
        closeWindow.target = self
        fileMenu.addItem(closeWindow)
        fileItem.submenu = fileMenu
        let editItem = NSMenuItem()
        menu.addItem(editItem)
        let editMenu = NSMenu(title: model.text("编辑"))
        editMenu.addItem(withTitle: model.text("撤销"), action: Selector(("undo:")), keyEquivalent: "z")
        let undoAgent = NSMenuItem(title: model.text("撤销 AI 改动"), action: #selector(undoAgentChangesFromMenu), keyEquivalent: "")
        undoAgent.target = self
        editMenu.addItem(undoAgent)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: model.text("剪切"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: model.text("复制"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: model.text("粘贴"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: model.text("全选"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        let search = NSMenuItem(title: model.text("搜索"), action: #selector(openSearchFromMenu), keyEquivalent: "")
        configureMenuShortcut(search, key: "search", value: model.settings.searchShortcut)
        search.target = self
        editMenu.addItem(search)
        editItem.submenu = editMenu
        NSApp.mainMenu = menu
    }
    @objc private func openSettingsFromMenu() { shortcutTrace("settings menu action"); showSettings() }
    @objc private func openQuickFromMenu() { showQuick() }
    @objc private func openSearchFromMenu() { shortcutTrace("search menu action"); showSearch() }
    @objc private func undoAgentChangesFromMenu() { model.undoLastAgentAction() }
    @objc private func closeKeyWindowFromMenu() { closeWindow(NSApp.keyWindow ?? NSApp.mainWindow) }

    private func closeWindow(_ target: NSWindow?) {
        guard let window = target else { return }
        if window === viewsWindow || window === settingsWindow {
            window.performClose(nil)
            return
        }
        if window === quickWindow || window === searchWindow {
            window.orderOut(nil)
            return
        }
        if let gp = groupPanels.first(where: { $0.window === window }) {
            gp.closePanel()
            return
        }
        if window === panel {
            if model.settings.showMenubar || model.settings.showDock {
                panel.orderOut(nil)
            } else if !bubble {
                toggleBubble()
            }
            return
        }
        if window.styleMask.contains(.closable) {
            window.performClose(nil)
        } else {
            window.orderOut(nil)
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(undoAgentChangesFromMenu) {
            return model?.canUndoAgentAction ?? false
        }
        if menuItem.action == #selector(closeKeyWindowFromMenu) {
            return NSApp.keyWindow != nil || NSApp.mainWindow != nil
        }
        return true
    }

    /// Whether an app-scoped shortcut is already carried by a menu key equivalent.
    private func menuHandles(key: String, value: String) -> Bool {
        guard model.settings.shortcutScopes[key] == "app", GlobalShortcuts.menuEquivalent(value) != nil else { return false }
        // The settings item always carries ⌘,; any other app shortcut belongs to the monitor.
        if key == "settings" { return value == "Command+Comma" }
        return key == "search"
    }
    private func configureMenuShortcut(_ item: NSMenuItem, key: String, value: String) {
        if model.settings.shortcutScopes[key] == "app", let (equivalent, flags) = GlobalShortcuts.menuEquivalent(value) {
            item.keyEquivalent = equivalent
            item.keyEquivalentModifierMask = flags
        }
    }
    private func allShortcutValues() -> [(UInt32, String, String)] {
        let s = model.settings
        return [(1, "toggle", s.toggleShortcut), (2, "quickAdd", s.quickAddShortcut), (3, "settings", s.settingsShortcut), (4, "views", s.viewsShortcut), (5, "search", s.searchShortcut)]
    }
    private func shortcutValues() -> [UInt32: String] {
        Dictionary(uniqueKeysWithValues: allShortcutValues().filter { model.settings.shortcutScopes[$0.1] == "global" }.map { ($0.0, $0.2) })
    }
    private func performShortcut(_ id: UInt32) {
        switch id {
        case 1: performMenuAction("toggle")
        case 2: showQuick()
        case 3: showSettings()
        case 4: showViews()
        case 5: showSearch()
        default: break
        }
    }
    func beginShortcutCapture() {
        shortcutTrace("begin recording")
        shortcutCaptureActive = true
        suspendedShortcuts = shortcuts?.values ?? [:]
        shortcuts?.suspend()
        menuStates = NSApp.mainMenu?.items.flatMap { $0.submenu?.items ?? [] }.map { ($0, $0.isEnabled) } ?? []
        for (item, _) in menuStates { item.isEnabled = false }
    }
    func endShortcutCapture(id: UInt32, value: String?) {
        shortcutTrace("end recording id=\(id) cancelled=\(value == nil)")
        for (item, enabled) in menuStates { item.isEnabled = enabled }
        menuStates.removeAll()
        shortcutCaptureActive = false
        guard let shortcuts else { return }
        let previous = suspendedShortcuts
        var next = previous
        do {
            if let value {
                try GlobalShortcuts.validate(value, id: id)
                if previous[id] != nil { next[id] = value }
            }
            try shortcuts.apply(next)
            guard let value else { return }
            var patch = DotistSettingsPatch()
            switch id {
            case 1: patch.toggleShortcut = value
            case 2: patch.quickAddShortcut = value
            case 3: patch.settingsShortcut = value
            case 4: patch.viewsShortcut = value
            case 5: patch.searchShortcut = value
            default: return
            }
            model.updateSettings(patch) { [weak self] success in
                guard !success else { return }
                do { try shortcuts.apply(previous) } catch { self?.model.error = error.localizedDescription }
            }
        } catch {
            model.error = error.localizedDescription
            do { try shortcuts.apply(previous) } catch { model.error = error.localizedDescription }
        }
    }
    func changeShortcutScope(key: String, scope: String) {
        guard let shortcuts else { return }
        let previous = shortcuts.values
        var scopes = model.settings.shortcutScopes
        scopes[key] = scope
        var next = shortcutValues()
        if let (id, _, value) = allShortcutValues().first(where: { $0.1 == key }) {
            if scope == "global" { next[id] = value } else { next.removeValue(forKey: id) }
        }
        do {
            try shortcuts.apply(next)
            var patch = DotistSettingsPatch()
            patch.shortcutScopes = scopes
            model.updateSettings(patch) { [weak self] success in
                guard !success else { return }
                do { try shortcuts.apply(previous) } catch { self?.model.error = error.localizedDescription }
            }
        } catch { model.error = error.localizedDescription }
    }

    private func performMenuAction(_ action: String) {
        if action.hasPrefix("filter:") {
            mainState.groupID = nil
            model.scope = String(action.dropFirst("filter:".count)); model.scopeNavigation += 1; showMain(); return
        }
        if action.hasPrefix("group:") {
            let id = String(action.dropFirst("group:".count))
            mainState.groupID = id == "all" ? nil : id
            model.scope = "all"; model.scopeNavigation += 1; showMain()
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
    private func showMain() {
        if bubble { toggleBubble() }
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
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

    func showViews() {
        if viewsWindow == nil {
            let window = ActiveGlassWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = model.text("任务视图")
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.fullScreenDisallowsTiling]
            window.appearance = panel.appearance
            window.delegate = self
            installAppKitContent(ViewsWindowView(model: model), in: window)
            window.minSize = NSSize(width: 680, height: 480)
            window.center()
            viewsWindow = window
            viewsShadow = ViewsWindowShadow(parent: window)
        }
        NSApp.setActivationPolicy(.regular)
        viewsWindow?.level = panel.level
        if let win = viewsWindow {
            let wasVisible = win.isVisible
            (win.contentView?.subviews.last as? ViewsWindowView)?.syncIfNeeded()
            presentWindowWithEntrance(win)
            viewsShadow?.synchronize(fadeIn: !wasVisible)
        }
        viewsWindow?.makeFirstResponder(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func showGroupPanel(_ id: String) {
        guard model.groups.contains(where: { $0.id == id }) else { return }
        if let existing = groupPanels.first(where: { $0.state.groupID == id }) {
            if existing.compact { existing.toggleCompact() }
            existing.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let controller = GroupPanelController(
            model: model,
            groupID: id,
            near: groupPanels.last?.window?.frame ?? panel.frame,
            showViews: { [weak self] in self?.showViews() },
            showSearch: { [weak self] in self?.showSearch() },
            showSettings: { [weak self] in self?.showSettings() },
            showGroupPanel: { [weak self] in self?.showGroupPanel($0) },
            didClose: { [weak self] closed in
                self?.groupPanels.removeAll { $0 === closed }
                self?.syncIdleTimer()
            }
        )
        controller.motion.onIdlePollingChange = { [weak self] in self?.syncIdleTimer() }
        groupPanels.append(controller)
        syncAllPanelReminderStates()
        syncIdleTimer()
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func showSettings() {
        if settingsWindow == nil {
            let window = ActiveGlassWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 660), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = model.text("Dotist 设置")
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.level = .floating
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.fullScreenDisallowsTiling]
            window.appearance = panel.appearance
            let settingsView = SettingsWindowView(
                model: model,
                updater: updater,
                beginShortcutCapture: { [weak self] in self?.beginShortcutCapture() },
                endShortcutCapture: { [weak self] id, value in self?.endShortcutCapture(id: id, value: value) },
                changeShortcutScope: { [weak self] key, scope in self?.changeShortcutScope(key: key, scope: scope) },
                resetWindowSize: { [weak self] in self?.resetWindowSize() }
            )
            installAppKitContent(settingsView, in: window)
            window.minSize = NSSize(width: 800, height: 540)
            window.center()
            settingsWindow = window
        }
        if let win = settingsWindow {
            (win.contentView?.subviews.last as? SettingsWindowView)?.syncIfNeeded()
            presentWindowWithEntrance(win)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    private func presentWindowWithEntrance(_ window: NSWindow) {
        let wasVisible = window.isVisible
        guard !wasVisible, !DotistMotion.shouldReduceMotion else {
            window.alphaValue = 1
            window.makeKeyAndOrderFront(nil)
            return
        }
        window.alphaValue = 0
        if let content = window.contentView {
            content.wantsLayer = true
            let b = content.bounds
            let scale: CGFloat = 0.975
            var start = CATransform3DIdentity
            start = CATransform3DTranslate(start, b.midX, b.midY, 0)
            start = CATransform3DScale(start, scale, scale, 1)
            start = CATransform3DTranslate(start, -b.midX, -b.midY, 0)
            DotistMotion.disableActions {
                content.layer?.transform = start
            }
        }
        window.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().alphaValue = 1
            if let layer = window.contentView?.layer {
                let anim = CABasicAnimation(keyPath: "transform")
                anim.fromValue = layer.transform
                anim.toValue = CATransform3DIdentity
                anim.duration = 0.18
                anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
                layer.transform = CATransform3DIdentity
                layer.add(anim, forKey: "windowEntranceScale")
            }
        }
    }

    private func installAppKitContent(_ content: NSView, in window: NSWindow) {
        let bounds = window.contentView?.bounds ?? NSRect(origin: .zero, size: window.frame.size)
        let container = NSView(frame: bounds)
        container.autoresizingMask = [.width, .height]

        let shadowTracker = ShadowInvalidationView(frame: bounds)
        shadowTracker.autoresizingMask = [.width, .height]
        container.addSubview(shadowTracker)

        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        container.addSubview(content)

        window.contentView = container
        window.invalidateShadow()
    }

    func resetWindowSize() {
        var patch = DotistSettingsPatch()
        patch.windowWidth = 0; patch.windowHeight = 0
        model.updateSettings(patch) { [weak self] success in
            guard success, let self else { return }
            self.expandedSize = NSSize(width: 364, height: 620)
            self.motion.expandedSize = self.expandedSize
            guard !self.bubble else { return }
            let old = self.panel.frame
            self.panel.setFrame(NSRect(x: old.maxX - 364, y: old.maxY - 620, width: 364, height: 620), display: true, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        }
    }

    func showQuick() {
        if quickWindow == nil {
            let window = QuickPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 112), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.level = .floating
            window.isMovableByWindowBackground = true
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .fullScreenDisallowsTiling]
            window.appearance = panel.appearance
            window.delegate = self
            quickWindow = window
        }
        if let window = quickWindow {
            model.error = nil
            let quickView = QuickAddView(model: model) { [weak window] in window?.orderOut(nil) }
            quickView.frame = NSRect(origin: .zero, size: window.frame.size)
            quickView.autoresizingMask = [.width, .height]
            window.contentView = quickView
            window.invalidateShadow()
        }
        if let area = (panel.screen ?? NSScreen.main)?.visibleFrame {
            quickWindow?.setFrameOrigin(NSPoint(x: area.midX - 280, y: area.maxY - area.height * 0.2 - 112))
        }
        quickWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func showSearch() {
        shortcutTrace("showSearch visible=\(searchWindow?.isVisible == true)")
        if CommandPaletteVisibility.action(isVisible: searchWindow?.isVisible == true) == .hide {
            searchWindow?.orderOut(nil)
            return
        }
        if searchWindow == nil {
            let window = QuickPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 440), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.level = .floating
            window.isReleasedWhenClosed = false
            window.isMovableByWindowBackground = true
            window.collectionBehavior = [.fullScreenDisallowsTiling]
            window.delegate = self
            window.appearance = panel.appearance
            window.center()
            searchWindow = window
        }
        guard let window = searchWindow else { return }
        window.title = model.text("搜索")
        let palette = CommandPaletteView(
            model: model,
            close: { [weak window] in window?.orderOut(nil) },
            reveal: { [weak self] task in self?.revealTask(task) },
            revealGroup: { [weak self] group in self?.revealGroup(group) },
            showViews: { [weak self] in self?.showViews() },
            resize: { [weak window] height in
                guard let window else { return }
                var frame = window.frame
                guard abs(frame.height - height) > 0.5 else { return }
                let top = frame.maxY
                shortcutTrace("resize search to \(height)")
                frame.size.height = height
                frame.origin.y = top - height
                window.setFrame(frame, display: true)
            }
        )
        installAppKitContent(palette, in: window)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        shortcutTrace("search shown visible=\(window.isVisible)")
    }

    private func revealGroup(_ group: DotistGroup) {
        performMenuAction("show")
        mainState.groupID = group.id
        model.selectTag(nil)
        model.focusId = nil
        model.scope = "all"
        model.activeGroupNavigation(group.id)
    }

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
                return win.isVisible && win.isOnActiveSpace && gp.motion.bubble
            }
            return self.panel.isVisible && self.panel.isOnActiveSpace && self.motion.bubble
        }

        model.notifications.onReminderTriggered = { [weak self] task in
            guard let self else { return }
            if let gp = self.groupPanels.first(where: { $0.state.groupID == task.category }) {
                if gp.motion.bubble {
                    let relevant = self.pendingReminderIDs(forGroupID: gp.state.groupID)
                    gp.motion.presentReminderPeek(taskID: task.id, pendingIDs: relevant, previewTask: task)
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

    private func syncAllPanelReminderStates() {
        let peekingID = model.notifications.peekingTaskID
        let mainPending = pendingReminderIDs(forGroupID: mainState.groupID)
        motion.syncReminderState(
            pendingIDs: mainPending,
            peekingTaskID: peekingID.flatMap { mainPending.contains($0) ? $0 : nil }
        )
        for gp in groupPanels {
            let gpPending = pendingReminderIDs(forGroupID: gp.state.groupID)
            gp.motion.syncReminderState(
                pendingIDs: gpPending,
                peekingTaskID: peekingID.flatMap { gpPending.contains($0) ? $0 : nil }
            )
        }
    }

    private func revealTask(_ task: DotistTask) {
        performMenuAction("show")
        mainState.groupID = task.category == DotistGroup.inboxID ? nil : task.category
        model.scope = "all"
        model.selectTag(nil)
        mainState.setGroupCollapsed(false, id: task.category)
        for parent in TaskHierarchy(model.tasks).ancestors(of: task.id) {
            mainState.setGroupCollapsed(false, id: parent.category)
            mainState.expanded.insert(parent.id)
            if parent.completed { mainState.folded.insert(task.category) }
        }
        if task.completed { mainState.folded.insert(task.category) }
        model.gotoGroup = task.category
        model.scopeNavigation += 1
        DispatchQueue.main.async { [weak self] in
            self?.model.focusId = task.id
            self?.model.focusNavigation += 1
        }
    }
}

final class BubblePointerView: NSView {
    var action: () -> Void = {}
    var drag: () -> Void = {}
    var hover: (Bool) -> Void = { _ in }
    var contextMenu: (NSEvent, NSView) -> Void = { _, _ in }
    var dragEnd: () -> Void = {}
    var preparePress: () -> Void = {}
    var cancelPress: () -> Void = {}
    var pressChanged: (Bool) -> Void = { _ in }
    private var down: (mouse: NSPoint, origin: NSPoint)?
    private var dragged = false
    private var hoverTrackingArea: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        // This AppKit overlay owns pointer input, including while another app is active.
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        hoverTrackingArea = area
        addTrackingArea(area)
    }
    override func mouseEntered(with event: NSEvent) { hover(true) }
    override func mouseExited(with event: NSEvent) { hover(false) }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
        guard let window else { return }
        down = (window.convertPoint(toScreen: event.locationInWindow), window.frame.origin)
        dragged = false
        preparePress()
        pressChanged(true)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let down, let window else { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        let dx = point.x - down.mouse.x, dy = point.y - down.mouse.y
        guard dragged || hypot(dx, dy) > 4 else { return }
        if !dragged { dragged = true; cancelPress(); drag() }
        // Keep the bubble out of the system drag session that offers edge tiling.
        window.setFrameOrigin(NSPoint(x: down.origin.x + dx, y: down.origin.y + dy))
    }
    override func mouseUp(with event: NSEvent) {
        guard down != nil else { return }
        down = nil
        pressChanged(false)
        defer { dragged = false }
        if dragged { dragEnd(); return }
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
        else { cancelPress() }
    }
    override func rightMouseDown(with event: NSEvent) {
        pressChanged(false)
        cancelPress()
        down = nil
        dragged = false
        contextMenu(event, self)
    }
}
