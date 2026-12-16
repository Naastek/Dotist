import AppKit
import Combine
import DotistCore
import QuartzCore

/// Dedicated non-activating panel subclass that opts into active macOS 26/27 Liquid Glass compositing
/// (matching DotistPanel) so NSGlassEffectView never degrades to flat inactive grey.
private final class SideTabPanel: NSPanel {
    @objc(_hasActiveAppearance)
    func dotistHasActiveGlassAppearance() -> Bool { true }
}

/// Script detection and vertical sizing for full group names displayed in the collapsed glass rail.
enum SideTabVerticalLayout {
    static let maxCollapsedSelectedHeight: CGFloat = 144
    static let minCollapsedSelectedHeight: CGFloat = 44
    static let cjkCharStep: CGFloat = 14.5
    static let dotDiameter: CGFloat = 6

    /// Returns true when the label is predominantly East Asian (CJK / Kana / Hangul) and should stack upright vertically.
    static func isCJK(_ text: String) -> Bool {
        var cjk = 0
        var nonSpace = 0
        for scalar in text.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { continue }
            nonSpace += 1
            let v = scalar.value
            if (0x3000...0x9FFF).contains(v)
                || (0xAC00...0xD7AF).contains(v)
                || (0xF900...0xFAFF).contains(v)
                || (0xFF00...0xFFEF).contains(v)
                || (0x20000...0x2A6DF).contains(v) {
                cjk += 1
            }
        }
        return nonSpace > 0 && cjk * 2 >= nonSpace
    }

    static func collapsedHeight(name: String, language: String, selected: Bool) -> CGFloat {
        guard selected else { return SideTabGeometry.collapsedRowHeight }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return SideTabGeometry.collapsedRowHeight }
        let verticalPadding: CGFloat = 15 // 7.5pt top + 7.5pt bottom, text centered cleanly with no dot
        if isCJK(trimmed) {
            let textH = CGFloat(trimmed.count) * cjkCharStep
            return min(maxCollapsedSelectedHeight, max(minCollapsedSelectedHeight, ceil(verticalPadding + textH)))
        } else {
            let font = DotistDesign.nativeFont(11.5, weight: .semibold, language: language)
            let width = (trimmed as NSString).size(withAttributes: [.font: font]).width
            return min(maxCollapsedSelectedHeight, max(minCollapsedSelectedHeight, ceil(verticalPadding + width)))
        }
    }
}

/// Pure AppKit vertical label view: stacks East Asian text upright vertically,
/// and rotates Latin/English text +90° clockwise (top-to-bottom) for ergonomic bilingual scanning.
@MainActor
private final class SideTabVerticalTextView: FlippedView {
    var text: String = "" { didSet { if text != oldValue { needsDisplay = true } } }
    var language: String = "en" { didSet { if language != oldValue { needsDisplay = true } } }
    var textColor: NSColor = DotistDesign.ink { didSet { if textColor != oldValue { needsDisplay = true } } }
    /// Stable resting height from collapsed layout so characters never truncate to "…" mid-morph.
    var restingHeight: CGFloat = 44 { didSet { if abs(restingHeight - oldValue) > 0.5 { needsDisplay = true } } }

    override var isOpaque: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, bounds.width > 2, bounds.height > 4 else { return }

        if SideTabVerticalLayout.isCJK(trimmed) {
            let font = DotistDesign.nativeFont(12, weight: .semibold, language: language)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: textColor,
            ]
            var chars = Array(trimmed).map(String.init)
            let step = SideTabVerticalLayout.cjkCharStep
            let layoutH = max(bounds.height, restingHeight)
            let maxCount = max(1, Int(floor(layoutH / step)))
            if chars.count > maxCount {
                chars = Array(chars.prefix(max(1, maxCount - 1))) + ["…"]
            }
            let totalH = CGFloat(chars.count) * step
            var y = (bounds.height - totalH) / 2
            for ch in chars {
                let s = ch as NSString
                let sz = s.size(withAttributes: attrs)
                let drawX = (bounds.width - sz.width) / 2
                let drawY = y + (step - sz.height) / 2
                s.draw(at: NSPoint(x: drawX, y: drawY), withAttributes: attrs)
                y += step
            }
        } else {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            let font = DotistDesign.nativeFont(11.5, weight: .semibold, language: language)
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            style.lineBreakMode = .byTruncatingTail
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: textColor,
                .paragraphStyle: style,
            ]
            let attributed = NSAttributedString(string: trimmed, attributes: attrs)
            let lineH = ceil(font.ascender - font.descender + font.leading)
            ctx.saveGState()
            // Rotate +90° clockwise in flipped coords so Latin reads cleanly top-to-bottom below the group dot.
            ctx.translateBy(x: bounds.midX, y: bounds.midY)
            ctx.rotate(by: .pi / 2)
            let drawRect = CGRect(x: -bounds.height / 2, y: -lineH / 2, width: bounds.height, height: lineH)
            attributed.draw(in: drawRect)
            ctx.restoreGState()
        }
    }
}

/// Screen coordinates and concentric geometry for the unified floating Liquid Glass group rail.
enum SideTabGeometry {
    static let collapsedWidth: CGFloat = 28
    static let selectedWidth: CGFloat = 28
    static let railPadding: CGFloat = 4
    static let panelGap: CGFloat = 8
    static let collapsedRowHeight: CGFloat = 28
    static let height: CGFloat = 30
    static let spacing: CGFloat = 2
    static let topInset: CGFloat = 40
    static let reorderDuration = 0.16
    static let expansionDuration = 0.28
    static let collapseDelay = 0.14
    static let shadowInset: CGFloat = 0
    static var stride: CGFloat { height + spacing }

    static let modeHysteresis: CGFloat = 80

    static func outerCornerRadius(for width: CGFloat, progress: CGFloat) -> CGFloat {
        let p = min(1, max(0, progress))
        // Strict concentric true pills in both states:
        // collapsed (28pt wide -> outer 14 / inner 10 = 20/2) -> expanded (30pt row -> outer 19 / inner 15 = 30/2).
        let target = 14 + 5 * p
        return min(target, width / 2)
    }

    static func innerCornerRadius(for outerRadius: CGFloat) -> CGFloat {
        max(4, outerRadius - railPadding)
    }

    static func expandsInward(availableSpace: CGFloat, expandedWidth: CGFloat, wasInward: Bool) -> Bool {
        let needed = expandedWidth + panelGap
        return wasInward ? availableSpace <= needed + modeHysteresis : availableSpace < needed
    }

    static func childOrder(inward: Bool, expanded: Bool, progress: CGFloat) -> NSWindow.OrderingMode {
        inward && (expanded || progress > 0) ? .above : .below
    }

    static func expandedWidth(textWidth: CGFloat) -> CGFloat {
        max(88, ceil(textWidth) + 46)
    }

    static func expandedWidth(name: String, language: String) -> CGFloat {
        let text = name as NSString
        return expandedWidth(textWidth: max(
            text.size(withAttributes: [.font: DotistDesign.nativeFont(12.5, language: language)]).width,
            text.size(withAttributes: [.font: DotistDesign.nativeFont(12.5, weight: .semibold, language: language)]).width
        ))
    }

    static func width(expanded: Bool, fullWidth: CGFloat) -> CGFloat {
        expanded ? fullWidth : collapsedWidth
    }

    static func railHeight(count: Int) -> CGFloat {
        guard count > 0 else { return collapsedWidth }
        return CGFloat(count) * stride - spacing + railPadding * 2
    }

    static func x(panel: CGRect, width: CGFloat, inward: Bool, visibleMinX: CGFloat? = nil, bridgesOpticalClearance: Bool = true) -> CGFloat {
        let opticalEdge = panel.minX + (bridgesOpticalClearance ? FloatingSurface.expandedOpticalClearance : 0)
        if inward {
            return max((visibleMinX ?? -.infinity) + 4, panel.minX + panelGap)
        }
        return opticalEdge - panelGap - width
    }

    static func windowFrame(panel: CGRect, count: Int, width: CGFloat, inward: Bool, visibleMinX: CGFloat? = nil, bridgesOpticalClearance: Bool = true) -> CGRect {
        let total = railHeight(count: count)
        return CGRect(
            x: x(panel: panel, width: width, inward: inward, visibleMinX: visibleMinX, bridgesOpticalClearance: bridgesOpticalClearance),
            y: panel.maxY - topInset - total,
            width: width,
            height: total
        )
    }

    static func frame(panel: CGRect, index: Int, width: CGFloat, inward: Bool, visibleMinX: CGFloat? = nil, offsetY: CGFloat = 0, bridgesOpticalClearance: Bool = true) -> CGRect {
        let railX = x(panel: panel, width: width, inward: inward, visibleMinX: visibleMinX, bridgesOpticalClearance: bridgesOpticalClearance)
        let innerWidth = max(0, width - railPadding * 2)
        return CGRect(
            x: railX + railPadding,
            y: panel.maxY - topInset - railPadding - CGFloat(index) * stride - height + offsetY,
            width: innerWidth,
            height: height
        )
    }

    struct Snapshot {
        let window: CGRect
        let tabs: [CGRect]
        let textOpacity: Double
        let opacities: [Double]
    }

