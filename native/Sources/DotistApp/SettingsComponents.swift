import AppKit
import DotistCore
import QuartzCore

/// The navigation and search registry share the same stable section identifiers.
enum SettingsModule: String, CaseIterable, Identifiable {
    case appearance, general, notifications, filters, menubar, toolbar, shortcuts, mcp, data, about
    var id: String { rawValue }
    var iconResourceName: String { "settings-" + rawValue }
    var title: String {
        switch self {
        case .appearance: return "外观"
        case .general: return "通用"
        case .notifications: return "通知"
        case .filters: return "筛选器"
        case .menubar: return "菜单栏"
        case .toolbar: return "工具栏"
        case .shortcuts: return "快捷键"
        case .mcp: return "MCP"
        case .data: return "数据"
        case .about: return "关于"
        }
    }
}

struct SettingsSearchEntry: Identifiable, Equatable {
    let module: SettingsModule
    let title: String
    let target: String
    let keywords: [String]
    var isGroupName = false
    var id: String { target }

    static func rowID(_ module: SettingsModule, _ title: String) -> String { module.rawValue + "." + title }
}

/// Foundation-only matching: every token must occur in a title, translation,
/// module name or keyword. No model, UI host or active interface language needed.
enum SettingsSearchIndex {
    static let entries: [SettingsSearchEntry] = {
        let rows: [(SettingsModule, [String])] = [
            (.appearance, ["主题", "玻璃材质", "字体", "西文衬线", "西文无衬线", "中文衬线", "中文无衬线", "恢复默认字体", "失焦淡出", "淡出前等待", "淡出用时", "失焦后整窗透明度", "全部", "分组便签背景透明度", "便签入场预览"]),
            (.general, ["语言", "显示在 Dock", "显示在菜单栏", "开机启动", "悬停显示详情", "窗口大小", "保持展开", "自动收起", "收起等待时间", "窗口置顶", "分组", "标签"]),
            (.notifications, ["系统权限", "启用任务提醒", "提醒提示音", "悬浮球可见时仍发系统通知", "发送测试通知", "每日待办摘要", "摘要时间"]),
            (.filters, ["启动时打开", "筛选器"]),
            (.menubar, ["显示内容", "统计范围", "分组", "轮播间隔", "左键点击", "右键点击"]),
            (.toolbar, ["颜色", "任务视图", "置顶窗口", "保持展开", "收起为悬浮球", "恢复默认"]),
            (.shortcuts, ["移动焦点", "调整顺序", "缩进", "新建同级任务", "换行", "取消", "完成 / 取消完成", "显示 / 收起窗口", "快速添加", "打开搜索", "打开任务视图", "打开设置"]),
            (.mcp, ["启用本地 MCP", "客户端", "复制"]),
            (.data, ["数据库路径"]),
            (.about, ["版本", "更新", "自动检查更新", "自动安装更新"]),
        ]
        let moduleAliases: [SettingsModule: String] = [
            .appearance: "Appearance 外觀 外観 theme color colour 颜色主题 カラー 配色 色彩 顏色主題",
            .general: "General 一般 通用",
            .notifications: "Notifications Mitteilungen Benachrichtigungen 通知 提醒 reminder alert sound digest 每日摘要 提示音",
            .filters: "Filters フィルター 篩選器",
            .menubar: "Menu bar メニューバー 選單列",
            .toolbar: "Toolbar ツールバー 工具列 常驻 悬停显示 隐藏 常駐 懸停顯示 隱藏 always hover hidden 順序 並べ替え",
            .shortcuts: "Shortcuts キーボード ショートカット 快捷鍵 应用快捷键 作用域 全局 仅 Dotist 不启用",
            .mcp: "MCP server client configuration 服务器 伺服器 サーバー クライアント 配置 設定",
            .data: "Data データ 資料 database Finder 数据库 資料庫 データベース",
            .about: "About このアプリについて 關於 update アップデート 更新",
        ]
        return rows.flatMap { module, titles in
            titles.map { title in
                SettingsSearchEntry(
                    module: module,
                    title: title,
                    target: SettingsSearchEntry.rowID(module, title),
                    keywords: [module.title, moduleAliases[module] ?? ""] + translations(title) + translations(module.title) + aliases(title)
                )
            }
        }
    }()

