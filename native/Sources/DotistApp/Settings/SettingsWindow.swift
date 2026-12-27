import AppKit
import Combine
import DotistCore
import QuartzCore

/// Pure AppKit Settings Window content view with 214pt sidebar, Liquid Glass search pill,
/// live search & scroll-to-anchor emphasis, all 10 settings modules, and sheet presentation for Group/Tag managers.
@MainActor
final class SettingsWindowView: FlippedView {
    let model: AppModel
    let updater: NativeUpdater
    let beginShortcutCapture: () -> Void
    let endShortcutCapture: (UInt32, String?) -> Void
    let changeShortcutScope: (String, String) -> Void
    let resetWindowSize: () -> Void

    let toolbar = ToolbarConfig.shared
    let searchFeedback = SettingsSearchFeedback()
    private(set) var activeModule: SettingsModule
    private var query = ""
    var anchorViews: [String: NSView] = [:]
    private var lastDetailWidth: CGFloat = 0

    // Root chrome
    private let dragHandle = WindowDragHandleView()
    private let errorBanner = NSTextField(wrappingLabelWithString: "")
    private let sidebarBackdrop = NSVisualEffectView()
    private let sidebarView = FlippedView()
    private let sidebarDivider = CALayer()
    private let detailScrollView = NSScrollView()
    private let detailDocument = FlippedView()
    private let detailBackgroundLayer = CALayer()
    private let lifetimeView: SettingsWindowLifetimeView

    // Sidebar controls
    private let searchGlass = TransientGlassView()
    private let searchGlassContent = FlippedView()
    private let searchRow: SearchRowView
    private let clearSearchButton = DotistPlainButton()
    private let sidebarScrollView = NSScrollView()
    private let sidebarListDoc = FlippedView()

    // Retain active manager sheet
    private var managerSheetWindow: NSWindow?
    private var cancellables: Set<AnyCancellable> = []
    private var workspaceObserver: NSObjectProtocol?
    var mcpSelectedClient = "popagent"
    var shortcutRecordingActive = false
    var pendingSyncAfterRecording = false
    var isDraggingSlider = false
    var pendingSyncAfterSliderDrag = false
    private var needsSyncWhenVisible = false
    private var pendingSyncScheduled = false
    private var switchInteractionUntil: CFTimeInterval = 0
    private var pendingSwitchSyncWorkItem: DispatchWorkItem?
    var lastMenubarTrayMode: String?

