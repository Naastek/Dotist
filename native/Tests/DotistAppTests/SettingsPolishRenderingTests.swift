import AppKit
import DotistCore
import XCTest
@testable import DotistApp

/// Existing native settings/optical tests also route their artifacts here.
func settingsTestArtifact(_ name: String) -> URL {
    if let dir = TestArtifacts.optionalDirectory(env: "DOTIST_SETTINGS_ARTIFACTS", subdir: "settings-polish") {
        return dir.appendingPathComponent(name)
    }
    return FileManager.default.temporaryDirectory.appendingPathComponent(name)
}

@MainActor
final class SettingsPolishRenderingTests: XCTestCase {
    private final class WhiteCanvas: FlippedView {
        override var isOpaque: Bool { true }
        override func draw(_ dirtyRect: NSRect) { NSColor.white.setFill(); bounds.fill() }
    }

    override func setUp() async throws {
        _ = NSApplication.shared
        TestFonts.ensureRegistered()
    }

    private func descendants(_ view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }

    func testFullAppearanceAndProductionPreviewFrames() async throws {
        _ = NSApplication.shared
        let output = TestArtifacts.optionalDirectory(env: "DOTIST_SETTINGS_ARTIFACTS", subdir: "settings-polish")
        let fixtures = FileManager.default.temporaryDirectory.appendingPathComponent("settings-detail-fixture-" + UUID().uuidString)
        let store = try TaskStore(databasePath: fixtures.appendingPathComponent("tasks.sqlite").path)
        defer { try? FileManager.default.removeItem(at: fixtures) }
        _ = try store.addGroup(name: "Projektvorbereitung")

        let languages = TestMatrix.exhaustive ? ["zh-CN", "en", "fr"] : ["zh-CN", "en"]
        for language in languages {
            for theme in ["light", "dark"] {
                var patch = DotistSettingsPatch(); patch.language = language; patch.theme = theme
                _ = try store.updateSettings(patch)
                let model = try AppModel(store: store)
                let view = SettingsWindowView(
                    model: model,
                    updater: NativeUpdater(model: model),
                    beginShortcutCapture: {},
                    endShortcutCapture: { _, _ in },
                    resetWindowSize: {}
                )
                view.frame = CGRect(x: 0, y: 0, width: 800, height: 1200)
                let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: theme == "dark" ? .darkAqua : .aqua)
                view.appearance = window.appearance
                window.contentView = view
                view.layoutSubtreeIfNeeded()
                await flushMainQueue()
                view.layoutSubtreeIfNeeded()

                // Retired Group Tabs and Glass Material sections stay absent; Fonts section presents 2 native popups (Latin + CJK).
                let labels = descendants(view).compactMap { ($0 as? NSTextField)?.stringValue }
                XCTAssertEqual(descendants(view).compactMap { $0 as? NSPopUpButton }.count, 2)
                if language == "en" || language == "fr" {
                    let cjkRegex = try NSRegularExpression(pattern: "[\\u4e00-\\u9fff]")
                    for text in labels where text != "Projektvorbereitung" {
                        let range = NSRange(text.startIndex..<text.endIndex, in: text)
                        XCTAssertNil(cjkRegex.firstMatch(in: text, range: range), "Untranslated Chinese leaked into \(language) Appearance: \(text)")
                    }
                }
                if let output {
                    let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent("full-appearance-\(language)-\(theme).png"))
                }
                window.close()
            }
        }
    }
}

@MainActor
final class SettingsReviewRegressionTests: XCTestCase {
    private func descendants(_ view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }

    private func capture(_ host: NSView, _ name: String) throws -> NSBitmapImageRep {
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        if let dir = TestArtifacts.optionalDirectory(env: "DOTIST_SETTINGS_ARTIFACTS", subdir: "settings-polish") {
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent(name + ".png"))
        }
        return bitmap
    }

    override func setUp() async throws {
        _ = NSApplication.shared
        TestFonts.ensureRegistered()
    }

    func testLongDatabasePathAndFinderButtonStayInsideMinimumForm() async throws {
        let baseDir = FileManager.default.temporaryDirectory.appendingPathComponent("F1-form-" + UUID().uuidString)
        let deepDir = baseDir.appendingPathComponent("Application Support/Dotist/backups/2026-11-04/project-workspace")
        let store = try TaskStore(databasePath: deepDir.appendingPathComponent("tasks.sqlite").path)
        defer { try? FileManager.default.removeItem(at: baseDir) }

        let languages = TestMatrix.exhaustive ? ["en", "fr", "zh-CN"] : ["fr", "zh-CN"]
        for language in languages {
            var patch = DotistSettingsPatch(); patch.language = language; patch.theme = "light"
            _ = try store.updateSettings(patch)
            let model = try AppModel(store: store)
            for windowWidth in [800.0, 880.0] {
                let view = SettingsWindowView(
                    model: model,
                    updater: NativeUpdater(model: model),
                    beginShortcutCapture: {},
                    endShortcutCapture: { _, _ in },
                    resetWindowSize: {},
                    initialModule: .data
                )
                view.frame = CGRect(x: 0, y: 0, width: windowWidth, height: 540)
                let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: .aqua)
                view.appearance = window.appearance
                window.contentView = view
                defer { window.close() }
                await flushMainQueue()
                view.layoutSubtreeIfNeeded()

                let group = try XCTUnwrap(descendants(view).compactMap { $0 as? SettingsGroupView }.first)
                let pathLabel = try XCTUnwrap(descendants(group).compactMap { $0 as? NSTextField }.first {
                    $0.stringValue == model.databasePath
                })
                let finderButton = try XCTUnwrap(descendants(group).compactMap { $0 as? NSButton }.first {
                    $0.title == model.text("在 Finder 中显示")
                })
                for (name, probe) in [("path", pathLabel as NSView), ("finder", finderButton as NSView)] {
                    let frame = group.convert(probe.bounds, from: probe)
                    XCTAssertGreaterThanOrEqual(frame.minX, 13.5, "\(language) \(name)")
                    XCTAssertLessThanOrEqual(frame.maxX, group.bounds.width - 13.5, "\(language) \(name)")
                    if name == "path" && windowWidth == 800 {
                        XCTAssertGreaterThan(frame.height, 20, "The long path must receive a wrapping width")
                    }
                }
                if TestArtifacts.optionalDirectory(env: "DOTIST_SETTINGS_ARTIFACTS", subdir: "settings-polish") != nil {
                    _ = try capture(view, "F1-form-\(language)-\(Int(windowWidth))")
                }
            }
        }
    }
}
