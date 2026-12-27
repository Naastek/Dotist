import AppKit
import DotistCore
import XCTest
@testable import DotistApp

@MainActor
final class SettingsLayoutTests: XCTestCase {
    func testSettingsRenderAtMinimumSizeInFourLanguagesAndBothAppearances() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-wIC-settings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        _ = try store.addGroup(name: "工作 Projects")
        for language in ["zh-CN", "en", "fr", "de", "zh-TW"] {
            for theme in ["light", "dark"] {
                var patch = DotistSettingsPatch(); patch.language = language; patch.theme = theme
                _ = try store.updateSettings(patch)
                let model = try AppModel(store: store)
                let host = SettingsWindowView(
                    model: model,
                    updater: NativeUpdater(model: model),
                    beginShortcutCapture: {},
                    endShortcutCapture: { _, _ in },
                    resetWindowSize: {}
                )
                host.frame = NSRect(x: 0, y: 0, width: 800, height: 540)
                let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(80))
                host.layoutSubtreeIfNeeded()
                XCTAssertLessThanOrEqual(host.bounds.width, 800.5, "\(language) \(theme)")
                XCTAssertLessThanOrEqual(host.bounds.height, 540.5, "\(language) \(theme)")
                func descendants(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants($0) } }
                let segmentedControls = descendants(host).compactMap { $0 as? NSSegmentedControl }
                XCTAssertFalse(segmentedControls.isEmpty, "Appearance page must render segmented controls: \(language) \(theme)")
                for control in segmentedControls {
                    let frame = host.convert(control.bounds, from: control)
                    XCTAssertLessThanOrEqual(frame.maxX, host.bounds.maxX - 26, "Segmented control overflow: \(language) \(theme)")
                    XCTAssertGreaterThanOrEqual(frame.minX, 240)
                    XCTAssertLessThanOrEqual(frame.width, 244.5)
                }
                let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                XCTAssertGreaterThan(png.count, 1000)
                if let dir = TestArtifacts.optionalDirectory(env: "DOTIST_SETTINGS_ARTIFACTS", subdir: "settings-layout") {
                    try png.write(to: dir.appendingPathComponent("dotist-wIC-settings-\(language)-\(theme).png"))
                }
                window.close()
            }
        }
    }

    func testShortcutSettingsPageShowsScopesAndRecorders() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-shortcuts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        for theme in ["light", "dark"] {
            var patch = DotistSettingsPatch(); patch.language = "zh-CN"; patch.theme = theme
            _ = try store.updateSettings(patch)
            let model = try AppModel(store: store)
            let host = SettingsWindowView(
                model: model,
                updater: NativeUpdater(model: model),
                beginShortcutCapture: {},
                endShortcutCapture: { _, _ in },
                resetWindowSize: {},
                initialModule: .shortcuts
            )
            host.frame = NSRect(x: 0, y: 0, width: 800, height: 640)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(120))
            host.layoutSubtreeIfNeeded()
            func descendants(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants($0) } }
            let recorders = descendants(host).compactMap { $0 as? ShortcutButton }
            XCTAssertEqual(recorders.count, 4, "Shortcut settings must show the 4 configurable app shortcut recorders (⌘, is fixed)")
            let scopes = descendants(host).filter { $0.accessibilityIdentifier().hasPrefix("shortcut-scope:") }
            XCTAssertEqual(scopes.count, 4, "Shortcut settings must show scope selectors for all 4 configurable shortcuts")
            let keycapRows = descendants(host).compactMap { $0 as? SettingsKeycapGroupView }
            XCTAssertGreaterThanOrEqual(keycapRows.count, 10, "Fixed panel shortcuts must render as tactile keycap groups")
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(png.count, 1000)
            if let dir = TestArtifacts.optionalDirectory(env: "DOTIST_SETTINGS_ARTIFACTS", subdir: "settings-layout") {
                try png.write(to: dir.appendingPathComponent("dotist-shortcuts-\(theme).png"))
            }
            window.close()
        }
    }

    func testSidebarNavLabelsFitWithSVGIconInAllFiveLanguages() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-nav-fit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        let availableTextWidth: CGFloat = 214 - 14 - 12 - 16 - 8 - 10 - 14
        for language in ["zh-CN", "zh-TW", "en", "fr", "de"] {
            var patch = DotistSettingsPatch(); patch.language = language
            _ = try store.updateSettings(patch)
            let model = try AppModel(store: store)
            let font = DotistDesign.nativeFont(13, weight: .semibold, language: language)
            for module in SettingsModule.allCases {
                let title = model.text(module.title)
                let width = (title as NSString).size(withAttributes: [.font: font]).width
                XCTAssertLessThanOrEqual(width, availableTextWidth, "Sidebar label overflows with SVG icon: \(language) \(module.rawValue) '\(title)' (\(width) > \(availableTextWidth))")
                let row = SettingsNavRowView(iconName: module.iconResourceName, title: title, language: language, selected: true)
                row.frame = NSRect(x: 0, y: 0, width: 214, height: 34)
                row.layoutSubtreeIfNeeded()
                XCTAssertLessThanOrEqual(row.bounds.width, 214.5, "\(language) \(module.rawValue)")
                XCTAssertLessThanOrEqual(row.bounds.height, 34.5, "\(language) \(module.rawValue)")
            }
        }
    }

    func testGroupedRowKeepsColorPaletteAndSwitchInsideMinimumContentWidth() {
        _ = NSApplication.shared
        let paletteStub = NSView(frame: CGRect(x: 0, y: 0, width: 231, height: 24))
        let toggle = NSSwitch(frame: CGRect(x: 0, y: 0, width: 32, height: 20))
        toggle.controlSize = .small
        toggle.state = .on
        let row1 = SettingsFormRowView(title: "All (default color)", language: "en", showDivider: true, controls: [paletteStub])
        let row2 = SettingsFormRowView(title: "Switch", language: "en", showDivider: false, controls: [toggle])
        let content = SettingsGroupView(title: "Color theme", language: "en", rows: [row1, row2])
        let height = content.layoutToWidth(533)
        XCTAssertLessThanOrEqual(content.frame.width, 533.5)
        XCTAssertGreaterThanOrEqual(height, 88)
        XCTAssertLessThanOrEqual(paletteStub.frame.maxX, 533 - 14 + 0.5)
        XCTAssertLessThanOrEqual(toggle.frame.maxX, 533 - 14 + 0.5)
    }
}
