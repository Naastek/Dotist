import AppKit
import DotistCore
import QuartzCore

extension SettingsWindowView {
    func buildModuleSections(width: CGFloat) -> [NSView] {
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

        // Accent color (native system accent or curated presets)
        let accentPalette = DotistAccentPaletteView(
            model: model,
            selected: DotistAccentColor(rawValueOrDefault: model.settings.accentColor)
        ) { [weak self] accent in
            self?.update { $0.accentColor = accent.rawValue }
        }
        let accentGroup = makeGroup(
            "强调色",
            footer: "应用于光标、激活边框、勾选圆点与选中状态；选择「跟随系统」时自动同步 macOS 原生强调色。",
            rows: [makeRow("强调色", controls: [accentPalette], last: true)],
            width: width
        )
        list.append(accentGroup)

        // Fonts (Bundled lightweight default + On-Demand Google Fonts GitHub download)
        list.append(buildFontSection(width: width))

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
                serif: false,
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

    private func buildFontSection(width: CGFloat) -> SettingsGroupView {
        let downloader = FontDownloadManager.shared
        let prefs = model.settings.fontPreferences
        let downloadedTag = model.text("已下载")
        let installedTag = model.text("本机已安装")

        var latinOptions: [(String, String)] = [
            ("atkinson-next", model.text("Atkinson Next（默认 · 内置）")),
            ("system", model.text("跟随系统（SF Pro）")),
            ("---", "---"),
        ]
        for spec in FontDownloadManager.catalog where spec.group == .latin {
            let suffix = downloader.isDownloaded(spec.id) ? downloadedTag : "↓ \(spec.sizeLabel)"
            latinOptions.append((spec.id, "\(spec.displayName)  \(suffix)"))
        }
        for (localID, localTitle) in [("switzer", "Switzer"), ("satoshi", "Satoshi")] where DotistDesign.isLocalFontInstalled(localID) || prefs.sansLatin == localID {
            latinOptions.append((localID, "\(localTitle)  \(installedTag)"))
        }

        let isDownloadingLatin = downloader.activeProgress.keys.contains { FontDownloadManager.spec(for: $0)?.group == .latin }
        let activeLatinID = downloader.activeProgress.keys.first { FontDownloadManager.spec(for: $0)?.group == .latin } ?? prefs.sansLatin
        var latinControls: [NSView] = []
        if isDownloadingLatin {
            latinControls.append(FontDownloadStatusView(group: .latin, language: model.language) { [weak self] pct in
                guard let self else { return "" }
                return self.model.text("下载中 {percent}%").replacingOccurrences(of: "{percent}", with: "\(pct)")
            })
        }
        let latinPopup = makePopupMenu(label: "西文字体", value: activeLatinID, options: latinOptions) { [weak self] choice in
            self?.selectSansFont(choice, isCJK: false)
        }
        latinPopup.setAccessibilityIdentifier("settings-font-sans-latin")
        latinControls.append(latinPopup)

        var cjkOptions: [(String, String)] = [
            ("system", model.text("系统苹方（默认）")),
            ("---", "---"),
        ]
        for spec in FontDownloadManager.catalog where spec.group == .cjk {
            let suffix = downloader.isDownloaded(spec.id) ? downloadedTag : "↓ \(spec.sizeLabel)"
            cjkOptions.append((spec.id, "\(spec.displayName)  \(suffix)"))
        }

        let isDownloadingCJK = downloader.activeProgress.keys.contains { FontDownloadManager.spec(for: $0)?.group == .cjk }
        let activeCJKID = downloader.activeProgress.keys.first { FontDownloadManager.spec(for: $0)?.group == .cjk } ?? prefs.sansCjk
        var cjkControls: [NSView] = []
        if isDownloadingCJK {
            cjkControls.append(FontDownloadStatusView(group: .cjk, language: model.language) { [weak self] pct in
                guard let self else { return "" }
                return self.model.text("下载中 {percent}%").replacingOccurrences(of: "{percent}", with: "\(pct)")
            })
        }
        let cjkPopup = makePopupMenu(label: "中文字体", value: activeCJKID, options: cjkOptions) { [weak self] choice in
            self?.selectSansFont(choice, isCJK: true)
        }
        cjkPopup.setAccessibilityIdentifier("settings-font-sans-cjk")
        cjkControls.append(cjkPopup)

        let cachedBytes = downloader.cachedBytes()
        let hasCacheRow = cachedBytes > 0
        let specimenRow = SettingsFontSpecimenRowView(
            sampleTitle: model.text("梳理工作重点与待办 · Weekly Review"),
            sampleTime: model.text("今天") + " · 14:30",
            language: model.language,
            showDivider: hasCacheRow
        )

        var rows: [NSView] = [
            makeRow("西文字体", controls: latinControls),
            makeRow("中文字体", controls: cjkControls),
            specimenRow,
        ]

        if hasCacheRow {
            let sizeStr = FontDownloadManager.formattedByteCount(cachedBytes)
            let clearTitle = model.text("清理缓存（{size}）").replacingOccurrences(of: "{size}", with: sizeStr)
            let clearBtn = makePushButton(clearTitle) { [weak self] in
                self?.clearDownloadedFontCache()
            }
            clearBtn.setAccessibilityIdentifier("settings-font-clear-cache")
            rows.append(makeRow("已下载字体", controls: [clearBtn], last: true))
        }

        return makeGroup(
            "字体",
            footer: "默认仅内置轻量西文字体并使用系统原生中文字体；其余开源字体按需从 Google Fonts 官方 GitHub 仓库校验下载。",
            rows: rows,
            width: width
        )
    }

    private func selectSansFont(_ choice: String, isCJK: Bool) {
        let downloader = FontDownloadManager.shared
        model.error = nil
        if FontDownloadManager.spec(for: choice) != nil && !downloader.isDownloaded(choice) {
            Task { @MainActor [weak self] in
                do {
                    try await downloader.download(choice)
                    guard let self else { return }
                    self.update {
                        if isCJK { $0.fontSansCjk = choice }
                        else { $0.fontSansLatin = choice }
                    }
                } catch {
                    self?.rebuildFontSectionAfterFailure()
                }
            }
        } else {
            update {
                if isCJK { $0.fontSansCjk = choice }
                else { $0.fontSansLatin = choice }
            }
        }
    }

    private func rebuildFontSectionAfterFailure() {
        scheduleSyncAll()
    }

    private func clearDownloadedFontCache() {
        do {
            try FontDownloadManager.shared.clearDownloadedFonts()
            let prefs = model.settings.fontPreferences
            let resetLatin = FontDownloadManager.spec(for: prefs.sansLatin) != nil
            let resetCJK = FontDownloadManager.spec(for: prefs.sansCjk) != nil
            if resetLatin || resetCJK {
                update {
                    if resetLatin { $0.fontSansLatin = "atkinson-next" }
                    if resetCJK { $0.fontSansCjk = "system" }
                }
            }
        } catch {
            model.error = error.localizedDescription
        }
    }

    private func buildGeneralSections(width: CGFloat) -> [NSView] {
        let langMenu = makePopupMenu(
            label: "语言",
            value: model.settings.language,
            options: [
                ("system", model.text("跟随系统")),
                ("zh-CN", "简体中文"),
                ("en", "English"),
                ("fr", "Français"),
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
                    let status = await self?.model.notifications.requestAuthorizationIfNeeded()
                    if status == .authorized {
                        self?.model.reconcileNotifications()
                    }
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
                    let status = await self?.model.notifications.requestAuthorizationIfNeeded()
                    if status == .authorized {
                        self?.model.reconcileNotifications()
                    }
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

        let modeMenu = makePopupMenu(
            label: "筛选条显示方式",
            value: model.settings.filterStripMode,
            options: [
                ("auto", model.text("点击展开（自动收起）")),
                ("manual", model.text("点击展开（手动收起）")),
                ("always", model.text("常驻显示")),
            ]
        ) { [weak self] value in self?.update { $0.filterStripMode = value } }

        let filterOrderRow = SettingsFilterOrderListView(
            filters: model.settings.filters,
            labelForID: { [weak self] id in self?.model.text(self?.filterLabel(id) ?? id) ?? id },
            subtitleForID: { [weak self] id in self?.model.text(self?.filterDescriptionKey(id) ?? "") ?? "" },
            language: model.language,
            onToggle: { [weak self] id, enabled in self?.setFilter(id, enabled: enabled) },
            onReorder: { [weak self] reordered in
                self?.update { $0.filters = reordered }
            }
        )
        filterOrderRow.setAccessibilityIdentifier("settings-filter-order")

        let filterGroup = makeGroup(
            "筛选器",
            footer: "拖动已开启的筛选项可调整顶部筛选条顺序；至少保留一项开启。",
            rows: [filterOrderRow],
            width: width
        )
        anchorViews[rowID("筛选器")] = filterGroup

        let resetBtn = makePushButton(model.text("恢复默认")) { [weak self] in
            self?.update {
                $0.filters = SettingsFilterOrderListView.allFilterIDs
                $0.defaultFilter = "all"
                $0.filterStripMode = "auto"
            }
        }
        resetBtn.setAccessibilityIdentifier("settings-filter-reset")
        let resetRow = makeRow("恢复默认", controls: [resetBtn], last: true)
        _ = resetRow.layoutToWidth(width)

        return [
            makeGroup("启动时打开", rows: [
                makeRow("启动时打开", controls: [defaultMenu]),
                makeRow("筛选条显示方式", controls: [modeMenu], last: true),
            ], width: width),
            filterGroup,
            resetRow,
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
        let appGroup = makeGroup("应用快捷键", footer: "全局在任意应用生效；仅 Dotist 只在本应用位于前台时生效。", rows: [
            makeShortcutRow("显示 / 收起窗口", action: .toggle),
            makeShortcutRow("快速添加", action: .quickAdd),
            makeShortcutRow("打开搜索", action: .search),
            makeShortcutRow("打开任务视图", action: .views, last: true),
        ], width: width)

        let fixedGroup = makeGroup("面板内固定按键", footer: "这些按键在面板内固定生效，不可修改", rows: [
            makeKeycapRow("新建任务", chords: [["⌘", "N"]]),
            makeKeycapRow("新建同级任务", chords: [["Return"]]),
            makeKeycapRow("换行", chords: [["⇧", "Return"]]),
            makeKeycapRow("完成 / 取消完成", chords: [[model.text("空格")], ["⌘", "Return"]]),
            makeKeycapRow("设为当前聚焦", chords: [["F"]]),
            makeKeycapRow("删除选中任务", chords: [["⌫"], ["⌘", "⌫"]]),
            makeKeycapRow("缩进", chords: [["Tab"], ["⇧", "Tab"]]),
            makeKeycapRow("移动焦点", chords: [["↑↓"]]),
            makeKeycapRow("调整顺序", chords: [["⌥", "↑↓"]]),
            makeKeycapRow("撤销", chords: [["⌘", "Z"], ["⇧", "⌘", "Z"]]),
            makeKeycapRow("打开设置", chords: [["⌘", ","]]),
            makeKeycapRow("取消", chords: [["Esc"]], last: true),
        ], width: width)

        return [appGroup, fixedGroup]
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

    // MARK: - Labels & Helpers

    private func toolbarTitle(_ item: ToolbarItem) -> String {
        switch item {
        case .filter: return "日期筛选"
        case .completion: return "查看已完成"
        case .calendar: return "日历"
        case .views: return "任务视图"
        case .pin: return "置顶窗口"
        case .lock: return "保持展开"
        case .collapse: return "收起为悬浮球"
        default: return "颜色"
        }
    }

    private func filterLabel(_ id: String) -> String {
        TaskFilterScope.labelKey(id)
    }

    private func filterDescriptionKey(_ id: String) -> String {
        switch id {
        case "today": return "含已逾期与今日到期任务"
        case "all": return "所有未完成任务"
        case "tomorrow": return "次日到期任务"
        case "week": return "按系统每周起始日计算"
        case "nextweek": return "下一自然周到期任务"
        case "next7": return "今天起连续 7 天到期任务"
        case "overdue": return "所有早于今天的未完成任务"
        case "undated": return "未设置到期日的未完成任务"
        default: return ""
        }
    }

    private func setFilter(_ id: String, enabled: Bool) {
        let current = model.settings.filters
        let values: [String]
        if enabled {
            if current.contains(id) { return }
            values = current + [id]
        } else {
            guard current.count > 1 else { return }
            values = current.filter { $0 != id }
        }
        update {
            $0.filters = values
            if !values.contains(model.settings.defaultFilter) { $0.defaultFilter = values.first }
        }
    }
}
