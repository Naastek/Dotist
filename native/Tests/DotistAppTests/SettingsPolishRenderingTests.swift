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
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        DotistDesign.registerFonts(in: repo.appendingPathComponent(".cache/native-migration/fonts"))
    }

    private func descendants(_ view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }

    func testNativeSettingsWindowMatrix() async throws {
        _ = NSApplication.shared
        let output = TestArtifacts.optionalDirectory(env: "DOTIST_SETTINGS_ARTIFACTS", subdir: "settings-polish")
        let fixtures = FileManager.default.temporaryDirectory.appendingPathComponent("settings-matrix-fixtures-" + UUID().uuidString)
        let store = try TaskStore(databasePath: fixtures.appendingPathComponent("tasks.sqlite").path)
        defer { try? FileManager.default.removeItem(at: fixtures) }
        _ = try store.addGroup(name: "Préparation 工作")
        var records = ["language,theme,module,width,height,controls"]
        for language in ["zh-CN", "zh-TW", "en", "fr", "de"] {
            for theme in ["light", "dark"] {
                var patch = DotistSettingsPatch(); patch.language = language; patch.theme = theme
                _ = try store.updateSettings(patch)
                let model = try AppModel(store: store)
                for module in [SettingsModule.appearance, .general, .shortcuts, .toolbar] {
                    for size in [CGSize(width: 880, height: 660), CGSize(width: 800, height: 660), CGSize(width: 880, height: 540), CGSize(width: 800, height: 540)] {
                        let view = SettingsWindowView(
                            model: model,
                            updater: NativeUpdater(model: model),
                            beginShortcutCapture: {},
                            endShortcutCapture: { _, _ in },
                            resetWindowSize: {},
                            initialModule: module
                        )
                        view.frame = CGRect(origin: .zero, size: size)
                        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                        window.isReleasedWhenClosed = false
                        window.appearance = NSAppearance(named: theme == "dark" ? .darkAqua : .aqua)
                        view.appearance = window.appearance
                        window.contentView = view
                        view.layoutSubtreeIfNeeded()
                        try await Task.sleep(for: .milliseconds(25))
                        view.layoutSubtreeIfNeeded()

                        let controls = descendants(view).filter { $0 is NSSegmentedControl || $0 is NSPopUpButton }
                        for control in controls {
                            let rect = view.convert(control.bounds, from: control)
                            XCTAssertGreaterThanOrEqual(rect.minX, 240, "\(language) \(module)")
                            XCTAssertLessThanOrEqual(rect.maxX, size.width - 25, "\(language) \(module)")
                        }
                        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                        view.cacheDisplay(in: view.bounds, to: bitmap)
                        if let output {
                            let name = "\(language)-\(theme)-\(module.rawValue)-\(Int(size.width))x\(Int(size.height))"
                            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: output.appendingPathComponent(name + ".png"))
                        }
                        records.append("\(language),\(theme),\(module.rawValue),\(size.width),\(size.height),\(controls.count)")
                        window.close()
                    }
                }
            }
        }
        if let output {
            try records.joined(separator: "\n").write(to: output.appendingPathComponent("matrix.csv"), atomically: true, encoding: .utf8)
        }
    }

    func testFullAppearanceAndProductionPreviewFrames() async throws {
        _ = NSApplication.shared
        let output = TestArtifacts.optionalDirectory(env: "DOTIST_SETTINGS_ARTIFACTS", subdir: "settings-polish")
        let fixtures = FileManager.default.temporaryDirectory.appendingPathComponent("settings-detail-fixture-" + UUID().uuidString)
        let store = try TaskStore(databasePath: fixtures.appendingPathComponent("tasks.sqlite").path)
        defer { try? FileManager.default.removeItem(at: fixtures) }
        _ = try store.addGroup(name: "Projektvorbereitung")

        for language in ["zh-CN", "fr", "de"] {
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
                try await Task.sleep(for: .milliseconds(30))
                view.layoutSubtreeIfNeeded()

                let fonts = descendants(view).compactMap { $0 as? NSPopUpButton }
                XCTAssertEqual(fonts.count, DotistFontRole.allCases.count)
                let columns = fonts.map { view.convert($0.bounds, from: $0) }
                for rect in columns {
                    XCTAssertEqual(rect.width, SettingsFontPopupButton.columnWidth, accuracy: 0.5)
                    XCTAssertEqual(rect.minX, columns.first!.minX, accuracy: 0.5)
                }
                for popup in fonts {
                    let widest = popup.itemTitles.map { ($0 as NSString).size(withAttributes: [.font: popup.font!]).width }.max() ?? 0
                    XCTAssertLessThan(widest + 32, popup.bounds.width, "Font names must fit")
                }
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                if let output {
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
            let production = try XCTUnwrap(SideTabsSnapshot.render(
                names: ["", "", ""],
                language: "zh-CN",
                scheme: .light,
                inward: false,
                expanded: false,
                showLabels: false,
                entrance: playback.values,
                color: { _ in .none }
            ))
            let geometry = SideTabGeometry.snapshot(
                panel: CGRect(x: 24, y: 0, width: 84, height: 164),
                fullWidths: [84, 84, 84],
                progress: 0,
                inward: false,
                selectedIndex: 0,
                entrance: playback.values,
                bridgesOpticalClearance: false
            )
            let scale = CGFloat(bitmap.pixelsWide) / canvas.bounds.width
            // Very early, nearly transparent antialiased pixels are covered by
            // the track regression; measure silhouettes once clearly visible.
            for index in playback.values.indices where playback.values[index] > 0.25 {
                let rect = geometry.tabs[index]
                let y = Int((12 + 164 - rect.midY) * scale)
                let painted = (0..<Int(36 * scale)).filter { x in
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                    return min(color.redComponent, color.greenComponent, color.blueComponent) < 1 - 1.0 / 255
                }
                let first = try XCTUnwrap(painted.first)
                let last = try XCTUnwrap(painted.last)
                let hiddenOverlap = SideTabGeometry.connectionOverlap - FloatingSurface.expandedOpticalClearance
                let visibleWidth = production.tabs[index].width - hiddenOverlap
                XCTAssertEqual(rect.width, visibleWidth, accuracy: 0.001)
                XCTAssertEqual(CGFloat(last - first + 1) / scale, visibleWidth, accuracy: 1.5,
                               "Native preview silhouette must match the visible production ear")
                XCTAssertEqual(CGFloat(first) / scale, 12 + rect.minX, accuracy: 1.5)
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
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        DotistDesign.registerFonts(in: repo.appendingPathComponent(".cache/native-migration/fonts"))
    }

    func testLongDatabasePathAndFinderButtonStayInsideMinimumForm() async throws {
        let baseDir = FileManager.default.temporaryDirectory.appendingPathComponent("F1-form-" + UUID().uuidString)
        let deepDir = baseDir.appendingPathComponent("Application Support/Dotist/backups/2026-11-04/project-workspace")
        let store = try TaskStore(databasePath: deepDir.appendingPathComponent("tasks.sqlite").path)
        defer { try? FileManager.default.removeItem(at: baseDir) }

        for language in ["en", "fr", "de", "zh-CN"] {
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
                try await Task.sleep(for: .milliseconds(30))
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
                _ = try capture(view, "F1-form-\(language)-\(Int(windowWidth))")
            }
        }
    }

    func testDataPageAtMinimumWidthWithAnIsolatedLongDatabasePath() async throws {
        let baseDir = FileManager.default.temporaryDirectory.appendingPathComponent("F1-data-" + UUID().uuidString)
        let directory = baseDir.appendingPathComponent("Application Support/Dotist/backups/2026-11-04/project-workspace")
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        defer { try? FileManager.default.removeItem(at: baseDir) }

        for language in ["zh-CN", "en", "fr", "de"] {
            for theme in ["light", "dark"] {
                var patch = DotistSettingsPatch(); patch.language = language; patch.theme = theme
                _ = try store.updateSettings(patch)
                let model = try AppModel(store: store)
                for width in [800.0, 880.0] {
                    let view = SettingsWindowView(
                        model: model,
                        updater: NativeUpdater(model: model),
                        beginShortcutCapture: {},
                        endShortcutCapture: { _, _ in },
                        resetWindowSize: {},
                        initialModule: .data
                    )
                    view.frame = CGRect(x: 0, y: 0, width: width, height: 540)
                    let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.appearance = NSAppearance(named: theme == "dark" ? .darkAqua : .aqua)
                    view.appearance = window.appearance
                    window.contentView = view
                    try await Task.sleep(for: .milliseconds(30))
                    view.layoutSubtreeIfNeeded()

                    let finder = try XCTUnwrap(descendants(view).compactMap { $0 as? NSButton }.first {
                        $0.title == model.text("在 Finder 中显示")
                    })
                    let frame = view.convert(finder.bounds, from: finder)
                    XCTAssertGreaterThanOrEqual(frame.minX, 254)
                    XCTAssertLessThanOrEqual(frame.maxX, width - 39.5, "Finder action must remain within the form")
                    _ = try capture(view, "F1-data-\(language)-\(theme)-\(Int(width))x540")
                    XCTAssertFalse(window.isVisible)
                    window.close()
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

            let scale = CGFloat(active.pixelsWide) / view.bounds.width
            var changed = 0
            for y in max(0, Int(titleRect.minY * scale))..<min(active.pixelsHigh, Int(titleRect.maxY * scale)) {
                for x in max(0, Int(titleRect.minX * scale))..<min(active.pixelsWide, Int(titleRect.maxX * scale)) {
                    let a = try XCTUnwrap(active.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                    let b = try XCTUnwrap(idle.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                    if abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent) > 0.05 { changed += 1 }
                }
            }
            XCTAssertGreaterThan(changed, 30, "The located preview title must visibly emphasize and then clear")
            XCTAssertFalse(window.isVisible)
        }
    }
}
