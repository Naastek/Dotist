import AppKit
import DotistCore

extension SettingsWindowView {
    func makeGroup(_ title: String, footer: String = "", rows: [NSView], width: CGFloat) -> SettingsGroupView {
        let group = SettingsGroupView(
            title: model.text(title),
            footer: footer.isEmpty ? "" : model.text(footer),
            language: model.language,
            emphasized: emphasized == rowID(title),
            rows: rows
        )
        _ = group.layoutToWidth(width)
        return group
    }

    func makeRow(_ label: String, stacked: Bool = false, controls: [NSView], last: Bool = false) -> SettingsFormRowView {
        let id = rowID(label)
        let row = SettingsFormRowView(
            title: model.text(label),
            language: model.language,
            emphasized: emphasized == id,
            stacked: stacked,
            showDivider: !last,
            controls: controls
        )
        anchorViews[id] = row
        row.setAccessibilityIdentifier("settings-row-" + id)
        return row
    }

    func makeInfoRow(_ label: String, _ value: String, last: Bool = false) -> SettingsFormRowView {
        let lbl = NSTextField(labelWithString: value)
        lbl.font = DotistDesign.font(12, language: model.language)
        lbl.textColor = DotistDesign.muted
        lbl.isSelectable = true
        lbl.maximumNumberOfLines = 2
        lbl.sizeToFit()
        lbl.frame.size = CGSize(width: min(320, ceil(lbl.bounds.width)), height: ceil(lbl.bounds.height))
        return makeRow(label, controls: [lbl], last: last)
    }

    /// Renders keyboard shortcut chords as crisp tactile keycap pills (`[["⌘", "N"], ["⌫"]]` separated by `/` or `·`).
    func makeKeycapRow(_ label: String, chords: [[String]], separator: String = "/", last: Bool = false) -> SettingsFormRowView {
        let group = SettingsKeycapGroupView(chords: chords, separator: separator, language: model.language)
        return makeRow(label, controls: [group], last: last)
    }

    func makeSwitch(label: String, isOn: Bool, onChange: @escaping (Bool) -> Void) -> NSSwitch {
        let toggle = CallbackSwitch { [weak self] on in
            self?.noteSwitchInteraction()
            onChange(on)
        }
        toggle.controlSize = .small
        toggle.state = isOn ? .on : .off
        toggle.setAccessibilityLabel(model.text(label))
        let intrinsic = toggle.intrinsicContentSize
        let width = intrinsic.width > 0 ? ceil(intrinsic.width) : 32
        let height = intrinsic.height > 0 ? ceil(intrinsic.height) : 20
        toggle.frame = CGRect(x: 0, y: 0, width: width, height: height)
        return toggle
    }

    func makeSwitchRow(_ label: String, value: Bool, last: Bool = false, change: @escaping (inout DotistSettingsPatch, Bool) -> Void) -> SettingsFormRowView {
        let sw = makeSwitch(label: label, isOn: value) { [weak self] on in
            self?.update { change(&$0, on) }
        }
        return makeRow(label, controls: [sw], last: last)
    }

    func makeSliderRow(_ label: String, value: Double, range: ClosedRange<Double>, unit: String = "秒", last: Bool = false, change: @escaping (inout DotistSettingsPatch, Double) -> Void) -> SettingsFormRowView {
        let valLabel = NSTextField(labelWithString: "\(Int(value))\(unit == "秒" ? model.text(" 秒") : unit)")
        valLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        valLabel.textColor = DotistDesign.muted
        valLabel.alignment = .right
        valLabel.frame = CGRect(x: 0, y: 0, width: 56, height: 20)

        let slider = CallbackSlider(value: value, range: range) { [weak self] newValue, isFinal in
            guard let self else { return }
            valLabel.stringValue = "\(Int(newValue))\(unit == "秒" ? self.model.text(" 秒") : unit)"
            self.isDraggingSlider = !isFinal
            self.update { change(&$0, newValue) }
            if isFinal && self.pendingSyncAfterSliderDrag {
                self.pendingSyncAfterSliderDrag = false
                self.scheduleSyncAll()
            }
        }
        slider.controlSize = .small
        slider.frame = CGRect(x: 0, y: 0, width: 110, height: 20)
        slider.setAccessibilityLabel(model.text(label))

        return makeRow(label, controls: [slider, valLabel], last: last)
    }

