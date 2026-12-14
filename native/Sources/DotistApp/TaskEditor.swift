import AppKit

/// Pure AppKit inline task editor hosting TaskEditorScrollView + TaskTextView.
@MainActor
final class TaskEditorView: FlippedView, NSTextViewDelegate, NSLayoutManagerDelegate {
    let scrollView = TaskEditorScrollView()
    let textView: TaskTextView

    var text: String {
        get { textView.string }
        set {
            if textView.string != newValue && !textView.hasMarkedText() {
                suppressNextSelectionEvent = true
                textView.string = newValue
                syncSelection()
                measure()
            }
        }
    }

    var font: NSFont {
        didSet {
            textView.font = font
            let paragraph = textView.defaultParagraphStyle ?? Self.makeParagraphStyle()
            textView.typingAttributes = [.font: font, .paragraphStyle: paragraph, .foregroundColor: DotistDesign.ink]
            measure()
        }
    }

    var minRowHeight: CGFloat = 32 { didSet { measure() } }
    var restrictHitTestToText: Bool = false { didSet { textView.restrictHitTestToText = restrictHitTestToText } }
    var onTextChange: ((String) -> Void)?
    var onHeightChange: ((CGFloat) -> Void)?
    var onCaretMove: (() -> Void)?
    var onCommit: (() -> Void)? { didSet { textView.commit = { [weak self] in self?.onCommit?() } } }
    var onCancel: (() -> Void)? { didSet { textView.cancel = { [weak self] in self?.onCancel?() } } }
    var onIndent: ((Bool) -> Void)? { didSet { textView.indent = { [weak self] rev in self?.onIndent?(rev) } } }
    var onBlur: (() -> Void)? { didSet { textView.blur = { [weak self] in self?.onBlur?() } } }

    private(set) var measuredHeight: CGFloat = 32
    private var lastText: String = ""
    private var lastSelectedRange = NSRange(location: NSNotFound, length: 0)
    private var suppressNextSelectionEvent = false

