import AppKit
import DotistCore
import QuartzCore

@MainActor
final class SettingsFilterOrderListView: FlippedView, SettingsAutoSizingRow {
    static let allFilterIDs = ["today", "all", "tomorrow", "week", "nextweek", "next7", "overdue", "undated"]
    private static let rowHeight: CGFloat = 48

    private let activeFilters: [String]
    private let orderedIDs: [String]
    private let labelForID: (String) -> String
    private let subtitleForID: (String) -> String
    private let language: String
    private let onToggle: (String, Bool) -> Void
    private let onReorder: ([String]) -> Void

    private var rowViews: [FilterOrderRowView] = []
    private var draggedIndex: Int?
    private var dragTranslation: CGFloat = 0
    private var targetIndex: Int?

    init(
        filters: [String],
        labelForID: @escaping (String) -> String,
        subtitleForID: @escaping (String) -> String,
        language: String,
        onToggle: @escaping (String, Bool) -> Void,
        onReorder: @escaping ([String]) -> Void
    ) {
        self.activeFilters = filters
        let enabledOrdered = filters.filter { Self.allFilterIDs.contains($0) }
        let disabledOrdered = Self.allFilterIDs.filter { !enabledOrdered.contains($0) }
        let fullOrder = enabledOrdered + disabledOrdered
        self.orderedIDs = fullOrder
        self.labelForID = labelForID
        self.subtitleForID = subtitleForID
        self.language = language
        self.onToggle = onToggle
        self.onReorder = onReorder
        super.init(frame: .zero)

        let enabledSet = Set(enabledOrdered)
        for (idx, id) in fullOrder.enumerated() {
            let isOn = enabledSet.contains(id)
            let canDisable = !isOn || enabledOrdered.count > 1
            let row = FilterOrderRowView(
                id: id,
                title: labelForID(id),
                subtitle: subtitleForID(id),
                isEnabled: isOn,
                canToggle: canDisable,
                isLast: idx == fullOrder.count - 1,
                language: language,
                onToggle: { [weak self] nextOn in self?.onToggle(id, nextOn) },
                onDragChanged: { [weak self] dy in self?.dragChanged(index: idx, dy: dy) },
                onDragEnded: { [weak self] dy in self?.dragEnded(index: idx, dy: dy) }
            )
            addSubview(row)
            rowViews.append(row)
        }
    }

    required init?(coder: NSCoder) { nil }

    private var enabledCount: Int {
        activeFilters.filter { Self.allFilterIDs.contains($0) }.count
    }

    private func dragChanged(index: Int, dy: CGFloat) {
        guard index < enabledCount, enabledCount > 1 else { return }
        draggedIndex = index
        dragTranslation = dy
        let h = Self.rowHeight
        targetIndex = min(max(index + Int((dy / h).rounded()), 0), max(0, enabledCount - 1))
        layoutRows(animated: true)
    }

    private func dragEnded(index: Int, dy: CGFloat) {
        guard index < enabledCount, enabledCount > 1 else { return }
        let h = Self.rowHeight
        let to = targetIndex ?? min(max(index + Int((dy / h).rounded()), 0), max(0, enabledCount - 1))
        draggedIndex = nil
        dragTranslation = 0
        targetIndex = nil
        if index != to {
            var updated = Array(orderedIDs.prefix(enabledCount))
            let moved = updated.remove(at: index)
            updated.insert(moved, at: to)
            onReorder(updated)
        } else {
            layoutRows(animated: true)
        }
    }

    private func offsetForRow(_ idx: Int) -> CGFloat {
        let h = Self.rowHeight
        guard let source = draggedIndex else { return 0 }
        if idx == source { return dragTranslation }
        guard let target = targetIndex else { return 0 }
        if source < target && idx > source && idx <= target { return -h }
        if target < source && idx >= target && idx < source { return h }
        return 0
    }

    private func layoutRows(animated: Bool) {
        let h = Self.rowHeight
        let motion = SettingsMotion(reduceMotion: DotistMotion.shouldReduceMotion)
        for (idx, row) in rowViews.enumerated() {
            let targetY = CGFloat(idx) * h + offsetForRow(idx)
            let frame = CGRect(x: 0, y: targetY, width: bounds.width, height: h)
            row.layer?.zPosition = draggedIndex == idx ? 1 : 0
            if animated && draggedIndex != idx, let duration = motion.toolbarDuration {
                DotistMotion.animate(duration: duration, timing: .easeInEaseOut) {
                    row.animator().frame = frame
                }
            } else {
                row.frame = frame
            }
        }
    }