    static func matches(_ query: String, in entries: [SettingsSearchEntry] = Self.entries) -> [SettingsSearchEntry] {
        let tokens = normalized(query).split(whereSeparator: \.isWhitespace)
        guard !tokens.isEmpty else { return [] }
        return entries.filter { entry in
            let text = normalized(([entry.title] + entry.keywords).joined(separator: " "))
            return tokens.allSatisfy { text.contains($0) }
        }
    }

    static func groupEntry(id: String, name: String) -> SettingsSearchEntry {
        SettingsSearchEntry(
            module: .appearance,
            title: name,
            target: "appearance.color-" + id,
            keywords: ["颜色主题 分组颜色 group color colour カラー グループの色 顏色主題 群組顏色", name],
            isGroupName: true
        )
    }

    private static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    private static let dictionaries: [[String: [String: String]]] = ["locales", "native-locales"].compactMap { name in
        guard let url = AppResources.url(forResource: name, withExtension: "json"), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([String: [String: String]].self, from: data)
    }

    private static func translations(_ title: String) -> [String] {
        dictionaries.flatMap { dictionary in dictionary.values.compactMap { $0[title] } }
    }

    private static func aliases(_ title: String) -> [String] {
        switch title {
        case "玻璃材质": return ["glass material preset clear regular adaptive frost opacity transparency 玻璃预设 主面板材质 清透 清透水滴 柔和 柔和自适应 磨砂 透明程度 不透明度 透過率"] + translations("主面板材质") + translations("清透水滴") + translations("柔和自适应")
        case "保持展开": return ["固定窗口 锁定 展开 keep expanded lock window"] + translations("固定窗口")
        case "分组便签背景透明度": return ["transparency opacity alpha group tab 分组便签不透明度"] + translations("分组便签不透明度")
        case "失焦后整窗透明度": return ["transparency opacity alpha idle fade 淡出后的不透明度"] + translations("淡出后的不透明度")
        case "字体": return ["Fonts Typeface フォント 字型 字體"]
        case "西文衬线": return ["Fonts Latin serif 西文襯線 欧文セリフ Newsreader Source Serif Brygada 1918 PT Serif Playfair Display Zodiak Gambarino New York 系统 系統 システム system"]
        case "西文无衬线": return ["Fonts Latin sans serif 西文無襯線 欧文サンセリフ Atkinson Hyperlegible Next Source Sans Figtree Rubik Work Sans Public Sans Quicksand Plus Jakarta Sans Switzer Satoshi SF Pro 系统 系統 システム system"]
        case "中文衬线": return ["Fonts CJK serif 中文襯線 CJKセリフ 思源宋体 思源宋體 Noto Serif Chiron Sung HK 昭源宋体 昭源宋體 Songti 系统 系統 システム system"]
        case "中文无衬线": return ["Fonts CJK sans serif 中文無襯線 CJKサンセリフ 思源黑体 思源黑體 Noto Sans PingFang 苹方 蘋方 系统 系統 システム system"]
        case "恢复默认字体": return ["Restore default fonts フォントを初期設定に戻す 恢復預設字體"]
        case "全部": return ["默认颜色 預設顏色 デフォルトカラー All default color colour 全部 颜色主题 顏色主題 カラーテーマ"]
        case "颜色": return ["Color Colour カラー 顏色"]
        case "语言": return ["language locale 言語 語言 English Français Deutsch 简体中文 繁體中文 跟随系统 跟隨系統"]
        case "主题": return ["system light dark 浅色 深色 ライト ダーク 淺色 跟随系统"]
        case "筛选器": return ["today tomorrow week next overdue undated done 今天 明天 本周 已逾期 无日期 已完成 今日 明日 今週 期限切れ 日付なし 完了 今天 明天 本週 已逾期 無日期 已完成"]
        case "显示内容": return ["待办数量 数字 菜单栏数字 count badge icon 仅图标 下一个任务 轮播"] + translations("待办数量") + translations("仅图标")
        case "统计范围": return ["日期透视 日期范围 范围 scope filter today all 今天 全部 逾期"] + translations("日期透视")
        case "系统权限": return ["permission authorization 权限 授權 系统设置"]
        case "启用任务提醒": return ["reminder notification alert 任务提醒 通知 开关"]
        case "提醒提示音": return ["sound chime audio 声音 音效 提示音"]
        case "悬浮球可见时仍发系统通知": return ["floating bubble banner duplicate 悬浮球 系统通知 横幅"]
        case "发送测试通知": return ["test notification preview 测试 通知 提醒"]
        case "每日待办摘要": return ["daily digest summary 每日摘要 今日待办"]
        case "摘要时间": return ["daily digest time schedule 摘要时间 提醒时间"]
        default: return []
        }
    }
}

