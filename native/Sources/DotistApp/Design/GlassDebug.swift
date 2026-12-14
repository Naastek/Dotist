#if DEBUG
import AppKit
import Combine
import DotistCore
import QuartzCore

/// Session-only optical experiments. Never read from or write to user settings.
struct GlassDebugParameters: Codable, Equatable {
    enum Style: String, Codable, CaseIterable { case regular, clear }
    enum Tint: String, Codable, CaseIterable {
        case none, light, medium, original
        var scale: Double {
            switch self {
            case .none: 0
            case .light: 1.0 / 3
            case .medium: 2.0 / 3
            case .original: 1
            }
        }
    }
    enum TintLayer: Int, Codable, CaseIterable { case none = 0, light = 6, medium = 12, heavy = 18 }
    enum Shape: String, Codable, CaseIterable { case continuous, capsule }
    enum Spacing: Int, Codable, CaseIterable { case zero = 0, small = 12, medium = 24, large = 48 }
    enum Radius: Int, Codable, CaseIterable { case small = 16, original = 24, large = 32 }

    var style: Style = .regular
    var interactive = true
    var tint: Tint = .original
    var container = false
    var spacing: Spacing = .medium
    var shape: Shape = .continuous
    var radius: Radius = .original
    var tintLayer: TintLayer = .none
    var hasShadow = true
    var effectID = false

    var combination: String {
        "glass-v1;style=\(style.rawValue);interactive=\(interactive);tint=\(tint.rawValue);container=\(container);spacing=\(spacing.rawValue);shape=\(shape.rawValue);radius=\(radius.rawValue);tintLayer=\(tintLayer.rawValue);hasShadow=\(hasShadow);effectID=\(effectID)"
    }

    init() {}

    init?(combination: String) {
        let parts = combination.split(separator: ";", omittingEmptySubsequences: false)
        guard parts.count == 11, parts[0] == "glass-v1" else { return nil }
        let entries = parts.dropFirst().map { $0.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false) }
        guard entries.allSatisfy({ $0.count == 2 }) else { return nil }
        let pairs = entries.map { (String($0[0]), String($0[1])) }
        guard Set(pairs.map(\.0)).count == 10 else { return nil }
        let fields = Dictionary(uniqueKeysWithValues: pairs)
        guard let style = fields["style"].flatMap(Style.init(rawValue:)),
              let interactive = fields["interactive"].flatMap(Bool.init),
              let tint = fields["tint"].flatMap(Tint.init(rawValue:)),
              let container = fields["container"].flatMap(Bool.init),
              let spacing = fields["spacing"].flatMap(Int.init).flatMap(Spacing.init(rawValue:)),
              let shape = fields["shape"].flatMap(Shape.init(rawValue:)),
              let radius = fields["radius"].flatMap(Int.init).flatMap(Radius.init(rawValue:)),
              let tintLayer = fields["tintLayer"].flatMap(Int.init).flatMap(TintLayer.init(rawValue:)),
              let hasShadow = fields["hasShadow"].flatMap(Bool.init),
              let effectID = fields["effectID"].flatMap(Bool.init) else { return nil }
        self.style = style; self.interactive = interactive; self.tint = tint
        self.container = container; self.spacing = spacing; self.shape = shape
        self.radius = radius; self.tintLayer = tintLayer; self.hasShadow = hasShadow; self.effectID = effectID
    }

    enum Preset: String, CaseIterable {
        case production = "历史标准对照", clear = "净透", soft = "柔和"
        var parameters: GlassDebugParameters {
            var value = GlassDebugParameters()
            switch self {
            case .production: break
            case .clear:
                value.style = .clear; value.tint = .none; value.container = true
                value.shape = .capsule; value.effectID = true
            case .soft:
                value.tint = .light; value.tintLayer = .light; value.interactive = false
                value.container = true; value.spacing = .small
            }
            return value
        }
    }
}

@MainActor
final class GlassDebugState: ObservableObject {
    static let shared = GlassDebugState(environment: ProcessInfo.processInfo.environment)
    let enabled: Bool
    @Published var parameters = GlassDebugParameters() {
        didSet { applyShadows() }
    }
    private let panels = NSHashTable<NSPanel>.weakObjects()
    private var debugPanel: NSPanel?

    init(environment: [String: String]) { enabled = environment["DOTIST_GLASS_DEBUG"] == "1" }

