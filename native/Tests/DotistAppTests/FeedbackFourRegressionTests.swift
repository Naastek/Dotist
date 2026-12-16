import AppKit
import DotistCore
import QuartzCore
import XCTest
@testable import DotistApp

/// Fixture data only. Windows stay unordered; AXPress stays inside this process.
@MainActor
final class FeedbackFourRegressionTests: XCTestCase {
    private final class SolidView: FlippedView {
        var fillColor: NSColor
        init(frame: CGRect, color: NSColor) {
            self.fillColor = color
            super.init(frame: frame)
            wantsLayer = true
        }
        required init?(coder: NSCoder) { nil }
        override var isOpaque: Bool { fillColor.alphaComponent >= 1 }
        override func draw(_ dirtyRect: NSRect) {
            fillColor.setFill()
            bounds.fill()
        }
    }

    @MainActor
    private final class AppKitRenderingFixture {
        private final class FixtureWindow: NSWindow {
            var simulatedBackingScale: CGFloat?
            override var backingScaleFactor: CGFloat { simulatedBackingScale ?? super.backingScaleFactor }
        }

        let host: NSView
        let window: NSWindow
        private let captureView = NSView()

        init(_ content: NSView, size: CGSize, appearance: NSAppearance? = nil, colorSpace: NSColorSpace? = nil, simulatedBackingScale: CGFloat? = nil) {
            _ = NSApplication.shared
            host = content
            host.frame = CGRect(origin: .zero, size: size)
            let fixtureWindow = FixtureWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false, screen: NSScreen.main)
            fixtureWindow.simulatedBackingScale = simulatedBackingScale
            window = fixtureWindow
            window.isReleasedWhenClosed = false
            if let appearance { window.appearance = appearance }
            if let colorSpace { window.colorSpace = colorSpace }
            captureView.frame = host.frame
            window.contentView = captureView
            captureView.addSubview(host)
            host.layoutSubtreeIfNeeded()
        }

        func close() { window.makeFirstResponder(nil); window.close() }

        func descendants<T: NSView>(_ type: T.Type) -> [T] {
            func visit(_ view: NSView) -> [T] {
                ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap(visit)
            }
            return visit(host)
        }

