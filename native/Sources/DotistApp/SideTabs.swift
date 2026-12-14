import AppKit
import Combine
import DotistCore
import QuartzCore

/// Screen coordinates and concentric geometry for the unified floating Liquid Glass group rail.
enum SideTabGeometry {
    static let collapsedWidth: CGFloat = 24
    static let selectedWidth: CGFloat = 24
    static let railPadding: CGFloat = 4
    static let panelGap: CGFloat = 8
    static let height: CGFloat = 30
    static let spacing: CGFloat = 2
    static let topInset: CGFloat = 40
    static let reorderDuration = 0.16
    static let expansionDuration = 0.18
    static let collapseDelay = 0.14
    static let shadowInset: CGFloat = 0
    static var stride: CGFloat { height + spacing }

    static let modeHysteresis: CGFloat = 80

    static func outerCornerRadius(for width: CGFloat, progress: CGFloat) -> CGFloat {
        let p = min(1, max(0, progress))
        let target = 12 + 4 * p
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
        max(84, ceil(textWidth) + 44)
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
        bridgesOpticalClearance: Bool = true
    ) -> Snapshot {
        let progress = min(1, max(0, progress))
        let opacities = fullWidths.indices.map { Double(min(1, max(0, entrance?[$0] ?? 1))) }
        let arrival = CGFloat(opacities.max() ?? 1)
        let maxFull = max(collapsedWidth, fullWidths.max() ?? collapsedWidth)
        let railWidth = collapsedWidth + (maxFull - collapsedWidth) * progress
        let totalHeight = railHeight(count: fullWidths.count)
        let opticalEdge = panel.minX + (bridgesOpticalClearance ? FloatingSurface.expandedOpticalClearance : 0)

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

        let tabs = fullWidths.indices.map { index in
            CGRect(
                x: railRect.minX + railPadding,
                y: railRect.maxY - railPadding - CGFloat(index) * stride - height,
                width: innerWidth,
                height: height
            )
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
        let eased = DotistUnitCurve.easeOut(t)
        return origin + (target - origin) * CGFloat(eased)
    }

    mutating func setExpanded(_ expanded: Bool, at time: TimeInterval, reduceMotion: Bool) {
        let next: CGFloat = expanded ? 1 : 0
        let current = progress(at: time)
        if next != target { origin = current; started = time; target = next }
        if reduceMotion { origin = next; target = next }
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

    mutating func update(ids: [String], visible: Bool, at time: TimeInterval, reduceMotion: Bool) {
        let target: CGFloat = visible ? 1 : 0
        let interval = min(Self.interval, Self.maximumDelay / Double(max(1, ids.count - 1)))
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
/// Shows a color dot (morphing into an elongated vertical indicator pill when selected & collapsed),
/// concentric hover/drop highlight, and crisp label revealed smoothly during expansion.
@MainActor
final class SideTabItemView: FlippedView {
    let rowID: String
    var groupID: String?
    var onPointer: ((String, NSEvent.EventType, CGPoint) -> Void)?
    var onSelect: ((String?) -> Void)?

    private let hoverLayer = CAShapeLayer()
    private let dropLayer = CAShapeLayer()
    private let dotLayer = CALayer()
    private let labelClipView = FlippedView()
    private let labelView = OpticalTextView(title: "", size: 12.5, weight: .regular, language: "en", color: DotistDesign.muted)

    private var interactive = true
    private var rowName = ""
    private var selected = false

    init(id: String) {
        self.rowID = id
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false

        hoverLayer.fillColor = NSColor.clear.cgColor
        layer?.addSublayer(hoverLayer)

        dropLayer.fillColor = NSColor.clear.cgColor
        dropLayer.lineWidth = 1.25
        layer?.addSublayer(dropLayer)

        dotLayer.cornerCurve = .continuous
        layer?.addSublayer(dotLayer)

        labelClipView.wantsLayer = true
        labelClipView.layer?.masksToBounds = true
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
        if interactive && !DotistMotion.shouldReduceMotion && bounds.width > 1 {
            var t = CATransform3DIdentity
            t = CATransform3DTranslate(t, bounds.midX, bounds.midY, 0)
            t = CATransform3DScale(t, 0.96, 0.96, 1)
            t = CATransform3DTranslate(t, -bounds.midX, -bounds.midY, 0)
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.08)
            CATransaction.setAnimationTimingFunction(DotistMotion.snappyEaseOut)
            layer?.transform = t
            CATransaction.commit()
        }
        send(event)
    }

    override func mouseDragged(with event: NSEvent) { send(event) }

    override func mouseUp(with event: NSEvent) {
        if !DotistMotion.shouldReduceMotion {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.14)
            CATransaction.setAnimationTimingFunction(DotistMotion.snappyEaseOut)
            layer?.transform = CATransform3DIdentity
            CATransaction.commit()
        }
        send(event)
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
        contrast: DotistColorContrast,
        appearance: NSAppearance?
    ) {
        self.groupID = row.groupID
        self.interactive = row.interactive
        self.rowName = row.name
        self.selected = selected

        let resolvedAppearance = appearance ?? effectiveAppearance
        let isDark = DotistColorScheme.from(resolvedAppearance) == .dark
        let p = min(1, max(0, expansionProgress))
        let size = CGSize(width: row.rect.width, height: SideTabGeometry.height)
        let localBounds = CGRect(origin: .zero, size: size)
        let cornerR = min(innerCornerRadius, size.width / 2, size.height / 2)
        let pillPath = DotistContinuousPath.roundedRect(in: localBounds, cornerRadius: cornerR)

        var hoverCG = NSColor.clear.cgColor
        var dropFillCG = NSColor.clear.cgColor
        var dropStrokeCG = NSColor.clear.cgColor
        var dotCG = NSColor.clear.cgColor

        resolvedAppearance.performAsCurrentDrawingAppearance {
            if hovered && !selected && !dropTarget {
                hoverCG = DotistDesign.ink.withAlphaComponent(isDark ? 0.10 : 0.055).cgColor
            } else if row.dragged {
                hoverCG = (isDark ? NSColor.white : NSColor.white).withAlphaComponent(isDark ? 0.16 : 0.72).cgColor
            }
            if dropTarget {
                dropFillCG = DotistDesign.accent.withAlphaComponent(contrast == .increased ? 0.26 : 0.18).cgColor
                dropStrokeCG = DotistDesign.accent.withAlphaComponent(contrast == .increased ? 0.72 : 0.55).cgColor
            }
            if color != .none {
                let swatch = DotistTheme.swatch(color)
                let dotAlpha: CGFloat = (selected || hovered || dropTarget || contrast == .increased) ? 1.0 : 0.76
                dotCG = swatch.withAlphaComponent(dotAlpha).cgColor
            } else {
                let dotAlpha: CGFloat = selected ? 0.88 : hovered ? 0.68 : (contrast == .increased ? 0.72 : 0.36)
                dotCG = DotistDesign.ink.withAlphaComponent(dotAlpha).cgColor
            }
        }

        // Morphing indicator: collapsed selected is a crisp 6x16 vertical capsule;
        // collapsed unselected is a 7x7 circle; expanded aligns cleanly into an 8x8 dot column.
        let dotW: CGFloat = selected ? (6 + 2 * p) : (7 + 1 * p)
        let dotH: CGFloat = selected ? (16 - 8 * p) : (7 + 1 * p)
        let collapsedCenterX = size.width / 2
        let expandedCenterX: CGFloat = 12
        let dotCenterX = collapsedCenterX + (expandedCenterX - collapsedCenterX) * p
        let dotRect = CGRect(
            x: (dotCenterX - dotW / 2).roundedToPixel,
            y: ((size.height - dotH) / 2).roundedToPixel,
            width: dotW,
            height: dotH
        )

        DotistMotion.disableActions {
            hoverLayer.frame = localBounds
            hoverLayer.path = (hovered && !selected && !dropTarget) || row.dragged ? pillPath : nil
            hoverLayer.fillColor = hoverCG

            dropLayer.frame = localBounds
            dropLayer.path = dropTarget
                ? DotistContinuousPath.roundedRect(in: localBounds.insetBy(dx: 0.75, dy: 0.75), cornerRadius: max(3, cornerR - 0.75))
                : nil
            dropLayer.fillColor = dropFillCG
            dropLayer.strokeColor = dropStrokeCG

            dotLayer.frame = dotRect
            dotLayer.cornerRadius = min(dotW, dotH) / 2
            dotLayer.backgroundColor = dotCG

            layer?.opacity = Float(row.opacity)
        }

        labelClipView.frame = CGRect(
            x: 22,
            y: 0,
            width: max(0, size.width - 30),
            height: size.height
        )
        labelView.title = row.name
        labelView.language = language
        labelView.weight = (selected || dropTarget) ? .semibold : .regular
        labelView.textColor = (selected || hovered || dropTarget || contrast == .increased) ? DotistDesign.ink : DotistDesign.muted
        labelView.frame = CGRect(
            x: 0,
            y: 0,
            width: max(0, row.fullWidth - SideTabGeometry.railPadding * 2 - 30),
            height: size.height
        )
        labelView.alphaValue = CGFloat(textOpacity)

        setAccessibilityHidden(!row.interactive)
        setAccessibilityLabel(row.name)
        setAccessibilitySelected(selected)
    }
}

private extension CGFloat {
    var roundedToPixel: CGFloat { (self * 2).rounded() / 2 }
}

/// Pure AppKit canvas hosting the unified floating Liquid Glass capsule rail,
/// its sliding concentric selection pill, and all group rows.
@MainActor
final class SideTabsCanvasView: FlippedView {
    var screenHitRects: [CGRect]?
    var onPointer: ((String, NSEvent.EventType, CGPoint) -> Void)?
    var onSelect: ((String?) -> Void)?

    private let railGlassView = NSGlassEffectView()
    private let railFallbackLayer = CAShapeLayer()
    private let railContentHost = FlippedView()
    private let selectionSliderLayer = CALayer()
    private var itemViews: [String: SideTabItemView] = [:]
    private var previousY: [String: CGFloat] = [:]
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
            railGlassView.effectIsInteractive = true
        }
        addSubview(railGlassView)

        railContentHost.wantsLayer = true
        railContentHost.layer?.masksToBounds = false

        selectionSliderLayer.cornerCurve = .continuous
        selectionSliderLayer.shadowColor = NSColor.black.cgColor
        selectionSliderLayer.shadowOffset = CGSize(width: 0, height: -1)
        selectionSliderLayer.shadowRadius = 3
        railContentHost.layer?.addSublayer(selectionSliderLayer)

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
        inwardProgress: CGFloat,
        textOpacity: Double,
        opacity: UInt8,
        material: DotistPanelMaterial = .regular,
        reduceMotion: Bool,
        reduceTransparency: Bool,
        contrast: DotistColorContrast,
        color: (String?) -> DotistGroupColor,
        visible: Bool = true,
        appearanceOverride: NSAppearance? = nil
    ) {
        if let appearanceOverride { appearance = appearanceOverride }
        setAccessibilityHidden(!visible)

        let resolvedAppearance = appearanceOverride ?? effectiveAppearance
        let isDark = DotistColorScheme.from(resolvedAppearance) == .dark
        let useLiveGlass = !reduceTransparency && contrast != .increased && window != nil
        let progress = CGFloat(min(1, max(0, textOpacity)))
        let alpha: Float = (reduceTransparency || contrast == .increased) ? 1.0 : Float(min(100, opacity)) / 100.0

        let visibleRows = rows.filter { $0.opacity > 0 }
        let activeIDs = Set(visibleRows.map(\.id))
        let railOpacity = Float(visibleRows.map(\.opacity).max() ?? 0)

        // Compute the unified rail container frame in flipped coordinates.
        let railRect: CGRect
        if let first = visibleRows.first {
            let union = visibleRows.dropFirst().reduce(first.rect) { $0.union($1.rect) }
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

        // Embed railContentHost inside NSGlassEffectView.contentView during live glass so macOS 27
        // interactive Liquid Glass optics apply to the entire capsule natively.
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
        var sliderFillCG = NSColor.clear.cgColor
        var sliderBorderCG = NSColor.clear.cgColor
        var sliderShadowOpacity: Float = 0

        resolvedAppearance.performAsCurrentDrawingAppearance {
            if useLiveGlass {
                if selectedColor != .none {
                    glassTintNS = DotistTheme.tint(selectedColor, isDark ? .dark : .light)
                        .withAlphaComponent(isDark ? 0.18 : 0.13)
                }
            } else {
                let base = DotistDesign.paper
                let tinted = selectedColor == .none ? base : DotistTheme.mix(base, with: DotistTheme.swatch(selectedColor), by: isDark ? 0.14 : 0.08)
                fallbackFillCG = tinted.cgColor
                fallbackStrokeCG = DotistDesign.rule.withAlphaComponent(contrast == .increased ? 0.8 : 0.45).cgColor
            }

            if isDark {
                sliderFillCG = NSColor.white.withAlphaComponent(contrast == .increased ? 0.24 : 0.16).cgColor
                sliderBorderCG = NSColor.white.withAlphaComponent(0.18).cgColor
                sliderShadowOpacity = 0.12
            } else {
                let baseWhite = NSColor.white
                let fill = selectedColor == .none
                    ? baseWhite.withAlphaComponent(0.76)
                    : DotistTheme.mix(baseWhite, with: DotistTheme.swatch(selectedColor), by: 0.10).withAlphaComponent(0.84)
                sliderFillCG = fill.cgColor
                sliderBorderCG = NSColor.white.withAlphaComponent(0.65).cgColor
                sliderShadowOpacity = 0.08
            }
        }

        DotistMotion.disableActions {
            railGlassView.isHidden = !useLiveGlass || railOpacity <= 0
            if useLiveGlass {
                railGlassView.frame = railRect
                railGlassView.style = material == .clear ? .clear : .regular
                railGlassView.cornerRadius = outerR
                railGlassView.tintColor = glassTintNS
                railGlassView.alphaValue = CGFloat(alpha * railOpacity)
                railContentHost.frame = railGlassView.bounds
            } else {
                railContentHost.frame = railRect
            }

            railFallbackLayer.isHidden = useLiveGlass || railOpacity <= 0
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
            previousY.removeValue(forKey: id)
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
                height: SideTabGeometry.height
            )

            if let oldY = previousY[row.id], abs(oldY - targetFrame.minY) > 0.5, !reduceMotion, !row.dragged {
                item.frame = CGRect(x: targetFrame.minX, y: oldY, width: targetFrame.width, height: targetFrame.height)
                DotistMotion.animate(duration: SideTabGeometry.reorderDuration, timing: .easeOut) {
                    item.animator().frame = targetFrame
                }
            } else {
                DotistMotion.disableActions {
                    item.frame = targetFrame
                }
            }
            previousY[row.id] = targetFrame.minY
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
                contrast: contrast,
                appearance: resolvedAppearance
            )
        }