    static func snapshot(
        panel: CGRect,
        fullWidths: [CGFloat],
        progress: CGFloat,
        inward: Bool,
        visibleMinX: CGFloat? = nil,
        selectedIndex: Int? = nil,
        entrance: [CGFloat]? = nil,
        bridgesOpticalClearance: Bool = true,
        collapsedHeights: [CGFloat]? = nil
    ) -> Snapshot {
        let progress = min(1, max(0, progress))
        let opacities = fullWidths.indices.map { Double(min(1, max(0, entrance?[$0] ?? 1))) }
        let arrival = CGFloat(opacities.max() ?? 1)
        let maxFull = max(collapsedWidth, fullWidths.max() ?? collapsedWidth)
        let railWidth = collapsedWidth + (maxFull - collapsedWidth) * progress
        let opticalEdge = panel.minX + (bridgesOpticalClearance ? FloatingSurface.expandedOpticalClearance : 0)

        let rowHeights: [CGFloat] = fullWidths.indices.map { index in
            let collapsedH = collapsedHeights?[index] ?? collapsedRowHeight
            return collapsedH + (height - collapsedH) * progress
        }
        let rowsTotalHeight = rowHeights.reduce(0, +) + CGFloat(max(0, rowHeights.count - 1)) * spacing
        let totalHeight = rowHeights.isEmpty ? collapsedWidth : rowsTotalHeight + railPadding * 2

        let railX: CGFloat
        if inward {
            let minBound = (visibleMinX ?? -.infinity) + 4
            let restingX = max(minBound, opticalEdge - panelGap - collapsedWidth)
            let expandedX = max(minBound, panel.minX + panelGap)
            railX = restingX + (expandedX - restingX) * progress
        } else {
            let entranceSlide = 6 * (1 - arrival)
            railX = opticalEdge - panelGap - railWidth + entranceSlide
        }

        let railTopY = panel.maxY - topInset
        let railRect = CGRect(x: railX, y: railTopY - totalHeight, width: railWidth, height: totalHeight)
        let innerWidth = max(0, railWidth - railPadding * 2)

        var tabs: [CGRect] = []
        var cursorTop = railRect.maxY - railPadding
        for index in fullWidths.indices {
            let h = rowHeights[index]
            let y = cursorTop - h
            tabs.append(CGRect(x: railRect.minX + railPadding, y: y, width: innerWidth, height: h))
            cursorTop = y - spacing
        }

        return Snapshot(
            window: railRect.insetBy(dx: -shadowInset, dy: -shadowInset),
            tabs: tabs,
            textOpacity: Double(progress),
            opacities: opacities
        )
    }

    static func isDrag(_ delta: CGPoint) -> Bool { hypot(delta.x, delta.y) > 4 }

    static func destination(source: Int, screenDeltaY: CGFloat, count: Int) -> Int {
        min(max(0, source + Int((-screenDeltaY / stride).rounded())), max(0, count - 1))
    }

    static func reordered(_ ids: [String], id: String, to index: Int) -> [String] {
        guard let source = ids.firstIndex(of: id) else { return ids }
        var result = ids
        result.remove(at: source)
        result.insert(id, at: min(max(0, index), result.count))
        return result
    }
}

struct SideTabPlacement {
    private(set) var inward = false
    private(set) var requestedInward = false
    private var initialized = false
    mutating func update(availableSpace: CGFloat, expandedWidth: CGFloat, canSwitch: Bool = true) {
        requestedInward = SideTabGeometry.expandsInward(
            availableSpace: availableSpace,
            expandedWidth: expandedWidth,
            wasInward: initialized && requestedInward
        )
        if !initialized || canSwitch { inward = requestedInward }
        initialized = true
    }
}

struct SideTabExpansion {
    private(set) var target: CGFloat = 0
    private var origin: CGFloat = 0
    private var started: TimeInterval = 0

    func progress(at time: TimeInterval) -> CGFloat {
        let t = min(1, max(0, (time - started) / SideTabGeometry.expansionDuration))
        let eased = DotistUnitCurve.liquidFluid(t)
        return origin + (target - origin) * CGFloat(eased)
    }

    mutating func setExpanded(_ expanded: Bool, at time: TimeInterval, reduceMotion: Bool) {
        let next: CGFloat = expanded ? 1 : 0
        let current = progress(at: time)
        if next != target { origin = current; started = time; target = next }
        if reduceMotion { origin = next; target = next }
    }

    mutating func freeze(at time: TimeInterval) {
        let current = progress(at: time)
        origin = current
        target = current
        started = time
    }
}

struct SideTabEntrance {
    static let duration = 0.18
    static let interval = 0.035
    static let maximumDelay = 0.28
    private struct Track {
        var origin: CGFloat = 0
        var target: CGFloat = 0
        var started: TimeInterval = 0
        func value(at time: TimeInterval) -> CGFloat {
            let t = min(1, max(0, (time - started) / SideTabEntrance.duration))
            return origin + (target - origin) * CGFloat(DotistUnitCurve.easeOut(t))
        }
    }
    private var tracks: [String: Track] = [:]

    mutating func update(ids: [String], visible: Bool, at time: TimeInterval, reduceMotion: Bool, stagger: Bool = true) {
        let target: CGFloat = visible ? 1 : 0
        let interval = stagger ? min(Self.interval, Self.maximumDelay / Double(max(1, ids.count - 1))) : 0
        let retained = Set(ids)
        tracks = tracks.filter { retained.contains($0.key) }
        for (index, id) in ids.enumerated() {
            var track = tracks[id] ?? Track()
            let current = track.value(at: time)
            if track.target != target {
                track.origin = current
                track.target = target
                track.started = time + (visible && current == 0 ? Double(index) * interval : 0)
            }
            if reduceMotion { track.origin = target; track.target = target; track.started = time }
            tracks[id] = track
        }
    }

    func values(ids: [String], at time: TimeInterval) -> [CGFloat] {
        ids.map { tracks[$0]?.value(at: time) ?? 0 }
    }
}

struct SideTabLayout: Equatable, Identifiable {
    let id: String
    let groupID: String?
    let name: String
    let rect: CGRect
    let fullWidth: CGFloat
    let dragged: Bool
    var opacity: Double = 1
    var interactive: Bool = true
}

/// Pure AppKit group row inside the unified floating Liquid Glass capsule rail.
/// In collapsed state, the selected row displays its full group name (CJK vertical upright, Latin rotated top-to-bottom)
/// below its color dot; unselected rows show clean color dots. Expanding smoothly cross-fades to horizontal labels.
@MainActor
final class SideTabItemView: FlippedView {
    let rowID: String
    var groupID: String?
    var onPointer: ((String, NSEvent.EventType, CGPoint) -> Void)?
    var onSelect: ((String?) -> Void)?

    private let hoverLayer = CAShapeLayer()
    private let sheenLayer = CAGradientLayer()
    private let sheenMask = CAShapeLayer()
    private let dropLayer = CAShapeLayer()
    private let dotLayer = CALayer()
    private let verticalLabelHost = FlippedView()
    private let verticalLabelView = SideTabVerticalTextView()
    private let labelClipView = FlippedView()
    private let labelView = OpticalTextView(title: "", size: 12.5, weight: .regular, language: "en", color: DotistDesign.muted)

    private var interactive = true
    private var rowName = ""
    private var selected = false
    private var isHovered = false
    private var isDropTarget = false
    private var isDragged = false
    private var isPressed = false
    private var lastCornerRadius: CGFloat = 6
    private var lastAppearance: NSAppearance?
    private var lastContrast: DotistColorContrast = .standard

    #if DEBUG
    var debugVerticalLabelBoundsSize: CGSize { verticalLabelView.bounds.size }
    var debugHorizontalLabelBoundsSize: CGSize { labelView.bounds.size }
    var debugHorizontalLabelLayerBacked: Bool { labelView.wantsLayer && labelView.layerContentsRedrawPolicy == .onSetNeedsDisplay }
    var debugVerticalLabelLayerBacked: Bool { verticalLabelView.wantsLayer && verticalLabelView.layerContentsRedrawPolicy == .onSetNeedsDisplay }
    #endif