extension DotistFontRole {
    static let restoreDefaultsTitle = "恢复默认字体"
    static let previewText = "Aa 全部 work"
    var title: String {
        switch self {
        case .serifLatin: return "西文衬线"
        case .sansLatin: return "西文无衬线"
        case .serifCjk: return "中文衬线"
        case .sansCjk: return "中文无衬线"
        }
    }
    var isSerif: Bool { self == .serifLatin || self == .serifCjk }
    func value(in settings: DotistSettings) -> String {
        switch self {
        case .serifLatin: return settings.fontPreferences.serifLatin
        case .sansLatin: return settings.fontPreferences.sansLatin
        case .serifCjk: return settings.fontPreferences.serifCjk
        case .sansCjk: return settings.fontPreferences.sansCjk
        }
    }
    func set(_ value: String, in patch: inout DotistSettingsPatch) {
        switch self {
        case .serifLatin: patch.fontSerifLatin = value
        case .sansLatin: patch.fontSansLatin = value
        case .serifCjk: patch.fontSerifCjk = value
        case .sansCjk: patch.fontSansCjk = value
        }
    }
    func label(_ value: String) -> String {
        switch value {
        case "switzer": return "Switzer"
        case "satoshi": return "Satoshi"
        case "zodiak": return "Zodiak"
        case "gambarino": return "Gambarino"
        case "brygada-1918": return "Brygada 1918"
        case "pt-serif": return "PT Serif"
        case "playfair-display": return "Playfair Display"
        case "figtree": return "Figtree"
        case "rubik": return "Rubik"
        case "work-sans": return "Work Sans"
        case "public-sans": return "Public Sans"
        case "quicksand": return "Quicksand"
        case "plus-jakarta-sans": return "Plus Jakarta Sans"
        case "newsreader": return "Newsreader"
        case "atkinson-next": return "Atkinson Hyperlegible Next"
        case "source-serif-4": return "Source Serif 4"
        case "source-sans-3": return "Source Sans 3"
        case "noto-serif": return "思源宋体"
        case "noto-sans": return "思源黑体"
        case "chiron-sung-hk": return "昭源宋体"
        default: return "系统"
        }
    }
}

struct SettingsFontOption {
    let id: String
    let title: String
    let available: Bool
    let explanation: String?
}

enum SettingsFontAvailability {
    static func message(language: String) -> String {
        if language.hasPrefix("zh-TW") || language.hasPrefix("zh-HK") || language.hasPrefix("zh-Hant") { return "未安裝，需先在本機安裝" }
        if language.hasPrefix("zh") { return "未安装，需先在本机安装" }
        if language.hasPrefix("ja") { return "未インストール（ローカルに必要）" }
        if language.hasPrefix("fr") { return "Non installée sur cet appareil" }
        if language.hasPrefix("de") { return "Lokal nicht installiert" }
        return "Not installed locally"
    }
    static func status(language: String) -> String {
        if language.hasPrefix("zh-TW") || language.hasPrefix("zh-HK") || language.hasPrefix("zh-Hant") { return "未安裝" }
        if language.hasPrefix("zh") { return "未安装" }
        if language.hasPrefix("ja") { return "未インストール" }
        if language.hasPrefix("fr") { return "Non installée" }
        if language.hasPrefix("de") { return "Nicht installiert" }
        return "Not installed"
    }
    static func options(
        role: DotistFontRole,
        language: String,
        translate: (String) -> String = { $0 },
        check: (String) -> Bool = { DotistDesign.familyFont($0, size: 13, weight: .regular) != nil }
    ) -> [SettingsFontOption] {
        role.choices.map { id in
            let available = DotistDesign.localFontAvailable(id, check: check)
            return SettingsFontOption(
                id: id,
                title: translate(role.label(id)) + (available ? "" : " — " + status(language: language)),
                available: available,
                explanation: available ? nil : message(language: language)
            )
        }
    }
}