    @discardableResult
    func layoutToWidth(_ width: CGFloat) -> CGFloat {
        let h = CGFloat(orderedIDs.count) * Self.rowHeight
        frame = CGRect(x: 0, y: 0, width: width, height: h)
        layoutRows(animated: false)
        return h
    }
}

@MainActor
private final class FilterOrderRowView: FlippedView {
    private let gripIcon = OpticalSymbolView(name: "line.3.horizontal", size: 12, weight: .regular, color: DotistDesign.faint)
    private let titleView = OpticalTextView()
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let toggleSwitch: CallbackSwitch
    private let divider = CALayer()
    private let isEnabledFilter: Bool
    private let isLastRow: Bool
    private let onDragChanged: (CGFloat) -> Void
    private let onDragEnded: (CGFloat) -> Void
    private var downScreenY: CGFloat?

    init(
        id: String,
        title: String,
        subtitle: String,
        isEnabled: Bool,
        canToggle: Bool,
        isLast: Bool,
        language: String,
        onToggle: @escaping (Bool) -> Void,
        onDragChanged: @escaping (CGFloat) -> Void,
        onDragEnded: @escaping (CGFloat) -> Void
    ) {
        self.isEnabledFilter = isEnabled
        self.isLastRow = isLast
        self.onDragChanged = onDragChanged
        self.onDragEnded = onDragEnded
        self.toggleSwitch = CallbackSwitch(onChange: onToggle)
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityIdentifier("settings-filter-row:\(id)")

        gripIcon.alphaValue = isEnabled ? 1.0 : 0.35
        addSubview(gripIcon)

        titleView.configure(
            title: title,
            size: 13,
            weight: isEnabled ? .medium : .regular,
            serif: false,
            language: language,
            color: isEnabled ? DotistDesign.ink : DotistDesign.muted
        )
        addSubview(titleView)

        subtitleLabel.stringValue = subtitle
        subtitleLabel.font = DotistDesign.font(11, language: language)
        subtitleLabel.textColor = DotistDesign.faint
        subtitleLabel.lineBreakMode = .byTruncatingTail
        addSubview(subtitleLabel)

        toggleSwitch.controlSize = .small
        toggleSwitch.state = isEnabled ? .on : .off
        toggleSwitch.isEnabled = canToggle
        toggleSwitch.setAccessibilityLabel(title)
        toggleSwitch.setAccessibilityIdentifier("settings-filter-toggle:\(id)")
        addSubview(toggleSwitch)

        if !isLast {
            layer?.addSublayer(divider)
        }
    }

    required init?(coder: NSCoder) { nil }

    override func mouseDown(with event: NSEvent) {
        guard isEnabledFilter else { return }
        let local = convert(event.locationInWindow, from: nil)
        if toggleSwitch.frame.insetBy(dx: -6, dy: -6).contains(local) { return }
        downScreenY = NSEvent.mouseLocation.y
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startY = downScreenY else { return }
        let dy = startY - NSEvent.mouseLocation.y
        if abs(dy) >= 3 { onDragChanged(dy) }
    }

    override func mouseUp(with event: NSEvent) {
        guard let startY = downScreenY else { return }
        downScreenY = nil
        onDragEnded(startY - NSEvent.mouseLocation.y)
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        gripIcon.frame = CGRect(x: 14, y: (h - 16) / 2, width: 16, height: 16)

        let intrinsicSwitch = toggleSwitch.intrinsicContentSize
        let sw = intrinsicSwitch.width > 0 ? ceil(intrinsicSwitch.width) : 32
        let sh = intrinsicSwitch.height > 0 ? ceil(intrinsicSwitch.height) : 20
        toggleSwitch.frame = CGRect(x: bounds.width - 14 - sw, y: (h - sh) / 2, width: sw, height: sh)

        let textX: CGFloat = 38
        let maxTextW = max(40, toggleSwitch.frame.minX - 12 - textX)
        let th = max(17, ceil(titleView.intrinsicContentSize.height))
        subtitleLabel.sizeToFit()
        let subH = max(14, ceil(subtitleLabel.bounds.height))
        let totalTextH = th + 1 + subH
        let startY = floor((h - totalTextH) / 2)

        titleView.frame = CGRect(x: textX, y: startY, width: maxTextW, height: th)
        subtitleLabel.frame = CGRect(x: textX, y: startY + th + 1, width: maxTextW, height: subH)

        if !isLastRow {
            DotistMotion.disableActions {
                divider.backgroundColor = DotistDesign.resolve(DotistDesign.rule, in: effectiveAppearance)
                divider.frame = CGRect(x: textX, y: h - 0.5, width: max(0, bounds.width - textX), height: 0.5)
            }
        }
    }
}

