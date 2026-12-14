import AppKit
import QuartzCore
import DotistCore
import XCTest
@testable import DotistApp

final class SideTabGeometryTests: XCTestCase {
    func testNeighboringRowsHaveTwoPointGapInsideUnifiedRail() {
        let panel = CGRect(x: 500, y: 100, width: 364, height: 620)
        for inward in [false, true] {
            let first = SideTabGeometry.frame(panel: panel, index: 0, width: 120, inward: inward)
            let second = SideTabGeometry.frame(panel: panel, index: 1, width: 120, inward: inward)
            XCTAssertEqual(first.minY - second.maxY, SideTabGeometry.spacing)
        }
    }

    func testWidthsFollowTextAndExpansionAndStrictConcentricRadii() {
        XCTAssertEqual(SideTabGeometry.expandedWidth(textWidth: 10), 88)
        XCTAssertEqual(SideTabGeometry.expandedWidth(textWidth: 82.2), 129)
        XCTAssertEqual(SideTabGeometry.width(expanded: false, fullWidth: 129), SideTabGeometry.collapsedWidth)
        XCTAssertEqual(SideTabGeometry.width(expanded: true, fullWidth: 129), 129)

        let collapsedOuter = SideTabGeometry.outerCornerRadius(for: SideTabGeometry.collapsedWidth, progress: 0)
        let collapsedInner = SideTabGeometry.innerCornerRadius(for: collapsedOuter)
        XCTAssertEqual(collapsedOuter, 14, accuracy: 0.001)
        XCTAssertEqual(collapsedInner, collapsedOuter - SideTabGeometry.railPadding, accuracy: 0.001)

        let expandedOuter = SideTabGeometry.outerCornerRadius(for: 108, progress: 1)
        let expandedInner = SideTabGeometry.innerCornerRadius(for: expandedOuter)
        XCTAssertEqual(expandedOuter, 19, accuracy: 0.001)
        XCTAssertEqual(expandedInner, expandedOuter - SideTabGeometry.railPadding, accuracy: 0.001)
        XCTAssertEqual(expandedInner, SideTabGeometry.height / 2, accuracy: 0.001)

        XCTAssertTrue(SideTabVerticalLayout.isCJK("工作"))
        XCTAssertTrue(SideTabVerticalLayout.isCJK("日本語"))
        XCTAssertFalse(SideTabVerticalLayout.isCJK("Work"))
        XCTAssertFalse(SideTabVerticalLayout.isCJK("Projects 2026"))
        XCTAssertGreaterThan(SideTabVerticalLayout.collapsedHeight(name: "工作", language: "zh-CN", selected: true), SideTabGeometry.collapsedRowHeight)
        XCTAssertGreaterThan(SideTabVerticalLayout.collapsedHeight(name: "Work", language: "en", selected: true), SideTabGeometry.collapsedRowHeight)
        XCTAssertEqual(SideTabVerticalLayout.collapsedHeight(name: "工作", language: "zh-CN", selected: false), SideTabGeometry.collapsedRowHeight)
    }

    func testFloatingRailMaintainsEightPointBreathingGapFromPanelGlassEdge() {
        let panel = CGRect(x: 200, y: 100, width: 364, height: 620)
        let glassEdge = panel.minX + FloatingSurface.expandedOpticalClearance
        for progress: CGFloat in [0, 0.5, 1] {
            let sample = SideTabGeometry.snapshot(panel: panel, fullWidths: [84, 110],
                progress: progress, inward: false, visibleMinX: 0, selectedIndex: 0)
            XCTAssertEqual(glassEdge - sample.window.maxX, SideTabGeometry.panelGap, accuracy: 0.0001)
            for tab in sample.tabs {
                XCTAssertEqual(tab.minX - sample.window.minX, SideTabGeometry.railPadding, accuracy: 0.0001)
                XCTAssertEqual(sample.window.maxX - tab.maxX, SideTabGeometry.railPadding, accuracy: 0.0001)
            }
        }
    }