    func register(_ panel: NSPanel) {
        guard enabled else { return }
        panels.add(panel)
        panel.hasShadow = parameters.hasShadow
        panel.invalidateShadow()
    }

    func unregister(_ panel: NSPanel) { panels.remove(panel) }

    private func applyShadows() {
        guard enabled else { return }
        for panel in panels.allObjects {
            panel.hasShadow = parameters.hasShadow
            panel.invalidateShadow()
        }
    }

    func showPanel(avoiding target: NSWindow) {
        guard enabled, debugPanel == nil else { return }
        let panel = GlassDebugPanel(
            contentRect: NSRect(x: 0, y: 0, width: 350, height: 520),
            styleMask: [.titled, .utilityWindow, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "Dotist · 玻璃调试"
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .fullScreenDisallowsTiling]
        panel.contentView = GlassDebugControlsView(state: self)
        if let area = (target.screen ?? NSScreen.main)?.visibleFrame {
            let size = panel.frame.size
            let origins = [
                NSPoint(x: area.minX + 12, y: area.maxY - size.height - 12),
                NSPoint(x: area.maxX - size.width - 12, y: area.maxY - size.height - 12),
                NSPoint(x: area.minX + 12, y: area.minY + 12),
                NSPoint(x: area.maxX - size.width - 12, y: area.minY + 12),
            ]
            let origin = origins.first { !NSRect(origin: $0, size: size).intersects(target.frame.insetBy(dx: -12, dy: -12)) } ?? origins[0]
            panel.setFrameOrigin(origin)
        }
        debugPanel = panel
        panel.orderFront(nil)
    }
}

private final class GlassDebugPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class GlassDebugControlsView: FlippedView {
    private let state: GlassDebugState
    private let stack = NSStackView()
    private let comboLabel = NSTextField(wrappingLabelWithString: "")
    private var cancellable: AnyCancellable?

    init(state: GlassDebugState) {
        self.state = state
        super.init(frame: NSRect(x: 0, y: 0, width: 350, height: 520))
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)

        let scroll = NSScrollView(frame: bounds)
        scroll.autoresizingMask = [.width, .height]
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = stack
        addSubview(scroll)

        rebuild()
        cancellable = state.$parameters.dropFirst().sink { [weak self] _ in
            self?.comboLabel.stringValue = self?.state.parameters.combination ?? ""
        }
    }

    required init?(coder: NSCoder) { nil }

