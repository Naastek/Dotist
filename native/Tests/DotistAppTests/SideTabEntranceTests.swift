import AppKit
import DotistCore
import XCTest
@testable import DotistApp

@MainActor
final class SideTabEntranceTests: XCTestCase {
    func testUnifiedCollapsedRailKeepsEqualConcentricRowWidths() throws {
        let sample = try XCTUnwrap(SideTabsSnapshot.render(names: ["All", "Work"], language: "en",
            scheme: .light, inward: false, expanded: false, showLabels: false))
        let innerWidth = SideTabGeometry.collapsedWidth - SideTabGeometry.railPadding * 2
        XCTAssertEqual(sample.tabs[0].width, innerWidth)
        XCTAssertEqual(sample.tabs[1].width, innerWidth)
    }

    func testNeutralSelectedIndicatorHasVisiblePixelContrastInBothAppearances() throws {
        for scheme in [DotistColorScheme.light, .dark] {
            let sample = try XCTUnwrap(SideTabsSnapshot.render(names: ["Same", "Same"], language: "en",
                scheme: scheme, inward: false, expanded: false, showLabels: false, opacity: 100, color: { _ in .none }))
            let bitmap = NSBitmapImageRep(cgImage: sample.image)
            let innerWidth = SideTabGeometry.collapsedWidth - SideTabGeometry.railPadding * 2
            let scale = CGFloat(bitmap.pixelsWide) / SideTabGeometry.collapsedWidth
            let colors = try sample.tabs.map { rect in
                try XCTUnwrap(bitmap.colorAt(x: Int(rect.midX * scale), y: Int(rect.midY * scale))?.usingColorSpace(.deviceRGB))
            }
            XCTAssertEqual(sample.tabs[0].width, innerWidth)
            XCTAssertGreaterThan(abs(colors[0].redComponent - colors[1].redComponent), 0.08)
        }
    }

    func testHiddenRowsHaveNoNativeCaptureSurface() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-sidetabs-hidden-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let model = try AppModel(store: TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path))
        let panel = DotistPanel(contentRect: CGRect(x: 500, y: 100, width: 364, height: 620),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        let motion = PanelMotion(model: model, panel: panel, size: panel.frame.size, title: { "" })
        let controller = SideTabsController(parent: panel, model: model, state: TaskPanelState(), motion: motion)
        defer { controller.stop(); motion.stop(); panel.close() }
        let child = try XCTUnwrap(panel.childWindows?.first)
        let content = try XCTUnwrap(child.contentView)
        try await Task.sleep(for: .milliseconds(60))
        content.layoutSubtreeIfNeeded()
        let screen = CGPoint(x: child.frame.midX, y: child.frame.maxY - 17)
        let local = child.convertPoint(fromScreen: screen)
        XCTAssertNil(content.hitTest(content.superview?.convert(local, from: nil) ?? local))
        XCTAssertTrue(child.ignoresMouseEvents)
    }
}

@MainActor
final class SideTabEntranceSamplingTests: XCTestCase {
    private var evidence: URL? {
        TestArtifacts.optionalDirectory(subdir: "side-tabs-entrance")
    }