    func makePopupMenu(label: String, value: String, options: [(String, String)], choose: @escaping (String) -> Void) -> NSPopUpButton {
        let popup = CallbackPopUpButton(options: options, selectedID: value, onSelect: choose)
        popup.controlSize = .small
        popup.font = DotistDesign.nativeFont(13, language: model.language)
        popup.frame = CGRect(x: 0, y: 0, width: 210, height: 26)
        popup.setAccessibilityLabel(model.text(label))
        return popup
    }

    func makePushButton(_ title: String, action: @escaping () -> Void) -> NSButton {
        let btn = CallbackPushButton(title: title, onClick: action)
        btn.bezelStyle = .rounded
        btn.controlSize = .small
        btn.sizeToFit()
        btn.frame.size.height = 24
        return btn
    }

    func makeShortcutRow(_ label: String, action: DotistShortcutAction, last: Bool = false) -> SettingsFormRowView {
        let id = action.rawValue
        let key = action.scopeKey
        let value = action.binding(in: model.settings)
        let scope = model.settings.shortcutScopes[key] ?? "app"
        let scopeTitle = model.text(scope == "global" ? "全局" : scope == "off" ? "不启用" : "仅 Dotist")

        let scopeBtn = DotistPlainButton()
        scopeBtn.frame = CGRect(x: 0, y: 0, width: 96, height: 24)
        scopeBtn.setAccessibilityLabel(model.text("作用域"))
        scopeBtn.setAccessibilityValue(scopeTitle)
        scopeBtn.setAccessibilityIdentifier("shortcut-scope:\(key)")

        let chev = OpticalSymbolView()
        chev.configure(name: "chevron.down", size: 8, weight: .regular, color: DotistDesign.muted)
        chev.frame = CGRect(x: 0, y: 6, width: 10, height: 12)
        scopeBtn.addSubview(chev)

        let scopeLbl = OpticalTextView()
        scopeLbl.configure(title: scopeTitle, size: 13, weight: .regular, serif: false, language: model.language, color: DotistDesign.muted)
        scopeLbl.frame = CGRect(x: 16, y: 2, width: 80, height: 20)
        scopeBtn.addSubview(scopeLbl)

        scopeBtn.onAction = { [weak self, weak scopeBtn] in
            guard let self, let scopeBtn else { return }
            let menu = NSMenu()
            for (option, title) in [("global", "全局"), ("app", "仅 Dotist"), ("off", "不启用")] {
                let item = ContextMenuActionItem(title: self.model.text(title)) { [weak self] in
                    self?.changeShortcutScope(key, option)
                }
                item.state = option == scope ? .on : .off
                menu.addItem(item)
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: scopeBtn.bounds.height + 2), in: scopeBtn)
        }

        let recorder = ShortcutButton(frame: CGRect(x: 0, y: 0, width: 130, height: 28))
        recorder.configure(
            value: value,
            label: model.text(label),
            empty: model.text("未设置"),
            recordingText: model.text("按下新的快捷键…"),
            language: model.language,
            begin: { [weak self] in
                self?.shortcutRecordingActive = true
                self?.beginShortcutCapture()
            },
            finish: { [weak self] captured in
                guard let self else { return }
                self.shortcutRecordingActive = false
                self.endShortcutCapture(id, captured)
                if self.pendingSyncAfterRecording {
                    self.pendingSyncAfterRecording = false
                    self.scheduleSyncAll()
                }
            }
        )

