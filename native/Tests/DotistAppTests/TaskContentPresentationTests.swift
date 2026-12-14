import AppKit
import Combine
import DotistCore
import QuartzCore
import XCTest
@testable import DotistApp

/// Wait for the production transition to install its timer before moving time.
/// Fire the same callback the run loop uses, independently of host scheduling.
@MainActor
private final class TaskContentTestClock {
    private let time: LayoutMotionTestClock
    private let savedInstaller = TaskContentTransitionView.installTimer
    private var timer: Timer?
    var hasActiveTimer: Bool { timer?.isValid == true }

    init(reduceMotion: Bool = false) {
        time = LayoutMotionTestClock(reduceMotion: reduceMotion)
        TaskContentTransitionView.installTimer = { [weak self] timer in self?.timer = timer }
    }

    func advance(by interval: TimeInterval) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while !hasActiveTimer && ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        let active = try XCTUnwrap(hasActiveTimer ? timer : nil, "The task content transition did not start")
        time.advanceTime(by: interval)
        active.fire()
    }

    func elapseWithoutAnimation(by interval: TimeInterval) { time.advanceTime(by: interval) }

    func restore() {
        timer?.invalidate()
        TaskContentTransitionView.installTimer = savedInstaller
        time.restore()
    }
}

@MainActor
final class TaskContentPresentationTests: XCTestCase {
    private final class OffscreenFixture {
        let rootView: NSView
        let window: NSWindow

        init(_ view: NSView, size: CGSize, opaqueWhite: Bool = false) {
            _ = NSApplication.shared
            if opaqueWhite {
                let backing = WhiteCanvas(frame: CGRect(origin: .zero, size: size))
                backing.appearance = NSAppearance(named: .aqua)
                view.frame = backing.bounds
                view.autoresizingMask = [.width, .height]
                backing.addSubview(view)
                self.rootView = backing
            } else {
                view.frame = CGRect(origin: .zero, size: size)
                view.appearance = NSAppearance(named: .aqua)
                self.rootView = view
            }
            window = NSWindow(contentRect: rootView.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isOpaque = opaqueWhite
            window.backgroundColor = opaqueWhite ? .white : .clear
            window.appearance = NSAppearance(named: .aqua)
            window.contentView = rootView
            rootView.layoutSubtreeIfNeeded()
            rootView.displayIfNeeded()
        }

        func close() {
            window.makeFirstResponder(nil)
            window.close()
        }

        func descendants<T: NSView>(_ type: T.Type) -> [T] {
            func visit(_ view: NSView) -> [T] {
                var result: [T] = []
                if let match = view as? T { result.append(match) }
                for sub in view.subviews { result.append(contentsOf: visit(sub)) }
                return result
            }
            return visit(rootView)
        }

        func capture(scale: CGFloat) async throws -> NSBitmapImageRep {
            await Task.yield()
            await drainMainQueue()
            rootView.layoutSubtreeIfNeeded()
            rootView.displayIfNeeded()
            let rep = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: max(1, Int(ceil(rootView.bounds.width * scale))),
                pixelsHigh: max(1, Int(ceil(rootView.bounds.height * scale))),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ))
            rep.size = rootView.bounds.size
            rep.bitmapData?.initialize(repeating: 0, count: rep.bytesPerRow * rep.pixelsHigh)
            rootView.cacheDisplay(in: rootView.bounds, to: rep)
            return rep
        }

        private func drainMainQueue() async {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }

    private final class WhiteCanvas: FlippedView {
        override var isOpaque: Bool { true }
        override func draw(_ dirtyRect: NSRect) { NSColor.white.setFill(); bounds.fill() }
    }

    private final class SwatchHostView: FlippedView {
        let state: TaskPanelState
        let contentView = FlippedView()
        let opacity = TaskContentTransitionOpacity()
        let transitionView = TaskContentTransitionView()
        var dragging = false { didSet { sync() } }
        private var subscriptions: Set<AnyCancellable> = []

        init(state: TaskPanelState, size: CGSize) {
            self.state = state
            super.init(frame: CGRect(origin: .zero, size: size))
            wantsLayer = true
            layer?.backgroundColor = NSColor.white.cgColor

            contentView.wantsLayer = true
            contentView.frame = bounds
            contentView.autoresizingMask = [.width, .height]
            addSubview(contentView)

            opacity.onValueChanged = { [weak self] value in
                self?.contentView.alphaValue = CGFloat(value)
            }
            transitionView.opacity = opacity
            transitionView.frame = bounds
            transitionView.autoresizingMask = [.width, .height]
            addSubview(transitionView)

            state.objectWillChange.sink { [weak self] _ in
                DispatchQueue.main.async { self?.sync() }
            }.store(in: &subscriptions)
            sync()
        }

        required init?(coder: NSCoder) { nil }

        func sync() {
            let color: NSColor = state.groupID == "life" ? .systemGreen : state.scope == "today" ? .systemBlue : .systemRed
            DotistMotion.disableActions {
                contentView.layer?.backgroundColor = color.usingColorSpace(.deviceRGB)?.cgColor ?? color.cgColor
            }
            transitionView.update(state: state, selection: TaskContentSelection(state: state), disabled: dragging)
        }
    }

    private final class TransparentInkHostView: FlippedView {
        let state: TaskPanelState
        let contentView = FlippedView()
        let leftLayer = CALayer()
        let rightLayer = CALayer()
        let opacity = TaskContentTransitionOpacity()
        let transitionView = TaskContentTransitionView()
        private var subscriptions: Set<AnyCancellable> = []

