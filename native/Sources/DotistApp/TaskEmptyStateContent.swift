import AppKit
import DotistCore
import QuartzCore

/// Pure AppKit empty-state block centered at 38% of the list viewport height,
/// with in-place inline task creation so clicking `+` keeps attention right where the user clicked.
@MainActor
final class TaskEmptyStateView: FlippedView, NSTextFieldDelegate {
    private let titleLabel = OpticalTextView(title: "", size: 15, weight: .semibold, language: "en", color: DotistDesign.ink)
    private let hintLabel = OpticalTextView(title: "", size: 12, weight: .regular, language: "en", color: DotistDesign.faint)
    let addButton = DotistPlainButton()
    private let addIcon = OpticalSymbolView(name: "plus", size: 14, weight: .medium, color: DotistDesign.muted)

    private let inlineContainer = FlippedView()
    private let inlineGlass = TransientGlassView()
    private let inlineHost = FlippedView()
    private let inlineBorderLayer = CAShapeLayer()
    let inlineField = ComposerTextField()

    var minimumTop: CGFloat = 0 { didSet { needsLayout = true } }
    var onAdd: (() -> Void)? {
        didSet { addButton.onAction = onAdd }
    }
    var onCommitInline: ((String) -> Void)?
    private(set) var isAddingInline = false
    private var showsHint = false
    private var showsAdd = false
    private var currentLanguage = "en"
    private var inlinePlaceholder = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLabel.alignment = .center
        hintLabel.alignment = .center

        addButton.wantsLayer = true
        addButton.title = ""
        addButton.pressedCornerRadius = 16
        addButton.pressScale = 0.91
        addButton.hoverBackground = DotistDesign.ink.withAlphaComponent(0.06)
        addButton.pressedBackground = DotistDesign.ink.withAlphaComponent(0.12)
        addButton.setAccessibilityIdentifier("empty-state-add")
        addButton.addSubview(addIcon)
        addButton.onHoverChange = { [weak self] hovering in
            guard let self else { return }
            self.addIcon.tintColor = hovering ? DotistDesign.ink : DotistDesign.muted
        }

        inlineContainer.wantsLayer = true
        inlineContainer.isHidden = true
        inlineGlass.cornerRadius = 11
        inlineGlass.interactive = true
        inlineGlass.showsSpecularRim = false
        inlineGlass.activeGlow = true
        inlineGlass.embeddedContentView = inlineHost
        inlineContainer.addSubview(inlineGlass)

        inlineBorderLayer.fillColor = NSColor.clear.cgColor
        inlineBorderLayer.lineWidth = 1
        inlineContainer.layer?.addSublayer(inlineBorderLayer)

        inlineField.rowHeight = 36
        inlineField.delegate = self
        inlineField.setAccessibilityIdentifier("empty-state-inline-input")
        inlineHost.addSubview(inlineField)