// MARK: - Pure AppKit Settings Form Components

/// Grouped card container matching macOS Settings form aesthetics (10pt continuous radius, surface fill, hairline border).
@MainActor
final class SettingsGroupView: FlippedView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let cardView = FlippedView()
    private let footerLabel = NSTextField(wrappingLabelWithString: "")
    private let rows: [NSView]
    private let hasFooter: Bool

    init(title: String, footer: String = "", language: String, emphasized: Bool = false, rows: [NSView]) {
        self.rows = rows
        self.hasFooter = !footer.isEmpty
        super.init(frame: .zero)

        titleLabel.stringValue = title
        titleLabel.font = DotistDesign.font(12, weight: .semibold, language: language)
        titleLabel.textColor = emphasized ? DotistDesign.accent : DotistDesign.muted
        addSubview(titleLabel)

        cardView.wantsLayer = true
        cardView.layer?.cornerRadius = 10
        cardView.layer?.cornerCurve = .continuous
        cardView.layer?.borderWidth = 0.5
        cardView.layer?.masksToBounds = true
        for row in rows {
            cardView.addSubview(row)
        }
        addSubview(cardView)

        if hasFooter {
            footerLabel.stringValue = footer
            footerLabel.font = DotistDesign.font(12, language: language)
            footerLabel.textColor = DotistDesign.muted
            addSubview(footerLabel)
        }
        updateColors()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        DotistMotion.disableActions {
            cardView.layer?.backgroundColor = DotistDesign.resolve(DotistDesign.surface, in: effectiveAppearance)
            cardView.layer?.borderColor = DotistDesign.resolve(DotistDesign.rule, in: effectiveAppearance)
        }
    }

    @discardableResult
    func layoutToWidth(_ width: CGFloat) -> CGFloat {
        var y: CGFloat = 0
        titleLabel.sizeToFit()
        let titleH = ceil(titleLabel.bounds.height)
        titleLabel.frame = CGRect(x: 12, y: y, width: max(0, width - 24), height: titleH)
        y += titleH + 7

        var cardY: CGFloat = 0
        for row in rows {
            if let formRow = row as? SettingsFormRowView {
                let h = formRow.layoutToWidth(width)
                formRow.frame = CGRect(x: 0, y: cardY, width: width, height: h)
                cardY += h
            } else if let sizing = row as? SettingsAutoSizingRow {
                let h = sizing.layoutToWidth(width)
                row.frame = CGRect(x: 0, y: cardY, width: width, height: h)
                cardY += h
            } else {
                let h = max(44, row.frame.height)
                row.frame = CGRect(x: 0, y: cardY, width: width, height: h)
                cardY += h
            }
        }
        cardView.frame = CGRect(x: 0, y: y, width: width, height: cardY)
        y += cardY

        if hasFooter {
            y += 7
            let maxW = max(0, width - 24)
            footerLabel.preferredMaxLayoutWidth = maxW
            let fSize = footerLabel.sizeThatFits(NSSize(width: maxW, height: .greatestFiniteMagnitude))
            footerLabel.frame = CGRect(x: 12, y: y, width: maxW, height: ceil(fSize.height))
            y += ceil(fSize.height)
        }

        frame = CGRect(x: 0, y: 0, width: width, height: y)
        return y
    }
}