    private func rebuild() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let presetRow = NSStackView()
        presetRow.orientation = .horizontal
        presetRow.spacing = 6
        for preset in GlassDebugParameters.Preset.allCases {
            let btn = NSButton(title: preset.rawValue, target: self, action: #selector(applyPreset(_:)))
            btn.controlSize = .small
            btn.identifier = NSUserInterfaceItemIdentifier(preset.rawValue)
            presetRow.addArrangedSubview(btn)
        }
        stack.addArrangedSubview(presetRow)

        let stylePicker = FocusSegmentedControl(
            options: [("regular", "regular"), ("clear", "clear")],
            selection: state.parameters.style.rawValue,
            label: "玻璃",
            controlSize: .small
        ) { [weak self] value in
            if let s = GlassDebugParameters.Style(rawValue: value) { self?.state.parameters.style = s }
        }
        stack.addArrangedSubview(labeled("玻璃", stylePicker))

        let tintPicker = FocusSegmentedControl(
            options: [("none", "无"), ("light", "轻"), ("medium", "中"), ("original", "原值")],
            selection: state.parameters.tint.rawValue,
            label: "Tint",
            controlSize: .small
        ) { [weak self] value in
            if let t = GlassDebugParameters.Tint(rawValue: value) { self?.state.parameters.tint = t }
        }
        stack.addArrangedSubview(labeled("Tint", tintPicker))

        let shapePicker = FocusSegmentedControl(
            options: [("continuous", "Continuous"), ("capsule", "Capsule")],
            selection: state.parameters.shape.rawValue,
            label: "形状",
            controlSize: .small
        ) { [weak self] value in
            if let s = GlassDebugParameters.Shape(rawValue: value) { self?.state.parameters.shape = s }
        }
        stack.addArrangedSubview(labeled("形状", shapePicker))

        let radiusPicker = FocusSegmentedControl(
            options: GlassDebugParameters.Radius.allCases.map { ("\($0.rawValue)", "\($0.rawValue)") },
            selection: "\(state.parameters.radius.rawValue)",
            label: "圆角",
            controlSize: .small
        ) { [weak self] value in
            if let raw = Int(value), let r = GlassDebugParameters.Radius(rawValue: raw) { self?.state.parameters.radius = r }
        }
        stack.addArrangedSubview(labeled("圆角", radiusPicker))

        let layerPicker = FocusSegmentedControl(
            options: GlassDebugParameters.TintLayer.allCases.map { ("\($0.rawValue)", $0 == .none ? "无" : "\($0.rawValue)") },
            selection: "\(state.parameters.tintLayer.rawValue)",
            label: "染色层",
            controlSize: .small
        ) { [weak self] value in
            if let raw = Int(value), let t = GlassDebugParameters.TintLayer(rawValue: raw) { self?.state.parameters.tintLayer = t }
        }
        stack.addArrangedSubview(labeled("染色层", layerPicker))

        let shadowToggle = NSButton(checkboxWithTitle: "窗口 hasShadow", target: self, action: #selector(toggleShadow(_:)))
        shadowToggle.controlSize = .small
        shadowToggle.state = state.parameters.hasShadow ? .on : .off
        stack.addArrangedSubview(shadowToggle)

        comboLabel.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
        comboLabel.isSelectable = true
        comboLabel.stringValue = state.parameters.combination
        comboLabel.preferredMaxLayoutWidth = 320
        stack.addArrangedSubview(comboLabel)

        let copyBtn = NSButton(title: "复制参数", target: self, action: #selector(copyParams))
        copyBtn.controlSize = .small
        stack.addArrangedSubview(copyBtn)
        stack.frame = NSRect(x: 0, y: 0, width: 350, height: 480)
    }

    private func labeled(_ title: String, _ control: NSView) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        let lbl = NSTextField(labelWithString: title)
        lbl.font = NSFont.systemFont(ofSize: 11)
        row.addArrangedSubview(lbl)
        row.addArrangedSubview(control)
        return row
    }

    @objc private func applyPreset(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let preset = GlassDebugParameters.Preset(rawValue: raw) else { return }
        state.parameters = preset.parameters
        rebuild()
    }

    @objc private func toggleShadow(_ sender: NSButton) {
        state.parameters.hasShadow = sender.state == .on
    }

    @objc private func copyParams() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(state.parameters.combination, forType: .string)
    }
}

/// Pure AppKit optical debug surface replacing SwiftUI GlassDebugOpticalSurface.
final class GlassDebugOpticalSurfaceView: NSView {
    var parameters = GlassDebugParameters() { didSet { updateAppearance() } }
    var groupColor: DotistGroupColor = .none { didSet { updateAppearance() } }
    var scheme: DotistColorScheme = .light { didSet { updateAppearance() } }

    private let glassView = NSGlassEffectView()
    private let tintView = NSView()
    private let tintLayer = CALayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        addSubview(glassView)
        tintView.wantsLayer = true
        tintLayer.cornerCurve = .continuous
        tintView.layer?.addSublayer(tintLayer)
        addSubview(tintView)
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        updateAppearance()
    }

    func updateAppearance() {
        let radius: CGFloat = parameters.shape == .capsule
            ? min(bounds.width, bounds.height) * 0.5
            : min(CGFloat(parameters.radius.rawValue), min(bounds.width, bounds.height) * 0.5)
        DotistMotion.disableActions {
            glassView.frame = bounds
            glassView.cornerRadius = radius
            glassView.style = parameters.style == .regular ? .regular : .clear
            if groupColor == .none || parameters.tint == .none {
                glassView.tintColor = nil
            } else {
                let base = DotistTheme.tint(groupColor, scheme)
                glassView.tintColor = base.withAlphaComponent(base.alphaComponent * parameters.tint.scale)
            }
            tintView.frame = bounds
            tintLayer.frame = tintView.bounds
            tintLayer.cornerRadius = radius
            if groupColor != .none && parameters.tintLayer != .none {
                tintLayer.backgroundColor = DotistTheme.swatch(groupColor)
                    .withAlphaComponent(CGFloat(parameters.tintLayer.rawValue) / 100).cgColor
            } else {
                tintLayer.backgroundColor = NSColor.clear.cgColor
            }
        }
    }
}
#endif
