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
    private let beginShortcutCapture: () -> Void
    private let endShortcutCapture: (UInt32, String?) -> Void
    private let changeShortcutScope: (String, String) -> Void
    private let resetWindowSize: () -> Void

    private let toolbar = ToolbarConfig.shared
    let searchFeedback = SettingsSearchFeedback()
    private(set) var activeModule: SettingsModule
    private var query = ""
    private var anchorViews: [String: NSView] = [:]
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
    private var mcpSelectedClient = "codex"
    private var shortcutRecordingActive = false
    private var pendingSyncAfterRecording = false
    private var isDraggingSlider = false
    private var pendingSyncAfterSliderDrag = false
    private var needsSyncWhenVisible = false
    private var pendingSyncScheduled = false
    private var lastMenubarTrayMode: String?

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
                self?.searchFeedback.motion = SettingsMotion(reduceMotion: LayoutMotionInputs.shouldReduceMotion(false))
            }
        }
        searchFeedback.motion = SettingsMotion(reduceMotion: LayoutMotionInputs.shouldReduceMotion(false))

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
            detailBackgroundLayer.backgroundColor = DotistDesign.resolve(DotistDesign.paper, in: effectiveAppearance)
        }
    }

    private func scheduleSyncAll() {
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

    private func update(_ change: (inout DotistSettingsPatch) -> Void) {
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

    private func rowID(_ title: String) -> String { SettingsSearchEntry.rowID(activeModule, title) }
    private var emphasized: String? { searchFeedback.emphasized }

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

    private func buildModuleSections(width: CGFloat) -> [NSView] {
        switch activeModule {
        case .appearance: return buildAppearanceSections(width: width)
        case .general: return buildGeneralSections(width: width)
        case .notifications: return buildNotificationsSections(width: width)
        case .filters: return buildFiltersSections(width: width)
        case .menubar: return buildMenubarSections(width: width)
        case .toolbar: return buildToolbarSections(width: width)
        case .shortcuts: return buildShortcutsSections(width: width)
        case .mcp: return buildMCPSections(width: width)
        case .data: return buildDataSections(width: width)
        case .about: return buildAboutSections(width: width)
        }
    }

    // MARK: - Module Builders

    private func buildAppearanceSections(width: CGFloat) -> [NSView] {
        var list: [NSView] = []

        // Theme
        let themePicker = SettingsSegmentedControl(
            options: [("system", model.text("跟随系统")), ("light", model.text("浅色")), ("dark", model.text("深色"))],
            selection: model.settings.theme,
            label: model.text("主题"),
            language: model.language,
            width: 244
        ) { [weak self] value in self?.update { $0.theme = value } }
        list.append(makeGroup("外观", rows: [makeRow("主题", controls: [themePicker], last: true)], width: width))

        // Material
        let materialPicker = SettingsSegmentedControl(
            options: [
                (DotistPanelMaterial.clear.rawValue, model.text("清透水滴")),
                (DotistPanelMaterial.regular.rawValue, model.text("柔和自适应")),
            ],
            selection: model.settings.resolvedPanelMaterial.rawValue,
            label: model.text("玻璃材质"),
            language: model.language,
            width: 244
        ) { [weak self] value in self?.update { $0.panelMaterial = value } }
        list.append(makeGroup(
            "主面板材质",
            footer: "柔和自适应由系统按窗口背后明暗自动调节模糊与对比度，同步应用于主面板、悬浮球与悬浮横条。",
            rows: [makeRow("玻璃材质", controls: [materialPicker], last: true)],
            width: width
        ))

        // Side tabs opacity + preview
        let tabOpacityRow = makeSliderRow(
            "分组便签背景透明度",
            value: DotistTransparency.value(opacity: model.settings.sideTabOpacity),
            range: 0...100,
            unit: "%"
        ) { $0.sideTabOpacity = DotistTransparency.opacity(value: $1) }
        let previewRow = SettingsSideTabPreviewView(
            language: model.language,
            text: model.text,
            emphasized: emphasized == rowID("便签入场预览")
        )
        anchorViews[rowID("便签入场预览")] = previewRow
        list.append(makeGroup("分组便签", rows: [tabOpacityRow, previewRow], width: width))

        // Fonts
        var fontRows: [NSView] = DotistFontRole.allCases.map { role in
            let selected = role.value(in: model.settings)
            let available = DotistDesign.localFontAvailable(selected)
            let preview = OpticalTextView()
            preview.configure(
                title: available ? model.text(DotistFontRole.previewText) : SettingsFontAvailability.status(language: model.language),
                size: 13,
                weight: .regular,
                serif: role.isSerif,
                language: role == .serifCjk && selected == "chiron-sung-hk" ? "zh-HK" : model.language,
                color: DotistDesign.ink
            )
            preview.frame = CGRect(x: 0, y: 0, width: SettingsFontPopupButton.previewWidth, height: 22)
            preview.setAccessibilityIdentifier("settings-font-preview-" + role.rawValue)

            let popup = SettingsFontPopupButton(
                options: SettingsFontAvailability.options(role: role, language: model.language, translate: model.text),
                selection: selected,
                label: model.text(role.title)
            ) { [weak self] val in
                self?.update { role.set(val, in: &$0) }
            }
            popup.setAccessibilityIdentifier("settings-font-" + role.rawValue)
            return makeRow(role.title, stacked: true, controls: [preview, popup])
        }
        let restoreBtn = DotistPlainButton()
        restoreBtn.onAction = { [weak self] in
            self?.update { patch in
                for role in DotistFontRole.allCases { role.set(role.defaultValue, in: &patch) }
            }
        }
        let restoreLbl = OpticalTextView()
        restoreLbl.configure(title: model.text(DotistFontRole.restoreDefaultsTitle), size: 13, weight: .regular, serif: false, language: model.language, color: DotistDesign.accent)
        let rSize = restoreLbl.intrinsicContentSize
        restoreLbl.frame = CGRect(x: 0, y: 0, width: ceil(rSize.width), height: ceil(rSize.height))
        restoreBtn.addSubview(restoreLbl)
        restoreBtn.frame = CGRect(x: 0, y: 0, width: ceil(rSize.width), height: max(22, ceil(rSize.height)))
        fontRows.append(makeRow("恢复默认字体", controls: [restoreBtn], last: true))

        let fontGroup = makeGroup("字体", rows: fontRows, width: width)
        anchorViews[rowID("字体")] = fontGroup
        list.append(fontGroup)

        // Accent color (native system accent or curated presets)
        let accentPalette = DotistAccentPaletteView(
            model: model,
            selected: DotistAccentColor(rawValueOrDefault: model.settings.accentColor)
        ) { [weak self] accent in
            self?.update { $0.accentColor = accent.rawValue }
        }
        let accentGroup = makeGroup(
            "强调色",
            footer: "应用于光标、激活边框、勾选圆点、选项卡下划线与选中状态；选择「跟随系统」时自动同步 macOS 原生强调色。",
            rows: [makeRow("强调色", controls: [accentPalette], last: true)],
            width: width
        )
        list.append(accentGroup)

        // Color themes
        var colorRows: [NSView] = []
        let allPalette = DotistColorPaletteView(
            model: model,
            selected: DotistGroupColor(rawValue: model.settings.allColor),
            identifierPrefix: "settings-all-color"
        ) { [weak self] color in
            self?.update { $0.allColor = color.rawValue }
        }
        colorRows.append(makeRow("全部", controls: [allPalette], last: model.visibleGroups.isEmpty))

        for (idx, group) in model.visibleGroups.enumerated() {
            let palette = DotistColorPaletteView(
                model: model,
                selected: DotistGroupColor(rawValue: group.color),
                identifierPrefix: "settings-group-color-" + group.id
            ) { [weak self] color in
                self?.model.setGroupColor(group.id, color)
            }
            let row = SettingsFormRowView(
                title: group.name,
                language: model.language,
                emphasized: emphasized == "appearance.color-" + group.id,
                serif: true,
                showDivider: idx + 1 < model.visibleGroups.count,
                controls: [palette]
            )
            anchorViews["appearance.color-" + group.id] = row
            colorRows.append(row)
        }
        list.append(makeGroup("颜色主题", footer: "分组未设置颜色时使用「全部」的默认颜色。", rows: colorRows, width: width))

        // Idle fade
        list.append(makeGroup("失焦淡出", rows: [
            makeSwitchRow("失焦淡出", value: model.settings.idleFade) { $0.idleFade = $1 },
            makeSliderRow("淡出前等待", value: Double(model.settings.idleDelaySecs), range: 1...60) { $0.idleDelaySecs = UInt8($1.rounded()) },
            makeSliderRow("淡出用时", value: Double(model.settings.idleFadeSecs), range: 1...10) { $0.idleFadeSecs = UInt8($1.rounded()) },
            makeSliderRow("失焦后整窗透明度", value: DotistTransparency.value(opacity: model.settings.idleOpacity), range: 0...80, unit: "%", last: true) { $0.idleOpacity = DotistTransparency.opacity(value: $1) },
        ], width: width))

        return list
    }

    private func buildGeneralSections(width: CGFloat) -> [NSView] {
        let langMenu = makePopupMenu(
            label: "语言",
            value: model.settings.language,
            options: [
                ("system", model.text("跟随系统")),
                ("zh-CN", "简体中文"),
                ("zh-TW", "繁體中文"),
                ("en", "English"),
                ("fr", "Français"),
                ("de", "Deutsch"),
            ]
        ) { [weak self] value in self?.update { $0.language = value } }

        let launchSwitch = makeSwitch(label: "开机启动", isOn: model.launchAtLogin) { [weak self] on in
            self?.model.setLaunchAtLogin(on)
        }

        let resetBtn = makePushButton(model.text("恢复默认")) { [weak self] in self?.resetWindowSize() }
        let groupsBtn = makePushButton(model.text("管理分组…")) { [weak self] in self?.presentManager(.groups) }
        let tagsBtn = makePushButton(model.text("管理标签…")) { [weak self] in self?.presentManager(.tags) }

        return [
            makeGroup("通用", rows: [
                makeRow("语言", controls: [langMenu]),
                makeSwitchRow("显示在 Dock", value: model.settings.showDock) { $0.showDock = $1 },
                makeSwitchRow("显示在菜单栏", value: model.settings.showMenubar) { $0.showMenubar = $1 },
                makeRow("开机启动", controls: [launchSwitch], last: true),
            ], width: width),
            makeGroup("窗口大小", rows: [
                makeRow("窗口大小", controls: [resetBtn]),
                makeSwitchRow("窗口置顶", value: model.settings.alwaysOnTop, last: true) { $0.alwaysOnTop = $1 },
            ], width: width),
            makeGroup("展开与收起", footer: "开启「保持展开」时不会自动收起，也不会失焦淡出。", rows: [
                makeSwitchRow("保持展开", value: model.settings.locked) { $0.locked = $1 },
                makeSwitchRow("悬停显示详情", value: model.settings.hoverExpand) { $0.hoverExpand = $1 },
                makeSwitchRow("自动收起", value: model.settings.autoCollapse) { $0.autoCollapse = $1 },
                makeSliderRow("收起等待时间", value: Double(model.settings.autoCollapseSecs), range: 5...120, last: true) { $0.autoCollapseSecs = UInt16($1.rounded()) },
            ], width: width),
            makeGroup("管理", rows: [
                makeRow("分组", controls: [groupsBtn]),
                makeRow("标签", controls: [tagsBtn], last: true),
            ], width: width),
        ]
    }

    private func buildNotificationsSections(width: CGFloat) -> [NSView] {
        let authStatus = model.notifications.authStatus
        let statusText: String
        switch authStatus {
        case .authorized:
            statusText = model.text("已授权")
        case .notDetermined:
            statusText = model.text("未开启")
        case .denied:
            statusText = model.text("已在系统设置中关闭")
        case .unavailable:
            statusText = model.text("当前环境不可用")
        }

        let statusLabel = NSTextField(labelWithString: statusText)
        statusLabel.font = DotistDesign.font(12, language: model.language)
        statusLabel.textColor = authStatus == .authorized ? DotistDesign.accent : DotistDesign.muted
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.sizeToFit()
        statusLabel.frame.size = CGSize(width: min(220, ceil(statusLabel.bounds.width)), height: max(20, ceil(statusLabel.bounds.height)))
        statusLabel.setAccessibilityIdentifier("settings-notifications-auth-status")

        let authButton: NSButton
        if authStatus == .notDetermined {
            authButton = makePushButton(model.text("开启系统通知")) { [weak self] in
                Task { @MainActor [weak self] in
                    _ = await self?.model.notifications.requestAuthorizationIfNeeded()
                }
            }
        } else {
            authButton = makePushButton(model.text("打开系统设置")) { [weak self] in
                self?.model.notifications.openSystemNotificationSettings()
            }
            if authStatus == .unavailable {
                authButton.isEnabled = false
            }
        }
        authButton.setAccessibilityIdentifier("settings-notifications-auth-action")

        let enableSwitch = makeSwitch(label: "启用任务提醒", isOn: model.settings.notificationsEnabled) { [weak self] on in
            self?.update { $0.notificationsEnabled = on }
            if on {
                Task { @MainActor [weak self] in
                    _ = await self?.model.notifications.requestAuthorizationIfNeeded()
                }
            }
        }

        let testButton = makePushButton(model.text("发送测试通知")) { [weak self] in
            guard let self else { return }
            self.model.notifications.triggerTestReminder(
                task: self.model.nextTask,
                sound: self.model.settings.notificationSound,
                localize: { self.model.text($0) }
            )
        }
        testButton.setAccessibilityIdentifier("settings-notifications-test")

        let digestTimePicker = CallbackTimePicker(
            timeHHMM: model.settings.dailyDigestTime,
            locale: Locale(identifier: model.language)
        ) { [weak self] updatedHHMM in
            self?.update { $0.dailyDigestTime = updatedHHMM }
        }
        digestTimePicker.controlSize = .small
        digestTimePicker.frame = CGRect(x: 0, y: 0, width: 96, height: 24)
        digestTimePicker.isEnabled = model.settings.dailyDigestEnabled
        digestTimePicker.setAccessibilityLabel(model.text("摘要时间"))
        digestTimePicker.setAccessibilityIdentifier("settings-daily-digest-time")

        return [
            makeGroup("系统权限", rows: [
                makeRow("系统权限", controls: [statusLabel, authButton], last: true),
            ], width: width),
            makeGroup("提醒", rows: [
                makeRow("启用任务提醒", controls: [enableSwitch]),
                makeSwitchRow("提醒提示音", value: model.settings.notificationSound) { $0.notificationSound = $1 },
                makeSwitchRow("悬浮球可见时仍发系统通知", value: model.settings.notificationsAlwaysSystem) { $0.notificationsAlwaysSystem = $1 },
                makeRow("发送测试通知", controls: [testButton], last: true),
            ], width: width),
            makeGroup("每日待办摘要", rows: [
                makeSwitchRow("每日待办摘要", value: model.settings.dailyDigestEnabled) { $0.dailyDigestEnabled = $1 },
                makeRow("摘要时间", controls: [digestTimePicker], last: true),
            ], width: width),
        ]
    }

    private func buildFiltersSections(width: CGFloat) -> [NSView] {
        let defaultMenu = makePopupMenu(
            label: "启动时打开",
            value: model.settings.defaultFilter,
            options: model.settings.filters.map { ($0, model.text(filterLabel($0))) }
        ) { [weak self] value in self?.update { $0.defaultFilter = value } }

        let filterOrderRow = SettingsFilterOrderListView(
            filters: model.settings.filters,
            labelForID: { [weak self] id in self?.model.text(self?.filterLabel(id) ?? id) ?? id },
            clearLabel: model.text("清除"),
            language: model.language,
            onRemove: { [weak self] id in self?.setFilter(id, enabled: false) },
            onMove: { [weak self] from, to in
                guard let self else { return }
                var values = self.model.settings.filters
                guard values.indices.contains(from), values.indices.contains(to), from != to else { return }
                let item = values.remove(at: from)
                values.insert(item, at: to)
                self.update { $0.filters = values }
            }
        )
        filterOrderRow.setAccessibilityIdentifier("settings-filter-order")

        let allIDs = ["today", "all", "tomorrow", "week", "nextweek", "next7", "overdue", "undated", "done"]
        let disabledIDs = allIDs.filter { !model.settings.filters.contains($0) }
        var filterRows: [NSView] = [filterOrderRow]
        for id in disabledIDs {
            let addRow = SettingsAddFilterRowView(title: "+ " + model.text(filterLabel(id))) { [weak self] in
                self?.setFilter(id, enabled: true)
            }
            filterRows.append(addRow)
        }

        let filterGroup = makeGroup("筛选器", rows: filterRows, width: width)
        anchorViews[rowID("筛选器")] = filterGroup

        return [
            makeGroup("启动时打开", rows: [makeRow("启动时打开", controls: [defaultMenu], last: true)], width: width),
            filterGroup,
        ]
    }

    private func buildMenubarSections(width: CGFloat) -> [NSView] {
        let mode = model.settings.trayMode
        let showScopeAndGroup = mode != "icon"
        let showRotateInterval = mode == "rotate"

        let modeMenu = makePopupMenu(
            label: "显示内容",
            value: mode,
            options: [
                ("icon", model.text("仅图标")),
                ("count", model.text("待办数量")),
                ("next", model.text("下一个任务")),
                ("next_date", model.text("下一个任务与日期")),
                ("rotate", model.text("轮播：数字与最近的任务")),
            ]
        ) { [weak self] value in self?.update { $0.trayMode = value } }

        var displayRows: [NSView] = [makeRow("显示内容", controls: [modeMenu], last: !showScopeAndGroup)]
        if showScopeAndGroup {
            var scopeOptions: [(String, String)] = [
                ("today", model.text("今天（含逾期）")),
                ("all", model.text("全部")),
                ("tomorrow", model.text("明天")),
                ("week", model.text("本周")),
                ("nextweek", model.text("下周")),
                ("next7", model.text("未来 7 天")),
                ("overdue", model.text("已逾期")),
                ("undated", model.text("无日期")),
            ]
            if model.settings.trayFilter == "done" {
                scopeOptions.append(("done", model.text("已完成")))
            }
            let filterMenu = makePopupMenu(
                label: "统计范围",
                value: model.settings.trayFilter,
                options: scopeOptions
            ) { [weak self] value in self?.update { $0.trayFilter = value } }
            displayRows.append(makeRow("统计范围", controls: [filterMenu]))

            let groupValue = model.settings.trayGroup == "all" || model.visibleGroups.contains(where: { $0.id == model.settings.trayGroup })
                ? model.settings.trayGroup
                : "all"
            let groupMenu = makePopupMenu(
                label: "分组",
                value: groupValue,
                options: [("all", model.text("全部分组"))] + model.visibleGroups.map { ($0.id, $0.name) }
            ) { [weak self] value in self?.update { $0.trayGroup = value } }
            displayRows.append(makeRow("分组", controls: [groupMenu], last: !showRotateInterval))
        }
        if showRotateInterval {
            displayRows.append(makeSliderRow("轮播间隔", value: Double(model.settings.trayRotateSecs), range: 2...30, last: true) { $0.trayRotateSecs = UInt16($1.rounded()) })
        }

        let displayFooter = mode == "count" ? "数量为 0 时仅显示图标；鼠标悬停可查看当前统计范围。" : ""
        let displayGroup = makeGroup("显示内容", footer: displayFooter, rows: displayRows, width: width)
        if let previousMode = lastMenubarTrayMode, previousMode != mode, !DotistMotion.shouldReduceMotion {
            displayGroup.wantsLayer = true
            let transition = CATransition()
            transition.type = .fade
            transition.duration = DotistMotion.standardDuration
            transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
            displayGroup.layer?.add(transition, forKey: "menubarModeTransition")
        }
        lastMenubarTrayMode = mode

        let clickOptions: [(String, String)] = [
            ("toggle", model.text("显示 / 收起窗口")),
            ("bubble", model.text("展开 / 收起悬浮球")),
            ("quick", model.text("快速添加")),
            ("settings", model.text("打开设置")),
            ("show", model.text("显示窗口")),
            ("menu", model.text("打开菜单")),
            ("none", model.text("无操作")),
        ]
        let leftMenu = makePopupMenu(label: "左键点击", value: model.settings.trayLeftClick, options: clickOptions) { [weak self] v in
            self?.update { $0.trayLeftClick = v }
        }
        let rightMenu = makePopupMenu(label: "右键点击", value: model.settings.trayRightClick, options: clickOptions) { [weak self] v in
            self?.update { $0.trayRightClick = v }
        }

        return [
            displayGroup,
            makeGroup("菜单栏", rows: [
                makeRow("左键点击", controls: [leftMenu]),
                makeRow("右键点击", controls: [rightMenu], last: true),
            ], width: width),
        ]
    }

    private var orderedToolbarItems: [ToolbarItem] {
        toolbar.order.filter { ToolbarItem.allCases.contains($0) } + ToolbarItem.allCases.filter { !toolbar.order.contains($0) }
    }

    private func buildToolbarSections(width: CGFloat) -> [NSView] {
        let items = orderedToolbarItems
        let listView = SettingsToolbarOrderListView(
            items: items,
            toolbar: toolbar,
            model: model,
            emphasizedID: emphasized,
            rowIDProvider: { [weak self] title in self?.rowID(title) ?? title },
            titleProvider: { [weak self] item in self?.toolbarTitle(item) ?? item.rawValue }
        )
        listView.onRegisterAnchors = { [weak self] map in
            for (k, v) in map { self?.anchorViews[k] = v }
        }

        let orderGroup = makeGroup("工具栏", footer: "在面板上按住 ⌘ 可以左右拖动图标调整顺序。", rows: [listView], width: width)
        orderGroup.setAccessibilityIdentifier("settings-toolbar-order")

        let resetBtn = makePushButton(model.text("恢复默认")) { [weak self] in self?.toolbar.reset() }
        let resetRow = makeRow("恢复默认", controls: [resetBtn], last: true)
        _ = resetRow.layoutToWidth(width)

        return [orderGroup, resetRow]
    }

    private func buildShortcutsSections(width: CGFloat) -> [NSView] {
        let fixedGroup = makeGroup("面板内固定按键", footer: "这些按键在面板内固定生效，不可修改", rows: [
            makeInfoRow("移动焦点", "↑↓"),
            makeInfoRow("调整顺序", "⌥↑↓"),
            makeInfoRow("缩进", "Tab"),
            makeInfoRow("新建同级任务", "Return"),
            makeInfoRow("换行", "⇧Return"),
            makeInfoRow("取消", "Esc"),
            makeInfoRow("完成 / 取消完成", model.text("空格"), last: true),
        ], width: width)

        let appGroup = makeGroup("应用快捷键", footer: "全局在任意应用生效；仅 Dotist 只在本应用位于前台时生效。", rows: [
            makeShortcutRow("显示 / 收起窗口", id: 1, key: "toggle", value: model.settings.toggleShortcut),
            makeShortcutRow("快速添加", id: 2, key: "quickAdd", value: model.settings.quickAddShortcut),
            makeShortcutRow("打开搜索", id: 5, key: "search", value: model.settings.searchShortcut),
            makeShortcutRow("打开任务视图", id: 4, key: "views", value: model.settings.viewsShortcut),
            makeShortcutRow("打开设置", id: 3, key: "settings", value: model.settings.settingsShortcut, last: true),
        ], width: width)

        return [fixedGroup, appGroup]
    }

    private func buildMCPSections(width: CGFloat) -> [NSView] {
        let mcpView = MCPSettingsView(
            model: model,
            service: model.mcp,
            emphasized: emphasized,
            selectedClient: mcpSelectedClient,
            onSelectClient: { [weak self] client in self?.mcpSelectedClient = client }
        )
        mcpView.onRegisterAnchors = { [weak self] map in
            for (k, v) in map { self?.anchorViews[k] = v }
        }
        _ = mcpView.layoutToWidth(width)
        return [mcpView]
    }

    private func buildDataSections(width: CGFloat) -> [NSView] {
        let pathRow = SettingsDataPathRowView(
            title: model.text("数据库路径"),
            path: model.databasePath,
            buttonTitle: model.text("在 Finder 中显示"),
            language: model.language,
            emphasized: emphasized == rowID("数据库路径")
        ) { [weak self] in
            guard let self else { return }
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: self.model.databasePath)])
        }
        anchorViews[rowID("数据库路径")] = pathRow
        pathRow.setAccessibilityIdentifier("settings-row-" + rowID("数据库路径"))
        return [makeGroup("数据", rows: [pathRow], width: width)]
    }

    private func buildAboutSections(width: CGFloat) -> [NSView] {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let aboutGroup = makeGroup("关于", rows: [makeInfoRow("版本", version, last: true)], width: width)

        let checkBtn = makePushButton(model.text("检查更新")) { [weak self] in self?.updater.check() }
        checkBtn.isEnabled = !updater.busy
        let updateGroup = makeGroup("更新", footer: "新版本在退出 Dotist 时安装，重新打开后生效。", rows: [
            makeRow("更新", controls: [checkBtn]),
            makeSwitchRow("自动检查更新", value: model.settings.autoCheckUpdates) { $0.autoCheckUpdates = $1 },
            makeSwitchRow("自动安装更新", value: model.settings.autoInstallUpdates, last: true) { $0.autoInstallUpdates = $1 },
        ], width: width)

        let statusView = buildUpdateStatusView(width: width)
        return [aboutGroup, updateGroup, statusView]
    }

    private func buildUpdateStatusView(width: CGFloat) -> NSView {
        let container = FlippedView()
        let padX: CGFloat = 12
        let maxW = max(100, width - padX * 2)
        var y: CGFloat = 0

        func addLine(_ text: String, color: NSColor = DotistDesign.muted) {
            let lbl = NSTextField(wrappingLabelWithString: text)
            lbl.font = DotistDesign.font(12, language: model.language)
            lbl.textColor = color
            lbl.preferredMaxLayoutWidth = maxW
            let sz = lbl.sizeThatFits(NSSize(width: maxW, height: .greatestFiniteMagnitude))
            lbl.frame = CGRect(x: padX, y: y, width: maxW, height: ceil(sz.height))
            container.addSubview(lbl)
            y += ceil(sz.height) + 8
        }

        if !model.settings.lastUpdateError.isEmpty {
            addLine(model.text("上次自动安装失败：{message}").replacingOccurrences(of: "{message}", with: model.settings.lastUpdateError), color: DotistDesign.danger)
        }
        if updater.state == .unconfigured { addLine(model.text("更新尚未配置。")) }
        if updater.state == .upToDate { addLine(model.text("已是最新版本。")) }
        if updater.state == .checking || updater.state == .downloading || updater.state == .installing {
            addLine(model.text("正在处理更新…"))
            if let progress = updater.progress {
                let bar = NSProgressIndicator(frame: CGRect(x: padX, y: y, width: 160, height: 12))
                bar.isIndeterminate = false
                bar.minValue = 0
                bar.maxValue = 1
                bar.doubleValue = progress
                container.addSubview(bar)
                y += 20
            }
        }
        if updater.state == .error {
            addLine(model.text("检查更新失败：{message}").replacingOccurrences(of: "{message}", with: updater.message), color: DotistDesign.danger)
        }
        if updater.state == .available || updater.state == .downloaded {
            addLine(model.text("发现新版本 {version}").replacingOccurrences(of: "{version}", with: updater.version))
            if updater.state == .downloaded && model.settings.autoInstallUpdates {
                addLine(model.text("更新已下载，退出 Dotist 时安装。"))
            }
            let releaseNotes = updater.notes(for: model.language)
            if !releaseNotes.isEmpty { addLine(String(releaseNotes.prefix(1600))) }
            let installBtn = makePushButton(model.text("立即更新")) { [weak self] in self?.updater.install() }
            installBtn.frame.origin = CGPoint(x: padX, y: y)
            container.addSubview(installBtn)
            let skipBtn = makePushButton(model.text("跳过此版本")) { [weak self] in self?.updater.skip() }
            skipBtn.frame.origin = CGPoint(x: installBtn.frame.maxX + 16, y: y)
            container.addSubview(skipBtn)
            y += 30
        }

        container.frame = CGRect(x: 0, y: 0, width: width, height: y)
        return container
    }

    // MARK: - Control Builders

    private func makeGroup(_ title: String, footer: String = "", rows: [NSView], width: CGFloat) -> SettingsGroupView {
        let group = SettingsGroupView(
            title: model.text(title),
            footer: footer.isEmpty ? "" : model.text(footer),
            language: model.language,
            emphasized: emphasized == rowID(title),
            rows: rows
        )
        _ = group.layoutToWidth(width)
        return group
    }

    private func makeRow(_ label: String, stacked: Bool = false, controls: [NSView], last: Bool = false) -> SettingsFormRowView {
        let id = rowID(label)
        let row = SettingsFormRowView(
            title: model.text(label),
            language: model.language,
            emphasized: emphasized == id,
            stacked: stacked,
            showDivider: !last,
            controls: controls
        )
        anchorViews[id] = row
        row.setAccessibilityIdentifier("settings-row-" + id)
        return row
    }

    private func makeInfoRow(_ label: String, _ value: String, last: Bool = false) -> SettingsFormRowView {
        let lbl = NSTextField(labelWithString: value)
        lbl.font = DotistDesign.font(12, language: model.language)
        lbl.textColor = DotistDesign.muted
        lbl.isSelectable = true
        lbl.maximumNumberOfLines = 2
        lbl.sizeToFit()
        lbl.frame.size = CGSize(width: min(320, ceil(lbl.bounds.width)), height: ceil(lbl.bounds.height))
        return makeRow(label, controls: [lbl], last: last)
    }

    private func makeSwitch(label: String, isOn: Bool, onChange: @escaping (Bool) -> Void) -> NSSwitch {
        let toggle = CallbackSwitch(onChange: onChange)
        toggle.controlSize = .small
        toggle.state = isOn ? .on : .off
        toggle.setAccessibilityLabel(model.text(label))
        toggle.frame = CGRect(x: 0, y: 0, width: 32, height: 20)
        return toggle
    }

    private func makeSwitchRow(_ label: String, value: Bool, last: Bool = false, change: @escaping (inout DotistSettingsPatch, Bool) -> Void) -> SettingsFormRowView {
        let sw = makeSwitch(label: label, isOn: value) { [weak self] on in
            self?.update { change(&$0, on) }
        }
        return makeRow(label, controls: [sw], last: last)
    }

    private func makeSliderRow(_ label: String, value: Double, range: ClosedRange<Double>, unit: String = "秒", last: Bool = false, change: @escaping (inout DotistSettingsPatch, Double) -> Void) -> SettingsFormRowView {
        let valLabel = NSTextField(labelWithString: "\(Int(value))\(unit == "秒" ? model.text(" 秒") : unit)")
        valLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        valLabel.textColor = DotistDesign.muted
        valLabel.alignment = .right
        valLabel.frame = CGRect(x: 0, y: 0, width: 56, height: 20)

        let slider = CallbackSlider(value: value, range: range) { [weak self] newValue, isFinal in
            guard let self else { return }
            valLabel.stringValue = "\(Int(newValue))\(unit == "秒" ? self.model.text(" 秒") : unit)"
            self.isDraggingSlider = !isFinal
            self.update { change(&$0, newValue) }
            if isFinal && self.pendingSyncAfterSliderDrag {
                self.pendingSyncAfterSliderDrag = false
                self.scheduleSyncAll()
            }
        }
        slider.controlSize = .small
        slider.frame = CGRect(x: 0, y: 0, width: 110, height: 20)
        slider.setAccessibilityLabel(model.text(label))

        return makeRow(label, controls: [slider, valLabel], last: last)
    }

    private func makePopupMenu(label: String, value: String, options: [(String, String)], choose: @escaping (String) -> Void) -> NSPopUpButton {
        let popup = CallbackPopUpButton(options: options, selectedID: value, onSelect: choose)
        popup.controlSize = .small
        popup.font = DotistDesign.nativeFont(13, language: model.language)
        popup.frame = CGRect(x: 0, y: 0, width: 210, height: 26)
        popup.setAccessibilityLabel(model.text(label))
        return popup
    }

    private func makePushButton(_ title: String, action: @escaping () -> Void) -> NSButton {
        let btn = CallbackPushButton(title: title, onClick: action)
        btn.bezelStyle = .rounded
        btn.controlSize = .small
        btn.sizeToFit()
        btn.frame.size.height = 24
        return btn
    }

    private func makeShortcutRow(_ label: String, id: UInt32, key: String, value: String, last: Bool = false) -> SettingsFormRowView {
        let scope = model.settings.shortcutScopes[key] ?? "app"
        let scopeTitle = model.text(scope == "global" ? "全局" : scope == "off" ? "不启用" : "仅 Dotist")

        let scopeBtn = DotistPlainButton()
        scopeBtn.frame = CGRect(x: 0, y: 0, width: 96, height: 24)
        scopeBtn.setAccessibilityLabel(model.text("作用域"))
        scopeBtn.setAccessibilityValue(scopeTitle)
        scopeBtn.setAccessibilityIdentifier("shortcut-scope:\(key)")

        let chev = OpticalSymbolView()
        chev.configure(name: "chevron.down", size: 8, weight: .regular, color: DotistDesign.muted)
        chev.frame = CGRect(x: 0, y: 6, width: 10, height: 12)
        scopeBtn.addSubview(chev)

        let scopeLbl = OpticalTextView()
        scopeLbl.configure(title: scopeTitle, size: 13, weight: .regular, serif: false, language: model.language, color: DotistDesign.muted)
        scopeLbl.frame = CGRect(x: 16, y: 2, width: 80, height: 20)
        scopeBtn.addSubview(scopeLbl)

        scopeBtn.onAction = { [weak self, weak scopeBtn] in
            guard let self, let scopeBtn else { return }
            let menu = NSMenu()
            for (option, title) in [("global", "全局"), ("app", "仅 Dotist"), ("off", "不启用")] {
                let item = CallbackMenuItem(title: self.model.text(title)) { [weak self] in
                    self?.changeShortcutScope(key, option)
                }
                item.state = option == scope ? .on : .off
                menu.addItem(item)
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: scopeBtn.bounds.height + 2), in: scopeBtn)
        }

        let recorder = ShortcutButton(frame: CGRect(x: 0, y: 0, width: 130, height: 28))
        recorder.configure(
            value: value,
            label: model.text(label),
            empty: model.text("未设置"),
            recordingText: model.text("按下新的快捷键…"),
            language: model.language,
            begin: { [weak self] in
                self?.shortcutRecordingActive = true
                self?.beginShortcutCapture()
            },
            finish: { [weak self] captured in
                guard let self else { return }
                self.shortcutRecordingActive = false
                self.endShortcutCapture(id, captured)
                if self.pendingSyncAfterRecording {
                    self.pendingSyncAfterRecording = false
                    self.scheduleSyncAll()
                }
            }
        )

        let clearBtn = DotistPlainButton()
        clearBtn.frame = CGRect(x: 0, y: 0, width: 22, height: 22)
        clearBtn.isEnabled = !value.isEmpty
        clearBtn.alphaValue = value.isEmpty ? 0 : 1
        clearBtn.setAccessibilityLabel(model.text("清除"))
        clearBtn.setAccessibilityIdentifier("shortcut-clear:\(key)")
        let xSym = OpticalSymbolView()
        xSym.configure(name: "xmark", size: 10, weight: .regular, color: DotistDesign.faint)
        xSym.frame = CGRect(x: 5, y: 5, width: 12, height: 12)
        clearBtn.addSubview(xSym)
        clearBtn.onAction = { [weak self] in
            self?.beginShortcutCapture()
            self?.endShortcutCapture(id, "")
        }

        return makeRow(label, controls: [scopeBtn, recorder, clearBtn], last: last)
    }

    // MARK: - Sheet Presentation for Group / Tag Managers

    private enum ManagerKind { case groups, tags }

    private func presentManager(_ kind: ManagerKind) {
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

    // MARK: - Labels & Helpers

    private func toolbarTitle(_ item: ToolbarItem) -> String {
        switch item {
        case .filter: return "日期筛选"
        case .completion: return "只看未完成"
        case .calendar: return "日历"
        case .views: return "任务视图"
        case .pin: return "置顶窗口"
        case .lock: return "保持展开"
        case .collapse: return "收起为悬浮球"
        default: return "颜色"
        }
    }

    private func filterLabel(_ id: String) -> String {
        switch id {
        case "today": return "今天"
        case "tomorrow": return "明天"
        case "week": return "本周"
        case "nextweek": return "下周"
        case "next7": return "未来 7 天"
        case "overdue": return "已逾期"
        case "undated": return "无日期"
        case "done": return "已完成"
        default: return "全部"
        }
    }

    private func setFilter(_ id: String, enabled: Bool) {
        let values = enabled ? model.settings.filters + [id] : model.settings.filters.filter { $0 != id }
        update {
            $0.filters = values
            if !values.contains(model.settings.defaultFilter) { $0.defaultFilter = values.first }
        }
    }
}