    init(id: String) {
        self.rowID = id
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false

        hoverLayer.fillColor = NSColor.clear.cgColor
        hoverLayer.strokeColor = NSColor.clear.cgColor
        hoverLayer.lineWidth = 0
        layer?.addSublayer(hoverLayer)

        sheenMask.fillColor = NSColor.clear.cgColor
        sheenMask.strokeColor = NSColor.white.cgColor
        sheenMask.lineWidth = 0.75
        sheenLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        sheenLayer.endPoint = CGPoint(x: 0.5, y: 0.45)
        sheenLayer.mask = sheenMask
        sheenLayer.opacity = 0
        layer?.addSublayer(sheenLayer)

        dropLayer.fillColor = NSColor.clear.cgColor
        dropLayer.lineWidth = 1.25
        layer?.addSublayer(dropLayer)

        dotLayer.cornerCurve = .continuous
        layer?.addSublayer(dotLayer)

        verticalLabelHost.wantsLayer = true
        verticalLabelHost.layer?.masksToBounds = false
        verticalLabelHost.isHidden = true
        verticalLabelHost.addSubview(verticalLabelView)
        addSubview(verticalLabelHost)

        labelClipView.wantsLayer = true
        labelClipView.layer?.masksToBounds = true
        labelView.wantsLayer = true
        labelView.layerContentsRedrawPolicy = .onSetNeedsDisplay
        labelClipView.addSubview(labelView)
        addSubview(labelClipView)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityIdentifier("side-tab:\(id)")
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func accessibilityPerformPress() -> Bool {
        guard interactive else { return false }
        onSelect?(groupID)
        return true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard interactive else { return nil }
        let local = convert(point, from: superview)
        return bounds.contains(local) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        updateFeedbackChrome(animated: true, enteringPress: true)
        if interactive && !DotistMotion.shouldReduceMotion && bounds.width > 1 {
            animatePressScale(DotistButtonFeedback.defaultPressScale, duration: DotistButtonFeedback.pressInDuration)
        }
        send(event)
    }

    override func mouseDragged(with event: NSEvent) { send(event) }

    override func mouseUp(with event: NSEvent) {
        isPressed = false
        updateFeedbackChrome(animated: true, enteringPress: false)
        if !DotistMotion.shouldReduceMotion {
            animatePressScale(1.0, duration: DotistButtonFeedback.releaseDuration)
        }
        send(event)
    }

    private func updateFeedbackChrome(animated: Bool, enteringPress: Bool) {
        let localBounds = bounds
        guard localBounds.width > 1, localBounds.height > 1 else { return }
        let resolvedAppearance = lastAppearance ?? effectiveAppearance
        let isDark = DotistColorScheme.from(resolvedAppearance) == .dark
        let solid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency || lastContrast == .increased
        let cornerR = min(lastCornerRadius, localBounds.width / 2, localBounds.height / 2)
        let pillPath = DotistContinuousPath.roundedRect(in: localBounds, cornerRadius: cornerR)

        let state: DotistButtonFeedback.InteractionState
        if isPressed && interactive {
            state = .press
        } else if isHovered && !selected && !isDropTarget {
            state = .hover
        } else {
            state = .rest
        }
        let spec = DotistButtonFeedback.resolve(state: state, isDark: isDark, solid: solid, style: .luminous)

        let fillCG: CGColor
        let strokeCG: CGColor
        let lineWidth: CGFloat
        let showPath: Bool
        let sheenCG: CGColor
        let sheenOpacity: Float

        if isDragged && !isPressed {
            fillCG = NSColor.white.withAlphaComponent(isDark ? 0.18 : 0.72).cgColor
            strokeCG = NSColor.clear.cgColor
            lineWidth = 0
            showPath = true
            sheenCG = NSColor.clear.cgColor
            sheenOpacity = 0
        } else if state != .rest {
            fillCG = DotistDesign.resolve(spec.fill, in: resolvedAppearance)
            strokeCG = DotistDesign.resolve(spec.borderColor, in: resolvedAppearance)
            lineWidth = spec.borderWidth
            showPath = true
            sheenCG = DotistDesign.resolve(spec.topSheenColor, in: resolvedAppearance)
            sheenOpacity = spec.topSheenColor.alphaComponent > 0.001 ? 1.0 : 0.0
        } else {
            fillCG = NSColor.clear.cgColor
            strokeCG = NSColor.clear.cgColor
            lineWidth = 0
            showPath = false
            sheenCG = NSColor.clear.cgColor
            sheenOpacity = 0
        }

        let insetStrokeRect = localBounds.insetBy(dx: max(0.25, lineWidth * 0.5), dy: max(0.25, lineWidth * 0.5))
        let strokePath = showPath
            ? DotistContinuousPath.roundedRect(in: insetStrokeRect, cornerRadius: max(0, cornerR - max(0.25, lineWidth * 0.5)))
            : nil
        let sheenPath = sheenOpacity > 0
            ? DotistContinuousPath.roundedRect(in: localBounds.insetBy(dx: 0.75, dy: 0.75), cornerRadius: max(0, cornerR - 0.75))
            : nil

        let apply = {
            self.hoverLayer.frame = localBounds
            self.hoverLayer.path = lineWidth > 0 ? strokePath : (showPath ? pillPath : nil)
            self.hoverLayer.fillColor = fillCG
            self.hoverLayer.strokeColor = strokeCG
            self.hoverLayer.lineWidth = lineWidth
            self.sheenLayer.frame = localBounds
            self.sheenMask.frame = localBounds
            self.sheenMask.path = sheenPath
            let transparentSheen = sheenCG.copy(alpha: 0) ?? NSColor.white.withAlphaComponent(0).cgColor
            self.sheenLayer.colors = [sheenCG, transparentSheen]
            self.sheenLayer.opacity = sheenOpacity
        }
        if animated && !DotistMotion.shouldReduceMotion && window?.isVisible == true {
            CATransaction.begin()
            CATransaction.setAnimationDuration(enteringPress ? DotistButtonFeedback.pressInDuration : DotistButtonFeedback.releaseDuration)
            CATransaction.setAnimationTimingFunction(DotistMotion.snappyEaseOut)
            apply()
            CATransaction.commit()
        } else {
            DotistMotion.disableActions(apply)
        }
    }

    private func animatePressScale(_ scale: CGFloat, duration: TimeInterval) {
        let target: NSView = !verticalLabelHost.isHidden ? verticalLabelView : labelClipView
        guard let targetLayer = target.layer else { return }
        let cx = target.bounds.midX
        let cy = target.bounds.midY
        var t = CATransform3DIdentity
        if abs(scale - 1.0) > 0.001 {
            t = CATransform3DTranslate(t, cx, cy, 0)
            t = CATransform3DScale(t, scale, scale, 1)
            t = CATransform3DTranslate(t, -cx, -cy, 0)
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(DotistMotion.snappyEaseOut)
        targetLayer.transform = t
        CATransaction.commit()
    }

    private func send(_ event: NSEvent) {
        guard interactive else { return }
        let screenPoint = event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
        onPointer?(rowID, event.type, screenPoint)
    }

    func configure(
        row: SideTabLayout,
        language: String,
        color: DotistGroupColor,
        selected: Bool,
        hovered: Bool,
        dropTarget: Bool,
        innerCornerRadius: CGFloat,
        expansionProgress: CGFloat,
        textOpacity: Double,
        isInward: Bool = false,
        showCollapsedLabel: Bool = true,
        contrast: DotistColorContrast,
        appearance: NSAppearance?
    ) {
        self.groupID = row.groupID
        self.interactive = row.interactive
        self.rowName = row.name
        self.selected = selected
        self.isHovered = hovered
        self.isDropTarget = dropTarget
        self.isDragged = row.dragged
        self.lastCornerRadius = innerCornerRadius
        self.lastAppearance = appearance
        self.lastContrast = contrast

        let resolvedAppearance = appearance ?? effectiveAppearance
        let p = min(1, max(0, expansionProgress))
        let size = CGSize(width: row.rect.width, height: row.rect.height)
        let localBounds = CGRect(origin: .zero, size: size)
        let cornerR = min(innerCornerRadius, size.width / 2, size.height / 2)

        var dropFillCG = NSColor.clear.cgColor
        var dropStrokeCG = NSColor.clear.cgColor
        var dotCG = NSColor.clear.cgColor

        resolvedAppearance.performAsCurrentDrawingAppearance {
            if dropTarget {
                dropFillCG = DotistDesign.accent.withAlphaComponent(contrast == .increased ? 0.26 : 0.18).cgColor
                dropStrokeCG = DotistDesign.accent.withAlphaComponent(contrast == .increased ? 0.72 : 0.55).cgColor
            }
            if color != .none {
                let swatch = DotistTheme.swatch(color)
                let dotAlpha: CGFloat = (selected || hovered || dropTarget || contrast == .increased) ? 1.0 : 0.78
                dotCG = swatch.withAlphaComponent(dotAlpha).cgColor
            } else {
                let dotAlpha: CGFloat = selected ? 0.88 : hovered ? 0.68 : (contrast == .increased ? 0.72 : 0.38)
                dotCG = DotistDesign.ink.withAlphaComponent(dotAlpha).cgColor
            }
        }

        let hasVerticalName = selected && showCollapsedLabel && !row.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // Clean two-stage fluid handoff:
        // Stage 1 (p: 0.00 -> 0.32): vertical name softly scales down & fades out without ever truncating.
        // Breath gap (p: 0.32 -> 0.36): zero double-text overlap.
        // Stage 2 (p: 0.36 -> 1.00): horizontal dot + label glide smoothly into resting position.
        let vRaw = min(1, max(0, p / 0.32))
        let vEaseOut = 1 - vRaw * vRaw * (3 - 2 * vRaw)
        let hRaw = textOpacity <= 0 ? 0 : CGFloat(min(1, max(0, (textOpacity - 0.36) / 0.64)))
        let hEaseIn = hRaw * hRaw * (3 - 2 * hRaw)
        let isMorphing = p > 0.001 && p < 0.999

        let dotW: CGFloat
        let dotH: CGFloat
        let dotCenterX: CGFloat
        let dotCenterY: CGFloat
        let dotOpacity: Float

        if hasVerticalName {
            dotW = 8
            dotH = 8
            dotCenterX = 12
            dotCenterY = size.height / 2
            dotOpacity = Float(hEaseIn)
        } else {
            dotW = selected ? (6 + 2 * p) : (7.5 + 0.5 * p)
            dotH = selected ? (16 - 8 * p) : (7.5 + 0.5 * p)
            let collapsedCX = size.width / 2
            let expandedCX: CGFloat = 12
            dotCenterX = collapsedCX + (expandedCX - collapsedCX) * p
            dotCenterY = size.height / 2
            dotOpacity = 1
        }

        let rawDotX = dotCenterX - dotW / 2
        let rawDotY = dotCenterY - dotH / 2
        let dotRect = CGRect(
            x: isMorphing ? rawDotX : rawDotX.roundedToPixel,
            y: isMorphing ? rawDotY : rawDotY.roundedToPixel,
            width: dotW,
            height: dotH
        )

        DotistMotion.disableActions {
            dropLayer.frame = localBounds
            dropLayer.path = dropTarget
                ? DotistContinuousPath.roundedRect(in: localBounds.insetBy(dx: 0.75, dy: 0.75), cornerRadius: max(3, cornerR - 0.75))
                : nil
            dropLayer.fillColor = dropFillCG
            dropLayer.strokeColor = dropStrokeCG

            dotLayer.frame = dotRect
            dotLayer.cornerRadius = min(dotW, dotH) / 2
            dotLayer.backgroundColor = dotCG
            dotLayer.opacity = dotOpacity

            layer?.opacity = Float(row.opacity)
        }
        updateFeedbackChrome(animated: false, enteringPress: isPressed)

        let collapsedInnerWidth = SideTabGeometry.collapsedWidth - SideTabGeometry.railPadding * 2
        let verticalAlpha = hasVerticalName ? vEaseOut : 0
        if verticalAlpha > 0.005 {
            let vPad: CGFloat = 6
            let stableH = max(24, SideTabVerticalLayout.collapsedHeight(name: row.name, language: language, selected: true) - vPad * 2)
            let fixedVSize = CGSize(width: collapsedInnerWidth, height: stableH)
            verticalLabelView.text = row.name
            verticalLabelView.language = language
            verticalLabelView.textColor = DotistDesign.ink
            verticalLabelView.restingHeight = stableH
            // Anchor the vertical label to its resting horizontal coordinate so outward expansion
            // never drags it sideways while dissolving; keep verticalLabelView at a constant GPU-cached
            // bounds size and apply scale strictly to its layer without ever mutating a scaled view's frame.
            let hostX = isInward ? 0 : (size.width - collapsedInnerWidth)
            let hostFrame = CGRect(
                x: hostX,
                y: (size.height - stableH) / 2,
                width: collapsedInnerWidth,
                height: stableH
            )
            DotistMotion.disableActions {
                if verticalLabelHost.isHidden { verticalLabelHost.isHidden = false }
                if verticalLabelHost.frame != hostFrame {
                    verticalLabelHost.frame = hostFrame
                }
                if verticalLabelView.bounds.size != fixedVSize {
                    verticalLabelView.layer?.transform = CATransform3DIdentity
                    verticalLabelView.frame = CGRect(origin: .zero, size: fixedVSize)
                }
                verticalLabelView.alphaValue = verticalAlpha
                if !isPressed, let vLayer = verticalLabelView.layer {
                    let s = 0.88 + 0.12 * verticalAlpha
                    if abs(s - 1.0) > 0.002 {
                        let cx = fixedVSize.width / 2
                        let cy = fixedVSize.height / 2
                        var t = CATransform3DIdentity
                        t = CATransform3DTranslate(t, cx, cy, 0)
                        t = CATransform3DScale(t, s, s, 1)
                        t = CATransform3DTranslate(t, -cx, -cy, 0)
                        vLayer.transform = t
                    } else {
                        vLayer.transform = CATransform3DIdentity
                    }
                }
            }
        } else {
            DotistMotion.disableActions {
                if !verticalLabelHost.isHidden { verticalLabelHost.isHidden = true }
                if !isPressed {
                    verticalLabelView.layer?.transform = CATransform3DIdentity
                }
            }
        }

        // Keep horizontal OpticalTextView at a constant GPU-cached bounds size (fullLabelWidth x height)
        // so morphing row height/width performs 0 CPU text redraws and 0 vertical 0.5pt pixel-snapping jumps.
        let horizontalAlpha = hEaseIn
        let fixedLabelWidth = max(0, row.fullWidth - SideTabGeometry.railPadding * 2 - 30)
        let fixedLabelHeight = SideTabGeometry.height
        let targetClipFrame = CGRect(
            x: 22,
            y: 0,
            width: max(0, size.width - 30),
            height: size.height
        )
        let targetLabelFrame = CGRect(
            x: 0,
            y: (size.height - fixedLabelHeight) / 2,
            width: fixedLabelWidth,
            height: fixedLabelHeight
        )
        labelView.title = row.name
        labelView.language = language
        labelView.weight = (selected || dropTarget) ? .semibold : .regular
        labelView.textColor = (selected || hovered || dropTarget || contrast == .increased) ? DotistDesign.ink : DotistDesign.muted
        DotistMotion.disableActions {
            if labelClipView.frame != targetClipFrame {
                labelClipView.frame = targetClipFrame
            }
            if labelView.frame != targetLabelFrame {
                labelView.frame = targetLabelFrame
            }
            if abs(labelView.alphaValue - horizontalAlpha) > 0.001 {
                labelView.alphaValue = horizontalAlpha
            }
        }

        setAccessibilityHidden(!row.interactive)
        setAccessibilityLabel(row.name)
        setAccessibilitySelected(selected)
    }
}

private extension CGFloat {
    var roundedToPixel: CGFloat { (self * 2).rounded() / 2 }
}

/// Pure AppKit canvas hosting the unified floating Liquid Glass capsule rail,
/// its physical specular rim, sliding concentric selection pill, and all group rows.
@MainActor
final class SideTabsCanvasView: FlippedView {
    var screenHitRects: [CGRect]?
    var onPointer: ((String, NSEvent.EventType, CGPoint) -> Void)?
    var onSelect: ((String?) -> Void)?

    private let railGlassView = NSGlassEffectView()
    private let railFallbackLayer = CAShapeLayer()
    private let railOuterBevelGradient = CAGradientLayer()
    private let railOuterBevelMask = CAShapeLayer()
    private let railInnerSpecularGradient = CAGradientLayer()
    private let railInnerSpecularMask = CAShapeLayer()
    private let railContentHost = FlippedView()
    private let trackLayer = CALayer()
    private let selectionSliderLayer = CAGradientLayer()
    private let sliderInnerSpecularLayer = CAShapeLayer()
    private var itemViews: [String: SideTabItemView] = [:]
    private var previousFrames: [String: CGRect] = [:]
    private var lastSelectedRowID: String?
    private var lastSliderFrame: CGRect = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = false

        railFallbackLayer.lineWidth = 0.75
        layer?.addSublayer(railFallbackLayer)

        railGlassView.wantsLayer = true
        if #available(macOS 27.0, *) {
            let selector = NSSelectorFromString("setEffectIsInteractive:")
            if railGlassView.responds(to: selector) {
                railGlassView.setValue(true, forKey: "effectIsInteractive")
            }
        }
        addSubview(railGlassView)

        railOuterBevelMask.fillColor = NSColor.clear.cgColor
        railOuterBevelMask.strokeColor = NSColor.white.cgColor
        railOuterBevelMask.lineWidth = 0.6
        railOuterBevelGradient.startPoint = CGPoint(x: 0.5, y: 0.0)
        railOuterBevelGradient.endPoint = CGPoint(x: 0.5, y: 1.0)
        railOuterBevelGradient.mask = railOuterBevelMask
        railOuterBevelGradient.isHidden = true
        layer?.addSublayer(railOuterBevelGradient)

        railInnerSpecularMask.fillColor = NSColor.clear.cgColor
        railInnerSpecularMask.strokeColor = NSColor.white.cgColor
        railInnerSpecularMask.lineWidth = 0.75
        railInnerSpecularGradient.startPoint = CGPoint(x: 0.25, y: 0.0)
        railInnerSpecularGradient.endPoint = CGPoint(x: 0.75, y: 1.0)
        railInnerSpecularGradient.mask = railInnerSpecularMask
        railInnerSpecularGradient.isHidden = true
        layer?.addSublayer(railInnerSpecularGradient)

        railContentHost.wantsLayer = true
        railContentHost.layer?.masksToBounds = false

        trackLayer.cornerCurve = .continuous
        railContentHost.layer?.addSublayer(trackLayer)

        selectionSliderLayer.cornerCurve = .continuous
        selectionSliderLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        selectionSliderLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        selectionSliderLayer.shadowColor = NSColor.black.cgColor
        selectionSliderLayer.shadowOffset = CGSize(width: 0, height: -1.5)
        selectionSliderLayer.shadowRadius = 4.5
        railContentHost.layer?.addSublayer(selectionSliderLayer)

        sliderInnerSpecularLayer.fillColor = NSColor.clear.cgColor
        sliderInnerSpecularLayer.lineWidth = 0.5
        selectionSliderLayer.addSublayer(sliderInnerSpecularLayer)

        addSubview(railContentHost)
    }

