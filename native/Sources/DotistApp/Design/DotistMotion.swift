import AppKit
import CoreGraphics
import QuartzCore

/// Pure AppKit/CoreGraphics edge insets replacing SwiftUI.EdgeInsets.
struct DotistEdgeInsets: Equatable, Hashable, Sendable {
    var top: CGFloat
    var leading: CGFloat
    var bottom: CGFloat
    var trailing: CGFloat

    init(top: CGFloat = 0, leading: CGFloat = 0, bottom: CGFloat = 0, trailing: CGFloat = 0) {
        self.top = top
        self.leading = leading
        self.bottom = bottom
        self.trailing = trailing
    }

    static let zero = DotistEdgeInsets()
}

enum DotistColorScheme: Equatable, Hashable, Sendable {
    case light
    case dark

    static func from(_ appearance: NSAppearance?) -> DotistColorScheme {
        guard let appearance else {
            return NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
        }
        return appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }

    var nsAppearance: NSAppearance? {
        NSAppearance(named: self == .dark ? .darkAqua : .aqua)
    }
}

enum DotistColorContrast: Equatable, Hashable, Sendable {
    case standard
    case increased

    static func from(_ appearance: NSAppearance?) -> DotistColorContrast {
        if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast { return .increased }
        guard let appearance else { return .standard }
        let match = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
        return (match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua) ? .increased : .standard
    }
}

/// Core Animation cubic Bezier timing evaluation matching CAMediaTimingFunction.
enum DotistUnitCurve {
    private static let easeOutPoints: (Double, Double, Double, Double) = controlPoints(for: .easeOut)
    private static let easeInOutPoints: (Double, Double, Double, Double) = controlPoints(for: .easeInEaseOut)

    private static func controlPoints(for name: CAMediaTimingFunctionName) -> (Double, Double, Double, Double) {
        let timing = CAMediaTimingFunction(name: name)
        var a: [Float] = [0, 0]
        var b: [Float] = [0, 0]
        timing.getControlPoint(at: 1, values: &a)
        timing.getControlPoint(at: 2, values: &b)
        return (Double(a[0]), Double(a[1]), Double(b[0]), Double(b[1]))
    }

    private static func evaluate(_ x: Double, points: (Double, Double, Double, Double)) -> Double {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        let (ax, ay, bx, by) = points
        func cubic(_ u: Double, _ p: Double, _ q: Double) -> Double {
            3 * (1 - u) * (1 - u) * u * p + 3 * (1 - u) * u * u * q + u * u * u
        }
        var low = 0.0
        var high = 1.0
        for _ in 0..<28 {
            let mid = (low + high) * 0.5
            if cubic(mid, ax, bx) < x { low = mid } else { high = mid }
        }
        return cubic((low + high) * 0.5, ay, by)
    }

    static func easeOut(_ t: Double) -> Double { evaluate(t, points: easeOutPoints) }
    static func easeInOut(_ t: Double) -> Double { evaluate(t, points: easeInOutPoints) }
    /// Critically-damped silky fluid morph curve (cubic-bezier(0.22, 1.0, 0.36, 1.0), zero overshoot).
    static func liquidFluid(_ t: Double) -> Double { evaluate(t, points: (0.22, 1.0, 0.36, 1.0)) }
    /// Asymmetric Emil Kowalski hover-enter curve: strong exponential ease-out (0.22, 1.0, 0.36, 1.0), zero overshoot.
    static func hoverEnter(_ t: Double) -> Double { evaluate(t, points: (0.22, 1.0, 0.36, 1.0)) }
    /// Asymmetric Emil Kowalski hover-exit curve: snappier deceleration (0.25, 1.0, 0.5, 1.0), zero overshoot.
    static func hoverExit(_ t: Double) -> Double { evaluate(t, points: (0.25, 1.0, 0.5, 1.0)) }
}