    func testOneExpansionSampleKeepsUnifiedRailAndRowsSynchronized() {
        let panel = CGRect(x: 500, y: 100, width: 364, height: 620)
        let opticalEdge = panel.minX + FloatingSurface.expandedOpticalClearance
        for inward in [false, true] {
            for step in 0...60 {
                let progress = CGFloat(step) / 60
                let sample = SideTabGeometry.snapshot(panel: panel, fullWidths: [84, 111, 160], progress: progress, inward: inward)
                XCTAssertEqual(sample.textOpacity, Double(progress), accuracy: 0.000001)
                let expectedW = SideTabGeometry.collapsedWidth + (160 - SideTabGeometry.collapsedWidth) * progress
                XCTAssertEqual(sample.window.width, expectedW, accuracy: 0.000001)
                if !inward {
                    XCTAssertEqual(sample.window.maxX, opticalEdge - SideTabGeometry.panelGap, accuracy: 0.000001)
                }
                for tab in sample.tabs {
                    XCTAssertEqual(tab.width, expectedW - SideTabGeometry.railPadding * 2, accuracy: 0.000001)
                    XCTAssertTrue(sample.window.insetBy(dx: -0.0001, dy: -0.0001).contains(tab))
                    XCTAssertLessThanOrEqual(tab.maxY, panel.maxY - SideTabGeometry.topInset)
                }
            }
        }
        XCTAssertEqual(SideTabGeometry.snapshot(panel: panel, fullWidths: [111], progress: -1, inward: false).textOpacity, 0)
        XCTAssertEqual(SideTabGeometry.snapshot(panel: panel, fullWidths: [111], progress: 2, inward: false).textOpacity, 1)
    }

    func testExpansionStartsOnEventFinishesSmoothlyAndReversesWithoutJump() {
        var animation = SideTabExpansion()
        animation.setExpanded(true, at: 10, reduceMotion: false)
        XCTAssertEqual(animation.progress(at: 10), 0)
        XCTAssertGreaterThan(animation.progress(at: 10 + 1.0 / 120), 0)
        XCTAssertEqual(animation.progress(at: 10 + SideTabGeometry.expansionDuration), 1, accuracy: 0.000001)
        let mid = 10 + SideTabGeometry.expansionDuration / 2
        let current = animation.progress(at: mid)
        animation.setExpanded(false, at: mid, reduceMotion: false)
        XCTAssertEqual(animation.progress(at: mid), current, accuracy: 0.000001)
        XCTAssertLessThan(animation.progress(at: mid + 0.01), current)
        XCTAssertEqual(animation.progress(at: mid + SideTabGeometry.expansionDuration), 0, accuracy: 0.000001)
        animation.setExpanded(true, at: 11, reduceMotion: true)
        XCTAssertEqual(animation.progress(at: 11), 1)
        animation.setExpanded(false, at: 11, reduceMotion: true)
        XCTAssertEqual(animation.progress(at: 11), 0)
    }

    func testDirectionUsesExpandedWidthPlusGapAndEightyPointHysteresis() {
        var placement = SideTabPlacement()
        let threshold: CGFloat = 110 + SideTabGeometry.panelGap
        placement.update(availableSpace: threshold, expandedWidth: 110)
        XCTAssertFalse(placement.inward)
        placement.update(availableSpace: threshold - 1, expandedWidth: 110)
        XCTAssertTrue(placement.inward)
        for room: CGFloat in [threshold, threshold - 1, threshold + 1, threshold + 40, threshold + 80] {
            placement.update(availableSpace: room, expandedWidth: 110)
            XCTAssertTrue(placement.inward)
        }
        placement.update(availableSpace: threshold + 81, expandedWidth: 110)
        XCTAssertFalse(placement.inward)
    }

