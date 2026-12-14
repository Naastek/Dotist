import AppKit
import DotistCore
import XCTest
@testable import DotistApp

@MainActor
final class ComposerAlignmentTests: XCTestCase {
    private final class ComposerBarTestView: FlippedView {
        let groupButton = DotistPlainButton()
        let groupLabel = ComposerGroupLabelView()
        let field = ComposerTextField()
        let calendarIcon = OpticalSymbolView(name: "calendar", size: ComposerMetrics.calendarSize, color: .black)

        init(title: String, placeholder: String, language: String) {
            super.init(frame: .zero)
            groupButton.title = ""
            groupLabel.title = title
            groupLabel.language = language
            groupLabel.tintColor = .black
            groupButton.addSubview(groupLabel)
            addSubview(groupButton)

            let font = DotistDesign.nativeFont(ComposerMetrics.fontSize, language: language)
            field.configure(font: font, reference: placeholder)
            field.textColor = .black
            field.placeholderAttributedString = NSAttributedString(
                string: placeholder,
                attributes: [.font: font, .foregroundColor: NSColor.black]
            )
            field.setAccessibilityLabel("New task")
            addSubview(field)

            addSubview(calendarIcon)
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            let w = bounds.width
            let h = bounds.height
            let innerMinX: CGFloat = 16
            let innerMaxX = max(innerMinX, w - 11)
            let innerW = innerMaxX - innerMinX
            let rowY = (h - ComposerMetrics.rowHeight) / 2

            let dateW = ComposerMetrics.rowHeight
            let rawGroupW = ceil(groupLabel.intrinsicContentSize.width)
            let groupW = min(rawGroupW, max(0, innerW - dateW - 70))

            groupButton.frame = CGRect(x: innerMinX - 3, y: rowY, width: groupW, height: ComposerMetrics.rowHeight)
            groupLabel.frame = groupButton.bounds

            let inputX = innerMinX + groupW + 8
            let inputW = max(0, innerW - groupW - dateW - 16)
            let inputAlignRect = CGRect(x: inputX, y: rowY, width: inputW, height: ComposerMetrics.rowHeight)
            field.frame = field.frame(forAlignmentRect: inputAlignRect)

            calendarIcon.frame = CGRect(x: innerMaxX - dateW, y: rowY, width: dateW, height: ComposerMetrics.rowHeight)
        }
    }

    override func setUp() async throws {
        _ = NSApplication.shared
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        DotistDesign.registerFonts(in: repo.appendingPathComponent(".cache/native-migration/fonts"))
    }

    func testSharedLineBoxAndCenteredDrawingRect() {
        XCTAssertEqual(ComposerMetrics.rowHeight, 24)
        XCTAssertEqual(ComposerMetrics.barHeight, 52)
        XCTAssertEqual(ComposerMetrics.fontSize, 13)
        XCTAssertEqual(ComposerMetrics.calendarSize, 13)
        let field = ComposerTextField()
        field.font = DotistDesign.nativeFont(13, language: "zh-CN")
        let rect = field.cell!.drawingRect(forBounds: NSRect(x: 0, y: 0, width: 180, height: 24))
        XCTAssertEqual(rect.midY, 12 + ComposerMetrics.textOpticalOffset(font: field.font), accuracy: 0.5)
        XCTAssertLessThanOrEqual(rect.height, 24)
    }