@MainActor
protocol SettingsAutoSizingRow: AnyObject {
    @discardableResult func layoutToWidth(_ width: CGFloat) -> CGFloat
}

/// Standard settings row with optical label on the left, controls on the right (or stacked when narrow/requested),
/// and a bottom hairline separator inset by 14pt.
@MainActor
final class SettingsFormRowView: FlippedView, SettingsAutoSizingRow {
    private let labelView = OpticalTextView()
    private let controls: [NSView]
    private let stacked: Bool
    private let showDivider: Bool
    private let dividerLayer = CALayer()
    private var controlWidths: [CGFloat]

    init(
        title: String,
        language: String,
        emphasized: Bool = false,
        serif: Bool = false,
        stacked: Bool = false,
        showDivider: Bool = true,
        controls: [NSView]
    ) {
        self.controls = controls
        self.stacked = stacked
        self.showDivider = showDivider
        self.controlWidths = controls.map { view in
            view.frame.width > 0 ? view.frame.width : max(24, ceil(view.intrinsicContentSize.width))
        }
        super.init(frame: .zero)
        wantsLayer = true

        labelView.configure(
            title: title,
            size: 13,
            weight: emphasized ? .semibold : .regular,
            serif: serif,
            language: language,
            color: emphasized ? DotistDesign.accent : DotistDesign.ink
        )
        addSubview(labelView)
        for c in controls { addSubview(c) }
        if showDivider { layer?.addSublayer(dividerLayer) }
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateDivider()
    }

    private func updateDivider() {
        guard showDivider else { return }
        DotistMotion.disableActions {
            dividerLayer.backgroundColor = DotistDesign.resolve(DotistDesign.rule, in: effectiveAppearance)
            dividerLayer.frame = CGRect(x: 14, y: bounds.height - 0.5, width: max(0, bounds.width - 14), height: 0.5)
        }
    }

    @discardableResult
    func layoutToWidth(_ width: CGFloat) -> CGFloat {
        let padX: CGFloat = 14
        let padY: CGFloat = 6
        let innerW = max(0, width - padX * 2)

        let labelSize = labelView.intrinsicContentSize
        let lw = ceil(labelSize.width)
        let lh = max(20, ceil(labelSize.height))

        let spacing: CGFloat = 8
        let totalControlsW = controlWidths.reduce(0, +) + CGFloat(max(0, controls.count - 1)) * spacing
        let maxControlH = controls.map { max(22, $0.frame.height > 0 ? $0.frame.height : ceil($0.intrinsicContentSize.height)) }.max() ?? 24

        let useVertical = stacked || (lw + 12 + totalControlsW > innerW)
        let rowH: CGFloat

        if useVertical {
            labelView.frame = CGRect(x: padX, y: padY + 4, width: min(innerW, lw), height: lh)
            let ctrlY = labelView.frame.maxY + 8
            var cx = width - padX - min(innerW, totalControlsW)
            for (idx, c) in controls.enumerated() {
                let cw = controlWidths[idx]
                let ch = max(22, c.frame.height > 0 ? c.frame.height : ceil(c.intrinsicContentSize.height))
                c.frame = CGRect(x: cx, y: ctrlY + (maxControlH - ch) / 2, width: cw, height: ch)
                cx += cw + spacing
            }
            rowH = max(44, ctrlY + maxControlH + padY + 2)
        } else {
            rowH = max(44, max(lh, maxControlH) + padY * 2)
            labelView.frame = CGRect(x: padX, y: (rowH - lh) / 2, width: lw, height: lh)
            var cx = width - padX - totalControlsW
            for (idx, c) in controls.enumerated() {
                let cw = controlWidths[idx]
                let ch = max(22, c.frame.height > 0 ? c.frame.height : ceil(c.intrinsicContentSize.height))
                c.frame = CGRect(x: cx, y: (rowH - ch) / 2, width: cw, height: ch)
                cx += cw + spacing
            }
        }

        frame = CGRect(x: 0, y: 0, width: width, height: rowH)
        updateDivider()
        return rowH
    }
}

