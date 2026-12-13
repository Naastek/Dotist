import AppKit
import Combine
import DotistCore
import QuartzCore

/// Screen coordinates, shared by the child window, hit testing and reorder preview.
enum SideTabGeometry {
    static let collapsedWidth: CGFloat = 10
    static let selectedWidth: CGFloat = 15
    static let height: CGFloat = 34
    static let spacing: CGFloat = 6
    static let topInset: CGFloat = 40
    static let reorderDuration = 0.16
    static let expansionDuration = 0.16
    static let collapseDelay = 0.12
    static let shadowInset: CGFloat = 0
    static let connectionOverlap = FloatingSurface.expandedOpticalClearance + 1
    static var stride: CGFloat { height + spacing }

    static let modeHysteresis: CGFloat = 80

    static func expandsInward(availableSpace: CGFloat, expandedWidth: CGFloat, wasInward: Bool) -> Bool {
        wasInward ? availableSpace <= expandedWidth + modeHysteresis : availableSpace < expandedWidth
    }
    static func x(panel: CGRect, width: CGFloat, inward: Bool, visibleMinX: CGFloat?) -> CGFloat {
        inward ? max(panel.minX - collapsedWidth, visibleMinX ?? panel.minX) : panel.minX - width
    }
    static func childOrder(inward: Bool, expanded: Bool, progress: CGFloat) -> NSWindow.OrderingMode {
        inward && (expanded || progress > 0) ? .above : .below
    }
    static func expandedWidth(textWidth: CGFloat) -> CGFloat { max(48, ceil(textWidth) + 28) }
    static func expandedWidth(name: String, language: String) -> CGFloat {
        let text = name as NSString
        return expandedWidth(textWidth: max(
            text.size(withAttributes: [.font: DotistDesign.nativeFont(13, serif: true, language: language)]).width,
            text.size(withAttributes: [.font: DotistDesign.nativeFont(13, weight: .semibold, serif: true, language: language)]).width))
    }
    static func width(expanded: Bool, fullWidth: CGFloat) -> CGFloat { expanded ? fullWidth : collapsedWidth }
    static func frame(panel: CGRect, index: Int, width: CGFloat, inward: Bool, visibleMinX: CGFloat? = nil, offsetY: CGFloat = 0) -> CGRect {
        CGRect(x: x(panel: panel, width: width, inward: inward, visibleMinX: visibleMinX),
               y: panel.maxY - topInset - CGFloat(index) * stride - height + offsetY,
               width: width, height: height)
    }
    static func windowFrame(panel: CGRect, count: Int, width: CGFloat, inward: Bool, visibleMinX: CGFloat? = nil) -> CGRect {
        let total = CGFloat(max(1, count)) * stride - spacing
        return CGRect(x: x(panel: panel, width: width, inward: inward, visibleMinX: visibleMinX),
                      y: panel.maxY - topInset - total, width: width, height: total)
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
        let clearance = bridgesOpticalClearance ? FloatingSurface.expandedOpticalClearance : 0
        let overlap = bridgesOpticalClearance ? connectionOverlap : 0
        let restingExtension = overlap - clearance
        let tabs = fullWidths.enumerated().map { index, fullWidth in
            let resting = index == selectedIndex ? selectedWidth : collapsedWidth
            let entranceInset = 8 * (1 - CGFloat(opacities[index]))
            let restingWidth = resting + restingExtension
            let width = max(0, restingWidth + (fullWidth - restingWidth) * progress - entranceInset)
            let tab = frame(panel: panel, index: index, width: width, inward: false)
            guard inward else { return tab.offsetBy(dx: overlap, dy: 0) }

            let restingX = max(panel.minX + overlap - max(0, restingWidth - entranceInset),
                               visibleMinX ?? -.infinity)
            let expandedX = x(panel: panel, width: width, inward: true, visibleMinX: visibleMinX)
            let origin = restingX + (expandedX - restingX) * progress
            return tab.offsetBy(dx: origin - tab.minX, dy: 0)
        }
        let bounds = tabs.reduce(CGRect.null) { $0.union($1) }
        let window = (tabs.isEmpty ? windowFrame(panel: panel, count: 0, width: collapsedWidth,
            inward: false) : bounds).insetBy(dx: -shadowInset, dy: -shadowInset)
        return Snapshot(window: window, tabs: tabs, textOpacity: Double(progress), opacities: opacities)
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

    static func tabPath(in rect: CGRect, inwardProgress: CGFloat, flipped: Bool = false) -> CGPath {
        let radius = min(8, rect.width / 2, rect.height / 2)
        let leading = radius * (1 - inwardProgress)
        let trailing = radius * inwardProgress
        return DotistContinuousPath.unevenRoundedRect(
            in: rect,
            topLeading: leading,
            bottomLeading: leading,
            bottomTrailing: trailing,
            topTrailing: trailing,
            flipped: flipped
        )
    }

    /// Open-ended perimeter path covering only the exposed edges of a side tab (never the seam flush against the panel).
    static func exposedRimPath(in rect: CGRect, inwardProgress: CGFloat) -> CGPath {
        let r = min(8, rect.width / 2, rect.height / 2)
        let p = CGMutablePath()
        if inwardProgress <= 0.5 {
            // Left side exposed, right edge flush against the main panel
            p.move(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.minX + r, y: rect.minY))
            p.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.minX, y: rect.minY + r), radius: r)
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - r))
            p.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX + r, y: rect.maxY), radius: r)
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        } else {
            // Right side exposed, left edge flush against the main panel
            p.move(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
            p.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.minY + r), radius: r)
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
            p.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.maxX - r, y: rect.maxY), radius: r)
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        }
        return p
    }
}

