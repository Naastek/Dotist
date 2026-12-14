import AppKit
import Combine
import DotistCore
import QuartzCore

/// A fixture only: production tracks and geometry, with no AppModel or settings writes.
@MainActor
final class SettingsPreviewPlayback: ObservableObject {
    static let ids = ["preview-all", "preview-work", "preview-notes"]
    @Published private(set) var values: [CGFloat] = [1, 1, 1]
    @Published private(set) var isPlaying = false
    private var entrance = SideTabEntrance()
    private let time: () -> TimeInterval
    private var samplingEnabled = false
    private var resetGeneration = UUID()
    private var clockOwner: UUID?
    var startClock: (() -> Void)?
    var stopClock: (() -> Void)?

    init(time: @escaping () -> TimeInterval = { CACurrentMediaTime() }) { self.time = time }

    func play(reduceMotion: Bool) {
        stop()
        guard !reduceMotion else { return }
        let started = time()
        entrance = SideTabEntrance()
        entrance.update(ids: Self.ids, visible: true, at: started, reduceMotion: false)
        values = entrance.values(ids: Self.ids, at: started)
        samplingEnabled = true
        isPlaying = true
        startClock?()
    }

    func sample() {
        guard samplingEnabled, isPlaying else { return }
        let now = time()
        values = entrance.values(ids: Self.ids, at: now)
        if values.allSatisfy({ $0 == 1 }) { stop() }
    }

    func stop() {
        resetGeneration = UUID()
        samplingEnabled = false
        stopClock?()
        resetPresentation()
    }

    private func resetPresentation() {
        isPlaying = false
        values = Array(repeating: 1, count: Self.ids.count)
    }

    /// Release native resources immediately without synchronously mutating during teardown.
    func suspend() {
        samplingEnabled = false
        stopClock?()
        let request = UUID()
        resetGeneration = request
        DispatchQueue.main.async { [weak self] in
            guard let self, self.resetGeneration == request else { return }
            self.resetPresentation()
        }
    }

    func attachClock(owner: UUID, start: @escaping () -> Void, stop: @escaping () -> Void) {
        if clockOwner != nil { suspend() }
        clockOwner = owner
        startClock = start
        stopClock = stop
    }

    func detachClock(owner: UUID) {
        guard clockOwner == owner else { return }
        suspend()
        clockOwner = nil
        startClock = nil
        stopClock = nil
    }

    func suspendClock(owner: UUID) {
        if clockOwner == owner { suspend() }
    }
}

/// Pure AppKit fixture using the live SideTabsCanvasView renderer, attachment geometry, and entrance samples.
@MainActor
final class SettingsSideTabSampleView: FlippedView {
    private let panelLayer = CALayer()
    private let canvasView = SideTabsCanvasView(frame: CGRect(x: 0, y: 0, width: 108, height: 164))
    private var values: [CGFloat] = [1, 1, 1]
    private var language = "en"

    override init(frame frameRect: NSRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: 108, height: 164))
        wantsLayer = true
        setAccessibilityElement(false)
        setAccessibilityHidden(true)

        panelLayer.cornerRadius = 10
        panelLayer.cornerCurve = .continuous
        panelLayer.borderWidth = 0.5
        panelLayer.frame = CGRect(x: 34, y: 0, width: 74, height: 164)
        layer?.addSublayer(panelLayer)

        canvasView.frame = CGRect(x: 0, y: 0, width: 108, height: 164)
        addSubview(canvasView)
        render()
    }

    required init?(coder: NSCoder) { nil }

    func update(values: [CGFloat], language: String) {
        self.values = values
        self.language = language
        render()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        render()
    }

    private func render() {
        DotistMotion.disableActions {
            panelLayer.backgroundColor = DotistDesign.resolve(DotistDesign.surface, in: effectiveAppearance)
            panelLayer.borderColor = DotistDesign.resolve(DotistDesign.rule, in: effectiveAppearance)
        }
        let panel = CGRect(x: 34, y: 0, width: 74, height: 164)
        let sample = SideTabGeometry.snapshot(
            panel: panel,
            fullWidths: [84, 84, 84],
            progress: 0,
            inward: false,
            selectedIndex: 0,
            entrance: values,
            bridgesOpticalClearance: false
        )
        let rows = SettingsPreviewPlayback.ids.enumerated().map { index, id in
            SideTabLayout(
                id: id,
                groupID: id,
                name: "",
                rect: sample.tabs[index],
                fullWidth: 84,
                dragged: false,
                opacity: sample.opacities[index],
                interactive: false
            )
        }
        let previewColors: [DotistGroupColor] = [.teal, .blue, .pink]
        canvasView.update(
            rows: rows,
            size: CGSize(width: 108, height: 164),
            language: language,
            selectedGroupID: SettingsPreviewPlayback.ids[0],
            hovered: nil,
            dropTarget: nil,
            inwardProgress: 0,
            textOpacity: 0,
            opacity: 85,
            reduceMotion: true,
            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
            contrast: DotistDesign.increasedContrast(effectiveAppearance) ? .increased : .standard,
            color: { id in
                guard let id, let idx = SettingsPreviewPlayback.ids.firstIndex(of: id) else { return .none }
                return previewColors[idx % previewColors.count]
            }
        )
    }
}

/// Pure AppKit side-tab entrance preview row with native CADisplayLink sampler.
@MainActor
final class SettingsSideTabPreviewView: FlippedView, SettingsAutoSizingRow {
    let playback: SettingsPreviewPlayback
    private let language: String
    private let text: (String) -> String
    private let emphasized: Bool