        let clearBtn = DotistPlainButton()
        clearBtn.frame = CGRect(x: 0, y: 0, width: 22, height: 22)
        clearBtn.isEnabled = !value.isEmpty
        clearBtn.alphaValue = value.isEmpty ? 0 : 1
        clearBtn.setAccessibilityLabel(model.text("清除"))
        clearBtn.setAccessibilityIdentifier("shortcut-clear:\(key)")
        let xSym = OpticalSymbolView()
        xSym.configure(name: "xmark", size: 10, weight: .regular, color: DotistDesign.faint)
        xSym.frame = CGRect(x: 5, y: 5, width: 12, height: 12)
        clearBtn.addSubview(xSym)
        clearBtn.onAction = { [weak self] in
            self?.beginShortcutCapture()
            self?.endShortcutCapture(id, "")
        }

        return makeRow(label, controls: [scopeBtn, recorder, clearBtn], last: last)
    }
}

// MARK: - Lightweight Callback AppKit Controls

final class CallbackSwitch: NSSwitch {
    private let onChange: (Bool) -> Void
    init(onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero)
        target = self
        action = #selector(toggled)
    }
    required init?(coder: NSCoder) { nil }
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        state = state == .on ? .off : .on
        onChange(state == .on)
        return true
    }
    @objc private func toggled() { onChange(state == .on) }
}

final class CallbackSlider: NSSlider {
    private let onChange: (Double, Bool) -> Void
    init(value: Double, range: ClosedRange<Double>, onChange: @escaping (Double, Bool) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero)
        minValue = range.lowerBound
        maxValue = range.upperBound
        doubleValue = value
        isContinuous = true
        target = self
        action = #selector(slid)
    }
    required init?(coder: NSCoder) { nil }
    @objc private func slid() {
        let eventType = NSApp.currentEvent?.type
        let isDragging = eventType == .leftMouseDown || eventType == .leftMouseDragged
        onChange(doubleValue, !isDragging)
    }
}

final class CallbackPopUpButton: NSPopUpButton {
    private var ids: [String] = []
    private let onSelect: (String) -> Void
    init(options: [(String, String)], selectedID: String, onSelect: @escaping (String) -> Void) {
        self.onSelect = onSelect
        super.init(frame: .zero, pullsDown: false)
        for (id, title) in options {
            if id == "---" {
                menu?.addItem(.separator())
                ids.append("---")
            } else {
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                menu?.addItem(item)
                ids.append(id)
            }
        }
        if let idx = ids.firstIndex(of: selectedID) { selectItem(at: idx) }
        target = self
        action = #selector(picked)
    }
    required init?(coder: NSCoder) { nil }
    @objc private func picked() {
        let idx = indexOfSelectedItem
        guard ids.indices.contains(idx), ids[idx] != "---" else { return }
        onSelect(ids[idx])
    }
}

final class CallbackPushButton: NSButton {
    private let onClick: () -> Void
    init(title: String, onClick: @escaping () -> Void) {
        self.onClick = onClick
        super.init(frame: .zero)
        self.title = title
        target = self
        action = #selector(pressed)
    }
    required init?(coder: NSCoder) { nil }
    @objc private func pressed() { onClick() }
}

final class CallbackTimePicker: NSDatePicker {
    private let onChange: (String) -> Void
    private var lastFormatted: String

    init(timeHHMM: String, locale: Locale, onChange: @escaping (String) -> Void) {
        self.onChange = onChange
        self.lastFormatted = timeHHMM
        super.init(frame: CGRect(x: 0, y: 0, width: 96, height: 24))
        datePickerStyle = .textField
        datePickerElements = .hourMinute
        isBezeled = true
        isBordered = true
        drawsBackground = true
        calendar = Calendar.current
        self.locale = locale
        dateValue = Self.date(fromHHMM: timeHHMM)
        target = self
        action = #selector(changed)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func changed() {
        let components = Calendar.current.dateComponents([.hour, .minute], from: dateValue)
        let formatted = String(format: "%02d:%02d", components.hour ?? 9, components.minute ?? 0)
        guard formatted != lastFormatted else { return }
        lastFormatted = formatted
        onChange(formatted)
    }

    private static func date(fromHHMM value: String) -> Date {
        let parsed = NotificationPlan.parseHHMM(value) ?? (9, 0)
        var components = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        components.hour = parsed.hour
        components.minute = parsed.minute
        components.second = 0
        return Calendar.current.date(from: components) ?? Date()
    }
}