// MARK: - Sidebar Navigation Row

/// Sidebar row with an SVG module icon and an affordance plate on hover/selection.
@MainActor
final class SettingsNavRowView: FlippedView {
    private let iconView: OpticalSVGIconView
    private let titleView = OpticalTextView()
    private let plateLayer = CALayer()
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

        plateLayer.cornerRadius = 8
        plateLayer.cornerCurve = .continuous
        layer?.addSublayer(plateLayer)

        addSubview(iconView)
        addSubview(titleView)

        updateAppearance(animated: false)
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
        updateAppearance(animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        updateAppearance(animated: true)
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
        updateAppearance(animated: false)
    }

    override func layout() {
        super.layout()
        DotistMotion.disableActions {
            plateLayer.frame = CGRect(x: 14, y: 0, width: max(0, bounds.width - 28), height: bounds.height)
        }
        iconView.frame = CGRect(x: 26, y: (bounds.height - 16) / 2, width: 16, height: 16)
        let titleH = max(18, ceil(titleView.intrinsicContentSize.height))
        titleView.frame = CGRect(x: 50, y: (bounds.height - titleH) / 2, width: max(0, bounds.width - 74), height: titleH)
    }

    private func updateAppearance(animated: Bool) {
        let color = selected ? DotistDesign.accent : hovering ? DotistDesign.ink : DotistDesign.muted
        iconView.tintColor = color
        titleView.configure(title: titleText, size: 13, weight: selected ? .semibold : .regular, serif: false, language: language, color: color)

        DotistMotion.disableActions {
            plateLayer.backgroundColor = NSColor.clear.cgColor
        }
    }
}