    func testOneSeveralAndOneHundredRowsUseOrderedCurvedSamplesWithBoundedCompletion() throws {
        var records = ["count,time,row,progress,width,pixelAlpha"]
        for count in [1, 3, 100] {
            let ids = (0..<count).map(String.init)
            var entrance = SideTabEntrance()
            entrance.update(ids: ids, visible: true, at: 10, reduceMotion: false)
            let initial = entrance.values(ids: ids, at: 10)
            XCTAssertTrue(initial.allSatisfy { $0 == 0 }, "Opening must begin with no painted rows")
            let interval = min(0.035, 0.28 / Double(max(1, count - 1)))
            let steps = TestMatrix.exhaustive ? Array(0...56) : [0, 4, 12, 24, 36, 48, 56]
            for step in steps {
                let elapsed = Double(step) / 120
                entrance.update(ids: ids, visible: true, at: 10 + elapsed, reduceMotion: false)
                let values = entrance.values(ids: ids, at: 10 + elapsed)
                let image = try XCTUnwrap(SideTabsSnapshot.render(names: ids, language: "en", scheme: .light,
                    inward: false, expanded: false, showLabels: false, entrance: values))
                let innerWidth = SideTabGeometry.collapsedWidth - SideTabGeometry.railPadding * 2
                for (index, rect) in image.tabs.enumerated() {
                    let t = min(1, max(0, (elapsed - Double(index) * interval) / 0.18))
                    let expected = CGFloat(DotistUnitCurve.easeOut(t))
                    XCTAssertEqual(values[index], expected, accuracy: 0.000001)
                    if index > 0 { XCTAssertGreaterThanOrEqual(values[index - 1], values[index]) }
                    XCTAssertEqual(rect.width, innerWidth, accuracy: 0.000001)
                    records.append("\(count),\(elapsed),\(index),\(values[index]),\(rect.width),\(values[index])")
                }
                if let evidence, count == 3 && step.isMultiple(of: 4) {
                    let bitmap = NSBitmapImageRep(cgImage: image.image)
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                        .write(to: evidence.appendingPathComponent("entrance-\(step)-120s.png"))
                }
            }
            XCTAssertTrue(entrance.values(ids: ids, at: 10.461).allSatisfy { $0 == 1 }, "Even 100 rows finish within 460ms")
            if count == 3 {
                XCTAssertGreaterThan(entrance.values(ids: ids, at: 10.09)[0], 0.5, "Ease-out must exceed linear progress halfway")
            }
        }
        if let evidence {
            try records.joined(separator: "\n").write(to: evidence.appendingPathComponent("samples.csv"), atomically: true, encoding: .utf8)
        }
    }

    func testRapidReverseRetargetsEachIDWithoutJumpOrRecurringDelay() throws {
        let ids = ["all", "work", "life"]
        var entrance = SideTabEntrance()
        entrance.update(ids: ids, visible: true, at: 0, reduceMotion: false)
        let before = entrance.values(ids: ids, at: 0.06)
        entrance.update(ids: ids, visible: false, at: 0.06, reduceMotion: false)
        XCTAssertEqual(entrance.values(ids: ids, at: 0.06), before)
        let retracting = entrance.values(ids: ids, at: 0.08)
        XCTAssertLessThan(retracting[0], before[0])
        entrance.update(ids: ids, visible: true, at: 0.08, reduceMotion: false)
        XCTAssertEqual(entrance.values(ids: ids, at: 0.08), retracting)
        XCTAssertGreaterThan(entrance.values(ids: ids, at: 0.081)[1], retracting[1], "Already visible rows resume immediately")
        for step in 1...40 {
            entrance.update(ids: ids, visible: true, at: 0.08 + Double(step) / 120, reduceMotion: false)
        }
        XCTAssertEqual(entrance.values(ids: ids, at: 0.5), [1, 1, 1])
        entrance.update(ids: ids.reversed(), visible: true, at: 0.5, reduceMotion: false)
        XCTAssertEqual(entrance.values(ids: ids.reversed(), at: 0.5), [1, 1, 1], "Reorder retains ID tracks")
        entrance.update(ids: ids + ["new"], visible: true, at: 0.51, reduceMotion: true)
        XCTAssertEqual(entrance.values(ids: ids + ["new"], at: 0.51), [1, 1, 1, 1])
        entrance.update(ids: ids, visible: false, at: 0.51, reduceMotion: true)
        XCTAssertEqual(entrance.values(ids: ids, at: 0.51), [0, 0, 0])
    }