    func testNativeUndoRoutingPreservesEveryTextEditor() throws {
        func key(_ flags: NSEvent.ModifierFlags, characters: String = "z") throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: 6))
        }
        XCTAssertEqual(TaskPanelUndoShortcut.redo(for: try key(.command), responder: nil), false)
        XCTAssertEqual(TaskPanelUndoShortcut.redo(for: try key([.command, .shift], characters: "Z"), responder: nil), true)
        XCTAssertNil(TaskPanelUndoShortcut.redo(for: try key([.command, .option]), responder: nil))
        XCTAssertNil(TaskPanelUndoShortcut.redo(for: try key([]), responder: nil))
        XCTAssertNil(TaskPanelUndoShortcut.redo(for: try key(.command), responder: NSTextView()))
        XCTAssertNil(TaskPanelUndoShortcut.redo(for: try key([.command, .shift]), responder: ComposerTextField()))
    }

    func testWindowHostedComposerAcrossMenuFontsLanguagesFocusAndRasterScales() async throws {
        let saved = DotistDesign.fontPreferences
        defer { DotistDesign.fontPreferences = saved }
        let serifs = TestMatrix.exhaustive ? ["newsreader", "source-serif-4", "system"] : ["newsreader", "system"]
        let allCases: [(title: String, placeholder: String, language: String, width: CGFloat)] = TestMatrix.exhaustive
            ? [
                ("All", "Jot something down", "en", 364),
                ("生活", "写下一件小事", "zh-CN", 364),
                ("Travail", "Notez quelque chose", "fr", 364),
                ("产品设计与研发协作项目进度和交付事项", "写下一件小事", "zh-CN", 320),
            ]
            : [
                ("All", "Jot something down", "en", 364),
                ("产品设计与研发协作项目进度和交付事项", "写下一件小事", "zh-CN", 320),
            ]
        let backings: [CGFloat] = TestMatrix.exhaustive ? [1, 2] : [2]
        for serif in serifs {
            DotistDesign.fontPreferences = .init(serifLatin: serif)
            for (title, placeholder, language, width) in allCases {
                let content = ComposerBarTestView(title: title, placeholder: placeholder, language: language)
                for backing in backings {
                    let fixture = NativeRenderingFixture(
                        content,
                        size: CGSize(width: width, height: 52),
                        simulatedBackingScale: backing,
                        appearance: .aqua,
                        backgroundColor: .white
                    )
                    defer { fixture.close() }
                    let field = content.field
                    let groupLabel = content.groupLabel
                    let initialIntrinsic = groupLabel.intrinsicContentSize
                    for focused in [false, true] {
                        XCTAssertTrue(fixture.window.makeFirstResponder(focused ? field : nil))
                        if focused { try XCTUnwrap(field.currentEditor() as? NSTextView).insertionPointColor = .clear }
                        for scale: CGFloat in [1, 2] {
                            let image = try await fixture.capture(scale: scale)
                            let buf = try XCTUnwrap(FastPixelBuffer(image, colorSpace: .deviceRGB))
                            XCTAssertEqual(groupLabel.title, title)
                            XCTAssertEqual(groupLabel.intrinsicContentSize, initialIntrinsic, "Optical placement must preserve group label geometry")
                            let input = fixture.host.convert(field.alignmentRect(forFrame: field.bounds), from: field)
                            XCTAssertGreaterThanOrEqual(input.width, 120, "Long group names must leave room for the task field")
                            let ranges = [CGFloat(13)..<(input.minX - 6), input.minX..<input.maxX, (width - 35)..<(width - 11)]
                            var centers: [CGFloat] = []
                            for range in ranges {
                                var first = buf.height, last = -1
                                let xStart = max(0, Int(ceil(range.lowerBound * scale)))
                                let xEnd = min(buf.width, Int(floor(range.upperBound * scale)))
                                for y in 0..<buf.height {
                                    for x in xStart..<xEnd {
                                        let c = buf.rgba(x: x, y: y)
                                        guard c.a > 0.1, max(c.r, c.g, c.b) < 0.8 else { continue }
                                        first = min(first, y); last = max(last, y)
                                    }
                                }
                                XCTAssertGreaterThanOrEqual(last, first, "Each native component must contain ink")
                                let center = CGFloat(first + last + 1) / (2 * scale)
                                centers.append(center)
                                XCTAssertEqual(center, 26, accuracy: 1.5, "\(serif), \(title), focus=\(focused), capture=\(scale)x, backing=\(fixture.window.backingScaleFactor)x")
                            }
                            XCTAssertLessThanOrEqual(try XCTUnwrap(centers.max()) - XCTUnwrap(centers.min()), 3.0, "Whole composer must share its visual axis: \(centers), \(serif), \(title), \(scale)x")
                        }
                    }
                }
            }
        }
    }

    func testActualComposerRendersTextAndCalendarOnSameVisualCenter() async throws {
        _ = NSApplication.shared
        let content = ComposerBarTestView(title: "work", placeholder: "写下一件小事", language: "zh-CN")
        let fixture = NativeRenderingFixture(
            content,
            size: CGSize(width: 364, height: ComposerMetrics.barHeight),
            appearance: .aqua,
            backgroundColor: .white
        )
        defer { fixture.close() }
        let rep = try await fixture.capture(scale: fixture.window.backingScaleFactor)
        if let dir = TestArtifacts.optionalDirectory(subdir: "composer-alignment") {
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("dotist-wE1-composer.png"))
        }
        let repBuf = try XCTUnwrap(FastPixelBuffer(rep, colorSpace: .deviceRGB))
        let scale = CGFloat(repBuf.width) / 364
        func center(_ range: Range<CGFloat>) throws -> CGFloat {
            var first = repBuf.height, last = -1
            for y in 0..<repBuf.height {
                for x in Int(range.lowerBound * scale)..<Int(range.upperBound * scale) {
                    let color = repBuf.rgba(x: x, y: y)
                    if max(color.r, color.g, color.b) < 0.65 {
                        first = min(first, y); last = max(last, y)
                    }
                }
            }
            XCTAssertGreaterThanOrEqual(last, first, "A window-hosted native capture must contain glyph pixels")
            return CGFloat(first + last + 1) / (2 * scale)
        }
        let group = try center(13..<64), input = try center(70..<250), calendar = try center(329..<353)
        print("wE1 composer rendered centers: group=\(group), input=\(input), calendar=\(calendar), scale=\(scale)")
        XCTAssertEqual(group, input, accuracy: 1.5, "Group name shares the input baseline, not its ink center")
        XCTAssertEqual(input, calendar, accuracy: 1.0, "Baseline-aligned text may sit up to 1pt off the icon centre")

        let field = content.field
        XCTAssertTrue(fixture.window.makeFirstResponder(field))
        fixture.host.layoutSubtreeIfNeeded()
        let editor = try XCTUnwrap(field.currentEditor() as? ComposerFieldEditor)
        let screenCaret = editor.firstRect(forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil)
        let nativeCaret = editor.convert(fixture.window.convertFromScreen(screenCaret), from: nil)
        let caret = editor.centeredCaretRect(nativeCaret)
        let actual = fixture.host.convert(caret, from: editor)
        XCTAssertEqual(actual.midY, input, accuracy: 0.5)
        let lineHeight = NSLayoutManager().defaultLineHeight(for: try XCTUnwrap(editor.font))
        XCTAssertEqual(caret.height, lineHeight, accuracy: 0.5)
        XCTAssertTrue(editor.allowsUndo)
        editor.insertionPointColor = .clear
        let focusedRep = try await fixture.capture(scale: scale)
        let focusedBuf = try XCTUnwrap(FastPixelBuffer(focusedRep, colorSpace: .deviceRGB))
        var ys: [CGFloat] = []
        for y in 0..<focusedBuf.height {
            for x in Int(70 * scale)..<Int(250 * scale) {
                let c = focusedBuf.rgba(x: x, y: y)
                if max(c.r, c.g, c.b) < 0.65 { ys.append(CGFloat(y) / scale) }
            }
        }
        editor.insertText("native undo", replacementRange: NSRange(location: 0, length: 0))
        editor.breakUndoCoalescing()
        XCTAssertTrue(editor.undoManager?.canUndo == true)
        editor.undoManager?.undo()
        XCTAssertEqual(editor.string, "", "Composer editing must retain native text undo")
    }

    func testBindingRefreshPreservesMarkedTextSelectionAndNativeCommands() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-composer-ime-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        var patch = DotistSettingsPatch(); patch.language = "fr"
        _ = try store.updateSettings(patch)
        let model = try AppModel(store: store)
        let defaults = try makeTestDefaults(prefix: "composer-ime")
        let state = TaskPanelState(scope: "all", collapseStore: TaskGroupCollapseStore(defaults: defaults))
        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {},
            primary: false
        )
        let fixture = NativeRenderingFixture(panel, size: CGSize(width: 364, height: 480), appearance: .aqua, backgroundColor: .white)
        defer { fixture.close() }
        let field = panel.composerField
        XCTAssertTrue(fixture.window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? ComposerFieldEditor)
        await flushMainQueue()
        XCTAssertTrue(panel.composerFocused, "An empty composer needs its focus appearance before the first edit")
        editor.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(panel.composerComposing)
        let marked = editor.markedRange()
        let selection = editor.selectedRanges
        panel.composerText = "stale binding"
        panel.updateComposerBar()
        _ = try await fixture.capture(scale: 2)
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertEqual(editor.markedRange(), marked)
        XCTAssertEqual(editor.selectedRanges, selection)
        XCTAssertEqual(editor.string, "にほん")
        XCTAssertFalse(panel.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertFalse(panel.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertTab(_:))))
        XCTAssertTrue(model.tasks.isEmpty)
        editor.unmarkText()
        XCTAssertFalse(panel.composerComposing)
        editor.setSelectedRange(NSRange(location: 1, length: 1))
        let selected = editor.selectedRanges
        panel.composerText = editor.string
        panel.updateComposerBar()
        _ = try await fixture.capture(scale: 2)
        XCTAssertEqual(editor.selectedRanges, selected)
        XCTAssertFalse(panel.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertTab(_:))))
        XCTAssertTrue(panel.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        try await waitUntil { model.tasks.count == 1 }
        XCTAssertEqual(model.tasks.first?.title, "にほん")
        XCTAssertTrue(editor.allowsUndo)
        let undo = try XCTUnwrap(editor.undoManager)
        undo.removeAllActions()
        let before = editor.string
        editor.insertText("undo", replacementRange: NSRange(location: 0, length: 0))
        editor.breakUndoCoalescing()
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertEqual(editor.string, before)
        XCTAssertTrue(fixture.window.makeFirstResponder(nil))
        await flushMainQueue()
        XCTAssertFalse(panel.composerFocused)
    }

    func testQuickInputShowsOnlyCommittedDateAndKeepsNativeCommands() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-quick-ime-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        _ = try store.addGroup(name: "Work")
        var patch = DotistSettingsPatch(); patch.language = "zh-CN"
        _ = try store.updateSettings(patch)
        let model = try AppModel(store: store)
        var closes = 0
        let quickAdd = QuickAddView(model: model, close: { closes += 1 })
        let fixture = NativeRenderingFixture(quickAdd, size: CGSize(width: 520, height: 108), appearance: .aqua, backgroundColor: .white)
        defer { fixture.close() }
        let field = try XCTUnwrap(fixture.descendants(ComposerTextField.self).first)
        let dueButton = try XCTUnwrap(fixture.descendants(DotistPlainButton.self).first { $0.accessibilityIdentifier() == "quick-add-due" })
        XCTAssertTrue(fixture.window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? ComposerFieldEditor)
        let noReplacement = NSRange(location: NSNotFound, length: 0)
        editor.setMarkedText("明天核对样稿", selectedRange: NSRange(location: 6, length: 0), replacementRange: noReplacement)
        XCTAssertFalse(dueButton.isEnabled, "Due button must disable while IME composition is active")
        XCTAssertNil(TaskEntryDate().resolve(editor.string, composing: true).day)

        model.objectWillChange.send()
        _ = try await fixture.capture(scale: 2)
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertEqual(editor.string, "明天核对样稿")
        let returnKey = #selector(NSResponder.insertNewline(_:))
        let tabKey = #selector(NSResponder.insertTab(_:))
        let escapeKey = #selector(NSResponder.cancelOperation(_:))
        for command in [returnKey, tabKey, escapeKey] {
            XCTAssertFalse(quickAdd.control(field, textView: editor, doCommandBy: command))
        }
        XCTAssertEqual(closes, 0)
        XCTAssertTrue(model.tasks.isEmpty)

        editor.insertText("明天核对样稿 #客户", replacementRange: noReplacement)
        XCTAssertFalse(editor.hasMarkedText())
        XCTAssertTrue(dueButton.isEnabled)
        XCTAssertEqual(field.stringValue, "明天核对样稿 #客户")
        XCTAssertNotNil(TaskEntryDate().resolve(field.stringValue, composing: false).day)
        XCTAssertTrue(quickAdd.control(field, textView: editor, doCommandBy: tabKey))
        XCTAssertTrue(quickAdd.control(field, textView: editor, doCommandBy: returnKey))
        try await waitUntil { closes == 1 && model.tasks.count == 1 }
        XCTAssertNotNil(model.tasks.first?.dueDate)
    }
}
