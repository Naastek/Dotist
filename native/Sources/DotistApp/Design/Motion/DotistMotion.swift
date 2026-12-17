import AppKit
import CoreGraphics
import QuartzCore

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
        for _ in 0..<30 {
            let mid = (low + high) * 0.5
            if cubic(mid, ax, bx) < x { low = mid } else { high = mid }
        }
        return cubic((low + high) * 0.5, ay, by)
    }

    static func easeOut(_ t: Double) -> Double { evaluate(t, points: easeOutPoints) }
    static func easeInOut(_ t: Double) -> Double { evaluate(t, points: easeInOutPoints) }
    /// Critically-damped silky fluid morph curve (cubic-bezier(0.22, 1.0, 0.36, 1.0), zero overshoot).
    static func liquidFluid(_ t: Double) -> Double { evaluate(t, points: (0.22, 1.0, 0.36, 1.0)) }
    /// Asymmetric hover-enter curve: strong exponential ease-out (0.22, 1.0, 0.36, 1.0), zero overshoot.
    static func hoverEnter(_ t: Double) -> Double { evaluate(t, points: (0.22, 1.0, 0.36, 1.0)) }
    /// Asymmetric hover-exit curve: snappier deceleration (0.25, 1.0, 0.5, 1.0), zero overshoot.
    static func hoverExit(_ t: Double) -> Double { evaluate(t, points: (0.25, 1.0, 0.5, 1.0)) }
}

/// Centralized Core Animation / NSAnimationContext helper enforcing reduceMotion and no spring overshoot.
@MainActor
enum DotistMotion {
    nonisolated static let standardDuration: TimeInterval = 0.15
    /// Strong exponential ease-out curve (cubic-bezier(0.23, 1, 0.32, 1)).
    nonisolated static var snappyEaseOut: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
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

extension CATransform3D {
    static func centeredScale(_ scale: CGFloat, in bounds: CGRect) -> CATransform3D {
        guard abs(scale - 1.0) > 0.0005, bounds.width > 1, bounds.height > 1 else {
            return CATransform3DIdentity
        }
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, bounds.midX, bounds.midY, 0)
        t = CATransform3DScale(t, scale, scale, 1)
        t = CATransform3DTranslate(t, -bounds.midX, -bounds.midY, 0)
        return t
    }
}