// MARK: - Draggable Filter & Toolbar Lists

@MainActor
private final class SettingsFilterOrderListView: FlippedView, SettingsAutoSizingRow {
    private let filters: [String]
    private let labelForID: (String) -> String
    private let clearLabel: String
    private let language: String
    private let onRemove: (String) -> Void
    private let onMove: (Int, Int) -> Void

    private var rowViews: [NSView] = []
    private var draggedIndex: Int?
    private var dragTranslation: CGFloat = 0
    private var targetIndex: Int?

    init(
        filters: [String],
        labelForID: @escaping (String) -> String,
        clearLabel: String,
        language: String,
        onRemove: @escaping (String) -> Void,
        onMove: @escaping (Int, Int) -> Void
    ) {
        self.filters = filters
        self.labelForID = labelForID
        self.clearLabel = clearLabel
        self.language = language
        self.onRemove = onRemove
        self.onMove = onMove
        super.init(frame: .zero)

        for (idx, id) in filters.enumerated() {
            let row = FilterOrderRowView(
                title: labelForID(id),
                clearLabel: clearLabel + " " + labelForID(id),
                canRemove: filters.count > 1,
                language: language,
                onRemove: { [weak self] in self?.onRemove(id) },
                onDragChanged: { [weak self] dy in self?.dragChanged(index: idx, dy: dy) },
                onDragEnded: { [weak self] dy in self?.dragEnded(index: idx, dy: dy) }
            )
            addSubview(row)
            rowViews.append(row)
        }
    }