struct SideTabPlacement {
    private(set) var inward = false
    private(set) var requestedInward = false
    private var initialized = false
    mutating func update(availableSpace: CGFloat, expandedWidth: CGFloat, canSwitch: Bool = true) {
        requestedInward = SideTabGeometry.expandsInward(availableSpace: availableSpace,
            expandedWidth: expandedWidth, wasInward: initialized && requestedInward)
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

enum SideTabSurfaceStyle {
    case tint
    case glass
}

/// Pure AppKit single side-tab item view.
@MainActor
final class SideTabItemView: FlippedView {
    let rowID: String
    var groupID: String?
    var onPointer: ((String, NSEvent.EventType, CGPoint) -> Void)?
    var onSelect: ((String?) -> Void)?

    private let glassView = NSGlassEffectView()
    private let glassMaskLayer = CAShapeLayer()
    private let glassGlossLayer = CAGradientLayer()
    private let glassGlossMaskLayer = CAShapeLayer()
    private let glassRimLayer = CAShapeLayer()
    private let backgroundShapeLayer = CAShapeLayer()
    private let dropOverlayLayer = CAShapeLayer()
    private let backgroundGroupLayer = CALayer()
    private let labelClipView = FlippedView()
    private let labelView = OpticalTextView(title: "", size: 13, weight: .regular, serif: true, language: "en", color: DotistDesign.faint)

    private var interactive = true
    private var rowName = ""
    private var selected = false

    init(id: String) {
        self.rowID = id
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true

        glassView.wantsLayer = true
        glassView.layer?.mask = glassMaskLayer
        if #available(macOS 27.0, *) {
            glassView.effectIsInteractive = true
        }
        addSubview(glassView)

        glassGlossLayer.type = .axial
        glassGlossLayer.startPoint = CGPoint(x: 0.5, y: 1.0)
        glassGlossLayer.endPoint = CGPoint(x: 0.5, y: 0.0)
        glassGlossLayer.locations = [0.0, 0.5, 1.0]
        glassGlossLayer.mask = glassGlossMaskLayer

        glassRimLayer.fillColor = NSColor.clear.cgColor
        glassRimLayer.lineWidth = 0.85

        backgroundGroupLayer.addSublayer(backgroundShapeLayer)
        backgroundGroupLayer.addSublayer(glassGlossLayer)
        backgroundGroupLayer.addSublayer(glassRimLayer)
        backgroundGroupLayer.addSublayer(dropOverlayLayer)
        layer?.addSublayer(backgroundGroupLayer)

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
        return super.hitTest(point)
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
        inwardProgress: CGFloat,
        textOpacity: Double,
        opacity: UInt8,
        reduceTransparency: Bool,
        contrast: DotistColorContrast,
        appearance: NSAppearance?
    ) {
        self.groupID = row.groupID
        self.interactive = row.interactive
        self.rowName = row.name
        self.selected = selected

        let resolvedAppearance = appearance ?? effectiveAppearance
        let isDark = DotistColorScheme.from(resolvedAppearance) == .dark
        let useLiveGlass = !reduceTransparency && contrast != .increased && window != nil
        let alpha: Float = (reduceTransparency || contrast == .increased) ? 1.0 : Float(min(100, opacity)) / 100.0
        let emphasized = selected || dropTarget
        let tintFraction: CGFloat = emphasized
            ? (contrast == .increased ? GlassTintMaterial.tabHighContrastSelectedTint : GlassTintMaterial.tabSelectedTint)
            : GlassTintMaterial.tabUnselectedTint

        var fillCG = NSColor.clear.cgColor
        var dropCG = NSColor.clear.cgColor
        var glassTintNS: NSColor? = nil
        resolvedAppearance.performAsCurrentDrawingAppearance {
            let overlayColor = color == .none ? DotistDesign.ink : DotistTheme.swatch(color)
            if useLiveGlass {
                let glassWashAlpha: CGFloat = emphasized
                    ? (isDark ? 0.12 : 0.08)
                    : hovered ? (isDark ? 0.08 : 0.05) : (isDark ? 0.04 : 0.025)
                fillCG = overlayColor.withAlphaComponent(glassWashAlpha).cgColor
                if color != .none {
                    glassTintNS = DotistTheme.tint(color, isDark ? .dark : .light)
                        .withAlphaComponent(emphasized ? (isDark ? 0.34 : 0.30) : (isDark ? 0.16 : 0.14))
                }
            } else {
                fillCG = DotistTheme.mix(DotistDesign.paper, with: overlayColor, by: tintFraction).cgColor
            }
            if dropTarget {
                dropCG = DotistDesign.accent.withAlphaComponent(contrast == .increased ? 0.24 : 0.16).cgColor
            }
        }

        let size = CGSize(width: row.rect.width, height: SideTabGeometry.height)
        let localBounds = CGRect(origin: .zero, size: size)
        let path = SideTabGeometry.tabPath(in: localBounds, inwardProgress: inwardProgress, flipped: true)
        let rimInsetRect = CGRect(
            x: inwardProgress <= 0.5 ? 0.45 : 0,
            y: 0.45,
            width: max(0, size.width - 0.45),
            height: max(0, size.height - 0.9)
        )
        let rimPath = SideTabGeometry.exposedRimPath(in: rimInsetRect, inwardProgress: inwardProgress)

        DotistMotion.disableActions {
            glassView.isHidden = !useLiveGlass
            if useLiveGlass {
                // Bleed NSGlassEffectView beyond the panel-flush seam so macOS's built-in 4-corner
                // glass bevel on the flush side falls completely outside the clipped mask.
                let flushBleed: CGFloat = 14
                if inwardProgress <= 0.5 {
                    glassView.frame = CGRect(x: 0, y: 0, width: size.width + flushBleed, height: size.height)
                    glassMaskLayer.frame = CGRect(origin: .zero, size: glassView.frame.size)
                    glassMaskLayer.path = path
                } else {
                    glassView.frame = CGRect(x: -flushBleed, y: 0, width: size.width + flushBleed, height: size.height)
                    glassMaskLayer.frame = CGRect(origin: .zero, size: glassView.frame.size)
                    var shift = CGAffineTransform(translationX: flushBleed, y: 0)
                    glassMaskLayer.path = path.copy(using: &shift)
                }
                glassView.style = .regular
                glassView.cornerRadius = 8
                glassView.tintColor = glassTintNS
                glassView.alphaValue = CGFloat(alpha)
            }

            glassGlossLayer.isHidden = !useLiveGlass
            glassRimLayer.isHidden = !useLiveGlass
            if useLiveGlass {
                glassGlossLayer.frame = localBounds
                glassGlossMaskLayer.frame = localBounds
                glassGlossMaskLayer.path = path
                let topAlpha: CGFloat = hovered ? (isDark ? 0.18 : 0.44) : emphasized ? (isDark ? 0.14 : 0.36) : (isDark ? 0.09 : 0.26)
                glassGlossLayer.colors = [
                    NSColor.white.withAlphaComponent(topAlpha).cgColor,
                    NSColor.white.withAlphaComponent(topAlpha * 0.15).cgColor,
                    NSColor.clear.cgColor
                ]
                glassRimLayer.frame = localBounds
                glassRimLayer.path = rimPath
                glassRimLayer.strokeColor = NSColor.white.withAlphaComponent(
                    emphasized ? (isDark ? 0.30 : 0.72) : hovered ? (isDark ? 0.26 : 0.65) : (isDark ? 0.18 : 0.50)
                ).cgColor
            }

            backgroundGroupLayer.frame = localBounds
            backgroundGroupLayer.opacity = useLiveGlass ? 1.0 : alpha
            backgroundShapeLayer.frame = localBounds
            backgroundShapeLayer.path = path
            backgroundShapeLayer.fillColor = fillCG
            dropOverlayLayer.frame = localBounds
            dropOverlayLayer.path = dropTarget ? path : nil
            dropOverlayLayer.fillColor = dropCG
            layer?.opacity = Float(row.opacity)
        }

        let revealRight = inwardProgress > 0
        labelClipView.frame = localBounds
        let labelX = revealRight ? 0 : (size.width - row.fullWidth)
        labelView.title = row.name
        labelView.language = language
        labelView.weight = (selected || dropTarget) ? .semibold : .regular
        labelView.textColor = (selected || hovered || dropTarget || contrast == .increased) ? DotistDesign.ink : DotistDesign.faint
        labelView.frame = CGRect(x: labelX + 14, y: 0, width: max(0, row.fullWidth - 28), height: SideTabGeometry.height)
        labelView.alphaValue = CGFloat(textOpacity)

        setAccessibilityHidden(!row.interactive)
        setAccessibilityLabel(row.name)
        setAccessibilitySelected(selected)
    }
}

/// Pure AppKit canvas hosting all side-tab items (shared by live window, settings preview, and offscreen snapshots).
@MainActor
final class SideTabsCanvasView: FlippedView {
    var screenHitRects: [CGRect]?
    var onPointer: ((String, NSEvent.EventType, CGPoint) -> Void)?
    var onSelect: ((String?) -> Void)?