@MainActor
final class SettingsToolbarOrderListView: FlippedView, SettingsAutoSizingRow {
    private let items: [ToolbarItem]
    private let toolbar: ToolbarConfig
    private let model: AppModel
    private let emphasizedID: String?
    private let rowIDProvider: (String) -> String
    private let titleProvider: (ToolbarItem) -> String
    var onRegisterAnchors: (([String: NSView]) -> Void)?

    private var rowViews: [ToolbarOrderRowView] = []
    private var draggedItem: ToolbarItem?
    private var translation: CGFloat = 0
    private var targetIndex: Int?

    init(
        items: [ToolbarItem],
        toolbar: ToolbarConfig,
        model: AppModel,
        emphasizedID: String?,
        rowIDProvider: @escaping (String) -> String,
        titleProvider: @escaping (ToolbarItem) -> String
    ) {
        self.items = items
        self.toolbar = toolbar
        self.model = model
        self.emphasizedID = emphasizedID
        self.rowIDProvider = rowIDProvider
        self.titleProvider = titleProvider
        super.init(frame: .zero)

        for item in items {
            let title = titleProvider(item)
            let row = ToolbarOrderRowView(
                item: item,
                title: model.text(title),
                dragAccessibilityLabel: model.text("拖动调整顺序") + " " + model.text(title),
                visibility: toolbar.visibility(of: item),
                emphasized: emphasizedID == rowIDProvider(title),
                language: model.language,
                visibilityOptions: [
                    ("always", model.text("常驻")),
                    ("hover", model.text("悬停显示")),
                ] + (item == .collapse ? [] : [("hidden", model.text("隐藏"))]),
                onVisibilityChange: { [weak toolbar] raw in
                    if let vis = ToolbarVisibility(rawValue: raw) { toolbar?.setVisibility(vis, for: item) }
                },
                onDragChanged: { [weak self] dy in self?.dragChanged(item: item, dy: dy) },
                onDragEnded: { [weak self] dy in self?.dragEnded(item: item, dy: dy) },
                onAdjustOrder: { [weak self] delta in self?.adjustOrder(item: item, delta: delta) }
            )
            addSubview(row)
            rowViews.append(row)
        }
    }

    required init?(coder: NSCoder) { nil }

    private func dragChanged(item: ToolbarItem, dy: CGFloat) {
        draggedItem = item
        translation = dy
        if let from = items.firstIndex(of: item) {
            targetIndex = min(max(from + Int((dy / 44).rounded()), 0), max(0, items.count - 1))
        }
        layoutRows(animated: true)
    }

    private func dragEnded(item: ToolbarItem, dy: CGFloat) {
        if let from = items.firstIndex(of: item) {
            let to = targetIndex ?? min(max(from + Int((dy / 44).rounded()), 0), max(0, items.count - 1))
            draggedItem = nil
            translation = 0
            targetIndex = nil
            if from != to {
                toolbar.move(item, onto: items[to])
                return
            }
        }
        draggedItem = nil
        translation = 0
        targetIndex = nil
        layoutRows(animated: true)
    }

    private func adjustOrder(item: ToolbarItem, delta: Int) {
        guard let from = items.firstIndex(of: item) else { return }
        let to = min(max(from + delta, 0), items.count - 1)
        if from != to { toolbar.move(item, onto: items[to]) }
    }

