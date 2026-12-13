import AppKit
import Combine
import DotistCore
import QuartzCore

/// Shared circular color swatch palette view (used in toolbar popover, group manager, and settings).
@MainActor
final class DotistColorPaletteView: FlippedView {
    private static let colorNames = ["无颜色", "红色", "橙色", "黄色", "绿色", "青色", "蓝色", "紫色", "粉色"]
    let model: AppModel
    var selected: DotistGroupColor { didSet { rebuild() } }
    var identifierPrefix: String
    var onChoose: (DotistGroupColor) -> Void

    init(model: AppModel, selected: DotistGroupColor, identifierPrefix: String, onChoose: @escaping (DotistGroupColor) -> Void) {
        self.model = model
        self.selected = selected
        self.identifierPrefix = identifierPrefix
        self.onChoose = onChoose
        super.init(frame: NSRect(x: 0, y: 0, width: 234, height: 24))
        setAccessibilityElement(false)
        rebuild()
    }

    required init?(coder: NSCoder) { nil }

    private func rebuild() {
        subviews.forEach { $0.removeFromSuperview() }
        let stride: CGFloat = 26
        for (index, color) in DotistGroupColor.allCases.enumerated() {
            let btn = ColorSwatchButton(color: color, selected: selected == color)
            btn.frame = CGRect(x: CGFloat(index) * stride, y: 0, width: 24, height: 24)
            let name = model.text(Self.colorNames[index])
            btn.toolTip = name
            btn.setAccessibilityLabel(name)
            btn.setAccessibilitySelected(selected == color)
            btn.setAccessibilityIdentifier("\(identifierPrefix)-\(color.rawValue)")
            btn.onAction = { [weak self] in
                self?.onChoose(color)
            }
            addSubview(btn)
        }
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: CGFloat(DotistGroupColor.allCases.count) * 26 - 2, height: 24)
    }

    final class ColorSwatchButton: DotistPlainButton {
        let swatchColor: DotistGroupColor
        let isSelectedSwatch: Bool
        private var noneSymbolView: OpticalSymbolView?

        init(color: DotistGroupColor, selected: Bool) {
            self.swatchColor = color
            self.isSelectedSwatch = selected
            super.init(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
            self.title = ""
            if color == .none {
                let sym = OpticalSymbolView(name: "circle.slash", size: 13, weight: .light, color: DotistDesign.faint)
                sym.frame = bounds
                sym.autoresizingMask = [.width, .height]
                addSubview(sym)
                noneSymbolView = sym
            }
            onHoverChange = { [weak self] hovering in
                guard let self else { return }
                self.noneSymbolView?.tintColor = hovering ? DotistDesign.ink : DotistDesign.faint
            }
        }

        required init?(coder: NSCoder) { nil }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            ctx.saveGState()
            defer { ctx.restoreGState() }
            if swatchColor != .none {
                let diameter: CGFloat = 14
                let circleRect = CGRect(x: (bounds.width - diameter) / 2, y: (bounds.height - diameter) / 2, width: diameter, height: diameter)
                ctx.setFillColor(DotistDesign.resolve(DotistTheme.swatch(swatchColor), in: effectiveAppearance))
                ctx.fillEllipse(in: circleRect)
            }
            if isSelectedSwatch {
                let ringDiameter: CGFloat = 20
                let ringRect = CGRect(x: (bounds.width - ringDiameter) / 2, y: (bounds.height - ringDiameter) / 2, width: ringDiameter, height: ringDiameter)
                ctx.setStrokeColor(DotistDesign.resolve(DotistDesign.accent, in: effectiveAppearance))
                ctx.setLineWidth(1.75)
                ctx.strokeEllipse(in: ringRect)
            }
        }
    }
}

/// Popover wrapper around DotistColorPaletteView.
@MainActor
final class ColorPalettePopoverController: NSViewController {
    private let paletteView: DotistColorPaletteView

