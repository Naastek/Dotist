import AppKit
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
        for serif in ["newsreader", "source-serif-4", "system"] {
            DotistDesign.fontPreferences = .init(serifLatin: serif)
            let cases: [(title: String, placeholder: String, language: String, width: CGFloat)] = [
                ("All", "Jot something down", "en", 364),
                ("生活", "写下一件小事", "zh-CN", 364),
                ("Travail", "Notez quelque chose", "fr", 364),
                ("产品设计与研发协作项目进度和交付事项", "写下一件小事", "zh-CN", 320),
            ]
            for (title, placeholder, language, width) in cases {
                let content = ComposerBarTestView(title: title, placeholder: placeholder, language: language)
                for backing: CGFloat in [1, 2] {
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
                            XCTAssertEqual(groupLabel.title, title)
                            XCTAssertEqual(groupLabel.intrinsicContentSize, initialIntrinsic, "Optical placement must preserve group label geometry")
                            let input = fixture.host.convert(field.alignmentRect(forFrame: field.bounds), from: field)
                            XCTAssertGreaterThanOrEqual(input.width, 120, "Long group names must leave room for the task field")
                            let ranges = [CGFloat(13)..<(input.minX - 6), input.minX..<input.maxX, (width - 35)..<(width - 11)]
                            var centers: [CGFloat] = []
                            for range in ranges {
                                var first = image.pixelsHigh, last = -1
                                for y in 0..<image.pixelsHigh {
                                    for x in max(0, Int(ceil(range.lowerBound * scale)))..<min(image.pixelsWide, Int(floor(range.upperBound * scale))) {
                                        guard let c = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                                              c.alphaComponent > 0.1, max(c.redComponent, c.greenComponent, c.blueComponent) < 0.8 else { continue }
                                        first = min(first, y); last = max(last, y)
                                    }
                                }
                                XCTAssertGreaterThanOrEqual(last, first, "Each native component must contain ink")
                                let center = CGFloat(first + last + 1) / (2 * scale)
                                centers.append(center)
                                // The group name is aligned by shared text baseline with the input, so its
                                // ink center may differ from the input's by the two faces' glyph proportions.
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
        let scale = CGFloat(rep.pixelsWide) / 364
        func center(_ range: Range<CGFloat>) throws -> CGFloat {
            var ys: [CGFloat] = []
            for y in 0..<rep.pixelsHigh {
                for x in Int(range.lowerBound * scale)..<Int(range.upperBound * scale) {
                    guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    if max(color.redComponent, color.greenComponent, color.blueComponent) < 0.65 {
                        ys.append(CGFloat(y) / scale)
                    }
                }
            }
            XCTAssertFalse(ys.isEmpty, "A window-hosted native capture must contain glyph pixels")
            return (try XCTUnwrap(ys.min()) + XCTUnwrap(ys.max()) + 1 / scale) / 2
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
        var ys: [CGFloat] = []
        for y in 0..<focusedRep.pixelsHigh {
            for x in Int(70 * scale)..<Int(250 * scale) {
                guard let c = focusedRep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if max(c.redComponent, c.greenComponent, c.blueComponent) < 0.65 { ys.append(CGFloat(y) / scale) }
            }
        }
        print("wE1 focused input ink: top=\(ys.min() ?? -1), bottom=\(ys.max() ?? -1), unfocused center=\(input)")
        print("wE1 native caret: center=\(actual.midY), height=\(caret.height), nativeLineHeight=\(lineHeight)")
        editor.insertText("native undo", replacementRange: NSRange(location: 0, length: 0))
        editor.breakUndoCoalescing()
        XCTAssertTrue(editor.undoManager?.canUndo == true)
        editor.undoManager?.undo()
        XCTAssertEqual(editor.string, "", "Composer editing must retain native text undo")
    }

    func testUserFontSettingsGroupVersusPlaceholder() async throws {
        let saved = DotistDesign.fontPreferences
        defer { DotistDesign.fontPreferences = saved }
        DotistDesign.fontPreferences = .init(serifLatin: "source-serif-4", sansLatin: "atkinson-next", serifCjk: "noto-serif", sansCjk: "noto-sans")
        for (placeholder, language) in [("写下一件小事", "zh-CN"), ("Jot something down", "en")] {
            let content = ComposerBarTestView(title: "work", placeholder: placeholder, language: language)
            let fixture = NativeRenderingFixture(content, size: CGSize(width: 364, height: 52), appearance: .aqua, backgroundColor: .white)
            defer { fixture.close() }
            let field = content.field
            let input = fixture.host.convert(field.alignmentRect(forFrame: field.bounds), from: field)
            let image = try await fixture.capture(scale: 2)
            func ink(_ range: Range<CGFloat>) -> (CGFloat, CGFloat) {
                var first = image.pixelsHigh, last = -1
                let xs = Int(range.lowerBound * 2)..<min(image.pixelsWide, Int(range.upperBound * 2))
                for y in 0..<image.pixelsHigh {
                    for x in xs {
                        guard let c = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                              c.alphaComponent > 0.1,
                              max(c.redComponent, c.greenComponent, c.blueComponent) < 0.8 else { continue }
                        first = min(first, y); last = max(last, y)
                    }
                }
                return (CGFloat(first) / 2, CGFloat(last + 1) / 2)
            }
            let group = ink(13..<(input.minX - 6))
            let text = ink(input.minX..<(input.minX + 14))
            print("USERFONT \(language): group(work) top=\(group.0) bottom=\(group.1) | input first glyph top=\(text.0) bottom=\(text.1) | input minX=\(input.minX)")
        }
    }
}
