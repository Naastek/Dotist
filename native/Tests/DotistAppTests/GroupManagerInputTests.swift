import AppKit
import DotistCore
import XCTest
@testable import DotistApp

@MainActor
final class GroupManagerInputTests: XCTestCase {
    private func makeModel() throws -> AppModel {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("dotist-group-input-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        return try AppModel(store: store)
    }

    private func pump(_ milliseconds: UInt64 = 80) async throws {
        try await Task.sleep(for: .milliseconds(milliseconds))
    }

    func testNewGroupInputAcceptsEnglishAndChineseAndRespectsIMEComposition() async throws {
        _ = NSApplication.shared
        let model = try makeModel()
        let window = DotistPanel(
            contentRect: NSRect(x: 0, y: 0, width: 364, height: 520),
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        defer { window.close() }

        let manager = GroupManagerView(model: model, close: {}, tags: {})
        manager.frame = NSRect(x: 0, y: 0, width: 364, height: 520)
        window.contentView = manager
        manager.layoutSubtreeIfNeeded()
        try await pump()

        func findAddField(in view: NSView) -> ComposerTextField? {
            if let field = view as? ComposerTextField,
               field.accessibilityIdentifier() == "group-manager-add-input" {
                return field
            }
            for subview in view.subviews {
                if let match = findAddField(in: subview) { return match }
            }
            return nil
        }

        let field = try XCTUnwrap(findAddField(in: manager))
        XCTAssertTrue(window.makeFirstResponder(field))
        try await pump(40)

        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        XCTAssertTrue(editor.isEditable)
        XCTAssertTrue(editor.allowsUndo)

        // 1. 英文输入并回车创建分组
        editor.insertText("Design", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await pump(40)
        XCTAssertEqual(field.stringValue, "Design")

        func renderedGroupTitles(in view: NSView) -> [String] {
            var titles: [String] = []
            if let text = view as? OpticalTextView { titles.append(text.title) }
            for sub in view.subviews { titles.append(contentsOf: renderedGroupTitles(in: sub)) }
            return titles
        }

        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await pump(120)
        XCTAssertTrue(model.visibleGroups.contains(where: { $0.name == "Design" }))
        XCTAssertTrue(renderedGroupTitles(in: manager).contains("Design"), "New group must immediately render in GroupManagerView")
        XCTAssertEqual(field.stringValue, "")

        // 2. 中文 IME 拼写期间按回车不应提前提交，上屏后再回车创建分组
        editor.setMarkedText("xuexi", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await pump(60)
        XCTAssertFalse(model.visibleGroups.contains(where: { $0.name == "xuexi" }))

        editor.insertText("学习计划", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(editor.hasMarkedText())
        try await pump(40)
        XCTAssertEqual(field.stringValue, "学习计划")

        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await pump(120)
        XCTAssertTrue(model.visibleGroups.contains(where: { $0.name == "学习计划" }))
        XCTAssertTrue(renderedGroupTitles(in: manager).contains("学习计划"), "Chinese group must immediately render in GroupManagerView")
        XCTAssertEqual(field.stringValue, "")
    }
}