    required init?(coder: NSCoder) { nil }
    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if let screenHitRects, let window {
            let windowPoint = superview?.convert(point, to: nil) ?? point
            let screenPoint = window.convertPoint(toScreen: windowPoint)
            guard screenHitRects.contains(where: { $0.contains(screenPoint) }) else { return nil }
        }
        return super.hitTest(point)
    }

    func update(
        rows: [SideTabLayout],
        size: CGSize,
        language: String,
        selectedGroupID: String?,
        hovered: String?,
        dropTarget: String?,
        isInward: Bool = false,
        inwardProgress: CGFloat,
        textOpacity: Double,
        opacity: UInt8,
        material: DotistPanelMaterial = .regular,
        showCollapsedLabels: Bool = true,
        reduceMotion: Bool,
        reduceTransparency: Bool,
        contrast: DotistColorContrast,
        color: (String?) -> DotistGroupColor,
        visible: Bool = true,
        isReordering: Bool = false,
        appearanceOverride: NSAppearance? = nil
    ) {
        if let appearanceOverride { appearance = appearanceOverride }
        setAccessibilityHidden(!visible)

        let resolvedAppearance = appearanceOverride ?? effectiveAppearance
        let isDark = DotistColorScheme.from(resolvedAppearance) == .dark
        let profile = DotistDisplayOptics.profile(for: window)
        let sdrBlend = 1.0 - min(1.0, max(0.0, profile.headroom))
        let useLiveGlass = !reduceTransparency && contrast != .increased && window != nil
        let progress = CGFloat(min(1, max(0, textOpacity)))
        let alpha: Float = (reduceTransparency || contrast == .increased) ? 1.0 : Float(min(100, opacity)) / 100.0

        let visibleRows = rows.filter { $0.opacity > 0 }
        let activeIDs = Set(visibleRows.map(\.id))
        let railOpacity = Float(visibleRows.map(\.opacity).max() ?? 0)

        // Always size the outer glass capsule from ALL rows (not just rows whose stagger started)
        // so the capsule height never jumps row-by-row during entrance or dismissal.
        let railRect: CGRect
        if let first = rows.first {
            let union = rows.dropFirst().reduce(first.rect) { $0.union($1.rect) }
            let rawTop = size.height - union.maxY - SideTabGeometry.railPadding
            let rawLeft = union.minX - SideTabGeometry.railPadding
            let rawWidth = union.width + SideTabGeometry.railPadding * 2
            let rawHeight = union.height + SideTabGeometry.railPadding * 2
            railRect = CGRect(x: rawLeft, y: rawTop, width: rawWidth, height: rawHeight)
        } else {
            railRect = CGRect(origin: .zero, size: size)
        }

        let outerR = SideTabGeometry.outerCornerRadius(for: railRect.width, progress: progress)
        let innerR = SideTabGeometry.innerCornerRadius(for: outerR)
        let selectedColor = color(selectedGroupID)

        if useLiveGlass {
            if railGlassView.contentView !== railContentHost {
                railContentHost.removeFromSuperview()
                railGlassView.contentView = railContentHost
            }
        } else {
            if railGlassView.contentView === railContentHost {
                railGlassView.contentView = nil
            }
            if railContentHost.superview !== self {
                addSubview(railContentHost)
            }
        }

        var glassTintNS: NSColor? = nil
        var fallbackFillCG = NSColor.clear.cgColor
        var fallbackStrokeCG = NSColor.clear.cgColor
        var trackFillCG = NSColor.clear.cgColor
        var sliderTopCG = NSColor.clear.cgColor
        var sliderBottomCG = NSColor.clear.cgColor
        var sliderBorderCG = NSColor.clear.cgColor
        var sliderInnerSpecularCG = NSColor.clear.cgColor
        var sliderShadowOpacity: Float = 0

        var outerBevelColors: [CGColor] = []
        var innerSpecColors: [CGColor] = []

        resolvedAppearance.performAsCurrentDrawingAppearance {
            if useLiveGlass {
                // Continuous HDR/SDR crystal-gloss tinting matching FloatingSurfaceView & TransientGlassView.
                if selectedColor == .none {
                    glassTintNS = DotistDisplayOptics.neutralGlassTint(isDark: isDark, profile: profile, isSatellite: true)
                } else {
                    glassTintNS = DotistTheme.tint(selectedColor, isDark ? .dark : .light, profile: profile, largeSurface: false)
                }
                trackFillCG = (isDark
                    ? NSColor.black.withAlphaComponent(profile.isHDRCapable ? 0.14 : 0.18)
                    : NSColor(srgbRed: 0.08, green: 0.11, blue: 0.16, alpha: 0.026 + 0.016 * sdrBlend)).cgColor
                if isDark {
                    let ipsBoost: CGFloat = profile.isHDRCapable ? 0 : 0.06
                    outerBevelColors = [
                        NSColor.white.withAlphaComponent(0.20 + 0.10 * sdrBlend + ipsBoost).cgColor,
                        NSColor.white.withAlphaComponent(0.06 + 0.04 * sdrBlend).cgColor,
                        NSColor.black.withAlphaComponent(0.28).cgColor
                    ]
                    innerSpecColors = [
                        NSColor.white.withAlphaComponent(0.22 + 0.08 * sdrBlend + ipsBoost).cgColor,
                        NSColor.white.withAlphaComponent(0.03).cgColor,
                        NSColor.white.withAlphaComponent(0.11 + 0.05 * sdrBlend).cgColor
                    ]
                } else {
                    let slate = NSColor(srgbRed: 0.07, green: 0.105, blue: 0.165, alpha: 1)
                    outerBevelColors = [
                        slate.withAlphaComponent(0.035 + 0.055 * sdrBlend).cgColor,
                        slate.withAlphaComponent(0.045 + 0.060 * sdrBlend).cgColor,
                        slate.withAlphaComponent(0.060 + 0.075 * sdrBlend).cgColor
                    ]
                    innerSpecColors = [
                        NSColor.white.withAlphaComponent(0.56 + 0.28 * sdrBlend).cgColor,
                        NSColor.white.withAlphaComponent(0.12 + 0.08 * sdrBlend).cgColor,
                        NSColor.white.withAlphaComponent(0.28 + 0.18 * sdrBlend).cgColor
                    ]
                }
            } else {
                let base = DotistDesign.paper
                let tinted = selectedColor == .none ? base : DotistTheme.mix(base, with: DotistTheme.swatch(selectedColor), by: isDark ? 0.14 : 0.08)
                fallbackFillCG = tinted.cgColor
                fallbackStrokeCG = DotistDesign.rule.withAlphaComponent(contrast == .increased ? 0.8 : 0.45).cgColor
            }

            // Luminous translucent crystal lens slider (top specular sheen + translucent body + crisp refractive edge).
            if isDark {
                let ipsLift: CGFloat = profile.isHDRCapable ? 0 : 0.04
                let topA: CGFloat = contrast == .increased ? 0.38 : (0.27 + 0.04 * sdrBlend + ipsLift)
                let botA: CGFloat = contrast == .increased ? 0.25 : (0.16 + 0.03 * sdrBlend + ipsLift * 0.6)
                sliderTopCG = NSColor.white.withAlphaComponent(topA).cgColor
                sliderBottomCG = NSColor.white.withAlphaComponent(botA).cgColor
                sliderBorderCG = NSColor.white.withAlphaComponent(0.30 + 0.08 * sdrBlend + ipsLift).cgColor
                sliderInnerSpecularCG = NSColor.white.withAlphaComponent(0.15 + 0.06 * sdrBlend).cgColor
                sliderShadowOpacity = 0.24
            } else {
                let topBase = selectedColor == .none
                    ? NSColor.white
                    : DotistTheme.mix(.white, with: DotistTheme.swatch(selectedColor), by: 0.05)
                let botBase = selectedColor == .none
                    ? NSColor(srgbRed: 0.95, green: 0.968, blue: 0.992, alpha: 1)
                    : DotistTheme.mix(NSColor(srgbRed: 0.95, green: 0.968, blue: 0.992, alpha: 1), with: DotistTheme.swatch(selectedColor), by: 0.09)
                sliderTopCG = topBase.withAlphaComponent(0.90 + 0.06 * sdrBlend).cgColor
                sliderBottomCG = botBase.withAlphaComponent(0.76 + 0.12 * sdrBlend).cgColor
                sliderBorderCG = NSColor(srgbRed: 0.07, green: 0.105, blue: 0.165, alpha: 0.065 + 0.050 * sdrBlend).cgColor
                sliderInnerSpecularCG = NSColor.white.withAlphaComponent(0.68 + 0.18 * sdrBlend).cgColor
                sliderShadowOpacity = Float(0.10 + 0.05 * sdrBlend)
            }
        }

        DotistMotion.disableActions {
            let hideGlass = !useLiveGlass || railOpacity <= 0
            if railGlassView.isHidden != hideGlass { railGlassView.isHidden = hideGlass }
            if useLiveGlass {
                let targetStyle: NSGlassEffectView.Style = material == .clear ? .clear : .regular
                if railGlassView.frame != railRect { railGlassView.frame = railRect }
                if railGlassView.style != targetStyle { railGlassView.style = targetStyle }
                if abs(railGlassView.cornerRadius - outerR) > 0.01 { railGlassView.cornerRadius = outerR }
                if railGlassView.tintColor != glassTintNS { railGlassView.tintColor = glassTintNS }
                // Keep NSGlassEffectView at full 1.0 optical clarity (modulated only by entrance/dismiss fade),
                // matching FloatingSurfaceView so Apple's GPU Liquid Glass shader stays vibrant.
                if abs(railGlassView.alphaValue - CGFloat(railOpacity)) > 0.001 {
                    railGlassView.alphaValue = CGFloat(railOpacity)
                }
                if railContentHost.frame != railGlassView.bounds { railContentHost.frame = railGlassView.bounds }
                if trackLayer.isHidden { trackLayer.isHidden = false }
                if trackLayer.frame != railContentHost.bounds { trackLayer.frame = railContentHost.bounds }
                if abs(trackLayer.cornerRadius - outerR) > 0.01 { trackLayer.cornerRadius = outerR }
                trackLayer.backgroundColor = trackFillCG

                let showCrystalBevel = railOpacity > 0 && !outerBevelColors.isEmpty
                if railOuterBevelGradient.isHidden != !showCrystalBevel { railOuterBevelGradient.isHidden = !showCrystalBevel }
                if railInnerSpecularGradient.isHidden != !showCrystalBevel { railInnerSpecularGradient.isHidden = !showCrystalBevel }
                if showCrystalBevel {
                    let localRect = CGRect(origin: .zero, size: railRect.size)
                    railOuterBevelGradient.frame = railRect
                    railOuterBevelMask.frame = localRect
                    railOuterBevelMask.path = DotistContinuousPath.roundedRect(
                        in: localRect.insetBy(dx: 0.3, dy: 0.3),
                        cornerRadius: max(1, outerR - 0.3)
                    )
                    railOuterBevelGradient.colors = outerBevelColors
                    railOuterBevelGradient.opacity = railOpacity

                    railInnerSpecularGradient.frame = railRect
                    railInnerSpecularMask.frame = localRect
                    railInnerSpecularMask.path = DotistContinuousPath.roundedRect(
                        in: localRect.insetBy(dx: 0.95, dy: 0.95),
                        cornerRadius: max(1, outerR - 0.95)
                    )
                    railInnerSpecularGradient.colors = innerSpecColors
                    railInnerSpecularGradient.opacity = railOpacity
                }
            } else {
                if railContentHost.frame != railRect { railContentHost.frame = railRect }
                if !trackLayer.isHidden { trackLayer.isHidden = true }
                if !railOuterBevelGradient.isHidden { railOuterBevelGradient.isHidden = true }
                if !railInnerSpecularGradient.isHidden { railInnerSpecularGradient.isHidden = true }
            }

            let hideFallback = useLiveGlass || railOpacity <= 0
            if railFallbackLayer.isHidden != hideFallback { railFallbackLayer.isHidden = hideFallback }
            if !useLiveGlass {
                railFallbackLayer.frame = railRect
                railFallbackLayer.path = DotistContinuousPath.roundedRect(
                    in: CGRect(origin: .zero, size: railRect.size).insetBy(dx: 0.375, dy: 0.375),
                    cornerRadius: max(1, outerR - 0.375)
                )
                railFallbackLayer.fillColor = fallbackFillCG
                railFallbackLayer.strokeColor = fallbackStrokeCG
                railFallbackLayer.opacity = alpha * railOpacity
            }
        }

        for (id, view) in itemViews where !activeIDs.contains(id) {
            view.removeFromSuperview()
            itemViews.removeValue(forKey: id)
            previousFrames.removeValue(forKey: id)
        }

        var selectedRowID: String?
        var selectedSliderFrame: CGRect?

        for row in visibleRows {
            let item: SideTabItemView
            if let existing = itemViews[row.id] {
                item = existing
            } else {
                item = SideTabItemView(id: row.id)
                railContentHost.addSubview(item)
                itemViews[row.id] = item
            }
            item.onPointer = onPointer
            item.onSelect = onSelect

            let topInCanvas = size.height - row.rect.maxY
            let targetFrame = CGRect(
                x: row.rect.minX - railRect.minX,
                y: topInCanvas - railRect.minY,
                width: row.rect.width,
                height: row.rect.height
            )

            // Animate vertical reorder slides smoothly ONLY during actual drag reorder;
            // keep expansion/collapse morph frames locked 1:1 to the 120Hz display link.
            if isReordering,
               let oldFrame = previousFrames[row.id],
               abs(oldFrame.width - targetFrame.width) < 0.5,
               abs(oldFrame.height - targetFrame.height) < 0.5,
               abs(oldFrame.minY - targetFrame.minY) > 0.5,
               !reduceMotion, !row.dragged {
                item.frame = oldFrame
                DotistMotion.animate(duration: SideTabGeometry.reorderDuration, timing: .easeOut) {
                    item.animator().frame = targetFrame
                }
            } else if item.frame != targetFrame {
                DotistMotion.disableActions {
                    item.frame = targetFrame
                }
            }
            previousFrames[row.id] = targetFrame
            item.layer?.zPosition = row.dragged ? 2 : 1

            let isSelected = selectedGroupID == row.groupID
            if isSelected {
                selectedRowID = row.id
                selectedSliderFrame = targetFrame
            }

            item.configure(
                row: row,
                language: language,
                color: color(row.groupID),
                selected: isSelected,
                hovered: hovered == row.id,
                dropTarget: dropTarget == row.id,
                innerCornerRadius: innerR,
                expansionProgress: progress,
                textOpacity: textOpacity,
                isInward: isInward,
                showCollapsedLabel: showCollapsedLabels,
                contrast: contrast,
                appearance: resolvedAppearance
            )
        }

        if let sliderFrame = selectedSliderFrame, railOpacity > 0 {
            let sliderR = min(innerR, sliderFrame.width / 2, sliderFrame.height / 2)
            let sliderOpacity: Float = railOpacity
            let selectionChanged = lastSelectedRowID != nil && lastSelectedRowID != selectedRowID
            let shouldSlide = selectionChanged && !reduceMotion && lastSliderFrame != .zero && window?.isVisible == true

            let fromPos = selectionSliderLayer.presentation()?.position ?? selectionSliderLayer.position
            let fromBounds = selectionSliderLayer.presentation()?.bounds ?? selectionSliderLayer.bounds
            let fromRadius = selectionSliderLayer.presentation()?.cornerRadius ?? selectionSliderLayer.cornerRadius
            let fromColors = selectionSliderLayer.presentation()?.colors ?? selectionSliderLayer.colors

            let frameChanged = abs(lastSliderFrame.minX - sliderFrame.minX) > 0.01
                || abs(lastSliderFrame.minY - sliderFrame.minY) > 0.01
                || abs(lastSliderFrame.width - sliderFrame.width) > 0.01
                || abs(lastSliderFrame.height - sliderFrame.height) > 0.01

            let targetColors: [CGColor] = [sliderTopCG, sliderBottomCG]
            DotistMotion.disableActions {
                // Only update model geometry when it actually changed so redundant sync calls
                // (e.g. async Combine sink or mouse-move) never cancel a running slide animation.
                if frameChanged || selectionSliderLayer.isHidden {
                    selectionSliderLayer.frame = sliderFrame
                }
                selectionSliderLayer.cornerCurve = .continuous
                selectionSliderLayer.cornerRadius = sliderR
                selectionSliderLayer.colors = targetColors
                selectionSliderLayer.borderColor = sliderBorderCG
                selectionSliderLayer.borderWidth = 0.5
                selectionSliderLayer.shadowOpacity = sliderShadowOpacity * (useLiveGlass ? 1 : alpha)
                selectionSliderLayer.opacity = sliderOpacity
                selectionSliderLayer.isHidden = false

                let innerRect = CGRect(origin: .zero, size: sliderFrame.size)
                sliderInnerSpecularLayer.frame = innerRect
                sliderInnerSpecularLayer.path = DotistContinuousPath.roundedRect(
                    in: innerRect.insetBy(dx: 0.75, dy: 0.75),
                    cornerRadius: max(1, sliderR - 0.75)
                )
                sliderInnerSpecularLayer.strokeColor = sliderInnerSpecularCG
            }

            if shouldSlide {
                let group = CAAnimationGroup()
                group.duration = 0.22
                group.timingFunction = DotistMotion.snappyEaseOut

                let posAnim = CABasicAnimation(keyPath: "position")
                posAnim.fromValue = NSValue(point: fromPos)
                posAnim.toValue = NSValue(point: selectionSliderLayer.position)

                let boundsAnim = CABasicAnimation(keyPath: "bounds")
                boundsAnim.fromValue = NSValue(rect: fromBounds)
                boundsAnim.toValue = NSValue(rect: selectionSliderLayer.bounds)

                let radiusAnim = CABasicAnimation(keyPath: "cornerRadius")
                radiusAnim.fromValue = fromRadius
                radiusAnim.toValue = sliderR

                var animations: [CAAnimation] = [posAnim, boundsAnim, radiusAnim]
                if let fromColors {
                    let colorAnim = CABasicAnimation(keyPath: "colors")
                    colorAnim.fromValue = fromColors
                    colorAnim.toValue = targetColors
                    animations.append(colorAnim)
                }
                group.animations = animations
                selectionSliderLayer.add(group, forKey: "sliderSlide")
            } else if frameChanged && selectionSliderLayer.animation(forKey: "sliderSlide") != nil && !selectionChanged {
                // Width/height morphing on CADisplayLink takes ownership smoothly from any finished/stale slide.
                if abs(lastSliderFrame.width - sliderFrame.width) > 0.5 {
                    selectionSliderLayer.removeAnimation(forKey: "sliderSlide")
                }
            }
            lastSelectedRowID = selectedRowID
            lastSliderFrame = sliderFrame
        } else {
            DotistMotion.disableActions {
                selectionSliderLayer.removeAnimation(forKey: "sliderSlide")
                selectionSliderLayer.isHidden = true
            }
            lastSelectedRowID = nil
            lastSliderFrame = .zero
        }
    }
}

