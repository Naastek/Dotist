import AppKit
import DotistCore
import QuartzCore

/// Floating PopAgent-style update pill anchored at the bottom-right above the composer bar.
/// - `.available` / `.downloaded`: Accent-filled pill with circular icon and crisp white label.
/// - `.downloading` / `.installing`: Translucent Liquid Glass pill with circular progress ring and monospaced percentage.
@MainActor
final class UpdatePillButton: DotistPlainButton {
    static let pillHeight: CGFloat = 28
    private static let ringSize: CGFloat = 14
    private static let horizontalPadding: CGFloat = 11
    private static let contentGap: CGFloat = 6

    private let glassBackdrop = TransientGlassView()
    private let accentFillLayer = CALayer()
    private let accentRimLayer = CAShapeLayer()
    private let pillShadowLayer = CALayer()

    private let iconView = OpticalSymbolView(name: "arrow.down.circle.fill", size: 13.5, weight: .semibold, color: .white)
    private let ringContainer = NSView()
    private let ringTrackLayer = CAShapeLayer()
    private let ringProgressLayer = CAShapeLayer()
    private let labelView = OpticalTextView(title: "", size: 12, weight: .semibold, language: "en", color: .white)

    private(set) var currentState: NativeUpdater.State = .idle
    private var currentProgress: Double?
    private var currentVersion = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        feedbackStyle = .none
        pressedCornerRadius = Self.pillHeight / 2
        pressScale = 0.97
        setAccessibilityIdentifier("panel-update-pill")

        pillShadowLayer.zPosition = -3
        pillShadowLayer.masksToBounds = false
        pillShadowLayer.backgroundColor = NSColor.clear.cgColor
        pillShadowLayer.shadowColor = NSColor.black.cgColor
        pillShadowLayer.shadowOffset = CGSize(width: 0, height: -2)
        pillShadowLayer.shadowRadius = 6
        layer?.insertSublayer(pillShadowLayer, at: 0)

        glassBackdrop.cornerRadius = Self.pillHeight / 2
        glassBackdrop.nestedInGlass = true
        glassBackdrop.isHidden = true
        addSubview(glassBackdrop)

        accentFillLayer.zPosition = -1
        accentFillLayer.cornerRadius = Self.pillHeight / 2
        accentFillLayer.cornerCurve = .continuous
        layer?.insertSublayer(accentFillLayer, above: pillShadowLayer)

        accentRimLayer.zPosition = 0
        accentRimLayer.fillColor = NSColor.clear.cgColor
        accentRimLayer.lineWidth = 0.75
        layer?.addSublayer(accentRimLayer)

        iconView.isHidden = false
        addSubview(iconView)

        ringContainer.wantsLayer = true
        ringContainer.isHidden = true
        ringTrackLayer.fillColor = NSColor.clear.cgColor
        ringTrackLayer.lineWidth = 2.0
        ringTrackLayer.lineCap = .round
        ringProgressLayer.fillColor = NSColor.clear.cgColor
        ringProgressLayer.lineWidth = 2.0
        ringProgressLayer.lineCap = .round
        ringProgressLayer.strokeStart = 0
        ringProgressLayer.strokeEnd = 0
        ringContainer.layer?.addSublayer(ringTrackLayer)
        ringContainer.layer?.addSublayer(ringProgressLayer)
        addSubview(ringContainer)

        labelView.monospacedDigits = true
        addSubview(labelView)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    var isProgressMode: Bool {
        currentState == .downloading || currentState == .installing
    }

    override var intrinsicContentSize: NSSize {
        let iconW: CGFloat = isProgressMode ? Self.ringSize : 14
        let textW = ceil(labelView.intrinsicContentSize.width)
        let width = max(68, Self.horizontalPadding + iconW + Self.contentGap + textW + Self.horizontalPadding)
        return NSSize(width: width, height: Self.pillHeight)
    }

