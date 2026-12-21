import AppKit
import Combine
import DotistCore
import QuartzCore

/// Pure AppKit MCP settings module with native switch, Core Animation status indicator,
/// client selector, and copyable configuration snippet.
@MainActor
final class MCPSettingsView: FlippedView {
    let model: AppModel
    let service: MCPService
    var emphasized: String?
    var onRegisterAnchors: (([String: NSView]) -> Void)?
    var onSelectClient: ((String) -> Void)?

    private var client = "codex"
    private var copied = false
    private var cancellables: Set<AnyCancellable> = []
    private var lastWidth: CGFloat = 0

    init(model: AppModel, service: MCPService, emphasized: String? = nil, selectedClient: String = "codex", onSelectClient: ((String) -> Void)? = nil) {
        self.model = model
        self.service = service
        self.emphasized = emphasized
        self.client = selectedClient
        self.onSelectClient = onSelectClient
        super.init(frame: .zero)

        service.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.lastWidth > 0 else { return }
                _ = self.layoutToWidth(self.lastWidth)
            }
            .store(in: &cancellables)
    }

    required init?(coder: NSCoder) { nil }

    private var configuration: String {
        let executable = Bundle.main.executableURL?.path ?? ""
        let data = Bundle.main.bundleIdentifier == "dev.codex.dotist-native-qa"
            ? ProcessInfo.processInfo.environment["DOTIST_DATA_DIR"]
            : nil
        if client == "json" {
            var entry: [String: Any] = ["command": executable, "args": ["--mcp"]]
            if let data { entry["env"] = ["DOTIST_DATA_DIR": data] }
            let value = ["mcpServers": ["dotist": entry]]
            return (try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]))
                .map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
        func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let environment = data.map { " \(client == "codex" ? "--env" : "-e") " + quote("DOTIST_DATA_DIR=" + $0) } ?? ""
        return client + " mcp add dotist" + environment + " -- " + quote(executable) + " --mcp"
    }

    @discardableResult
    func layoutToWidth(_ width: CGFloat) -> CGFloat {
        lastWidth = width
        subviews.forEach { $0.removeFromSuperview() }
        var anchors: [String: NSView] = [:]

        // Group 1: MCP Server
        let enableSwitch = NSSwitch()
        enableSwitch.controlSize = .small
        enableSwitch.state = model.settings.mcpEnabled ? .on : .off
        enableSwitch.target = self
        enableSwitch.action = #selector(toggleMCP(_:))
        enableSwitch.setAccessibilityLabel(model.text("启用本地 MCP"))
        enableSwitch.setAccessibilityIdentifier("settings-mcp-enabled")
        let intrinsic = enableSwitch.intrinsicContentSize
        enableSwitch.frame = CGRect(
            x: 0,
            y: 0,
            width: intrinsic.width > 0 ? ceil(intrinsic.width) : 32,
            height: intrinsic.height > 0 ? ceil(intrinsic.height) : 20
        )

        let enableRow = SettingsFormRowView(
            title: model.text("启用本地 MCP"),
            language: model.language,
            emphasized: emphasized == "mcp.启用本地 MCP",
            controls: [enableSwitch]
        )
        anchors["mcp.启用本地 MCP"] = enableRow

        let statusRow = MCPStatusRowView(model: model, service: service)
        var group1Rows: [NSView] = [enableRow, statusRow]

        if let error = service.error {
            group1Rows.append(MCPErrorRowView(text: error, language: model.language))
        }

        let group1 = SettingsGroupView(
            title: model.text("MCP"),
            footer: model.text("客户端通过本机连接读取和修改任务。修改会即时显示，普通操作不会抢走键盘焦点。"),
            language: model.language,
            rows: group1Rows
        )

        // Group 2: Client configuration
        let clientPicker = SettingsSegmentedControl(
            options: [("codex", "Codex"), ("claude", "Claude Code"), ("json", model.text("其他客户端"))],
            selection: client,
            label: model.text("客户端"),
            language: model.language,
            width: 280
        ) { [weak self] selected in
            guard let self else { return }
            self.client = selected
            self.copied = false
            self.onSelectClient?(selected)
            _ = self.layoutToWidth(self.lastWidth)
        }
        clientPicker.setAccessibilityIdentifier("settings-mcp-client")

        let clientRow = SettingsFormRowView(
            title: model.text("客户端"),
            language: model.language,
            emphasized: emphasized == "mcp.客户端",
            controls: [clientPicker]
        )
        anchors["mcp.客户端"] = clientRow

        let snippetRow = MCPConfigSnippetRowView(
            instruction: model.text(client == "json" ? "将配置加入客户端的 MCP 设置。" : "复制命令，在终端执行后重新连接客户端。"),
            configuration: configuration,
            language: model.language
        )

        let copyButton = NSButton(title: model.text(copied ? "已复制" : "复制"), target: self, action: #selector(copyConfig))
        copyButton.bezelStyle = .rounded
        copyButton.controlSize = .small
        copyButton.setAccessibilityIdentifier("settings-mcp-copy")
        copyButton.setAccessibilityLabel(
            model.text(client == "json" ? "复制客户端配置" : client == "codex" ? "复制 Codex 添加命令" : "复制 Claude Code 添加命令")
        )
        copyButton.sizeToFit()
        copyButton.frame.size.height = 24

        let copyRow = SettingsFormRowView(
            title: model.text("复制"),
            language: model.language,
            emphasized: emphasized == "mcp.复制",
            showDivider: false,
            controls: [copyButton]
        )
        anchors["mcp.复制"] = copyRow

        let group2 = SettingsGroupView(
            title: model.text("客户端"),
            footer: model.text("支持批量添加、搜索、日期与状态调整、分组管理和删除恢复。"),
            language: model.language,
            rows: [clientRow, snippetRow, copyRow]
        )

        var y: CGFloat = 0
        let h1 = group1.layoutToWidth(width)
        group1.frame = CGRect(x: 0, y: y, width: width, height: h1)
        addSubview(group1)
        y += h1 + 22

        let h2 = group2.layoutToWidth(width)
        group2.frame = CGRect(x: 0, y: y, width: width, height: h2)
        addSubview(group2)
        y += h2

        frame = CGRect(x: 0, y: 0, width: width, height: y)
        onRegisterAnchors?(anchors)
        return y
    }

    @objc private func toggleMCP(_ sender: NSSwitch) {
        var patch = DotistSettingsPatch()
        patch.mcpEnabled = sender.state == .on
        model.updateSettings(patch)
    }

    @objc private func copyConfig() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(configuration, forType: .string)
        copied = true
        if lastWidth > 0 { _ = layoutToWidth(lastWidth) }
    }
}