/// Pure AppKit settings segmented control reusing `FocusSegmentedControl`.
typealias SettingsSegmentedControl = FocusSegmentedControl

extension FocusSegmentedControl {
    convenience init(
        options: [(String, String)],
        selection: String,
        label: String,
        language: String,
        width: CGFloat = 244,
        onSelect: @escaping (String) -> Void
    ) {
        self.init(
            options: options,
            selection: selection,
            label: label,
            controlSize: .small,
            font: DotistDesign.nativeFont(12, language: language),
            onChange: onSelect
        )
        frame = NSRect(x: 0, y: 0, width: width, height: 24)
    }
}

/// Native popup button with optically-centered title cell and shared column width.
@MainActor
final class SettingsFontPopupButton: NSPopUpButton {
    static let previewWidth: CGFloat = 110
    static let columnWidth: CGFloat = 244

    private var options: [SettingsFontOption] = []
    var onSelect: ((String) -> Void)?

    convenience init(
        options: [SettingsFontOption],
        selection: String,
        label: String,
        onSelect: @escaping (String) -> Void
    ) {
        self.init(frame: NSRect(x: 0, y: 0, width: Self.columnWidth, height: 28), pullsDown: false)
        self.onSelect = onSelect
        cell = SettingsFontPickerCell(textCell: "", pullsDown: false)
        controlSize = .small
        font = .systemFont(ofSize: 13)
        alignment = .left
        lineBreakMode = .byTruncatingTail
        target = self
        action = #selector(selectionChanged(_:))
        configure(options: options, selection: selection, label: label)
    }

    func configure(options: [SettingsFontOption], selection: String, label: String) {
        self.options = options
        let titles = options.map(\.title)
        if itemTitles != titles {
            removeAllItems()
            addItems(withTitles: titles)
        }
        menu?.autoenablesItems = false
        selectItem(at: options.firstIndex { $0.id == selection } ?? 0)
        for (index, option) in options.enumerated() {
            item(at: index)?.isEnabled = option.available
            item(at: index)?.toolTip = option.explanation
        }
        toolTip = options.first(where: { $0.id == selection && !$0.available })?.explanation
        setAccessibilityLabel(label)
    }

    @objc private func selectionChanged(_ sender: NSPopUpButton) {
        guard options.indices.contains(sender.indexOfSelectedItem),
              options[sender.indexOfSelectedItem].available else { return }
        onSelect?(options[sender.indexOfSelectedItem].id)
    }
}

/// The popup still owns its bezel, menu, focus, selection and AX value. Its
/// title cell centers the final native glyph run, including descenders, within
/// the common row axis rather than centering the font's line rectangle.
private final class SettingsFontPickerCell: NSPopUpButtonCell {
    private var rasterKey = ""
    private var raster: GroupHeaderInkView.InkRaster?

    override func drawTitle(_ title: NSAttributedString, withFrame frame: NSRect, in controlView: NSView) -> NSRect {
        let scale = controlView.window?.backingScaleFactor ?? 1
        let key = "\(title)|\(controlView.effectiveAppearance.name)|\(scale)"
        if key != rasterKey {
            rasterKey = key
            controlView.effectiveAppearance.performAsCurrentDrawingAppearance {
                raster = GroupHeaderInkView.inkImage(
                    size: title.size(),
                    scale: scale,
                    colorSpace: controlView.window?.colorSpace ?? .sRGB
                ) { title.draw(at: $0) }
            }
        }
        guard let raster else { return super.drawTitle(title, withFrame: frame, in: controlView) }
        let inkCenter = controlView.isFlipped ? raster.size.height - raster.alignmentRect.midY : raster.alignmentRect.midY
        let rect = CGRect(
            x: frame.minX - raster.alignmentRect.minX,
            y: ((controlView.bounds.midY - inkCenter) * scale).rounded() / scale,
            width: raster.size.width,
            height: raster.size.height
        )
        NSImage(cgImage: raster.image, size: raster.size).draw(
            in: rect,
            from: .zero,
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: true,
            hints: nil
        )
        return rect
    }
}
