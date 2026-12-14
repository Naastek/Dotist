import AppKit
import Combine
import DotistCore

/// Pure AppKit quick-add floating sheet with natural date parsing, group cycling,
/// and borderless due-date menu.
@MainActor
final class QuickAddView: FlippedView, NSTextFieldDelegate {
    let model: AppModel
    private let close: () -> Void

    private let surfaceView = FloatingSurfaceView()
    private let shadowView = ShadowInvalidationView()
    private let dragHandle = WindowDragHandleView()
    private let inputField = ComposerTextField()
    private let groupButton = DotistPlainButton()
    private let groupLabel = OpticalTextView()
    private let dueButton = DotistPlainButton()
    private let dueLabel = OpticalTextView()
    private let hintLabel = OpticalTextView()

    private var titleText = ""
    private var composing = false
    private var submitting = false
    private var category: String
    private var entryDate = TaskEntryDate()
    private var cancellables: Set<AnyCancellable> = []

    private var choices: [(String, String)] {
        let today = Date()
        let calendar = Calendar.current
        let weekday = calendar.component(.weekday, from: today)
        let nextMonday = (2 - weekday + 7) % 7
        return [
            ("今天", today.dotistDay),
            ("明天", calendar.date(byAdding: .day, value: 1, to: today)!.dotistDay),
            ("下周一", calendar.date(byAdding: .day, value: nextMonday == 0 ? 7 : nextMonday, to: today)!.dotistDay),
        ]
    }

    private var groupIDs: [String] { [DotistGroup.inboxID] + model.visibleGroups.map(\.id) }
    private var group: DotistGroup? {
        model.groups.first { $0.id == category } ?? model.groups.first { $0.id == DotistGroup.inboxID }
    }