/// Callable offscreen entry point rendered via pure AppKit/CoreGraphics (zero SwiftUI ImageRenderer).
@MainActor
struct SideTabsSnapshot {
    let image: CGImage
    let tabs: [CGRect]
    let panelOffsetX: CGFloat

    static func render(
        names: [String],
        language: String,
        scheme: DotistColorScheme,
        inward: Bool,
        expanded: Bool,
        showLabels: Bool = true,
        opacity: UInt8 = 85,
        reduceTransparency: Bool = false,
        contrast: DotistColorContrast = .standard,
        selectedIndex: Int? = 0,
        entrance: [CGFloat]? = nil,
        color: @escaping (String?) -> DotistGroupColor = { _ in .teal }
    ) -> SideTabsSnapshot? {
        let widths = names.map { SideTabGeometry.expandedWidth(name: $0, language: language) }
        let collapsedHeights = names.enumerated().map { index, name in
            SideTabVerticalLayout.collapsedHeight(
                name: showLabels ? name : "",
                language: language,
                selected: index == selectedIndex
            )
        }
        let maxW = widths.max() ?? SideTabGeometry.collapsedWidth
        let panel = CGRect(x: maxW + SideTabGeometry.panelGap + 8, y: 0, width: 364, height: 620)
        let sample = SideTabGeometry.snapshot(
            panel: panel,
            fullWidths: widths,
            progress: expanded ? 1 : 0,
            inward: inward,
            selectedIndex: selectedIndex,
            entrance: entrance,
            collapsedHeights: collapsedHeights
        )
        let rows = names.enumerated().map { index, name in
            SideTabLayout(
                id: String(index),
                groupID: String(index),
                name: name,
                rect: sample.tabs[index].offsetBy(dx: -sample.window.minX, dy: -sample.window.minY),
                fullWidth: maxW,
                dragged: false,
                opacity: sample.opacities[index],
                interactive: sample.opacities[index] > 0
            )
        }
        let size = sample.window.size
        guard size.width > 0, size.height > 0 else { return nil }
        let appearanceName: NSAppearance.Name = scheme == .dark
            ? (contrast == .increased ? .accessibilityHighContrastDarkAqua : .darkAqua)
            : (contrast == .increased ? .accessibilityHighContrastAqua : .aqua)
        let appearance = NSAppearance(named: appearanceName)
        let canvas = SideTabsCanvasView(frame: CGRect(origin: .zero, size: size))
        canvas.appearance = appearance
        canvas.update(
            rows: rows,
            size: size,
            language: language,
            selectedGroupID: selectedIndex.map(String.init),
            hovered: nil,
            dropTarget: nil,
            isInward: inward,
            inwardProgress: inward ? CGFloat(sample.textOpacity) : 0,
            textOpacity: showLabels ? sample.textOpacity : 0,
            opacity: opacity,
            showCollapsedLabels: showLabels,
            reduceMotion: true,
            reduceTransparency: reduceTransparency,
            contrast: contrast,
            color: color,
            appearanceOverride: appearance
        )
        canvas.layoutSubtreeIfNeeded()

        let scale = 2
        let pxW = max(1, Int(ceil(size.width)) * scale)
        let pxH = max(1, Int(ceil(size.height)) * scale)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pxW,
            pixelsHigh: pxH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        rep.size = size
        if let appearance {
            appearance.performAsCurrentDrawingAppearance {
                canvas.cacheDisplay(in: canvas.bounds, to: rep)
            }
        } else {
            canvas.cacheDisplay(in: canvas.bounds, to: rep)
        }
        guard let cgImage = rep.cgImage else { return nil }
        return SideTabsSnapshot(
            image: cgImage,
            tabs: rows.map(\.rect),
            panelOffsetX: panel.minX - sample.window.minX
        )
    }
}

