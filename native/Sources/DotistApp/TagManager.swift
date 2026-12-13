import AppKit
import Combine
import DotistCore

/// Pure AppKit tag management view (used inline in MainPanelView and as a sheet in SettingsWindow).
@MainActor
final class TagManagerView: FlippedView {
    let model: AppModel
    let onClose: () -> Void
    let onSwitchToGroups: () -> Void
    let onSelectTag: (String) -> Void
    let onRenameTag: (String, String) -> Void

    private let headerDrag = WindowDragHandleView()
    private let backBtn = DotistPlainButton()
    private let groupsTabBtn = DotistPlainButton()
    private let groupsTabLabel = OpticalTextView(title: "", size: 15, weight: .regular, language: "en", color: DotistDesign.faint)
    private let tagsTitle = OpticalTextView(title: "", size: 15, weight: .semibold, language: "en", color: DotistDesign.ink)
    private let countLabel = OpticalTextView(title: "", size: 11.5, language: "en", color: DotistDesign.faint)

    private let scrollView = NSScrollView()
    private let documentView = FlippedView()
    private let emptyHint = NSTextField(wrappingLabelWithString: "")
    private let footerLabel = NSTextField(wrappingLabelWithString: "")

    private var renamingTag: String?
    private var saving = false
    private var rowViews: [TagRowView] = []
    private var subscriptions: Set<AnyCancellable> = []