    init(model: AppModel, selected: DotistGroupColor, identifierPrefix: String, onChoose: @escaping (DotistGroupColor) -> Void) {
        self.paletteView = DotistColorPaletteView(model: model, selected: selected, identifierPrefix: identifierPrefix, onChoose: onChoose)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let size = paletteView.intrinsicContentSize
        let container = FlippedView(frame: NSRect(x: 0, y: 0, width: size.width + 24, height: size.height + 24))
        paletteView.frame = CGRect(x: 12, y: 12, width: size.width, height: size.height)
        container.addSubview(paletteView)
        preferredContentSize = container.frame.size
        view = container
    }
}

/// Refined 2x3 micro-dot drag grip rendered cleanly on pixel grid (replaces coarse 3-bar icon).
@MainActor
final class DotistGripHandleView: NSView {
    var active: Bool = false {
        didSet {
            guard active != oldValue else { return }
            let targetAlpha: CGFloat = (active || accented) ? 0.90 : 0.30
            if !DotistMotion.shouldReduceMotion && window?.isVisible == true {
                DotistMotion.animate(duration: 0.14, timing: .easeOut) {
                    self.animator().alphaValue = targetAlpha
                }
            } else {
                alphaValue = targetAlpha
            }
            needsDisplay = true
        }
    }

    var accented: Bool = false {
        didSet {
            guard accented != oldValue else { return }
            alphaValue = (active || accented) ? 0.90 : 0.30
            needsDisplay = true
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        alphaValue = 0.30
    }

    required init?(coder: NSCoder) { nil }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let color: NSColor = accented ? DotistDesign.accent : (active ? DotistDesign.muted : DotistDesign.faint)
        ctx.setFillColor(DotistDesign.resolve(color, in: effectiveAppearance))
        let dotDiameter: CGFloat = 1.8
        let colGap: CGFloat = 3.2
        let rowGap: CGFloat = 3.2
        let totalW = dotDiameter * 2 + colGap
        let totalH = dotDiameter * 3 + rowGap * 2
        let startX = (bounds.width - totalW) / 2
        let startY = (bounds.height - totalH) / 2
        for col in 0..<2 {
            for row in 0..<3 {
                let x = startX + CGFloat(col) * (dotDiameter + colGap)
                let y = startY + CGFloat(row) * (dotDiameter + rowGap)
                ctx.fillEllipse(in: CGRect(x: x, y: y, width: dotDiameter, height: dotDiameter))
            }
        }
    }
}

struct ManagerDragState {
    var id: String?
    var source = 0
    var target = 0
    var translation: CGFloat = 0
}

/// Pure AppKit group management view (used inline in MainPanelView and as a sheet in SettingsWindow).
@MainActor
final class GroupManagerView: FlippedView, NSTextFieldDelegate {
    let model: AppModel
    let onClose: () -> Void
    let onSwitchToTags: () -> Void

    private let headerDrag = WindowDragHandleView()
    private let backBtn = DotistPlainButton()
    private let groupsTitle = OpticalTextView(title: "", size: 15, weight: .semibold, language: "en", color: DotistDesign.ink)
    private let tagsTabBtn = DotistPlainButton()
    private let tagsTabLabel = OpticalTextView(title: "", size: 15, weight: .regular, language: "en", color: DotistDesign.faint)
    private let countLabel = OpticalTextView(title: "", size: 11.5, language: "en", color: DotistDesign.faint)

    private let scrollView = NSScrollView()
    private let documentView = FlippedView()
    private let addInputContainer = FlippedView()
    private let addInputGlass = TransientGlassView()
    private let addInputHost = FlippedView()
    private let addInputBorderLayer = CAShapeLayer()
    private var addInputTrackingArea: NSTrackingArea?
    let addInputField = ComposerTextField()
    private let footerLabel = NSTextField(wrappingLabelWithString: "")

    private var renamingID: String?
    private var renameField: ComposerTextField?
    private var renameSaving = false
    private var addingGroup = false
    private var addingFocused = false
    private var addingHovered = false
    private var rowViews: [GroupRowView] = []
    private var activePopover: NSPopover?
    private var subscriptions: Set<AnyCancellable> = []