    private let sampleView = SettingsSideTabSampleView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let descLabel = NSTextField(wrappingLabelWithString: "")
    private let playButton = NSButton(title: "", target: nil, action: nil)
    private let clockView: PreviewClockView
    private let lifetimeView: SettingsWindowLifetimeView
    private var cancellables: Set<AnyCancellable> = []
    private var workspaceObserver: NSObjectProtocol?

    init(
        language: String,
        text: @escaping (String) -> String,
        emphasized: Bool = false,
        playback: SettingsPreviewPlayback? = nil
    ) {
        self.language = language
        self.text = text
        self.emphasized = emphasized
        let controller = playback ?? SettingsPreviewPlayback()
        self.playback = controller
        self.clockView = PreviewClockView(playback: controller)
        self.lifetimeView = SettingsWindowLifetimeView { [weak controller] in controller?.suspend() }
        super.init(frame: .zero)

        addSubview(clockView)
        addSubview(lifetimeView)
        addSubview(sampleView)

        titleLabel.stringValue = text("便签入场预览")
        titleLabel.font = DotistDesign.font(13, weight: .semibold, language: language)
        titleLabel.textColor = emphasized ? DotistDesign.accent : DotistDesign.ink
        addSubview(titleLabel)

        descLabel.font = DotistDesign.font(12, language: language)
        descLabel.textColor = DotistDesign.muted
        addSubview(descLabel)

        playButton.title = text("播放便签动画")
        playButton.bezelStyle = .rounded
        playButton.controlSize = .small
        playButton.target = self
        playButton.action = #selector(playClicked)
        playButton.setAccessibilityIdentifier("settings-preview-play")
        addSubview(playButton)

        controller.$values
            .receive(on: DispatchQueue.main)
            .sink { [weak self] values in
                guard let self else { return }
                self.sampleView.update(values: values, language: self.language)
            }
            .store(in: &cancellables)

        controller.$isPlaying
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncAccessibilityAndState()
            }
            .store(in: &cancellables)

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.playback.stop()
                self?.syncAccessibilityAndState()
            }
        }

        syncAccessibilityAndState()
    }

    required init?(coder: NSCoder) { nil }

    isolated deinit {
        if let workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver) }
        clockView.invalidate()
        playback.detachClock(owner: clockView.owner)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            playback.suspend()
        }
    }

    @objc private func playClicked() {
        playback.play(reduceMotion: LayoutMotionInputs.shouldReduceMotion(false))
    }

    private func syncAccessibilityAndState() {
        let reduceMotion = LayoutMotionInputs.shouldReduceMotion(false)
        descLabel.stringValue = text(reduceMotion ? "已降低动态效果，显示静态终态。" : "仅演示便签依次出现，不影响任务或设置。")
        playButton.isEnabled = !reduceMotion
        playButton.setAccessibilityValue(text(playback.isPlaying ? "正在播放" : "预览就绪"))
        sampleView.update(values: playback.values, language: language)
    }

    @discardableResult
    func layoutToWidth(_ width: CGFloat) -> CGFloat {
        let pad: CGFloat = 14
        sampleView.frame = CGRect(x: pad, y: pad, width: 108, height: 164)

        let textX = pad + 108 + 20
        let textW = max(120, width - textX - pad)

        titleLabel.sizeToFit()
        let titleH = ceil(titleLabel.bounds.height)
        descLabel.preferredMaxLayoutWidth = textW
        let descSize = descLabel.sizeThatFits(NSSize(width: textW, height: .greatestFiniteMagnitude))
        let descH = ceil(descSize.height)
        playButton.sizeToFit()
        let btnH: CGFloat = 24

        let stackH = titleH + 10 + descH + 10 + btnH
        let totalH = max(164 + pad * 2, stackH + pad * 2)
        var y = (totalH - stackH) / 2

        titleLabel.frame = CGRect(x: textX, y: y, width: textW, height: titleH)
        y += titleH + 10
        descLabel.frame = CGRect(x: textX, y: y, width: textW, height: descH)
        y += descH + 10
        playButton.frame = CGRect(x: textX, y: y, width: ceil(playButton.bounds.width), height: btnH)

        frame = CGRect(x: 0, y: 0, width: width, height: totalH)
        return totalH
    }

    /// Same native display-link/CACurrentMediaTime domain as SideTabsController.
    final class PreviewClockView: NSView {
        let playback: SettingsPreviewPlayback
        let owner = UUID()
        private(set) var link: CADisplayLink?

        init(playback: SettingsPreviewPlayback) {
            self.playback = playback
            super.init(frame: .zero)
            playback.attachClock(
                owner: owner,
                start: { [weak self] in self?.start() },
                stop: { [weak self] in self?.invalidate() }
            )
        }

        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                invalidate()
                playback.suspendClock(owner: owner)
            }
        }

        func invalidate() {
            link?.invalidate()
            link = nil
        }

        @MainActor
        private final class ClockTarget: NSObject {
            weak var view: PreviewClockView?
            init(_ view: PreviewClockView) { self.view = view }
            @objc func tick(_ source: CADisplayLink) {
                guard let view else { source.invalidate(); return }
                view.tick(source)
            }
        }

        private func start() {
            invalidate()
            link = displayLink(target: ClockTarget(self), selector: #selector(ClockTarget.tick(_:)))
            link?.add(to: .main, forMode: .common)
        }

        @objc func tick(_ source: CADisplayLink) {
            guard source === link else { return }
            playback.sample()
        }

        deinit {
            MainActor.assumeIsolated {
                invalidate()
                playback.detachClock(owner: owner)
            }
        }
    }
}