    init(
        model: AppModel,
        close: @escaping () -> Void,
        groups: @escaping () -> Void,
        select: @escaping (String) -> Void,
        onRename: @escaping (String, String) -> Void = { _, _ in }
    ) {
        self.model = model
        self.onClose = close
        self.onSwitchToGroups = groups
        self.onSelectTag = select
        self.onRenameTag = onRename
        super.init(frame: NSRect(x: 0, y: 0, width: 364, height: 500))
        wantsLayer = true
        setupHeader()
        setupBody()
        reload()

        model.$tasks.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.reload() }
        }.store(in: &subscriptions)
        model.$tagDescription.dropFirst().sink { [weak self] _ in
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

        groupsTabBtn.title = ""
        groupsTabBtn.pressScale = 0.96
        groupsTabLabel.autoresizingMask = [.width, .height]
        groupsTabBtn.addSubview(groupsTabLabel)
        groupsTabBtn.onHoverChange = { [weak self] hovering in
            self?.groupsTabLabel.textColor = hovering ? DotistDesign.muted : DotistDesign.faint
        }
        groupsTabBtn.onAction = { [weak self] in self?.onSwitchToGroups() }
        addSubview(groupsTabBtn)

        addSubview(tagsTitle)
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

        for lbl in [emptyHint, footerLabel] {
            lbl.isEditable = false
            lbl.isSelectable = false
            lbl.drawsBackground = false
            lbl.isBezeled = false
            lbl.alignment = .center
            lbl.textColor = DotistDesign.muted
            documentView.addSubview(lbl)
        }
    }

    func reload() {
        let lang = model.language
        let tags = model.orderedTagCounts
        backBtn.setAccessibilityLabel(model.text("返回任务列表"))
        groupsTabLabel.title = model.text("分组")
        groupsTabLabel.language = lang
        tagsTitle.title = model.text("标签")
        tagsTitle.language = lang
        countLabel.title = model.text("{n} 个").replacingOccurrences(of: "{n}", with: "\(tags.count)")
        countLabel.language = lang

        emptyHint.font = DotistDesign.font(12, language: lang)
        emptyHint.stringValue = model.text("在任务里写 #词 就会有标签，比如：写周报 #sideproject。")
        emptyHint.isHidden = !tags.isEmpty

        footerLabel.font = DotistDesign.font(12, language: lang)
        footerLabel.stringValue = model.text("只移除标题里的 #标签，任务会保留。")

        rowViews.forEach { $0.removeFromSuperview() }
        rowViews.removeAll()

        var activeRenameField: ComposerTextField?
        for (index, tag) in tags.enumerated() {
            let row = TagRowView(tag: tag, index: index, totalCount: tags.count, isRenaming: renamingTag == tag.tag, language: lang, model: model)
            row.onSelect = { [weak self] in
                self?.onSelectTag(tag.tag)
                self?.onClose()
            }
            row.onBeginRename = { [weak self] in
                self?.renamingTag = tag.tag
                self?.reload()
            }
            row.onCommitRename = { [weak self] newName in
                self?.saveRename(tag.tag, newName: newName)
            }
            row.onCancelRename = { [weak self] in
                self?.renamingTag = nil
                self?.reload()
            }
            row.onDelete = { [weak self] in
                self?.model.deleteTag(tag.tag)
            }
            row.onMoveTo = { [weak self] targetIndex in
                self?.model.moveTag(tag.tag, toIndex: targetIndex)
            }
            documentView.addSubview(row)
            rowViews.append(row)
            if renamingTag == tag.tag { activeRenameField = row.renameTextField }
        }

        needsLayout = true
        layout()
        if let activeRenameField {
            DispatchQueue.main.async { [weak self, weak activeRenameField] in
                guard let activeRenameField, let window = self?.window else { return }
                window.makeFirstResponder(activeRenameField)
            }
        }
    }

    private func saveRename(_ tag: String, newName: String) {
        guard renamingTag == tag, !saving else { return }
        let normalized = String(newName.trimmingCharacters(in: .whitespacesAndNewlines).drop(while: { $0 == "#" }).filter { !$0.isWhitespace }.prefix(24))
        guard !normalized.isEmpty && normalized != tag else {
            renamingTag = nil
            reload()
            return
        }
        saving = true
        let wasModelSelected = model.activeTag == tag
        model.change(completed: { [weak self] in
            guard let self else { return }
            self.saving = false
            self.renamingTag = nil
            if wasModelSelected { self.model.selectTag(normalized) }
            self.onRenameTag(tag, normalized)
            self.reload()
        }, failed: { [weak self] in self?.saving = false }) { try $0.retag(tag, replacement: normalized) }
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        headerDrag.frame = CGRect(x: 0, y: 0, width: w, height: 48)
        backBtn.frame = CGRect(x: 14, y: 11, width: 26, height: 26)
        let gw = ceil(groupsTabLabel.intrinsicContentSize.width)
        groupsTabBtn.frame = CGRect(x: 50, y: 11, width: gw, height: 26)
        let tw = ceil(tagsTitle.intrinsicContentSize.width)
        tagsTitle.frame = CGRect(x: 50 + gw + 16, y: 11, width: tw, height: 26)
        let cw = ceil(countLabel.intrinsicContentSize.width)
        countLabel.frame = CGRect(x: w - 16 - cw, y: 11, width: cw, height: 26)

        scrollView.frame = CGRect(x: 0, y: 48, width: w, height: max(0, bounds.height - 48))
        let contentW = max(100, w - 28)
        if !emptyHint.isHidden && rowViews.isEmpty {
            emptyHint.preferredMaxLayoutWidth = contentW
            footerLabel.preferredMaxLayoutWidth = contentW
            let eh = max(18, ceil(emptyHint.fittingSize.height))
            let fh = max(18, ceil(footerLabel.fittingSize.height))
            let blockH = eh + 10 + fh
            let startY = max(16, (scrollView.bounds.height - blockH) / 2)
            emptyHint.frame = CGRect(x: 14, y: startY, width: contentW, height: eh)
            footerLabel.frame = CGRect(x: 14, y: startY + eh + 10, width: contentW, height: fh)
            documentView.frame = CGRect(x: 0, y: 0, width: w, height: max(scrollView.bounds.height, startY + blockH + 16))
        } else {
            var y: CGFloat = 2
            for row in rowViews {
                row.frame = CGRect(x: 14, y: y, width: contentW, height: 40)
                y += 40
            }
            y += 12
            footerLabel.preferredMaxLayoutWidth = contentW
            let fh = max(18, ceil(footerLabel.fittingSize.height))
            let remainingH = max(fh + 24, scrollView.bounds.height - y - 12)
            let footerY = y + max(0, (remainingH - fh) / 2)
            footerLabel.frame = CGRect(x: 14, y: footerY, width: contentW, height: fh)
            documentView.frame = CGRect(x: 0, y: 0, width: w, height: max(scrollView.bounds.height, footerY + fh + 16))
        }
    }

    override func cancelOperation(_ sender: Any?) {
        if renamingTag != nil { renamingTag = nil; reload() }
        else { onClose() }
    }

    private final class TagRowView: FlippedView, NSTextFieldDelegate {
        let index: Int
        let totalCount: Int
        var onSelect: (() -> Void)?
        var onBeginRename: (() -> Void)?
        var onCommitRename: ((String) -> Void)?
        var onCancelRename: (() -> Void)?
        var onDelete: (() -> Void)?
        var onMoveTo: ((Int) -> Void)?

        private let dragIcon = DotistGripHandleView()
        private let tagBtn = DotistPlainButton()
        private let tagLabel: OpticalTextView
        private(set) var renameTextField: ComposerTextField?
        private let openCountLabel: OpticalTextView
        private let renameBtn = DotistPlainButton()
        private let renameBtnLabel: OpticalTextView
        private let deleteBtn = DotistPlainButton()
        private var trackingArea: NSTrackingArea?
        private var dragStartY: CGFloat?

        init(tag: DotistTagCount, index: Int, totalCount: Int, isRenaming: Bool, language: String, model: AppModel) {
            self.index = index
            self.totalCount = totalCount
            self.tagLabel = OpticalTextView(title: "#" + tag.tag, size: 13.5, weight: .regular, language: language, color: DotistDesign.ink)
            self.openCountLabel = OpticalTextView(title: "\(tag.open)", size: 11.5, language: language, color: DotistDesign.faint)
            self.renameBtnLabel = OpticalTextView(title: model.text("重命名"), size: 11.5, language: language, color: DotistDesign.faint)
            super.init(frame: NSRect(x: 0, y: 0, width: 320, height: 40))

            addSubview(dragIcon)
            if isRenaming {
                let tf = ComposerTextField()
                tf.rowHeight = 24
                let font = DotistDesign.nativeFont(13.5, weight: .regular, language: language)
                tf.configure(font: font, reference: tag.tag)
                tf.stringValue = tag.tag
                tf.delegate = self
                addSubview(tf)
                renameTextField = tf
            } else {
                tagBtn.title = ""
                tagLabel.autoresizingMask = [.width, .height]
                tagBtn.addSubview(tagLabel)
                tagBtn.onAction = { [weak self] in self?.onSelect?() }
                addSubview(tagBtn)
            }

            addSubview(openCountLabel)

            renameBtn.title = ""
            renameBtnLabel.autoresizingMask = [.width, .height]
            renameBtn.addSubview(renameBtnLabel)
            renameBtn.onAction = { [weak self] in self?.onBeginRename?() }
            addSubview(renameBtn)

            deleteBtn.title = ""
            let trashIcon = OpticalSymbolView(name: "trash", size: 11, color: DotistDesign.muted)
            trashIcon.autoresizingMask = [.width, .height]
            deleteBtn.addSubview(trashIcon)
            deleteBtn.onAction = { [weak self] in self?.onDelete?() }
            deleteBtn.setAccessibilityLabel(model.text("移除标签 {tag}").replacingOccurrences(of: "{tag}", with: tag.tag))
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
            if convert(event.locationInWindow, from: nil).x <= 32 { dragStartY = event.locationInWindow.y }
        }

        override func mouseUp(with event: NSEvent) {
            guard let startY = dragStartY else { return }
            dragStartY = nil
            let target = min(max(0, index + Int(((startY - event.locationInWindow.y) / 40).rounded())), max(0, totalCount - 1))
            if target != index { onMoveTo?(target) }
        }

        override func layout() {
            super.layout()
            dragIcon.frame = CGRect(x: 5, y: 10, width: 16, height: 20)
            deleteBtn.frame = CGRect(x: bounds.width - 24, y: 8, width: 24, height: 24)
            let rw = ceil(renameBtnLabel.intrinsicContentSize.width)
            renameBtn.frame = CGRect(x: deleteBtn.frame.minX - 8 - rw, y: 8, width: rw, height: 24)
            let cw = ceil(openCountLabel.intrinsicContentSize.width)
            openCountLabel.frame = CGRect(x: renameBtn.frame.minX - 8 - cw, y: 8, width: cw, height: 24)
            let nameW = max(40, openCountLabel.frame.minX - 36 - 8)
            if let tf = renameTextField {
                tf.frame = tf.frame(forAlignmentRect: CGRect(x: 36, y: 8, width: nameW, height: 24))
            } else {
                tagBtn.frame = CGRect(x: 36, y: 8, width: nameW, height: 24)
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