    func update(state: NativeUpdater.State, version: String, progress: Double?, model: AppModel) {
        currentState = state
        currentVersion = version
        currentProgress = progress

        let language = model.language
        switch state {
        case .available:
            isEnabled = true
            iconView.symbolName = "arrow.down.circle.fill"
            iconView.tintColor = .white
            iconView.isHidden = false
            ringContainer.isHidden = true
            labelView.configure(title: model.text("更新"), size: 12, weight: .semibold, language: language, color: .white)
            let tip = version.isEmpty
                ? model.text("立即更新")
                : model.text("更新到 {version}").replacingOccurrences(of: "{version}", with: version)
            toolTip = tip
            setAccessibilityLabel(tip)
        case .downloaded:
            isEnabled = true
            iconView.symbolName = "arrow.clockwise.circle.fill"
            iconView.tintColor = .white
            iconView.isHidden = false
            ringContainer.isHidden = true
            labelView.configure(title: model.text("重启更新"), size: 12, weight: .semibold, language: language, color: .white)
            let tip = version.isEmpty
                ? model.text("重启更新")
                : model.text("更新到 {version}").replacingOccurrences(of: "{version}", with: version)
            toolTip = tip
            setAccessibilityLabel(tip)
        case .downloading:
            isEnabled = false
            iconView.isHidden = true
            ringContainer.isHidden = false
            let pct = progress.map { max(0, min(100, Int(($0 * 100).rounded()))) }
            let text = pct.map { "\($0)%" } ?? "…"
            labelView.configure(title: text, size: 12, weight: .semibold, language: language, color: DotistDesign.ink)
            let tip = version.isEmpty ? text : "\(version) · \(text)"
            toolTip = tip
            setAccessibilityLabel(tip)
            let fraction = CGFloat(max(0.06, min(1.0, progress ?? 0.25)))
            if DotistMotion.shouldReduceMotion {
                DotistMotion.disableActions { ringProgressLayer.strokeEnd = fraction }
            } else {
                ringProgressLayer.strokeEnd = fraction
            }
        case .installing:
            isEnabled = false
            iconView.isHidden = true
            ringContainer.isHidden = false
            labelView.configure(title: model.text("安装中…"), size: 12, weight: .semibold, language: language, color: DotistDesign.ink)
            toolTip = model.text("安装中…")
            setAccessibilityLabel(model.text("安装中…"))
            DotistMotion.disableActions { ringProgressLayer.strokeEnd = 1.0 }
        default:
            isEnabled = false
        }

        refreshSurfaceAppearance()
        invalidateIntrinsicContentSize()
        needsLayout = true
        layout()
    }

    private func refreshSurfaceAppearance() {
        let isDark = DotistColorScheme.from(effectiveAppearance) == .dark
        let progressStyle = isProgressMode
        glassBackdrop.isHidden = !progressStyle
        if progressStyle {
            glassBackdrop.updateAppearance()
        }
        DotistMotion.disableActions {
            accentFillLayer.isHidden = progressStyle
            accentRimLayer.isHidden = progressStyle
            if !progressStyle {
                let baseAccent = DotistDesign.accent
                let fill = isPressed
                    ? baseAccent.blended(withFraction: 0.14, of: .black) ?? baseAccent
                    : isHovered
                        ? baseAccent.blended(withFraction: 0.08, of: .white) ?? baseAccent
                        : baseAccent
                accentFillLayer.backgroundColor = DotistDesign.resolve(fill, in: effectiveAppearance)
                accentRimLayer.strokeColor = NSColor.white.withAlphaComponent(isDark ? 0.24 : 0.34).cgColor
                pillShadowLayer.shadowOpacity = isDark ? 0.34 : 0.18
            } else {
                pillShadowLayer.shadowOpacity = isDark ? 0.26 : 0.12
                ringTrackLayer.strokeColor = DotistDesign.resolve(DotistDesign.rule, opacity: isDark ? 0.36 : 0.42, in: effectiveAppearance)
                ringProgressLayer.strokeColor = DotistDesign.resolve(DotistDesign.accent, in: effectiveAppearance)
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshSurfaceAppearance()
    }

    override func updatePressedLayer() {
        super.updatePressedLayer()
        refreshSurfaceAppearance()
    }

    override func layout() {
        super.layout()
        let radius = bounds.height / 2
        glassBackdrop.frame = bounds
        DotistMotion.disableActions {
            pillShadowLayer.frame = bounds
            if bounds.width > 1 && bounds.height > 1 {
                pillShadowLayer.shadowPath = DotistContinuousPath.roundedRect(in: bounds, cornerRadius: radius)
                accentRimLayer.frame = bounds
                accentRimLayer.path = DotistContinuousPath.roundedRect(
                    in: bounds.insetBy(dx: 0.5, dy: 0.5),
                    cornerRadius: max(0, radius - 0.5)
                )
            }
            accentFillLayer.frame = bounds
            accentFillLayer.cornerRadius = radius
        }

        let leadingW: CGFloat = isProgressMode ? Self.ringSize : 14
        let textW = ceil(labelView.intrinsicContentSize.width)
        let totalW = leadingW + Self.contentGap + textW
        let startX = max(Self.horizontalPadding, ((bounds.width - totalW) / 2).rounded())

        if isProgressMode {
            let ringRect = CGRect(x: startX, y: (bounds.height - Self.ringSize) / 2, width: Self.ringSize, height: Self.ringSize)
            ringContainer.frame = ringRect
            let center = CGPoint(x: Self.ringSize / 2, y: Self.ringSize / 2)
            let ringRadius = Self.ringSize / 2 - 1.25
            let path = CGMutablePath()
            // Flipped coordinates: -pi/2 is 12 o'clock, clockwise = false draws visually clockwise.
            path.addArc(center: center, radius: ringRadius, startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: false)
            DotistMotion.disableActions {
                ringTrackLayer.frame = ringContainer.bounds
                ringTrackLayer.path = path
                ringProgressLayer.frame = ringContainer.bounds
                ringProgressLayer.path = path
            }
        } else {
            iconView.frame = CGRect(x: startX, y: (bounds.height - 16) / 2, width: 14, height: 16)
        }

        labelView.frame = CGRect(
            x: startX + leadingW + Self.contentGap,
            y: (bounds.height - 18) / 2,
            width: textW,
            height: 18
        )
    }
}