    private static func makeParagraphStyle() -> NSMutableParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = 20
        paragraph.maximumLineHeight = 20
        return paragraph
    }

    init(
        text: String,
        font: NSFont,
        label: String,
        minRowHeight: CGFloat = 32,
        restrictHitTestToText: Bool = false
    ) {
        self.font = font
        self.minRowHeight = minRowHeight
        self.measuredHeight = minRowHeight
        self.restrictHitTestToText = restrictHitTestToText
        let initialInset = max(0, (minRowHeight - 20) / 2)
        self.textView = TaskTextView(frame: NSRect(x: 0, y: 0, width: 120, height: minRowHeight))
        super.init(frame: NSRect(x: 0, y: 0, width: 120, height: minRowHeight))

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = false
        scrollView.autoresizingMask = [.width, .height]

        textView.restrictHitTestToText = restrictHitTestToText
        textView.delegate = self
        textView.layoutManager?.delegate = self
        textView.drawsBackground = false
        textView.isRichText = false
        textView.importsGraphics = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainerInset = NSSize(width: 0, height: initialInset)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.font = font
        textView.opticalSample = text.components(separatedBy: .newlines).first.flatMap { $0.isEmpty ? nil : $0 } ?? "中文任务"
        let paragraph = Self.makeParagraphStyle()
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes = [.font: font, .paragraphStyle: paragraph, .foregroundColor: DotistDesign.ink]
        textView.insertionPointColor = DotistDesign.accent
        textView.textColor = DotistDesign.ink
        textView.string = text
        textView.allowsUndo = true
        textView.setAccessibilityLabel(label)

        scrollView.documentView = textView
        addSubview(scrollView)
        syncSelection()
    }

    required init?(coder: NSCoder) { nil }

    func focus(atWindowPoint clickPoint: CGPoint? = nil) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            self.scrollView.layoutSubtreeIfNeeded()
            window.makeFirstResponder(self.textView)
            self.measure()
            if let clickPoint {
                let local = self.textView.convert(clickPoint, from: nil)
                if self.textView.bounds.insetBy(dx: -4, dy: -4).contains(local) {
                    let index = self.textView.characterIndexForInsertion(at: local)
                    self.suppressNextSelectionEvent = true
                    self.textView.setSelectedRange(NSRange(location: index, length: 0))
                }
            }
            self.syncSelection()
        }
    }

    func detachCallbacks() {
        textView.blur = {}; textView.commit = {}; textView.cancel = {}; textView.indent = { _ in }
        textView.delegate = nil
    }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
        if abs(textView.frame.width - bounds.width) > 0.5 {
            textView.setFrameSize(NSSize(width: bounds.width, height: max(bounds.height, measuredHeight)))
            measure()
        }
    }

    private func syncSelection() {
        lastText = textView.string
        lastSelectedRange = textView.selectedRange()
    }

    func measure() {
        guard let layout = textView.layoutManager, let container = textView.textContainer else { return }
        layout.ensureLayout(for: container)
        let contentHeight = max(20, ceil(layout.usedRect(for: container).height))
        let inset = max(0, (minRowHeight - contentHeight) / 2)
        if abs(textView.textContainerInset.height - inset) > 0.5 {
            textView.textContainerInset = NSSize(width: 0, height: inset)
        }
        let measured = max(minRowHeight, contentHeight)
        if abs(measuredHeight - measured) > 0.5 {
            measuredHeight = measured
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.onHeightChange?(self.measuredHeight)
            }
        }
        textView.invalidateTextCursorRects()
    }

    // MARK: - NSLayoutManagerDelegate

    nonisolated func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
        lineFragmentUsedRect: UnsafeMutablePointer<NSRect>,
        baselineOffset: UnsafeMutablePointer<CGFloat>,
        in textContainer: NSTextContainer,
        forGlyphRange glyphRange: NSRange
    ) -> Bool {
        MainActor.assumeIsolated {
            let rect = CGRect(x: 0, y: 0, width: lineFragmentRect.pointee.width, height: 20)
            let scale = textView.window?.backingScaleFactor ?? 1
            let geometry = TextLineGeometry(font: font, in: rect, sample: textView.opticalSample)
            baselineOffset.pointee = (geometry.baseline * scale).rounded() / scale
            return true
        }
    }

    // MARK: - NSTextViewDelegate

    func textDidChange(_ notification: Notification) {
        lastText = textView.string
        lastSelectedRange = textView.selectedRange()
        onTextChange?(textView.string)
        measure()
        textView.invalidateTextCursorRects()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard !textView.hasMarkedText() else { return }
        let range = textView.selectedRange()
        if suppressNextSelectionEvent {
            suppressNextSelectionEvent = false
            lastText = textView.string
            lastSelectedRange = range
            return
        }
        if textView.string != lastText {
            lastText = textView.string
            lastSelectedRange = range
            return
        }
        if lastSelectedRange.location != NSNotFound && range != lastSelectedRange {
            lastSelectedRange = range
            onCaretMove?()
        } else {
            lastSelectedRange = range
        }
    }
}

final class TaskEditorScrollView: NSScrollView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let editor = documentView as? TaskTextView,
              let superview else { return super.hitTest(point) }
        let localInScroll = convert(point, from: superview)
        guard bounds.contains(localInScroll) else { return nil }
        let localInEditor = editor.convert(localInScroll, from: self)
        guard editor.isPointInTextHitZone(localInEditor) else { return nil }
        return super.hitTest(point)
    }
}

final class TaskTextView: NSTextView {
    static let trailingHitMargin: CGFloat = 12
    static let emptyTextHitWidth: CGFloat = 36

    var opticalSample = "中文任务"
    var restrictHitTestToText = false
    private(set) var registeredCursorRects: [CGRect] = []
    var commit: () -> Void = {}
    var cancel: () -> Void = {}
    var indent: (Bool) -> Void = { _ in }
    var blur: () -> Void = {}