    func testInwardFramesStayWithinScreenBoundsAndOverlayOnlyBelowToolbar() {
        for room: CGFloat in [0, 3, 9, 10, 60] {
            let panel = CGRect(x: -1000 + room, y: 100, width: 364, height: 620)
            for progress: CGFloat in [0, 0.25, 0.5, 1] {
                let sample = SideTabGeometry.snapshot(panel: panel, fullWidths: [84, 120], progress: progress,
                    inward: true, visibleMinX: -1000)
                XCTAssertGreaterThanOrEqual(sample.window.minX, -996)
                XCTAssertLessThanOrEqual(sample.window.maxX, panel.maxX)
                XCTAssertEqual(sample.window.maxY, panel.maxY - SideTabGeometry.topInset)
                for tab in sample.tabs { XCTAssertTrue(sample.window.insetBy(dx: -0.0001, dy: -0.0001).contains(tab)) }
            }
        }
        XCTAssertEqual(SideTabGeometry.childOrder(inward: true, expanded: true, progress: 0), .above)
        XCTAssertEqual(SideTabGeometry.childOrder(inward: true, expanded: false, progress: 0.001), .above)
        XCTAssertEqual(SideTabGeometry.childOrder(inward: true, expanded: false, progress: 0), .below)
        XCTAssertEqual(SideTabGeometry.childOrder(inward: false, expanded: true, progress: 1), .below)
    }

    func testTranslationAndHeightChangesPreserveTopAnchor() {
        let initial = CGRect(x: 500, y: 100, width: 364, height: 620)
        let before = SideTabGeometry.frame(panel: initial, index: 2, width: 100, inward: false)
        let translated = SideTabGeometry.frame(panel: initial.offsetBy(dx: -240, dy: 51), index: 2, width: 100, inward: false)
        XCTAssertEqual(translated, before.offsetBy(dx: -240, dy: 51))
        let resized = CGRect(x: 500, y: 260, width: 480, height: 460)
        XCTAssertEqual(SideTabGeometry.frame(panel: resized, index: 2, width: 100, inward: false), before)
    }

    func testReorderingClampsToVisibleGroupsAndKeepsAllOutsideTheOrder() {
        XCTAssertEqual(SideTabGeometry.destination(source: 0, screenDeltaY: -SideTabGeometry.stride, count: 3), 1)
        XCTAssertEqual(SideTabGeometry.destination(source: 0, screenDeltaY: 1000, count: 3), 0)
        XCTAssertEqual(SideTabGeometry.destination(source: 0, screenDeltaY: -1000, count: 3), 2)
        XCTAssertEqual(SideTabGeometry.reordered(["work", "life", "study"], id: "work", to: 2), ["life", "study", "work"])
        XCTAssertEqual(SideTabGeometry.reordered(["work", "life", "study"], id: "all", to: 2), ["work", "life", "study"])
    }

    @MainActor
    func testCompleteUnifiedRailRendersNamesWhenExpandedAndHidesTextWhenCollapsed() throws {
        let names = ["工作計畫", "Work projects", "Projets de travail"]
        for scheme in [DotistColorScheme.light, .dark] {
            for inward in [false, true] {
                let expanded = try XCTUnwrap(SideTabsSnapshot.render(names: names, language: "fr", scheme: scheme,
                    inward: inward, expanded: true))
                let background = try XCTUnwrap(SideTabsSnapshot.render(names: names, language: "fr", scheme: scheme,
                    inward: inward, expanded: true, showLabels: false))
                let collapsed = try XCTUnwrap(SideTabsSnapshot.render(names: names, language: "fr", scheme: scheme,
                    inward: inward, expanded: false))
                let collapsedBackground = try XCTUnwrap(SideTabsSnapshot.render(names: names, language: "fr", scheme: scheme,
                    inward: inward, expanded: false, showLabels: false))
                let pixels = NSBitmapImageRep(cgImage: expanded.image)
                let paper = NSBitmapImageRep(cgImage: background.image)
                let scale = CGFloat(pixels.pixelsWide) / (expanded.tabs[0].width + SideTabGeometry.railPadding * 2)
                for rect in expanded.tabs {
                    let pxRect = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
                    let count = differingPixels(pixels, paper, in: pxRect)
                    XCTAssertGreaterThan(count, 25, "Every expanded row must contain readable text: \(scheme), inward=\(inward)")
                }
                let narrowPixels = NSBitmapImageRep(cgImage: collapsed.image)
                let narrowPaper = NSBitmapImageRep(cgImage: collapsedBackground.image)
                let selectedPxRect = CGRect(
                    x: collapsed.tabs[0].minX * (CGFloat(narrowPixels.pixelsWide) / SideTabGeometry.collapsedWidth),
                    y: collapsed.tabs[0].minY * (CGFloat(narrowPixels.pixelsWide) / SideTabGeometry.collapsedWidth),
                    width: collapsed.tabs[0].width * (CGFloat(narrowPixels.pixelsWide) / SideTabGeometry.collapsedWidth),
                    height: collapsed.tabs[0].height * (CGFloat(narrowPixels.pixelsWide) / SideTabGeometry.collapsedWidth)
                )
                XCTAssertGreaterThan(differingPixels(narrowPixels, narrowPaper, in: selectedPxRect), 8,
                                     "Collapsed selected row must render its full vertical group name")
            }
        }
    }