    private let glassContainer = NSGlassEffectContainerView()
    private let itemsHost = FlippedView()
    private var itemViews: [String: SideTabItemView] = [:]
    private var previousY: [String: CGFloat] = [:]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = false

        glassContainer.spacing = 8
        glassContainer.contentView = itemsHost
        addSubview(glassContainer)
    }

    required init?(coder: NSCoder) { nil }
    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        glassContainer.frame = bounds
        itemsHost.frame = glassContainer.bounds
    }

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
        reduceMotion: Bool,
        reduceTransparency: Bool,
        contrast: DotistColorContrast,
        color: (String?) -> DotistGroupColor,
        visible: Bool = true,
        appearanceOverride: NSAppearance? = nil
    ) {
        if let appearanceOverride { appearance = appearanceOverride }
        setAccessibilityHidden(!visible)
        glassContainer.frame = CGRect(origin: .zero, size: size)
        itemsHost.frame = glassContainer.bounds

        let visibleRows = rows.filter { $0.opacity > 0 }
        let activeIDs = Set(visibleRows.map(\.id))

        for (id, view) in itemViews where !activeIDs.contains(id) {
            view.removeFromSuperview()
            itemViews.removeValue(forKey: id)
            previousY.removeValue(forKey: id)
        }

        for row in visibleRows {
            let item: SideTabItemView
            if let existing = itemViews[row.id] {
                item = existing
            } else {
                item = SideTabItemView(id: row.id)
                itemsHost.addSubview(item)
                itemViews[row.id] = item
            }
            item.onPointer = onPointer
            item.onSelect = onSelect

            let topY = size.height - row.rect.maxY
            let targetFrame = CGRect(x: row.rect.minX, y: topY, width: row.rect.width, height: SideTabGeometry.height)

            if let oldY = previousY[row.id], abs(oldY - topY) > 0.5, !reduceMotion, !row.dragged {
                item.frame = CGRect(x: targetFrame.minX, y: oldY, width: targetFrame.width, height: targetFrame.height)
                DotistMotion.animate(duration: SideTabGeometry.reorderDuration, timing: .easeOut) {
                    item.animator().frame = targetFrame
                }
            } else {
                DotistMotion.disableActions {
                    item.frame = targetFrame
                }
            }
            previousY[row.id] = topY
            item.layer?.zPosition = row.dragged ? 1 : 0

            item.configure(
                row: row,
                language: language,
                color: color(row.groupID),
                selected: selectedGroupID == row.groupID,
                hovered: hovered == row.id,
                dropTarget: dropTarget == row.id,
                inwardProgress: inwardProgress,
                textOpacity: textOpacity,
                opacity: opacity,
                reduceTransparency: reduceTransparency,
                contrast: contrast,
                appearance: appearanceOverride ?? effectiveAppearance
            )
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
        let panel = CGRect(x: widths.max() ?? 48, y: 0, width: 364, height: 620)
        let sample = SideTabGeometry.snapshot(panel: panel, fullWidths: widths, progress: expanded ? 1 : 0, inward: inward, selectedIndex: selectedIndex, entrance: entrance)
        let rows = names.enumerated().map { index, name in
            SideTabLayout(
                id: String(index),
                groupID: String(index),
                name: name,
                rect: sample.tabs[index].offsetBy(dx: -sample.window.minX, dy: -sample.window.minY),
                fullWidth: widths[index],
                dragged: false,
                opacity: sample.opacities[index],
                interactive: sample.opacities[index] > 0
            )
        }

        let size = sample.window.size
        let pxW = max(1, Int(ceil(size.width)))
        let pxH = max(1, Int(ceil(size.height)))
        let appearance = scheme.nsAppearance
        let canvas = SideTabsCanvasView(frame: CGRect(origin: .zero, size: size))
        canvas.update(
            rows: rows,
            size: size,
            language: language,
            selectedGroupID: selectedIndex.map(String.init),
            hovered: nil,
            dropTarget: nil,
            inwardProgress: inward && expanded ? 1 : 0,
            textOpacity: showLabels ? sample.textOpacity : 0,
            opacity: opacity,
            reduceMotion: true,
            reduceTransparency: reduceTransparency,
            contrast: contrast,
            color: color,
            visible: true,
            appearanceOverride: appearance
        )
        canvas.layoutSubtreeIfNeeded()

        guard let bitmap = NSBitmapImageRep(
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
        bitmap.size = size
        appearance?.performAsCurrentDrawingAppearance {
            canvas.cacheDisplay(in: canvas.bounds, to: bitmap)
        }
        guard let image = bitmap.cgImage else { return nil }
        return SideTabsSnapshot(
            image: image,
            tabs: rows.map {
                CGRect(x: $0.rect.minX, y: sample.window.height - $0.rect.maxY, width: $0.rect.width, height: $0.rect.height)
            },
            panelOffsetX: sample.window.minX - panel.minX
        )
    }
}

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

/// Pure AppKit child window controller hosting independently painted group side tabs.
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
    private let window: NSPanel
    private let canvasView = SideTabsCanvasView()
    private let displayTarget = SideTabDisplayTarget()
    private(set) var displayLink: CADisplayLink?
    private var observers: [NSObjectProtocol] = []
    private var observations: [AnyCancellable] = []
    private var spaceObserver: NSObjectProtocol?
    private var hostVisibleCache: (windowVisible: Bool, value: Bool)?
    private var hiddenSynchronized = false
    private var pointerInterest = CGRect.null
    private var pointerWasInside = false
    private var pointerAnimationRunning = false
    private var localMonitor: Any?
    private var globalMonitor: Any?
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
    private let panelRimMask = CAShapeLayer()
    private var maskedTabRects: [CGRect] = []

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
        updatePanelRimMask(tabs: [])
        parent.removeChildWindow(window); window.close()
    }

    private func updatePanelRimMask(tabs: [CGRect]) {
        guard let content = parent.contentView else { return }
        guard !tabs.isEmpty else {
            if content.layer?.mask === panelRimMask { content.layer?.mask = nil }
            return
        }

        let rects = tabs.map { content.convert(parent.convertFromScreen($0), from: nil) }
        guard rects != maskedTabRects || panelRimMask.frame != content.bounds
            || content.layer?.mask !== panelRimMask else { return }
        maskedTabRects = rects

        let path = CGMutablePath()
        path.addRect(content.bounds)
        let clearance = CGPath(rect: CGRect(x: 0, y: 0,
            width: FloatingSurface.expandedOpticalClearance, height: content.bounds.height), transform: nil)
        for rect in rects {
            let silhouette = SideTabGeometry.tabPath(in: rect, inwardProgress: 0, flipped: content.isFlipped)
            path.addPath(silhouette.intersection(clearance))
        }
        content.wantsLayer = true
        DotistMotion.disableActions {
            panelRimMask.frame = content.bounds
            panelRimMask.fillRule = .evenOdd
            panelRimMask.path = path
            content.layer?.mask = panelRimMask
        }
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
                preview = SideTabGeometry.reordered(press.order, id: press.id,
                    to: SideTabGeometry.destination(source: source, screenDeltaY: deltaY, count: press.order.count))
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
        let maxWidth = widths.max() ?? SideTabGeometry.collapsedWidth
        let frame = parent.frame
        let visibleMinX = environment.visibleMinX(parent)
        let now = environment.time()
        placement.update(availableSpace: frame.minX - visibleMinX, expandedWidth: maxWidth,
            canSwitch: press == nil && taskDragPoint == nil)
        let inward = placement.inward
        let visible = hostVisible && !motion.bubble && !motion.animationInProgress
        let settleTabs = environment.reduceMotion() || !hostVisible || motion.animationInProgress
        let selectedIndex = items.firstIndex { $0.groupID == state.groupID }
        let itemIDs = items.map(\.id)
        entrance.update(ids: itemIDs, visible: visible, at: now, reduceMotion: settleTabs)
        let arrivals = entrance.values(ids: itemIDs, at: now)
        let expansionProgressBefore = expansion.progress(at: now)
        let current = SideTabGeometry.snapshot(panel: frame, fullWidths: widths,
            progress: expansionProgressBefore, inward: inward, visibleMinX: visibleMinX,
            selectedIndex: selectedIndex, entrance: arrivals)
        let sensor = SideTabGeometry.windowFrame(panel: frame, count: items.count,
            width: expanded ? maxWidth : SideTabGeometry.selectedWidth, inward: inward, visibleMinX: visibleMinX)
        let overTab = zip(current.tabs, current.opacities).contains { $0.1 > 0 && $0.0.contains(mouse) }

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
            if overTab || (expanded && sensor.contains(mouse)) {
                expanded = true; collapseWork?.cancel(); collapseWork = nil
            } else if expanded && collapseWork == nil {
                scheduleCollapse()
            }
        } else if press == nil && environment.mouseButtons() != 0 {
            collapseWork?.cancel(); collapseWork = nil
        } else if press != nil || overTab || (expanded && sensor.contains(mouse)) {
            expanded = true; collapseWork?.cancel(); collapseWork = nil
        } else if expanded && collapseWork == nil {
            scheduleCollapse()
        }

        expansion.setExpanded(expanded, at: now, reduceMotion: settleTabs)
        let expansionProgressAfter = expansion.progress(at: now)
        let sample = expansionProgressAfter == expansionProgressBefore ? current : SideTabGeometry.snapshot(
            panel: frame, fullWidths: widths, progress: expansionProgressAfter,
            inward: inward, visibleMinX: visibleMinX, selectedIndex: selectedIndex, entrance: arrivals)
        let bounds = sample.window
        let frameSizeChanged = window.frame.size != bounds.size
        if window.frame != bounds { window.setFrame(bounds, display: false) }
        if window.appearance != parent.appearance { window.appearance = parent.appearance }
        if window.level != parent.level { window.level = parent.level }

        var hitRects: [CGRect] = []
        let rows = items.enumerated().map { index, item -> SideTabLayout in
            let lifted = dragging && preview != nil && press?.id == item.id
            let slot = lifted ? (press!.order.firstIndex(of: item.id)! + 1) : index
            let rect = sample.tabs[index].offsetBy(dx: 0,
                dy: CGFloat(index - slot) * SideTabGeometry.stride + (lifted ? deltaY : 0))
            let interactive = visible && sample.opacities[index] > 0
            if interactive { hitRects.append(rect) }
            return SideTabLayout(id: item.id, groupID: item.groupID, name: item.name,
                rect: rect.offsetBy(dx: -bounds.minX, dy: -bounds.minY), fullWidth: widths[index], dragged: lifted,
                opacity: sample.opacities[index], interactive: interactive)
        }
        pointerInterest = hitRects.reduce(sensor) { $0.union($1) }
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

        window.ignoresMouseEvents = !visible || taskDragPoint != nil || (press == nil && !hitRects.contains { $0.contains(mouse) })
        window.alphaValue = painted ? parent.alphaValue : 0

        let overlapsPanel = bounds.maxX > frame.minX + SideTabGeometry.connectionOverlap
        let ordering: NSWindow.OrderingMode = inward && overlapsPanel ? .above
            : SideTabGeometry.childOrder(inward: inward, expanded: expanded, progress: expansionProgressAfter)
        let clampedResting = painted && inward && overlapsPanel && !expanded && sample.textOpacity == 0
            && model.settings.sideTabOpacity > 0
        updatePanelRimMask(tabs: clampedResting
            ? zip(sample.tabs, sample.opacities).compactMap { $0.1 > 0 ? $0.0 : nil }
            : [])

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
