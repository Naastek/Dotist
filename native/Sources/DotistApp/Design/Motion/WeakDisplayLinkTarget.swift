import AppKit
import QuartzCore

/// Shared weak-forwarding target for `CADisplayLink` so views and animation
/// controllers never form retain cycles with the display link.
@MainActor
final class WeakDisplayLinkTarget: NSObject {
    private let onTick: @MainActor (CADisplayLink) -> Bool

    /// `onTick` returns `false` when its owner has been deallocated, automatically invalidating the link.
    init(_ onTick: @escaping @MainActor (CADisplayLink) -> Bool) {
        self.onTick = onTick
    }

    @objc func tick(_ link: CADisplayLink) {
        if !onTick(link) {
            link.invalidate()
        }
    }
}