    private func differingPixels(_ image: NSBitmapImageRep, _ background: NSBitmapImageRep, in rect: CGRect) -> Int {
        var count = 0
        for y in Int(rect.minY)..<min(image.pixelsHigh, Int(rect.maxY)) {
            for x in Int(rect.minX)..<min(image.pixelsWide, Int(rect.maxX)) {
                guard let a = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                      let b = background.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let contrast = max(abs(a.redComponent - b.redComponent), abs(a.greenComponent - b.greenComponent), abs(a.blueComponent - b.blueComponent))
                if a.alphaComponent > 0.4 && contrast > 0.12 { count += 1 }
            }
        }
        return count
    }
}

@MainActor
final class SideTabWindowSynchronizationTests: XCTestCase {
    private func hitTarget(in content: NSView, atWindowPoint point: CGPoint) -> NSView? {
        let parentPoint = content.superview?.convert(point, from: nil) ?? point
        return content.hitTest(parentPoint)
    }

    private func tabItem(from hitView: NSView?) -> SideTabItemView? {
        (hitView as? SideTabItemView) ?? (hitView?.superview as? SideTabItemView)
    }

    func testNativeTabHitTestingMatchesScreenFramesOffscreen() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-wH1-hit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try AppModel(store: TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path))
        let parent = DotistPanel(contentRect: CGRect(x: 500, y: 100, width: 364, height: 620),
                                 styleMask: [.borderless], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        defer { parent.close() }
        let motion = PanelMotion(model: model, panel: parent, size: parent.frame.size, title: { "test" })
        var environment = SideTabsController.Environment()
        environment.visible = { _ in true }
        environment.reduceMotion = { true }
        environment.desktopEvents = false
        environment.mouse = { CGPoint(x: -10_000, y: -10_000) }
        let state = TaskPanelState(groupID: model.visibleGroups.first?.id)
        let controller = SideTabsController(parent: parent, model: model, state: state, motion: motion, environment: environment)
        defer { controller.stop() }
        let child = try XCTUnwrap(parent.childWindows?.first { $0.identifier?.rawValue == "dotist.side-tabs" })
        let content = try XCTUnwrap(child.contentView)
        try await Task.sleep(for: .milliseconds(60))
        content.layoutSubtreeIfNeeded()
        let before = model.visibleGroups.map(\.id)
        for index in 0...before.count {
            let row = controller.renderedRows[index]
            let screenRow = row.rect.offsetBy(dx: child.frame.minX, dy: child.frame.minY)
            let point = CGPoint(x: screenRow.midX, y: screenRow.midY)
            let rawTarget = try XCTUnwrap(hitTarget(in: content, atWindowPoint: child.convertPoint(fromScreen: point)))
            let target = try XCTUnwrap(tabItem(from: rawTarget))
            let actual = child.convertToScreen(target.convert(target.bounds, to: nil))
            XCTAssertEqual(actual.midY, screenRow.midY, accuracy: 0.5, "Row \(index) must hit its own view")
        }
    }

    func testExpandedWindowAndNativeCaptureFramesUseTheSameUnifiedWidth() async throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else {
            throw XCTSkip("Live expansion requires a WindowServer display")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-wIA-expand-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try AppModel(store: TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path))
        let parent = DotistPanel(contentRect: CGRect(x: 500, y: 100, width: 364, height: 620),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        parent.appearance = NSAppearance(named: .aqua)
        parent.isReleasedWhenClosed = false
        defer { parent.close() }
        let motion = PanelMotion(model: model, panel: parent, size: parent.frame.size, title: { "test" })
        let state = TaskPanelState(groupID: model.visibleGroups.first?.id)
        var testMouse = CGPoint(x: parent.frame.maxX - 20, y: parent.frame.minY + 20)
        var env = SideTabsController.Environment()
        env.mouse = { testMouse }
        env.mouseButtons = { 0 }
        env.inputMonitors = false
        let controller = SideTabsController(parent: parent, model: model, state: state, motion: motion, environment: env)
        defer { controller.stop() }
        parent.orderFront(nil)
        let child = try XCTUnwrap(parent.childWindows?.first { $0.identifier?.rawValue == "dotist.side-tabs" })
        let content = try XCTUnwrap(child.contentView)
        controller.synchronize(mouse: testMouse)
        try await Task.sleep(for: .milliseconds(500))
        controller.synchronize(mouse: testMouse)
        let collapsed = controller.renderedRailFrame
        let lockedEnvelope = child.frame
        XCTAssertEqual(collapsed.width, SideTabGeometry.collapsedWidth, accuracy: 0.5)
        let row0 = controller.renderedRows[0].rect.offsetBy(dx: child.frame.minX, dy: child.frame.minY)
        let mouse = CGPoint(x: row0.midX, y: row0.midY)
        testMouse = mouse
        controller.synchronize(mouse: mouse)
        for _ in 0..<36 {
            try await Task.sleep(for: .milliseconds(10))
            controller.synchronize(mouse: mouse)
            XCTAssertEqual(child.frame, lockedEnvelope, "Hover expand must never resize the child NSWindow envelope")
        }
        content.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(controller.renderedRailFrame.width, collapsed.width)
        let rawCapture = try XCTUnwrap(hitTarget(in: content, atWindowPoint: child.convertPoint(fromScreen: mouse)))
        let capture = try XCTUnwrap(tabItem(from: rawCapture))
        let actual = child.convertToScreen(capture.convert(capture.bounds, to: nil))
        XCTAssertEqual(actual.width, controller.renderedRailFrame.width - SideTabGeometry.railPadding * 2, accuracy: 0.5)
        let opticalEdge = parent.frame.minX + FloatingSurface.expandedOpticalClearance
        XCTAssertEqual(controller.renderedRailFrame.maxX, opticalEdge - SideTabGeometry.panelGap, accuracy: 0.5)

        // Leaving keeps expanded width through collapseDelay, then retracts cleanly to collapsedWidth
        // without ever resizing the transparent child window envelope.
        let outside = CGPoint(x: parent.frame.midX, y: parent.frame.midY)
        testMouse = outside
        controller.synchronize(mouse: outside)
        XCTAssertGreaterThan(controller.renderedRailFrame.width, collapsed.width)
        for _ in 0..<52 {
            try await Task.sleep(for: .milliseconds(10))
            controller.synchronize(mouse: outside)
            XCTAssertEqual(child.frame, lockedEnvelope, "Hover collapse must never resize the child NSWindow envelope")
        }
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.renderedRailFrame, collapsed)

        // Switching to default "All" auto-hides the rail at rest until hovered near the left edge.
        state.groupID = nil
        testMouse = outside
        controller.synchronize(mouse: outside)
        for _ in 0..<30 {
            try await Task.sleep(for: .milliseconds(15))
            controller.synchronize(mouse: outside)
        }
        XCTAssertTrue(controller.renderedRows.allSatisfy { $0.opacity == 0 }, "Default All view must auto-hide the rail at rest")
        let leftEdgeHover = CGPoint(x: parent.frame.minX - 6, y: parent.frame.maxY - 60)
        testMouse = leftEdgeHover
        controller.synchronize(mouse: leftEdgeHover)
        for _ in 0..<30 {
            try await Task.sleep(for: .milliseconds(15))
            controller.synchronize(mouse: leftEdgeHover)
        }
        XCTAssertTrue(controller.expanded, "Hovering the left edge on All must reveal the rail expanded")
        XCTAssertTrue(controller.renderedRows.allSatisfy { $0.opacity > 0.9 })
    }

    func testNativeTabMouseCaptureReordersWithoutSelectingOrMovingPanel() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-wG2a-drag-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        let model = try AppModel(store: store)
        let state = TaskPanelState(groupID: model.visibleGroups.first?.id)
        guard let area = NSScreen.main?.visibleFrame else {
            throw XCTSkip("Native mouse capture requires a WindowServer display")
        }
        let panelFrame = CGRect(x: area.midX - 182, y: area.midY - 220, width: 364, height: 440)
        let parent = DotistPanel(contentRect: panelFrame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        parent.isMovableByWindowBackground = true
        defer { parent.close() }
        let motion = PanelMotion(model: model, panel: parent, size: parent.frame.size, title: { "test" })
        let controller = SideTabsController(parent: parent, model: model, state: state, motion: motion)
        defer { controller.stop() }
        parent.orderFront(nil)
        let child = try XCTUnwrap(parent.childWindows?.first { $0.identifier?.rawValue == "dotist.side-tabs" })
        let before = model.visibleGroups.map(\.id)
        XCTAssertGreaterThanOrEqual(before.count, 2)
        controller.synchronize(mouse: CGPoint(x: parent.frame.maxX - 20, y: parent.frame.minY + 20))
        try await Task.sleep(for: .milliseconds(500))
        controller.synchronize(mouse: CGPoint(x: parent.frame.maxX - 20, y: parent.frame.minY + 20))
        let row1 = controller.renderedRows[1].rect.offsetBy(dx: child.frame.minX, dy: child.frame.minY)
        let start = CGPoint(x: row1.midX, y: row1.midY)
        controller.synchronize(mouse: start)
        try await Task.sleep(for: .milliseconds(60))
        let content = try XCTUnwrap(child.contentView)
        content.layoutSubtreeIfNeeded()
        let rawTarget = try XCTUnwrap(hitTarget(in: content, atWindowPoint: child.convertPoint(fromScreen: start)))
        let target = try XCTUnwrap(tabItem(from: rawTarget))

        func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: child.convertPoint(fromScreen: point), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: child.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1))
        }
        target.mouseDown(with: try event(.leftMouseDown, start))
        target.mouseDragged(with: try event(.leftMouseDragged, CGPoint(x: start.x + 2, y: start.y - 2)))
        target.mouseUp(with: try event(.leftMouseUp, CGPoint(x: start.x + 2, y: start.y - 2)))
        XCTAssertEqual(state.groupID, before[0], "Subthreshold movement must remain a click")
        XCTAssertEqual(model.visibleGroups.map(\.id), before)

        state.groupID = nil
        controller.synchronize(mouse: start)
        target.mouseDown(with: try event(.leftMouseDown, start))
        let end = CGPoint(x: start.x + 40, y: start.y - SideTabGeometry.stride)
        target.mouseDragged(with: try event(.leftMouseDragged, end))
        XCTAssertNil(state.groupID, "Dragging must not also select the tab")
        target.mouseUp(with: try event(.leftMouseUp, end))
        let deadline = Date().addingTimeInterval(5)
        while model.busy && Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(model.busy)
        XCTAssertNil(model.error)
        let after = SideTabGeometry.reordered(before, id: before[0], to: 1)
        XCTAssertEqual(model.visibleGroups.map(\.id), after)
        XCTAssertEqual(parent.frame, panelFrame, "Dragging rail rows must never drag the main panel")
    }

    func testChildTracksActualParentFrameSynchronouslyAndDetachesOnStop() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-wG2a-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        let model = try AppModel(store: store)
        let parent = DotistPanel(contentRect: CGRect(x: 500, y: 100, width: 364, height: 620),
                                 styleMask: [.borderless], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        defer { parent.close() }
        let motion = PanelMotion(model: model, panel: parent, size: parent.frame.size, title: { "test" })
        let state = TaskPanelState(groupID: model.visibleGroups.first?.id)
        let controller = SideTabsController(parent: parent, model: model, state: state, motion: motion)
        defer { controller.stop() }
        let child = try XCTUnwrap(parent.childWindows?.first { $0.identifier?.rawValue == "dotist.side-tabs" })
        XCTAssertEqual(parent.childWindows?.filter { $0.identifier?.rawValue == "dotist.side-tabs" }.count, 1)
        XCTAssertFalse(child.isMovable)
        XCTAssertFalse(child.isOpaque)
        XCTAssertEqual(child.backgroundColor, .clear)

        var placement = SideTabPlacement()
        let items = [model.text("全部")] + model.visibleGroups.map { model.text($0.name) }
        let selectedIdx = 1
        let collapsedHeights = items.enumerated().map { idx, name in
            SideTabVerticalLayout.collapsedHeight(name: name, language: model.language, selected: idx == selectedIdx)
        }
        func assertAttached(file: StaticString = #filePath, line: UInt = #line) {
            let frame = parent.frame
            let visibleMinX = (parent.screen ?? NSScreen.main)?.visibleFrame.minX ?? frame.minX
            let maxWidth = items.map { SideTabGeometry.expandedWidth(name: $0, language: model.language) }.max() ?? SideTabGeometry.collapsedWidth
            placement.update(availableSpace: frame.minX - visibleMinX, expandedWidth: maxWidth)
            let inward = placement.inward
            XCTAssertEqual(controller.renderedRailFrame, SideTabGeometry.snapshot(panel: frame,
                fullWidths: Array(repeating: maxWidth, count: items.count),
                progress: 0, inward: inward, visibleMinX: visibleMinX, selectedIndex: selectedIdx,
                entrance: Array(repeating: 0, count: items.count),
                collapsedHeights: collapsedHeights).window, file: file, line: line)
        }
        assertAttached()
        for frame in [CGRect(x: 700, y: 170, width: 364, height: 620),
                      CGRect(x: 300, y: 200, width: 500, height: 520),
                      CGRect(x: -1400, y: -200, width: 364, height: 620)] {
            parent.setFrame(frame, display: false)
            assertAttached()
        }
        controller.stop()
        XCTAssertFalse(parent.childWindows?.contains { $0 === child } ?? false)
    }

    func testSideTabItemMorphKeepsLabelBoundsConstantForZeroRedrawJitter() {
        let item = SideTabItemView(id: "work")
        XCTAssertTrue(item.debugHorizontalLabelLayerBacked)
        XCTAssertTrue(item.debugVerticalLabelLayerBacked)

        let fullWidth: CGFloat = 104
        let collapsedH = SideTabVerticalLayout.collapsedHeight(name: "工作", language: "zh-Hans", selected: true)
        let expandedH = SideTabGeometry.height
        let progresses: [CGFloat] = [0.0, 0.12, 0.25, 0.42, 0.68, 1.0]

        var baselineVSize: CGSize?
        var baselineHSize: CGSize?

        for p in progresses {
            let w = (SideTabGeometry.collapsedWidth - SideTabGeometry.railPadding * 2)
                + (fullWidth - SideTabGeometry.collapsedWidth) * p
            let h = collapsedH + (expandedH - collapsedH) * p
            let row = SideTabLayout(
                id: "work",
                groupID: "work",
                name: "工作",
                rect: CGRect(x: 4, y: 4, width: w, height: h),
                fullWidth: fullWidth,
                dragged: false,
                opacity: 1,
                interactive: true
            )
            item.configure(
                row: row,
                language: "zh-Hans",
                color: .teal,
                selected: true,
                hovered: false,
                dropTarget: false,
                innerCornerRadius: 10 + 5 * p,
                expansionProgress: p,
                textOpacity: Double(p),
                isInward: false,
                showCollapsedLabel: true,
                contrast: .standard,
                appearance: NSAppearance(named: .aqua)
            )
            if p <= 0.28 {
                if let expectedV = baselineVSize {
                    XCTAssertEqual(item.debugVerticalLabelBoundsSize, expectedV, "Vertical label bounds must stay constant during morph (p=\(p))")
                } else {
                    baselineVSize = item.debugVerticalLabelBoundsSize
                    XCTAssertGreaterThan(baselineVSize!.height, 20)
                }
            }
            if let expectedH = baselineHSize {
                XCTAssertEqual(item.debugHorizontalLabelBoundsSize, expectedH, "Horizontal label bounds must stay constant during morph (p=\(p))")
            } else {
                baselineHSize = item.debugHorizontalLabelBoundsSize
                XCTAssertEqual(baselineHSize!.height, SideTabGeometry.height, accuracy: 0.01)
            }
        }
    }
}