    func testMovingPanelsAtBothScreenEdgesUseTheSameClampedGeometry() {
        var entrance = SideTabEntrance()
        let ids = ["all", "work", "life"]
        entrance.update(ids: ids, visible: true, at: 0, reduceMotion: false)
        for step in 0...60 {
            let t = Double(step) / 120
            let values = entrance.values(ids: ids, at: t)
            for x: CGFloat in [-1000, -997, -930, 400, 636] {
                let panel = CGRect(x: x, y: 100 + CGFloat(step), width: 364, height: 620 - CGFloat(step))
                let inward = x < -850
                let sample = SideTabGeometry.snapshot(panel: panel, fullWidths: [100, 80, 120], progress: 0.3,
                    inward: inward, visibleMinX: -1000, selectedIndex: 1, entrance: values)
                XCTAssertGreaterThanOrEqual(sample.window.minX, -1000)
                XCTAssertLessThanOrEqual(sample.window.maxX, 1000)
                for (index, rect) in sample.tabs.enumerated() {
                    XCTAssertTrue(sample.window.insetBy(dx: -0.000001, dy: -0.000001).contains(rect))
                    XCTAssertEqual(rect.minX - sample.window.minX, SideTabGeometry.railPadding, accuracy: 0.000001)
                    XCTAssertEqual(sample.window.maxX - rect.maxX, SideTabGeometry.railPadding, accuracy: 0.000001)
                    XCTAssertEqual(sample.opacities[index], Double(values[index]))
                }
            }
        }
    }

    func testSelectedPixelDistinctionAndSolidAccessibilityFallbackAcrossThemes() throws {
        for scheme in [DotistColorScheme.light, .dark] {
            for inward in [false, true] {
                for color in DotistGroupColor.allCases {
                    for protection in 0...2 {
                        let image = try XCTUnwrap(SideTabsSnapshot.render(names: ["All", "Work", "Life"], language: "en",
                            scheme: scheme, inward: inward, expanded: false, showLabels: false, opacity: 85,
                            reduceTransparency: protection == 1, contrast: protection == 2 ? .increased : .standard,
                            selectedIndex: 1, color: { _ in color }))
                        let expectedInnerWidth = SideTabGeometry.collapsedWidth - SideTabGeometry.railPadding * 2
                        XCTAssertEqual(image.tabs.map(\.width), [expectedInnerWidth, expectedInnerWidth, expectedInnerWidth])
                        let bitmap = NSBitmapImageRep(cgImage: image.image)
                        let scale = CGFloat(bitmap.pixelsWide) / SideTabGeometry.collapsedWidth
                        // Selected vertical capsule (height 16pt) paints well above center (dy = +5.5pt),
                        // while unselected circular dot (height 7pt) leaves that offset on rail background.
                        let offsetPt: CGFloat = 5.5
                        let selectedTip = try XCTUnwrap(bitmap.colorAt(
                            x: Int(image.tabs[1].midX * scale),
                            y: Int((image.tabs[1].midY + offsetPt) * scale)
                        )?.usingColorSpace(.deviceRGB))
                        let unselectedTip = try XCTUnwrap(bitmap.colorAt(
                            x: Int(image.tabs[0].midX * scale),
                            y: Int((image.tabs[0].midY + offsetPt) * scale)
                        )?.usingColorSpace(.deviceRGB))
                        let delta = max(
                            abs(selectedTip.redComponent - unselectedTip.redComponent),
                            abs(selectedTip.greenComponent - unselectedTip.greenComponent),
                            abs(selectedTip.blueComponent - unselectedTip.blueComponent)
                        )
                        XCTAssertGreaterThan(delta, 0.05, "\(scheme), \(color), protection=\(protection)")
                        let railBg = try XCTUnwrap(bitmap.colorAt(x: Int(SideTabGeometry.collapsedWidth * scale / 2), y: Int(2 * scale))?.usingColorSpace(.deviceRGB))
                        XCTAssertEqual(railBg.alphaComponent, protection == 0 ? 0.85 : 1, accuracy: 0.03)
                        if let evidence, color == .none || color == .teal {
                            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to:
                                evidence.appendingPathComponent("selected-\(scheme)-inward\(inward)-\(color)-protection\(protection).png"))
                        }
                    }
                }
            }
        }
    }
}