    init(model: AppModel, close: @escaping () -> Void) {
        self.model = model
        self.close = close
        self.category = DotistProcessDefaults.standard.string(forKey: "dotist.quick.group") ?? DotistGroup.inboxID
        super.init(frame: NSRect(x: 0, y: 0, width: 520, height: 108))

        wantsLayer = true
        setAccessibilityElement(false)

        surfaceView.compact = false
        surfaceView.material = model.settings.resolvedPanelMaterial
        surfaceView.groupColor = .none
        addSubview(surfaceView)
        addSubview(shadowView)
        addSubview(dragHandle)

        inputField.rowHeight = 30
        inputField.isBordered = false
        inputField.drawsBackground = false
        inputField.focusRingType = .none
        inputField.delegate = self
        inputField.compositionChanged = { [weak self] composing in
            guard let self, self.composing != composing else { return }
            self.composing = composing
            self.refreshUI()
        }
        addSubview(inputField)

        groupButton.onAction = { [weak self] in self?.cycle(1) }
        groupButton.addSubview(groupLabel)
        addSubview(groupButton)

        dueButton.onAction = { [weak self] in self?.showDueMenu() }
        dueButton.setAccessibilityIdentifier("quick-add-due")
        dueButton.addSubview(dueLabel)
        addSubview(dueButton)

        addSubview(hintLabel)

        model.$groups.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self, self.window == nil || self.window?.isVisible == true else { return }
            self.refreshUI()
        }.store(in: &cancellables)
        model.$settings.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self, self.window == nil || self.window?.isVisible == true else { return }
            self.refreshUI()
        }.store(in: &cancellables)
        model.$error.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self, self.window == nil || self.window?.isVisible == true else { return }
            self.refreshUI()
        }.store(in: &cancellables)

        DotistTypography.shared.$preferences
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.window == nil || self.window?.isVisible == true else { return }
                self.refreshUI()
            }
            .store(in: &cancellables)

        refreshUI()
    }

    required init?(coder: NSCoder) { nil }

    func focusInput() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.inputField.currentEditor() == nil else { return }
            self.window?.makeFirstResponder(self.inputField)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        refreshUI()
        focusInput()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshUI()
    }

    override func cancelOperation(_ sender: Any?) {
        close()
    }

    override func layout() {
        super.layout()
        surfaceView.frame = bounds
        shadowView.frame = bounds
        dragHandle.frame = bounds

        let padX: CGFloat = 22
        let contentW = max(0, bounds.width - padX * 2)
        let totalH: CGFloat = 30 + 10 + 24
        let topY = max(16, (bounds.height - totalH) / 2)

        let fieldAlign = CGRect(x: padX, y: topY, width: contentW, height: 30)
        inputField.frame = inputField.frame(forAlignmentRect: fieldAlign)

        let rowY = topY + 30 + 10
        var x = padX

        if group != nil {
            groupButton.isHidden = false
            let gw = ceil(groupLabel.intrinsicContentSize.width)
            groupButton.frame = CGRect(x: x, y: rowY, width: gw, height: 24)
            groupLabel.frame = CGRect(x: 0, y: (24 - ceil(groupLabel.intrinsicContentSize.height)) / 2, width: gw, height: ceil(groupLabel.intrinsicContentSize.height))
            x += gw + 14
        } else {
            groupButton.isHidden = true
        }

        let dw = ceil(dueLabel.intrinsicContentSize.width)
        dueButton.frame = CGRect(x: x, y: rowY, width: dw, height: 24)
        dueLabel.frame = CGRect(x: 0, y: (24 - ceil(dueLabel.intrinsicContentSize.height)) / 2, width: dw, height: ceil(dueLabel.intrinsicContentSize.height))
        x += dw + 14

        let hintMaxW = max(0, bounds.width - padX - x)
        let hintSize = hintLabel.intrinsicContentSize
        let hw = min(hintMaxW, ceil(hintSize.width))
        let hh = ceil(hintSize.height)
        hintLabel.frame = CGRect(x: bounds.width - padX - hw, y: rowY + (24 - hh) / 2, width: hw, height: hh)
    }

    private func refreshUI() {
        appearance = DotistDesign.appearance(for: model.settings.theme)
        surfaceView.material = model.settings.resolvedPanelMaterial
        let font = DotistDesign.nativeFont(22, language: model.language)
        let placeholder = model.text("写下一件小事")
        inputField.setAccessibilityLabel(model.text("快速添加"))
        inputField.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [.font: font, .foregroundColor: DotistDesign.faint]
        )
        inputField.configure(font: font, reference: titleText.isEmpty ? placeholder : titleText)
        if inputField.stringValue != titleText && (inputField.currentEditor() as? NSTextView)?.hasMarkedText() != true {
            inputField.stringValue = titleText
        }

        let shownDue = entryDate.resolve(titleText, composing: composing).day
        let dateLabel = shownDue.map(model.dueLabel) ?? model.text(entryDate.selection == .cleared ? "无日期" : "到期日")

        if let group {
            groupLabel.configure(
                title: model.groupDisplayName(group.id),
                size: 12,
                weight: .semibold,
                serif: true,
                language: model.language,
                color: DotistDesign.ink
            )
            groupButton.setAccessibilityLabel(model.groupDisplayName(group.id))
        }

        dueLabel.configure(
            title: dateLabel,
            size: 12,
            weight: .regular,
            serif: false,
            language: model.language,
            color: shownDue == nil ? DotistDesign.muted : DotistDesign.accent
        )
        dueButton.isEnabled = !composing
        dueButton.setAccessibilityLabel(model.text("设置到期日"))
        dueButton.setAccessibilityValue(dateLabel)

        let hintText = model.error.map { model.text($0) } ?? model.text("回车添加 · Esc 关闭 · Tab 换分组")
        hintLabel.configure(
            title: hintText,
            size: 12,
            weight: .regular,
            serif: false,
            language: model.language,
            color: model.error == nil ? DotistDesign.faint : DotistDesign.danger
        )

        needsLayout = true
    }

    #if DEBUG
    static var testDueMenuInterceptor: ((NSMenu) -> Void)?
    #endif

    private func showDueMenu() {
        guard !composing else { return }
        let shownDue = entryDate.resolve(titleText, composing: composing).day
        let menu = NSMenu()
        for (label, day) in choices {
            let item = NSMenuItem(title: model.text(label), action: #selector(selectDueDate(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = day
            menu.addItem(item)
        }
        if shownDue != nil {
            menu.addItem(.separator())
            let clearItem = NSMenuItem(title: model.text("清除到期日"), action: #selector(clearDueDate), keyEquivalent: "")
            clearItem.target = self
            menu.addItem(clearItem)
        }
        #if DEBUG
        if let interceptor = Self.testDueMenuInterceptor {
            interceptor(menu)
            return
        }
        #endif
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: dueButton.bounds.height + 4), in: dueButton)
    }

    @objc private func selectDueDate(_ sender: NSMenuItem) {
        guard let day = sender.representedObject as? String else { return }
        entryDate.selection = .selected(day)
        refreshUI()
    }

    @objc private func clearDueDate() {
        entryDate.selection = .cleared
        refreshUI()
    }

    private func cycle(_ step: Int) {
        guard !groupIDs.isEmpty else { return }
        let index = groupIDs.firstIndex(of: category) ?? 0
        category = groupIDs[(index + step + groupIDs.count) % groupIDs.count]
        DotistProcessDefaults.standard.set(category, forKey: "dotist.quick.group")
        refreshUI()
    }

    private func add() {
        guard !composing, !submitting, let group else { return }
        let entry = entryDate.resolve(titleText)
        guard !entry.title.isEmpty else { return }
        submitting = true
        model.change(completed: { [weak self] in
            self?.submitting = false
            self?.close()
        }, failed: { [weak self] in
            self?.submitting = false
        }) {
            _ = try $0.addTask(title: entry.title, category: group.id, dueDate: entry.day)
        }
    }

    // MARK: - NSTextFieldDelegate

    func controlTextDidBeginEditing(_ notification: Notification) {
        if let editor = notification.userInfo?["NSFieldEditor"] as? NSTextView {
            editor.insertionPointColor = DotistDesign.accent
            editor.allowsUndo = true
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        titleText = inputField.stringValue
        refreshUI()
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        if composing {
            composing = false
            refreshUI()
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if textView.hasMarkedText() { return false }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) { add(); return true }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) { close(); return true }
        if commandSelector == #selector(NSResponder.insertTab(_:)) { cycle(1); return true }
        if commandSelector == #selector(NSResponder.insertBacktab(_:)) { cycle(-1); return true }
        return false
    }
}
