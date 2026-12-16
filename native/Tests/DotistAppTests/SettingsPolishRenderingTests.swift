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

        let languages = TestMatrix.exhaustive ? ["zh-CN", "fr", "de"] : ["zh-CN", "de"]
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
                view.frame = CGRect(x: 0, y: 0, width: 800, height: 1900)
                let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: theme == "dark" ? .darkAqua : .aqua)
                view.appearance = window.appearance
                window.contentView = view
                view.layoutSubtreeIfNeeded()
                await flushMainQueue()
                view.layoutSubtreeIfNeeded()

                let fonts = descendants(view).compactMap { $0 as? NSPopUpButton }
                XCTAssertEqual(fonts.count, DotistFontRole.visibleCases.count)
                let columns = fonts.map { view.convert($0.bounds, from: $0) }
                for rect in columns {
                    XCTAssertEqual(rect.width, SettingsFontPopupButton.columnWidth, accuracy: 0.5)
                    XCTAssertEqual(rect.minX, columns.first!.minX, accuracy: 0.5)
                }
                for popup in fonts {
                    let widest = popup.itemTitles.map { ($0 as NSString).size(withAttributes: [.font: popup.font!]).width }.max() ?? 0
                    XCTAssertLessThan(widest + 32, popup.bounds.width, "Font names must fit")
                }
                if let output {
                    let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent("full-appearance-\(language)-\(theme).png"))
                }
                window.close()
            }
        }

        var now = 10.0
        let playback = SettingsPreviewPlayback(time: { now })
        playback.play(reduceMotion: false)
        for (label, elapsed) in [("start", 0.0), ("middle-1", 0.045), ("middle-2", 0.1), ("final", 0.46)] {
            now = 10 + elapsed; playback.sample()
            let canvas = WhiteCanvas(frame: CGRect(x: 0, y: 0, width: 108 + 24, height: 164 + 24))
            canvas.appearance = NSAppearance(named: .aqua)
            let sampleView = SettingsSideTabSampleView(frame: CGRect(x: 12, y: 12, width: 108, height: 164))
            sampleView.appearance = NSAppearance(named: .aqua)
            sampleView.frame = CGRect(x: 12, y: 12, width: 108, height: 164)
            sampleView.update(values: playback.values, language: "zh-CN")
            canvas.addSubview(sampleView)

            let bitmap = try XCTUnwrap(renderAppKitView(canvas, size: canvas.bounds.size, scale: 2, appearance: .aqua))
            if let output {
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent("preview-" + label + ".png"))
            }
            let geometry = SideTabGeometry.snapshot(
                panel: CGRect(x: 38, y: 0, width: 70, height: 164),
                fullWidths: [88, 88, 88],
                progress: 0,
                inward: false,
                selectedIndex: 0,
                entrance: playback.values,
                bridgesOpticalClearance: false
            )
            let scale = CGFloat(bitmap.pixelsWide) / canvas.bounds.width
            // Verify unified floating rail capsule silhouette and 8pt breathing gap to preview panel.
            if (playback.values.max() ?? 0) > 0.25 {
                let railRect = geometry.window
                XCTAssertEqual(38 - railRect.maxX, SideTabGeometry.panelGap, accuracy: 6.5)
                XCTAssertEqual(railRect.width, SideTabGeometry.collapsedWidth, accuracy: 0.001)
                let y = Int((12 + 164 - railRect.midY) * scale)
                let painted = (0..<Int(46 * scale)).filter { x in
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                    return min(color.redComponent, color.greenComponent, color.blueComponent) < 1 - 1.0 / 255
                }
                let first = try XCTUnwrap(painted.first)
                let last = try XCTUnwrap(painted.last)
                XCTAssertEqual(CGFloat(last - first + 1) / scale, railRect.width, accuracy: 2.0,
                               "Native preview silhouette must match the unified floating rail width")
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

        let languages = TestMatrix.exhaustive ? ["en", "fr", "de", "zh-CN"] : ["de", "zh-CN"]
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

    func testPreviewSearchChangesBodyForNormalAndReducedMotionWithoutPlaying() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("F2-fixture-" + UUID().uuidString)
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        defer { try? FileManager.default.removeItem(at: directory) }
        var patch = DotistSettingsPatch(); patch.language = "zh-CN"; patch.theme = "light"
        _ = try store.updateSettings(patch)
        let model = try AppModel(store: store)

        for reduceMotion in [false, true] {
            let clock = LayoutMotionTestClock(reduceMotion: reduceMotion)
            defer { clock.restore() }

            let view = SettingsWindowView(
                model: model,
                updater: NativeUpdater(model: model),
                beginShortcutCapture: {},
                endShortcutCapture: { _, _ in },
                resetWindowSize: {}
            )
            view.frame = CGRect(x: 0, y: 0, width: 800, height: 660)
            let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .aqua)
            view.appearance = window.appearance
            window.contentView = view
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(60))
            view.layoutSubtreeIfNeeded()

            let field = try XCTUnwrap(descendants(view).compactMap { $0 as? NSTextField }.first {
                $0.accessibilityIdentifier() == "settings-search"
            })
            field.stringValue = "便签入场预览"
            field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
            try await Task.sleep(for: .milliseconds(80))
            view.layoutSubtreeIfNeeded()

            let result = try XCTUnwrap(descendants(view).compactMap { $0 as? NSButton }.first {
                $0.accessibilityIdentifier() == "settings-result-appearance.便签入场预览"
            })
            XCTAssertTrue(result.accessibilityPerformPress())
            try await Task.sleep(for: .milliseconds(320))
            view.layoutSubtreeIfNeeded()

            let play = try XCTUnwrap(descendants(view).compactMap { $0 as? NSButton }.first {
                $0.accessibilityIdentifier() == "settings-preview-play"
            })
            let playRect = view.convert(play.bounds, from: play)
            let titleRect = CGRect(
                x: playRect.minX,
                y: max(0, playRect.minY - 90),
                width: view.bounds.maxX - 40 - playRect.minX,
                height: 80
            )
            XCTAssertEqual(play.accessibilityValue() as? String, "预览就绪", "Search must not start playback")
            let active = try capture(view, "F2-search-active-reduced-\(reduceMotion)")
            try await Task.sleep(for: .milliseconds(1400))
            let idle = try capture(view, "F2-search-idle-reduced-\(reduceMotion)")
            XCTAssertEqual(play.accessibilityValue() as? String, "预览就绪")

            let activeBuf = try XCTUnwrap(FastPixelBuffer(active, colorSpace: .deviceRGB))
            let idleBuf = try XCTUnwrap(FastPixelBuffer(idle, colorSpace: .deviceRGB))
            let scale = CGFloat(activeBuf.width) / view.bounds.width
            var changed = 0
            for y in max(0, Int(titleRect.minY * scale))..<min(activeBuf.height, Int(titleRect.maxY * scale)) {
                for x in max(0, Int(titleRect.minX * scale))..<min(activeBuf.width, Int(titleRect.maxX * scale)) {
                    let a = activeBuf.rgba(x: x, y: y)
                    let b = idleBuf.rgba(x: x, y: y)
                    if abs(a.r - b.r) + abs(a.g - b.g) + abs(a.b - b.b) > 0.05 { changed += 1 }
                }
            }
            XCTAssertGreaterThan(changed, 30, "The located preview title must visibly emphasize and then clear")
            XCTAssertFalse(window.isVisible)
        }
    }
}