    init(model: AppModel, close: @escaping () -> Void, tags: @escaping () -> Void) {
        self.model = model
        self.onClose = close
        self.onSwitchToTags = tags
        super.init(frame: NSRect(x: 0, y: 0, width: 364, height: 500))
        wantsLayer = true
        setupHeader()
        setupBody()
        reload()

        model.$groups.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.reload() }
        }.store(in: &subscriptions)
        model.$tasks.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.reload() }
        }.store(in: &subscriptions)
        model.$settings.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.reload() }
        }.store(in: &subscriptions)
    }

    required init?(coder: NSCoder) { nil }

    private func setupHeader() {
        addSubview(headerDrag)

        backBtn.title = ""
        backBtn.pressedCornerRadius = 13
        backBtn.pressScale = 0.91
        backBtn.hoverBackground = DotistDesign.ink.withAlphaComponent(0.06)
        backBtn.pressedBackground = DotistDesign.ink.withAlphaComponent(0.12)
        let backIcon = OpticalSymbolView(name: "chevron.left", size: 12, weight: .medium, color: DotistDesign.muted)
        backIcon.autoresizingMask = [.width, .height]
        backBtn.addSubview(backIcon)
        backBtn.onHoverChange = { hovering in
            backIcon.tintColor = hovering ? DotistDesign.ink : DotistDesign.muted
        }
        backBtn.onAction = { [weak self] in self?.onClose() }
        addSubview(backBtn)

        addSubview(groupsTitle)

        tagsTabBtn.title = ""
        tagsTabBtn.pressScale = 0.96
        tagsTabLabel.autoresizingMask = [.width, .height]
        tagsTabBtn.addSubview(tagsTabLabel)
        tagsTabBtn.onHoverChange = { [weak self] hovering in
            self?.tagsTabLabel.textColor = hovering ? DotistDesign.muted : DotistDesign.faint
        }
        tagsTabBtn.onAction = { [weak self] in self?.onSwitchToTags() }
        addSubview(tagsTabBtn)

        countLabel.alignment = .right
        addSubview(countLabel)
    }

    private func setupBody() {
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = documentView
        addSubview(scrollView)

        addInputContainer.wantsLayer = true
        addInputGlass.cornerRadius = 12
        addInputGlass.interactive = true
        addInputGlass.showsSpecularRim = false
        addInputGlass.clearStyle = false
        addInputGlass.embeddedContentView = addInputHost
        addInputContainer.addSubview(addInputGlass)

        addInputBorderLayer.fillColor = NSColor.clear.cgColor
        addInputBorderLayer.lineWidth = 1
        addInputContainer.layer?.addSublayer(addInputBorderLayer)

        addInputField.rowHeight = 36
        addInputField.delegate = self
        addInputField.setAccessibilityIdentifier("group-manager-add-input")
        addInputHost.addSubview(addInputField)
        documentView.addSubview(addInputContainer)

        let inputArea = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: ["target": "addInput"])
        addInputContainer.addTrackingArea(inputArea)
        addInputTrackingArea = inputArea
        updateAddInputAppearance(animated: false)

        footerLabel.isEditable = false
        footerLabel.isSelectable = false
        footerLabel.drawsBackground = false
        footerLabel.isBezeled = false
        footerLabel.alignment = .center
        footerLabel.textColor = DotistDesign.muted
        documentView.addSubview(footerLabel)
    }

    func reload() {
        let lang = model.language
        backBtn.setAccessibilityLabel(model.text("返回任务列表"))
        groupsTitle.title = model.text("分组")
        groupsTitle.language = lang
        tagsTabLabel.title = model.text("标签")
        tagsTabLabel.language = lang
        tagsTabBtn.setAccessibilityLabel(model.text("标签"))
        countLabel.title = model.text("{n} 个").replacingOccurrences(of: "{n}", with: "\(model.visibleGroups.count)")
        countLabel.language = lang

        let inputFont = DotistDesign.nativeFont(13, language: lang)
        let placeholder = model.text("新分组，回车添加")
        addInputField.configure(font: inputFont, reference: addInputField.stringValue.isEmpty ? placeholder : addInputField.stringValue)
        addInputField.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.font: inputFont, .foregroundColor: DotistDesign.faint])
        addInputField.setAccessibilityLabel(placeholder)

        footerLabel.font = DotistDesign.font(12, language: lang)
        footerLabel.stringValue = model.text("该分组的任务会移到「无分组」（全部）里，不会被删除。")

        rowViews.forEach { $0.removeFromSuperview() }
        rowViews.removeAll()
        renameField = nil

        let groups = model.visibleGroups
        for (index, group) in groups.enumerated() {
            let row = GroupRowView(
                group: group,
                index: index,
                totalCount: groups.count,
                isRenaming: renamingID == group.id,
                language: lang,
                model: model
            )
            row.onBeginRename = { [weak self] in
                self?.renamingID = group.id
                self?.reload()
            }
            row.onCommitRename = { [weak self] newName in
                self?.saveRename(group, newName: newName)
            }
            row.onCancelRename = { [weak self] in
                self?.renamingID = nil
                self?.reload()
            }
            row.onOpenColor = { [weak self, weak row] anchorView in
                guard let self, let row else { return }
                self.openColorPopover(for: group, relativeTo: anchorView)
                _ = row
            }
            row.onDelete = { [weak self] in
                self?.model.deleteGroup(group)
            }
            row.onMoveTo = { [weak self] targetIndex in
                self?.model.moveGroup(group.id, toIndex: targetIndex)
            }
            documentView.addSubview(row)
            rowViews.append(row)
            if renamingID == group.id {
                renameField = row.renameTextField
            }
        }
        needsLayout = true
        layout()
        if let renameField {
            DispatchQueue.main.async { [weak self, weak renameField] in
                guard let renameField, let window = self?.window else { return }
                window.makeFirstResponder(renameField)
            }
        }
    }

    private func openColorPopover(for group: DotistGroup, relativeTo anchor: NSView) {
        activePopover?.close()
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = !DotistMotion.shouldReduceMotion
        let vc = ColorPalettePopoverController(
            model: model,
            selected: DotistGroupColor(rawValue: group.color),
            identifierPrefix: "manager-color-\(group.id)"
        ) { [weak self, weak pop] color in
            self?.model.setGroupColor(group.id, color)
            pop?.close()
        }
        pop.contentViewController = vc
        pop.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        activePopover = pop
    }

    private func saveRename(_ group: DotistGroup, newName: String) {
        guard renamingID == group.id, !renameSaving else { return }
        let value = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty && value != group.name else {
            renamingID = nil
            reload()
            return
        }
        renameSaving = true
        model.change(completed: { [weak self] in
            self?.renameSaving = false
            self?.renamingID = nil
            self?.reload()
        }, failed: { [weak self] in
            self?.renameSaving = false
        }) { _ = try $0.updateGroup(group.id, name: value) }
    }

    private func addGroup() {
        let value = addInputField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !addingGroup else { return }
        addingGroup = true
        model.change(completed: { [weak self] in
            guard let self else { return }
            self.addingGroup = false
            if self.addInputField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) == value {
                self.addInputField.stringValue = ""
            }
        }, failed: { [weak self] in self?.addingGroup = false }) { _ = try $0.addGroup(name: value) }
    }

    override func mouseEntered(with event: NSEvent) {
        if (event.trackingArea?.userInfo?["target"] as? String) == "addInput" {
            addingHovered = true
            updateAddInputAppearance(animated: true)
        } else {
            super.mouseEntered(with: event)
        }
    }

    override func mouseExited(with event: NSEvent) {
        if (event.trackingArea?.userInfo?["target"] as? String) == "addInput" {
            addingHovered = false
            updateAddInputAppearance(animated: true)
        } else {
            super.mouseExited(with: event)
        }
    }

    private func updateAddInputAppearance(animated: Bool) {
        addInputGlass.clearStyle = false
        addInputGlass.activeGlow = addingFocused
        let strokeColor: CGColor = addingFocused
            ? DotistDesign.resolve(DotistDesign.accent, opacity: 0.58, in: effectiveAppearance)
            : addingHovered
                ? DotistDesign.resolve(DotistDesign.accent, opacity: 0.22, in: effectiveAppearance)
                : NSColor.clear.cgColor
        let apply = {
            self.addInputBorderLayer.strokeColor = strokeColor
        }
        if animated && !DotistMotion.shouldReduceMotion && window?.isVisible == true {
            DotistMotion.animate(duration: 0.15, timingFunction: DotistMotion.snappyEaseOut, changes: apply)
        } else {
            DotistMotion.disableActions(apply)
        }
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        headerDrag.frame = CGRect(x: 0, y: 0, width: w, height: 48)
        backBtn.frame = CGRect(x: 14, y: 11, width: 26, height: 26)
        let gw = ceil(groupsTitle.intrinsicContentSize.width)
        groupsTitle.frame = CGRect(x: 50, y: 11, width: gw, height: 26)
        let tw = ceil(tagsTabLabel.intrinsicContentSize.width)
        tagsTabBtn.frame = CGRect(x: 50 + gw + 16, y: 11, width: tw, height: 26)
        let cw = ceil(countLabel.intrinsicContentSize.width)
        countLabel.frame = CGRect(x: w - 16 - cw, y: 11, width: cw, height: 26)

        scrollView.frame = CGRect(x: 0, y: 48, width: w, height: max(0, bounds.height - 48))
        let contentW = max(100, w - 28)
        var y: CGFloat = 2
        for row in rowViews {
            row.frame = CGRect(x: 14, y: y, width: contentW, height: 40)
            y += 40
        }
        y += 12
        addInputContainer.frame = CGRect(x: 14, y: y, width: contentW, height: 36)
        addInputGlass.frame = addInputContainer.bounds
        addInputGlass.updateAppearance()
        addInputHost.frame = addInputContainer.bounds
        DotistMotion.disableActions {
            addInputBorderLayer.frame = addInputContainer.bounds
            addInputBorderLayer.path = DotistContinuousPath.roundedRect(in: addInputContainer.bounds.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 11.5)
        }
        let fieldAlign = CGRect(x: 12, y: 0, width: max(0, contentW - 24), height: 36)
        addInputField.frame = addInputField.frame(forAlignmentRect: fieldAlign)
        updateAddInputAppearance(animated: false)
        y += 36 + 12

        footerLabel.preferredMaxLayoutWidth = contentW
        let footerH = max(18, ceil(footerLabel.fittingSize.height))
        let remainingH = max(footerH + 24, scrollView.bounds.height - y - 12)
        let footerY = y + max(0, (remainingH - footerH) / 2)
        footerLabel.frame = CGRect(x: 14, y: footerY, width: contentW, height: footerH)
        let totalH = max(scrollView.bounds.height, footerY + footerH + 16)
        documentView.frame = CGRect(x: 0, y: 0, width: w, height: totalH)
    }

    override func cancelOperation(_ sender: Any?) {
        if renamingID != nil {
            renamingID = nil
            reload()
        } else {
            onClose()
        }
    }

    // MARK: - NSTextFieldDelegate (Add Group Input)

    func controlTextDidBeginEditing(_ notification: Notification) {
        if let editor = notification.userInfo?["NSFieldEditor"] as? NSTextView {
            editor.insertionPointColor = DotistDesign.accent
        }
        addingFocused = true
        updateAddInputAppearance(animated: true)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        addingFocused = false
        updateAddInputAppearance(animated: true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        if selector == #selector(NSResponder.insertNewline(_:)) {
            addGroup()
            return true
        }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            onClose()
            return true
        }
        return false
    }

    // MARK: - Group Row

    private final class GroupRowView: FlippedView, NSTextFieldDelegate {
        let group: DotistGroup
        let index: Int
        let totalCount: Int
        var onBeginRename: (() -> Void)?
        var onCommitRename: ((String) -> Void)?
        var onCancelRename: (() -> Void)?
        var onOpenColor: ((NSView) -> Void)?
        var onDelete: (() -> Void)?
        var onMoveTo: ((Int) -> Void)?

        private let dragIcon = DotistGripHandleView()
        private let nameBtn = DotistPlainButton()
        private let nameLabel: OpticalTextView
        private(set) var renameTextField: ComposerTextField?
        private let swatchBtn: DotistColorPaletteView.ColorSwatchButton
        private let deleteBtn = DotistPlainButton()
        private var trackingArea: NSTrackingArea?
        private var dragStartY: CGFloat?

        init(group: DotistGroup, index: Int, totalCount: Int, isRenaming: Bool, language: String, model: AppModel) {
            self.group = group
            self.index = index
            self.totalCount = totalCount
            self.nameLabel = OpticalTextView(title: group.name, size: 13.5, weight: .regular, serif: true, language: language, color: DotistDesign.ink)
            self.swatchBtn = DotistColorPaletteView.ColorSwatchButton(color: DotistGroupColor(rawValue: group.color), selected: false)
            super.init(frame: NSRect(x: 0, y: 0, width: 320, height: 40))

            addSubview(dragIcon)

            if isRenaming {
                let tf = ComposerTextField()
                tf.rowHeight = 24
                let font = DotistDesign.nativeFont(13.5, weight: .regular, serif: true, language: language)
                tf.configure(font: font, reference: group.name)
                tf.stringValue = group.name
                tf.delegate = self
                addSubview(tf)
                renameTextField = tf
            } else {
                nameBtn.title = ""
                nameLabel.autoresizingMask = [.width, .height]
                nameBtn.addSubview(nameLabel)
                nameBtn.isEnabled = group.id != DotistGroup.inboxID
                nameBtn.onAction = { [weak self] in self?.onBeginRename?() }
                addSubview(nameBtn)
            }

            swatchBtn.setAccessibilityLabel(model.text("分组颜色"))
            swatchBtn.onAction = { [weak self] in
                guard let self else { return }
                self.onOpenColor?(self.swatchBtn)
            }
            addSubview(swatchBtn)

            deleteBtn.title = ""
            let xIcon = OpticalSymbolView(name: "xmark", size: 11, color: DotistDesign.muted)
            xIcon.autoresizingMask = [.width, .height]
            deleteBtn.addSubview(xIcon)
            deleteBtn.onAction = { [weak self] in self?.onDelete?() }
            deleteBtn.setAccessibilityLabel(model.text("删除"))
            addSubview(deleteBtn)
        }

        required init?(coder: NSCoder) { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) { dragIcon.active = true }
        override func mouseExited(with event: NSEvent) { dragIcon.active = false }

        override func mouseDown(with event: NSEvent) {
            let pt = convert(event.locationInWindow, from: nil)
            if pt.x <= 32 {
                dragStartY = event.locationInWindow.y
            }
        }

        override func mouseUp(with event: NSEvent) {
            guard let startY = dragStartY else { return }
            dragStartY = nil
            let delta = startY - event.locationInWindow.y
            let target = min(max(0, index + Int((delta / 40).rounded())), max(0, totalCount - 1))
            if target != index { onMoveTo?(target) }
        }

        override func layout() {
            super.layout()
            // Center grip directly under header back button (14 + 13 = 27pt)
            // Align group name left edge directly under header "分组" title (14 + 36 = 50pt)
            dragIcon.frame = CGRect(x: 5, y: 10, width: 16, height: 20)
            deleteBtn.frame = CGRect(x: bounds.width - 24, y: 8, width: 24, height: 24)
            swatchBtn.frame = CGRect(x: deleteBtn.frame.minX - 28, y: 8, width: 24, height: 24)
            let nameW = max(40, swatchBtn.frame.minX - 36 - 8)
            if let tf = renameTextField {
                tf.frame = tf.frame(forAlignmentRect: CGRect(x: 36, y: 8, width: nameW, height: 24))
            } else {
                nameBtn.frame = CGRect(x: 36, y: 8, width: nameW, height: 24)
            }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            if let tf = renameTextField { onCommitRename?(tf.stringValue) }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            if selector == #selector(NSResponder.insertNewline(_:)) {
                if let tf = renameTextField { onCommitRename?(tf.stringValue) }
                return true
            }
            if selector == #selector(NSResponder.cancelOperation(_:)) {
                onCancelRename?()
                return true
            }
            return false
        }
    }
}
