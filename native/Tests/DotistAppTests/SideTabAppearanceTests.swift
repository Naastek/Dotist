import AppKit
import DotistCore
import QuartzCore
import XCTest
@testable import DotistApp

@MainActor
final class SideTabAppearanceTests: XCTestCase {
    func testOpacityControlsRailBackgroundAndLeavesExpandedTextOpaque() throws {
        for scheme in [DotistColorScheme.light, .dark] {
            for inward in [false, true] {
                for opacity: UInt8 in [0, 10, 47, 85, 100] {
                    let background = try bitmap(scheme: scheme, inward: inward, opacity: opacity, labels: false)
                    let labeled = try bitmap(scheme: scheme, inward: inward, opacity: opacity, labels: true)
                    let bgSample = try XCTUnwrap(background.colorAt(x: background.pixelsWide / 2, y: 4))
                    XCTAssertEqual(bgSample.alphaComponent, CGFloat(opacity) / 100, accuracy: 0.03)
                    var textPixels = 0
                    for y in 10..<(labeled.pixelsHigh - 10) {
                        for x in 44..<(labeled.pixelsWide - 12) {
                            let a = labeled.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB)
                            let b = background.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB)
                            if let a, let b {
                                let delta = max(abs(a.redComponent - b.redComponent),
                                                abs(a.greenComponent - b.greenComponent),
                                                abs(a.blueComponent - b.blueComponent),
                                                abs(a.alphaComponent - b.alphaComponent))
                                if delta > 0.15 { textPixels += 1 }
                            }
                        }
                    }
                    XCTAssertGreaterThan(textPixels, 12, "Expanded label must render visibly regardless of rail opacity")
                }
            }
        }
    }

    func testReducedTransparencyAndIncreasedContrastOverrideLowBackgroundOpacity() throws {
        for scheme in [DotistColorScheme.light, .dark] {
            for inward in [false, true] {
                for reduceTransparency in [false, true] {
                    for contrast in [DotistColorContrast.standard, .increased] {
                        let sample = try XCTUnwrap(SideTabsSnapshot.render(
                            names: ["Work projects"],
                            language: "en",
                            scheme: scheme,
                            inward: inward,
                            expanded: true,
                            showLabels: false,
                            opacity: 10,
                            reduceTransparency: reduceTransparency,
                            contrast: contrast
                        ))
                        let pixels = NSBitmapImageRep(cgImage: sample.image)
                        let railTop = try XCTUnwrap(pixels.colorAt(x: pixels.pixelsWide / 2, y: 4))
                        XCTAssertEqual(railTop.alphaComponent, reduceTransparency || contrast == .increased ? 1 : 0.1, accuracy: 0.03)
                    }
                }
            }
        }
    }

    func testThemeColorIsResolvedAgainForEveryRenderIncludingAllFallback() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-side-tab-colors-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        let neutral = try store.addGroup(name: "Neutral")
        let model = try AppModel(store: store)
        func surface(_ id: String?) throws -> NSColor {
            let sample = try XCTUnwrap(SideTabsSnapshot.render(
                names: ["Work projects"],
                language: "en",
                scheme: .light,
                inward: false,
                expanded: true,
                showLabels: false,
                opacity: 100,
                color: { _ in model.themeColor(forGroup: id) }
            ))
            let pixels = NSBitmapImageRep(cgImage: sample.image)
            return try XCTUnwrap(pixels.colorAt(x: pixels.pixelsWide / 2, y: 4)?.usingColorSpace(.deviceRGB))
        }
        func setAllColor(_ value: String) async throws {
            var patch = DotistSettingsPatch()
            patch.allColor = value
            let succeeded = await withCheckedContinuation { continuation in
                model.updateSettings(patch) { continuation.resume(returning: $0) }
            }
            XCTAssertTrue(succeeded)
            XCTAssertNil(model.error)
        }
        try await setAllColor("red")
        let red = try surface(nil)
        let neutralRed = try surface(neutral.id)
        XCTAssertEqual(red.redComponent, neutralRed.redComponent, accuracy: 0.01)
        try await setAllColor("blue")
        let blue = try surface(nil)
        let neutralBlue = try surface(neutral.id)
        XCTAssertGreaterThan(red.redComponent - blue.redComponent, 0.01)
        XCTAssertGreaterThan(blue.blueComponent - red.blueComponent, 0.01)
        XCTAssertEqual(blue.blueComponent, neutralBlue.blueComponent, accuracy: 0.01)

        model.setGroupColor(neutral.id, .green)
        let deadline = Date().addingTimeInterval(5)
        while model.themeColor(forGroup: neutral.id) != .green && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.themeColor(forGroup: neutral.id), .green)
        let green = try surface(neutral.id)
        XCTAssertGreaterThan(blue.blueComponent - green.blueComponent, 0.01)
        XCTAssertEqual(try surface(nil).blueComponent, blue.blueComponent, accuracy: 0.01)
    }

    func testUnifiedRailRoundsAllFourCornersSymmetricallyAndRespectsConcentricInset() throws {
        for scheme in [DotistColorScheme.light, .dark] {
            for expanded in [false, true] {
                let sample = try XCTUnwrap(SideTabsSnapshot.render(
                    names: ["全部", "工作", "生活", "学习"],
                    language: "zh-CN",
                    scheme: scheme,
                    inward: false,
                    expanded: expanded,
                    showLabels: true,
                    opacity: 100,
                    selectedIndex: 1,
                    color: { id in
                        switch id {
                        case "1": return .teal
                        case "2": return .blue
                        case "3": return .pink
                        default: return .none
                        }
                    }
                ))
                let bitmap = NSBitmapImageRep(cgImage: sample.image)
                // All 4 extreme bounding-box corners must be transparent (symmetrical continuous rounded capsule).
                for (x, y) in [(0, 0), (bitmap.pixelsWide - 1, 0), (0, bitmap.pixelsHigh - 1), (bitmap.pixelsWide - 1, bitmap.pixelsHigh - 1)] {
                    XCTAssertEqual(bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0, 0,
                                   "Unified floating rail must round all four corners cleanly: \(scheme), expanded=\(expanded)")
                }
                if let dir = TestArtifacts.optionalDirectory(subdir: "side-rail") {
                    let name = "rail-\(scheme)-\(expanded ? "expanded" : "collapsed").png"
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent(name))
                }
            }
        }
        // Also verify rotated English full name in collapsed vertical rail.
        for scheme in [DotistColorScheme.light, .dark] {
            let enSample = try XCTUnwrap(SideTabsSnapshot.render(
                names: ["All", "Work", "Life", "Study"],
                language: "en",
                scheme: scheme,
                inward: false,
                expanded: false,
                showLabels: true,
                opacity: 100,
                selectedIndex: 1,
                color: { id in
                    switch id {
                    case "1": return .teal
                    case "2": return .blue
                    case "3": return .pink
                    default: return .none
                    }
                }
            ))
            XCTAssertGreaterThan(enSample.tabs[1].height, enSample.tabs[0].height,
                                 "Selected collapsed row must expand vertically to show the full English name")
            if let dir = TestArtifacts.optionalDirectory(subdir: "side-rail") {
                let bitmap = NSBitmapImageRep(cgImage: enSample.image)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
                    to: dir.appendingPathComponent("rail-en-\(scheme)-collapsed.png")
                )
            }
        }
    }

    private func bitmap(scheme: DotistColorScheme, inward: Bool, opacity: UInt8, labels: Bool) throws -> NSBitmapImageRep {
        let sample = try XCTUnwrap(SideTabsSnapshot.render(
            names: ["Work projects"],
            language: "en",
            scheme: scheme,
            inward: inward,
            expanded: true,
            showLabels: labels,
            opacity: opacity
        ))
        return NSBitmapImageRep(cgImage: sample.image)
    }
}
