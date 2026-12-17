import AppKit
import DotistCore
import QuartzCore
import XCTest
@testable import DotistApp

@MainActor
final class PanelShadowTests: XCTestCase {
    private func model() throws -> AppModel {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-shadow-wN3-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return try AppModel(store: TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path))
    }

    func testTaskPanelStateAndOtherPanelsUseExpectedShadowWithoutChildren() throws {
        let model = try model()
        let frame = NSRect(x: 100, y: 100, width: 364, height: 620)
        let panel = DotistPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        let motion = PanelMotion(model: model, panel: panel, size: frame.size, title: { "" },
                                 environment: PanelMotionTestEnvironment().environment)
        defer { motion.stop(); panel.close() }
        let group = GroupPanelController(model: model, groupID: "work", near: frame,
            showViews: {}, showSearch: {}, showSettings: {}, showGroupPanel: { _ in }, didClose: { _ in })
        defer { group.close() }
        XCTAssertFalse(try XCTUnwrap(group.window).hasShadow)
        XCTAssertFalse(try XCTUnwrap(group.window).isOpaque)
        for size in [NSSize(width: 560, height: 112), NSSize(width: 600, height: 372)] {
            let quick = QuickPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            quick.isReleasedWhenClosed = false
            XCTAssertTrue(quick.hasShadow)
            quick.close()
        }
        let area = NSRect(x: 0, y: 0, width: 1440, height: 1000)
        for _ in 0..<3 {
            motion.toggleBubble(in: area, animated: false)
            motion.setHover(true, in: area)
            XCTAssertFalse(panel.hasShadow)
            motion.finishHover(true)
            XCTAssertFalse(panel.hasShadow)
            panel.setFrameOrigin(NSPoint(x: 20, y: 20))
            _ = motion.finishBubbleMove()
            motion.setHover(false, in: area)
            XCTAssertFalse(panel.hasShadow)
            motion.finishHover(false)
            motion.refreshShadow()
            XCTAssertFalse(panel.hasShadow)
            XCTAssertTrue(panel.childWindows?.isEmpty ?? true)
            XCTAssertTrue(group.window?.childWindows?.isEmpty ?? true)
        }
    }

    func testMainAndGroupTaskPanelCreationDisableWindowShadowBeforeMotionIsInstalled() throws {
        // Launching the app delegate opens windows, reads real data and installs
        // global shortcuts. Check only its task-panel construction assignments.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        for file in ["App/DotistApp.swift", "App/TaskPanel.swift"] {
            let source = try String(contentsOf: root.appendingPathComponent("Sources/DotistApp/" + file), encoding: .utf8)
            let creation = try XCTUnwrap(source.range(of: "panel = DotistPanel("))
            let motion = try XCTUnwrap(source.range(of: "motion = PanelMotion(", range: creation.upperBound..<source.endIndex))
            let setup = source[creation.lowerBound..<motion.lowerBound]
            XCTAssertTrue(setup.contains("panel.hasShadow = false"), file)
            XCTAssertFalse(setup.contains("panel.hasShadow = true"), file)
        }
    }

    func testGroupPanelShadowStaysDisabledThroughMotionHoverCancellationAndReduceMotion() throws {
        let model = try model()
        for reduceMotion in [false, true] {
            let clock = LayoutMotionTestClock(reduceMotion: reduceMotion)
            defer { clock.restore() }
            let input = PanelMotionTestEnvironment()
            let group = GroupPanelController(model: model, groupID: "work",
                near: NSRect(x: 100, y: 100, width: 364, height: 620),
                showViews: {}, showSearch: {}, showSettings: {}, showGroupPanel: { _ in }, didClose: { _ in })
            let panel = try XCTUnwrap(group.window as? DotistPanel)
            let motion = try XCTUnwrap(group.motion)
            defer { group.close() }
            motion.environment = input.environment
            if reduceMotion { motion.environment.frameAnimationDuration = { _ in 0 } }
            func check(_ phase: String) {
                XCTAssertFalse(panel.hasShadow, "reduceMotion=\(reduceMotion), \(phase)")
                XCTAssertFalse(panel.isVisible)
                XCTAssertTrue(panel.childWindows?.isEmpty ?? true)
            }
            check("initial expanded")
            for compact in [true, false] {
                motion.toggleBubble(in: input.area)
                check("frame start")
                XCTAssertEqual(try input.frameAnimationDuration(for: panel), reduceMotion ? 0 : (compact ? 0.28 : 0.34))
                for progress in [CGFloat(0.25), 0.5, 0.75] {
                    try input.sampleFrameAnimation(for: panel, progress: progress)
                    check("frame middle")
                }
                try input.completeFrameAnimation(for: panel)
                check("frame end")
                if compact {
                    for hover in [true, false] {
                        motion.setHover(hover, in: input.area)
                        check("hover start/middle")
                        if reduceMotion {
                            XCTAssertFalse(motion.hoverAnimating)
                        } else {
                            XCTAssertTrue(motion.hoverAnimating)
                            motion.finishHover(hover)
                        }
                        check("hover end")
                    }
                }
            }
            // Cancel expansion after a genuine intermediate-size sample.
            motion.toggleBubble(in: input.area, animated: false)
            motion.toggleBubble(in: input.area)
            try input.sampleFrameAnimation(for: panel, progress: 0.5)
            let frame = panel.frame
            motion.stop()
            check("cancelled expansion")
            try input.completeFrameAnimation(for: panel)
            motion.refreshShadow()
            check("late completion")
            XCTAssertEqual(panel.frame, frame)
        }
    }

    func testHiddenPanelFrameRequestsCompleteSynchronouslyWithoutShadowChildren() throws {
        let model = try model()
        let area = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 1000)
        let frame = NSRect(x: area.minX + 20, y: area.minY + 20, width: min(364, area.width), height: min(620, area.height))
        let panel = DotistPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        let input = PanelMotionTestEnvironment(area: area, frameAnimations: .native)
        var environment = input.environment
        var durationRequests = 0
        environment.frameAnimationDuration = { compact in
            durationRequests += 1
            return compact ? 0.28 : 0.34
        }
        XCTAssertNil(environment.animateFrame, "This test must exercise production visibility rules")
        var remembered: [NSRect] = []
        let motion = PanelMotion(model: model, panel: panel, size: frame.size, title: { "" },
                                 environment: environment, rememberFrame: { remembered.append($0) })
        defer { motion.stop(); panel.close() }
        for compact in [true, false] {
            XCTAssertFalse(panel.isVisible)
            // animated=true is intentional: hidden windows still complete now,
            // without requesting a zero or nonzero native animation.
            motion.toggleBubble(in: area, animated: true)
            XCTAssertFalse(motion.animationInProgress)
            XCTAssertEqual(motion.bubble, compact)
            XCTAssertEqual(panel.frame.size, compact ? NSSize(width: 48, height: 48) : frame.size)
            XCTAssertEqual(panel.styleMask.contains(.resizable), !compact)
            XCTAssertFalse(panel.isVisible)
            XCTAssertFalse(panel.hasShadow)
            XCTAssertTrue(panel.childWindows?.isEmpty ?? true)
            XCTAssertEqual(durationRequests, 0, "Do not queue native animations for hidden windows")
            XCTAssertEqual(input.pendingFrameAnimationCount, 0)
        }
        XCTAssertEqual(remembered.count, 1, "Synchronous expansion must still finish its lifecycle handoff")
        XCTAssertEqual(remembered.first?.size, frame.size)
    }

    func testControlledFrameAnimationsKeepWindowShadowDisabledAtIntermediateSizes() throws {
        let model = try model()
        let input = PanelMotionTestEnvironment()
        let frame = NSRect(x: 100, y: 100, width: 364, height: 620)
        let panel = DotistPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        let motion = PanelMotion(model: model, panel: panel, size: frame.size, title: { "" }, environment: input.environment)
        defer { motion.stop(); panel.close() }
        XCTAssertFalse(panel.hasShadow)
        for compact in [true, false] {
            XCTAssertFalse(panel.isVisible)
            XCTAssertNotNil(motion.environment.animateFrame)
            motion.toggleBubble(in: input.area)
            XCTAssertTrue(motion.animationInProgress)
            XCTAssertEqual(input.pendingFrameAnimationCount, 1)
            XCTAssertFalse(panel.hasShadow, "Animation start")
            for progress in [CGFloat(0.25), 0.5, 0.75] {
                try input.sampleFrameAnimation(for: panel, progress: progress)
                XCTAssertTrue(motion.animationInProgress)
                XCTAssertFalse(panel.hasShadow)
                motion.refreshShadow()
                XCTAssertFalse(panel.hasShadow)
                XCTAssertTrue(panel.childWindows?.isEmpty ?? true)
            }
            try input.completeFrameAnimation(for: panel)
            XCTAssertFalse(motion.animationInProgress)
            XCTAssertEqual(motion.bubble, compact)
            XCTAssertEqual(panel.frame.size, compact ? NSSize(width: 48, height: 48) : frame.size)
            XCTAssertFalse(panel.hasShadow)
            XCTAssertTrue(panel.childWindows?.isEmpty ?? true)
        }
        XCTAssertEqual(input.pendingFrameAnimationCount, 0)
    }

    func testQueuedHoverToggleAndStoppedCompletionPreserveShadowPolicy() throws {
        let model = try model()
        let input = PanelMotionTestEnvironment()
        var environment = input.environment
        environment.frameAnimationDuration = { _ in 0 } // Reduce Motion path
        let frame = NSRect(x: 100, y: 100, width: 364, height: 620)
        let panel = DotistPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        let motion = PanelMotion(model: model, panel: panel, size: frame.size, title: { "" }, environment: environment)
        defer { motion.stop(); panel.close() }
        XCTAssertFalse(panel.hasShadow)
        motion.toggleBubble(in: input.area)
        XCTAssertFalse(panel.hasShadow)
        motion.toggleBubble(in: input.area) // ignored while the frame transition runs
        XCTAssertFalse(panel.hasShadow)
        XCTAssertEqual(try input.frameAnimationDuration(for: panel), 0)
        try input.completeFrameAnimation(for: panel)
        motion.setHover(true, in: input.area)
        XCTAssertFalse(panel.hasShadow)
        motion.toggleBubble(in: input.area) // queued until hover finishes
        XCTAssertFalse(panel.hasShadow)
        motion.finishHover(true)
        XCTAssertFalse(motion.bubble)
        XCTAssertFalse(panel.hasShadow)
        try input.completeFrameAnimation(for: panel)
        XCTAssertFalse(panel.hasShadow)
        motion.toggleBubble(in: input.area)
        XCTAssertFalse(panel.hasShadow)
        motion.stop()
        try input.completeFrameAnimation(for: panel)
        motion.refreshShadow()
        XCTAssertFalse(panel.hasShadow)
    }

    #if DEBUG
    func testShadowRefreshContinuesAfterViewUpdatesAndStopsWhenRemoved() throws {
        _ = NSApplication.shared
        let panel = ShadowCountingPanel(contentRect: NSRect(x: 0, y: 0, width: 280, height: 48), styleMask: [.borderless], backing: .buffered, defer: false)
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let view = ShadowInvalidationView()
        defer { view.stop() }
        var now = Date()
        var installedTimer: Timer?
        view.testNow = { now }
        view.installTestTimer = { installedTimer = $0 }
        panel.contentView = view
        let timer = try XCTUnwrap(installedTimer)

        now += 0.3
        view.refresh()
        XCTAssertTrue(installedTimer === timer, "View updates must reuse the active refresh timer")
        let firstCount = panel.invalidations
        now += 0.2
        timer.fire()
        now += 1.0 / 60
        timer.fire()
        XCTAssertEqual(panel.invalidations, firstCount + 2, "Refreshes must continue on each tick after a view update")
        XCTAssertTrue(timer.isValid, "A view update must extend the original deadline")

        now += 0.45
        timer.fire()
        XCTAssertFalse(timer.isValid, "Static surfaces must not keep a refresh timer running")
        let settledCount = panel.invalidations
        timer.fire()
        XCTAssertEqual(panel.invalidations, settledCount)

        view.refresh()
        let closingTimer = try XCTUnwrap(installedTimer)
        XCTAssertTrue(closingTimer.isValid)
        panel.close()
        XCTAssertFalse(closingTimer.isValid)
        let stoppedCount = panel.invalidations
        view.refresh()
        closingTimer.fire()
        XCTAssertEqual(panel.invalidations, stoppedCount)

        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: panel)
        XCTAssertGreaterThan(panel.invalidations, stoppedCount, "Retained settings/search windows must resume refreshing when reopened")
        let reopenedTimer = try XCTUnwrap(installedTimer)
        XCTAssertTrue(reopenedTimer.isValid)
        panel.contentView = nil
        XCTAssertFalse(reopenedTimer.isValid, "Removing the view must stop refreshing")
    }
    #endif
}

private final class ShadowCountingPanel: NSPanel {
    var invalidations = 0
    override func invalidateShadow() {
        invalidations += 1
        super.invalidateShadow()
    }
}
