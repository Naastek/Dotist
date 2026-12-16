import AppKit
import XCTest
@testable import DotistApp
@testable import DotistCore

@MainActor
final class CompletedArchiveTests: XCTestCase {
    private func makeStore(_ prefix: String) throws -> (URL, TaskStore) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (dir, try TaskStore(databasePath: dir.appendingPathComponent("tasks.sqlite").path))
    }

    private func makeCompletedTask(
        id: String,
        title: String,
        category: String,
        updatedAt: String,
        position: Int64 = 100
    ) -> DotistTask {
        DotistTask(
            id: id,
            title: title,
            category: category,
            completed: true,
            status: .done,
            position: position,
            createdAt: updatedAt,
            updatedAt: updatedAt,
            deletedAt: nil,
            revision: 1,
            parentId: nil,
            dueDate: nil,
            startDate: nil
        )
    }

    func testCompletedArchiveBucketsByOuterTimeAndInnerGroupOrder() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2 // Monday
        // Wednesday, 2026-12-16 12:00 UTC -> Monday of same week is 2026-12-14.
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 12))!

        let tasks: [DotistTask] = [
            makeCompletedTask(id: "today-life", title: "今天生活", category: "life", updatedAt: "2026-12-16T09:00:00Z"),
            makeCompletedTask(id: "today-work-old", title: "今天工作早", category: "work", updatedAt: "2026-12-16T08:00:00Z"),
            makeCompletedTask(id: "today-work-new", title: "今天工作晚", category: "work", updatedAt: "2026-12-16T11:00:00Z"),
            makeCompletedTask(id: "yesterday-inbox", title: "昨天无分组", category: DotistGroup.inboxID, updatedAt: "2026-12-15T15:00:00Z"),
            makeCompletedTask(id: "week-work", title: "周一工作", category: "work", updatedAt: "2026-12-14T10:00:00Z"),
            makeCompletedTask(id: "earlier-life", title: "上周生活", category: "life", updatedAt: "2026-12-10T10:00:00Z"),
        ]

        let filtering = TaskFiltering(tasks, now: now, calendar: calendar)
        let doneResult = filtering.filter(scope: "done")
        let sections = filtering.completedArchiveSections(from: doneResult, groupOrder: [DotistGroup.inboxID, "work", "life"])

        XCTAssertEqual(sections.map(\.bucket), [.today, .yesterday, .thisWeek, .earlier])

        // Today bucket orders groups by groupOrder (work before life) and tasks newest-first inside work.
        XCTAssertEqual(sections[0].groups.map(\.groupID), ["work", "life"])
        XCTAssertEqual(sections[0].groups[0].result.matches.map(\.id), ["today-work-new", "today-work-old"])
        XCTAssertEqual(sections[0].groups[1].result.matches.map(\.id), ["today-life"])

        XCTAssertEqual(sections[1].groups.map(\.groupID), [DotistGroup.inboxID])
        XCTAssertEqual(sections[1].groups[0].result.matches.map(\.id), ["yesterday-inbox"])

        XCTAssertEqual(sections[2].groups.map(\.groupID), ["work"])
        XCTAssertEqual(sections[2].groups[0].result.matches.map(\.id), ["week-work"])

        XCTAssertEqual(sections[3].groups.map(\.groupID), ["life"])
        XCTAssertEqual(sections[3].groups[0].result.matches.map(\.id), ["earlier-life"])
    }

    func testCompletingTaskStaysVisibleForFiveSecondGracePeriodThenArchives() async throws {
        _ = NSApplication.shared
        let (dir, store) = try makeStore("dotist-completed-archive")
        defer { try? FileManager.default.removeItem(at: dir) }

        let oldDone = try store.addTask(title: "历史已完成", category: "work")
        _ = try store.patchTask(id: oldDone.id, completed: true)
        let active = try store.addTask(title: "刚刚要完成的任务", category: "work")
        let other = try store.addTask(title: "仍未完成的任务", category: "life")
        let model = try AppModel(store: store)

        let state = TaskPanelState(scope: "all")
        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        let window = DotistPanel(contentRect: panel.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = panel
        defer { window.makeFirstResponder(nil); window.close() }

        panel.reloadAll()
        panel.layoutSubtreeIfNeeded()

        // 1. Pre-existing completed task is archived out of active All view immediately.
        XCTAssertFalse(panel.presentedEntries.contains { $0.row?.task.id == oldDone.id })
        XCTAssertTrue(panel.presentedEntries.contains { $0.row?.task.id == active.id })
        XCTAssertTrue(panel.presentedEntries.contains { $0.row?.task.id == other.id })

        // 2. Completing an open task keeps it visible during the 5-second grace period.
        model.complete(active)
        for _ in 0..<40 where model.busy || !panel.isRecentlyCompleted(active.id) {
            try await Task.sleep(for: .milliseconds(15))
        }
        panel.reloadListEntries()
        XCTAssertTrue(panel.isRecentlyCompleted(active.id))
        XCTAssertTrue(
            panel.presentedEntries.contains { $0.row?.task.id == active.id },
            "Newly completed task must stay visible in active list during the 5s grace window"
        )

        // 3. Unchecking within the grace window cancels archiving.
        let completedActive = try XCTUnwrap(model.tasks.first { $0.id == active.id })
        model.complete(completedActive)
        for _ in 0..<40 where model.busy || panel.isRecentlyCompleted(active.id) {
            try await Task.sleep(for: .milliseconds(15))
        }
        panel.reloadListEntries()
        XCTAssertFalse(panel.isRecentlyCompleted(active.id))
        XCTAssertTrue(panel.presentedEntries.contains { $0.row?.task.id == active.id })

        // 4. Re-completing and advancing past 5 seconds automatically archives it out of active view.
        let reopenedActive = try XCTUnwrap(model.tasks.first { $0.id == active.id })
        model.complete(reopenedActive)
        for _ in 0..<40 where model.busy || !panel.isRecentlyCompleted(active.id) {
            try await Task.sleep(for: .milliseconds(15))
        }
        let expiry = try XCTUnwrap(panel.recentlyCompletedTaskIDs[active.id])
        panel.pruneAndScheduleCompletedArchiveTimer(now: expiry + 0.1)
        panel.reloadListEntries()

        XCTAssertFalse(panel.isRecentlyCompleted(active.id))
        XCTAssertFalse(
            panel.presentedEntries.contains { $0.row?.task.id == active.id },
            "Completed task must leave active list once 5s grace window expires"
        )

        // 5. Clicking the Completed archive toolbar button shows outer time + inner group sections.
        panel.toggleCompletedArchive()
        panel.layoutSubtreeIfNeeded()
        XCTAssertEqual(state.scope, "done")
        XCTAssertTrue(panel.presentedEntries.contains { $0.id == "section:done:today" })
        XCTAssertTrue(panel.presentedEntries.contains { $0.id == "completed-group:today:work" })
        XCTAssertTrue(panel.presentedEntries.contains { $0.row?.task.id == active.id })
        XCTAssertTrue(panel.presentedEntries.contains { $0.row?.task.id == oldDone.id })
        XCTAssertFalse(panel.presentedEntries.contains { $0.row?.task.id == other.id })

        // 6. Clicking again returns to the previous active scope.
        panel.toggleCompletedArchive()
        XCTAssertEqual(state.scope, "all")
        XCTAssertTrue(panel.presentedEntries.contains { $0.row?.task.id == other.id })
        XCTAssertFalse(panel.presentedEntries.contains { $0.row?.task.id == active.id })
    }
}