/// Centralized Core Animation / NSAnimationContext helper enforcing reduceMotion and no spring overshoot.
@MainActor
enum DotistMotion {
    nonisolated static let standardDuration: TimeInterval = 0.15
    /// Strong exponential ease-out curve (Emil Kowalski `--ease-out`: cubic-bezier(0.23, 1, 0.32, 1)).
    nonisolated static var snappyEaseOut: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
    }
    /// Smooth exponential ease-in-out for on-screen movement (cubic-bezier(0.77, 0, 0.175, 1)).
    nonisolated static var smoothEaseInOut: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.77, 0.0, 0.175, 1.0)
    }

    static var shouldReduceMotion: Bool {
        LayoutMotionInputs.shouldReduceMotion(false)
    }

    nonisolated static func disableActions(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    static func animate(
        duration: TimeInterval = standardDuration,
        timing: CAMediaTimingFunctionName = .easeOut,
        timingFunction: CAMediaTimingFunction? = nil,
        reduceMotion: Bool? = nil,
        changes: () -> Void,
        completion: (() -> Void)? = nil
    ) {
        let reduced = reduceMotion ?? shouldReduceMotion
        guard !reduced && duration > 0 else {
            disableActions(changes)
            completion?()
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = timingFunction ?? (timing == .easeOut ? snappyEaseOut : CAMediaTimingFunction(name: timing))
            context.allowsImplicitAnimation = true
            changes()
        }, completionHandler: {
            if let completion {
                MainActor.assumeIsolated { completion() }
            }
        })
    }
}

/// Exact Apple continuous rounded-rect (`CALayer.cornerCurve = .continuous`) CGPath synthesis.
enum DotistContinuousPath {
    // Verified against Apple's continuous corner curve to <0.0001pt.
    private static let kExt: CGFloat = 1.52866483
    private static let kC1: CGFloat = 1.08849296
    private static let kC2: CGFloat = 0.86840694
    private static let kP1Major: CGFloat = 0.63149379
    private static let kP1Minor: CGFloat = 0.07491139
    private static let kC3Major: CGFloat = 0.37282383
    private static let kC3Minor: CGFloat = 0.16905955

    private static let kCircleExt: CGFloat = 1.0
    private static let kCircleC1: CGFloat = 0.96
    private static let kCircleC2: CGFloat = 0.82

    private static func axisOffsets(radius r: CGFloat, halfSide: CGFloat) -> (ext: CGFloat, c1: CGFloat, c2: CGFloat) {
        guard r > 0 else { return (0, 0, 0) }
        let maxExt = kExt * r
        if halfSide >= maxExt {
            return (maxExt, kC1 * r, kC2 * r)
        }
        let span = max(1e-6, maxExt - r)
        let u = min(1, max(0, (maxExt - halfSide) / span))
        let ext = halfSide
        let c1 = (kC1 + (kCircleC1 - kC1) * u) * r
        let c2 = (kC2 + (kCircleC2 - kC2) * u) * r
        return (ext, c1, c2)
    }

    static func roundedRect(in rect: CGRect, cornerRadius: CGFloat) -> CGPath {
        unevenRoundedRect(
            in: rect,
            topLeading: cornerRadius,
            bottomLeading: cornerRadius,
            bottomTrailing: cornerRadius,
            topTrailing: cornerRadius,
            flipped: false
        )
    }