        addSubview(titleLabel)
        addSubview(hintLabel)
        addSubview(addButton)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateInlineBorderColor()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, showsAdd else { return nil }
        let local = convert(point, from: superview)
        if isAddingInline && !inlineContainer.isHidden {
            guard inlineContainer.frame.contains(local) else { return nil }
            let inInline = inlineContainer.convert(local, from: self)
            return inlineContainer.hitTest(inInline) ?? inlineField
        }
        guard !addButton.isHidden, addButton.frame.contains(local) else { return nil }
        return addButton.hitTest(local) ?? addButton
    }

    func configure(
        title: String,
        hint: String?,
        allowsAdding: Bool,
        addAccessibilityLabel: String,
        inlinePlaceholder: String = "",
        groupColor: DotistGroupColor = .none,
        language: String
    ) {
        currentLanguage = language
        self.inlinePlaceholder = inlinePlaceholder
        titleLabel.title = title
        titleLabel.language = language
        showsHint = hint != nil
        hintLabel.isHidden = !showsHint
        hintLabel.title = hint ?? ""
        hintLabel.language = language
        showsAdd = allowsAdding
        if !allowsAdding && isAddingInline {
            cancelInlineAdd(clearText: true, animated: false)
        }
        addButton.isHidden = !allowsAdding || isAddingInline
        addButton.setAccessibilityLabel(addAccessibilityLabel)
        inlineGlass.groupColor = groupColor
        inlineGlass.updateAppearance()
        configureInlineFieldTypography()
        needsLayout = true
    }

    func beginInlineAdd(animated: Bool = true) {
        guard showsAdd else { return }
        if isAddingInline {
            if inlineField.currentEditor() == nil {
                window?.makeFirstResponder(inlineField)
            }
            return
        }
        isAddingInline = true
        configureInlineFieldTypography()
        addButton.isHidden = true
        if inlineContainer.superview !== self {
            addSubview(inlineContainer)
        }
        inlineContainer.isHidden = false
        needsLayout = true
        layoutSubtreeIfNeeded()
        updateInlineBorderColor()

        if animated && !DotistMotion.shouldReduceMotion && window?.isVisible == true {
            inlineContainer.alphaValue = 0
            if let layer = inlineContainer.layer {
                let cx = inlineContainer.bounds.midX
                let cy = inlineContainer.bounds.midY
                var start = CATransform3DIdentity
                start = CATransform3DTranslate(start, cx, cy, 0)
                start = CATransform3DScale(start, 0.96, 0.96, 1)
                start = CATransform3DTranslate(start, -cx, -cy, 0)
                DotistMotion.disableActions { layer.transform = start }
                DotistMotion.animate(duration: 0.16, timingFunction: DotistMotion.snappyEaseOut) {
                    self.inlineContainer.animator().alphaValue = 1
                    let anim = CABasicAnimation(keyPath: "transform")
                    anim.fromValue = start
                    anim.toValue = CATransform3DIdentity
                    anim.duration = 0.16
                    anim.timingFunction = DotistMotion.snappyEaseOut
                    layer.transform = CATransform3DIdentity
                    layer.add(anim, forKey: "inlineReveal")
                }
            }
        } else {
            inlineContainer.alphaValue = 1
        }
        window?.makeFirstResponder(inlineField)
    }

    func cancelInlineAdd(clearText: Bool = true, animated: Bool = false) {
        guard isAddingInline || clearText else { return }
        let wasActive = isAddingInline
        isAddingInline = false
        if clearText {
            inlineField.stringValue = ""
        }
        if inlineField.currentEditor() != nil {
            window?.makeFirstResponder(nil)
        }
        inlineContainer.isHidden = true
        inlineContainer.alphaValue = 1
        inlineContainer.removeFromSuperview()
        addButton.isHidden = !showsAdd
        if wasActive {
            needsLayout = true
        }
    }

    private func configureInlineFieldTypography() {
        let font = DotistDesign.nativeFont(13.5, language: currentLanguage)
        let ph = inlinePlaceholder
        let ref = inlineField.stringValue.isEmpty ? (ph.isEmpty ? "Task" : ph) : inlineField.stringValue
        inlineField.configure(font: font, reference: ref)
        inlineField.placeholderAttributedString = NSAttributedString(
            string: ph,
            attributes: [.font: font, .foregroundColor: DotistDesign.faint]
        )
        inlineField.setAccessibilityLabel(ph.isEmpty ? "新任务" : ph)
    }

    private func updateInlineBorderColor() {
        DotistMotion.disableActions {
            inlineBorderLayer.strokeColor = DotistDesign.resolve(DotistDesign.accent, opacity: 0.42, in: effectiveAppearance)
        }
    }

    var contentHeight: CGFloat {
        var h: CGFloat = 22
        if showsHint { h += 6 + 18 }
        if showsAdd { h += 12 + (isAddingInline ? 36 : 32) }
        return h
    }

    override func layout() {
        super.layout()
        let contentH = contentHeight
        var y = TaskEmptyStateLayout.top(height: bounds.height, contentHeight: contentH, minimumTop: minimumTop)
        let insetX: CGFloat = 12
        let w = max(0, bounds.width - insetX * 2)
        titleLabel.frame = CGRect(x: insetX, y: y, width: w, height: 22)
        y += 22
        if showsHint {
            y += 6
            hintLabel.frame = CGRect(x: insetX, y: y, width: w, height: 18)
            y += 18
        }
        if showsAdd {
            y += 12
            addButton.frame = CGRect(x: (bounds.width - 32) / 2, y: y, width: 32, height: 32)
            addIcon.frame = addButton.bounds

            let inlineW = min(280, max(160, bounds.width - 36))
            inlineContainer.frame = CGRect(x: (bounds.width - inlineW) / 2, y: y, width: inlineW, height: 36)
            inlineGlass.frame = inlineContainer.bounds
            inlineGlass.updateAppearance()
            inlineHost.frame = inlineContainer.bounds
            DotistMotion.disableActions {
                inlineBorderLayer.frame = inlineContainer.bounds
                inlineBorderLayer.path = DotistContinuousPath.roundedRect(
                    in: inlineContainer.bounds.insetBy(dx: 0.5, dy: 0.5),
                    cornerRadius: 10.5
                )
            }
            let alignRect = CGRect(x: 12, y: 0, width: max(0, inlineW - 24), height: 36)
            inlineField.frame = inlineField.frame(forAlignmentRect: alignRect)
            updateInlineBorderColor()
        }
    }

    // MARK: - NSTextFieldDelegate

    func controlTextDidBeginEditing(_ notification: Notification) {
        if let editor = notification.userInfo?["NSFieldEditor"] as? NSTextView {
            editor.insertionPointColor = DotistDesign.accent
            editor.allowsUndo = true
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        if isAddingInline && inlineField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            cancelInlineAdd(clearText: true, animated: false)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        if selector == #selector(NSResponder.insertNewline(_:)) {
            let raw = inlineField.stringValue
            if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                cancelInlineAdd(clearText: true, animated: false)
            } else {
                onCommitInline?(raw)
            }
            return true
        }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            cancelInlineAdd(clearText: true, animated: false)
            return true
        }
        return false
    }
}