        init(state: TaskPanelState, size: CGSize) {
            self.state = state
            super.init(frame: CGRect(origin: .zero, size: size))
            wantsLayer = true
            layer?.backgroundColor = NSColor.clear.cgColor

            contentView.wantsLayer = true
            contentView.frame = bounds
            contentView.autoresizingMask = [.width, .height]
            leftLayer.frame = CGRect(x: 40, y: 50, width: 60, height: 60)
            rightLayer.frame = CGRect(x: 140, y: 50, width: 60, height: 60)
            contentView.layer?.addSublayer(leftLayer)
            contentView.layer?.addSublayer(rightLayer)
            addSubview(contentView)

            opacity.onValueChanged = { [weak self] value in
                self?.contentView.alphaValue = CGFloat(value)
            }
            transitionView.opacity = opacity
            transitionView.frame = bounds
            transitionView.autoresizingMask = [.width, .height]
            addSubview(transitionView)

            state.objectWillChange.sink { [weak self] _ in
                DispatchQueue.main.async { self?.sync() }
            }.store(in: &subscriptions)
            sync()
        }

        required init?(coder: NSCoder) { nil }
        override var isOpaque: Bool { false }

        func sync() {
            let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).cgColor
            let blue = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1).cgColor
            DotistMotion.disableActions {
                leftLayer.backgroundColor = state.scope == "all" ? red : NSColor.clear.cgColor
                rightLayer.backgroundColor = state.scope == "all" ? NSColor.clear.cgColor : blue
            }
            transitionView.update(state: state, selection: TaskContentSelection(state: state), disabled: false)
        }
    }

    func testLogicalMotionOverrideControlsReduceMotion() async throws {
        for reduced in [false, true] {
            let clock = TaskContentTestClock(reduceMotion: reduced)
            defer { clock.restore() }
            XCTAssertEqual(LayoutMotionInputs.shouldReduceMotion(false), reduced)
            XCTAssertEqual(LayoutMotionInputs.shouldReduceMotion(true), reduced)

            let state = TaskPanelState(scope: "all")
            let host = SwatchHostView(state: state, size: CGSize(width: 240, height: 160))
            let fixture = OffscreenFixture(host, size: CGSize(width: 240, height: 160))
            defer { fixture.close() }

            _ = try await fixture.capture(scale: 2)
            let surface = host.transitionView
            state.scope = "today"
            _ = try await fixture.capture(scale: 2)
            XCTAssertEqual(surface.outgoingOpacity, reduced ? 0 : 1)
            if reduced {
                XCTAssertFalse(clock.hasActiveTimer)
                XCTAssertEqual(surface.outgoingOpacity, 0)
            } else {
                try await clock.advance(by: 0.06)
                let image = try await fixture.capture(scale: 2)
                XCTAssertGreaterThan(surface.outgoingOpacity, 0.5)
                XCTAssertLessThan(surface.outgoingOpacity, 1)
                let pixel = try XCTUnwrap(image.colorAt(x: 120, y: 100)?.usingColorSpace(.deviceRGB))
                XCTAssertGreaterThan(pixel.redComponent, 0.1, "Outgoing pixels remain visible")
                XCTAssertGreaterThan(pixel.blueComponent, 0.05, "Incoming pixels are visible too")
                try await clock.advance(by: 0.2)
            }
            _ = try await fixture.capture(scale: 2)
            XCTAssertEqual(surface.outgoingOpacity, 0)
        }
    }

    func testLiveReduceMotionIsRespectedAndFixtureOverridesAreRestored() async throws {
        XCTAssertNil(LayoutMotionInputs.testOverride, "A previous test leaked its motion override")
        do {
            let reduced = LayoutMotionTestClock(reduceMotion: true)
            defer { reduced.restore() }
            do {
                let normal = LayoutMotionTestClock()
                defer { normal.restore() }
                XCTAssertFalse(LayoutMotionInputs.shouldReduceMotion(true))
            }
            XCTAssertTrue(LayoutMotionInputs.shouldReduceMotion(false))
        }
        XCTAssertNil(LayoutMotionInputs.testOverride)
        XCTAssertTrue(LayoutMotionInputs.shouldReduceMotion(true))

        // With explicit reduceMotion enabled via LayoutMotionInputs override, transitions stay suppressed.
        let clock = TaskContentTestClock(reduceMotion: true)
        defer { clock.restore() }
        let state = TaskPanelState(scope: "all")
        let host = SwatchHostView(state: state, size: CGSize(width: 240, height: 160))
        let fixture = OffscreenFixture(host, size: CGSize(width: 240, height: 160))
        defer { fixture.close() }
        _ = try await fixture.capture(scale: 2)
        state.scope = "today"
        _ = try await fixture.capture(scale: 2)
        XCTAssertEqual(host.transitionView.outgoingOpacity, 0)
        XCTAssertEqual(host.transitionView.opacity?.value, 1)
    }

    func testOutgoingPixelsCrossfadeWithIncomingAndRapidChangeRetargetsComposite() async throws {
        let clock = TaskContentTestClock()
        defer { clock.restore() }
        let state = TaskPanelState(scope: "all")
        let host = SwatchHostView(state: state, size: CGSize(width: 240, height: 160))
        let fixture = OffscreenFixture(host, size: CGSize(width: 240, height: 160))
        defer { fixture.close() }

        func pixel() async throws -> NSColor {
            try await fixture.capture(scale: 2).colorAt(x: 120, y: 100)!.usingColorSpace(.deviceRGB)!
        }
        let before = try await pixel()
        state.scope = "today"
        let start = try await pixel()
        let surface = host.transitionView
        XCTAssertEqual(surface.outgoingOpacity, 1)
        XCTAssertEqual(start.redComponent, before.redComponent, accuracy: 0.02)
        XCTAssertEqual(start.blueComponent, before.blueComponent, accuracy: 0.02)
        try await clock.advance(by: 0.06)
        let middle = try await pixel()
        XCTAssertGreaterThan(middle.redComponent, 0.1, "Outgoing red pixels must still be drawn")
        XCTAssertGreaterThan(middle.blueComponent, 0.05, "Incoming blue pixels must be drawn too")
        XCTAssertLessThan(surface.outgoingOpacity, 1)
        state.groupID = "life"
        let retarget = try await pixel()
        XCTAssertEqual(retarget.redComponent, middle.redComponent, accuracy: 0.02)
        XCTAssertEqual(retarget.blueComponent, middle.blueComponent, accuracy: 0.02)
        try await clock.advance(by: 0.2)
        let after = try await pixel()
        XCTAssertGreaterThan(after.greenComponent, 0.4)
        XCTAssertEqual(surface.outgoingOpacity, 0)
        XCTAssertNil(surface.hitTest(.zero))
        XCTAssertFalse(surface.isAccessibilityElement())
        state.groupID = nil; state.groupID = "life" // Reverse before a render.
        _ = try await fixture.capture(scale: 2)
        try await clock.advance(by: 0.2)
        _ = try await fixture.capture(scale: 2)
        XCTAssertEqual(surface.outgoingOpacity, 0, "An out-and-back must not retain a pending bitmap forever")
        XCTAssertFalse(fixture.window.isVisible)
    }

    func testTransparentViewportFadesIncomingInkInsteadOfShowingItImmediately() async throws {
        let clock = TaskContentTestClock()
        defer { clock.restore() }
        let state = TaskPanelState(scope: "all")
        let host = TransparentInkHostView(state: state, size: CGSize(width: 240, height: 160))
        let fixture = OffscreenFixture(host, size: CGSize(width: 240, height: 160), opaqueWhite: false)
        defer { fixture.close() }

        let before = try await fixture.capture(scale: 2)
        if let dir = TestArtifacts.optionalDirectory(subdir: "content-presentation") {
            try before.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("transparent-before-20261104.png"))
        }
        state.scope = "today"
        let start = try await fixture.capture(scale: 2)
        if let dir = TestArtifacts.optionalDirectory(subdir: "content-presentation") {
            try start.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("transparent-start-20261104.png"))
        }
        let incoming = try XCTUnwrap(start.colorAt(x: 320, y: 160))
        let background = try XCTUnwrap(start.colorAt(x: 440, y: 40))
        XCTAssertEqual(incoming.redComponent, background.redComponent, accuracy: 0.01)
        XCTAssertEqual(incoming.greenComponent, background.greenComponent, accuracy: 0.01)
        XCTAssertEqual(incoming.blueComponent, background.blueComponent, accuracy: 0.01,
                       "Incoming ink must be invisible at the start even with no opaque backdrop")
        try await clock.advance(by: 0.09)
        let middle = try await fixture.capture(scale: 2)
        if let dir = TestArtifacts.optionalDirectory(subdir: "content-presentation") {
            try middle.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("transparent-middle-20261104.png"))
        }
        for x in [120, 320] {
            let alpha = middle.colorAt(x: x, y: 160)!.alphaComponent
            XCTAssertGreaterThan(alpha, 0.2)
            XCTAssertLessThan(alpha, 0.8, "Both outgoing and incoming ink must have intermediate alpha")
        }
        try await clock.advance(by: 0.12)
        let after = try await fixture.capture(scale: 2)
        XCTAssertEqual(after.colorAt(x: 320, y: 160)!.alphaComponent, 1, accuracy: 0.01)
        XCTAssertEqual(after.colorAt(x: 120, y: 160)!.alphaComponent, 0, accuracy: 0.01)
        XCTAssertFalse(fixture.window.isVisible)
    }

    private func region(_ image: NSBitmapImageRep, height: CGFloat) -> Data {
        // Main task viewport only: exclude the summary/toolbar and composer.
        var data = Data()
        let left = 32, top = 180
        let right = image.pixelsWide - 32
        let bottom = Int((height - 80) * 2)
        for y in top..<bottom {
            data.append(image.bitmapData! + y * image.bytesPerRow + left * 4, count: (right - left) * 4)
        }
        return data
    }

    func testAllSwitchRendersAnIntermediateMainListAppearance() async throws {
        let clock = TaskContentTestClock()
        defer { clock.restore() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-content-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        _ = try store.addTask(title: "Today sample", category: "work", dueDate: Date().dotistDay)
        _ = try store.addTask(title: "Tomorrow sample", category: "work",
                              dueDate: Calendar.current.date(byAdding: .day, value: 1, to: Date())!.dotistDay)
        let model = try AppModel(store: store)
        let defaults = try makeTestDefaults(prefix: "content")
        let state = TaskPanelState(groupID: "work", scope: "today", collapseStore: TaskGroupCollapseStore(defaults: defaults))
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
        let fixture = OffscreenFixture(panel, size: CGSize(width: 520, height: 620), opaqueWhite: true)
        defer { fixture.close() }

        let before = region(try await fixture.capture(scale: 2), height: 620)
        state.scope = "all"
        _ = try await fixture.capture(scale: 2)
        try await clock.advance(by: 0.06)
        let middle = region(try await fixture.capture(scale: 2), height: 620)
        try await clock.advance(by: 0.14)
        let after = region(try await fixture.capture(scale: 2), height: 620)
        XCTAssertNotEqual(before, after)
        XCTAssertNotEqual(middle, before)
        XCTAssertNotEqual(middle, after, "All must render a real intermediate list appearance, not replace content instantly")
        XCTAssertFalse(fixture.window.isVisible)
    }

    func testEverySelectionDimensionUsesOneRenderedTransitionAtBothSizes() async throws {
        let clock = TaskContentTestClock()
        defer { clock.restore() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-content-matrix-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        _ = try store.updateGroup("work", name: "Work")
        _ = try store.updateGroup("life", name: "Life")
        let today = Date().dotistDay
        let tomorrowDate = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        let tomorrow = tomorrowDate.dotistDay
        let sameWeek = Calendar.current.isDate(Date(), equalTo: tomorrowDate, toGranularity: .weekOfYear)
        let a = try store.addTask(title: "Prepare proposal #alpha", category: "work", dueDate: today)
        let b = try store.addTask(title: "Review release #beta", category: "work", dueDate: tomorrow)
        let c = try store.addTask(title: "Undated research #alpha", category: "work")
        let d = try store.addTask(title: "Buy groceries #alpha", category: "life", dueDate: today)
        let e = try store.addTask(title: "Plan weekend #beta", category: "life", dueDate: tomorrow)
        let done = try store.addTask(title: "Completed note", category: "work", dueDate: today)
        _ = try store.patchTask(id: done.id, completed: true)
        var patch = DotistSettingsPatch(); patch.language = "en"
        _ = try store.updateSettings(patch)
        let model = try AppModel(store: store)
        var records = ["viewport\tselection\trowCount\tmiddleDiffersFromBefore\tmiddleDiffersFromAfter"]

        for size in [CGSize(width: 520, height: 620), CGSize(width: 364, height: 440)] {
            let defaults = try makeTestDefaults(prefix: "content-matrix")
            let state = TaskPanelState(groupID: "work", scope: "today", collapseStore: TaskGroupCollapseStore(defaults: defaults))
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
            let fixture = OffscreenFixture(panel, size: size, opaqueWhite: true)
            defer { fixture.close() }
            _ = try await fixture.capture(scale: 2)
            let scroll = panel.taskScrollView
            let windowFrame = fixture.window.frame

            let steps: [(String, () -> Void, Set<String>)] = [
                ("all", { state.scope = "all" }, [a.id, b.id, c.id, done.id]),
                ("tomorrow", { state.scope = "tomorrow" }, [b.id]),
                ("today", { state.scope = "today" }, [a.id]),
                ("week", { state.scope = "week" }, sameWeek ? [a.id, b.id] : [a.id]),
                ("nextweek", { state.scope = "nextweek" }, sameWeek ? [] : [b.id]),
                ("next7", { state.scope = "next7" }, [a.id, b.id]),
                ("range-start", { state.customStart = today; state.customEnd = today }, [a.id]),
                ("range-end", { state.customEnd = tomorrow }, [a.id, b.id]),
                ("group-life", { state.groupID = "life" }, [d.id, e.id]),
                ("tag-alpha", { state.activeTag = "alpha" }, [d.id]),
                ("empty", { state.activeTag = "missing" }, []),
                ("nonempty", { state.activeTag = nil }, [d.id, e.id]),
                ("all-groups", { state.groupID = nil }, [a.id, b.id, d.id, e.id]),
                ("clear-range", { state.scope = "all"; state.customStart = nil; state.customEnd = nil }, [a.id, b.id, c.id, d.id, e.id, done.id]),
                ("overdue-empty", { state.scope = "overdue" }, []),
                ("undated", { state.scope = "undated" }, [c.id]),
                ("done", { state.scope = "done" }, [done.id])
            ]
            for (name, select, expected) in steps {
                let beforeImage = try await fixture.capture(scale: 2)
                let before = region(beforeImage, height: size.height)
                select()
                _ = try await fixture.capture(scale: 2)
                try await clock.advance(by: 0.06)
                let middleImage = try await fixture.capture(scale: 2)
                let middle = region(middleImage, height: size.height)
                panel.refreshCachedFramesFromTable()
                let middleFrames = Dictionary(panel.rowFrames.map { ($0.task.id, $0.frame) }, uniquingKeysWith: { _, latest in latest })
                let surface = panel.contentTransitionView
                XCTAssertGreaterThan(surface.outgoingOpacity, 0.5, name + " outgoing midpoint")
                try await clock.advance(by: 0.06)
                let incomingImage = try await fixture.capture(scale: 2)
                let incoming = region(incomingImage, height: size.height)
                XCTAssertGreaterThan(surface.outgoingOpacity, 0)
                XCTAssertLessThan(surface.outgoingOpacity, 0.5, name + " incoming midpoint")
                try await clock.advance(by: 0.08)
                try await Task.sleep(for: .milliseconds(50))
                let afterImage = try await fixture.capture(scale: 2)
                let after = region(afterImage, height: size.height)
                panel.refreshCachedFramesFromTable()
                let rows = panel.rowFrames
                let context = "\(Int(size.width))x\(Int(size.height)): \(name)"
                XCTAssertNotEqual(middle, before, context)
                XCTAssertNotEqual(middle, after, context + " must render a middle frame")
                XCTAssertNotEqual(incoming, before, context + " incoming midpoint")
                XCTAssertNotEqual(incoming, after, context + " incoming midpoint")
                XCTAssertEqual(surface.outgoingOpacity, 0, context + " must release outgoing pixels")
                XCTAssertEqual(Set(rows.map { $0.task.id }), expected, context + " must expose only the latest rows")
                XCTAssertEqual(rows.count, expected.count, context + " must not duplicate row frames")
                XCTAssertTrue(rows.allSatisfy { abs($0.frame.height - 32) <= 0.5 }, context)
                XCTAssertEqual(Dictionary(rows.map { ($0.task.id, $0.frame) }, uniquingKeysWith: { _, latest in latest }), middleFrames,
                               context + " opacity must not move interactive geometry")
                XCTAssertTrue(fixture.descendants(NSScrollView.self).contains { $0 === scroll })
                XCTAssertEqual(scroll.contentView.bounds.origin, .zero, context + " must retain native scroll position")
                XCTAssertEqual(fixture.window.frame, windowFrame)
                XCTAssertFalse(fixture.window.isVisible)
                records.append("\(Int(size.width))x\(Int(size.height))\t\(name)\t\(rows.count)\t\(middle != before)\t\(middle != after)")
                if ["all", "group-life", "empty", "done"].contains(name),
                   let dir = TestArtifacts.optionalDirectory(subdir: "content-presentation") {
                    for (stage, image) in [("before", beforeImage), ("middle", middleImage), ("incoming", incomingImage), ("after", afterImage)] {
                        try image.representation(using: .png, properties: [:])?.write(to:
                            dir.appendingPathComponent("unified-\(name)-\(Int(size.height))-\(stage)-20261104.png"))
                    }
                }
            }
        }
        if let dir = TestArtifacts.optionalDirectory(subdir: "content-presentation") {
            try records.joined(separator: "\n").write(to: dir.appendingPathComponent("unified-content-frames-20261104.tsv"), atomically: true, encoding: .utf8)
        }
    }

    func testReduceMotionAndDragDiscardOutgoingPixelsImmediately() async throws {
        let clock = TaskContentTestClock()
        defer { clock.restore() }
        let state = TaskPanelState(scope: "all")
        let host = SwatchHostView(state: state, size: CGSize(width: 240, height: 160))
        let fixture = OffscreenFixture(host, size: CGSize(width: 240, height: 160))
        defer { fixture.close() }

        _ = try await fixture.capture(scale: 2)
        let surface = host.transitionView
        state.scope = "today"
        _ = try await fixture.capture(scale: 2)
        try await clock.advance(by: 0.04)
        XCTAssertGreaterThan(surface.outgoingOpacity, 0)
        host.dragging = true
        _ = try await fixture.capture(scale: 2)
        XCTAssertEqual(surface.outgoingOpacity, 0, "A drag/Reduce Motion change must remove outgoing pixels immediately")
        XCTAssertEqual(surface.opacity?.value, 1)
        host.dragging = false
        _ = try await fixture.capture(scale: 2)
        state.groupID = "life"
        _ = try await fixture.capture(scale: 2)
        XCTAssertEqual(surface.outgoingOpacity, 1)
        LayoutMotionInputs.testOverride?.reduceMotion = true
        try await clock.advance(by: 0.02)
        XCTAssertEqual(surface.outgoingOpacity, 0, "Enabling system Reduce Motion must cancel an active fade")
        XCTAssertEqual(surface.opacity?.value, 1)
    }

    func testFastModelDateAndPanelGroupSwitchesKeepLatestRowsScrollDraftAndSelection() async throws {
        try await verifyFastModelDateAndPanelGroupSwitches(editing: true)
    }

    func testFastModelDateAndPanelGroupSwitchesRenderIntermediateListPixels() async throws {
        try await verifyFastModelDateAndPanelGroupSwitches(editing: false)
    }

    private func verifyFastModelDateAndPanelGroupSwitches(editing: Bool) async throws {
        let clock = TaskContentTestClock()
        defer { clock.restore() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-content-fast-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        var lifeIDs: [String] = []
        for group in ["work", "life"] {
            for index in 0..<24 {
                let task = try store.addTask(title: "\(group) task \(index)", category: group, dueDate: Date().dotistDay)
                if group == "life" { lifeIDs.append(task.id) }
            }
        }
        let model = try AppModel(store: store)
        let defaults = try makeTestDefaults(prefix: "content-fast")
        let state = TaskPanelState(groupID: "work", scope: "all", collapseStore: TaskGroupCollapseStore(defaults: defaults))
        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        let fixture = OffscreenFixture(panel, size: CGSize(width: 364, height: 440), opaqueWhite: true)
        defer { fixture.close() }

        _ = try await fixture.capture(scale: 2)
        let scroll = panel.taskScrollView
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 64))
        scroll.reflectScrolledClipView(scroll.contentView)
        let editor: NSTextView?
        if editing {
            let field = panel.composerField
            XCTAssertTrue(fixture.window.makeFirstResponder(field))
            let fieldEditor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            fieldEditor.insertText("Keep this draft", replacementRange: NSRange(location: NSNotFound, length: 0))
            editor = fieldEditor
        } else {
            editor = nil
        }

        let windowFrame = fixture.window.frame
        model.scope = "today" // Menu/keyboard routes are bridged into panel state.
        _ = try await fixture.capture(scale: 2)
        XCTAssertEqual(state.scope, "today")
        try await clock.advance(by: 0.04)
        for index in 0..<20 {
            state.groupID = index.isMultiple(of: 2) ? "work" : "life"
            state.scope = index.isMultiple(of: 2) ? "today" : "all"
        }
        state.groupID = "life"; state.scope = "all"
        _ = try await fixture.capture(scale: 2)
        panel.refreshCachedFramesFromTable()
        XCTAssertEqual(Set(panel.rowFrames.map { $0.task.id }), Set(lifeIDs))
        XCTAssertEqual(panel.rowFrames.count, 24)

        let selection = panel.selection
        selection.update { $0.click(lifeIDs[0], order: lifeIDs, shift: false, command: true) }
        try await clock.advance(by: 0.04)
        let surface = panel.contentTransitionView
        XCTAssertGreaterThan(surface.outgoingOpacity, 0)
        XCTAssertLessThan(surface.outgoingOpacity, 1)
        let middle = editing ? nil : region(try await fixture.capture(scale: 2), height: 440)
        try await clock.advance(by: TaskContentTransitionView.duration)
        XCTAssertEqual(surface.outgoingOpacity, 0)
        XCTAssertEqual(surface.opacity?.value, 1)
        let finalBitmap = try await fixture.capture(scale: 2)
        if let middle {
            let after = region(finalBitmap, height: 440)
            XCTAssertNotEqual(middle, after, "A rapid retarget must still paint an intermediate list appearance")
        }
        panel.refreshCachedFramesFromTable()
        XCTAssertEqual(Set(panel.rowFrames.map { $0.task.id }), Set(lifeIDs))
        XCTAssertTrue(panel.rowFrames.allSatisfy { abs($0.frame.height - 32) <= 0.5 })
        XCTAssertEqual(selection.value.ids, [lifeIDs[0]], "Presentation ticks must not reset row selection")
        XCTAssertEqual(scroll.contentView.bounds.minY, 64, accuracy: 0.5)
        XCTAssertTrue(fixture.descendants(NSScrollView.self).contains { $0 === scroll })
        if let editor {
            XCTAssertTrue(fixture.window.firstResponder === editor)
            XCTAssertEqual(editor.string, "Keep this draft")
        }
        XCTAssertEqual(fixture.window.frame, windowFrame)
        XCTAssertFalse(fixture.window.isVisible)
    }

    func testReducedMotionHasNoIntermediateDateGroupOrEmptyAppearance() async throws {
        let clock = TaskContentTestClock(reduceMotion: true)
        defer { clock.restore() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-content-reduced-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        _ = try store.addTask(title: "Work today", category: "work", dueDate: Date().dotistDay)
        _ = try store.addTask(title: "Life today", category: "life", dueDate: Date().dotistDay)
        let model = try AppModel(store: store)
        let defaults = try makeTestDefaults(prefix: "content-reduced")
        let state = TaskPanelState(groupID: "work", scope: "today", collapseStore: TaskGroupCollapseStore(defaults: defaults))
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
        let fixture = OffscreenFixture(panel, size: CGSize(width: 364, height: 440), opaqueWhite: true)
        defer { fixture.close() }

        _ = try await fixture.capture(scale: 2)
        for change in [{ state.scope = "all" }, { state.groupID = "life" }, { state.activeTag = "missing" }] {
            change()
            let immediate = region(try await fixture.capture(scale: 2), height: 440)
            XCTAssertFalse(clock.hasActiveTimer)
            clock.elapseWithoutAnimation(by: 0.2)
            let later = region(try await fixture.capture(scale: 2), height: 440)
            XCTAssertEqual(immediate, later, "Reduce Motion must paint the final query immediately")
        }
        panel.refreshCachedFramesFromTable()
        XCTAssertTrue(panel.rowFrames.isEmpty)
        XCTAssertFalse(fixture.window.isVisible)
    }

    func testDirectionalGroupTransitionPreservesOrientationExcludesOuterBackdropAndSlidesByGroupOrder() async throws {
        let clock = TaskContentTestClock()
        defer { clock.restore() }

        let outer = FlippedView(frame: CGRect(x: 0, y: 0, width: 240, height: 160))
        outer.wantsLayer = true
        // Distinct magenta outer glass tint that must NOT be baked into the list snapshot.
        outer.layer?.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1).cgColor

        let state = TaskPanelState(groupID: "work", scope: "all")
        let listHost = FlippedView(frame: outer.bounds)
        listHost.wantsLayer = true
        listHost.layer?.masksToBounds = true
        outer.addSubview(listHost)

        let contentView = FlippedView(frame: listHost.bounds)
        contentView.wantsLayer = true
        // Use a real NSView (like NSTableView rows) positioned near the TOP (y = 10..40 in FlippedView).
        let topBarView = FlippedView(frame: CGRect(x: 20, y: 10, width: 200, height: 30))
        topBarView.wantsLayer = true
        topBarView.layer?.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).cgColor
        contentView.addSubview(topBarView)
        listHost.addSubview(contentView)

        let opacity = TaskContentTransitionOpacity()
        var recordedOffsets: [CGFloat] = []
        opacity.onMotionChanged = { value, offsetY in
            recordedOffsets.append(offsetY)
            contentView.alphaValue = CGFloat(max(0.001, value))
            contentView.layer?.transform = abs(offsetY) > 0.01
                ? CATransform3DMakeTranslation(0, offsetY, 0)
                : CATransform3DIdentity
        }
        let transitionView = TaskContentTransitionView(frame: listHost.bounds)
        transitionView.opacity = opacity
        transitionView.groupDirectionProvider = { from, to in
            let order: [String?] = [nil, "work", "life"]
            guard let oldIdx = order.firstIndex(of: from),
                  let newIdx = order.firstIndex(of: to),
                  oldIdx != newIdx else { return 0 }
            return newIdx > oldIdx ? 1 : -1
        }
        listHost.addSubview(transitionView)
        transitionView.update(state: state, selection: TaskContentSelection(state: state), disabled: false)

        let fixture = OffscreenFixture(outer, size: CGSize(width: 240, height: 160), opaqueWhite: false)
        defer { fixture.close() }
        let beforeImg = try await fixture.capture(scale: 2)
        // Sanity check before transition: top bar is red at y=50, bottom is outer magenta at y=270.
        let beforeTop = try XCTUnwrap(beforeImg.colorAt(x: 240, y: 50)?.usingColorSpace(.deviceRGB))
        let beforeBottom = try XCTUnwrap(beforeImg.colorAt(x: 240, y: 270)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(beforeTop.redComponent, 0.85, "Sanity: topBarView starts at visual top")
        XCTAssertGreaterThan(beforeBottom.blueComponent, 0.85, "Sanity: bottom starts as outer magenta")

        // Switch downward in group order: work -> life (+1 direction).
        // Capture happens on state.groupID willSet (while old red bar + magenta backdrop are live),
        // then incoming group updates outer glass tint to green and incoming bar to blue.
        state.groupID = "life"
        DotistMotion.disableActions {
            outer.layer?.backgroundColor = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1).cgColor
            topBarView.layer?.backgroundColor = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1).cgColor
        }
        transitionView.update(state: state, selection: TaskContentSelection(state: state), disabled: false)

        let startImg = try await fixture.capture(scale: 2)
        // At t=0:
        // 1) Top bar (y=25pt => pixel y=50 at 2x) must still show outgoing RED (not vertically flipped to bottom).
        let topPixel = try XCTUnwrap(startImg.colorAt(x: 240, y: 50)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(topPixel.redComponent, 0.85, "Outgoing snapshot must preserve top-down orientation")
        // 2) Bottom area (y=135pt => pixel y=270 at 2x) must show NEW GREEN outer backdrop, NOT old magenta!
        let bottomPixel = try XCTUnwrap(startImg.colorAt(x: 240, y: 270)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(bottomPixel.greenComponent, 0.85, "Snapshot must stay transparent and never bake in old outer glass color")
        XCTAssertLessThan(bottomPixel.redComponent, 0.15, "Old magenta outer backdrop must not bleed into snapshot")
        // 3) Moving down in group order starts incoming content below (+offsetY > 0).
        XCTAssertTrue(recordedOffsets.contains(where: { $0 > 5 }), "Moving down in group order should slide incoming upward from +offsetY")

        try await clock.advance(by: 0.08)
        XCTAssertGreaterThan(opacity.offsetY, 0, "Mid-transition moving down should retain positive incoming offset")
        XCTAssertLessThan(opacity.offsetY, 10, "Mid-transition incoming offset should decay toward 0")
        let midImg = try await fixture.capture(scale: 2)
        // Incoming blue bar (rest y=10..40pt => 20..80px) must be visually BELOW its rest position (blue visible at y=86px > 80px),
        // while outgoing red bar must have shifted visually ABOVE its rest position (red visible at y=14px < 20px).
        let belowRest = try XCTUnwrap(midImg.colorAt(x: 240, y: 86)?.usingColorSpace(.deviceRGB))
        let aboveRest = try XCTUnwrap(midImg.colorAt(x: 240, y: 14)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(belowRest.blueComponent, 0.15, "Incoming bar must slide upward from visually below rest position")
        XCTAssertGreaterThan(aboveRest.redComponent, 0.15, "Outgoing bar must glide visually upward above rest position")

        try await clock.advance(by: 0.14)
        XCTAssertEqual(opacity.offsetY, 0, accuracy: 0.001)
        XCTAssertEqual(transitionView.outgoingOpacity, 0)

        // Switch upward in group order: life -> work (-1 direction).
        recordedOffsets.removeAll()
        state.groupID = "work"
        transitionView.update(state: state, selection: TaskContentSelection(state: state), disabled: false)
        _ = try await fixture.capture(scale: 2)
        XCTAssertTrue(recordedOffsets.contains(where: { $0 < -5 }), "Moving up in group order should slide incoming downward from -offsetY")
        try await clock.advance(by: 0.22)
        XCTAssertEqual(opacity.offsetY, 0, accuracy: 0.001)
    }

    func testAllAndGroupSwitchUsesPureCrossfadeWithoutVerticalSlideWhileSiblingGroupsStillSlide() async throws {
        let clock = TaskContentTestClock()
        defer { clock.restore() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-all-work-slide-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        _ = try store.updateGroup("work", name: "Work")
        _ = try store.updateGroup("life", name: "Life")
        _ = try store.addTask(title: "Work item A", category: "work")
        _ = try store.addTask(title: "Life item B", category: "life")
        let model = try AppModel(store: store)
        let defaults = try makeTestDefaults(prefix: "all-work-slide")
        let state = TaskPanelState(groupID: nil, scope: "all", collapseStore: TaskGroupCollapseStore(defaults: defaults))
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
        let fixture = OffscreenFixture(panel, size: CGSize(width: 364, height: 480), opaqueWhite: true)
        defer { fixture.close() }
        _ = try await fixture.capture(scale: 2)

        // 1) All (nil) -> Work: must NOT slide vertically (would split identical Work header & tasks into double-vision ghosts).
        state.groupID = "work"
        _ = try await fixture.capture(scale: 2)
        XCTAssertEqual(panel.contentTransitionOpacity.offsetY, 0, accuracy: 0.001, "All -> Work must start with zero vertical slide")
        try await clock.advance(by: 0.08)
        XCTAssertGreaterThan(panel.contentTransitionView.outgoingOpacity, 0.2)
        XCTAssertLessThan(panel.contentTransitionView.outgoingOpacity, 0.8)
        XCTAssertEqual(panel.contentTransitionOpacity.offsetY, 0, accuracy: 0.001, "All -> Work must stay at zero vertical offset mid-transition")
        XCTAssertEqual(panel.taskScrollView.layer?.transform.m42 ?? 0, 0, accuracy: 0.001)
        XCTAssertEqual(panel.contentTransitionView.layer?.transform.m42 ?? 0, 0, accuracy: 0.001)
        try await clock.advance(by: 0.14)
        XCTAssertEqual(panel.contentTransitionView.outgoingOpacity, 0)

        // 2) Work -> All (nil): must NOT slide vertically either.
        state.groupID = nil
        _ = try await fixture.capture(scale: 2)
        XCTAssertEqual(panel.contentTransitionOpacity.offsetY, 0, accuracy: 0.001, "Work -> All must start with zero vertical slide")
        try await clock.advance(by: 0.08)
        XCTAssertGreaterThan(panel.contentTransitionView.outgoingOpacity, 0.2)
        XCTAssertEqual(panel.contentTransitionOpacity.offsetY, 0, accuracy: 0.001, "Work -> All must stay at zero vertical offset mid-transition")
        try await clock.advance(by: 0.14)
        XCTAssertEqual(panel.contentTransitionView.outgoingOpacity, 0)

        // 3) Paired positive case: sibling groups Work -> Life -> Work still slide directionally.
        state.groupID = "work"
        _ = try await fixture.capture(scale: 2)
        try await clock.advance(by: 0.22)

        state.groupID = "life"
        _ = try await fixture.capture(scale: 2)
        try await clock.advance(by: 0.08)
        XCTAssertGreaterThan(panel.contentTransitionOpacity.offsetY, 1.0, "Sibling switch Work -> Life must still slide upward from +offsetY")
        try await clock.advance(by: 0.14)

        state.groupID = "work"
        _ = try await fixture.capture(scale: 2)
        try await clock.advance(by: 0.08)
        XCTAssertLessThan(panel.contentTransitionOpacity.offsetY, -1.0, "Sibling switch Life -> Work must still slide downward from -offsetY")
        try await clock.advance(by: 0.14)
        XCTAssertEqual(panel.contentTransitionOpacity.offsetY, 0, accuracy: 0.001)
    }

    func testLiveVisibleAllAndGroupSwitchUsesLiveTableDiffWithoutSnapshotOrAlphaDip() async throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else {
            throw XCTSkip("Live visible window check requires a WindowServer display")
        }
        let clock = TaskContentTestClock()
        defer { clock.restore() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-live-diff-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        _ = try store.updateGroup("work", name: "Work")
        _ = try store.updateGroup("life", name: "Life")
        let emptyGroup = try store.addGroup(name: "Empty")
        _ = try store.addTask(title: "Work task 1", category: "work")
        _ = try store.addTask(title: "Life task 1", category: "life")
        let model = try AppModel(store: store)
        let defaults = try makeTestDefaults(prefix: "live-diff")
        let state = TaskPanelState(groupID: nil, scope: "all", collapseStore: TaskGroupCollapseStore(defaults: defaults))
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
        let window = NSWindow(
            contentRect: CGRect(x: -4000, y: -4000, width: 364, height: 480),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = panel
        panel.frame = CGRect(x: 0, y: 0, width: 364, height: 480)
        window.orderFront(nil)
        defer { window.close() }
        panel.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()

        XCTAssertTrue(panel.canUseLiveGroupDiff(from: nil, to: "work"), "Visible All -> Work must use live table diff")
        XCTAssertTrue(panel.canUseLiveGroupDiff(from: nil, to: "life"), "Visible All -> Life must use live table diff")
        XCTAssertFalse(panel.canUseLiveGroupDiff(from: "work", to: "life"), "Disjoint Work -> Life must use snapshot transition")
        XCTAssertFalse(panel.canUseLiveGroupDiff(from: nil, to: emptyGroup.id), "All -> Empty group must fall back to empty-state transition")

        let workHeaderBefore = try XCTUnwrap(panel.taskTableView.view(atColumn: 0, row: 0, makeIfNecessary: false))
        let workTaskBefore = try XCTUnwrap(panel.taskTableView.view(atColumn: 0, row: 1, makeIfNecessary: false))

        // Switch All -> Work: must NOT snapshot, must keep taskScrollView at alpha 1.0, and keep Work cells mounted.
        state.groupID = "work"
        XCTAssertFalse(panel.contentTransitionView.isTransitioning, "All -> Work must bypass full-viewport snapshot completely")
        XCTAssertEqual(panel.taskScrollView.alphaValue, 1.0, accuracy: 0.001, "Live table must stay at 1.0 opacity with zero Porter-Duff dip")
        await withCheckedContinuation { cont in DispatchQueue.main.async { cont.resume() } }
        panel.layoutSubtreeIfNeeded()
        XCTAssertFalse(panel.contentTransitionView.isTransitioning)
        XCTAssertEqual(panel.taskScrollView.alphaValue, 1.0, accuracy: 0.001)
        let workHeaderAfter = try XCTUnwrap(panel.taskTableView.view(atColumn: 0, row: 0, makeIfNecessary: false))
        let workTaskAfter = try XCTUnwrap(panel.taskTableView.view(atColumn: 0, row: 1, makeIfNecessary: false))
        XCTAssertTrue(workHeaderBefore === workHeaderAfter, "Work group header view must stay mounted without rebuild flash")
        XCTAssertTrue(workTaskBefore === workTaskAfter, "Work task row view must stay mounted without rebuild flash")

        // Switch Work -> All: still live diff, zero snapshot, Work views stay mounted.
        state.groupID = nil
        XCTAssertFalse(panel.contentTransitionView.isTransitioning)
        XCTAssertEqual(panel.taskScrollView.alphaValue, 1.0, accuracy: 0.001)
        await withCheckedContinuation { cont in DispatchQueue.main.async { cont.resume() } }
        panel.layoutSubtreeIfNeeded()
        XCTAssertFalse(panel.contentTransitionView.isTransitioning)
        XCTAssertEqual(panel.taskScrollView.alphaValue, 1.0, accuracy: 0.001)
        XCTAssertTrue(panel.taskTableView.view(atColumn: 0, row: 0, makeIfNecessary: false) === workHeaderAfter)
        XCTAssertTrue(panel.taskTableView.view(atColumn: 0, row: 1, makeIfNecessary: false) === workTaskAfter)

        // Paired positive case: Disjoint Work -> Life still captures snapshot AND hides live table atomically (no 1-frame double-stack).
        state.groupID = "work"
        await withCheckedContinuation { cont in DispatchQueue.main.async { cont.resume() } }
        state.groupID = "life"
        XCTAssertTrue(panel.contentTransitionView.isTransitioning, "Disjoint Work -> Life should still use viewport transition")
        XCTAssertLessThanOrEqual(panel.taskScrollView.alphaValue, 0.01, "Live table must hide atomically on snapshot capture to prevent 1-frame double-stack")
        panel.contentTransitionView.stop(publishOpacity: true)
    }
}