        // Update the concentric sliding selection pill behind the active row.
        if let sliderFrame = selectedSliderFrame, railOpacity > 0 {
            let sliderR = min(innerR, sliderFrame.width / 2, sliderFrame.height / 2)
            let sliderOpacity: Float = Float(0.62 + 0.38 * Double(progress)) * railOpacity
            let selectionChanged = lastSelectedRowID != nil && lastSelectedRowID != selectedRowID
            let shouldSlide = selectionChanged && !reduceMotion && lastSliderFrame != .zero && window?.isVisible == true

            if shouldSlide {
                CATransaction.begin()
                CATransaction.setAnimationDuration(0.18)
                CATransaction.setAnimationTimingFunction(DotistMotion.snappyEaseOut)
                selectionSliderLayer.frame = sliderFrame
                selectionSliderLayer.cornerRadius = sliderR
                selectionSliderLayer.backgroundColor = sliderFillCG
                selectionSliderLayer.borderColor = sliderBorderCG
                selectionSliderLayer.borderWidth = progress > 0.2 ? 0.5 : 0
                selectionSliderLayer.shadowOpacity = sliderShadowOpacity
                selectionSliderLayer.opacity = sliderOpacity
                selectionSliderLayer.isHidden = false
                CATransaction.commit()
            } else {
                DotistMotion.disableActions {
                    selectionSliderLayer.frame = sliderFrame
                    selectionSliderLayer.cornerRadius = sliderR
                    selectionSliderLayer.backgroundColor = sliderFillCG
                    selectionSliderLayer.borderColor = sliderBorderCG
                    selectionSliderLayer.borderWidth = progress > 0.2 ? 0.5 : 0
                    selectionSliderLayer.shadowOpacity = sliderShadowOpacity
                    selectionSliderLayer.opacity = sliderOpacity
                    selectionSliderLayer.isHidden = false
                }
            }
            lastSelectedRowID = selectedRowID
            lastSliderFrame = sliderFrame
        } else {
            DotistMotion.disableActions {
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
        let maxW = widths.max() ?? SideTabGeometry.collapsedWidth
        let panel = CGRect(x: maxW + SideTabGeometry.panelGap + 8, y: 0, width: 364, height: 620)
        let sample = SideTabGeometry.snapshot(
            panel: panel,
            fullWidths: widths,
            progress: expanded ? 1 : 0,
            inward: inward,
            selectedIndex: selectedIndex,
            entrance: entrance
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
            inwardProgress: inward ? CGFloat(sample.textOpacity) : 0,
            textOpacity: showLabels ? sample.textOpacity : 0,
            opacity: opacity,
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
        #if DOTIST_BENCH
        BenchPerf.count(.sideTabTick)
        #endif
        controller?.synchronize()
    }
}

/// Anchored child panel displaying the unified floating Liquid Glass group rail beside the main task panel.
@MainActor
final class SideTabsController: NSObject {
    struct Environment {
        var time: () -> TimeInterval = { CACurrentMediaTime() }
        var mouse: () -> CGPoint = { NSEvent.mouseLocation }
        var mouseButtons: () -> Int = { NSEvent.pressedMouseButtons }
        var visible: (NSPanel) -> Bool = { $0.isVisible && $0.isOnActiveSpace }
        var visibleMinX: (NSPanel) -> CGFloat = { ($0.screen ?? NSScreen.main)?.visibleFrame.minX ?? $0.frame.minX }
        var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        var desktopEvents = true
        var inputMonitors = true
    }

    private let environment: Environment
    private var entrance = SideTabEntrance()
    private(set) var renderedRows: [SideTabLayout] = []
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
        window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        window.identifier = NSUserInterfaceItemIdentifier("dotist.side-tabs")
        window.isOpaque = false; window.backgroundColor = .clear; window.hasShadow = false
        window.alphaValue = 0
        window.isReleasedWhenClosed = false; window.isMovable = false; window.isMovableByWindowBackground = false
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
                guard let self else { return event }
                if event.type == .keyDown, event.keyCode == 53, self.press != nil {
                    self.cancelDrag(); self.synchronize(); return nil
                }
                guard event.type != .keyDown else { return event }
                let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
                self.handlePointerEvent(at: point)
                return event
            }
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp]) { [weak self] _ in
                self?.handlePointerEvent(at: NSEvent.mouseLocation)
            }
        }
        synchronize()
    }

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
        #if DOTIST_BENCH
        BenchPerf.count(.sideTabsSynchronize)
        #endif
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
        let visible = hostVisible && !motion.bubble && !motion.animationInProgress
        let settleTabs = environment.reduceMotion() || !hostVisible || motion.animationInProgress
        let selectedIndex = items.firstIndex { $0.groupID == state.groupID }
        let itemIDs = items.map(\.id)
        entrance.update(ids: itemIDs, visible: visible, at: now, reduceMotion: settleTabs)
        let arrivals = entrance.values(ids: itemIDs, at: now)
        let expansionProgressBefore = expansion.progress(at: now)
        let current = SideTabGeometry.snapshot(
            panel: frame,
            fullWidths: widths,
            progress: expansionProgressBefore,
            inward: inward,
            visibleMinX: visibleMinX,
            selectedIndex: selectedIndex,
            entrance: arrivals
        )

        // Bridge the 8pt air gap between the floating glass rail and the panel's left edge
        // so moving the cursor or dragging a task across the gap keeps the rail smoothly open.
        let bridgeRight = max(current.window.maxX, frame.minX + 2)
        let expandedWindow = SideTabGeometry.snapshot(
            panel: frame,
            fullWidths: widths,
            progress: 1,
            inward: inward,
            visibleMinX: visibleMinX,
            selectedIndex: selectedIndex
        ).window
        let sensorMinX = expanded ? min(current.window.minX, expandedWindow.minX) : current.window.minX
        let sensorMaxX = expanded ? max(bridgeRight, expandedWindow.maxX) : bridgeRight
        let sensor = CGRect(
            x: sensorMinX,
            y: current.window.minY,
            width: max(0, sensorMaxX - sensorMinX),
            height: current.window.height
        )

        let overRail = arrivals.contains { $0 > 0 } && current.window.contains(mouse)
        let overTaskBridge = taskDragPoint != nil && arrivals.contains { $0 > 0 } && sensor.contains(mouse)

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

        if !visible {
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
        } else if press != nil || overRail || (expanded && sensor.contains(mouse)) {
            expanded = true; collapseWork?.cancel(); collapseWork = nil
        } else if expanded && collapseWork == nil {
            scheduleCollapse()
        }

        expansion.setExpanded(expanded, at: now, reduceMotion: settleTabs)
        let expansionProgressAfter = expansion.progress(at: now)
        let sample = expansionProgressAfter == expansionProgressBefore ? current : SideTabGeometry.snapshot(
            panel: frame,
            fullWidths: widths,
            progress: expansionProgressAfter,
            inward: inward,
            visibleMinX: visibleMinX,
            selectedIndex: selectedIndex,
            entrance: arrivals
        )
        let bounds = sample.window
        let frameSizeChanged = window.frame.size != bounds.size
        if window.frame != bounds { window.setFrame(bounds, display: false) }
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
            let interactive = visible && sample.opacities[index] > 0
            if interactive { hitRects.append(rect) }
            return SideTabLayout(
                id: item.id,
                groupID: item.groupID,
                name: item.name,
                rect: rect.offsetBy(dx: -bounds.minX, dy: -bounds.minY),
                fullWidth: maxWidth,
                dragged: lifted,
                opacity: sample.opacities[index],
                interactive: interactive
            )
        }
        pointerInterest = hitRects.reduce(sensor.union(bounds)) { $0.union($1) }
        let inwardProgress = inward ? CGFloat(sample.textOpacity) : 0
        let hovered = rows.first { $0.interactive && $0.rect.offsetBy(dx: bounds.minX, dy: bounds.minY).contains(mouse) }?.id
        let dropTarget = (visible && taskDragPoint != nil) ? hovered : nil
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
            inwardProgress: inwardProgress,
            textOpacity: sample.textOpacity,
            opacity: model.settings.sideTabOpacity,
            material: model.settings.resolvedPanelMaterial,
            reduceMotion: environment.reduceMotion(),
            reduceTransparency: reduceTransparency,
            contrast: contrast,
            color: { [model] in model.themeColor(forGroup: $0) },
            visible: visible,
            appearanceOverride: DotistDesign.appearance(for: model.settings.theme)
        )
        if frameSizeChanged && painted {
            #if DOTIST_BENCH
            BenchPerf.count(.sideTabsLayout)
            #endif
            canvasView.layoutSubtreeIfNeeded()
        }

        window.ignoresMouseEvents = !visible || taskDragPoint != nil || (press == nil && !bounds.contains(mouse))
        window.alphaValue = painted ? parent.alphaValue : 0

        let overlapsPanel = bounds.maxX > frame.minX
        let ordering: NSWindow.OrderingMode = (inward && overlapsPanel)
            ? .above
            : SideTabGeometry.childOrder(inward: inward, expanded: expanded, progress: expansionProgressAfter)

        let entranceMoving = hostVisible && (visible ? arrivals.contains { $0 < 1 } : arrivals.contains { $0 > 0 })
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
        } else if !visible {
            expanded = false; collapseWork?.cancel(); collapseWork = nil; cancelDrag()
        }
    }
}