        func capture(scale: CGFloat) async throws -> NSBitmapImageRep {
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            let raw = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(ceil(host.bounds.width * scale)),
                pixelsHigh: Int(ceil(host.bounds.height * scale)),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ))
            let image = raw.retagging(with: window.colorSpace ?? .sRGB) ?? raw
            image.size = host.bounds.size
            image.bitmapData?.initialize(repeating: 0, count: image.bytesPerRow * image.pixelsHigh)
            captureView.cacheDisplay(in: captureView.bounds, to: image)
            return image
        }
    }

    #if DEBUG
    @MainActor
    private final class FeedbackMotionTestClock {
        private var time: TimeInterval = 1_000
        private let saved = LayoutMotionInputs.testOverride
        init(reduceMotion: Bool = false) {
            LayoutMotionInputs.testOverride = .init(now: { [unowned self] in self.time }, reduceMotion: reduceMotion)
        }
        func advance(by interval: TimeInterval) async throws {
            time += interval
            DisclosureMotion.tickAllActiveForTests()
            await Task.yield()
            DisclosureMotion.tickAllActiveForTests()
        }
        func restore() { LayoutMotionInputs.testOverride = saved }
    }
    #endif

    private var evidence: URL? {
        TestArtifacts.optionalDirectory(subdir: "feedback-four")
    }

    override func setUp() async throws {
        _ = NSApplication.shared
        TestFonts.ensureRegistered()
    }

    private func model(language: String = "zh-CN", system: Bool = false) throws -> AppModel {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-feedback-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        var patch = DotistSettingsPatch()
        patch.language = language
        patch.panelMaterial = DotistPanelMaterial.clear.rawValue; patch.sideTabOpacity = 100; patch.idleOpacity = 77
        patch.fontSerifLatin = system ? "system" : "source-serif-4"
        patch.fontSansLatin = system ? "system" : "atkinson-next"
        patch.fontSerifCjk = system ? "system" : "noto-serif"
        patch.fontSansCjk = system ? "system" : "noto-sans"
        _ = try store.updateSettings(patch)
        let saved = DotistDesign.fontPreferences
        addTeardownBlock { await MainActor.run { DotistDesign.fontPreferences = saved } }
        return try AppModel(store: store)
    }

    private func state(scope: String = "all") throws -> TaskPanelState {
        let defaults = try makeTestDefaults(prefix: "feedback")
        return TaskPanelState(scope: scope, collapseStore: TaskGroupCollapseStore(defaults: defaults))
    }

    private func mainContainer(_ model: AppModel, _ state: TaskPanelState, material: Bool = false, size: CGSize = CGSize(width: 364, height: 620)) -> (NSView, MainPanelView) {
        let container = SolidView(
            frame: CGRect(origin: .zero, size: size),
            color: material ? NSColor(srgbRed: 0.95, green: 0.9, blue: 0.85, alpha: 1) : .white
        )
        container.appearance = NSAppearance(named: .aqua)
        if material {
            let surface = FloatingSurfaceView(frame: container.bounds)
            surface.material = model.settings.resolvedPanelMaterial
            surface.compact = false
            surface.transitioning = false
            surface.onRight = true
            surface.reveal = 1
            surface.groupColor = .orange
            surface.reduceTransparencyOverride = false
            surface.increasedContrastOverride = false
            surface.schemeOverride = .light
            surface.syncAll()
            container.addSubview(surface)
        }
        let main = MainPanelView(model: model, state: state, showViews: {}, showSearch: {}, showSettings: {}, showGroupPanel: { _ in }, collapse: {}, primary: false)
        main.frame = container.bounds
        container.addSubview(main)
        return (container, main)
    }

    private func save(_ image: NSBitmapImageRep, _ name: String, directory: URL? = nil) throws {
        guard let target = directory ?? evidence else { return }
        try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: target.appendingPathComponent(name + ".png"))
    }

    private func ink(_ image: NSBitmapImageRep, rect: CGRect, threshold: CGFloat = 0.2, backdropX: CGFloat? = nil) throws -> CGRect {
        let buf = try XCTUnwrap(FastPixelBuffer(image, colorSpace: .deviceRGB))
        let scale = CGFloat(buf.width) / image.size.width
        var x0 = buf.width, x1 = -1, y0 = buf.height, y1 = -1
        let xMin = max(0, min(buf.width, Int(ceil(rect.minX * scale))))
        let xMax = max(0, min(buf.width, Int(floor(rect.maxX * scale))))
        let yMin = max(0, min(buf.height, Int(ceil(rect.minY * scale))))
        let yMax = max(0, min(buf.height, Int(floor(rect.maxY * scale))))
        guard xMin < xMax, yMin < yMax else {
            throw NSError(domain: "DotistRenderingFixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "Ink rectangle \(rect) lies outside bitmap \(buf.width)x\(buf.height) at scale \(scale)"])
        }
        let bgX = backdropX.map { min(buf.width - 1, max(0, Int($0 * scale))) }
        for y in yMin..<yMax {
            let backgroundInk: CGFloat = bgX.map { bx in
                let b = buf.rgba(x: bx, y: y)
                return b.a * (1 - max(b.r, b.g, b.b))
            } ?? 0
            for x in xMin..<xMax {
                let c = buf.rgba(x: x, y: y)
                guard c.a * (1 - max(c.r, c.g, c.b)) - backgroundInk > threshold else { continue }
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
            }
        }
        XCTAssertGreaterThanOrEqual(x1, x0, "Missing ink: \(rect)")
        return CGRect(x: CGFloat(x0) / scale, y: CGFloat(y0) / scale, width: CGFloat(x1 - x0 + 1) / scale, height: CGFloat(y1 - y0 + 1) / scale)
    }

    private func ax(_ node: Any, id: String) -> NSObject? {
        guard let object = node as? NSObject else { return nil }
        if let element = object as? any NSAccessibilityElementProtocol, element.accessibilityIdentifier?() == id { return object }
        let selector = #selector(NSAccessibilityProtocol.accessibilityChildren)
        guard object.responds(to: selector) else { return nil }
        for child in object.perform(selector)?.takeUnretainedValue() as? [Any] ?? [] {
            if let found = ax(child, id: id) { return found }
        }
        return nil
    }

    private func press(_ object: NSObject) throws {
        let selector = #selector(NSAccessibilityProtocol.accessibilityPerformPress)
        let method = try XCTUnwrap(object.method(for: selector))
        typealias Press = @convention(c) (AnyObject, Selector) -> Bool
        XCTAssertTrue(unsafeBitCast(method, to: Press.self)(object, selector))
    }

    #if DEBUG
    func testActualTaskSectionsHaveIntermediateFrames() async throws {
        let clock = FeedbackMotionTestClock()
        defer { clock.restore() }
        let animationEvidence = TestArtifacts.optionalDirectory(subdir: "feedback-four-frames")
        let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let saved = NSApp.accessibilityAttributeValue(enhanced)
        NSApp.accessibilitySetValue(true, forAttribute: enhanced)
        defer { NSApp.accessibilitySetValue(saved, forAttribute: enhanced) }

        // 1. Verify live MainPanelView AX group collapse/expand geometry & title mask preservation.
        for scope in ["all", "undated"] {
            let model = try model(language: "en")
            for title in ["First real task", "Second real task", "Third real task"] { _ = try model.core.addTask(title: title, category: "work") }
            _ = try model.core.addTask(title: "Other group task", category: "life")
            model.refresh()
            let state = try state(scope: scope)
            let (view, main) = mainContainer(model, state)
            let fixture = AppKitRenderingFixture(view, size: CGSize(width: 364, height: 620), appearance: NSAppearance(named: .aqua), simulatedBackingScale: NSScreen.main == nil ? 2 : nil)
            defer { fixture.close() }
            main.reloadListEntries()
            main.layoutSubtreeIfNeeded()
            let loadDeadline = ProcessInfo.processInfo.systemUptime + 2
            while main.taskTableView.numberOfRows == 0, ProcessInfo.processInfo.systemUptime < loadDeadline {
                try await Task.sleep(for: .milliseconds(20))
                await Task.yield()
                main.layoutSubtreeIfNeeded()
            }
            main.layoutSubtreeIfNeeded()

            func elementFrame(_ id: String) throws -> CGRect {
                let node = try XCTUnwrap(ax(fixture.host, id: id) as? any NSAccessibilityElementProtocol)
                return fixture.host.convert(fixture.window.convertFromScreen(node.accessibilityFrame()), from: nil)
            }
            let button = try XCTUnwrap(ax(fixture.host, id: "group-header:work"))
            let startY = try elementFrame("group-header:life").minY
            let headerFrame = try elementFrame("group-header:work")
            let captureScale = fixture.window.backingScaleFactor
            let baselineImage = try await fixture.capture(scale: captureScale)
            try save(baselineImage, "animation-\(scope)-baseline", directory: animationEvidence)
            let baselineTitle = try ink(baselineImage, rect: headerFrame)
            let titleWidth = headerFrame.width
            let titleMaxOffset = baselineTitle.maxX - headerFrame.minX

            func titleMask(_ image: NSBitmapImageRep) throws -> [UInt8] {
                let frame = try elementFrame("group-header:work")
                let buf = try XCTUnwrap(FastPixelBuffer(image, colorSpace: .deviceRGB))
                var mask: [UInt8] = []
                for y in Int(frame.minY * captureScale)..<Int(frame.maxY * captureScale) {
                    for x in Int(frame.minX * captureScale)..<Int((frame.minX + titleMaxOffset) * captureScale) {
                        let c = buf.rgba(x: x, y: y)
                        let contrast = c.a * (1 - max(c.r, c.g, c.b))
                        mask.append(contrast > 0.2 ? 1 : 0)
                    }
                }
                return mask
            }
            let initialMask = try titleMask(baselineImage)
            XCTAssertTrue(initialMask.contains(1))

            // Collapse via AXPress and sample intermediate frames across the 220ms clock.
            var disclosureProgress: CGFloat = 1
            var lastClock: [ObjectIdentifier: DisclosureMotion.Sample] = [:]
            var reversing = false
            var retargetY: CGFloat?
            var retargetFractions: [CGFloat] = []
            var retargets = 0
            let previousTrace = DisclosureMotion.trace
            DisclosureMotion.trace = { sample in
                disclosureProgress = sample.fraction
                if reversing, sample.event == "retarget", sample.target == 0 {
                    retargetY = try? elementFrame("group-header:life").minY
                }
                if reversing, sample.event == "start", sample.target == 0 {
                    if let previous = lastClock[sample.id] {
                        XCTAssertEqual(sample.fraction, previous.fraction, accuracy: 0.03,
                                       "Retarget must be continuous at the same instant")
                    }
                    if let retargetY, let nowY = try? elementFrame("group-header:life").minY {
                        XCTAssertEqual(nowY, retargetY, accuracy: 1)
                    }
                    retargetFractions.append(sample.fraction)
                    retargets += 1
                }
                lastClock[sample.id] = sample
            }
            defer { DisclosureMotion.trace = previousTrace }

            var positions: [CGFloat] = []
            var angles: [CGFloat] = []
            for index in 0...14 {
                if index == 1 {
                    try press(button)
                    await Task.yield()
                }
                if index > 0 { try await clock.advance(by: 0.018) }
                main.layoutSubtreeIfNeeded()
                let bitmap = try await fixture.capture(scale: captureScale)
                let y = try elementFrame("group-header:life").minY
                positions.append(y)
                angles.append(disclosureProgress)
                XCTAssertEqual(try elementFrame("group-header:work").width, titleWidth, accuracy: 0.01)
                XCTAssertTrue(try titleMask(bitmap) == initialMask, "Title pixel mask must stay identical at frame \(index)")
            }
            let start = try XCTUnwrap(positions.first)
            let end = try XCTUnwrap(positions.last)
            let travel = abs(start - end)
            XCTAssertGreaterThan(travel, 60)
            let loBand = min(start, end) + travel * 0.2
            let hiBand = min(start, end) + travel * 0.8
            XCTAssertTrue(positions.contains { $0 > loBand && $0 < hiBand },
                          "Real task section must pass through 20%-80% intermediate heights: \(positions)")
            XCTAssertTrue(angles.contains { $0 > 0.01 && $0 < 0.99 },
                          "Native disclosure must rotate through intermediate angles: \(angles)")

            // Mid-flight reversal on live MainPanelView
            let reopenedButton = try XCTUnwrap(ax(fixture.host, id: "group-header:work"))
            try press(reopenedButton)
            await Task.yield()
            try await clock.advance(by: 0.060)
            main.layoutSubtreeIfNeeded()
            let midFraction = disclosureProgress
            XCTAssertGreaterThan(midFraction, 0)
            XCTAssertLessThan(midFraction, 1)

            reversing = true
            try press(try XCTUnwrap(ax(fixture.host, id: "group-header:work")))
            await Task.yield()
            XCTAssertGreaterThan(retargets, 0)
            reversing = false
            try await clock.advance(by: 0.045)
            main.layoutSubtreeIfNeeded()
            let reversedFrom = try XCTUnwrap(retargetFractions.min())
            XCTAssertLessThan(disclosureProgress, reversedFrom)

            func waitForPanelEnd(_ target: CGFloat) async throws {
                let deadline = ProcessInfo.processInfo.systemUptime + 2
                repeat {
                    main.layoutSubtreeIfNeeded()
                    if abs(disclosureProgress - target) < 0.001 && !lastClock.values.contains(where: \.animating) { return }
                    try await clock.advance(by: 0.025)
                } while ProcessInfo.processInfo.systemUptime < deadline
                XCTFail("Panel collapse motion did not reach \(target), current=\(disclosureProgress)")
            }

            try await waitForPanelEnd(0)
            try press(try XCTUnwrap(ax(fixture.host, id: "group-header:work")))
            await Task.yield()
            try await waitForPanelEnd(1)
            let expandedImage = try await fixture.capture(scale: captureScale)
            try save(expandedImage, "animation-\(scope)-expanded", directory: animationEvidence)
            XCTAssertTrue(try titleMask(expandedImage) == initialMask, "Expansion must preserve the complete title pixel mask")
            XCTAssertEqual(try elementFrame("group-header:life").minY, startY, accuracy: 0.5)
            XCTAssertFalse(fixture.window.isVisible)
        }

        // 2. Verify live GroupCollapseHeaderView disclosure chevron rotates through intermediate
        //    angles, retargets continuously mid-flight, and preserves its title mask identically.
        let headerSize = CGSize(width: 240, height: 32)
        let headerCanvas = SolidView(frame: CGRect(origin: .zero, size: headerSize), color: .white)
        headerCanvas.appearance = NSAppearance(named: .aqua)
        var collapsed = false
        let headerView = GroupCollapseHeaderView(title: "Work", language: "en", collapsed: collapsed, hovered: true, toggle: {})
        headerView.frame = headerCanvas.bounds
        headerCanvas.addSubview(headerView)
        let headerFixture = AppKitRenderingFixture(headerCanvas, size: headerSize, appearance: NSAppearance(named: .aqua), simulatedBackingScale: NSScreen.main == nil ? 2 : nil)
        defer { headerFixture.close() }

        let scale = headerFixture.window.backingScaleFactor
        let baselineHeaderImg = try await headerFixture.capture(scale: scale)
        let titleRect = headerCanvas.convert(headerView.inkView.titleInkFrame, from: headerView.inkView)
        func headerTitleMask(_ image: NSBitmapImageRep) -> [UInt8] {
            guard let buf = FastPixelBuffer(image, colorSpace: .deviceRGB) else { return [] }
            var mask: [UInt8] = []
            for y in Int(titleRect.minY * scale)..<Int(titleRect.maxY * scale) {
                for x in Int(titleRect.minX * scale)..<Int(titleRect.maxX * scale) {
                    let c = buf.rgba(x: x, y: y)
                    let contrast = c.a * (1 - max(c.r, c.g, c.b))
                    mask.append(contrast > 0.2 ? 1 : 0)
                }
            }
            return mask
        }
        let baselineHeaderMask = headerTitleMask(baselineHeaderImg)
        XCTAssertTrue(baselineHeaderMask.contains(1))

        var disclosureProgress: CGFloat = 1
        var lastClock: [ObjectIdentifier: DisclosureMotion.Sample] = [:]
        var reversing = false
        var retargetFractions: [CGFloat] = []
        var retargets = 0
        let previousTrace = DisclosureMotion.trace
        DisclosureMotion.trace = { sample in
            disclosureProgress = sample.fraction
            if reversing, sample.event == "start", sample.target == 0 {
                if let previous = lastClock[sample.id] {
                    XCTAssertEqual(sample.fraction, previous.fraction, accuracy: 0.03,
                                   "Retarget must be continuous at the same instant")
                }
                retargetFractions.append(sample.fraction)
                retargets += 1
            }
            lastClock[sample.id] = sample
        }
        defer { DisclosureMotion.trace = previousTrace }

        var angles: [CGFloat] = []
        for index in 0...10 {
            if index == 1 {
                collapsed = true
                headerView.configure(title: "Work", language: "en", collapsed: collapsed, hovered: true, empty: false)
            }
            if index > 0 { try await clock.advance(by: 0.018) }
            let bitmap = try await headerFixture.capture(scale: scale)
            angles.append(disclosureProgress)
            XCTAssertTrue(headerTitleMask(bitmap) == baselineHeaderMask, "Title pixel mask must stay identical during disclosure rotation")
        }
        XCTAssertTrue(angles.contains { $0 > 0.01 && $0 < 0.99 }, "Native disclosure must rotate through intermediate angles: \(angles)")

        // Reverse expansion mid-flight and confirm continuous retargeting.
        collapsed = false
        headerView.configure(title: "Work", language: "en", collapsed: collapsed, hovered: true, empty: false)
        try await clock.advance(by: 0.055)
        _ = try await headerFixture.capture(scale: scale)
        let before = disclosureProgress
        XCTAssertGreaterThan(before, 0); XCTAssertLessThan(before, 1)
        reversing = true
        collapsed = true
        headerView.configure(title: "Work", language: "en", collapsed: collapsed, hovered: true, empty: false)
        _ = try await headerFixture.capture(scale: scale)
        XCTAssertGreaterThan(retargets, 0)
        reversing = false
        try await clock.advance(by: 0.040)
        _ = try await headerFixture.capture(scale: scale)
        let reversedFrom = try XCTUnwrap(retargetFractions.min())
        let reversalDeadline = ProcessInfo.processInfo.systemUptime + 2
        while disclosureProgress >= reversedFrom, ProcessInfo.processInfo.systemUptime < reversalDeadline {
            try await clock.advance(by: 0.010)
            _ = try await headerFixture.capture(scale: scale)
        }
        XCTAssertLessThan(disclosureProgress, reversedFrom)

        func waitForEnd(_ target: CGFloat) async throws {
            let deadline = ProcessInfo.processInfo.systemUptime + 2
            repeat {
                _ = try await headerFixture.capture(scale: scale)
                if disclosureProgress == target && !lastClock.values.contains(where: \.animating) { return }
                try await clock.advance(by: 0.020)
            } while ProcessInfo.processInfo.systemUptime < deadline
            XCTFail("Disclosure did not deliver endpoint \(target)")
        }
        try await waitForEnd(0)
        XCTAssertEqual(disclosureProgress, 0)
        collapsed = false
        headerView.configure(title: "Work", language: "en", collapsed: collapsed, hovered: true, empty: false)
        try await waitForEnd(1)
        XCTAssertEqual(disclosureProgress, 1)
        XCTAssertFalse(headerFixture.window.isVisible)
    }

    func testClosingGroupRemovesInteractionGeometryAndAXBeforeAnimationFinishes() async throws {
        let clock = FeedbackMotionTestClock()
        defer { clock.restore() }
        let directory = TestArtifacts.optionalDirectory(subdir: "feedback-four-closing")
        let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let saved = NSApp.accessibilityAttributeValue(enhanced)
        NSApp.accessibilitySetValue(true, forAttribute: enhanced)
        defer { NSApp.accessibilitySetValue(saved, forAttribute: enhanced) }

        let model = try model(language: "en")
        let root = try model.core.addTask(title: "Parent", category: "work")
        let child = try model.core.addTask(title: "Child", category: "work", parentId: root.id)
        let done = try model.core.addTask(title: "Completed", category: "work")
        _ = try model.core.patchTask(id: done.id, completed: true)
        let inbox = try model.core.addTask(title: "Visible inbox", category: DotistGroup.inboxID)
        model.refresh()
        let state = try state()
        state.folded.insert("work")

        let (container, main) = mainContainer(model, state)
        let fixture = AppKitRenderingFixture(container, size: CGSize(width: 364, height: 620), appearance: NSAppearance(named: .aqua))
        defer { fixture.close() }
        let runtime = main.reorderRuntime
        let guardView = main.interactionGuardView

        func sectionHeight(_ frames: [TaskListGroupFrame]) -> CGFloat? {
            guard let work = frames.first(where: { $0.id == "work" }),
                  let life = frames.first(where: { $0.id == "life" }) else { return nil }
            return life.frame.minY - work.frame.minY
        }

        func flushLayout() async {
            main.layoutSubtreeIfNeeded()
            await Task.yield()
            main.layoutSubtreeIfNeeded()
            main.refreshCachedFramesFromTable()
            main.updateGuardRowFrames()
        }

        func waitFor(_ phase: String, _ condition: () -> Bool) async throws {
            let deadline = ProcessInfo.processInfo.systemUptime + 2
            repeat {
                await flushLayout()
                if condition() { return }
                try await clock.advance(by: 0.020)
            } while ProcessInfo.processInfo.systemUptime < deadline
            XCTFail("Presentation did not finish: \(phase), rows=\(main.rowFrames.count)")
        }

        func checkAX(_ present: Bool) {
            for task in [root, child, done] {
                let node = ax(fixture.host, id: "task-row:" + task.id)
                if present { XCTAssertNotNil(node) } else { XCTAssertNil(node) }
            }
        }

        main.reloadListEntries()
        try await waitFor("initial") { main.rowFrames.count == 4 }
        checkAX(true)
        let original = try XCTUnwrap(main.rowFrames.first { $0.task.id == root.id }).frame
        let height = try XCTUnwrap(sectionHeight(main.groupFrames))
        let point = CGPoint(x: original.midX, y: original.midY)
        let expandedRows = main.rowFrames
        XCTAssertTrue(guardView.rowFrames.contains { $0.contains(point) },
                      "Expanded tasks must be real native hit regions before testing their removal")

        func assertHidden() {
            XCTAssertEqual(main.rowFrames.map(\.task.id), [inbox.id], "Collapsed rows cannot be drag/selection candidates")
            XCTAssertEqual(runtime.pickupFrames(main.rowFrames).map(\.task.id), [inbox.id], "Native pickup must use the same visible identities")
            XCTAssertEqual(runtime.pickupFrames(expandedRows).map(\.task.id), [inbox.id], "Even stale frames cannot reactivate a collapsed native source")
            for hidden in [root, child, done] {
                runtime.send(.begin(hidden.id, point))
                XCTAssertNil(runtime.drag, "A collapsed row must reject drag pickup")
            }
            XCTAssertFalse(guardView.rowFrames.contains { $0.contains(point) },
                           "Hidden rows cannot be native mouse-guard hit regions")
        }

        // Collapse "work" and verify interaction geometry, pickup, mouse guard, and AX are immediately removed
        // BEFORE the 220ms visual collapse animation finishes.
        state.setGroupCollapsed(true, id: "work")
        try await waitFor("closed") { main.rowFrames.map(\.task.id) == [inbox.id] }
        assertHidden()
        checkAX(false)
        let screenPoint = fixture.window.convertPoint(toScreen: fixture.host.convert(point, to: nil))
        let hit = fixture.host.accessibilityHitTest(screenPoint) as? any NSAccessibilityElementProtocol
        XCTAssertFalse([root, child, done].contains { hit?.accessibilityIdentifier?() == "task-row:" + $0.id })

        // Mid-animation: section height is visibly shrinking while interaction/AX stay disabled.
        try await clock.advance(by: 0.080)
        await flushLayout()
        let midHeight = try XCTUnwrap(sectionHeight(main.groupFrames))
        XCTAssertLessThan(midHeight, height)
        XCTAssertGreaterThan(midHeight, 45, "Section must still be mid-collapse at 80ms")
        assertHidden()
        checkAX(false)
        if let directory {
            let closing = try await fixture.capture(scale: fixture.window.backingScaleFactor)
            try XCTUnwrap(closing.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent("closing-paint-only.png"))
        }

        // Finish closing animation.
        try await clock.advance(by: 0.250)
        await flushLayout()
        let closedHeight = try XCTUnwrap(sectionHeight(main.groupFrames))
        XCTAssertLessThan(closedHeight, midHeight)
        XCTAssertGreaterThanOrEqual(closedHeight, 30)

        // Re-expand "work" and verify rows, AX, mouse guard, section height, and business data are restored.
        state.setGroupCollapsed(false, id: "work")
        try await waitFor("expanded") { Set(main.rowFrames.map(\.task.id)) == [root.id, child.id, done.id, inbox.id] }
        try await clock.advance(by: 0.300)
        await flushLayout()
        checkAX(true)
        XCTAssertTrue(guardView.rowFrames.contains { $0.contains(point) })
        XCTAssertEqual(try XCTUnwrap(sectionHeight(main.groupFrames)), height, accuracy: 0.5)
        XCTAssertEqual(try model.core.listTasks().count, 4)
        XCTAssertTrue(try XCTUnwrap(try model.core.listTasks().first { $0.id == done.id }).completed)
        XCTAssertFalse(fixture.window.isVisible)
    }

    func testDisclosureReducedMotionSnapsAndNormalMotionRetargetsContinuously() async throws {
        let clock = FeedbackMotionTestClock()
        defer { clock.restore() }
        let motion = DisclosureMotion(expanded: true)
        motion.setExpanded(false, reduceMotion: true)
        XCTAssertEqual(motion.fraction, 0)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(motion.fraction, 0)
        motion.setExpanded(true, reduceMotion: false)
        try await clock.advance(by: 0.055)
        let tickDeadline = ProcessInfo.processInfo.systemUptime + 2
        while motion.fraction == 0, ProcessInfo.processInfo.systemUptime < tickDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let before = motion.fraction
        XCTAssertGreaterThan(before, 0); XCTAssertLessThan(before, 1)
        motion.setExpanded(false, reduceMotion: false)
        XCTAssertEqual(motion.fraction, before)
        motion.setExpanded(true, reduceMotion: true)
        XCTAssertEqual(motion.fraction, 1)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(motion.fraction, 1, "Reduced motion cancels an in-flight clock")
    }
    #endif

    func testTransparencyMappingKeepsLegacyOpacityAndCoversEndpoints() throws {
        for opacity: UInt8 in [0, 4, 8, 38, 56, 60, 77, 85, 95, 100] {
            XCTAssertEqual(DotistTransparency.opacity(value: DotistTransparency.value(opacity: opacity)), opacity)
        }
        XCTAssertEqual(DotistTransparency.value(opacity: 4), 96)
        XCTAssertEqual(DotistTransparency.value(opacity: 100), 0)
        XCTAssertEqual(DotistTransparency.opacity(value: 100), 0)
        let model = try model()
        var patch = DotistSettingsPatch(); patch.sideTabOpacity = 100; patch.idleOpacity = 77
        _ = try model.core.updateSettings(patch)
        let settings = try model.core.settings()
        XCTAssertEqual(settings.sideTabOpacity, 100); XCTAssertEqual(settings.idleOpacity, 77)
        patch.sideTabOpacity = 0; patch.idleOpacity = 100
        let extended = try model.core.updateSettings(patch)
        XCTAssertEqual(extended.sideTabOpacity, 0); XCTAssertEqual(extended.idleOpacity, 100)
    }
}