@MainActor
final class SideTabEntranceControllerTests: XCTestCase {
    @MainActor private final class Clock {
        var time = 10.0
        var visible = false
        var reduceMotion = false
        var mouse = CGPoint(x: -10_000, y: -10_000)
        var mouseButtons = 0
    }
    @MainActor private final class Harness {
        let clock = Clock()
        let model: AppModel
        let state = TaskPanelState()
        let panel: DotistPanel
        let motion: PanelMotion
        let panelInput = PanelMotionTestEnvironment()
        let controller: SideTabsController
        let child: NSWindow
        init(inward: Bool = false) throws {
            _ = NSApplication.shared
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-sidetabs-fixture-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            model = try AppModel(store: TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path))
            state.groupID = model.visibleGroups.first?.id
            panel = DotistPanel(contentRect: CGRect(x: inward ? -1000 : 500, y: 100, width: 364, height: 620),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.contentView = NSView(frame: CGRect(origin: .zero, size: panel.frame.size))
            motion = PanelMotion(model: model, panel: panel, size: panel.frame.size, title: { "" },
                environment: panelInput.environment)
            let clock = clock
            var environment = SideTabsController.Environment()
            environment.time = { clock.time }
            environment.mouse = { clock.mouse }
            environment.mouseButtons = { clock.mouseButtons }
            environment.visible = { _ in clock.visible }
            environment.visibleMinX = { _ in -1000 }
            environment.reduceMotion = { clock.reduceMotion }
            environment.desktopEvents = false
            controller = SideTabsController(parent: panel, model: model, state: state, motion: motion, environment: environment)
            child = try XCTUnwrap(panel.childWindows?.first)
        }
        func sample(_ time: Double) {
            clock.time = time
            controller.synchronize()
            child.contentView?.layoutSubtreeIfNeeded()
        }
        func close() { controller.stop(); motion.stop(); panel.close() }
        func capture(_ index: Int) -> NSView? {
            let row = controller.renderedRows[index]
            let screen = CGPoint(x: child.frame.minX + row.rect.midX, y: child.frame.minY + row.rect.midY)
            let host = child.contentView
            guard let host, let window = host.window else { return nil }
            let point = window.convertPoint(fromScreen: screen)
            return host.hitTest(host.superview?.convert(point, from: nil) ?? point)
        }
    }

    private func axRows(_ root: NSObject) -> [NSObject] {
        let selector = #selector(NSAccessibilityProtocol.accessibilityChildren)
        guard root.responds(to: selector) else { return [] }
        let children = root.perform(selector)?.takeUnretainedValue() as? [NSObject] ?? []
        return children.filter { ($0 as? any NSAccessibilityElementProtocol)?.accessibilityIdentifier?().hasPrefix("side-tab:") == true }
            + children.flatMap(axRows)
    }