    required init?(coder: NSCoder) { nil }

    private func dragChanged(index: Int, dy: CGFloat) {
        draggedIndex = index
        dragTranslation = dy
        targetIndex = min(max(index + Int((dy / 44).rounded()), 0), max(0, filters.count - 1))
        layoutRows(animated: true)
    }

    private func dragEnded(index: Int, dy: CGFloat) {
        let to = targetIndex ?? min(max(index + Int((dy / 44).rounded()), 0), max(0, filters.count - 1))
        draggedIndex = nil
        dragTranslation = 0
        targetIndex = nil
        if index != to {
            onMove(index, to)
        } else {
            layoutRows(animated: true)
        }
    }

    private func offsetForRow(_ idx: Int) -> CGFloat {
        guard let source = draggedIndex else { return 0 }
        if idx == source { return dragTranslation }
        guard let target = targetIndex else { return 0 }
        if source < target && idx > source && idx <= target { return -44 }
        if target < source && idx >= target && idx < source { return 44 }
        return 0
    }

    private func layoutRows(animated: Bool) {
        let motion = SettingsMotion(reduceMotion: LayoutMotionInputs.shouldReduceMotion(false))
        for (idx, row) in rowViews.enumerated() {
            let targetY = CGFloat(idx) * 44 + offsetForRow(idx)
            let frame = CGRect(x: 0, y: targetY, width: bounds.width, height: 44)
            row.layer?.zPosition = draggedIndex == idx ? 1 : 0
            if animated && draggedIndex != idx, let duration = motion.toolbarDuration {
                DotistMotion.animate(duration: duration, timing: .easeInEaseOut) {
                    row.animator().frame = frame
                }
            } else {
                row.frame = frame
            }
        }
    }

