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
        // CoreText omits axes at their default value from CTFontCopyVariation.
        let axes = CTFontCopyVariationAxes(font) as? [[String: Any]] ?? []
        let axis = axes.first { ($0[kCTFontVariationAxisIdentifierKey as String] as? NSNumber)?.uint32Value == id }
        return try XCTUnwrap(axis?[kCTFontVariationAxisDefaultValueKey as String] as? CGFloat)
    }

    func testSettingsBackwardCompatibilityUnknownValuesAndSnakeCaseRoundTrip() throws {
        let directory = try tempWorkDir("font-settings")
        defer { try? FileManager.default.removeItem(at: directory) }
        let settingsURL = directory.appendingPathComponent("settings.json")
        try Data(#"{"theme":"dark","font_serif_latin":"future-font","font_sans_cjk":"unknown"}"#.utf8).write(to: settingsURL)
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        let initial = try store.settings()
        XCTAssertEqual(initial.fontPreferences, .init())
        XCTAssertEqual(initial.theme, "dark")
        var patch = DotistSettingsPatch()
        patch.fontSerifLatin = "source-serif-4"; patch.fontSansLatin = "system"
        patch.fontSerifCjk = "chiron-sung-hk"; patch.fontSansCjk = "system"
        let changed = try store.updateSettings(patch)
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        let data = try Data(contentsOf: settingsURL)
        XCTAssertEqual(try decoder.decode(DotistSettings.self, from: data), changed)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["font_serif_latin"] as? String, "source-serif-4")
        XCTAssertEqual(object["font_sans_latin"] as? String, "system")
        XCTAssertEqual(object["font_serif_cjk"] as? String, "chiron-sung-hk")
        XCTAssertEqual(object["font_sans_cjk"] as? String, "system")
        var old = object
        for key in ["font_serif_latin", "font_sans_latin", "font_serif_cjk", "font_sans_cjk"] { old.removeValue(forKey: key) }
        XCTAssertEqual(try decoder.decode(DotistSettings.self, from: JSONSerialization.data(withJSONObject: old)).fontPreferences, .init())
        patch.fontSerifLatin = "unknown"; patch.fontSansLatin = "unknown"; patch.fontSerifCjk = "unknown"; patch.fontSansCjk = "unknown"
        XCTAssertEqual(try store.updateSettings(patch).fontPreferences, .init())
    }

    func testExpandedLatinCatalogLoadsAndPersists() throws {
        let serif = [("brygada-1918", "Brygada 1918"), ("pt-serif", "PT Serif"), ("playfair-display", "Playfair Display")]
        let sans = [("figtree", "Figtree"), ("rubik", "Rubik"), ("work-sans", "Work Sans"), ("public-sans", "Public Sans"), ("quicksand", "Quicksand"), ("plus-jakarta-sans", "Plus Jakarta Sans")]
        let directory = try tempWorkDir("font-catalog")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        for (role, entries) in [(DotistFontRole.serifLatin, serif), (.sansLatin, sans)] {
            for (id, family) in entries {
                XCTAssertTrue(role.choices.contains(id))
                XCTAssertFalse((role == .serifLatin ? DotistFontRole.sansLatin : .serifLatin).choices.contains(id))
                var patch = DotistSettingsPatch()
                role.set(id, in: &patch)
                _ = try store.updateSettings(patch)
                XCTAssertEqual(role.value(in: try store.settings()), id)
                let preferences = try store.settings().fontPreferences
                for weight in [NSFont.Weight.regular, .semibold] {
                    let font = DotistDesign.nativeFont(13, weight: weight, serif: role.isSerif, language: "en", preferences: preferences)
                    XCTAssertEqual(font.familyName, family, "\(id) at \(weight)")
                    if id != "pt-serif" { XCTAssertEqual(try axis(0x77676874, of: font as CTFont), weight == .regular ? 400 : 600, accuracy: 0.01) }
                }
                if DotistFontRole.visibleCases.contains(role) {
                    XCTAssertTrue(SettingsSearchIndex.entries.contains { $0.title == role.title && $0.keywords.joined(separator: " ").localizedCaseInsensitiveContains(family) })
                }
            }
        }
    }

    func testInstalledOnlyAvailabilityAndPersistence() throws {
        let serif = [("zodiak", "Zodiak"), ("gambarino", "Gambarino")]
        let sans = [("switzer", "Switzer"), ("satoshi", "Satoshi")]
        let directory = try tempWorkDir("local-catalog")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        for (role, entries) in [(DotistFontRole.serifLatin, serif), (.sansLatin, sans)] {
            let unavailable = SettingsFontAvailability.options(role: role, language: "en", check: { _ in false })
            let available = SettingsFontAvailability.options(role: role, language: "en", check: { _ in true })
            for (id, family) in entries {
                XCTAssertEqual(DotistDesign.localFontFamilies(id)?.first, family)
                if id != "gambarino" { XCTAssertTrue(DotistDesign.localFontAvailable(id, check: { $0 == family + " Variable" })) }
                XCTAssertTrue(role.choices.contains(id))
                XCTAssertFalse((role == .serifLatin ? DotistFontRole.sansLatin : .serifLatin).choices.contains(id))
                let absent = try XCTUnwrap(unavailable.first { $0.id == id })
                XCTAssertFalse(absent.available)
                XCTAssertTrue(absent.title.contains("Not installed"))
                XCTAssertEqual(absent.explanation, "Not installed locally")
                XCTAssertTrue(try XCTUnwrap(available.first { $0.id == id }).available)
                XCTAssertFalse(DotistDesign.localFontAvailable(id, check: { _ in false }))
                XCTAssertTrue(DotistDesign.localFontAvailable(id, check: { $0 == family }))
                var patch = DotistSettingsPatch(); role.set(id, in: &patch)
                _ = try store.updateSettings(patch)
                XCTAssertEqual(role.value(in: try store.settings()), id)
                if DotistFontRole.visibleCases.contains(role) {
                    XCTAssertTrue(SettingsSearchIndex.matches(family).contains { $0.title == role.title })
                }
            }
        }
        XCTAssertTrue(SettingsFontAvailability.options(role: .sansLatin, language: "fr", check: { _ in false }).first { $0.id == "switzer" }!.title.contains("Non installée"))
    }

    func testUnavailablePickerIsDisabledAndKeepsSelection() async throws {
        let options = SettingsFontAvailability.options(role: .sansLatin, language: "en", check: { _ in false })
        let container = FlippedView(frame: NSRect(x: 0, y: 0, width: 300, height: 75))
        let label = NSTextField(labelWithString: "Latin sans · Not installed locally")
        label.frame = CGRect(x: 12, y: 12, width: 276, height: 18)
        let popup = SettingsFontPopupButton(options: options, selection: "switzer", label: "Latin sans") { _ in }
        popup.frame = CGRect(x: 12, y: 35, width: SettingsFontPopupButton.columnWidth, height: 28)
        container.addSubview(label)
        container.addSubview(popup)
        let fixture = NativeRenderingFixture(container, size: CGSize(width: 300, height: 75), appearance: .aqua, backgroundColor: .white)
        defer { fixture.close() }
        let bitmap = try await fixture.capture(scale: 2)
        let index = try XCTUnwrap(options.firstIndex { $0.id == "switzer" })
        XCTAssertEqual(popup.indexOfSelectedItem, index)
        XCTAssertFalse(try XCTUnwrap(popup.item(at: index)).isEnabled)
        XCTAssertTrue(try XCTUnwrap(popup.selectedItem).title.contains("Not installed"))
        XCTAssertEqual(popup.toolTip, "Not installed locally")
        if let dir = TestArtifacts.optionalDirectory(subdir: "font-expansion") {
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("unavailable-picker.png"))
        }
    }

    func testFontSettingsOffscreenEvidence() async throws {
        let directory = try tempWorkDir("settings-evidence")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        var patch = DotistSettingsPatch(); patch.language = "en"; patch.fontSansLatin = "switzer"
        _ = try store.updateSettings(patch)
        let model = try AppModel(store: store)
        for size in [CGSize(width: 880, height: 660), CGSize(width: 800, height: 540), CGSize(width: 800, height: 1900)] {
            let view = SettingsWindowView(
                model: model,
                updater: NativeUpdater(model: model),
                beginShortcutCapture: {},
                endShortcutCapture: { _, _ in },
                resetWindowSize: {},
                initialModule: .appearance
            )
            view.frame = CGRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = view
            view.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(50)); view.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(png.count, 1000)
            if let dir = TestArtifacts.optionalDirectory(subdir: "font-expansion") {
                try png.write(to: dir.appendingPathComponent("settings-fonts-\(Int(size.width))x\(Int(size.height)).png"))
            }
            window.close()
        }
    }

    func testDefaultFamiliesWeightsOpticalSizeAndRegionalCascades() throws {
        for (serif, family, file) in [(true, "Newsreader", "Newsreader"), (false, "Atkinson Hyperlegible Next", "AtkinsonHyperlegibleNext")] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: fonts.appendingPathComponent(file + ".ttf").path), "Fetch the pinned fonts before running this test")
            var names: [String] = []
            for (weight, expected): (NSFont.Weight, CGFloat) in [(.regular, 400), (.medium, 500), (.semibold, 600)] {
                let font = DotistDesign.nativeFont(13, weight: weight, serif: serif, language: "en")
                XCTAssertEqual(font.familyName, family)
                let variation = try XCTUnwrap(CTFontCopyVariation(font as CTFont) as? [NSNumber: CGFloat])
                XCTAssertEqual(try axis(0x77676874, of: font as CTFont), expected, accuracy: 0.01)
                if serif { XCTAssertEqual(try axis(0x6f70737a, of: font as CTFont), 13, accuracy: 0.01) }
                names.append(font.fontName)
                print("FONT \(family), requested=\(expected), postScript=\(font.fontName), axes=\(variation)")
                for (language, region) in [("zh-CN", "SC"), ("zh-TW", "TC"), ("zh-HK", "TC")] {
                    let localized = DotistDesign.nativeFont(13, weight: weight, serif: serif, language: language)
                    let fallback = CTFontCreateForString(localized as CTFont, "全部" as CFString, CFRange(location: 0, length: 2))
                    XCTAssertEqual(CTFontCopyFamilyName(fallback) as String, "Noto \(serif ? "Serif" : "Sans") \(region)")
                }
            }
            XCTAssertEqual(Set(names).count, 3, "Named weight instances must remain distinct")
        }
    }

    func testSelectableSourceSystemAndChironFamilies() throws {
        let source = DotistFontPreferences(serifLatin: "source-serif-4", sansLatin: "source-sans-3")
        XCTAssertEqual(DotistDesign.nativeFont(13, serif: true, language: "en", preferences: source).familyName, "Source Serif 4")
        XCTAssertEqual(DotistDesign.nativeFont(13, language: "en", preferences: source).familyName, "Source Sans 3")
        let system = DotistFontPreferences(serifLatin: "system", sansLatin: "system", serifCjk: "system", sansCjk: "system")
        XCTAssertEqual(DotistDesign.nativeFont(13, language: "en", preferences: system).familyName, NSFont.systemFont(ofSize: 13).familyName)
        XCTAssertNotEqual(DotistDesign.nativeFont(13, serif: true, language: "en", preferences: system).familyName, "Newsreader")
        for (language, expected) in [("zh-CN", "Songti SC"), ("zh-TW", "Songti TC")] {
            let font = DotistDesign.nativeFont(13, serif: true, language: language, preferences: system)
            XCTAssertEqual(CTFontCopyFamilyName(CTFontCreateForString(font as CTFont, "全部" as CFString, CFRange(location: 0, length: 2))) as String, expected)
        }
        let chiron = DotistFontPreferences(serifCjk: "chiron-sung-hk")
        for weight in [NSFont.Weight.regular, .semibold] {
            let font = DotistDesign.nativeFont(13, weight: weight, serif: true, language: "zh-TW", preferences: chiron)
            let cjk = CTFontCreateForString(font as CTFont, "全部任務" as CFString, CFRange(location: 0, length: 4))
            XCTAssertEqual(CTFontCopyFamilyName(cjk) as String, "Chiron Sung HK VF")
            XCTAssertEqual((CTFontCopyVariation(cjk) as? [NSNumber: CGFloat])?[NSNumber(value: 0x77676874)], weight == .regular ? 400 : 600)
        }
        XCTAssertEqual(DotistDesign.cjkFamilies(serif: true, region: "JP", preferences: chiron).first, "Noto Serif JP")
        XCTAssertEqual(DotistDesign.cjkFamilies(serif: true, region: "SC", preferences: chiron).first, "Noto Serif SC")
        XCTAssertEqual(DotistDesign.cjkFamilies(serif: false, region: "HK", preferences: system).first, "PingFang HK")
        XCTAssertNil(DotistDesign.familyFont("Dotist nonexistent font", size: 13, weight: .regular))
    }

    func testMissingPrimaryFontFallsBackToSourceThenRestores() throws {
        let url = fonts.appendingPathComponent("Newsreader.ttf")
        XCTAssertTrue(CTFontManagerUnregisterFontsForURL(url as CFURL, .process, nil))
        defer { DotistDesign.registerFonts(in: fonts) }
        let empty = try tempWorkDir("no-fonts")
        defer { try? FileManager.default.removeItem(at: empty) }
        DotistDesign.registerFonts(in: empty)
        XCTAssertEqual(DotistDesign.nativeFont(13, serif: true, language: "en").familyName, "Source Serif 4")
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
            if value.sansLatin == "source-sans-3" { published.fulfill() }
        }
        var patch = DotistSettingsPatch(); patch.fontSansLatin = "source-sans-3"
        await withCheckedContinuation { continuation in model.updateSettings(patch) { _ in continuation.resume() } }
        await fulfillment(of: [published], timeout: 3)
        observation.cancel()
        XCTAssertNotEqual(DotistDesign.fontCacheKey, originalKey)
        XCTAssertEqual(DotistDesign.nativeFont(17, weight: .medium, language: "en").familyName, "Source Sans 3")
        XCTAssertNotEqual(originalFont.familyName, DotistDesign.nativeFont(17, weight: .medium, language: "en").familyName)
        XCTAssertNotEqual(originalWidth, TaskDateFilterMetrics.slotWidth(title: "Tomorrow", language: "en"))
        var keys: Set<String> = []
        for role in DotistFontRole.allCases {
            for choice in role.choices {
                var change = DotistSettingsPatch(); role.set(choice, in: &change)
                let settings = try model.core.updateSettings(change)
                keys.insert(settings.fontPreferences.cacheKey)
            }
        }
        XCTAssertGreaterThan(keys.count, 4)
    }

    func testFontSettingsSearchInFourLanguages() {
        for (title, queries) in [
            ("字体", ["字体", "Fonts", "フォント", "字體"]),
            ("西文无衬线", ["西文无衬线", "Latin sans", "欧文サンセリフ", "西文無襯線", "Atkinson"]),
            ("中文无衬线", ["中文无衬线", "CJK sans", "CJKサンセリフ", "中文無襯線", "PingFang"]),
            ("恢复默认字体", ["恢复默认字体", "Restore default fonts", "フォントを初期設定に戻す", "恢復預設字體"])
        ] {
            for query in queries { XCTAssertTrue(SettingsSearchIndex.matches(query).contains { $0.target == "appearance." + title }, query) }
        }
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
        try await Task.sleep(for: .milliseconds(80))
        func controls(_ view: NSView) -> [NSControl] {
            view.subviews.flatMap { child in (child as? NSControl).map { [$0] } ?? controls(child) }
        }
        let before = controls(host).filter { $0 is ComposerTextField || $0 is FocusSegmentedControl }
        XCTAssertEqual(before.count, 2)
        XCTAssertTrue(before.allSatisfy { $0.font?.familyName == "Atkinson Hyperlegible Next" })
        DotistDesign.fontPreferences = .init(sansLatin: "source-sans-3")
        segmented.update(
            options: [("a", "First"), ("b", "Second")],
            selection: "a",
            label: "Theme",
            font: DotistDesign.nativeFont(12, language: "en")
        )
        try await Task.sleep(for: .milliseconds(80))
        host.layoutSubtreeIfNeeded()
        let after = controls(host).filter { $0 is ComposerTextField || $0 is FocusSegmentedControl }
        XCTAssertEqual(Set(before.map(ObjectIdentifier.init)), Set(after.map(ObjectIdentifier.init)))
        XCTAssertTrue(after.allSatisfy { $0.font?.familyName == "Source Sans 3" })
    }

    func testNativeMenuLabelCalibration() async throws {
        let choices = TestMatrix.exhaustive ? DotistFontRole.serifLatin.choices : [DotistFontRole.serifLatin.choices.first ?? "source-serif-4", "system"]
        let titles = TestMatrix.exhaustive ? ["Inbox", "全部", "全部 work"] : ["Inbox", "全部 work"]
        for choice in choices {
            DotistDesign.fontPreferences = .init(serifLatin: choice)
            for title in titles {
                let container = FlippedView(frame: CGRect(x: 0, y: 0, width: 200, height: 52))
                let plain = OpticalTextView(title: title, size: 13, weight: .semibold, serif: true, language: "en", color: .black)
                plain.frame = CGRect(x: 0, y: 14, width: 100, height: 24)
                let menuLabel = ComposerGroupLabelView(frame: CGRect(x: 100, y: 14, width: 100, height: 24))
                menuLabel.title = title
                menuLabel.language = "en"
                menuLabel.tintColor = .black
                container.addSubview(plain)
                container.addSubview(menuLabel)
                let fixture = NativeRenderingFixture(container, size: CGSize(width: 200, height: 52), appearance: .aqua, backgroundColor: .white)
                defer { fixture.close() }
                XCTAssertTrue(container.window === fixture.window, "Independent label calibration must use its native window, without a neighboring composer field")
                let scale = fixture.window.backingScaleFactor
                let image = try await fixture.capture(scale: scale)
                let buf = try XCTUnwrap(FastPixelBuffer(image, colorSpace: .deviceRGB))
                var centers: [CGFloat] = []
                for range in [0..<100, 100..<200] {
                    var first = buf.height, last = -1
                    for y in 0..<buf.height {
                        for x in Int(CGFloat(range.lowerBound) * scale)..<Int(CGFloat(range.upperBound) * scale) {
                            let color = buf.rgba(x: x, y: y)
                            if max(color.r, color.g, color.b) < 0.8 {
                                first = min(first, y); last = max(last, y)
                            }
                        }
                    }
                    XCTAssertGreaterThanOrEqual(last, first, "\(choice) \(title): each plain/menu label must render ink")
                    centers.append(CGFloat(first + last + 1) / (2 * scale))
                }
                for center in centers { XCTAssertEqual(center, 26, accuracy: 2.0, "\(choice) \(title)") }
                XCTAssertEqual(centers[0], centers[1], accuracy: 2.0, "\(choice) \(title): plain/menu ink axes must agree")
            }
        }
    }

    func testOpticalCalibrationForEveryFontChoiceAndWeight() throws {
        var report = ["preferences,family,language,size,weight,script,offsetPt"]
        var seenResolved: Set<String> = []
        let languages = TestMatrix.exhaustive ? ["zh-CN", "zh-TW"] : ["zh-CN"]
        let sizes: [CGFloat] = TestMatrix.exhaustive ? [12, 13, 17] : [13, 17]
        let weights: [NSFont.Weight] = TestMatrix.exhaustive ? [.regular, .medium, .semibold] : [.regular, .semibold]
        for role in DotistFontRole.allCases {
            let choices = TestMatrix.exhaustive ? role.choices : Array(Set([role.choices.first ?? "system", "system"])).sorted()
            for choice in choices {
                let preferences = DotistFontPreferences(serifLatin: role == .serifLatin ? choice : nil, sansLatin: role == .sansLatin ? choice : nil, serifCjk: role == .serifCjk ? choice : nil, sansCjk: role == .sansCjk ? choice : nil)
                DotistDesign.fontPreferences = preferences
                for language in languages {
                    for size in sizes {
                        for weight in weights {
                            for script in OpticalMetrics.Script.allCases {
                                let font = DotistDesign.nativeFont(size, weight: weight, serif: role.isSerif, language: language)
                                let dedupKey = "\(font.fontName)|\(size)|\(weight.rawValue)|\(script.rawValue)|\(language)"
                                guard seenResolved.insert(dedupKey).inserted else { continue }
                                let measurement = OpticalMetrics.text(font, script: script)
                                report.append("\(preferences.cacheKey),\(font.familyName ?? ""),\(language),\(size),\(weight.rawValue),\(script.rawValue),\(measurement.inkOffset)")
                                let label = OpticalTextView(title: script.sample, size: size, weight: weight, serif: role.isSerif, language: language, color: .white)
                                let rep = try XCTUnwrap(renderAppKitView(label, size: CGSize(width: 140, height: 32), scale: 2, appearance: .aqua))
                                let bounds = try XCTUnwrap(OpticalMetrics.inkBounds(of: XCTUnwrap(rep.cgImage)))
                                XCTAssertEqual(bounds.midY / 2, 16, accuracy: 0.5, "\(choice) \(language) \(script) \(weight)")
                            }
                        }
                    }
                }
            }
        }
        if let dir = TestArtifacts.optionalDirectory(subdir: "font-expansion") {
            try report.joined(separator: "\n").write(to: dir.appendingPathComponent("dotist-wN4-font-optical.csv"), atomically: true, encoding: .utf8)
        }
    }
}