@MainActor
private final class MCPStatusRowView: FlippedView, SettingsAutoSizingRow {
    private let pulseView: MCPMicroMatrixPulseView?
    private let statusLabel = NSTextField(labelWithString: "")
    private let connectionsLabel = NSTextField(labelWithString: "")
    private let railView: SyncLightRailView?

    init(model: AppModel, service: MCPService) {
        self.pulseView = service.running ? MCPMicroMatrixPulseView() : nil
        self.railView = (service.running || service.starting) ? SyncLightRailView(active: service.starting || service.connections > 0) : nil
        super.init(frame: .zero)

        if let railView { addSubview(railView) }
        if let pulseView { addSubview(pulseView) }

        statusLabel.stringValue = model.text(service.running ? "运行中" : service.starting ? "启动中…" : "已停止")
        statusLabel.font = DotistDesign.font(12, language: model.language)
        statusLabel.textColor = DotistDesign.muted
        addSubview(statusLabel)

        if service.running {
            connectionsLabel.stringValue = model.text("已连接 {n} 个客户端").replacingOccurrences(of: "{n}", with: "\(service.connections)")
            connectionsLabel.font = DotistDesign.font(12, language: model.language)
            connectionsLabel.textColor = DotistDesign.muted
            connectionsLabel.alignment = .right
            addSubview(connectionsLabel)
        }
    }

    required init?(coder: NSCoder) { nil }