    @discardableResult
    func layoutToWidth(_ width: CGFloat) -> CGFloat {
        let h = CGFloat(filters.count * 44)
        frame = CGRect(x: 0, y: 0, width: width, height: h)
        layoutRows(animated: false)
        return h
    }
}

@MainActor
private final class FilterOrderRowView: FlippedView {
    private let titleView = OpticalTextView()
    private let removeButton = DotistPlainButton()
    private let divider = CALayer()
    private let onDragChanged: (CGFloat) -> Void
    private let onDragEnded: (CGFloat) -> Void
    private var downScreenY: CGFloat?

    init(
        title: String,
        clearLabel: String,
        canRemove: Bool,
        language: String,
        onRemove: @escaping () -> Void,
        onDragChanged: @escaping (CGFloat) -> Void,
        onDragEnded: @escaping (CGFloat) -> Void
    ) {
        self.onDragChanged = onDragChanged
        self.onDragEnded = onDragEnded
        super.init(frame: .zero)
        wantsLayer = true

        titleView.configure(title: title, size: 13, weight: .regular, serif: false, language: language, color: DotistDesign.ink)
        addSubview(titleView)

        removeButton.onAction = onRemove
        removeButton.isEnabled = canRemove
        removeButton.setAccessibilityLabel(clearLabel)
        let sym = OpticalSymbolView()
        sym.configure(name: "xmark", size: 11, weight: .regular, color: canRemove ? DotistDesign.muted : DotistDesign.faint)
        sym.frame = CGRect(x: 4, y: 4, width: 12, height: 12)
        removeButton.addSubview(sym)
        addSubview(removeButton)

        layer?.addSublayer(divider)
    }

