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

    func testCompletingTaskStaysVisibleForHalfSecondGracePeriodThenArchivesWithUndoToast() async throws {
        _ = NSApplication.shared
        let (dir, store) = try makeStore("dotist-completed-archive")
        defer { try? FileManager.default.removeItem(at: dir) }

        XCTAssertEqual(MainPanelView.completedArchiveGraceDuration, 0.5)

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
        XCTAssertEqual(panel.completedUndoToastLifetime.duration, 2.0)

        // 1. Pre-existing completed task is archived out of active All view immediately.
        XCTAssertFalse(panel.presentedEntries.contains { $0.row?.task.id == oldDone.id })
        XCTAssertTrue(panel.presentedEntries.contains { $0.row?.task.id == active.id })
        XCTAssertTrue(panel.presentedEntries.contains { $0.row?.task.id == other.id })
        XCTAssertTrue(panel.toastContainer.isHidden)

        // 2. Completing an open task keeps it visible during the 2-second grace period with no toast yet.
        model.complete(active)
        for _ in 0..<40 where model.busy || !panel.isRecentlyCompleted(active.id) {
            try await Task.sleep(for: .milliseconds(15))
        }
        panel.reloadListEntries()
        XCTAssertTrue(panel.isRecentlyCompleted(active.id))
        XCTAssertTrue(
            panel.presentedEntries.contains { $0.row?.task.id == active.id },
            "Newly completed task must stay visible in active list during the 2s grace window"
        )
        XCTAssertNil(panel.completedUndoEntry)
        XCTAssertTrue(panel.toastContainer.isHidden)

        // 3. Unchecking within the grace window cancels archiving without showing a toast.
        let completedActive = try XCTUnwrap(model.tasks.first { $0.id == active.id })
        model.complete(completedActive)
        for _ in 0..<40 where model.busy || panel.isRecentlyCompleted(active.id) {
            try await Task.sleep(for: .milliseconds(15))
        }
        panel.reloadListEntries()
        XCTAssertFalse(panel.isRecentlyCompleted(active.id))
        XCTAssertTrue(panel.presentedEntries.contains { $0.row?.task.id == active.id })
        XCTAssertNil(panel.completedUndoEntry)

        // 4. Re-completing and advancing past 2 seconds archives it out of active view and shows bottom undo toast.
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
            "Completed task must leave active list once 2s grace window expires"
        )
        XCTAssertEqual(panel.completedUndoEntry?.taskIDs, [active.id])
        XCTAssertFalse(panel.toastContainer.isHidden)
        XCTAssertFalse(panel.toastUndoButton.isHidden)
        XCTAssertEqual(panel.toastLabel.title, model.text("已完成「{title}」").replacingOccurrences(of: "{title}", with: active.title))

        // Verify concentric pill geometry & breathing room on the bottom Undo toast (R_inner = R_outer - P).
        XCTAssertEqual(panel.toastContainer.frame.height, 38, accuracy: 0.5)
        XCTAssertEqual(panel.toastGlass.cornerRadius, 19, accuracy: 0.5)
        XCTAssertEqual(panel.toastUndoButton.frame.minY, 5, accuracy: 0.5)
        XCTAssertEqual(panel.toastUndoButton.frame.height, 28, accuracy: 0.5)
        XCTAssertEqual(panel.toastUndoButton.pressedCornerRadius, 14, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(panel.toastUndoButton.frame.width - panel.toastUndoLabel.frame.width, 20)
        XCTAssertEqual(panel.toastUndoButton.frame.minX - panel.toastLabel.frame.maxX, 10, accuracy: 0.5)
        XCTAssertEqual(panel.toastCloseButton.frame.height, 28, accuracy: 0.5)
        XCTAssertEqual(panel.toastCloseButton.frame.width, 28, accuracy: 0.5)
        XCTAssertEqual(panel.toastContainer.frame.width - panel.toastCloseButton.frame.maxX, 5, accuracy: 0.5)

        // Verify fold curve endpoints and smooth intermediate decay.
        let full = MainPanelView.completedRowFoldMetrics(fraction: 1.0)
        let mid = MainPanelView.completedRowFoldMetrics(fraction: 0.5)
        let empty = MainPanelView.completedRowFoldMetrics(fraction: 0.0)
        XCTAssertEqual(full.fade, 1, accuracy: 0.001)
        XCTAssertEqual(full.heightFactor, 1, accuracy: 0.001)
        XCTAssertGreaterThan(mid.fade, 0)
        XCTAssertLessThan(mid.fade, 1)
        XCTAssertGreaterThan(mid.heightFactor, 0)
        XCTAssertLessThan(mid.heightFactor, 1)
        XCTAssertEqual(empty.fade, 0, accuracy: 0.001)
        XCTAssertEqual(empty.heightFactor, 0, accuracy: 0.001)

        // 5. Clicking Undo on the bottom toast restores the task and dismisses the toast.
        panel.toastUndoButton.onAction?()
        for _ in 0..<40 where model.busy || (model.tasks.first { $0.id == active.id }?.completed != false) {
            try await Task.sleep(for: .milliseconds(15))
        }
        panel.reloadListEntries()
        XCTAssertEqual(model.tasks.first { $0.id == active.id }?.completed, false)
        XCTAssertNil(panel.completedUndoEntry)
        XCTAssertTrue(panel.toastContainer.isHidden)
        XCTAssertTrue(panel.presentedEntries.contains { $0.row?.task.id == active.id })

        // 6. Re-complete and archive again to verify the Completed archive toolbar view.
        model.complete(try XCTUnwrap(model.tasks.first { $0.id == active.id }))
        for _ in 0..<40 where model.busy || !panel.isRecentlyCompleted(active.id) {
            try await Task.sleep(for: .milliseconds(15))
        }
        let secondExpiry = try XCTUnwrap(panel.recentlyCompletedTaskIDs[active.id])
        panel.pruneAndScheduleCompletedArchiveTimer(now: secondExpiry + 0.1)
        panel.reloadListEntries()

        panel.toggleCompletedArchive()
        panel.layoutSubtreeIfNeeded()
        XCTAssertEqual(state.scope, "done")
        XCTAssertNil(panel.completedUndoEntry)
        XCTAssertTrue(panel.presentedEntries.contains { $0.id == "section:done:today" })
        XCTAssertTrue(panel.presentedEntries.contains { $0.id == "completed-group:today:work" })
        XCTAssertTrue(panel.presentedEntries.contains { $0.row?.task.id == active.id })
        XCTAssertTrue(panel.presentedEntries.contains { $0.row?.task.id == oldDone.id })
        XCTAssertFalse(panel.presentedEntries.contains { $0.row?.task.id == other.id })

        // 7. Clicking again returns to the previous active scope.
        panel.toggleCompletedArchive()
        XCTAssertEqual(state.scope, "all")
        XCTAssertTrue(panel.presentedEntries.contains { $0.row?.task.id == other.id })
        XCTAssertFalse(panel.presentedEntries.contains { $0.row?.task.id == active.id })
    }

    func testSubtaskAndParentWithSubtasksAutoHideAfterTwoSecondsAndUndoCleanly() async throws {
        _ = NSApplication.shared
        let (dir, store) = try makeStore("dotist-subtask-archive-undo")
        defer { try? FileManager.default.removeItem(at: dir) }

        let parent = try store.addTask(title: "发布版本", category: "work")
        let sub1 = try store.addTask(title: "跑单测", parentId: parent.id)
        let sub2 = try store.addTask(title: "打包上传", parentId: parent.id)
        let alreadyDoneSub = try store.addTask(title: "写更新日志", parentId: parent.id)
        _ = try store.patchTask(id: alreadyDoneSub.id, completed: true)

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
        XCTAssertEqual(panel.completedUndoToastLifetime.duration, 2.0)

        // 1. Completing a subtask keeps it visible for 2s, then hides it and shows an undo toast.
        model.complete(sub1)
        for _ in 0..<40 where model.busy || !panel.isRecentlyCompleted(sub1.id) {
            try await Task.sleep(for: .milliseconds(15))
        }
        panel.reloadListEntries()
        XCTAssertTrue(panel.presentedEntries.contains { $0.row?.task.id == sub1.id })

        let subExpiry = try XCTUnwrap(panel.recentlyCompletedTaskIDs[sub1.id])
        panel.pruneAndScheduleCompletedArchiveTimer(now: subExpiry + 0.1)
        panel.reloadListEntries()

        XCTAssertFalse(panel.presentedEntries.contains { $0.row?.task.id == sub1.id })
        XCTAssertTrue(panel.presentedEntries.contains { $0.row?.task.id == parent.id })
        XCTAssertTrue(panel.presentedEntries.contains { $0.row?.task.id == sub2.id })
        XCTAssertEqual(panel.completedUndoEntry?.taskIDs, [sub1.id])
        XCTAssertEqual(panel.toastLabel.title, model.text("已完成「{title}」").replacingOccurrences(of: "{title}", with: sub1.title))

        // Undo restores the subtask back under its parent.
        panel.toastUndoButton.onAction?()
        for _ in 0..<40 where model.busy || (model.tasks.first { $0.id == sub1.id }?.completed != false) {
            try await Task.sleep(for: .milliseconds(15))
        }
        panel.reloadListEntries()
        XCTAssertTrue(panel.presentedEntries.contains { $0.row?.task.id == sub1.id })
        XCTAssertTrue(panel.toastContainer.isHidden)

        // 2. Completing the parent task auto-completes open subtasks, hides all of them after 2s,
        //    shows a single parent-titled toast, and Undo restores parent + open subtasks without
        //    touching the previously completed subtask.
        model.complete(try XCTUnwrap(model.tasks.first { $0.id == parent.id }))
        for _ in 0..<40 where model.busy || !panel.isRecentlyCompleted(parent.id) {
            try await Task.sleep(for: .milliseconds(15))
        }
        panel.reloadListEntries()
        XCTAssertTrue(panel.presentedEntries.contains { $0.row?.task.id == parent.id })
        XCTAssertTrue(panel.presentedEntries.contains { $0.row?.task.id == sub1.id })
        XCTAssertTrue(panel.presentedEntries.contains { $0.row?.task.id == sub2.id })
        XCTAssertFalse(panel.presentedEntries.contains { $0.row?.task.id == alreadyDoneSub.id })

        let parentExpiry = try XCTUnwrap(panel.recentlyCompletedTaskIDs[parent.id])
        panel.pruneAndScheduleCompletedArchiveTimer(now: parentExpiry + 0.1)
        panel.reloadListEntries()

        XCTAssertFalse(panel.presentedEntries.contains { $0.row?.task.id == parent.id })
        XCTAssertFalse(panel.presentedEntries.contains { $0.row?.task.id == sub1.id })
        XCTAssertFalse(panel.presentedEntries.contains { $0.row?.task.id == sub2.id })
        XCTAssertEqual(panel.completedUndoEntry?.rootCount, 1)
        XCTAssertEqual(Set(panel.completedUndoEntry?.taskIDs ?? []), Set([parent.id, sub1.id, sub2.id]))
        XCTAssertEqual(panel.toastLabel.title, model.text("已完成「{title}」").replacingOccurrences(of: "{title}", with: parent.title))

        panel.toastUndoButton.onAction?()
        for _ in 0..<40 where model.busy || (model.tasks.first { $0.id == parent.id }?.completed != false) {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertEqual(model.tasks.first { $0.id == parent.id }?.completed, false)
        XCTAssertEqual(model.tasks.first { $0.id == sub1.id }?.completed, false)
        XCTAssertEqual(model.tasks.first { $0.id == sub2.id }?.completed, false)
        XCTAssertEqual(model.tasks.first { $0.id == alreadyDoneSub.id }?.completed, true)
    }

    func testOverdueTaskGraceStaysInOverdueSectionAndUndoPreservesLaterEdits() async throws {
        _ = NSApplication.shared
        let (dir, store) = try makeStore("dotist-overdue-grace-undo")
        defer { try? FileManager.default.removeItem(at: dir) }

        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!.dotistDay
        let overdue = try store.addTask(title: "逾期任务", category: "work", dueDate: yesterday)
        let sibling = try store.addTask(title: "另一条任务", category: "work", dueDate: Date().dotistDay)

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
        let window = DotistPanel(contentRect: panel.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = panel
        defer { window.makeFirstResponder(nil); window.close() }

        panel.reloadAll()

        // Completing an overdue task in Today view keeps it in the overdue section during 2s grace.
        model.complete(overdue)
        for _ in 0..<40 where model.busy || !panel.isRecentlyCompleted(overdue.id) {
            try await Task.sleep(for: .milliseconds(15))
        }
        panel.reloadListEntries()
        let graceRow = try XCTUnwrap(panel.presentedEntries.first { $0.row?.task.id == overdue.id }?.row)
        XCTAssertTrue(graceRow.region.hasPrefix("overdue:"), "Overdue task must stay in overdue section during grace period, got \(graceRow.region)")

        // Editing another task before clicking Undo must not be reverted when undoing completion.
        model.patchTaskTitleOptimistically(id: sibling.id, title: "改过的标题", sealHistory: true)
        for _ in 0..<40 where model.busy {
            try await Task.sleep(for: .milliseconds(15))
        }

        let expiry = try XCTUnwrap(panel.recentlyCompletedTaskIDs[overdue.id])
        panel.pruneAndScheduleCompletedArchiveTimer(now: expiry + 0.1)
        panel.reloadListEntries()
        XCTAssertFalse(panel.presentedEntries.contains { $0.row?.task.id == overdue.id })
        XCTAssertEqual(panel.completedUndoEntry?.taskIDs, [overdue.id])

        panel.toastUndoButton.onAction?()
        for _ in 0..<40 where model.busy || (model.tasks.first { $0.id == overdue.id }?.completed != false) {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertEqual(model.tasks.first { $0.id == overdue.id }?.completed, false)
        XCTAssertEqual(model.tasks.first { $0.id == sibling.id }?.title, "改过的标题")
    }
}
