import AppKit
import DotistCore

@MainActor
extension DotistDelegate {
    func setupShortcutsAndMonitors() {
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
            if mods == .command, event.charactersIgnoringModifiers == "," {
                self.showSettings()
                return nil
            }
            if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "n" {
                self.focusNewTaskComposer()
                return nil
            }
            for action in DotistShortcutAction.allCases where self.model.settings.shortcutScopes[action.scopeKey] == "app" {
                let value = action.binding(in: self.model.settings)
                // Menu key equivalents and this monitor both see the event; let exactly one of them act.
                guard !self.menuHandles(action: action, value: value) else { continue }
                if GlobalShortcuts.matches(value, event: event) {
                    self.performShortcut(action.rawValue)
                    return nil
                }
            }
            return event
        }
        if TaskDragDiagnostics.enabled {
            qaPointerMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { event in
                TaskDragDiagnostics.record("application.mouse", fields: [
                    "type": "\(event.type)",
                    "windowNumber": "\(event.windowNumber)",
                    "point": "\(event.locationInWindow)",
                    "windowID": event.window?.identifier?.rawValue ?? "nil",
                    "active": "\(NSApp.isActive)",
                    "front": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil",
                ])
                return event
            }
            TaskDragDiagnostics.record("application.pointer-monitor-installed")
        }
    }

    func installMenu() {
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
        let newTask = NSMenuItem(title: model.text("新建任务"), action: #selector(newTaskFromMenu), keyEquivalent: "n")
        newTask.target = self
        fileMenu.addItem(newTask)
        fileMenu.addItem(.separator())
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
        configureMenuShortcut(search, action: .search, value: model.settings.searchShortcut)
        search.target = self
        editMenu.addItem(search)
        editItem.submenu = editMenu
        NSApp.mainMenu = menu
    }

    @objc private func openSettingsFromMenu() { shortcutTrace("settings menu action"); showSettings() }
    @objc private func openQuickFromMenu() { showQuick() }
    @objc private func newTaskFromMenu() { focusNewTaskComposer() }
    @objc private func openSearchFromMenu() { shortcutTrace("search menu action"); showSearch() }
    @objc private func undoAgentChangesFromMenu() { model.undoLastAgentAction() }
    @objc private func closeKeyWindowFromMenu() { closeWindow(NSApp.keyWindow ?? NSApp.mainWindow) }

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
    private func menuHandles(action: DotistShortcutAction, value: String) -> Bool {
        guard model.settings.shortcutScopes[action.scopeKey] == "app",
              GlobalShortcuts.menuEquivalent(value) != nil else { return false }
        // The settings item always carries ⌘,; any other app shortcut belongs to the monitor.
        if action == .settings { return value == "Command+Comma" }
        return action == .search
    }

    private func configureMenuShortcut(_ item: NSMenuItem, action: DotistShortcutAction, value: String) {
        if model.settings.shortcutScopes[action.scopeKey] == "app",
           let (equivalent, flags) = GlobalShortcuts.menuEquivalent(value) {
            item.keyEquivalent = equivalent
            item.keyEquivalentModifierMask = flags
        }
    }

    func shortcutValues() -> [UInt32: String] {
        Dictionary(
            uniqueKeysWithValues: DotistShortcutAction.allCases
                .filter { model.settings.shortcutScopes[$0.scopeKey] == "global" }
                .map { ($0.rawValue, $0.binding(in: model.settings)) }
        )
    }

    func performShortcut(_ id: UInt32) {
        guard let action = DotistShortcutAction(rawValue: id) else { return }
        switch action {
        case .toggle: performMenuAction("toggle")
        case .quickAdd: showQuick()
        case .settings: showSettings()
        case .views: showViews()
        case .search: showSearch()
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
            guard let value, let action = DotistShortcutAction(rawValue: id) else { return }
            var patch = DotistSettingsPatch()
            switch action {
            case .toggle: patch.toggleShortcut = value
            case .quickAdd: patch.quickAddShortcut = value
            case .settings: patch.settingsShortcut = value
            case .views: patch.viewsShortcut = value
            case .search: patch.searchShortcut = value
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
        if let action = DotistShortcutAction.allCases.first(where: { $0.scopeKey == key }) {
            if scope == "global" { next[action.rawValue] = action.binding(in: model.settings) }
            else { next.removeValue(forKey: action.rawValue) }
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
}
