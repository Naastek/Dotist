import AppKit

/// Closure-backed `NSMenuItem` avoiding repetitive `@objc` target/action boilerplate across context menus.
@MainActor
final class ContextMenuActionItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, symbol: String? = nil, tintColor: NSColor? = nil, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        target = self
        if let symbol {
            image = Self.menuSymbol(symbol, tintColor: tintColor)
        }
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func invoke() {
        handler()
    }

    /// Standard macOS 26/27 SF Symbol menu icon (13pt, regular weight, template or tinted).
    static func menuSymbol(_ name: String, tintColor: NSColor? = nil) -> NSImage? {
        let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        var config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        if let tintColor {
            config = config.applying(NSImage.SymbolConfiguration(paletteColors: [tintColor]))
        }
        let img = base?.withSymbolConfiguration(config)
        img?.isTemplate = (tintColor == nil)
        return img
    }
}

/// Shared thick 2.2pt rounded insertion point renderer used by both the bottom composer and inline task editors.
enum DotistInsertionPoint {
    static func draw(in rect: NSRect, color: NSColor, turnedOn flag: Bool, fallback: (NSRect) -> Void) {
        var thick = rect
        thick.size.width = max(2.2, thick.size.width)
        if flag {
            guard color.alphaComponent > 0.001 else { return }
            NSGraphicsContext.saveGraphicsState()
            color.setFill()
            NSBezierPath(roundedRect: thick, xRadius: 1.1, yRadius: 1.1).fill()
            NSGraphicsContext.restoreGraphicsState()
        } else {
            fallback(thick)
        }
    }
}
