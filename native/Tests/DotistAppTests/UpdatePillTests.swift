import AppKit
import XCTest
@testable import DotistApp
@testable import DotistCore

@MainActor
final class UpdatePillTests: XCTestCase {
    private func makePanel() throws -> (URL, MainPanelView, NativeUpdater, NSWindow) {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-update-pill-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = try TaskStore(databasePath: dir.appendingPathComponent("tasks.sqlite").path)
        let model = try AppModel(store: store)
        let updater = NativeUpdater(model: model)
        let state = TaskPanelState(scope: "all")
        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {},
            primary: true,
            updater: updater
        )
        let window = DotistPanel(contentRect: panel.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = panel
        panel.layoutSubtreeIfNeeded()
        return (dir, panel, updater, window)
    }

    func testUpdaterCheckCadenceIsFourHoursAndPillRendersAllStatesWithoutToastCollision() throws {
        XCTAssertEqual(NativeUpdater.defaultCheckInterval, 4 * 60 * 60)
        XCTAssertGreaterThan(NativeUpdater.launchBackgroundCheckDelay, 0)

        let (dir, panel, updater, window) = try makePanel()
        defer {
            window.makeFirstResponder(nil)
            window.close()
            try? FileManager.default.removeItem(at: dir)
        }

        // 1. Idle state keeps the floating pill hidden.
        XCTAssertTrue(panel.updatePillButton.isHidden)

        // 2. Available update shows accent pill anchored at bottom-right above composer bar.
        updater.setPresentationForTesting(state: .available, version: "0.4.99")
        panel.updateUpdatePill(animated: false)
        panel.layoutSubtreeIfNeeded()
        XCTAssertFalse(panel.updatePillButton.isHidden)
        XCTAssertEqual(panel.updatePillButton.alphaValue, 1.0, accuracy: 0.01)
        XCTAssertFalse(panel.updatePillButton.isProgressMode)
        XCTAssertTrue(panel.updatePillButton.isEnabled)
        XCTAssertEqual(panel.updatePillButton.frame.height, UpdatePillButton.pillHeight, accuracy: 0.5)
        XCTAssertEqual(panel.updatePillButton.frame.maxX, panel.bounds.width - TaskRowMetrics.inset, accuracy: 0.5)
        XCTAssertEqual(panel.updatePillButton.frame.maxY, panel.composerAreaView.frame.minY - 8, accuracy: 0.5)

        // 3. Downloading switches to Liquid Glass progress ring pill with percentage.
        updater.setPresentationForTesting(state: .downloading, version: "0.4.99", progress: 0.55)
        panel.updateUpdatePill(animated: false)
        panel.layoutSubtreeIfNeeded()
        XCTAssertFalse(panel.updatePillButton.isHidden)
        XCTAssertTrue(panel.updatePillButton.isProgressMode)
        XCTAssertFalse(panel.updatePillButton.isEnabled)
        XCTAssertTrue((panel.updatePillButton.accessibilityLabel() ?? "").contains("55%"))

        // 4. Downloaded switches back to actionable Restart accent pill.
        updater.setPresentationForTesting(state: .downloaded, version: "0.4.99")
        panel.updateUpdatePill(animated: false)
        XCTAssertFalse(panel.updatePillButton.isProgressMode)
        XCTAssertTrue(panel.updatePillButton.isEnabled)

        // 5. Active bottom toast temporarily hides the update pill so they never overlap.
        panel.showNotice("已顺延到今天")
        panel.layoutSubtreeIfNeeded()
        XCTAssertTrue(panel.updatePillButton.isHidden, "Update pill must yield while bottom toast is visible")

        panel.notice = nil
        panel.updateToastVisibility()
        panel.layoutSubtreeIfNeeded()
        XCTAssertFalse(panel.updatePillButton.isHidden, "Update pill must reappear once toast dismisses")
    }
}
