import AppKit
import DotistCore
import XCTest
@testable import DotistApp

@MainActor
final class GroupNamePreservationTests: XCTestCase {
    /// Inspect the controller's actual rendered layout without making its child
    /// window visible. This covers both displayed content and measured widths;
    /// snapshot APIs that accept names directly cannot catch controller translation.
    func testSidebarUsesStoredNamesForLabelsAndWidthsWhenLanguageChanges() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-group-names-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        let names = ["全部", "工作", "无分组", "今天", "All", "Projects 工作", "日本語", "  My  spacing  "]
        let existing = try store.listGroups()
        let groups = try names.map { name in
            try existing.first { $0.name == name } ?? store.addGroup(name: name)
        }.filter { $0.id != DotistGroup.inboxID }
        let before = try store.listGroups()
        let model = try AppModel(store: store)
        let panel = DotistPanel(contentRect: CGRect(x: 500, y: 100, width: 364, height: 620),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        let environment = PanelMotionTestEnvironment()
        let motion = PanelMotion(model: model, panel: panel, size: panel.frame.size, title: { "" }, environment: environment.environment)
        let defaults = try makeTestDefaults(prefix: "group-names")
        let state = TaskPanelState(collapseStore: TaskGroupCollapseStore(defaults: defaults))
        let controller = SideTabsController(parent: panel, model: model, state: state, motion: motion)
        defer { controller.stop(); motion.stop(); panel.close() }
        for language in ["en", "fr", "de", "ja", "zh-TW", "zh-CN", "en"] {
            var patch = DotistSettingsPatch(); patch.language = language
            let saved = await withCheckedContinuation { continuation in
                model.updateSettings(patch) { continuation.resume(returning: $0) }
            }
            XCTAssertTrue(saved)
            controller.synchronize(mouse: CGPoint(x: -10_000, y: -10_000))
            let rows = controller.renderedRows
            XCTAssertEqual(rows.count, model.visibleGroups.count + 1)
            for group in groups {
                let row = try XCTUnwrap(rows.first { $0.id == group.id })
                XCTAssertEqual(row.name, group.name)
                let font = DotistDesign.nativeFont(13, weight: .semibold, serif: true, language: model.language)
                let regular = DotistDesign.nativeFont(13, serif: true, language: model.language)
                let expectedWidth = max(48, ceil(max((group.name as NSString).size(withAttributes: [.font: font]).width, (group.name as NSString).size(withAttributes: [.font: regular]).width)) + 28)
                XCTAssertEqual(row.fullWidth, expectedWidth, accuracy: 0.01)
                XCTAssertEqual(model.groupDisplayName(group.id), group.name)
                XCTAssertEqual(model.composerGroupDisplayName(group.id), group.name)
            }
            let all = try XCTUnwrap(rows.first)
            XCTAssertEqual(all.name, model.text("全部"))
            XCTAssertEqual(model.groupDisplayName(nil), model.text("无分组"))
            XCTAssertFalse(panel.isVisible)
            XCTAssertTrue(panel.childWindows?.allSatisfy { !$0.isVisible } ?? false)
            XCTAssertEqual(try store.listGroups(), before)
        }
    }

    private func viewDescendants(_ view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + viewDescendants($0) }
    }

    func testSettingsSearchResultKeepsAGroupNamedLikeASystemLabel() async throws {
        _ = NSApplication.shared
        let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let saved = NSApp.accessibilityAttributeValue(enhanced)
        NSApp.accessibilitySetValue(true, forAttribute: enhanced)
        defer { NSApp.accessibilitySetValue(saved, forAttribute: enhanced) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-settings-group-name-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        let group = try store.addGroup(name: "全部")
        var patch = DotistSettingsPatch(); patch.language = "en"
        _ = try store.updateSettings(patch)
        let model = try AppModel(store: store)
        let settingsView = SettingsWindowView(
            model: model,
            updater: NativeUpdater(model: model),
            beginShortcutCapture: {},
            endShortcutCapture: { _, _ in },
            resetWindowSize: {}
        )
        let fixture = NativeRenderingFixture(settingsView, size: CGSize(width: 800, height: 540), appearance: .aqua)
        defer { fixture.close() }
        _ = try await fixture.capture(scale: 1)
        let search = try XCTUnwrap(fixture.descendants(NSTextField.self).first { $0.accessibilityIdentifier() == "settings-search" })
        search.stringValue = "全部"
        search.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: search))
        for _ in 0..<3 { _ = try await fixture.capture(scale: 1) }
        let result = try XCTUnwrap(viewDescendants(fixture.host).first {
            $0.accessibilityIdentifier() == "settings-result-appearance.color-" + group.id
        })
        let labels = ([result] + viewDescendants(result)).flatMap { node -> [String] in
            var values: [String] = []
            if let axLabel = node.accessibilityLabel(), !axLabel.isEmpty { values.append(axLabel) }
            if let axValue = node.accessibilityValue() as? String, !axValue.isEmpty { values.append(axValue) }
            if let field = node as? NSTextField, !field.stringValue.isEmpty { values.append(field.stringValue) }
            return values
        }
        XCTAssertTrue(labels.contains { $0.contains("全部") }, "Stored group names must survive Settings search: \(labels)")
        XCTAssertFalse(labels.contains { $0.contains("All") }, "Only the separate synthetic system label is translated")
        XCTAssertFalse(fixture.window.isVisible)
        XCTAssertEqual(try store.listGroups().first { $0.id == group.id }?.name, "全部")
    }
}
