import AppKit
import Combine
import DotistCore
import QuartzCore

/// Pure AppKit MCP settings module supporting PopAgent, Antigravity, and Codex (no Claude Code).
@MainActor
final class MCPSettingsView: FlippedView {
    static let supportedClients = ["popagent", "antigravity", "codex"]

    let model: AppModel
    let service: MCPService
    var emphasized: String?
    var onRegisterAnchors: (([String: NSView]) -> Void)?
    var onSelectClient: ((String) -> Void)?
    var antigravityConfigURLOverride: URL?

    private var client: String
    private var copied = false
    private var copiedCommand = false
    private var antigravityStatusMessage: String?
    private var antigravityStatusIsError = false
    private var cancellables: Set<AnyCancellable> = []
    private var lastWidth: CGFloat = 0

    init(
        model: AppModel,
        service: MCPService,
        emphasized: String? = nil,
        selectedClient: String = "popagent",
        antigravityConfigURLOverride: URL? = nil,
        onSelectClient: ((String) -> Void)? = nil
    ) {
        self.model = model
        self.service = service
        self.emphasized = emphasized
        self.client = Self.supportedClients.contains(selectedClient) ? selectedClient : "popagent"
        self.antigravityConfigURLOverride = antigravityConfigURLOverride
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

    var executablePath: String {
        Bundle.main.executableURL?.path ?? "/Applications/Dotist.app/Contents/MacOS/dotist"
    }

    private var qaDataDir: String? {
        Bundle.main.bundleIdentifier == "dev.codex.dotist-native-qa"
            ? ProcessInfo.processInfo.environment["DOTIST_DATA_DIR"]
            : nil
    }

    var resolvedAntigravityConfigURL: URL {
        if let override = antigravityConfigURLOverride { return override }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let cliConfig = home.appendingPathComponent(".gemini/config/mcp_config.json")
        let desktopConfig = home.appendingPathComponent(".gemini/antigravity/mcp_config.json")
        if FileManager.default.fileExists(atPath: cliConfig.path) {
            return cliConfig
        }
        if FileManager.default.fileExists(atPath: desktopConfig.path) {
            return desktopConfig
        }
        return cliConfig
    }

    private var jsonServerEntry: [String: Any] {
        var entry: [String: Any] = ["command": executablePath, "args": ["--mcp"]]
        if let qaDataDir { entry["env"] = ["DOTIST_DATA_DIR": qaDataDir] }
        return entry
    }

    var jsonConfiguration: String {
        let value = ["mcpServers": ["dotist": jsonServerEntry]]
        return (try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]))
            .map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    var configuration: String {
        if client == "codex" {
            func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
            let environment = qaDataDir.map { " --env " + quote("DOTIST_DATA_DIR=" + $0) } ?? ""
            return "codex mcp add dotist" + environment + " -- " + quote(executablePath) + " --mcp"
        }
        return jsonConfiguration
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

        // Group 2: Client configuration (PopAgent | Antigravity | Codex)
        let clientPicker = SettingsSegmentedControl(
            options: [
                ("popagent", "PopAgent"),
                ("antigravity", "Antigravity"),
                ("codex", "Codex"),
            ],
            selection: client,
            label: model.text("客户端"),
            language: model.language,
            width: 288
        ) { [weak self] selected in
            guard let self else { return }
            self.client = selected
            self.copied = false
            self.copiedCommand = false
            self.antigravityStatusMessage = nil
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

        var group2Rows: [NSView] = [clientRow]

        if client == "popagent" {
            let copyCmdBtn = NSButton(
                title: model.text(copiedCommand ? "已复制" : "复制路径"),
                target: self,
                action: #selector(copyExecutablePath)
            )
            copyCmdBtn.bezelStyle = .rounded
            copyCmdBtn.controlSize = .small
            copyCmdBtn.setAccessibilityIdentifier("settings-mcp-copy-command")
            copyCmdBtn.sizeToFit()
            copyCmdBtn.frame.size.height = 24

            let cmdRow = MCPKeyValueRowView(
                title: model.text("可执行路径"),
                monoValue: executablePath + " --mcp",
                language: model.language,
                trailingControl: copyCmdBtn
            )
            group2Rows.append(cmdRow)
        } else if client == "antigravity" {
            let displayPath = resolvedAntigravityConfigURL.path.replacingOccurrences(
                of: FileManager.default.homeDirectoryForCurrentUser.path,
                with: "~"
            )
            let pathRow = MCPKeyValueRowView(
                title: model.text("配置文件"),
                monoValue: displayPath,
                language: model.language,
                trailingControl: nil
            )
            group2Rows.append(pathRow)
        }

        let instructionText: String
        switch client {
        case "popagent":
            instructionText = model.text("在 PopAgent 设置的 MCP 服务器中添加本地服务，或复制下方 JSON 配置。")
        case "antigravity":
            instructionText = model.text("可将下方配置写入 Antigravity 全局配置（自动合并并保留已有 MCP 服务）。")
        default:
            instructionText = model.text("复制命令，在终端执行后重新连接客户端。")
        }

        let snippetRow = MCPConfigSnippetRowView(
            instruction: instructionText,
            configuration: configuration,
            language: model.language
        )
        group2Rows.append(snippetRow)

        if let statusMsg = antigravityStatusMessage, client == "antigravity" {
            group2Rows.append(MCPInlineNoticeRowView(text: statusMsg, isError: antigravityStatusIsError, language: model.language))
        }

        let copyButton = NSButton(title: model.text(copied ? "已复制" : "复制"), target: self, action: #selector(copyConfig))
        copyButton.bezelStyle = .rounded
        copyButton.controlSize = .small
        copyButton.setAccessibilityIdentifier("settings-mcp-copy")
        let copyAXLabel: String
        switch client {
        case "codex":
            copyAXLabel = model.text("复制 Codex 添加命令")
        case "antigravity":
            copyAXLabel = model.text("复制 Antigravity 配置")
        default:
            copyAXLabel = model.text("复制 PopAgent 配置")
        }
        copyButton.setAccessibilityLabel(copyAXLabel)
        copyButton.sizeToFit()
        copyButton.frame.size.height = 24

        var actionControls: [NSView] = [copyButton]
        if client == "antigravity" {
            let writeButton = NSButton(
                title: model.text("写入 Antigravity 配置"),
                target: self,
                action: #selector(writeAntigravityConfigAction)
            )
            writeButton.bezelStyle = .rounded
            writeButton.controlSize = .small
            writeButton.setAccessibilityIdentifier("settings-mcp-write-antigravity")
            writeButton.sizeToFit()
            writeButton.frame.size.height = 24
            actionControls.append(writeButton)
        }

        let copyRow = SettingsFormRowView(
            title: model.text("复制"),
            language: model.language,
            emphasized: emphasized == "mcp.复制",
            showDivider: false,
            controls: actionControls
        )
        anchors["mcp.复制"] = copyRow
        group2Rows.append(copyRow)

        let group2 = SettingsGroupView(
            title: model.text("客户端"),
            footer: model.text("支持批量添加、搜索、日期与状态调整、分组管理和删除恢复。"),
            language: model.language,
            rows: group2Rows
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

    @objc private func copyExecutablePath() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(executablePath, forType: .string)
        copiedCommand = true
        if lastWidth > 0 { _ = layoutToWidth(lastWidth) }
    }

    @discardableResult
    func installIntoAntigravityConfig() -> Bool {
        let targetURL = resolvedAntigravityConfigURL
        let fm = FileManager.default
        do {
            let parentDir = targetURL.deletingLastPathComponent()
            if !fm.fileExists(atPath: parentDir.path) {
                try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
            }
            var root: [String: Any] = [:]
            if fm.fileExists(atPath: targetURL.path) {
                let raw = try Data(contentsOf: targetURL)
                if !raw.isEmpty {
                    guard let parsed = try JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
                        throw NSError(domain: "DotistMCP", code: 1, userInfo: [NSLocalizedDescriptionKey: model.text("现有配置文件不是有效的 JSON 对象。")])
                    }
                    root = parsed
                    let backupURL = targetURL.appendingPathExtension("bak")
                    if !fm.fileExists(atPath: backupURL.path) {
                        try? raw.write(to: backupURL, options: .atomic)
                    }
                }
            }
            var servers = (root["mcpServers"] as? [String: Any]) ?? [:]
            servers["dotist"] = jsonServerEntry
            root["mcpServers"] = servers
            let encoded = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
            var output = encoded
            output.append(0x0A)
            try output.write(to: targetURL, options: .atomic)
            antigravityStatusIsError = false
            antigravityStatusMessage = model.text("已写入 Antigravity 配置，重启或刷新客户端即可生效。")
            if lastWidth > 0 { _ = layoutToWidth(lastWidth) }
            return true
        } catch {
            antigravityStatusIsError = true
            antigravityStatusMessage = error.localizedDescription
            if lastWidth > 0 { _ = layoutToWidth(lastWidth) }
            return false
        }
    }

    @objc private func writeAntigravityConfigAction() {
        _ = installIntoAntigravityConfig()
    }
}

@MainActor
private final class MCPKeyValueRowView: FlippedView, SettingsAutoSizingRow {
    private let titleLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "")
    private let trailingControl: NSView?
    private let dividerLayer = CALayer()

    init(title: String, monoValue: String, language: String, trailingControl: NSView?) {
        self.trailingControl = trailingControl
        super.init(frame: .zero)
        wantsLayer = true

        titleLabel.stringValue = title
        titleLabel.font = DotistDesign.font(13, language: language)
        titleLabel.textColor = DotistDesign.ink
        addSubview(titleLabel)

        valueLabel.stringValue = monoValue
        valueLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        valueLabel.textColor = DotistDesign.muted
        valueLabel.lineBreakMode = .byTruncatingMiddle
        valueLabel.isSelectable = true
        addSubview(valueLabel)

        if let trailingControl { addSubview(trailingControl) }
        layer?.addSublayer(dividerLayer)
    }

    required init?(coder: NSCoder) { nil }

    @discardableResult
    func layoutToWidth(_ width: CGFloat) -> CGFloat {
        let controlW = trailingControl.map { ceil($0.bounds.width) + 12 } ?? 0
        let contentW = max(80, width - 28 - controlW)
        titleLabel.sizeToFit()
        let th = ceil(titleLabel.bounds.height)
        titleLabel.frame = CGRect(x: 14, y: 10, width: min(contentW, ceil(titleLabel.bounds.width)), height: th)

        valueLabel.sizeToFit()
        let vh = max(16, ceil(valueLabel.bounds.height))
        valueLabel.frame = CGRect(x: 14, y: 10 + th + 3, width: contentW, height: vh)

        let h = max(48, 10 + th + 3 + vh + 10)
        if let trailingControl {
            let cw = ceil(trailingControl.bounds.width)
            let ch = ceil(trailingControl.bounds.height)
            trailingControl.frame = CGRect(x: width - 14 - cw, y: (h - ch) / 2, width: cw, height: ch)
        }
        frame = CGRect(x: 0, y: 0, width: width, height: h)
        DotistMotion.disableActions {
            dividerLayer.backgroundColor = DotistDesign.resolve(DotistDesign.rule, in: effectiveAppearance)
            dividerLayer.frame = CGRect(x: 14, y: h - 0.5, width: max(0, width - 14), height: 0.5)
        }
        return h
    }
}

@MainActor
private final class MCPInlineNoticeRowView: FlippedView, SettingsAutoSizingRow {
    private let label = NSTextField(wrappingLabelWithString: "")
    private let dividerLayer = CALayer()

    init(text: String, isError: Bool, language: String) {
        super.init(frame: .zero)
        wantsLayer = true
        label.stringValue = text
        label.font = DotistDesign.font(12, language: language)
        label.textColor = isError ? DotistDesign.danger : DotistDesign.accent
        addSubview(label)
        layer?.addSublayer(dividerLayer)
    }

    required init?(coder: NSCoder) { nil }

    @discardableResult
    func layoutToWidth(_ width: CGFloat) -> CGFloat {
        let maxW = max(0, width - 28)
        label.preferredMaxLayoutWidth = maxW
        let sz = label.sizeThatFits(NSSize(width: maxW, height: .greatestFiniteMagnitude))
        let lh = ceil(sz.height)
        label.frame = CGRect(x: 14, y: 10, width: maxW, height: lh)
        let h = lh + 20
        frame = CGRect(x: 0, y: 0, width: width, height: h)
        DotistMotion.disableActions {
            dividerLayer.backgroundColor = DotistDesign.resolve(DotistDesign.rule, in: effectiveAppearance)
            dividerLayer.frame = CGRect(x: 14, y: h - 0.5, width: max(0, width - 14), height: 0.5)
        }
        return h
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