    init(
        model: AppModel,
        updater: NativeUpdater,
        beginShortcutCapture: @escaping () -> Void,
        endShortcutCapture: @escaping (UInt32, String?) -> Void,
        changeShortcutScope: @escaping (String, String) -> Void = { _, _ in },
        resetWindowSize: @escaping () -> Void,
        initialModule: SettingsModule = .appearance
    ) {
        self.model = model
        self.updater = updater
        self.beginShortcutCapture = beginShortcutCapture
        self.endShortcutCapture = endShortcutCapture
        self.changeShortcutScope = changeShortcutScope
        self.resetWindowSize = resetWindowSize
        self.activeModule = initialModule
        self.lastMenubarTrayMode = model.settings.trayMode
        self.searchRow = SearchRowView(
            placeholder: model.text("搜索"),
            language: model.language,
            size: 13,
            iconSize: 12,
            identifier: "settings-search"
        )
        self.lifetimeView = SettingsWindowLifetimeView(close: {})
        super.init(frame: NSRect(x: 0, y: 0, width: 880, height: 660))

        wantsLayer = true
        setAccessibilityElement(false)
        lifetimeView.close = { [weak self] in self?.searchFeedback.cancel() }
        addSubview(lifetimeView)
        addSubview(dragHandle)

        // Error banner
        errorBanner.font = DotistDesign.font(12, language: model.language)
        errorBanner.textColor = DotistDesign.danger
        errorBanner.isHidden = true
        addSubview(errorBanner)

        // Sidebar
        sidebarBackdrop.material = .sidebar
        sidebarBackdrop.blendingMode = .withinWindow
        sidebarBackdrop.state = .followsWindowActiveState
        addSubview(sidebarBackdrop)
        addSubview(sidebarView)

        searchGlass.cornerRadius = 17
        searchGlass.interactive = true
        searchGlass.showsSpecularRim = false
        searchGlass.clearStyle = false
        searchGlass.embeddedContentView = searchGlassContent
        sidebarView.addSubview(searchGlass)

        searchRow.setAccessibilityLabel(model.text("搜索设置"))
        searchRow.toolTip = model.text("搜索设置")
        searchRow.onTextChange = { [weak self] text in
            guard let self else { return }
            self.query = text
            self.searchFeedback.cancel()
            self.clearSearchButton.isHidden = text.isEmpty
            self.rebuildSidebarList()
        }
        searchGlassContent.addSubview(searchRow)

        clearSearchButton.onAction = { [weak self] in
            guard let self else { return }
            self.query = ""
            self.searchRow.text = ""
            self.searchFeedback.cancel()
            self.clearSearchButton.isHidden = true
            self.rebuildSidebarList()
        }
        clearSearchButton.setAccessibilityLabel(model.text("清除"))
        let clearSym = OpticalSymbolView()
        clearSym.configure(name: "xmark", size: 10, weight: .regular, color: DotistDesign.muted)
        clearSym.frame = CGRect(x: 4, y: 5, width: 10, height: 12)
        clearSearchButton.addSubview(clearSym)
        clearSearchButton.isHidden = true
        searchGlassContent.addSubview(clearSearchButton)

        sidebarScrollView.documentView = sidebarListDoc
        sidebarScrollView.drawsBackground = false
        sidebarScrollView.hasVerticalScroller = true
        sidebarScrollView.hasHorizontalScroller = false
        sidebarScrollView.autohidesScrollers = true
        sidebarScrollView.borderType = .noBorder
        sidebarView.addSubview(sidebarScrollView)

        layer?.addSublayer(sidebarDivider)

        // Detail pane
        detailScrollView.wantsLayer = true
        detailScrollView.layer?.insertSublayer(detailBackgroundLayer, at: 0)
        detailScrollView.documentView = detailDocument
        detailScrollView.drawsBackground = false
        detailScrollView.hasVerticalScroller = true
        detailScrollView.hasHorizontalScroller = false
        detailScrollView.autohidesScrollers = true
        detailScrollView.borderType = .noBorder
        addSubview(detailScrollView)

        // Observers (selective to avoid rebuilding on unrelated task/busy/undo updates)
        model.$settings
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleSyncAll() }
            .store(in: &cancellables)