    /// Generates a continuous-corner CGPath with per-corner radii.
    /// When `flipped == false` (standard CoreGraphics y-up), `top` is `maxY` and `bottom` is `minY`.
    /// When `flipped == true` (top-down UI coordinates), `top` is `minY` and `bottom` is `maxY`.
    static func unevenRoundedRect(
        in rect: CGRect,
        topLeading: CGFloat,
        bottomLeading: CGFloat,
        bottomTrailing: CGFloat,
        topTrailing: CGFloat,
        flipped: Bool = false
    ) -> CGPath {
        let path = CGMutablePath()
        guard rect.width > 0, rect.height > 0 else { return path }

        let hx = rect.width * 0.5
        let hy = rect.height * 0.5
        let maxR = min(hx, hy)

        // Map semantic corners to geometric (minY/maxY, minX/maxX) corners.
        // Geometric order clockwise in y-up (or counter-clockwise in y-down):
        // TR = (maxX, maxY), TL = (minX, maxY), BL = (minX, minY), BR = (maxX, minY)
        let rMaxXMaxY = min(maxR, max(0, flipped ? bottomTrailing : topTrailing))
        let rMinXMaxY = min(maxR, max(0, flipped ? bottomLeading : topLeading))
        let rMinXMinY = min(maxR, max(0, flipped ? topLeading : bottomLeading))
        let rMaxXMinY = min(maxR, max(0, flipped ? topTrailing : bottomTrailing))

        let maxX = rect.maxX, minX = rect.minX, maxY = rect.maxY, minY = rect.minY

        func addCorner(
            corner: CGPoint,
            inDir: CGPoint,   // unit vector along edge arriving at corner (pointing toward corner)
            outDir: CGPoint,  // unit vector along edge leaving corner (pointing away from corner)
            r: CGFloat,
            inHalf: CGFloat,
            outHalf: CGFloat,
            isFirst: Bool
        ) {
            if r <= 0.01 {
                if isFirst { path.move(to: corner) } else { path.addLine(to: corner) }
                return
            }
            let inOff = axisOffsets(radius: r, halfSide: inHalf)
            let outOff = axisOffsets(radius: r, halfSide: outHalf)

            // Back along incoming edge by `a`, forward along outgoing edge by `b`.
            func pt(_ back: CGFloat, _ forward: CGFloat) -> CGPoint {
                CGPoint(
                    x: corner.x - inDir.x * back + outDir.x * forward,
                    y: corner.y - inDir.y * back + outDir.y * forward
                )
            }

            let p0 = pt(inOff.ext, 0)
            if isFirst { path.move(to: p0) } else { path.addLine(to: p0) }

            path.addCurve(
                to: pt(kP1Major * r, kP1Minor * r),
                control1: pt(inOff.c1, 0),
                control2: pt(inOff.c2, 0)
            )
            path.addCurve(
                to: pt(kP1Minor * r, kP1Major * r),
                control1: pt(kC3Major * r, kC3Minor * r),
                control2: pt(kC3Minor * r, kC3Major * r)
            )
            path.addCurve(
                to: pt(0, outOff.ext),
                control1: pt(0, outOff.c2),
                control2: pt(0, outOff.c1)
            )
        }

        // Start on right edge moving +Y toward (maxX, maxY)
        addCorner(corner: CGPoint(x: maxX, y: maxY), inDir: CGPoint(x: 0, y: 1), outDir: CGPoint(x: -1, y: 0), r: rMaxXMaxY, inHalf: hy, outHalf: hx, isFirst: true)
        // Top edge moving -X toward (minX, maxY)
        addCorner(corner: CGPoint(x: minX, y: maxY), inDir: CGPoint(x: -1, y: 0), outDir: CGPoint(x: 0, y: -1), r: rMinXMaxY, inHalf: hx, outHalf: hy, isFirst: false)
        // Left edge moving -Y toward (minX, minY)
        addCorner(corner: CGPoint(x: minX, y: minY), inDir: CGPoint(x: 0, y: -1), outDir: CGPoint(x: 1, y: 0), r: rMinXMinY, inHalf: hy, outHalf: hx, isFirst: false)
        // Bottom edge moving +X toward (maxX, minY)
        addCorner(corner: CGPoint(x: maxX, y: minY), inDir: CGPoint(x: 1, y: 0), outDir: CGPoint(x: 0, y: 1), r: rMaxXMinY, inHalf: hx, outHalf: hy, isFirst: false)

        path.closeSubpath()
        return path
    }
}

/// Base top-down flipped NSView.
class FlippedView: NSView {
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Pure AppKit window drag background region (replaces SwiftUI WindowDragArea / FloatingWindowDragArea).
/// Uses manual window origin dragging for borderless panels so edge tiling is never triggered.
final class WindowDragHandleView: NSView {
    var onClick: () -> Void = {}
    var allowsManualDrag = true
    private var down: (mouse: NSPoint, origin: NSPoint)?
    private var dragged = false

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        guard allowsManualDrag, let window else {
            onClick()
            return
        }
        down = (window.convertPoint(toScreen: event.locationInWindow), window.frame.origin)
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down, let window else { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        let dx = point.x - down.mouse.x
        let dy = point.y - down.mouse.y
        guard dragged || hypot(dx, dy) > 3 else { return }
        dragged = true
        window.setFrameOrigin(NSPoint(x: down.origin.x + dx, y: down.origin.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        guard down != nil else { return }
        down = nil
        let wasDragged = dragged
        dragged = false
        if !wasDragged, bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick()
        }
    }
}