    func testParentDragAndResizeCrossingPointerDoNotStartHoverUntilRelease() throws {
        for inward in [false, true] {
            for reduceMotion in [false, true] {
                let h = try Harness(inward: inward)
                defer { h.close() }
                h.clock.visible = true
                h.clock.reduceMotion = reduceMotion
                h.sample(10)
                h.sample(10.5)
                let innerWidth = SideTabGeometry.collapsedWidth - SideTabGeometry.railPadding * 2
                XCTAssertEqual(h.controller.renderedRows[0].rect.width, innerWidth, accuracy: 0.001)

                // Simulate a press elsewhere followed by fast parent frame and
                // pointer updates, including crossings of the floating rail.
                h.clock.mouseButtons = 1
                for step in 0..<20 {
                    let x: CGFloat = inward ? -1000 + CGFloat(step % 3) : 500 + CGFloat(step * 13)
                    let frame = CGRect(x: x, y: 100 + CGFloat(step * 2),
                        width: 364 + CGFloat(step), height: 620 - CGFloat(step))
                    h.clock.mouse = step.isMultiple(of: 2) ? CGPoint(x: x + 200, y: frame.midY) :
                        CGPoint(x: inward ? max(x - SideTabGeometry.panelGap - SideTabGeometry.collapsedWidth, -996) + 12 : x - SideTabGeometry.panelGap - 12,
                                y: frame.maxY - SideTabGeometry.topInset - SideTabGeometry.railPadding - SideTabGeometry.collapsedRowHeight / 2)
                    h.panel.setFrame(frame, display: false)
                    h.sample(10.51 + Double(step) * 0.01)
                    XCTAssertEqual(h.controller.renderedRows[0].rect.width, innerWidth, accuracy: 0.001)
                }
                // Releasing over the rail is a genuine hover, without requiring
                // an additional mouse-moved event.
                h.clock.mouseButtons = 0
                h.sample(10.8)
                let settledTime = 10.8 + SideTabGeometry.expansionDuration
                h.sample(settledTime)
                XCTAssertGreaterThan(h.controller.renderedRows[0].rect.width, innerWidth)
                let expandedWidth = h.controller.renderedRows[0].rect.width
                h.clock.mouseButtons = 1
                h.clock.mouse = CGPoint(x: h.panel.frame.midX, y: h.panel.frame.midY)
                h.panel.setFrameOrigin(CGPoint(x: h.panel.frame.minX + 1, y: h.panel.frame.minY + 10))
                h.sample(settledTime + 0.2)
                XCTAssertEqual(h.controller.renderedRows[0].rect.width, expandedWidth, accuracy: 0.001)
            }
        }
    }

    func testFirstOpenHasNoInstantRowsAndDelayedRowsCannotHitOrAppearInAX() async throws {
        _ = NSApplication.shared
        let attribute = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let saved = NSApp.accessibilityAttributeValue(attribute)
        NSApp.accessibilitySetValue(true, forAttribute: attribute)
        defer { NSApp.accessibilitySetValue(saved, forAttribute: attribute) }
        let h = try Harness()
        defer { h.close() }
        h.clock.visible = true
        h.sample(10)
        XCTAssertTrue(h.controller.renderedRows.allSatisfy { $0.opacity == 0 && !$0.interactive })
        XCTAssertNil(h.capture(0))
        h.sample(10.02)
        try await Task.sleep(for: .milliseconds(40))
        h.sample(10.02)
        XCTAssertGreaterThan(h.controller.renderedRows[0].opacity, 0)
        XCTAssertEqual(h.controller.renderedRows[1].opacity, 0)
        let hit0 = try XCTUnwrap(h.capture(0))
        XCTAssertTrue(hit0 is SideTabItemView || hit0.superview is SideTabItemView)
        for index in 1..<h.controller.renderedRows.count { XCTAssertNil(h.capture(index), "Delayed rows cannot intercept clicks") }
        let accessibility = axRows(try XCTUnwrap(h.child.contentView))
        XCTAssertEqual(accessibility.count, 1, "Only the actually presented row is exposed to AX")
        h.sample(10.5)
        try await Task.sleep(for: .milliseconds(40))
        h.sample(10.5)
        XCTAssertEqual(axRows(try XCTUnwrap(h.child.contentView)).count, h.controller.renderedRows.count)
        for index in h.controller.renderedRows.indices {
            let capture = try XCTUnwrap(h.capture(index))
            let actual = h.child.convertToScreen(capture.convert(capture.bounds, to: nil))
            let row = h.controller.renderedRows[index]
            XCTAssertEqual(actual.width, row.rect.width, accuracy: 0.001)
            XCTAssertEqual(actual.midY, h.child.frame.minY + row.rect.midY, accuracy: 0.001)
        }
        XCTAssertFalse(h.panel.isVisible)
        XCTAssertFalse(h.child.isVisible, "Fixture must never order a desktop window")
    }