    private func offsetFor(_ item: ToolbarItem) -> CGFloat {
        guard let dragged = draggedItem else { return 0 }
        if dragged == item { return translation }
        guard let source = items.firstIndex(of: dragged),
              let index = items.firstIndex(of: item),
              let target = targetIndex else { return 0 }
        if source < target && index > source && index <= target { return -44 }
        if target < source && index >= target && index < source { return 44 }
        return 0
    }

    private func layoutRows(animated: Bool) {
        let motion = SettingsMotion(reduceMotion: DotistMotion.shouldReduceMotion)
        for (idx, row) in rowViews.enumerated() {
            let item = items[idx]
            row.setDragging(draggedItem == item)
            let frame = CGRect(x: 0, y: CGFloat(idx) * 44 + offsetFor(item), width: bounds.width, height: 44)
            row.layer?.zPosition = draggedItem == item ? 1 : 0
            if animated && draggedItem != item, let duration = motion.toolbarDuration {
                DotistMotion.animate(duration: duration, timing: .easeInEaseOut) {
                    row.animator().frame = frame
                }
            } else {
                row.frame = frame
            }
        }
    }

    @discardableResult
    func layoutToWidth(_ width: CGFloat) -> CGFloat {
        let h = CGFloat(items.count * 44)
        frame = CGRect(x: 0, y: 0, width: width, height: h)
        layoutRows(animated: false)
        var anchors: [String: NSView] = [:]
        for (idx, item) in items.enumerated() {
            anchors[rowIDProvider(titleProvider(item))] = rowViews[idx]
        }
        onRegisterAnchors?(anchors)
        return h
    }
}

@MainActor
private final class ToolbarOrderRowView: FlippedView {
    private let handleView: DragHandleView
    private let titleView = OpticalTextView()
    private let segmented: SettingsSegmentedControl
    private let divider = CALayer()

    init(
        item: ToolbarItem,
        title: String,
        dragAccessibilityLabel: String,
        visibility: ToolbarVisibility,
        emphasized: Bool,
        language: String,
        visibilityOptions: [(String, String)],
        onVisibilityChange: @escaping (String) -> Void,
        onDragChanged: @escaping (CGFloat) -> Void,
        onDragEnded: @escaping (CGFloat) -> Void,
        onAdjustOrder: @escaping (Int) -> Void
    ) {
        self.handleView = DragHandleView(
            accessibilityLabel: dragAccessibilityLabel,
            identifier: "settings-toolbar-drag-" + item.rawValue,
            onDragChanged: onDragChanged,
            onDragEnded: onDragEnded,
            onAdjust: onAdjustOrder
        )
        self.segmented = SettingsSegmentedControl(
            options: visibilityOptions,
            selection: visibility.rawValue,
            label: title,
            language: language,
            width: 230,
            onSelect: onVisibilityChange
        )
        super.init(frame: .zero)
        wantsLayer = true

        addSubview(handleView)

        titleView.configure(
            title: title,
            size: 13,
            weight: emphasized ? .semibold : .regular,
            serif: false,
            language: language,
            color: emphasized ? DotistDesign.accent : DotistDesign.ink
        )
        addSubview(titleView)

        segmented.setAccessibilityLabel(title)
        segmented.setAccessibilityIdentifier("settings-toolbar-visibility-" + item.rawValue)
        addSubview(segmented)

        layer?.addSublayer(divider)
    }

    required init?(coder: NSCoder) { nil }

    func setDragging(_ dragging: Bool) {
        handleView.setDragging(dragging)
    }

    override func layout() {
        super.layout()
        handleView.frame = CGRect(x: 14, y: (bounds.height - 32) / 2, width: 24, height: 32)
        let th = max(18, ceil(titleView.intrinsicContentSize.height))
        let segW: CGFloat = 230
        let titleX: CGFloat = 48
        titleView.frame = CGRect(x: titleX, y: (bounds.height - th) / 2, width: max(0, bounds.width - titleX - segW - 22), height: th)
        segmented.frame = CGRect(x: bounds.width - 14 - segW, y: (bounds.height - 24) / 2, width: segW, height: 24)
        DotistMotion.disableActions {
            divider.backgroundColor = DotistDesign.resolve(DotistDesign.rule, in: effectiveAppearance)
            divider.frame = CGRect(x: 14, y: bounds.height - 0.5, width: max(0, bounds.width - 14), height: 0.5)
        }
    }