    required init?(coder: NSCoder) { nil }

    override func mouseDown(with event: NSEvent) {
        downScreenY = NSEvent.mouseLocation.y
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startY = downScreenY else { return }
        let dy = startY - NSEvent.mouseLocation.y
        if abs(dy) >= 3 { onDragChanged(dy) }
    }

    override func mouseUp(with event: NSEvent) {
        guard let startY = downScreenY else { return }
        downScreenY = nil
        onDragEnded(startY - NSEvent.mouseLocation.y)
    }

    override func layout() {
        super.layout()
        let th = max(18, ceil(titleView.intrinsicContentSize.height))
        titleView.frame = CGRect(x: 14, y: (bounds.height - th) / 2, width: max(0, bounds.width - 54), height: th)
        removeButton.frame = CGRect(x: bounds.width - 34, y: (bounds.height - 20) / 2, width: 20, height: 20)
        DotistMotion.disableActions {
            divider.backgroundColor = DotistDesign.resolve(DotistDesign.rule, in: effectiveAppearance)
            divider.frame = CGRect(x: 14, y: bounds.height - 0.5, width: max(0, bounds.width - 14), height: 0.5)
        }
    }
}

@MainActor
private final class SettingsAddFilterRowView: FlippedView, SettingsAutoSizingRow {
    private let button: CallbackPushButton

    init(title: String, action: @escaping () -> Void) {
        self.button = CallbackPushButton(title: title, onClick: action)
        super.init(frame: .zero)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.sizeToFit()
        addSubview(button)
    }

    required init?(coder: NSCoder) { nil }

    @discardableResult
    func layoutToWidth(_ width: CGFloat) -> CGFloat {
        button.frame = CGRect(x: 14, y: 10, width: ceil(button.bounds.width), height: 24)
        frame = CGRect(x: 0, y: 0, width: width, height: 44)
        return 44
    }
}

@MainActor
private final class SettingsToolbarOrderListView: FlippedView, SettingsAutoSizingRow {
    private let items: [ToolbarItem]
    private let toolbar: ToolbarConfig
    private let model: AppModel
    private let emphasizedID: String?
    private let rowIDProvider: (String) -> String
    private let titleProvider: (ToolbarItem) -> String
    var onRegisterAnchors: (([String: NSView]) -> Void)?

    private var rowViews: [ToolbarOrderRowView] = []
    private var draggedItem: ToolbarItem?
    private var translation: CGFloat = 0
    private var targetIndex: Int?

    init(
        items: [ToolbarItem],
        toolbar: ToolbarConfig,
        model: AppModel,
        emphasizedID: String?,
        rowIDProvider: @escaping (String) -> String,
        titleProvider: @escaping (ToolbarItem) -> String
    ) {
        self.items = items
        self.toolbar = toolbar
        self.model = model
        self.emphasizedID = emphasizedID
        self.rowIDProvider = rowIDProvider
        self.titleProvider = titleProvider
        super.init(frame: .zero)

        for item in items {
            let title = titleProvider(item)
            let row = ToolbarOrderRowView(
                item: item,
                title: model.text(title),
                dragAccessibilityLabel: model.text("拖动调整顺序") + " " + model.text(title),
                visibility: toolbar.visibility(of: item),
                emphasized: emphasizedID == rowIDProvider(title),
                language: model.language,
                visibilityOptions: [
                    ("always", model.text("常驻")),
                    ("hover", model.text("悬停显示")),
                ] + (item == .collapse ? [] : [("hidden", model.text("隐藏"))]),
                onVisibilityChange: { [weak toolbar] raw in
                    if let vis = ToolbarVisibility(rawValue: raw) { toolbar?.setVisibility(vis, for: item) }
                },
                onDragChanged: { [weak self] dy in self?.dragChanged(item: item, dy: dy) },
                onDragEnded: { [weak self] dy in self?.dragEnded(item: item, dy: dy) },
                onAdjustOrder: { [weak self] delta in self?.adjustOrder(item: item, delta: delta) }
            )
            addSubview(row)
            rowViews.append(row)
        }
    }

    required init?(coder: NSCoder) { nil }

    private func dragChanged(item: ToolbarItem, dy: CGFloat) {
        draggedItem = item
        translation = dy
        if let from = items.firstIndex(of: item) {
            targetIndex = min(max(from + Int((dy / 44).rounded()), 0), max(0, items.count - 1))
        }
        layoutRows(animated: true)
    }

    private func dragEnded(item: ToolbarItem, dy: CGFloat) {
        if let from = items.firstIndex(of: item) {
            let to = targetIndex ?? min(max(from + Int((dy / 44).rounded()), 0), max(0, items.count - 1))
            draggedItem = nil
            translation = 0
            targetIndex = nil
            if from != to {
                toolbar.move(item, onto: items[to])
                return
            }
        }
        draggedItem = nil
        translation = 0
        targetIndex = nil
        layoutRows(animated: true)
    }

