#if DEBUG
import AppKit

/// Zero-paint probe view exposing the composer bar's true 52pt layout bounds to tests.
final class ComposerBarLayoutAnchorView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
}
#endif
