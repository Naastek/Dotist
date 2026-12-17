import AppKit
import Combine
import CoreGraphics
import DotistCore
import QuartzCore

/// Native magnifying-glass icon rasterized with identical pixel edge snapping as ComposerTextField.
final class NativeSearchIconView: NSView {
    var pointSize: CGFloat = 12 {
        didSet { if pointSize != oldValue { raster = nil; needsDisplay = true } }
    }
    private var raster: GroupHeaderInkView.InkRaster?
    private var rasterScale: CGFloat = 0
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        raster = nil; needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        raster = nil; needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let scale = NativeRasterScale.current(fallback: window?.backingScaleFactor ?? 1)
        if raster == nil || rasterScale != scale {
            rasterScale = scale
            if let symbol = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: pointSize, weight: .regular)) {
                raster = GroupHeaderInkView.inkImage(size: symbol.size, scale: scale) { point in
                    symbol.draw(at: point, from: .zero, operation: .sourceOver, fraction: 1)
                    DotistDesign.faint.setFill()
                    NSRect(origin: point, size: symbol.size).fill(using: .sourceIn)
                }
            }
        }
        guard let raster else { return }
        let ink = raster.alignmentRect
        let top = raster.size.height - ink.maxY
        let y = floor((bounds.midY - ink.height / 2 - top) * scale) / scale
        GroupHeaderInkView.drawInkImage(raster, in: CGRect(x: bounds.midX - raster.size.width / 2, y: y, width: raster.size.width, height: raster.size.height))
    }
}

/// Shared pure AppKit search row combining NativeSearchIconView and ComposerTextField.
@MainActor
final class SearchRowView: FlippedView, NSTextFieldDelegate {
    let iconView = NativeSearchIconView()
    let textField = ComposerTextField()

    var onTextChange: ((String) -> Void)?
    var onCommit: (() -> Void)?
    var onNavigate: ((Int) -> Bool)?
    var onCancel: (() -> Void)?
    var onFocusChange: ((Bool) -> Void)?

    private var fontSize: CGFloat
    private var language: String
    private var placeholderText: String
    private var typographyObserver: AnyCancellable?

    var text: String {
        get { textField.stringValue }
        set {
            if textField.stringValue != newValue && (textField.currentEditor() as? NSTextView)?.hasMarkedText() != true {
                textField.stringValue = newValue
            }
        }
    }

    init(
        placeholder: String,
        language: String,
        size: CGFloat = 13,
        iconSize: CGFloat = 12,
        identifier: String? = nil
    ) {
        self.placeholderText = placeholder
        self.language = language
        self.fontSize = size
        super.init(frame: .zero)
        iconView.pointSize = iconSize
        textField.rowHeight = max(24, size * 1.5)
        textField.delegate = self
        textField.setAccessibilityLabel(placeholder)
        if let identifier { textField.setAccessibilityIdentifier(identifier) }
        addSubview(iconView)
        addSubview(textField)
        refreshTypography()
        typographyObserver = DotistTypography.shared.$preferences.dropFirst().sink { [weak self] _ in
            self?.refreshTypography()
        }
    }

    required init?(coder: NSCoder) { nil }

    func configure(placeholder: String, language: String) {
        self.placeholderText = placeholder
        self.language = language
        textField.setAccessibilityLabel(placeholder)
        refreshTypography()
    }

    func focusField() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.textField)
        }
    }

    private func refreshTypography() {
        let font = DotistDesign.nativeFont(fontSize, language: language)
        textField.configure(font: font, reference: textField.stringValue.isEmpty ? placeholderText : textField.stringValue)
        textField.placeholderAttributedString = NSAttributedString(
            string: placeholderText,
            attributes: [.font: font, .foregroundColor: DotistDesign.faint]
        )
    }

    override func layout() {
        super.layout()
        let iconH: CGFloat = 24
        iconView.frame = CGRect(x: 0, y: (bounds.height - iconH) / 2, width: 20, height: iconH)
        let fieldH = max(24, fontSize * 1.5)
        let fieldAlignRect = CGRect(x: 32, y: (bounds.height - fieldH) / 2, width: max(0, bounds.width - 32), height: fieldH)
        textField.frame = textField.frame(forAlignmentRect: fieldAlignRect)
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
        if let editor = notification.userInfo?["NSFieldEditor"] as? NSTextView {
            editor.insertionPointColor = DotistDesign.accent
            editor.allowsUndo = true
        }
        onFocusChange?(true)
    }

    func controlTextDidChange(_ notification: Notification) {
        onTextChange?(textField.stringValue)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        onFocusChange?(false)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        if selector == #selector(NSResponder.moveUp(_:)) { return onNavigate?(-1) ?? false }
        if selector == #selector(NSResponder.moveDown(_:)) { return onNavigate?(1) ?? false }
        if selector == #selector(NSResponder.cancelOperation(_:)), let onCancel {
            onCancel()
            return true
        }
        if selector == #selector(NSResponder.insertNewline(_:)) {
            onCommit?()
            return true
        }
        return false
    }
}

/// Keep the live accessibility policy and uptime clock together.
