import AppKit
import Combine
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
            (.appearance, ["主题", "强调色", "西文字体", "中文字体", "失焦淡出", "淡出前等待", "淡出用时", "失焦后整窗透明度", "全部"]),
            (.general, ["语言", "显示在 Dock", "显示在菜单栏", "开机启动", "悬停显示详情", "窗口大小", "保持展开", "自动收起", "收起等待时间", "窗口置顶", "分组", "标签"]),
            (.notifications, ["系统权限", "启用任务提醒", "提醒提示音", "悬浮球可见时仍发系统通知", "发送测试通知", "每日待办摘要", "摘要时间"]),
            (.filters, ["启动时打开", "筛选条显示方式", "筛选器", "恢复默认"]),
            (.menubar, ["显示内容", "统计范围", "分组", "轮播间隔", "左键点击", "右键点击"]),
            (.toolbar, ["日期筛选", "查看已完成", "日历", "颜色", "任务视图", "置顶窗口", "保持展开", "收起为悬浮球", "恢复默认"]),
            (.shortcuts, ["显示 / 收起窗口", "快速添加", "打开搜索", "打开任务视图", "新建任务", "新建同级任务", "换行", "完成 / 取消完成", "设为当前聚焦", "删除选中任务", "缩进", "移动焦点", "调整顺序", "撤销", "打开设置", "取消"]),
            (.mcp, ["启用本地 MCP", "客户端", "复制"]),
            (.data, ["数据库路径"]),
            (.about, ["版本", "更新", "自动检查更新", "自动安装更新"]),
        ]
        let moduleAliases: [SettingsModule: String] = [
            .appearance: "Appearance Apparence theme accent color colour 颜色主题 强调色 配色 色彩",
            .general: "General Général 通用",
            .notifications: "Notifications 通知 提醒 reminder alert sound digest 每日摘要 提示音",
            .filters: "Filters Filtres 筛选器",
            .menubar: "Menu bar Barre des menus 菜单栏",
            .toolbar: "Toolbar Barre d'outils 工具栏 常驻 悬停显示 隐藏 always hover hidden",
            .shortcuts: "Shortcuts Raccourcis 快捷键 应用快捷键 作用域 全局 仅 Dotist 不启用",
            .mcp: "MCP server client configuration 服务器 客户端 配置",
            .data: "Data Données database Finder 数据库",
            .about: "About À propos update 更新",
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
            keywords: ["颜色主题 分组颜色 group color colour", name],
            isGroupName: true
        )
    }

    private static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    private static let dictionary: [String: [String: String]] = {
        guard let url = AppResources.url(forResource: "locales", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: [String: String]].self, from: data)) ?? [:]
    }()

    private static func translations(_ title: String) -> [String] {
        dictionary.values.compactMap { $0[title] }
    }

    private static func aliases(_ title: String) -> [String] {
        switch title {
        case "强调色": return ["accent color colour couleur d'accentuation bamboo graphite system 竹绿 炭墨 跟随系统 强调"]
        case "西文字体": return ["字体 font fonts typography Google Fonts Atkinson Plus Jakarta Figtree Source Sans SF Pro 西文字体 按需下载"]
        case "中文字体": return ["字体 font fonts typography Google Fonts Noto Sans PingFang 思源黑体 苹方 中文字体 按需下载"]
        case "保持展开": return ["固定窗口 锁定 展开 keep expanded lock window"] + translations("固定窗口")
        case "失焦后整窗透明度": return ["transparency opacity alpha idle fade 淡出后的不透明度"] + translations("淡出后的不透明度")
        case "全部": return ["默认颜色 All default color colour 全部 颜色主题"]
        case "颜色": return ["Color Colour Couleur"]
        case "语言": return ["language locale langue English Français 简体中文 跟随系统"]
        case "主题": return ["system light dark theme thème 浅色 深色 跟随系统"]
        case "筛选器": return ["today tomorrow week next overdue undated done 今天 明天 本周 已逾期 无日期 已完成"]
        case "筛选条显示方式": return ["filter bar strip auto manual always 自动收起 手动收起 常驻显示"]
        case "客户端": return ["PopAgent Antigravity Codex mcp_config.json Stdio"]
        case "显示内容": return ["待办数量 数字 菜单栏数字 count badge icon 仅图标 下一个任务 轮播"] + translations("待办数量") + translations("仅图标")
        case "统计范围": return ["日期透视 日期范围 范围 scope filter today all 今天 全部 逾期"] + translations("日期透视")
        case "系统权限": return ["permission authorization 权限 系统设置"]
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

/// Tactile keycap pill group (`[["⌘", "N"], ["⌫"]]`) for Settings → Shortcuts.
@MainActor
final class SettingsKeycapGroupView: FlippedView {
    private var measuredSize: CGSize = .zero

    init(chords: [[String]], separator: String, language: String) {
        super.init(frame: .zero)
        var x: CGFloat = 0
        let h: CGFloat = 22
        for (chordIndex, chord) in chords.enumerated() {
            if chordIndex > 0 {
                let sep = NSTextField(labelWithString: separator)
                sep.font = DotistDesign.font(11, language: language)
                sep.textColor = DotistDesign.faint
                sep.sizeToFit()
                let sw = ceil(sep.bounds.width)
                let sh = ceil(sep.bounds.height)
                x += 4
                sep.frame = CGRect(x: x, y: (h - sh) / 2, width: sw, height: sh)
                addSubview(sep)
                x += sw + 4
            }
            for (keyIndex, token) in chord.enumerated() {
                if keyIndex > 0 { x += 3 }
                let cap = SettingsKeycapPillView(title: token, language: language)
                let cw = cap.intrinsicContentSize.width
                cap.frame = CGRect(x: x, y: 1, width: cw, height: 20)
                addSubview(cap)
                x += cw
            }
        }
        measuredSize = CGSize(width: x, height: h)
        frame = CGRect(x: 0, y: 0, width: x, height: h)
    }

    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize { measuredSize }
}

@MainActor
private final class SettingsKeycapPillView: NSView {
    private let label = NSTextField(labelWithString: "")
    private var pillWidth: CGFloat = 21

    init(title: String, language: String) {
        super.init(frame: .zero)
        wantsLayer = true
        label.stringValue = title
        label.font = DotistDesign.font(11, weight: .semibold, language: language)
        label.textColor = DotistDesign.ink
        label.alignment = .center
        label.sizeToFit()
        let textW = ceil(label.bounds.width)
        self.pillWidth = max(21, textW + 10)
        addSubview(label)
    }

    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize { NSSize(width: pillWidth, height: 20) }

    override func layout() {
        super.layout()
        let lh = ceil(label.bounds.height)
        label.frame = CGRect(x: 0, y: (bounds.height - lh) / 2, width: bounds.width, height: lh)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let pillRect = CGRect(x: 0.5, y: 1.0, width: max(1, bounds.width - 1.0), height: max(1, bounds.height - 1.5))
        let path = DotistContinuousPath.roundedRect(in: pillRect, cornerRadius: 5)

        ctx.saveGState()
        defer { ctx.restoreGState() }

        // Keycap bottom physical base rim
        let baseRect = pillRect.offsetBy(dx: 0, dy: -0.75)
        let basePath = DotistContinuousPath.roundedRect(in: baseRect, cornerRadius: 5)
        ctx.addPath(basePath)
        ctx.setFillColor((isDark ? NSColor.black.withAlphaComponent(0.42) : NSColor.black.withAlphaComponent(0.11)).cgColor)
        ctx.fillPath()

        // Keycap face
        let faceColor = isDark
            ? NSColor(white: 1.0, alpha: 0.11)
            : NSColor(srgbRed: 0.968, green: 0.968, blue: 0.976, alpha: 1.0)
        ctx.addPath(path)
        ctx.setFillColor(faceColor.cgColor)
        ctx.fillPath()

        // Hairline border
        let borderColor = isDark
            ? NSColor.white.withAlphaComponent(0.15)
            : NSColor.black.withAlphaComponent(0.13)
        ctx.addPath(path)
        ctx.setStrokeColor(borderColor.cgColor)
        ctx.setLineWidth(0.75)
        ctx.strokePath()
    }
}

/// Inline tabular download progress indicator for Settings → Appearance → Fonts.
@MainActor
final class FontDownloadStatusView: FlippedView {
    private let label = NSTextField(labelWithString: "")
    private let group: DownloadableFontSpec.Group
    private let formatText: (Int) -> String
    private var cancellable: AnyCancellable?

    init(group: DownloadableFontSpec.Group, language: String, formatText: @escaping (Int) -> String) {
        self.group = group
        self.formatText = formatText
        super.init(frame: CGRect(x: 0, y: 0, width: 88, height: 20))
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        label.textColor = DotistDesign.accent
        label.alignment = .right
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        cancellable = FontDownloadManager.shared.$activeProgress
            .receive(on: DispatchQueue.main)
            .sink { [weak self] progress in
                self?.apply(progress)
            }
        apply(FontDownloadManager.shared.activeProgress)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let lh = max(16, ceil(label.intrinsicContentSize.height))
        label.frame = CGRect(x: 0, y: (bounds.height - lh) / 2, width: bounds.width, height: lh)
    }

    private func apply(_ progress: [String: Double]) {
        if let entry = progress.first(where: { FontDownloadManager.spec(for: $0.key)?.group == group }) {
            let pct = min(99, max(1, Int((entry.value * 100).rounded())))
            label.stringValue = formatText(pct)
            isHidden = false
        } else {
            label.stringValue = ""
            isHidden = true
        }
    }
}

/// Live task typography specimen row inside Settings → Appearance → Fonts (Option A).
@MainActor
final class SettingsFontSpecimenRowView: FlippedView, SettingsAutoSizingRow {
    private let circleLayer = CAShapeLayer()
    private let titleView = OpticalTextView()
    private let timeView = OpticalTextView()
    private let dividerLayer = CALayer()
    private let showDivider: Bool

    init(sampleTitle: String, sampleTime: String, language: String, showDivider: Bool) {
        self.showDivider = showDivider
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        wantsLayer = true

        circleLayer.fillColor = NSColor.clear.cgColor
        circleLayer.lineWidth = 1.4
        layer?.addSublayer(circleLayer)

        titleView.configure(title: sampleTitle, size: 13.5, weight: .regular, serif: false, language: language, color: DotistDesign.ink)
        addSubview(titleView)

        timeView.monospacedDigits = true
        timeView.alignment = .right
        timeView.configure(title: sampleTime, size: 12, weight: .regular, serif: false, language: language, color: DotistDesign.faint)
        addSubview(timeView)

        if showDivider { layer?.addSublayer(dividerLayer) }
        setAccessibilityIdentifier("settings-font-specimen")
        updateColors()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        DotistMotion.disableActions {
            layer?.backgroundColor = (isDark ? NSColor.white.withAlphaComponent(0.025) : NSColor.black.withAlphaComponent(0.02)).cgColor
            circleLayer.strokeColor = DotistDesign.resolve(DotistDesign.checkStroke, in: effectiveAppearance)
            dividerLayer.backgroundColor = DotistDesign.resolve(DotistDesign.rule, in: effectiveAppearance)
        }
    }

    @discardableResult
    func layoutToWidth(_ width: CGFloat) -> CGFloat {
        let h: CGFloat = 44
        frame = CGRect(x: 0, y: frame.minY, width: width, height: h)
        let circleSize: CGFloat = 15
        let circleRect = CGRect(x: 14, y: (h - circleSize) / 2, width: circleSize, height: circleSize)
        DotistMotion.disableActions {
            circleLayer.frame = bounds
            circleLayer.path = CGPath(ellipseIn: circleRect, transform: nil)
            if showDivider {
                dividerLayer.frame = CGRect(x: 14, y: h - 0.5, width: max(0, width - 28), height: 0.5)
            }
        }
        let timeW = min(120, ceil(timeView.intrinsicContentSize.width) + 4)
        let timeH = max(18, ceil(timeView.intrinsicContentSize.height))
        timeView.frame = CGRect(x: max(140, width - 14 - timeW), y: (h - timeH) / 2, width: timeW, height: timeH)

        let titleX: CGFloat = 38
        let titleMaxW = max(60, timeView.frame.minX - titleX - 10)
        let titleH = max(20, ceil(titleView.intrinsicContentSize.height))
        titleView.frame = CGRect(x: titleX, y: (h - titleH) / 2, width: titleMaxW, height: titleH)
        return h
    }
}