    func textHitRects() -> [CGRect] {
        guard restrictHitTestToText else { return [bounds] }
        guard let layout = layoutManager, let container = textContainer else { return [bounds] }
        layout.ensureLayout(for: container)
        let origin = textContainerOrigin
        let glyphRange = layout.glyphRange(for: container)
        if glyphRange.length == 0 {
            return [CGRect(x: 0, y: 0, width: min(bounds.width, origin.x + Self.emptyTextHitWidth), height: bounds.height)]
        }
        var lineRects: [CGRect] = []
        layout.enumerateLineFragments(forGlyphRange: glyphRange) { _, usedRect, _, _, _ in
            var rect = usedRect.offsetBy(dx: origin.x, dy: origin.y)
            rect.origin.x = 0
            rect.size.width = min(self.bounds.width, usedRect.maxX + origin.x + Self.trailingHitMargin)
            lineRects.append(rect)
        }
        let extra = layout.extraLineFragmentRect
        if !extra.isEmpty {
            var rect = extra.offsetBy(dx: origin.x, dy: origin.y)
            rect.origin.x = 0
            rect.size.width = min(bounds.width, origin.x + Self.emptyTextHitWidth)
            lineRects.append(rect)
        }
        guard !lineRects.isEmpty else {
            return [CGRect(x: 0, y: 0, width: min(bounds.width, origin.x + Self.emptyTextHitWidth), height: bounds.height)]
        }
        lineRects[0].size.height += lineRects[0].origin.y
        lineRects[0].origin.y = 0
        let lastIndex = lineRects.count - 1
        lineRects[lastIndex].size.height = max(lineRects[lastIndex].size.height, bounds.maxY - lineRects[lastIndex].origin.y)
        return lineRects
    }

    func isPointInTextHitZone(_ point: NSPoint) -> Bool {
        guard bounds.contains(point) else { return false }
        return textHitRects().contains { $0.contains(point) }
    }

    func invalidateTextCursorRects() {
        guard restrictHitTestToText else { return }
        window?.invalidateCursorRects(for: self)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        invalidateTextCursorRects()
    }

    override func didChangeText() {
        super.didChangeText()
        invalidateTextCursorRects()
    }

    override func resetCursorRects() {
        guard restrictHitTestToText else {
            registeredCursorRects = [visibleRect]
            super.resetCursorRects()
            return
        }
        discardCursorRects()
        let visible = visibleRect
        var active: [CGRect] = []
        for rect in textHitRects() {
            let clipped = rect.intersection(visible)
            if !clipped.isNull, !clipped.isEmpty {
                addCursorRect(clipped, cursor: .iBeam)
                active.append(clipped)
            }
        }
        registeredCursorRects = active
    }

    override func cursorUpdate(with event: NSEvent) {
        guard restrictHitTestToText else {
            super.cursorUpdate(with: event)
            return
        }
        let local = convert(event.locationInWindow, from: nil)
        if isPointInTextHitZone(local) {
            NSCursor.iBeam.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview else { return super.hitTest(point) }
        let local = convert(point, from: superview)
        guard isPointInTextHitZone(local) else { return nil }
        return super.hitTest(point)
    }

    override func keyDown(with event: NSEvent) {
        if hasMarkedText() { super.keyDown(with: event); return }
        if event.keyCode == 53 { cancel(); return }
        if event.keyCode == 48 { indent(event.modifierFlags.contains(.shift)); return }
        if (event.keyCode == 36 || event.keyCode == 76) && !event.modifierFlags.contains(.shift) { commit(); return }
        super.keyDown(with: event)
    }

    override func doCommand(by selector: Selector) {
        if !hasMarkedText() {
            if selector == #selector(NSResponder.insertTab(_:)) {
                indent(false)
                return
            }
            if selector == #selector(NSResponder.insertBacktab(_:)) {
                indent(true)
                return
            }
        }
        super.doCommand(by: selector)
    }

    override func setNeedsDisplay(_ invalidRect: NSRect, avoidAdditionalLayout flag: Bool) {
        var expanded = invalidRect
        expanded.size.width += 3
        super.setNeedsDisplay(expanded, avoidAdditionalLayout: flag)
    }

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        var thick = rect
        thick.size.width = max(2.2, thick.size.width)
        if flag {
            guard color.alphaComponent > 0.001 else { return }
            NSGraphicsContext.saveGraphicsState()
            color.setFill()
            NSBezierPath(roundedRect: thick, xRadius: 1.1, yRadius: 1.1).fill()
            NSGraphicsContext.restoreGraphicsState()
        } else {
            super.drawInsertionPoint(in: thick, color: color, turnedOn: false)
        }
    }

    override func resignFirstResponder() -> Bool {
        let onBlur = blur
        let previousWindow = window
        let result = super.resignFirstResponder()
        if result {
            DispatchQueue.main.async { [weak self, weak previousWindow] in
                guard let self else { return }
                if let previousWindow {
                    guard self.window === previousWindow, previousWindow.firstResponder !== self else { return }
                }
                onBlur()
            }
        }
        return result
    }
}
