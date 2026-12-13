import AppKit

/// Pure AppKit keyboard shortcut recorder button with optical title alignment.
final class ShortcutButton: NSButton {
    var begin: () -> Void = {}
    var finish: (String?) -> Void = { _ in }
    var recordingText = ""
    var normalTitle = ""
    var recording = false
    var showsPlaceholder = false
    private var resignObserver: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        cell = OpticalShortcutCell(textCell: "")
        isBordered = false
        focusRingType = .none
        alignment = .right
        setButtonType(.momentaryChange)
        target = self
        action = #selector(startRecording(_:))
    }

    required init?(coder: NSCoder) { nil }

    func configure(
        value: String,
        label: String,
        empty: String,
        recordingText: String,
        language: String = "en",
        begin: @escaping () -> Void,
        finish: @escaping (String?) -> Void
    ) {
        self.font = DotistDesign.nativeFont(13, language: language)
        self.begin = begin
        self.finish = finish
        self.recordingText = recordingText
        self.showsPlaceholder = value.isEmpty
        self.normalTitle = value.isEmpty
            ? empty
            : value
                .replacingOccurrences(of: "CommandOrControl", with: "⌘")
                .replacingOccurrences(of: "Command", with: "⌘")
                .replacingOccurrences(of: "Control", with: "⌃")
                .replacingOccurrences(of: "Alt", with: "⌥")
                .replacingOccurrences(of: "Shift", with: "⇧")
                .replacingOccurrences(of: "+", with: " ")
        setAccessibilityLabel(label)
        if !recording { title = normalTitle }
        needsDisplay = true
    }

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        needsDisplay = true
        return accepted
    }

    override func draw(_ dirtyRect: NSRect) {
        contentTintColor = window?.firstResponder === self
            ? DotistDesign.accent
            : (showsPlaceholder ? DotistDesign.faint : DotistDesign.ink)
        super.draw(dirtyRect)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        guard let window else {
            if recording { stop(nil) }
            return
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            guard let self, self.recording else { return }
            self.stop(nil)
        }
    }

    deinit {
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
    }

    @objc func startRecording(_ sender: Any?) {
        guard !recording else { return }
        recording = true
        begin()
        title = recordingText
        if window?.makeFirstResponder(self) != true { stop(nil) }
    }

    override func keyDown(with event: NSEvent) {
        guard recording else { super.keyDown(with: event); return }
        if event.keyCode == 53 { stop(nil); return }
        if let accelerator = GlobalShortcuts.accelerator(event) { stop(accelerator) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording else { return super.performKeyEquivalent(with: event) }
        keyDown(with: event)
        return true
    }

    override func resignFirstResponder() -> Bool {
        if recording { stop(nil) }
        needsDisplay = true
        return super.resignFirstResponder()
    }

    private func stop(_ value: String?) {
        recording = false
        title = normalTitle
        finish(value)
    }
}

private final class OpticalShortcutCell: NSButtonCell {
    override func titleRect(forBounds rect: NSRect) -> NSRect {
        guard let font else { return super.titleRect(forBounds: rect) }
        return TextLineGeometry(font: font, in: super.titleRect(forBounds: rect), sample: title).lineRect
    }
}