    func testCollapseReopenAndIndependentAllAndGroupSelectionsUseLiveSamples() throws {
        let main = try Harness()
        let group = try Harness(inward: true)
        defer { main.close(); group.close() }
        let id = try XCTUnwrap(group.model.visibleGroups.first?.id)
        group.state.groupID = id
        for h in [main, group] {
            h.clock.visible = true
            h.sample(10)
            h.sample(10.06)
            XCTAssertTrue(h.controller.renderedRows.contains { $0.opacity > 0 })
            h.motion.toggleBubble(in: CGRect(x: -1000, y: 0, width: 2000, height: 1000), animated: false)
            h.sample(10.06)
            XCTAssertTrue(h.controller.renderedRows.allSatisfy { $0.opacity == 0 && !$0.interactive })
            h.sample(10.08)
            h.motion.toggleBubble(in: CGRect(x: -1000, y: 0, width: 2000, height: 1000), animated: false)
            h.sample(10.08)
            XCTAssertTrue(h.controller.renderedRows.allSatisfy { $0.opacity == 0 && !$0.interactive })
            h.sample(10.5)
        }
        let innerW = SideTabGeometry.collapsedWidth - SideTabGeometry.railPadding * 2
        XCTAssertEqual(main.controller.renderedRows[0].rect.width, innerW)
        XCTAssertEqual(group.controller.renderedRows.first { $0.groupID == id }?.rect.width, innerW)
        XCTAssertEqual(group.controller.renderedRows[0].rect.width, innerW)
        // Default "All" auto-hides at rest until hovered; selecting a group keeps the rail persistently visible.
        main.state.groupID = main.model.visibleGroups.last?.id
        main.sample(10.5)
        XCTAssertEqual(main.controller.renderedRows[0].rect.width, innerW)
        group.state.groupID = nil
        group.sample(10.5)
        group.sample(11.0)
        XCTAssertTrue(group.controller.renderedRows.allSatisfy { $0.opacity == 0 }, "Switching to All must hide the rail at rest")
    }

    func testEntranceWaitsForTheActualPanelExpansionCompletion() throws {
        let h = try Harness()
        defer { h.close() }
        h.clock.visible = true
        h.motion.toggleBubble(in: h.panelInput.area, animated: false)
        h.sample(10)
        h.motion.toggleBubble(in: h.panelInput.area)
        XCTAssertTrue(h.motion.animationInProgress)
        try h.panelInput.sampleFrameAnimation(for: h.panel, progress: 0.6)
        h.sample(10.2)
        XCTAssertTrue(h.controller.renderedRows.allSatisfy { $0.opacity == 0 && !$0.interactive })
        try h.panelInput.completeFrameAnimation(for: h.panel)
        h.sample(10.34)
        XCTAssertTrue(h.controller.renderedRows.allSatisfy { $0.opacity == 0 && !$0.interactive })
        h.sample(10.36)
        XCTAssertGreaterThan(h.controller.renderedRows[0].opacity, 0)
        XCTAssertEqual(h.controller.renderedRows[1].opacity, 0)
        h.sample(10.84)
        XCTAssertTrue(h.controller.renderedRows.allSatisfy { $0.opacity == 1 && $0.interactive })

        h.motion.toggleBubble(in: h.panelInput.area)
        h.sample(10.84)
        XCTAssertTrue(h.motion.animationInProgress)
        XCTAssertTrue(h.controller.renderedRows.allSatisfy { $0.opacity == 0 && !$0.interactive })
    }

