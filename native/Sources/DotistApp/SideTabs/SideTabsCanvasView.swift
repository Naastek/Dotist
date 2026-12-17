import AppKit
import DotistCore
import QuartzCore

/// its physical specular rim, sliding concentric selection pill, and all group rows.
@MainActor
final class SideTabsCanvasView: FlippedView {
    var screenHitRects: [CGRect]?
    var onPointer: ((String, NSEvent.EventType, CGPoint) -> Void)?
    var onSelect: ((String?) -> Void)?

    private let railGlassView = NSGlassEffectView()
    private let railFallbackLayer = CAShapeLayer()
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
        railGlassView.setDotistInteractive(false)
        addSubview(railGlassView)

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
                    : NSColor(srgbRed: 0.08, green: 0.11, blue: 0.16, alpha: 0.024 + 0.014 * sdrBlend)).cgColor
            } else {
                let base = DotistDesign.solidFallbackSurface
                let tinted = selectedColor == .none ? base : DotistTheme.mix(base, with: DotistTheme.swatch(selectedColor), by: isDark ? 0.14 : 0.08)
                fallbackFillCG = tinted.cgColor
                fallbackStrokeCG = DotistDesign.rule.withAlphaComponent(contrast == .increased ? 0.8 : 0.45).cgColor
            }

            // Luminous translucent crystal lens slider (or high-contrast opaque pill in solid accessibility mode).
            if !useLiveGlass {
                if isDark {
                    sliderTopCG = NSColor(srgbRed: 0.30, green: 0.30, blue: 0.34, alpha: 1.0).cgColor
                    sliderBottomCG = NSColor(srgbRed: 0.26, green: 0.26, blue: 0.30, alpha: 1.0).cgColor
                    sliderBorderCG = NSColor.white.withAlphaComponent(contrast == .increased ? 0.55 : 0.35).cgColor
                    sliderInnerSpecularCG = NSColor.clear.cgColor
                } else {
                    sliderTopCG = NSColor.white.cgColor
                    sliderBottomCG = NSColor(srgbRed: 0.96, green: 0.97, blue: 0.98, alpha: 1.0).cgColor
                    sliderBorderCG = NSColor.black.withAlphaComponent(contrast == .increased ? 0.35 : 0.18).cgColor
                    sliderInnerSpecularCG = NSColor.clear.cgColor
                }
                sliderShadowOpacity = 0
            } else if isDark {
                let ipsLift: CGFloat = profile.isHDRCapable ? 0 : 0.05
                let topA: CGFloat = contrast == .increased ? 0.42 : (0.31 + 0.05 * sdrBlend + ipsLift)
                let botA: CGFloat = contrast == .increased ? 0.28 : (0.19 + 0.04 * sdrBlend + ipsLift * 0.6)
                sliderTopCG = NSColor.white.withAlphaComponent(topA).cgColor
                sliderBottomCG = NSColor.white.withAlphaComponent(botA).cgColor
                sliderBorderCG = NSColor.white.withAlphaComponent(0.34 + 0.08 * sdrBlend + ipsLift).cgColor
                sliderInnerSpecularCG = NSColor.white.withAlphaComponent(0.18 + 0.07 * sdrBlend).cgColor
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
            } else {
                if railContentHost.frame != railRect { railContentHost.frame = railRect }
                if !trackLayer.isHidden { trackLayer.isHidden = true }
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

/// Anchored child panel displaying the unified floating Liquid Glass group rail beside the main task panel.