/// Separate target breaks the CADisplayLink retain cycle with SideTabsController.
@MainActor
private final class SideTabDisplayTarget: NSObject {
    weak var controller: SideTabsController?
    @objc func tick(_ link: CADisplayLink) {
        guard let controller else {
            link.invalidate()
            return
        }
        controller.synchronize()
    }
}

/// Anchored child panel displaying the unified floating Liquid Glass group rail beside the main task panel.
/// Automatically hides at rest when on the default "All" view (`groupID == nil`) and reveals on left-edge hover or task drag.
@MainActor
final class SideTabsController: NSObject {
    struct Environment {
        var time: @MainActor () -> TimeInterval = { CACurrentMediaTime() }
        var mouse: @MainActor () -> CGPoint = { NSEvent.mouseLocation }
        var mouseButtons: @MainActor () -> Int = { NSEvent.pressedMouseButtons }
        var visible: @MainActor (NSPanel) -> Bool = { $0.isVisible && $0.isOnActiveSpace }
        var visibleMinX: @MainActor (NSPanel) -> CGFloat = { ($0.screen ?? NSScreen.main)?.visibleFrame.minX ?? $0.frame.minX }
        var reduceMotion: @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        var desktopEvents = true
        var inputMonitors = true
    }

    private let environment: Environment
    private var entrance = SideTabEntrance()
    private(set) var renderedRows: [SideTabLayout] = []
    private(set) var renderedRailFrame: CGRect = .zero
    private let parent: NSPanel
    private let model: AppModel
    private let state: TaskPanelState
    private let motion: PanelMotion
    let window: NSPanel
    private let canvasView = SideTabsCanvasView()
    private let displayTarget = SideTabDisplayTarget()
    private(set) var displayLink: CADisplayLink?
    private var observers: [NSObjectProtocol] = []
    private var spaceObserver: NSObjectProtocol?
    private var observations: [AnyCancellable] = []
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var pointerInterest = CGRect.null
    private var pointerWasInside = false
    private var pointerAnimationRunning = false
    private var hiddenSynchronized = false
    private var hostVisibleCache: (windowVisible: Bool, value: Bool)?
    var isDisplayLinkPaused: Bool { displayLink?.isPaused ?? true }

    private(set) var expanded = false
    private var collapseWork: DispatchWorkItem?
    private var expansion = SideTabExpansion()
    private var press: (id: String, point: CGPoint, order: [String], expanded: Bool)?
    private var taskDragPoint: CGPoint?
    private(set) var dropTargetID: String?
    private var dragging = false
    private var deltaY: CGFloat = 0
    private var preview: [String]?
    private var pendingOrder: [String]?
    private var measuredWidths: [String: CGFloat] = [:]
    private var stopped = false
    private var placement = SideTabPlacement()
    private var childOrder: NSWindow.OrderingMode = .below