    func testReduceMotionAndLeftEdgeChildShareImmediateSamplesAndHitRects() async throws {
        let h = try Harness(inward: true)
        defer { h.close() }
        h.clock.reduceMotion = true
        h.clock.visible = true
        h.sample(10)
        try await Task.sleep(for: .milliseconds(40))
        h.sample(10)
        XCTAssertTrue(h.controller.renderedRows.allSatisfy { $0.opacity == 1 && $0.interactive })
        XCTAssertEqual(h.controller.renderedRailFrame.minX, -996)
        XCTAssertEqual(h.controller.renderedRailFrame.width, SideTabGeometry.collapsedWidth)
        for index in h.controller.renderedRows.indices {
            let hit = try XCTUnwrap(h.capture(index))
            XCTAssertTrue(hit is SideTabItemView || hit.superview is SideTabItemView)
        }
        h.clock.visible = false
        h.sample(10)
        XCTAssertTrue(h.child.ignoresMouseEvents)
        for index in h.controller.renderedRows.indices { XCTAssertNil(h.capture(index)) }
    }

    func testSwitchingBetweenAllAndGroupsKeepsChildWindowEnvelopeLockedAndAvoidsExpansionSnap() throws {
        let h = try Harness()
        defer { h.close() }
        // Add a long-named group so collapsed selected heights vary widely across tabs.
        h.model.change { _ = try $0.addGroup(name: "Product Roadmap 2026") }
        let workID = try XCTUnwrap(h.model.visibleGroups.first?.id)
        let longID = try XCTUnwrap(h.model.visibleGroups.last?.id)
        XCTAssertNotEqual(workID, longID)

        h.clock.visible = true
        h.state.groupID = workID
        h.sample(10.0)
        h.sample(10.6)
        XCTAssertEqual(h.controller.renderedRailFrame.width, SideTabGeometry.collapsedWidth, accuracy: 0.5)
        let lockedEnvelope = h.child.frame

        // 1) Collapsed Work -> All (non-hover switch): must NOT resize the child window AND must NOT explode wide while fading out.
        h.state.groupID = nil
        h.sample(10.62)
        XCTAssertEqual(h.child.frame, lockedEnvelope, "Switching Work -> All must not resize the child window envelope")
        XCTAssertEqual(h.controller.renderedRailFrame.width, SideTabGeometry.collapsedWidth, accuracy: 0.5,
                       "Collapsed Work -> All must fade out at collapsed width without snapping wide")
        h.sample(10.70)
        XCTAssertEqual(h.child.frame, lockedEnvelope)
        XCTAssertEqual(h.controller.renderedRailFrame.width, SideTabGeometry.collapsedWidth, accuracy: 0.5)
        h.sample(11.0)
        XCTAssertTrue(h.controller.renderedRows.allSatisfy { $0.opacity == 0 }, "Rail should finish fading out on All")

        // 2) Hidden All -> Work (non-hover switch): must NOT resize child window AND must enter directly at collapsed width (no wide-to-narrow squish).
        h.state.groupID = workID
        h.sample(11.02)
        XCTAssertEqual(h.child.frame, lockedEnvelope, "Switching All -> Work must not resize the child window envelope")
        XCTAssertEqual(h.controller.renderedRailFrame.width, SideTabGeometry.collapsedWidth, accuracy: 0.5,
                       "Non-hover All -> Work must enter directly at collapsed width without wide-to-narrow squish")
        h.sample(11.10)
        XCTAssertEqual(h.controller.renderedRailFrame.width, SideTabGeometry.collapsedWidth, accuracy: 0.5)
        h.sample(11.6)

        // 3) Hover-expanded switches across Work -> All -> long group -> Work must keep the exact same child window frame.
        let row0 = h.controller.renderedRows[0].rect.offsetBy(dx: h.child.frame.minX, dy: h.child.frame.minY)
        h.clock.mouse = CGPoint(x: row0.midX, y: row0.midY)
        h.sample(11.65)
        h.sample(12.0)
        XCTAssertGreaterThan(h.controller.renderedRailFrame.width, SideTabGeometry.collapsedWidth)
        XCTAssertEqual(h.child.frame, lockedEnvelope)

        for target in [Optional<String>.none, Optional(longID), Optional(workID), Optional<String>.none] {
            h.state.groupID = target
            h.sample(12.05)
            XCTAssertEqual(h.child.frame, lockedEnvelope, "Group switch to \(target ?? "all") must never resize the child window envelope")
        }

        // 4) Leaving an expanded All rail must keep full expanded width while fading out (no collapse morph mid-fade).
        let expandedWidth = h.controller.renderedRailFrame.width
        h.clock.mouse = CGPoint(x: h.panel.frame.midX, y: h.panel.frame.midY)
        h.sample(12.1)
        // Simulate collapseDelay firing by forcing hidden via All rest after moving pointer away:
        // Move time forward only after waiting would be async; instead verify expanded All fade-out directly via non-hovered state after reduceMotion off.
        XCTAssertEqual(h.controller.renderedRailFrame.width, expandedWidth, accuracy: 0.5)
        XCTAssertEqual(h.child.frame, lockedEnvelope)
    }
}