    private func adjustOrder(item: ToolbarItem, delta: Int) {
        guard let from = items.firstIndex(of: item) else { return }
        let to = min(max(from + delta, 0), items.count - 1)
        if from != to { toolbar.move(item, onto: items[to]) }
    }

    private func offsetFor(_ item: ToolbarItem) -> CGFloat {
        guard let dragged = draggedItem else { return 0 }
        if dragged == item { return translation }
        guard let source = items.firstIndex(of: dragged),
              let index = items.firstIndex(of: item),
              let target = targetIndex else { return 0 }
        if source < target && index > source && index <= target { return -44 }
        if target < source && index >= target && index < source { return 44 }
        return 0
    }

    private func layoutRows(animated: Bool) {
        let motion = SettingsMotion(reduceMotion: LayoutMotionInputs.shouldReduceMotion(false))
        for (idx, row) in rowViews.enumerated() {
            let item = items[idx]
            row.setDragging(draggedItem == item)
            let frame = CGRect(x: 0, y: CGFloat(idx) * 44 + offsetFor(item), width: bounds.width, height: 44)
            row.layer?.zPosition = draggedItem == item ? 1 : 0
            if animated && draggedItem != item, let duration = motion.toolbarDuration {
                DotistMotion.animate(duration: duration, timing: .easeInEaseOut) {
                    row.animator().frame = frame
                }
            } else {
                row.frame = frame
            }
        }
    }

    @discardableResult
    func layoutToWidth(_ width: CGFloat) -> CGFloat {
        let h = CGFloat(items.count * 44)
        frame = CGRect(x: 0, y: 0, width: width, height: h)
        layoutRows(animated: false)
        var anchors: [String: NSView] = [:]
        for (idx, item) in items.enumerated() {
            anchors[rowIDProvider(titleProvider(item))] = rowViews[idx]
        }
        onRegisterAnchors?(anchors)
        return h
    }
}

@MainActor
private final class ToolbarOrderRowView: FlippedView {
    private let handleView: DragHandleView
    private let titleView = OpticalTextView()
    private let segmented: SettingsSegmentedControl
    private let divider = CALayer()

    init(
        item: ToolbarItem,
        title: String,
        dragAccessibilityLabel: String,
        visibility: ToolbarVisibility,
        emphasized: Bool,
        language: String,
        visibilityOptions: [(String, String)],
        onVisibilityChange: @escaping (String) -> Void,
        onDragChanged: @escaping (CGFloat) -> Void,
        onDragEnded: @escaping (CGFloat) -> Void,
        onAdjustOrder: @escaping (Int) -> Void
    ) {
        self.handleView = DragHandleView(
            accessibilityLabel: dragAccessibilityLabel,
            identifier: "settings-toolbar-drag-" + item.rawValue,
            onDragChanged: onDragChanged,
            onDragEnded: onDragEnded,
            onAdjust: onAdjustOrder
        )
        self.segmented = SettingsSegmentedControl(
            options: visibilityOptions,
            selection: visibility.rawValue,
            label: title,
            language: language,
            width: 230,
            onSelect: onVisibilityChange
        )
        super.init(frame: .zero)
        wantsLayer = true

        addSubview(handleView)

        titleView.configure(
            title: title,
            size: 13,
            weight: emphasized ? .semibold : .regular,
            serif: false,
            language: language,
            color: emphasized ? DotistDesign.accent : DotistDesign.ink
        )
        addSubview(titleView)

        segmented.setAccessibilityLabel(title)
        segmented.setAccessibilityIdentifier("settings-toolbar-visibility-" + item.rawValue)
        addSubview(segmented)

        layer?.addSublayer(divider)
    }

    required init?(coder: NSCoder) { nil }

    func setDragging(_ dragging: Bool) {
        handleView.setDragging(dragging)
    }

    override func layout() {
        super.layout()
        handleView.frame = CGRect(x: 14, y: (bounds.height - 32) / 2, width: 24, height: 32)
        let th = max(18, ceil(titleView.intrinsicContentSize.height))
        let segW: CGFloat = 230
        let titleX: CGFloat = 48
        titleView.frame = CGRect(x: titleX, y: (bounds.height - th) / 2, width: max(0, bounds.width - titleX - segW - 22), height: th)
        segmented.frame = CGRect(x: bounds.width - 14 - segW, y: (bounds.height - 24) / 2, width: segW, height: 24)
        DotistMotion.disableActions {
            divider.backgroundColor = DotistDesign.resolve(DotistDesign.rule, in: effectiveAppearance)
            divider.frame = CGRect(x: 14, y: bounds.height - 0.5, width: max(0, bounds.width - 14), height: 0.5)
        }
    }

    private final class DragHandleView: FlippedView {
        private let gripHandle = DotistGripHandleView()
        private let onDragChanged: (CGFloat) -> Void
        private let onDragEnded: (CGFloat) -> Void
        private let onAdjust: (Int) -> Void
        private var downScreenY: CGFloat?

        init(
            accessibilityLabel: String,
            identifier: String,
            onDragChanged: @escaping (CGFloat) -> Void,
            onDragEnded: @escaping (CGFloat) -> Void,
            onAdjust: @escaping (Int) -> Void
        ) {
            self.onDragChanged = onDragChanged
            self.onDragEnded = onDragEnded
            self.onAdjust = onAdjust
            super.init(frame: .zero)
            setAccessibilityElement(true)
            setAccessibilityRole(.incrementor)
            setAccessibilityLabel(accessibilityLabel)
            setAccessibilityIdentifier(identifier)
            gripHandle.frame = CGRect(x: 4, y: 6, width: 16, height: 20)
            addSubview(gripHandle)
        }

        required init?(coder: NSCoder) { nil }

        func setDragging(_ dragging: Bool) {
            gripHandle.accented = dragging
        }

        override func accessibilityPerformIncrement() -> Bool { onAdjust(1); return true }
        override func accessibilityPerformDecrement() -> Bool { onAdjust(-1); return true }

        override func mouseDown(with event: NSEvent) {
            downScreenY = NSEvent.mouseLocation.y
        }

        override func mouseDragged(with event: NSEvent) {
            guard let startY = downScreenY else { return }
            let dy = startY - NSEvent.mouseLocation.y
            if abs(dy) >= 3 { onDragChanged(dy) }
        }

        override func mouseUp(with event: NSEvent) {
            guard let startY = downScreenY else { return }
            downScreenY = nil
            onDragEnded(startY - NSEvent.mouseLocation.y)
        }
    }
}

@MainActor
private final class SettingsDataPathRowView: FlippedView, SettingsAutoSizingRow {
    private let titleView = OpticalTextView()
    private let pathLabel = NSTextField(wrappingLabelWithString: "")
    private let revealButton: CallbackPushButton

    init(title: String, path: String, buttonTitle: String, language: String, emphasized: Bool, onReveal: @escaping () -> Void) {
        self.revealButton = CallbackPushButton(title: buttonTitle, onClick: onReveal)
        super.init(frame: .zero)

        titleView.configure(title: title, size: 13, weight: emphasized ? .semibold : .regular, serif: false, language: language, color: emphasized ? DotistDesign.accent : DotistDesign.ink)
        addSubview(titleView)

        pathLabel.stringValue = path
        pathLabel.font = DotistDesign.font(12, language: language)
        pathLabel.textColor = DotistDesign.muted
        pathLabel.alignment = .right
        pathLabel.maximumNumberOfLines = 3
        pathLabel.isSelectable = true
        addSubview(pathLabel)

        revealButton.bezelStyle = .rounded
        revealButton.controlSize = .small
        revealButton.sizeToFit()
        addSubview(revealButton)
    }

    required init?(coder: NSCoder) { nil }

