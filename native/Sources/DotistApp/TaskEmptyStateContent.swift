import AppKit
import QuartzCore

/// Pure AppKit empty-state block centered at 38% of the list viewport height.
@MainActor
final class TaskEmptyStateView: FlippedView {
    private let titleLabel = OpticalTextView(title: "", size: 15, weight: .medium, language: "en", color: DotistDesign.ink)
    private let hintLabel = OpticalTextView(title: "", size: 12, weight: .regular, language: "en", color: DotistDesign.faint)
    let addButton = DotistPlainButton()
    private let addIcon = OpticalSymbolView(name: "plus", size: 14, weight: .medium, color: DotistDesign.muted)

    var minimumTop: CGFloat = 0 { didSet { needsLayout = true } }
    var onAdd: (() -> Void)? {
        didSet { addButton.onAction = onAdd }
    }
    private var showsHint = false
    private var showsAdd = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLabel.alignment = .center
        hintLabel.alignment = .center

        addButton.wantsLayer = true
        addButton.title = ""
        addButton.setAccessibilityIdentifier("empty-state-add")
        addButton.addSubview(addIcon)
        addButton.onHoverChange = { [weak self] hovering in
            guard let self else { return }
            self.addIcon.tintColor = hovering ? DotistDesign.ink : DotistDesign.muted
        }

        addSubview(titleLabel)
        addSubview(hintLabel)
        addSubview(addButton)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, showsAdd, !addButton.isHidden else { return nil }
        let local = convert(point, from: superview)
        guard addButton.frame.contains(local) else { return nil }
        return addButton.hitTest(local) ?? addButton
    }

    func configure(title: String, hint: String?, allowsAdding: Bool, addAccessibilityLabel: String, language: String) {
        titleLabel.title = title
        titleLabel.language = language
        showsHint = hint != nil
        hintLabel.isHidden = !showsHint
        hintLabel.title = hint ?? ""
        hintLabel.language = language
        showsAdd = allowsAdding
        addButton.isHidden = !allowsAdding
        addButton.setAccessibilityLabel(addAccessibilityLabel)
        needsLayout = true
    }

    var contentHeight: CGFloat {
        var h: CGFloat = 22
        if showsHint { h += 6 + 18 }
        if showsAdd { h += 12 + 32 }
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
        }
    }
}
