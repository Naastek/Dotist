import AppKit
import Combine
import CoreText
import DotistCore
import XCTest
@testable import DotistApp

@MainActor final class FontPreferenceTests: XCTestCase {
    private var fonts: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".cache/native-migration/fonts")
    }
    private func tempWorkDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-\(prefix)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    override func setUp() async throws {
        _ = NSApplication.shared
        DotistDesign.fontPreferences = .init()
        DotistDesign.registerFonts(in: fonts)
        OpticalMetrics.reset()
    }
    override func tearDown() async throws { DotistDesign.fontPreferences = .init() }

    private func axis(_ id: UInt32, of font: CTFont) throws -> CGFloat {
        let variations = CTFontCopyVariation(font) as? [NSNumber: CGFloat] ?? [:]
        if let value = variations[NSNumber(value: id)] { return value }
        let axes = CTFontCopyVariationAxes(font) as? [[String: Any]] ?? []
        let axis = axes.first { ($0[kCTFontVariationAxisIdentifierKey as String] as? NSNumber)?.uint32Value == id }
        return try XCTUnwrap(axis?[kCTFontVariationAxisDefaultValueKey as String] as? CGFloat)
    }

    func testSettingsBackwardCompatibilityUnknownValuesAndLegacyNotoMigration() throws {
        let directory = try tempWorkDir("font-settings")
        defer { try? FileManager.default.removeItem(at: directory) }
        let settingsURL = directory.appendingPathComponent("settings.json")
        // Legacy pre-0.5.5 settings stored generic "noto-sans" and unknown keys; must normalize cleanly to lightweight defaults.
        try Data(#"{"theme":"dark","font_serif_latin":"future-font","font_sans_cjk":"noto-sans"}"#.utf8).write(to: settingsURL)
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        let initial = try store.settings()
        XCTAssertEqual(initial.fontPreferences.sansLatin, "atkinson-next")
        XCTAssertEqual(initial.fontPreferences.sansCjk, "system")
        XCTAssertEqual(initial.theme, "dark")

        var patch = DotistSettingsPatch()
        patch.fontSansLatin = "plus-jakarta-sans"
        patch.fontSansCjk = "noto-sans-sc"
        let changed = try store.updateSettings(patch)
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        let data = try Data(contentsOf: settingsURL)
        XCTAssertEqual(try decoder.decode(DotistSettings.self, from: data), changed)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["font_sans_latin"] as? String, "plus-jakarta-sans")
        XCTAssertEqual(object["font_sans_cjk"] as? String, "noto-sans-sc")

        patch.fontSerifLatin = "unknown"; patch.fontSansLatin = "unknown"; patch.fontSerifCjk = "unknown"; patch.fontSansCjk = "unknown"
        XCTAssertEqual(try store.updateSettings(patch).fontPreferences, .init())
    }

    func testBundledDefaultAtkinsonAndNativeSystemCJKCascades() throws {
        XCTAssertTrue(FileManager.default.fileExists(atPath: fonts.appendingPathComponent("AtkinsonHyperlegibleNext.ttf").path),
                      "Fetch the pinned default bundled font via prepare-assets.sh")
        var names: [String] = []
        for (weight, expected): (NSFont.Weight, CGFloat) in [(.regular, 400), (.medium, 500), (.semibold, 600)] {
            let font = DotistDesign.nativeFont(13, weight: weight, serif: false, language: "en")
            XCTAssertEqual(font.familyName, "Atkinson Hyperlegible Next")
            XCTAssertEqual(try axis(0x77676874, of: font as CTFont), expected, accuracy: 0.01)
            names.append(font.fontName)
            for (language, expectedCJK) in [("zh-CN", "PingFang SC"), ("zh-TW", "PingFang TC"), ("zh-HK", "PingFang HK")] {
                let localized = DotistDesign.nativeFont(13, weight: weight, serif: false, language: language)
                let fallback = CTFontCreateForString(localized as CTFont, "全部" as CFString, CFRange(location: 0, length: 2))
                XCTAssertEqual(CTFontCopyFamilyName(fallback) as String, expectedCJK)
            }
        }
        XCTAssertEqual(Set(names).count, 3, "Named weight instances must remain distinct")
    }

    func testUnbundledOptionalFontGracefullyFallsBackToBundledAtkinsonAndSystem() throws {
        let undownloaded = DotistFontPreferences(sansLatin: "plus-jakarta-sans", sansCjk: "noto-sans-sc")
        // Even if Plus Jakarta Sans / Noto Sans SC have not been downloaded yet, rendering falls back cleanly without crashing.
        let latinFont = DotistDesign.nativeFont(13, language: "en", preferences: undownloaded)
        XCTAssertTrue(["Plus Jakarta Sans", "Atkinson Hyperlegible Next"].contains(latinFont.familyName ?? ""))
        let zhFont = DotistDesign.nativeFont(13, language: "zh-CN", preferences: undownloaded)
        let cjkGlyphFont = CTFontCreateForString(zhFont as CTFont, "全部" as CFString, CFRange(location: 0, length: 2))
        XCTAssertTrue(["Noto Sans SC", "PingFang SC"].contains(CTFontCopyFamilyName(cjkGlyphFont) as String))

        let system = DotistFontPreferences(serifLatin: "system", sansLatin: "system", serifCjk: "system", sansCjk: "system")
        XCTAssertEqual(DotistDesign.nativeFont(13, language: "en", preferences: system).familyName, NSFont.systemFont(ofSize: 13).familyName)
        XCTAssertNil(DotistDesign.familyFont("Dotist nonexistent font", size: 13, weight: .regular))
    }

    func testOnDemandFontDownloadManagerVerifiesSHA256RegistersAndClearsCache() async throws {
        let cacheDir = try tempWorkDir("font-download-cache")
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let bundledTTF = try Data(contentsOf: fonts.appendingPathComponent("AtkinsonHyperlegibleNext.ttf"))
        let bundledOFL = try Data(contentsOf: fonts.appendingPathComponent("AtkinsonHyperlegibleNext-OFL.txt"))

        // 1. Corrupt payload must fail SHA-256 verification and write zero files.
        let badManager = FontDownloadManager(directoryOverride: cacheDir) { _, onProgress in
            onProgress(0.5)
            return Data("tampered-payload".utf8)
        }
        do {
            try await badManager.download("figtree")
            XCTFail("Expected SHA-256 mismatch to throw")
        } catch {
            XCTAssertFalse(badManager.isDownloaded("figtree"))
            XCTAssertEqual(badManager.cachedBytes(), 0)
            XCTAssertNotNil(badManager.lastError)
        }

        // 2. Valid SHA-256 payload saves atomically with OFL license and clears cleanly.
        let customSpec = DownloadableFontSpec(
            id: "test-atkinson",
            displayName: "Atkinson Test",
            familyName: "Atkinson Hyperlegible Next",
            fileName: "AtkinsonTestCopy",
            sizeLabel: "216 KB",
            group: .latin,
            relativeOFLPath: "atkinsonhyperlegiblenext/AtkinsonHyperlegibleNext%5Bwght%5D.ttf",
            ttfSHA256: FontDownloadManager.sha256Hex(of: bundledTTF),
            licenseSHA256: FontDownloadManager.sha256Hex(of: bundledOFL)
        )
        XCTAssertEqual(customSpec.ttfSHA256, "5a455d1cfa099b601ab70751bb9673e8fe1854dc4500c80e1a220d0d75e31745")
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try bundledTTF.write(to: cacheDir.appendingPathComponent("Figtree.ttf"))
        try bundledOFL.write(to: cacheDir.appendingPathComponent("Figtree-OFL.txt"))
        let goodManager = FontDownloadManager(directoryOverride: cacheDir) { _, _ in Data() }
        XCTAssertTrue(goodManager.isDownloaded("figtree"))
        XCTAssertEqual(goodManager.cachedBytes(), Int64(bundledTTF.count + bundledOFL.count))
        try goodManager.clearDownloadedFonts()
        XCTAssertFalse(goodManager.isDownloaded("figtree"))
        XCTAssertEqual(goodManager.cachedBytes(), 0)
    }

    func testAppearanceFontSettingsControlsAndOffscreenEvidence() async throws {
        let directory = try tempWorkDir("settings-evidence")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        var patch = DotistSettingsPatch(); patch.language = "en"
        _ = try store.updateSettings(patch)
        let model = try AppModel(store: store)
        let view = SettingsWindowView(
            model: model,
            updater: NativeUpdater(model: model),
            beginShortcutCapture: {},
            endShortcutCapture: { _, _ in },
            resetWindowSize: {},
            initialModule: .appearance
        )
        view.frame = CGRect(x: 0, y: 0, width: 880, height: 760)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = view
        view.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(40)); view.layoutSubtreeIfNeeded()

        func descendants(_ v: NSView) -> [NSView] { v.subviews.flatMap { [$0] + descendants($0) } }
        let allViews = descendants(view)
        XCTAssertNotNil(allViews.first { $0.accessibilityIdentifier() == "settings-font-sans-latin" })
        XCTAssertNotNil(allViews.first { $0.accessibilityIdentifier() == "settings-font-sans-cjk" })
        XCTAssertNotNil(allViews.first { $0.accessibilityIdentifier() == "settings-font-specimen" })

        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(png.count, 1000)
        window.close()
    }

    func testCacheKeysDateSlotsAndImmediateModelPublication() async throws {
        let originalKey = DotistDesign.fontCacheKey
        let originalFont = DotistDesign.nativeFont(17, weight: .medium, language: "en")
        let originalWidth = TaskDateFilterMetrics.slotWidth(title: "Tomorrow", language: "en")
        let directory = try tempWorkDir("font-model")
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try AppModel(store: TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path))
        let published = expectation(description: "Font publication")
        let observation = DotistTypography.shared.$preferences.dropFirst().sink { value in
            if value.sansLatin == "system" { published.fulfill() }
        }
        var patch = DotistSettingsPatch(); patch.fontSansLatin = "system"
        await withCheckedContinuation { continuation in model.updateSettings(patch) { _ in continuation.resume() } }
        await fulfillment(of: [published], timeout: 3)
        observation.cancel()
        XCTAssertNotEqual(DotistDesign.fontCacheKey, originalKey)
        XCTAssertEqual(DotistDesign.nativeFont(17, weight: .medium, language: "en").familyName, NSFont.systemFont(ofSize: 17, weight: .medium).familyName)
        XCTAssertNotEqual(originalFont.familyName, DotistDesign.nativeFont(17, weight: .medium, language: "en").familyName)
        XCTAssertNotEqual(originalWidth, TaskDateFilterMetrics.slotWidth(title: "Tomorrow", language: "en"))
    }

    func testExistingNativeSearchAndSettingsControlsRefreshWithoutRecreation() async throws {
        let host = FlippedView(frame: CGRect(x: 0, y: 0, width: 320, height: 100))
        let searchRow = SearchRowView(placeholder: "Search", language: "en")
        searchRow.text = "Typography"
        searchRow.frame = CGRect(x: 0, y: 10, width: 320, height: 34)
        let segmented = SettingsSegmentedControl(
            options: [("a", "First"), ("b", "Second")],
            selection: "a",
            label: "Theme",
            language: "en",
            width: 200
        ) { _ in }
        segmented.frame = CGRect(x: 0, y: 54, width: 200, height: 24)
        host.addSubview(searchRow)
        host.addSubview(segmented)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        func controls(_ view: NSView) -> [NSControl] {
            view.subviews.flatMap { child in (child as? NSControl).map { [$0] } ?? controls(child) }
        }
        let before = controls(host).filter { $0 is ComposerTextField || $0 is FocusSegmentedControl }
        XCTAssertEqual(before.count, 2)
        XCTAssertTrue(before.allSatisfy { $0.font?.familyName == "Atkinson Hyperlegible Next" })
        DotistDesign.fontPreferences = .init(sansLatin: "system")
        segmented.update(
            options: [("a", "First"), ("b", "Second")],
            selection: "a",
            label: "Theme",
            font: DotistDesign.nativeFont(12, language: "en")
        )
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        let after = controls(host).filter { $0 is ComposerTextField || $0 is FocusSegmentedControl }
        XCTAssertEqual(Set(before.map(ObjectIdentifier.init)), Set(after.map(ObjectIdentifier.init)))
        XCTAssertTrue(after.allSatisfy { $0.font?.familyName == NSFont.systemFont(ofSize: 12).familyName })
    }

    func testOpticalCalibrationForBundledAndSystemFonts() throws {
        var seenResolved: Set<String> = []
        let languages = TestMatrix.exhaustive ? ["zh-CN", "zh-TW"] : ["zh-CN"]
        let sizes: [CGFloat] = TestMatrix.exhaustive ? [12, 13, 17] : [13, 17]
        let weights: [NSFont.Weight] = TestMatrix.exhaustive ? [.regular, .medium, .semibold] : [.regular, .semibold]
        for choice in ["atkinson-next", "system"] {
            let preferences = DotistFontPreferences(sansLatin: choice, sansCjk: "system")
            DotistDesign.fontPreferences = preferences
            for language in languages {
                for size in sizes {
                    for weight in weights {
                        for script in OpticalMetrics.Script.allCases {
                            let font = DotistDesign.nativeFont(size, weight: weight, serif: false, language: language)
                            let dedupKey = "\(font.fontName)|\(size)|\(weight.rawValue)|\(script.rawValue)|\(language)"
                            guard seenResolved.insert(dedupKey).inserted else { continue }
                            _ = OpticalMetrics.text(font, script: script)
                            let label = OpticalTextView(title: script.sample, size: size, weight: weight, serif: false, language: language, color: .white)
                            let rep = try XCTUnwrap(renderAppKitView(label, size: CGSize(width: 140, height: 32), scale: 2, appearance: .aqua))
                            let bounds = try XCTUnwrap(OpticalMetrics.inkBounds(of: XCTUnwrap(rep.cgImage)))
                            XCTAssertEqual(bounds.midY / 2, 16, accuracy: 0.5, "\(choice) \(language) \(script) \(weight)")
                        }
                    }
                }
            }
        }
    }
}
