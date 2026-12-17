import AppKit
import DotistCore

/// Script detection and vertical sizing for full group names displayed in the collapsed glass rail.
enum SideTabVerticalLayout {
    static let maxCollapsedSelectedHeight: CGFloat = 144
    static let minCollapsedSelectedHeight: CGFloat = 44
    static let cjkCharStep: CGFloat = 14.5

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
    /// Transparent window margin around the floating glass capsule so macOS 26/27 NSGlassEffectView's
    /// native ambient shadow & refraction aura never clips into a rectangular box at the window edges.
    static let windowShadowPadding: CGFloat = 24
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

    static func x(panel: CGRect, width: CGFloat, inward: Bool, visibleMinX: CGFloat? = nil, bridgesOpticalClearance: Bool = true) -> CGFloat {
        let opticalEdge = panel.minX + (bridgesOpticalClearance ? FloatingSurface.expandedOpticalClearance : 0)
        if inward {
            return max((visibleMinX ?? -.infinity) + 4, panel.minX + panelGap)
        }
        return opticalEdge - panelGap - width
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
            window: railRect,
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