    private final class DragHandleView: FlippedView {
        private let gripHandle = DotistGripHandleView()
        private let onDragChanged: (CGFloat) -> Void
        private let onDragEnded: (CGFloat) -> Void
        private let onAdjust: (Int) -> Void
        private var downScreenY: CGFloat?

        init(
            accessibilityLabel: String,
            identifier: String,
            onDragChanged: @escaping (CGFloat) -> Void,
            onDragEnded: @escaping (CGFloat) -> Void,
            onAdjust: @escaping (Int) -> Void
        ) {
            self.onDragChanged = onDragChanged
            self.onDragEnded = onDragEnded
            self.onAdjust = onAdjust
            super.init(frame: .zero)
            setAccessibilityElement(true)
            setAccessibilityRole(.incrementor)
            setAccessibilityLabel(accessibilityLabel)
            setAccessibilityIdentifier(identifier)
            gripHandle.frame = CGRect(x: 4, y: 6, width: 16, height: 20)
            addSubview(gripHandle)
        }

        required init?(coder: NSCoder) { nil }

        func setDragging(_ dragging: Bool) {
            gripHandle.accented = dragging
        }

        override func accessibilityPerformIncrement() -> Bool { onAdjust(1); return true }
        override func accessibilityPerformDecrement() -> Bool { onAdjust(-1); return true }

        override func mouseDown(with event: NSEvent) {
            downScreenY = NSEvent.mouseLocation.y
        }

        override func mouseDragged(with event: NSEvent) {
            guard let startY = downScreenY else { return }
            let dy = startY - NSEvent.mouseLocation.y
            if abs(dy) >= 3 { onDragChanged(dy) }
        }

        override func mouseUp(with event: NSEvent) {
            guard let startY = downScreenY else { return }
            downScreenY = nil
            onDragEnded(startY - NSEvent.mouseLocation.y)
        }
    }
}

@MainActor
final class SettingsDataPathRowView: FlippedView, SettingsAutoSizingRow {
    private let titleView = OpticalTextView()
    private let pathLabel = NSTextField(wrappingLabelWithString: "")
    private let revealButton: CallbackPushButton

    init(title: String, path: String, buttonTitle: String, language: String, emphasized: Bool, onReveal: @escaping () -> Void) {
        self.revealButton = CallbackPushButton(title: buttonTitle, onClick: onReveal)
        super.init(frame: .zero)

        titleView.configure(title: title, size: 13, weight: emphasized ? .semibold : .regular, serif: false, language: language, color: emphasized ? DotistDesign.accent : DotistDesign.ink)
        addSubview(titleView)

        pathLabel.stringValue = path
        pathLabel.font = DotistDesign.font(12, language: language)
        pathLabel.textColor = DotistDesign.muted
        pathLabel.alignment = .right
        pathLabel.maximumNumberOfLines = 3
        pathLabel.isSelectable = true
        addSubview(pathLabel)

        revealButton.bezelStyle = .rounded
        revealButton.controlSize = .small
        revealButton.sizeToFit()
        addSubview(revealButton)
    }

    required init?(coder: NSCoder) { nil }

    @discardableResult
    func layoutToWidth(_ width: CGFloat) -> CGFloat {
        let padX: CGFloat = 14
        let padY: CGFloat = 12
        let titleSize = titleView.intrinsicContentSize
        let lw = ceil(titleSize.width)
        let lh = ceil(titleSize.height)

        let rightW = max(140, width - padX * 2 - lw - 16)
        pathLabel.preferredMaxLayoutWidth = rightW
        let pSize = pathLabel.sizeThatFits(NSSize(width: rightW, height: .greatestFiniteMagnitude))
        let ph = ceil(pSize.height)
        let btnW = ceil(revealButton.bounds.width)
        let btnH: CGFloat = 24
        let rightH = ph + 8 + btnH
        let rowH = max(56, max(lh, rightH) + padY * 2)

        titleView.frame = CGRect(x: padX, y: (rowH - lh) / 2, width: lw, height: lh)
        pathLabel.frame = CGRect(x: width - padX - rightW, y: padY, width: rightW, height: ph)
        revealButton.frame = CGRect(x: width - padX - btnW, y: padY + ph + 8, width: btnW, height: btnH)
        frame = CGRect(x: 0, y: 0, width: width, height: rowH)
        return rowH
    }
}