    @discardableResult
    func layoutToWidth(_ width: CGFloat) -> CGFloat {
        let h: CGFloat = 44
        railView?.frame = CGRect(x: 0, y: 0, width: width, height: 1.5)
        var x: CGFloat = 14
        if let pulseView {
            let pw: CGFloat = 19
            let ph: CGFloat = 11
            pulseView.frame = CGRect(x: x, y: (h - ph) / 2, width: pw, height: ph)
            x += pw + 8
        }
        statusLabel.sizeToFit()
        let sh = ceil(statusLabel.bounds.height)
        statusLabel.frame = CGRect(x: x, y: (h - sh) / 2, width: ceil(statusLabel.bounds.width), height: sh)

        if connectionsLabel.superview != nil {
            connectionsLabel.sizeToFit()
            let cw = ceil(connectionsLabel.bounds.width)
            let ch = ceil(connectionsLabel.bounds.height)
            connectionsLabel.frame = CGRect(x: width - 14 - cw, y: (h - ch) / 2, width: cw, height: ch)
        }
        frame = CGRect(x: 0, y: 0, width: width, height: h)
        return h
    }
}

@MainActor
private final class MCPErrorRowView: FlippedView, SettingsAutoSizingRow {
    private let label = NSTextField(wrappingLabelWithString: "")

    init(text: String, language: String) {
        super.init(frame: .zero)
        label.stringValue = text
        label.font = DotistDesign.font(12, language: language)
        label.textColor = DotistDesign.danger
        addSubview(label)
    }

    required init?(coder: NSCoder) { nil }

    @discardableResult
    func layoutToWidth(_ width: CGFloat) -> CGFloat {
        let maxW = max(0, width - 28)
        label.preferredMaxLayoutWidth = maxW
        let sz = label.sizeThatFits(NSSize(width: maxW, height: .greatestFiniteMagnitude))
        label.frame = CGRect(x: 14, y: 14, width: maxW, height: ceil(sz.height))
        let h = ceil(sz.height) + 28
        frame = CGRect(x: 0, y: 0, width: width, height: h)
        return h
    }
}

@MainActor
private final class MCPConfigSnippetRowView: FlippedView, SettingsAutoSizingRow {
    private let instructionLabel = NSTextField(wrappingLabelWithString: "")
    private let configLabel = NSTextField(wrappingLabelWithString: "")
    private let dividerLayer = CALayer()

    init(instruction: String, configuration: String, language: String) {
        super.init(frame: .zero)
        wantsLayer = true

        instructionLabel.stringValue = instruction
        instructionLabel.font = DotistDesign.font(12, language: language)
        instructionLabel.textColor = DotistDesign.muted
        addSubview(instructionLabel)

        configLabel.stringValue = configuration
        configLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        configLabel.textColor = DotistDesign.ink
        configLabel.isSelectable = true
        configLabel.setAccessibilityIdentifier("settings-mcp-configuration")
        addSubview(configLabel)

        layer?.addSublayer(dividerLayer)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        DotistMotion.disableActions {
            dividerLayer.backgroundColor = DotistDesign.resolve(DotistDesign.rule, in: effectiveAppearance)
        }
    }

    @discardableResult
    func layoutToWidth(_ width: CGFloat) -> CGFloat {
        let maxW = max(0, width - 28)
        var y: CGFloat = 14
        instructionLabel.preferredMaxLayoutWidth = maxW
        let iSize = instructionLabel.sizeThatFits(NSSize(width: maxW, height: .greatestFiniteMagnitude))
        instructionLabel.frame = CGRect(x: 14, y: y, width: maxW, height: ceil(iSize.height))
        y += ceil(iSize.height) + 12

        configLabel.preferredMaxLayoutWidth = maxW
        let cSize = configLabel.sizeThatFits(NSSize(width: maxW, height: .greatestFiniteMagnitude))
        configLabel.frame = CGRect(x: 14, y: y, width: maxW, height: ceil(cSize.height))
        y += ceil(cSize.height) + 14

        frame = CGRect(x: 0, y: 0, width: width, height: y)
        DotistMotion.disableActions {
            dividerLayer.backgroundColor = DotistDesign.resolve(DotistDesign.rule, in: effectiveAppearance)
            dividerLayer.frame = CGRect(x: 14, y: y - 0.5, width: max(0, width - 14), height: 0.5)
        }
        return y
    }
}