    @discardableResult
    func layoutToWidth(_ width: CGFloat) -> CGFloat {
        let padX: CGFloat = 14
        let padY: CGFloat = 12
        let titleSize = titleView.intrinsicContentSize
        let lw = ceil(titleSize.width)
        let lh = ceil(titleSize.height)

        let rightW = max(140, width - padX * 2 - lw - 16)
        pathLabel.preferredMaxLayoutWidth = rightW
        let pSize = pathLabel.sizeThatFits(NSSize(width: rightW, height: .greatestFiniteMagnitude))
        let ph = ceil(pSize.height)
        let btnW = ceil(revealButton.bounds.width)
        let btnH: CGFloat = 24
        let rightH = ph + 8 + btnH
        let rowH = max(56, max(lh, rightH) + padY * 2)

        titleView.frame = CGRect(x: padX, y: (rowH - lh) / 2, width: lw, height: lh)
        pathLabel.frame = CGRect(x: width - padX - rightW, y: padY, width: rightW, height: ph)
        revealButton.frame = CGRect(x: width - padX - btnW, y: padY + ph + 8, width: btnW, height: btnH)
        frame = CGRect(x: 0, y: 0, width: width, height: rowH)
        return rowH
    }
}

// MARK: - Lightweight Callback AppKit Controls

private final class CallbackSwitch: NSSwitch {
    private let onChange: (Bool) -> Void
    init(onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero)
        target = self
        action = #selector(toggled)
    }
    required init?(coder: NSCoder) { nil }
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        state = state == .on ? .off : .on
        onChange(state == .on)
        return true
    }
    @objc private func toggled() { onChange(state == .on) }
}

private final class CallbackSlider: NSSlider {
    private let onChange: (Double, Bool) -> Void
    init(value: Double, range: ClosedRange<Double>, onChange: @escaping (Double, Bool) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero)
        minValue = range.lowerBound
        maxValue = range.upperBound
        doubleValue = value
        isContinuous = true
        target = self
        action = #selector(slid)
    }
    required init?(coder: NSCoder) { nil }
    @objc private func slid() {
        let eventType = NSApp.currentEvent?.type
        let isDragging = eventType == .leftMouseDown || eventType == .leftMouseDragged
        onChange(doubleValue, !isDragging)
    }
}

private final class CallbackPopUpButton: NSPopUpButton {
    private let ids: [String]
    private let onSelect: (String) -> Void
    init(options: [(String, String)], selectedID: String, onSelect: @escaping (String) -> Void) {
        self.ids = options.map(\.0)
        self.onSelect = onSelect
        super.init(frame: .zero, pullsDown: false)
        addItems(withTitles: options.map(\.1))
        if let idx = ids.firstIndex(of: selectedID) { selectItem(at: idx) }
        target = self
        action = #selector(picked)
    }
    required init?(coder: NSCoder) { nil }
    @objc private func picked() {
        let idx = indexOfSelectedItem
        guard ids.indices.contains(idx) else { return }
        onSelect(ids[idx])
    }
}

private final class CallbackPushButton: NSButton {
    private let onClick: () -> Void
    init(title: String, onClick: @escaping () -> Void) {
        self.onClick = onClick
        super.init(frame: .zero)
        self.title = title
        target = self
        action = #selector(pressed)
    }
    required init?(coder: NSCoder) { nil }
    @objc private func pressed() { onClick() }
}

private final class CallbackMenuItem: NSMenuItem {
    private let onSelect: () -> Void
    init(title: String, onSelect: @escaping () -> Void) {
        self.onSelect = onSelect
        super.init(title: title, action: #selector(triggered), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func triggered() { onSelect() }
}

private final class CallbackTimePicker: NSDatePicker {
    private let onChange: (String) -> Void
    private var lastFormatted: String

    init(timeHHMM: String, locale: Locale, onChange: @escaping (String) -> Void) {
        self.onChange = onChange
        self.lastFormatted = timeHHMM
        super.init(frame: CGRect(x: 0, y: 0, width: 96, height: 24))
        datePickerStyle = .textField
        datePickerElements = .hourMinute
        isBezeled = true
        isBordered = true
        drawsBackground = true
        calendar = Calendar.current
        self.locale = locale
        dateValue = Self.date(fromHHMM: timeHHMM)
        target = self
        action = #selector(changed)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func changed() {
        let components = Calendar.current.dateComponents([.hour, .minute], from: dateValue)
        let formatted = String(format: "%02d:%02d", components.hour ?? 9, components.minute ?? 0)
        guard formatted != lastFormatted else { return }
        lastFormatted = formatted
        onChange(formatted)
    }

    private static func date(fromHHMM value: String) -> Date {
        let parsed = NotificationPlan.parseHHMM(value) ?? (9, 0)
        var components = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        components.hour = parsed.hour
        components.minute = parsed.minute
        components.second = 0
        return Calendar.current.date(from: components) ?? Date()
    }
}

/// Native circular accent color picker for Settings -> Appearance.
@MainActor
private final class DotistAccentPaletteView: FlippedView {
    private static let choices: [(DotistAccentColor, String)] = [
        (.system, "跟随系统"),
        (.bamboo, "竹绿"),
        (.blue, "蓝色"),
        (.purple, "紫色"),
        (.pink, "粉色"),
        (.orange, "橙色"),
        (.graphite, "炭墨"),
    ]
    let model: AppModel
    var selected: DotistAccentColor { didSet { rebuild() } }
    var onChoose: (DotistAccentColor) -> Void

    init(model: AppModel, selected: DotistAccentColor, onChoose: @escaping (DotistAccentColor) -> Void) {
        self.model = model
        self.selected = selected
        self.onChoose = onChoose
        super.init(frame: NSRect(x: 0, y: 0, width: CGFloat(Self.choices.count) * 26 - 2, height: 24))
        setAccessibilityElement(false)
        rebuild()
    }

    required init?(coder: NSCoder) { nil }

    private func rebuild() {
        subviews.forEach { $0.removeFromSuperview() }
        let stride: CGFloat = 26
        for (idx, item) in Self.choices.enumerated() {
            let btn = AccentSwatchButton(accent: item.0, selected: selected == item.0)
            btn.frame = CGRect(x: CGFloat(idx) * stride, y: 0, width: 24, height: 24)
            let name = model.text(item.1)
            btn.toolTip = name
            btn.setAccessibilityLabel(name)
            btn.setAccessibilitySelected(selected == item.0)
            btn.setAccessibilityIdentifier("settings-accent-\(item.0.rawValue)")
            btn.onAction = { [weak self] in self?.onChoose(item.0) }
            addSubview(btn)
        }
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: CGFloat(Self.choices.count) * 26 - 2, height: 24)
    }

    private final class AccentSwatchButton: DotistPlainButton {
        let accentChoice: DotistAccentColor
        let isSelectedSwatch: Bool

        init(accent: DotistAccentColor, selected: Bool) {
            self.accentChoice = accent
            self.isSelectedSwatch = selected
            super.init(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
        }

        required init?(coder: NSCoder) { nil }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            ctx.saveGState()
            defer { ctx.restoreGState() }
            let d: CGFloat = 14
            let circleRect = CGRect(x: (bounds.width - d) / 2, y: (bounds.height - d) / 2, width: d, height: d)
            if accentChoice == .system {
                ctx.setFillColor(DotistDesign.resolve(NSColor.controlAccentColor, in: effectiveAppearance))
                ctx.fillEllipse(in: circleRect.insetBy(dx: 1.5, dy: 1.5))
                ctx.setStrokeColor(DotistDesign.resolve(DotistDesign.muted, opacity: 0.65, in: effectiveAppearance))
                ctx.setLineWidth(1.0)
                ctx.strokeEllipse(in: circleRect)
            } else {
                ctx.setFillColor(DotistDesign.resolve(DotistDesign.accentSwatchColor(accentChoice), in: effectiveAppearance))
                ctx.fillEllipse(in: circleRect)
            }
            if isSelectedSwatch {
                let ringD: CGFloat = 20
                let ringRect = CGRect(x: (bounds.width - ringD) / 2, y: (bounds.height - ringD) / 2, width: ringD, height: ringD)
                ctx.setStrokeColor(DotistDesign.resolve(DotistDesign.accent, in: effectiveAppearance))
                ctx.setLineWidth(1.75)
                ctx.strokeEllipse(in: ringRect)
            }
        }
    }
}