        model.$launchAtLogin
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                if self.activeModule == .general { self.scheduleSyncAll() }
            }
            .store(in: &cancellables)

        model.notifications.$authStatus
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                if self.activeModule == .notifications { self.rebuildDetail(preserveScroll: true) }
            }
            .store(in: &cancellables)

        model.$groups
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                if !self.query.isEmpty || self.activeModule == .appearance || self.activeModule == .menubar { self.scheduleSyncAll() }
            }
            .store(in: &cancellables)

        model.$error
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.needsLayout = true
            }
            .store(in: &cancellables)

        updater.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                if self?.activeModule == .about { self?.rebuildDetail(preserveScroll: true) }
            }
            .store(in: &cancellables)

        toolbar.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                if self?.activeModule == .toolbar { self?.rebuildDetail(preserveScroll: true) }
            }
            .store(in: &cancellables)

        DotistTypography.shared.$preferences
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncAll() }
            .store(in: &cancellables)

        FontDownloadManager.shared.$revision
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                if self?.activeModule == .appearance { self?.rebuildDetail(preserveScroll: true) }
            }
            .store(in: &cancellables)

        FontDownloadManager.shared.$activeProgress
            .map { Set($0.keys) }
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                if self?.activeModule == .appearance { self?.rebuildDetail(preserveScroll: true) }
            }
            .store(in: &cancellables)

        FontDownloadManager.shared.$lastError
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] error in
                guard let self else { return }
                if let error, !error.isEmpty {
                    self.model.error = error
                }
                if self.activeModule == .appearance { self.rebuildDetail(preserveScroll: true) }
            }
            .store(in: &cancellables)

        searchFeedback.$emphasized
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.rebuildDetail(preserveScroll: true) }
            .store(in: &cancellables)

        searchFeedback.$request
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.locatePendingSearchTarget() }
            .store(in: &cancellables)

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.searchFeedback.motion = SettingsMotion(reduceMotion: DotistMotion.shouldReduceMotion)
            }
        }
        searchFeedback.motion = SettingsMotion(reduceMotion: DotistMotion.shouldReduceMotion)

        syncAll()
    }

    required init?(coder: NSCoder) { nil }

    isolated deinit {
        if let workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver) }
    }

    func selectModule(_ module: SettingsModule) {
        searchFeedback.cancel()
        activeModule = module
        lastMenubarTrayMode = model.settings.trayMode
        if module == .notifications {
            model.notifications.refreshAuthorizationStatus()
        }
        rebuildSidebarList()
        rebuildDetail(preserveScroll: false)
    }

    func setSearchQuery(_ value: String) {
        query = value
        searchRow.text = value
        searchFeedback.cancel()
        clearSearchButton.isHidden = value.isEmpty
        rebuildSidebarList()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { searchFeedback.cancel() }
        else {
            if activeModule == .notifications { model.notifications.refreshAuthorizationStatus() }
            syncAll()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    override func layout() {
        super.layout()
        lifetimeView.frame = .zero
        dragHandle.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 46)

        var topY: CGFloat = 0
        if let error = model.error, !error.isEmpty {
            errorBanner.isHidden = false
            errorBanner.stringValue = model.text(error)
            errorBanner.preferredMaxLayoutWidth = max(100, bounds.width - 20)
            let sz = errorBanner.sizeThatFits(NSSize(width: max(100, bounds.width - 20), height: .greatestFiniteMagnitude))
            errorBanner.frame = CGRect(x: 10, y: 10, width: bounds.width - 20, height: ceil(sz.height))
            topY = ceil(sz.height) + 20
        } else {
            errorBanner.isHidden = true
        }

        let bodyH = max(0, bounds.height - topY)
        let sidebarW: CGFloat = 214
        sidebarBackdrop.frame = CGRect(x: 0, y: topY, width: sidebarW, height: bodyH)
        sidebarView.frame = CGRect(x: 0, y: topY, width: sidebarW, height: bodyH)

        let searchY: CGFloat = 46
        let searchFrame = CGRect(x: 14, y: searchY, width: sidebarW - 28, height: 34)
        searchGlass.frame = searchFrame
        searchGlass.updateAppearance()
        searchGlassContent.frame = searchGlass.bounds
        let clearW: CGFloat = query.isEmpty ? 0 : 22
        searchRow.frame = CGRect(x: 12, y: 0, width: searchFrame.width - 24 - clearW, height: 34)
        clearSearchButton.frame = CGRect(x: searchFrame.width - 10 - 18, y: 6, width: 18, height: 22)

        let listY = searchFrame.maxY + 12
        sidebarScrollView.frame = CGRect(x: 0, y: listY, width: sidebarW, height: max(0, bodyH - listY))

        DotistMotion.disableActions {
            sidebarDivider.frame = CGRect(x: sidebarW, y: topY, width: 0.5, height: bodyH)
        }

        let detailX = sidebarW + 0.5
        let detailW = max(200, bounds.width - detailX)
        detailScrollView.frame = CGRect(x: detailX, y: topY, width: detailW, height: bodyH)
        DotistMotion.disableActions {
            detailBackgroundLayer.frame = detailScrollView.bounds
        }

        if abs(detailW - lastDetailWidth) > 1 {
            lastDetailWidth = detailW
            rebuildDetail(preserveScroll: true)
        }
    }

    private func updateColors() {
        DotistMotion.disableActions {
            sidebarDivider.backgroundColor = DotistDesign.resolve(DotistDesign.rule, in: effectiveAppearance)
            detailBackgroundLayer.backgroundColor = DotistDesign.resolve(DotistDesign.solidFallbackSurface, in: effectiveAppearance)
        }
    }

    func noteSwitchInteraction() {
        switchInteractionUntil = CACurrentMediaTime() + 0.25
    }

    func scheduleSyncAll() {
        if window != nil && window?.isVisible == false {
            needsSyncWhenVisible = true
            return
        }
        if isDraggingSlider {
            if (NSEvent.pressedMouseButtons & 1) == 0 {
                isDraggingSlider = false
            } else {
                pendingSyncAfterSliderDrag = true
                return
            }
        }
        let now = CACurrentMediaTime()
        if !DotistMotion.shouldReduceMotion, window?.isVisible == true, now < switchInteractionUntil {
            pendingSwitchSyncWorkItem?.cancel()
            let delay = max(0.02, switchInteractionUntil - now + 0.02)
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pendingSwitchSyncWorkItem = nil
                self.scheduleSyncAll()
            }
            pendingSwitchSyncWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            return
        }
        guard !pendingSyncScheduled else { return }
        pendingSyncScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingSyncScheduled = false
            if self.window != nil && self.window?.isVisible == false {
                self.needsSyncWhenVisible = true
                return
            }
            if self.shortcutRecordingActive {
                self.pendingSyncAfterRecording = true
                return
            }
            if self.isDraggingSlider {
                if (NSEvent.pressedMouseButtons & 1) == 0 {
                    self.isDraggingSlider = false
                } else {
                    self.pendingSyncAfterSliderDrag = true
                    return
                }
            }
            self.needsSyncWhenVisible = false
            self.syncAll()
        }
    }

    func syncIfNeeded() {
        guard needsSyncWhenVisible else { return }
        needsSyncWhenVisible = false
        syncAll()
    }

    private func syncAll() {
        appearance = DotistDesign.appearance(for: model.settings.theme)
        updateColors()
        searchRow.configure(placeholder: model.text("搜索"), language: model.language)
        searchRow.setAccessibilityLabel(model.text("搜索设置"))
        searchRow.toolTip = model.text("搜索设置")
        rebuildSidebarList()
        rebuildDetail(preserveScroll: true)
        needsLayout = true
    }

    func update(_ change: (inout DotistSettingsPatch) -> Void) {
        var patch = DotistSettingsPatch()
        change(&patch)
        model.updateSettings(patch)
    }

    private var searchResults: [SettingsSearchEntry] {
        SettingsSearchIndex.matches(
            query,
            in: SettingsSearchIndex.entries + model.visibleGroups.map {
                SettingsSearchIndex.groupEntry(id: $0.id, name: $0.name)
            }
        )
    }

    // MARK: - Sidebar List

    private func rebuildSidebarList() {
        sidebarListDoc.subviews.forEach { $0.removeFromSuperview() }
        let width: CGFloat = 214
        var y: CGFloat = 0

        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sidebarScrollView.setAccessibilityIdentifier("")
            for module in SettingsModule.allCases {
                let row = SettingsNavRowView(
                    iconName: module.iconResourceName,
                    title: model.text(module.title),
                    language: model.language,
                    selected: activeModule == module
                )
                row.onSelect = { [weak self] in
                    self?.selectModule(module)
                }
                row.setAccessibilityIdentifier("settings-module-" + module.rawValue)
                row.frame = CGRect(x: 0, y: y, width: width, height: 34)
                sidebarListDoc.addSubview(row)
                y += 37
            }
        } else {
            sidebarScrollView.setAccessibilityIdentifier("settings-search-results")
            let results = searchResults
            if results.isEmpty {
                let empty = NSTextField(labelWithString: model.text("没有匹配的设置"))
                empty.font = DotistDesign.font(12, language: model.language)
                empty.textColor = DotistDesign.muted
                empty.alignment = .center
                let viewH = max(80, sidebarScrollView.bounds.height)
                empty.frame = CGRect(x: 14, y: (viewH - 18) / 2, width: width - 28, height: 18)
                sidebarListDoc.addSubview(empty)
                y = viewH
            } else {
                for result in results {
                    let isSelected = searchFeedback.request?.target == result.target
                    let btn = DotistPlainButton()
                    btn.onAction = { [weak self] in
                        guard let self else { return }
                        self.activeModule = result.module
                        self.searchFeedback.select(result.target)
                        self.rebuildSidebarList()
                        self.rebuildDetail(preserveScroll: false)
                    }
                    btn.setAccessibilityIdentifier("settings-result-" + result.target)

                    let tLbl = NSTextField(labelWithString: result.isGroupName ? result.title : model.text(result.title))
                    tLbl.font = DotistDesign.font(12, weight: isSelected ? .semibold : .regular, language: model.language)
                    tLbl.textColor = isSelected ? DotistDesign.ink : DotistDesign.muted
                    tLbl.lineBreakMode = .byTruncatingTail
                    tLbl.frame = CGRect(x: 15, y: 5, width: width - 30, height: 16)
                    btn.addSubview(tLbl)

                    let mLbl = NSTextField(labelWithString: model.text(result.module.title))
                    mLbl.font = DotistDesign.font(11, language: model.language)
                    mLbl.textColor = DotistDesign.muted
                    mLbl.lineBreakMode = .byTruncatingTail
                    mLbl.frame = CGRect(x: 15, y: 23, width: width - 30, height: 14)
                    btn.addSubview(mLbl)

                    btn.frame = CGRect(x: 0, y: y, width: width, height: 42)
                    sidebarListDoc.addSubview(btn)
                    y += 46
                }
            }
        }

        sidebarListDoc.frame = CGRect(x: 0, y: 0, width: width, height: max(sidebarScrollView.bounds.height, y + 12))
    }

    // MARK: - Detail Pane Builder

    func rowID(_ title: String) -> String { SettingsSearchEntry.rowID(activeModule, title) }
    var emphasized: String? { searchFeedback.emphasized }

    private func rebuildDetail(preserveScroll: Bool) {
        if shortcutRecordingActive {
            pendingSyncAfterRecording = true
            return
        }
        let savedY = detailScrollView.contentView.bounds.origin.y
        detailDocument.subviews.forEach { $0.removeFromSuperview() }
        anchorViews.removeAll(keepingCapacity: true)

        let viewportW = max(400, detailScrollView.bounds.width > 0 ? detailScrollView.bounds.width : bounds.width - 214.5)
        let contentW = min(760, max(320, viewportW - 52))
        let startX = max(26, (viewportW - contentW) / 2)

        var y: CGFloat = 46

        let header = NSTextField(labelWithString: model.text(activeModule.title))
        header.font = DotistDesign.font(23, weight: .semibold, language: model.language)
        header.textColor = DotistDesign.ink
        header.sizeToFit()
        header.frame = CGRect(x: startX, y: y, width: contentW, height: ceil(header.bounds.height))
        detailDocument.addSubview(header)
        y += header.frame.height + 22

        let sections = buildModuleSections(width: contentW)
        for section in sections {
            section.frame.origin = CGPoint(x: startX, y: y)
            detailDocument.addSubview(section)
            y += section.frame.height + 22
        }

        let totalH = max(detailScrollView.bounds.height, y + 10)
        detailDocument.frame = CGRect(x: 0, y: 0, width: viewportW, height: totalH)

        if preserveScroll {
            let maxScroll = max(0, totalH - detailScrollView.bounds.height)
            detailScrollView.contentView.scroll(to: NSPoint(x: 0, y: min(savedY, maxScroll)))
            detailScrollView.reflectScrolledClipView(detailScrollView.contentView)
        } else if searchFeedback.request == nil {
            detailScrollView.contentView.scroll(to: .zero)
            detailScrollView.reflectScrolledClipView(detailScrollView.contentView)
        }

        locatePendingSearchTarget()
    }

    private func locatePendingSearchTarget() {
        let validAnchors = Set(anchorViews.compactMap { id, view in
            view.bounds.width > 0 && view.bounds.height > 0 ? id : nil
        })
        searchFeedback.layoutReady(validAnchors) { [weak self] target, duration in
            guard let self, let view = self.anchorViews[target] else { return }
            let rectInDoc = view.convert(view.bounds, to: self.detailDocument)
            let visibleH = self.detailScrollView.contentView.bounds.height
            let maxY = max(0, self.detailDocument.bounds.height - visibleH)
            let targetY = min(max(0, rectInDoc.midY - visibleH / 2), maxY)
            if let duration {
                DotistMotion.animate(duration: duration, timing: .easeOut) {
                    self.detailScrollView.contentView.animator().setBoundsOrigin(NSPoint(x: 0, y: targetY))
                }
            } else {
                self.detailScrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
            }
            self.detailScrollView.reflectScrolledClipView(self.detailScrollView.contentView)
        }
    }

    // MARK: - Sheet Presentation for Group / Tag Managers

    enum ManagerKind { case groups, tags }

    func presentManager(_ kind: ManagerKind) {
        dismissManager()
        guard let hostWindow = window else { return }

        let sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 420),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        sheet.appearance = appearance
        switch kind {
        case .groups:
            sheet.contentView = GroupManagerView(
                model: model,
                close: { [weak self] in self?.dismissManager() },
                tags: { [weak self] in self?.presentManager(.tags) }
            )
        case .tags:
            sheet.contentView = TagManagerView(
                model: model,
                close: { [weak self] in self?.dismissManager() },
                groups: { [weak self] in self?.presentManager(.groups) },
                select: { _ in }
            )
        }
        managerSheetWindow = sheet
        hostWindow.beginSheet(sheet)
    }

    private func dismissManager() {
        guard let sheet = managerSheetWindow else { return }
        window?.endSheet(sheet)
        sheet.orderOut(nil)
        managerSheetWindow = nil
    }
}

