import AppKit
import Combine
import XCTest
@testable import DotistApp

@MainActor
final class SettingsMotionTests: XCTestCase {
    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private func descendants<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
        var result: [T] = []
        if let match = root as? T { result.append(match) }
        for subview in root.subviews {
            result.append(contentsOf: descendants(of: type, in: subview))
        }
        return result
    }

    /// A cancellation-insensitive suspended clock proves generation checks, not
    /// merely Task.sleep's cooperative cancellation, prevent stale feedback.
    private final class Sleeper {
        struct Wait {
            let continuation: CheckedContinuation<Void, Never>
            let returned: XCTestExpectation
        }
        var waits: [Wait] = []
        private var next: XCTestExpectation?
        func expectNextWait() -> XCTestExpectation {
            let expectation = XCTestExpectation(description: "Feedback timer suspended")
            next = expectation
            return expectation
        }
        func wait(_ duration: Duration) async {
            let returned = XCTestExpectation(description: "Suspended timer returned")
            await withCheckedContinuation { continuation in
                waits.append(Wait(continuation: continuation, returned: returned))
                next?.fulfill(); next = nil
            }
            returned.fulfill()
        }
        func releaseFirst() -> [XCTestExpectation] {
            guard !waits.isEmpty else { XCTFail("No suspended timer"); return [] }
            let first = waits.removeFirst(); first.continuation.resume()
            return [first.returned]
        }
    }

    func testSearchWaitsForActualTargetLayoutAndReduceMotionKeepsResult() async {
        let sleeper = Sleeper()
        let feedback = SettingsSearchFeedback(sleep: { await sleeper.wait($0) })
        feedback.motion = SettingsMotion(reduceMotion: true)
        var located: [String] = []
        let sleeping = sleeper.expectNextWait()
        feedback.select("appearance.字体")
        feedback.layoutReady(["general.语言"]) { _, _ in XCTFail("Wrong module is not ready") }
        XCTAssertNil(feedback.emphasized)
        feedback.layoutReady(["appearance.字体"]) { target, duration in
            XCTAssertNil(duration); located.append(target)
        }
        feedback.layoutReady(["appearance.字体"]) { _, _ in XCTFail("Must not scroll twice") }
        XCTAssertEqual(located, ["appearance.字体"])
        XCTAssertEqual(feedback.emphasized, "appearance.字体")
        await fulfillment(of: [sleeping], timeout: 2)
        let cleared = expectation(description: "Feedback emphasis cleared")
        let observation = feedback.$emphasized.dropFirst().filter { $0 == nil }
            .receive(on: DispatchQueue.main)
            .sink { _ in cleared.fulfill() }
        await fulfillment(of: sleeper.releaseFirst() + [cleared], timeout: 2)
        XCTAssertNil(feedback.emphasized)
        withExtendedLifetime(observation) {}
    }

    func testRapidSearchAndCancellationCannotResurrectOrEraseNewFeedback() async {
        for reason in ["query edit", "clear", "navigation", "close"] {
            let sleeper = Sleeper()
            let feedback = SettingsSearchFeedback(sleep: { await sleeper.wait($0) })
            let oldSleeping = sleeper.expectNextWait()
            feedback.select("old")
            feedback.layoutReady(["old"]) { _, duration in XCTAssertNotNil(duration) }
            await fulfillment(of: [oldSleeping], timeout: 2)
            feedback.cancel()
            feedback.layoutReady(["old"]) { _, _ in XCTFail(reason) }
            XCTAssertNil(feedback.request); XCTAssertNil(feedback.emphasized)
            let newSleeping = sleeper.expectNextWait()
            feedback.select("new")
            feedback.layoutReady(["new"]) { _, _ in }
            await fulfillment(of: [newSleeping], timeout: 2)
            await fulfillment(of: sleeper.releaseFirst(), timeout: 2)
            XCTAssertEqual(feedback.emphasized, "new", reason)
            feedback.cancel()
            await fulfillment(of: sleeper.releaseFirst(), timeout: 2)
            XCTAssertNil(feedback.emphasized)
        }
    }

    func testWindowCloseCancelsOnlyItsOwnHost() {
        _ = NSApplication.shared
        let feedback = SettingsSearchFeedback()
        feedback.select("target")
        let view = SettingsWindowLifetimeView { feedback.cancel() }
        let own = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        let other = NSWindow(contentRect: own.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        own.isReleasedWhenClosed = false; other.isReleasedWhenClosed = false
        own.contentView = view
        other.close()
        XCTAssertNotNil(feedback.request)
        own.close()
        XCTAssertNil(feedback.request)
    }

    func testReducedMotionDisablesEverySettingsTransition() {
        let reduced = SettingsMotion(reduceMotion: true)
        XCTAssertNil(reduced.hoverDuration)
        XCTAssertNil(reduced.selectionDuration)
        XCTAssertNil(reduced.searchDuration)
        XCTAssertNil(reduced.toolbarDuration)

        let normal = SettingsMotion(reduceMotion: false)
        XCTAssertNotNil(normal.hoverDuration)
        XCTAssertNotNil(normal.selectionDuration)
        XCTAssertNotNil(normal.searchDuration)
        XCTAssertNotNil(normal.toolbarDuration)
    }
}