    init(parent: NSPanel, model: AppModel, state: TaskPanelState, motion: PanelMotion, environment: Environment = Environment()) {
        self.environment = environment
        self.parent = parent; self.model = model; self.state = state; self.motion = motion
        window = SideTabPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        window.identifier = NSUserInterfaceItemIdentifier("dotist.side-tabs")
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.alphaValue = 0
        window.isReleasedWhenClosed = false
        window.isMovable = false
        window.isMovableByWindowBackground = false
        window.collectionBehavior = parent.collectionBehavior

        canvasView.onPointer = { [weak self] id, type, point in
            self?.pointer(id, type: type, at: point)
        }
        canvasView.onSelect = { [weak self] groupID in
            self?.state.groupID = groupID
        }
        window.acceptsMouseMovedEvents = true
        parent.acceptsMouseMovedEvents = true
        window.contentView = canvasView
        parent.addChildWindow(window, ordered: .below)

        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification,
                     NSWindow.didChangeOcclusionStateNotification, NSWindow.didDeminiaturizeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if name != NSWindow.didMoveNotification && name != NSWindow.didResizeNotification {
                        self?.hostVisibleCache = nil
                    }
                    self?.synchronize()
                }
            })
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.synchronize() }
        })
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.hostVisibleCache = nil
                self?.synchronize()
            }
        }
        displayTarget.controller = self
        displayLink = parent.displayLink(target: displayTarget, selector: #selector(SideTabDisplayTarget.tick(_:)))
        displayLink?.isPaused = true
        displayLink?.add(to: .main, forMode: .common)

        let scheduleSync: () -> Void = { [weak self] in
            DispatchQueue.main.async { [weak self] in self?.synchronize() }
        }
        observations.append(model.$groups.dropFirst().sink { _ in scheduleSync() })
        observations.append(model.$settings.dropFirst().sink { _ in scheduleSync() })
        observations.append(model.$busy.removeDuplicates().dropFirst().sink { _ in scheduleSync() })
        observations.append(state.$groupID.removeDuplicates().dropFirst().sink { _ in scheduleSync() })
        observations.append(motion.$bubble.removeDuplicates().dropFirst().sink { _ in scheduleSync() })
        observations.append(motion.$animationInProgress.removeDuplicates().dropFirst().sink { _ in scheduleSync() })
        motion.idleAlphaDidChange = { [weak self] alpha, duration in
            self?.syncParentAlpha(alpha, duration: duration)
        }

        if environment.desktopEvents && environment.inputMonitors {
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp, .keyDown]) { [weak self] event in
                let eventType = event.type
                let keyCode: UInt16? = eventType == .keyDown ? event.keyCode : nil
                let location = event.locationInWindow
                let eventWindow = event.window
                let consume = MainActor.assumeIsolated { () -> Bool in
                    guard let self else { return false }
                    return self.shouldConsumeLocalEvent(type: eventType, keyCode: keyCode, locationInWindow: location, eventWindow: eventWindow)
                }
                return consume ? nil : event
            }
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp]) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handlePointerEvent(at: NSEvent.mouseLocation)
                }
            }
        }
        synchronize()
    }

    /// Testable entry point mirroring the local NSEvent monitor without invoking `NSEvent.keyCode` on mouse events.
    func handleLocalMonitorEvent(_ event: NSEvent) -> NSEvent? {
        let eventType = event.type
        let keyCode: UInt16? = eventType == .keyDown ? event.keyCode : nil
        let consume = shouldConsumeLocalEvent(
            type: eventType,
            keyCode: keyCode,
            locationInWindow: event.locationInWindow,
            eventWindow: event.window
        )
        return consume ? nil : event
    }

    private func shouldConsumeLocalEvent(
        type eventType: NSEvent.EventType,
        keyCode: UInt16?,
        locationInWindow location: CGPoint,
        eventWindow: NSWindow?
    ) -> Bool {
        if eventType == .keyDown, keyCode == 53, press != nil {
            cancelDrag()
            synchronize()
            return true
        }
        guard eventType != .keyDown else { return false }
        // Avoid redundant synchronize() when SideTabItemView handles clicks/drags on our own panel.
        if eventWindow === window && eventType != .mouseMoved {
            return false
        }
        let point = eventWindow?.convertPoint(toScreen: location) ?? NSEvent.mouseLocation
        handlePointerEvent(at: point)
        return false
    }

    isolated deinit { stop() }

    private func resolveHostVisible() -> Bool {
        guard environment.desktopEvents else { return environment.visible(parent) }
        let windowVisible = parent.isVisible
        if let cache = hostVisibleCache, cache.windowVisible == windowVisible { return cache.value }
        let value = environment.visible(parent)
        hostVisibleCache = (windowVisible, value)
        return value
    }

    private func syncParentAlpha(_ alpha: CGFloat, duration: TimeInterval) {
        guard !stopped else { return }
        let painted = resolveHostVisible() && renderedRows.contains { $0.opacity > 0 }
        guard painted else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            window.animator().alphaValue = alpha
        }
    }

    func handlePointerEvent(at point: CGPoint) {
        guard !stopped, !motion.bubble, !motion.animationInProgress else {
            pointerWasInside = false
            return
        }
        let inside = pointerInterest.contains(point)
        let shouldSynchronize = inside || pointerWasInside || press != nil || taskDragPoint != nil || dragging
            || expanded || collapseWork != nil || pointerAnimationRunning
        pointerWasInside = inside
        if shouldSynchronize { synchronize(mouse: point) }
    }

    @discardableResult
    func updateTaskDrop(at screenPoint: CGPoint) -> String? {
        guard !stopped else { return nil }
        taskDragPoint = screenPoint
        synchronize(mouse: screenPoint)
        guard let dropTargetID else { return nil }
        return dropTargetID == "all" ? DotistGroup.inboxID : dropTargetID
    }

    func endTaskDrop() {
        guard taskDragPoint != nil || dropTargetID != nil else { return }
        taskDragPoint = nil
        dropTargetID = nil
        synchronize()
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        collapseWork?.cancel(); collapseWork = nil
        motion.idleAlphaDidChange = nil
        observations.removeAll()
        displayLink?.invalidate(); displayLink = nil
        observers.forEach(NotificationCenter.default.removeObserver); observers.removeAll()
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }; spaceObserver = nil
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }; localMonitor = nil
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }; globalMonitor = nil
        parent.removeChildWindow(window); window.close()
    }

    private func cancelDrag() {
        press = nil; dragging = false; deltaY = 0; preview = nil
    }

    private func pointer(_ id: String, type: NSEvent.EventType, at point: CGPoint) {
        switch type {
        case .leftMouseDown:
            press = (id, point, model.visibleGroups.map(\.id), expanded)
        case .leftMouseDragged:
            guard let press else { return }
            let delta = CGPoint(x: point.x - press.point.x, y: point.y - press.point.y)
            if SideTabGeometry.isDrag(delta) { dragging = true }
            if dragging, let source = press.order.firstIndex(of: press.id) {
                expanded = true; collapseWork?.cancel(); collapseWork = nil
                deltaY = min(max(delta.y, -CGFloat(press.order.count - 1 - source) * SideTabGeometry.stride), CGFloat(source) * SideTabGeometry.stride)
                preview = SideTabGeometry.reordered(
                    press.order,
                    id: press.id,
                    to: SideTabGeometry.destination(source: source, screenDeltaY: deltaY, count: press.order.count)
                )
            }
        case .leftMouseUp:
            guard let press else { return }
            if dragging, let preview, let destination = preview.firstIndex(of: press.id), preview != press.order {
                pendingOrder = preview
                model.moveGroup(press.id, toIndex: destination)
            } else if !dragging {
                state.groupID = press.id == "all" ? nil : press.id
            }
            cancelDrag()
            collapseWork?.cancel(); collapseWork = nil
        default: break
        }
        synchronize()
    }

    func synchronize(mouse: CGPoint? = nil) {
        guard !stopped else { return }
        let hidden = motion.bubble || motion.animationInProgress
        if hidden && hiddenSynchronized {
            displayLink?.isPaused = true
            return
        }
        let hostVisible = resolveHostVisible()
        let mouse = taskDragPoint ?? mouse ?? environment.mouse()
        let groups = model.visibleGroups
        let ids = groups.map(\.id)
        if let press, press.order != ids { cancelDrag() }
        if let pendingOrder, pendingOrder == ids || !model.busy { self.pendingOrder = nil }
        let order = preview ?? pendingOrder ?? ids
        let names = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0.name) })
        let items = [(id: "all", groupID: Optional<String>.none, name: model.text("全部"))] + order.compactMap { id in
            names[id].map { (id: id, groupID: Optional(id), name: $0) }
        }
        let widths = items.map { item -> CGFloat in
            let name = item.name
            let key = "\(DotistDesign.fontCacheKey)|\(model.language)|\(name)"
            if let measured = measuredWidths[key] { return measured }
            let measured = SideTabGeometry.expandedWidth(name: name, language: model.language)
            measuredWidths[key] = measured
            return measured
        }
        let maxWidth = max(SideTabGeometry.collapsedWidth, widths.max() ?? SideTabGeometry.collapsedWidth)
        let frame = parent.frame
        let visibleMinX = environment.visibleMinX(parent)
        let now = environment.time()
        placement.update(
            availableSpace: frame.minX - visibleMinX,
            expandedWidth: maxWidth,
            canSwitch: press == nil && taskDragPoint == nil
        )
        let inward = placement.inward
        let baseVisible = hostVisible && !motion.bubble && !motion.animationInProgress
        let isAllSelected = (state.groupID == nil)
        let settleTabs = environment.reduceMotion() || !hostVisible || motion.animationInProgress
        let selectedIndex = items.firstIndex { $0.groupID == state.groupID }
        let collapsedHeights = items.enumerated().map { index, item in
            SideTabVerticalLayout.collapsedHeight(
                name: item.name,
                language: model.language,
                selected: index == selectedIndex
            )
        }
        let itemIDs = items.map(\.id)
        let expansionProgressBefore = expansion.progress(at: now)
        let previouslyHidden = entrance.values(ids: itemIDs, at: now).allSatisfy { $0 <= 0.001 }

        // Compute resting & expanded rail bounds to define clean hover & left-edge reveal zones.
        let restingSnapshot = SideTabGeometry.snapshot(
            panel: frame,
            fullWidths: widths,
            progress: 0,
            inward: inward,
            visibleMinX: visibleMinX,
            selectedIndex: selectedIndex,
            collapsedHeights: collapsedHeights
        )
        let expandedSnapshot = SideTabGeometry.snapshot(
            panel: frame,
            fullWidths: widths,
            progress: 1,
            inward: inward,
            visibleMinX: visibleMinX,
            selectedIndex: selectedIndex,
            collapsedHeights: collapsedHeights
        )
        let current = SideTabGeometry.snapshot(
            panel: frame,
            fullWidths: widths,
            progress: expansionProgressBefore,
            inward: inward,
            visibleMinX: visibleMinX,
            selectedIndex: selectedIndex,
            collapsedHeights: collapsedHeights
        )

        // Left-edge trigger zone used to summon the auto-hidden rail when on default "All",
        // and to bridge the 8pt air gap smoothly when crossing from the panel to the rail.
        let triggerMinX = inward ? max(visibleMinX, frame.minX - 8) : restingSnapshot.window.minX - 6
        let triggerMaxX = inward ? (frame.minX + SideTabGeometry.collapsedWidth + 12) : (frame.minX + 10)
        let revealTrigger = CGRect(
            x: triggerMinX,
            y: min(restingSnapshot.window.minY, expandedSnapshot.window.minY) - 8,
            width: max(0, triggerMaxX - triggerMinX),
            height: max(restingSnapshot.window.height, expandedSnapshot.window.height) + 16
        )

        let bridgeRight = max(current.window.maxX, frame.minX + 4)
        let sensorMinX = expanded ? min(current.window.minX, expandedSnapshot.window.minX) : current.window.minX
        let sensorMaxX = expanded ? max(bridgeRight, expandedSnapshot.window.maxX) : bridgeRight
        let sensor = CGRect(
            x: sensorMinX,
            y: min(current.window.minY, expandedSnapshot.window.minY),
            width: max(0, sensorMaxX - sensorMinX),
            height: max(current.window.height, expandedSnapshot.window.height)
        )

        let overTrigger = revealTrigger.contains(mouse)
        let overRail = current.window.contains(mouse)
        let overTaskBridge = taskDragPoint != nil && (sensor.contains(mouse) || overTrigger)

        func scheduleCollapse() {
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.stopped else { return }
                self.expanded = false
                self.synchronize()
                self.collapseWork = nil
            }
            collapseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + SideTabGeometry.collapseDelay, execute: work)
        }

        if !baseVisible {
            expanded = false; collapseWork?.cancel(); collapseWork = nil; cancelDrag()
            taskDragPoint = nil; dropTargetID = nil
        } else if taskDragPoint != nil {
            if overRail || overTaskBridge || (expanded && sensor.contains(mouse)) {
                expanded = true; collapseWork?.cancel(); collapseWork = nil
            } else if expanded && collapseWork == nil {
                scheduleCollapse()
            }
        } else if press == nil && environment.mouseButtons() != 0 {
            collapseWork?.cancel(); collapseWork = nil
        } else if press != nil
            || (isAllSelected ? overTrigger : overRail)
            || (expanded && sensor.contains(mouse)) {
            expanded = true; collapseWork?.cancel(); collapseWork = nil
        } else if expanded && collapseWork == nil {
            scheduleCollapse()
        }

        // Default "All" view auto-hides the rail at rest so the main glass panel stays minimal;
        // hovering near the left edge or dragging a task reveals it cleanly as a full-width glass capsule
        // with a pure fade + slide (no staggered row height jumps and no collapse-width morph while hiding).
        let railShouldBeVisible = baseVisible && (!isAllSelected || expanded || press != nil || overTaskBridge)
        entrance.update(
            ids: itemIDs,
            visible: railShouldBeVisible,
            at: now,
            reduceMotion: settleTabs,
            stagger: !isAllSelected
        )
        let arrivals = entrance.values(ids: itemIDs, at: now)

        if isAllSelected {
            if railShouldBeVisible {
                // Reveal from hidden directly at full expanded width; if already visible, glide smoothly.
                expansion.setExpanded(true, at: now, reduceMotion: previouslyHidden || settleTabs)
            } else if previouslyHidden || arrivals.allSatisfy({ $0 <= 0.001 }) {
                // Once completely hidden, reset to collapsed so a subsequent non-hover switch to a
                // specific group enters directly as a resting vertical pill without wide-to-narrow squish.
                expansion.setExpanded(false, at: now, reduceMotion: true)
            } else {
                // Keep whatever width we currently have (expanded or collapsed) while fading out on "All"
                // so a collapsed pill never snaps wide mid-fade and an expanded rail never warps narrow.
                expansion.freeze(at: now)
            }
        } else {
            // When appearing from hidden on a non-hover group switch, snap to the resting collapsed width
            // before fade-in rather than animating down from a stale expanded width.
            expansion.setExpanded(expanded, at: now, reduceMotion: previouslyHidden || settleTabs)
        }
        let expansionProgressAfter = expansion.progress(at: now)
        let sample = SideTabGeometry.snapshot(
            panel: frame,
            fullWidths: widths,
            progress: expansionProgressAfter,
            inward: inward,
            visibleMinX: visibleMinX,
            selectedIndex: selectedIndex,
            entrance: arrivals,
            collapsedHeights: collapsedHeights
        )
        // Keep the transparent child window permanently sized to the selection-independent union envelope
        // of the tallest possible resting rail, expanded rail, and entrance-slide offset so hover morphs
        // AND switching between "All" and any group perform ZERO WindowServer setFrame IPC calls.
        let maxSelectedCollapsedH = items.map {
            SideTabVerticalLayout.collapsedHeight(name: $0.name, language: model.language, selected: true)
        }.max() ?? SideTabGeometry.collapsedRowHeight
        let maxCollapsedHeights = items.indices.map {
            $0 == 0 ? maxSelectedCollapsedH : SideTabGeometry.collapsedRowHeight
        }
        let maxRestingSnapshot = SideTabGeometry.snapshot(
            panel: frame,
            fullWidths: widths,
            progress: 0,
            inward: inward,
            visibleMinX: visibleMinX,
            selectedIndex: nil,
            collapsedHeights: maxCollapsedHeights
        )
        let entranceSlideDX: CGFloat = inward ? 0 : 6
        let bounds = maxRestingSnapshot.window
            .union(expandedSnapshot.window)
            .union(expandedSnapshot.window.offsetBy(dx: entranceSlideDX, dy: 0))
            .union(maxRestingSnapshot.window.offsetBy(dx: entranceSlideDX, dy: 0))
        renderedRailFrame = sample.window
        let frameSizeChanged = window.frame.size != bounds.size
        if window.frame != bounds {
            window.setFrame(bounds, display: false)
        }
        if window.appearance != parent.appearance { window.appearance = parent.appearance }
        if window.level != parent.level { window.level = parent.level }

        var hitRects: [CGRect] = []
        let rows = items.enumerated().map { index, item -> SideTabLayout in
            let lifted = dragging && preview != nil && press?.id == item.id
            let slot = lifted ? (press!.order.firstIndex(of: item.id)! + 1) : index
            let rect = sample.tabs[index].offsetBy(
                dx: 0,
                dy: CGFloat(index - slot) * SideTabGeometry.stride + (lifted ? deltaY : 0)
            )
            let interactive = railShouldBeVisible && sample.opacities[index] > 0
            if interactive { hitRects.append(rect) }
            return SideTabLayout(
                id: item.id,
                groupID: item.groupID,
                name: item.name,
                rect: rect.offsetBy(dx: -bounds.minX, dy: -bounds.minY),
                fullWidth: widths[index],
                dragged: lifted,
                opacity: sample.opacities[index],
                interactive: interactive
            )
        }
        pointerInterest = hitRects.reduce(sensor.union(bounds).union(revealTrigger)) { $0.union($1) }
        let inwardProgress = inward ? CGFloat(sample.textOpacity) : 0
        let hovered = rows.first { $0.interactive && $0.rect.offsetBy(dx: bounds.minX, dy: bounds.minY).contains(mouse) }?.id
        let dropTarget = (baseVisible && taskDragPoint != nil) ? hovered : nil
        dropTargetID = dropTarget
        renderedRows = rows
        canvasView.screenHitRects = hitRects

        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let contrast = DotistColorContrast.from(window.effectiveAppearance)
        let painted = hostVisible && rows.contains { $0.opacity > 0 }
        canvasView.frame = CGRect(origin: .zero, size: bounds.size)
        canvasView.update(
            rows: rows,
            size: bounds.size,
            language: model.language,
            selectedGroupID: state.groupID,
            hovered: hovered,
            dropTarget: dropTarget,
            isInward: inward,
            inwardProgress: inwardProgress,
            textOpacity: sample.textOpacity,
            opacity: model.settings.sideTabOpacity,
            material: model.settings.resolvedPanelMaterial,
            reduceMotion: environment.reduceMotion(),
            reduceTransparency: reduceTransparency,
            contrast: contrast,
            color: { [model] in model.themeColor(forGroup: $0) },
            visible: railShouldBeVisible,
            isReordering: dragging && preview != nil,
            appearanceOverride: DotistDesign.appearance(for: model.settings.theme)
        )
        if frameSizeChanged && painted {
            canvasView.layoutSubtreeIfNeeded()
        }

        window.ignoresMouseEvents = !railShouldBeVisible || !painted || taskDragPoint != nil || (press == nil && !sample.window.contains(mouse))
        window.alphaValue = painted ? parent.alphaValue : 0

        let overlapsPanel = sample.window.maxX > frame.minX
        let ordering: NSWindow.OrderingMode = (inward && overlapsPanel)
            ? .above
            : SideTabGeometry.childOrder(inward: inward, expanded: expanded, progress: expansionProgressAfter)

        let entranceMoving = hostVisible && (railShouldBeVisible ? arrivals.contains { $0 < 1 } : arrivals.contains { $0 > 0 })
        let expansionMoving = hostVisible && expansionProgressAfter != expansion.target
        let moving = entranceMoving || expansionMoving
        pointerAnimationRunning = moving
        displayLink?.isPaused = !moving
        hiddenSynchronized = hidden && !moving

        if painted && environment.desktopEvents {
            if window.parent !== parent || childOrder != ordering {
                window.parent?.removeChildWindow(window)
                parent.addChildWindow(window, ordered: ordering)
            }
            if !window.isVisible { window.order(ordering, relativeTo: parent.windowNumber) }
            childOrder = ordering
        } else if !baseVisible {
            expanded = false; collapseWork?.cancel(); collapseWork = nil; cancelDrag()
        }
    }
}