// MARK: - Sidebar Navigation Row

/// Sidebar row with an SVG module icon and typographic state contrast on hover/selection.
@MainActor
final class SettingsNavRowView: FlippedView {
    private let iconView: OpticalSVGIconView
    private let titleView = OpticalTextView()
    private var tracking: NSTrackingArea?
    private var hovering = false
    private let selected: Bool
    private let language: String
    private let titleText: String
    var onSelect: (() -> Void)?

    init(iconName: String, title: String, language: String, selected: Bool) {
        self.titleText = title
        self.language = language
        self.selected = selected
        self.iconView = OpticalSVGIconView(name: iconName, size: 15, color: selected ? DotistDesign.ink : DotistDesign.muted)
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        setAccessibilitySelected(selected)

        addSubview(iconView)
        addSubview(titleView)

        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func accessibilityPerformPress() -> Bool {
        onSelect?()
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        updateAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        onSelect?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 49 {
            onSelect?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    override func layout() {
        super.layout()
        iconView.frame = CGRect(x: 26, y: (bounds.height - 16) / 2, width: 16, height: 16)
        let titleH = max(18, ceil(titleView.intrinsicContentSize.height))
        titleView.frame = CGRect(x: 50, y: (bounds.height - titleH) / 2, width: max(0, bounds.width - 74), height: titleH)
    }

    private func updateAppearance() {
        let color = selected ? DotistDesign.accent : hovering ? DotistDesign.ink : DotistDesign.muted
        iconView.tintColor = color
        titleView.configure(title: titleText, size: 13, weight: selected ? .semibold : .regular, serif: false, language: language, color: color)
    }
}