/// Restrained 5x3 micro-dot matrix breath for active MCP connection (Core Animation).
final class MCPMicroMatrixPulseView: NSView {
    private var dotLayers: [(layer: CALayer, active: Bool)] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(false)
        setAccessibilityHidden(true)

        let dot: CGFloat = 2.2
        let gap: CGFloat = 2.0
        for row in 0..<3 {
            for col in 0..<5 {
                let active = (row + col).isMultiple(of: 2)
                let dotLayer = CALayer()
                dotLayer.cornerRadius = dot / 2
                dotLayer.frame = CGRect(
                    x: CGFloat(col) * (dot + gap),
                    y: CGFloat(row) * (dot + gap),
                    width: dot,
                    height: dot
                )
                layer?.addSublayer(dotLayer)
                dotLayers.append((dotLayer, active))
            }
        }
        updateColorsAndAnimations()
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColorsAndAnimations()
    }

    private func updateColorsAndAnimations() {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for (dotLayer, active) in dotLayers {
            dotLayer.removeAllAnimations()
            dotLayer.backgroundColor = DotistDesign.resolve(
                DotistDesign.accent.withAlphaComponent(active ? 0.85 : 0.45),
                in: effectiveAppearance
            )
            dotLayer.opacity = active ? 0.45 : 1.0
            if !reduceMotion {
                let anim = CABasicAnimation(keyPath: "opacity")
                anim.fromValue = active ? 0.45 : 1.0
                anim.toValue = active ? 1.0 : 0.55
                anim.duration = 2.4
                anim.autoreverses = true
                anim.repeatCount = .infinity
                anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                dotLayer.add(anim, forKey: "pulse")
            }
        }
    }
}

/// Restrained 1.5 pt accent light rail for live sync / MCP activity (Core Animation).
final class SyncLightRailView: NSView {
    private let active: Bool
    private let trackLayer = CALayer()
    private let sweepLayer = CAGradientLayer()

    init(active: Bool) {
        self.active = active
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(false)
        setAccessibilityHidden(true)

        layer?.masksToBounds = true
        layer?.addSublayer(trackLayer)

        sweepLayer.startPoint = CGPoint(x: 0, y: 0.5)
        sweepLayer.endPoint = CGPoint(x: 1, y: 0.5)
        layer?.addSublayer(sweepLayer)
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        updateLayers()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLayers()
    }

    private func updateLayers() {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        DotistMotion.disableActions {
            layer?.cornerRadius = bounds.height / 2
            trackLayer.frame = bounds
            trackLayer.cornerRadius = bounds.height / 2
            trackLayer.backgroundColor = DotistDesign.resolve(DotistDesign.accent.withAlphaComponent(0.14), in: effectiveAppearance)

            sweepLayer.removeAllAnimations()
            if active && !reduceMotion && bounds.width > 0 {
                let sweepW = max(48, bounds.width * 0.34)
                sweepLayer.isHidden = false
                sweepLayer.frame = CGRect(x: -sweepW, y: 0, width: sweepW, height: bounds.height)
                sweepLayer.cornerRadius = bounds.height / 2
                let clear = NSColor.clear.cgColor
                let accent = DotistDesign.resolve(DotistDesign.accent.withAlphaComponent(0.75), in: effectiveAppearance)
                sweepLayer.colors = [clear, accent, clear]

                let anim = CABasicAnimation(keyPath: "position.x")
                anim.fromValue = -0.35 * bounds.width + sweepW / 2
                anim.toValue = 1.05 * bounds.width + sweepW / 2
                anim.duration = 2.2
                anim.repeatCount = .infinity
                anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                sweepLayer.add(anim, forKey: "sweep")
            } else {
                sweepLayer.isHidden = true
            }
        }
    }
}