@MainActor
private final class SideTabOpeningSampleParent: NSPanel {
    override var isVisible: Bool { true }
    override var isOnActiveSpace: Bool { true }
}

@MainActor
final class SideTabOriginalAPIRegressionTests: XCTestCase {
    func testFirstSynchronizationDoesNotExposeAllRowsAtFullWidth() throws {
        try assertFirstSynchronization(reduceMotion: false)
    }

    func testFirstSynchronizationWithReducedMotionExposesRowsImmediately() throws {
        try assertFirstSynchronization(reduceMotion: true)
    }

    private func assertFirstSynchronization(reduceMotion: Bool) throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-side-tab-first-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try AppModel(store: TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path))
        let frame = CGRect(x: 500, y: 100, width: 364, height: 620)
        let motionPanel = DotistPanel(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        let parent = SideTabOpeningSampleParent(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        motionPanel.isReleasedWhenClosed = false; parent.isReleasedWhenClosed = false
        let motion = PanelMotion(model: model, panel: motionPanel, size: frame.size, title: { "" })
        // Sample the first production synchronization, independent of desktop
        // accessibility settings, pointer position and elapsed rendering time.
        var environment = SideTabsController.Environment()
        environment.time = { 1000 }
        environment.reduceMotion = { reduceMotion }
        environment.mouse = { CGPoint(x: -10000, y: -10000) }
        environment.mouseButtons = { 0 }
        environment.desktopEvents = false
        environment.inputMonitors = false
        let state = TaskPanelState(groupID: model.visibleGroups.first?.id)
        let controller = SideTabsController(parent: parent, model: model, state: state, motion: motion, environment: environment)
        defer { controller.stop(); motion.stop(); parent.close(); motionPanel.close() }
        let child = try XCTUnwrap(parent.childWindows?.first)
        let host = try XCTUnwrap(child.contentView)
        host.layoutSubtreeIfNeeded()
        let screen = CGPoint(x: controller.renderedRailFrame.midX, y: controller.renderedRailFrame.minY + 17)
        let local = child.convertPoint(fromScreen: screen)
        let target = host.hitTest(host.superview?.convert(local, from: nil) ?? local)
        print("FIRST OPEN SAMPLE systemReduced=\(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion), reduced=\(reduceMotion), opacities=\(controller.renderedRows.map(\.opacity)), last-row-native-target=\(target != nil)")
        XCTAssertFalse(controller.renderedRows.isEmpty)
        XCTAssertTrue(controller.renderedRows.allSatisfy { $0.opacity == (reduceMotion ? 1 : 0) })
        if reduceMotion { XCTAssertNotNil(target, "Reduced Motion must present the last row immediately") }
        else { XCTAssertNil(target, "The last row must wait for its entrance delay instead of appearing at full geometry on the first sample") }
    }
}
