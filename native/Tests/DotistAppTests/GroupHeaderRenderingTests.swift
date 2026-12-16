import AppKit
import XCTest
import DotistCore
@testable import DotistApp

@MainActor
final class GroupHeaderRenderingTests: XCTestCase {
    override func setUp() async throws {
        _ = NSApplication.shared
        TestFonts.ensureRegistered()
    }

    // A 2x intrinsic measurement followed by a 1x draw used to paint 工….
    // Compare actual pixels, since AX still exposed the complete title.
    func testShortTitlesPaintWholeGlyphsIn364PointMainList() async throws {
        let savedFonts = DotistDesign.fontPreferences
        defer { DotistDesign.fontPreferences = savedFonts }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-header-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        _ = try store.addTask(title: "Header fixture", category: "work")
        var patch = DotistSettingsPatch(); patch.language = "zh-CN"
        _ = try store.updateSettings(patch)
        let model = try AppModel(store: store)
        let fontPairs: [(String, String)] = TestMatrix.exhaustive
            ? [("noto-serif", "newsreader"), ("noto-serif", "system"), ("system", "newsreader"), ("system", "system")]
            : [("noto-serif", "newsreader"), ("system", "system")]
        let backings: [CGFloat] = TestMatrix.exhaustive ? [1, 2] : [2]
        for (cjk, latin) in fontPairs {
            DotistDesign.fontPreferences = .init(serifLatin: latin, serifCjk: cjk)
            let defaults = try makeTestDefaults(prefix: "header-rendering")
            let state = TaskPanelState(scope: "all", collapseStore: TaskGroupCollapseStore(defaults: defaults))
            for backingScale in backings {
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
                let fixture = NativeRenderingFixture(
                    panel,
                    size: CGSize(width: 364, height: 620),
                    simulatedBackingScale: backingScale,
                    appearance: .aqua,
                    backgroundColor: .white
                )
                defer { fixture.close() }
                for scale: CGFloat in [1, 2] {
                    let bitmap = try await fixture.capture(scale: scale)
                    let bitmapBuf = try XCTUnwrap(FastPixelBuffer(bitmap, colorSpace: .deviceRGB))
                    let headers = fixture.descendants(GroupHeaderInkView.self)
                    XCTAssertFalse(headers.isEmpty, "Fixture must render the real group list")
                    XCTAssertEqual(headers.count, model.visibleGroups.count)
                    for (header, group) in zip(headers, model.visibleGroups) {
                        let refView = GroupHeaderInkView(frame: CGRect(x: 0, y: 0, width: 200, height: 30))
                        let empty = !model.tasks.contains { $0.category == group.id }
                        refView.configure(
                            title: group.name,
                            font: DotistDesign.nativeFont(15, weight: .semibold, serif: false, language: model.language),
                            symbol: "chevron.down",
                            showsChevron: false,
                            titleColor: empty ? DotistDesign.faint : DotistDesign.ink
                        )
                        let reference = NativeRenderingFixture(
                            refView,
                            size: CGSize(width: 200, height: 30),
                            simulatedBackingScale: backingScale,
                            appearance: .aqua,
                            backgroundColor: .white
                        )
                        defer { reference.close() }
                        let expected = try await reference.capture(scale: scale)
                        let expectedBuf = try XCTUnwrap(FastPixelBuffer(expected, colorSpace: .deviceRGB))
                        let frame = fixture.host.convert(header.bounds, from: header)
                        let referenceFrame = reference.host.convert(refView.bounds, from: refView)
                        let actualInk = try XCTUnwrap(inkBounds(bitmap, x: frame.minX..<(frame.minX + header.titleInkFrame.width), y: frame.minY..<frame.maxY))
                        let expectedInk = try XCTUnwrap(inkBounds(expected, x: referenceFrame.minX..<(referenceFrame.minX + refView.titleInkFrame.width), y: referenceFrame.minY..<referenceFrame.maxY))
                        let message = "\(group.name), \(latin)/\(cjk), backing=\(backingScale)x, draw=\(scale)x"
                        XCTAssertEqual(actualInk.width, expectedInk.width, accuracy: 0.5 / scale, message)
                        XCTAssertEqual(actualInk.height, expectedInk.height, accuracy: 0.5 / scale, message)
                        var different = 0
                        let ax0 = Int(actualInk.minX * scale), ay0 = Int(actualInk.minY * scale)
                        let ex0 = Int(expectedInk.minX * scale), ey0 = Int(expectedInk.minY * scale)
                        for y in 0..<Int(expectedInk.height * scale) {
                            for x in 0..<Int(expectedInk.width * scale) {
                                let ac = bitmapBuf.rgba(x: ax0 + x, y: ay0 + y)
                                let ec = expectedBuf.rgba(x: ex0 + x, y: ey0 + y)
                                let aDark = (1 - max(ac.r, ac.g, ac.b)) > 0.2
                                let eDark = (1 - max(ec.r, ec.g, ec.b)) > 0.2
                                if aDark != eDark { different += 1 }
                            }
                        }
                        XCTAssertEqual(different, 0, "Rendered glyph mask differs from full title: " + message)
                    }
                    if scale == 1 && backingScale == 2 && latin == "newsreader" && cjk == "noto-serif",
                       let dir = TestArtifacts.optionalDirectory(subdir: "group-header-rendering") {
                        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("dotist-header-current.png"))
                    }
                }
            }
        }
    }

    func testDisclosureSlotReservesBothDirectionsBeforeAnyAnimatedResize() throws {
        for (title, language) in [("life", "en"), ("work", "en"), ("工作 Work", "zh-CN")] {
            let view = GroupHeaderInkView()
            let font = DotistDesign.nativeFont(15, weight: .semibold, serif: true, language: language)
            var widths: [CGFloat] = []
            for (symbol, visible) in [("chevron.right", true), ("chevron.down", true), ("chevron.down", false), ("chevron.right", false)] {
                view.configure(title: title, font: font, symbol: symbol, showsChevron: visible, titleColor: .black)
                widths.append(view.intrinsicContentSize.width)
            }
            print("GROUP WIDTH \(title): right/down/hidden=\(widths); screen=\(String(describing: NSScreen.main?.backingScaleFactor))")
            for width in widths.dropFirst() {
                XCTAssertEqual(width, widths[0], accuracy: 0.01,
                               "Arrow direction/visibility must never borrow title space during a layout transaction: \(title)")
            }
        }
    }

    func testWholeTitlesRemainUnchangedThroughoutCollapseExpansionAndHover() async throws {
        let clock = LayoutMotionTestClock()
        defer { clock.restore() }
        let titles: [(String, String)] = TestMatrix.exhaustive
            ? [("life", "en"), ("work", "en"), ("工作 Work", "zh-CN")]
            : [("工作 Work", "zh-CN")]
        let nativeScale = NSScreen.main?.backingScaleFactor ?? 1
        let scales: [CGFloat] = nativeScale == 1 ? [1] : [1, nativeScale]
        for (title, language) in titles {
            for scale in scales {
                let header = GroupCollapseHeaderView(title: title, language: language, collapsed: false, hovered: false, toggle: {})
                let fixture = NativeRenderingFixture(
                    header,
                    size: CGSize(width: 320, height: 30),
                    colorSpace: scale == 1 ? .sRGB : nil,
                    simulatedBackingScale: scale,
                    appearance: .aqua,
                    backgroundColor: .white
                )
                defer { fixture.close() }
                let glyphs = header.inkView
                _ = try await fixture.capture(scale: scale)
                let width = glyphs.bounds.width
                let fullTitle = glyphs.titleInkFrame
                for (collapsed, hovered) in [(true, false), (false, true), (false, false), (true, true)] {
                    header.configure(title: title, language: language, collapsed: collapsed, hovered: hovered, empty: false)
                    for step in [0.0, 0.11, 0.11] {
                        if step > 0 {
                            clock.advanceTime(by: step)
                            DisclosureMotion.tickAllActiveForTests()
                        }
                        let bitmap = try await fixture.capture(scale: scale)
                        let frame = fixture.host.convert(glyphs.bounds, from: glyphs)
                        let pixels = try XCTUnwrap(inkBounds(bitmap, x: frame.minX..<(frame.minX + fullTitle.width)))
                        XCTAssertEqual(glyphs.bounds.width, width, accuracy: 0.01, "\(title), collapsed=\(collapsed), hover=\(hovered), step=\(step)")
                        XCTAssertEqual(glyphs.titleInkFrame, fullTitle, "Title must retain all glyphs, including its final letter")
                        XCTAssertEqual(pixels.width, fullTitle.width, accuracy: 0.5 / scale)
                        XCTAssertEqual(pixels.midY, 15, accuracy: 0.5 / scale)
                        if collapsed || hovered || glyphs.disclosureProgress < 1 {
                            let arrow = try XCTUnwrap(inkBounds(bitmap, x: (frame.minX + glyphs.symbolInkFrame.minX)..<(frame.minX + glyphs.symbolInkFrame.maxX)))
                            XCTAssertEqual(arrow.midY, pixels.midY, accuracy: 0.5 / scale,
                                           "\(title), collapsed=\(collapsed), hovered=\(hovered), step=\(step), progress=\(glyphs.disclosureProgress), scale=\(scale), arrow=\(arrow), pixels=\(pixels)")
                        }
                    }
                }
            }
        }
    }

    private func inkBounds(_ image: NSBitmapImageRep, x: Range<CGFloat>, y: Range<CGFloat>? = nil) -> CGRect? {
        guard let buf = FastPixelBuffer(image) else { return nil }
        let scale = CGFloat(buf.width) / image.size.width
        var left = buf.width, right = -1, top = buf.height, bottom = -1
        let rows = y.map { max(0, Int(($0.lowerBound * scale).rounded(.up)))..<min(buf.height, Int(($0.upperBound * scale).rounded(.down))) } ?? 0..<buf.height
        let cols = max(0, Int((x.lowerBound * scale).rounded(.up)))..<min(buf.width, Int((x.upperBound * scale).rounded(.down)))
        for row in rows {
            for column in cols {
                let c = buf.rgba(x: column, y: row)
                guard c.a * (1 - max(c.r, c.g, c.b)) > 0.2 else { continue }
                left = min(left, column); right = max(right, column)
                top = min(top, row); bottom = max(bottom, row)
            }
        }
        guard right >= left else { return nil }
        return CGRect(x: CGFloat(left) / scale, y: CGFloat(top) / scale,
                      width: CGFloat(right - left + 1) / scale, height: CGFloat(bottom - top + 1) / scale)
    }

    func testRealGroupHeaderWholeTitleAndChevronShareInkAxis() async throws {
        let saved = DotistDesign.fontPreferences
        defer { DotistDesign.fontPreferences = saved }
        let serifs = TestMatrix.exhaustive ? ["newsreader", "source-serif-4", "system"] : ["newsreader", "system"]
        let cases: [(String, String)] = TestMatrix.exhaustive
            ? [("life", "en"), ("work", "en"), ("All", "en"), ("Life gyp", "en"), ("生活", "zh-CN"), ("工作 Work", "zh-CN"), ("全部", "zh-TW")]
            : [("life", "en"), ("Life gyp", "en"), ("工作 Work", "zh-CN")]
        let scales: [CGFloat] = TestMatrix.exhaustive ? [1, 2] : [2]
        let header = GroupCollapseHeaderView(title: "life", language: "en", collapsed: false, hovered: false, toggle: {})
        let fixture = NativeRenderingFixture(header, size: CGSize(width: 320, height: 30), appearance: .aqua, backgroundColor: .white)
        defer { fixture.close() }
        for serif in serifs {
            DotistDesign.fontPreferences = .init(serifLatin: serif)
            for (title, language) in cases {
                for (collapsed, hovered) in [(false, false), (false, true), (true, false)] {
                    header.configure(title: title, language: language, collapsed: collapsed, hovered: hovered, empty: false)
                    let glyphs = header.inkView
                    XCTAssertTrue(glyphs.window === fixture.window)
                    XCTAssertNil(glyphs.hitTest(.zero), "Native label must leave the collapse header interactive")
                    for scale in scales {
                        let image = try await fixture.capture(scale: scale)
                        let frame = fixture.host.convert(glyphs.bounds, from: glyphs)
                        let titleRange = (frame.minX + glyphs.titleInkFrame.minX)..<(frame.minX + glyphs.titleInkFrame.maxX)
                        let symbolRange = (frame.minX + glyphs.symbolInkFrame.minX)..<(frame.minX + glyphs.symbolInkFrame.maxX)
                        let titleInk = try XCTUnwrap(inkBounds(image, x: titleRange), "Window capture must contain the entire title: \(title)")
                        let message = "\(serif), \(title), \(language), collapsed=\(collapsed), hovered=\(hovered), bitmap=\(scale)x"
                        XCTAssertEqual(titleInk.width, glyphs.titleInkFrame.width, accuracy: 1 / scale, message)
                        XCTAssertEqual(titleInk.height, glyphs.titleInkFrame.height, accuracy: 1 / scale, message)
                        XCTAssertEqual(titleInk.midY, 15, accuracy: 0.5 / scale, message)
                        if collapsed || hovered {
                            let symbolInk = try XCTUnwrap(inkBounds(image, x: symbolRange), "Missing disclosure glyph: \(message)")
                            XCTAssertEqual(symbolInk.midY, titleInk.midY, accuracy: 0.5 / scale, message)
                        } else {
                            XCTAssertNil(inkBounds(image, x: symbolRange), "Expanded, unhovered glyph remains hidden: \(message)")
                        }
                    }
                }
            }
        }
    }

    func testLongMixedTitleRemainsSingleLineAndKeepsDisclosureVisible() async throws {
        let header = GroupCollapseHeaderView(
            title: "Vie et travail Projects gyp — a deliberately long group title",
            language: "fr",
            collapsed: true,
            hovered: true,
            toggle: {}
        )
        let fixture = NativeRenderingFixture(header, size: CGSize(width: 160, height: 30), appearance: .aqua, backgroundColor: .white)
        defer { fixture.close() }
        let glyphs = header.inkView
        for scale: CGFloat in [1, 2] {
            let image = try await fixture.capture(scale: scale)
            let frame = fixture.host.convert(glyphs.bounds, from: glyphs)
            XCTAssertLessThanOrEqual(frame.maxX, 132.5, "Preserve the header's 28pt trailing reserve for the 22pt add button and 6pt gap")
            let title = try XCTUnwrap(inkBounds(image, x: frame.minX..<(frame.minX + glyphs.titleInkFrame.maxX)))
            let symbol = try XCTUnwrap(inkBounds(image, x: (frame.minX + glyphs.symbolInkFrame.minX)..<(frame.minX + glyphs.symbolInkFrame.maxX)))
            XCTAssertEqual(title.midY, symbol.midY, accuracy: 0.5 / scale)
            XCTAssertLessThan(title.height, 30)
        }
    }
}
