import AppKit
import DotistCore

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
extension DotistDelegate {
    func showViews() {
        if viewsWindow == nil {
            let window = ActiveGlassWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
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
            let content = ViewsWindowView(model: model)
            viewsContent = content
            installAppKitContent(content, in: window)
            window.minSize = NSSize(width: 680, height: 480)
            window.center()
            viewsWindow = window
            viewsShadow = ViewsWindowShadow(parent: window)
        }
        NSApp.setActivationPolicy(.regular)
        viewsWindow?.level = panel.level
        if let win = viewsWindow {
            let wasVisible = win.isVisible
            viewsContent?.syncIfNeeded()
            presentWindowWithEntrance(win)
            viewsShadow?.synchronize(fadeIn: !wasVisible)
        }
        viewsWindow?.makeFirstResponder(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func showGroupPanel(_ id: String) {
        guard id != DotistGroup.inboxID,
              model.groups.contains(where: { $0.id == id }) else { return }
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
        guard let gpMotion = controller.motion else { return }
        gpMotion.onIdlePollingChange = { [weak self] in self?.syncIdleTimer() }
        groupPanels.append(controller)
        syncAllPanelReminderStates()
        syncIdleTimer()
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func showSettings() {
        if settingsWindow == nil {
            let window = ActiveGlassWindow(
                contentRect: NSRect(x: 0, y: 0, width: 880, height: 660),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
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
            settingsContent = settingsView
            installAppKitContent(settingsView, in: window)
            window.minSize = NSSize(width: 800, height: 540)
            window.center()
            settingsWindow = window
        }
        if let win = settingsWindow {
            settingsContent?.syncIfNeeded()
            presentWindowWithEntrance(win)
        }
        NSApp.activate(ignoringOtherApps: true)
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

    func closeWindow(_ target: NSWindow?) {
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
}
