import AppKit
import DotistCore
import XCTest
@testable import DotistApp

@MainActor
final class TodayFocusAndCarryoverTests: XCTestCase {
    private func makeStore(_ prefix: String) throws -> TaskStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return try TaskStore(databasePath: dir.appendingPathComponent("tasks.sqlite").path)
    }

    private func allSubviews(in root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap(allSubviews(in:))
    }

    private func utcDate(_ year: Int, _ month: Int, _ day: Int) -> (Date, Calendar) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = cal.date(from: DateComponents(year: year, month: month, day: day, hour: 9))!
        return (date, cal)
    }

    // MARK: - Core Policy: Top 3 Cap, Midnight Rollover & Morning Carryover

    func testTodayFocusCapsAtThreeRollsOverAtMidnightAndFeedsCarryover() async throws {
        let store = try makeStore("dotist-today-focus-policy")
        let t1 = try store.addTask(title: "One")
        let t2 = try store.addTask(title: "Two")
        let t3 = try store.addTask(title: "Three")
        let t4 = try store.addTask(title: "Four")
        let overdue = try store.addTask(title: "Overdue item", dueDate: "2026-12-15")
        let model = try AppModel(store: store)
        let (day1, cal) = utcDate(2026, 12, 16)
        let (day2, _) = utcDate(2026, 12, 17)

        XCTAssertTrue(model.todayFocusTasks(now: day1, calendar: cal).isEmpty, "Zero priorities must have no placeholder slots")

        XCTAssertEqual(model.addToTodayFocus(t1, now: day1, calendar: cal), .added)
        XCTAssertEqual(model.addToTodayFocus(t2, now: day1, calendar: cal), .added)
        XCTAssertEqual(model.addToTodayFocus(t3, now: day1, calendar: cal), .added)
        XCTAssertEqual(model.addToTodayFocus(t4, now: day1, calendar: cal), .full)
        XCTAssertEqual(model.todayFocusTasks(now: day1, calendar: cal).map(\.id), [t1.id, t2.id, t3.id])

        // Toggle removes an existing priority and frees a slot.
        XCTAssertEqual(model.toggleTodayFocus(t2, now: day1, calendar: cal), .removed)
        XCTAssertEqual(model.todayFocusTasks(now: day1, calendar: cal).map(\.id), [t1.id, t3.id])

        // Midnight rollover clears active today focus and surfaces unfinished yesterday priorities first in morning carryover.
        XCTAssertTrue(model.todayFocusTasks(now: day2, calendar: cal).isEmpty)
        let carryover = model.morningCarryoverItems(now: day2, calendar: cal)
        XCTAssertEqual(carryover.map(\.id), [t1.id, t3.id, overdue.id])
        XCTAssertEqual(carryover.map(\.fromYesterdayFocus), [true, true, false])

        // Adding one yesterday priority into today's focus preserves the remaining yesterday priorities in carryover.
        XCTAssertEqual(model.addToTodayFocus(t1, now: day2, calendar: cal), .added)
        XCTAssertEqual(model.todayFocusTasks(now: day2, calendar: cal).map(\.id), [t1.id])
        let remainingCarryover = model.morningCarryoverItems(now: day2, calendar: cal)
        XCTAssertEqual(remainingCarryover.map(\.id), [t3.id, overdue.id])
        XCTAssertEqual(remainingCarryover.map(\.fromYesterdayFocus), [true, false])

        // Dismissing carryover suppresses it for the rest of day2, then allows fresh triage on day3.
        model.dismissMorningCarryover(now: day2, calendar: cal)
        XCTAssertTrue(model.morningCarryoverItems(now: day2, calendar: cal).isEmpty)
        let (day3, _) = utcDate(2026, 12, 18)
        let day3Carryover = model.morningCarryoverItems(now: day3, calendar: cal)
        XCTAssertEqual(day3Carryover.map(\.id), [t1.id, overdue.id])
    }

    func testCompletingTaskAutomaticallyRemovesItFromTodayFocus() async throws {
        let store = try makeStore("dotist-today-focus-complete")
        let task = try store.addTask(title: "Priority A")
        let model = try AppModel(store: store)
        XCTAssertEqual(model.addToTodayFocus(task), .added)
        XCTAssertTrue(model.isTodayFocusTask(task.id))

        model.complete(task)
        try await waitUntil(timeout: 3) { !model.isTodayFocusTask(task.id) }
        XCTAssertTrue(model.todayFocusTasks().isEmpty)
    }

    // MARK: - Direction 2 Focus Bookmark Band, Proposal D Pure Today View & Group Hierarchy Indent

    func testPureTodayViewFocusBookmarkBandAndGroupChildIndent() async throws {
        _ = NSApplication.shared
        let store = try makeStore("dotist-today-ui")
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!.dotistDay
        let today = Date().dotistDay
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!.dotistDay

        let yesterdayFocus = try store.addTask(title: "Yesterday Top Priority", dueDate: yesterday)
        let groupedWorkTask = try store.addTask(title: "Grouped work today", category: "work", dueDate: today)
        let _ = try store.addTask(title: "Upcoming tomorrow", category: "work", dueDate: tomorrow)
        let completedToday = try store.addTask(title: "Done today", category: "work", dueDate: today)
        _ = try store.patchTask(id: completedToday.id, completed: true)

        var settingsPatch = DotistSettingsPatch()
        settingsPatch.todayFocusDate = yesterday
        settingsPatch.todayFocusTaskIds = [yesterdayFocus.id]
        _ = try store.updateSettings(settingsPatch)

        let model = try AppModel(store: store)
        let state = TaskPanelState(scope: "today")
        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        panel.frame = NSRect(x: 0, y: 0, width: 364, height: 520)
        let window = DotistPanel(contentRect: panel.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = panel
        defer { window.makeFirstResponder(nil); window.close() }

        panel.reloadAll()
        panel.layoutSubtreeIfNeeded()

        // Direction 2: Focus bookmark band stays hidden when no active focus task is set.
        XCTAssertTrue(panel.focusBarContainer.isHidden)
        XCTAssertFalse(panel.presentedEntries.contains { $0.id == "section:today-focus" })
        XCTAssertFalse(panel.presentedEntries.contains { $0.id == "carryover-header" })
        XCTAssertTrue(panel.tagBarView.isHidden, "Tag bar stays hidden when no active tag filter is selected")

        // Proposal D: Today view omits inline "Upcoming 7 days" disclosure by default and shows centered completed toggle.
        XCTAssertFalse(panel.presentedEntries.contains { $0.id == "disclosure:upcoming" })
        XCTAssertTrue(panel.presentedEntries.contains { $0.id == "disclosure:completed" })
        XCTAssertNotNil(allSubviews(in: panel).first { $0.accessibilityIdentifier() == "today-completed-toggle" })

        // Yesterday's unfinished Top 3 item shows the gentle "昨日重点" badge inside Overdue.
        let yesterdayCell = try XCTUnwrap(allSubviews(in: panel).compactMap { $0 as? TaskRowCellView }.first {
            $0.accessibilityIdentifier() == "task-row:\(yesterdayFocus.id)"
        })
        let yesterdayBadge = try XCTUnwrap(allSubviews(in: yesterdayCell).first {
            $0.accessibilityIdentifier() == "task-yesterday-focus"
        })
        XCTAssertFalse(yesterdayBadge.isHidden, "Yesterday priority must surface a subtle badge in Overdue")

        // Hierarchy check: grouped task content area sits clearly indented (+8pt) relative to its Group Header (x = 16).
        let workHeader = try XCTUnwrap(allSubviews(in: panel).first { $0.accessibilityIdentifier() == "group-header:work" })
        let workTaskCell = try XCTUnwrap(allSubviews(in: panel).compactMap { $0 as? TaskRowCellView }.first {
            $0.accessibilityIdentifier() == "task-row:\(groupedWorkTask.id)"
        })
        let headerX = panel.convert(workHeader.bounds, from: workHeader).minX
        let taskX = panel.convert(workTaskCell.contentArea.bounds, from: workTaskCell.contentArea).minX
        XCTAssertEqual(taskX - headerX, TaskRowMetrics.groupChildIndent, accuracy: 0.5, "Grouped tasks must indent clearly beneath their group header")

        // Grouped rows under visible group headers must not repeat the group name on the right edge.
        let groupedRow = try XCTUnwrap(panel.presentedEntries.compactMap(\.row).first { $0.task.id == groupedWorkTask.id })
        XCTAssertFalse(groupedRow.allTasks, "Rows under a visible group header must omit redundant trailing group names")

        // Activating focus reveals the full-bleed bookmark band with clickable clear text.
        model.setFocusedTask(groupedWorkTask.id)
        panel.reloadAll()
        panel.layoutSubtreeIfNeeded()
        XCTAssertFalse(panel.focusBarContainer.isHidden)
        XCTAssertGreaterThan(panel.focusDeckView.requiredHeight, 40)
        let clearBtn = try XCTUnwrap(allSubviews(in: panel.focusDeckView).compactMap { $0 as? DotistPlainButton }.first {
            $0.accessibilityIdentifier() == "panel-focus-clear"
        })
        clearBtn.onAction?()
        XCTAssertNil(model.focusedTaskID)

        // Defer all overdue items to today -> clears yesterday focus badge.
        panel.deferAllOverdueToToday()
        try await waitUntil(timeout: 3) {
            model.tasks.first(where: { $0.id == yesterdayFocus.id })?.dueDate == today
        }
        XCTAssertFalse(model.isYesterdayFocusTask(yesterdayFocus.id), "Deferring yesterday priority to today clears its yesterday badge")
    }

    func testStaggeredCollapsePreventsTextSlicingAndDisclosureUsesCompactPillFeedback() {
        let rowCount = 4
        for step in stride(from: CGFloat(1.0), through: 0.0, by: -0.05) {
            for idx in 0..<rowCount {
                let m = MainPanelView.staggeredCollapseMetrics(groupRowIndex: idx, groupRowCount: rowCount, fraction: step)
                if m.fade > 0.2 {
                    XCTAssertEqual(m.heightFactor, 1.0, accuracy: 0.001, "Visible row \(idx) at fraction \(step) must keep full height (no slicing)")
                }
                if m.heightFactor < 0.95 {
                    XCTAssertEqual(m.fade, 0.0, accuracy: 0.001, "Row \(idx) must finish fading before height collapses at fraction \(step)")
                }
            }
        }

        let disclosure = DisclosureRowView(title: "接下来 7 天", expanded: false, language: "zh-CN")
        XCTAssertEqual(disclosure.feedbackStyle, .none)
        XCTAssertEqual(disclosure.pressScale, 1.0)
    }

    func testSideTabsStaysCompletelyHiddenWithNoEdgeBarOnAllAtRest() throws {
        _ = NSApplication.shared
        let store = try makeStore("dotist-sidetabs-clean-hidden")
        let model = try AppModel(store: store)
        let state = TaskPanelState(groupID: nil)
        let panel = DotistPanel(
            contentRect: NSRect(x: 400, y: 200, width: 364, height: 620),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        let motion = PanelMotion(model: model, panel: panel, size: panel.frame.size, title: { "" })
        var env = SideTabsController.Environment()
        env.desktopEvents = false
        env.inputMonitors = false
        env.visible = { _ in true }
        env.mouse = { CGPoint(x: 900, y: 500) }
        let now: TimeInterval = 10
        env.time = { now }
        env.reduceMotion = { true }
        let controller = SideTabsController(parent: panel, model: model, state: state, motion: motion, environment: env)
        defer { controller.stop(); motion.stop(); panel.close() }

        controller.synchronize()
        XCTAssertTrue(controller.renderedRows.allSatisfy { $0.opacity == 0 }, "Rail remains hidden at rest on All")
        XCTAssertEqual(controller.window.alphaValue, 0, "No stray edge bar or visible side-tab window when hidden on All")

        // When expanded, the transparent SideTabPanel must preserve full optical shadow clearance
        // on all four sides around the glass capsule so macOS Liquid Glass ambient shadows never clip.
        state.groupID = "work"
        controller.synchronize()
        let rail = controller.renderedRailFrame
        let win = controller.window.frame
        let pad = SideTabGeometry.windowShadowPadding
        XCTAssertLessThanOrEqual(win.minX, rail.minX - pad + 0.01)
        XCTAssertLessThanOrEqual(win.minY, rail.minY - pad + 0.01)
        XCTAssertGreaterThanOrEqual(win.maxX, rail.maxX + pad - 0.01)
        XCTAssertGreaterThanOrEqual(win.maxY, rail.maxY + pad - 0.01)
    }
}
