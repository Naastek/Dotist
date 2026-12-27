import Foundation
import GRDB
import XCTest
@testable import DotistCore

final class TaskRecurrenceAndReminderTests: XCTestCase {
    private func store() throws -> TaskStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-recur-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
    }

    private func calendar(_ zone: String = "Asia/Shanghai", firstWeekday: Int = 2) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        calendar.firstWeekday = firstWeekday
        return calendar
    }

    private func instant(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    // MARK: - TaskRecurrence Math & Validation

    func testRecurrenceDailyAndWeekdays() {
        let daily1 = TaskRecurrence(frequency: .daily, interval: 1)
        XCTAssertEqual(daily1.nextDueDate(currentDueDate: "2026-11-30", completedOn: "2026-11-30"), "2026-12-01")
        let daily3 = TaskRecurrence(frequency: .daily, interval: 3)
        XCTAssertEqual(daily3.nextDueDate(currentDueDate: "2026-12-30", completedOn: "2026-12-30"), "2027-01-02")

        let weekdays1 = TaskRecurrence(frequency: .weekdays, interval: 1)
        // 2026-11-20 is Friday -> Monday 2026-11-23
        XCTAssertEqual(weekdays1.nextDueDate(currentDueDate: "2026-11-20", completedOn: "2026-11-20"), "2026-11-23")
        // Saturday 2026-11-21 -> Monday 2026-11-23
        XCTAssertEqual(weekdays1.nextDueDate(currentDueDate: "2026-11-21", completedOn: "2026-11-21"), "2026-11-23")
        // Monday 2026-11-23 -> Tuesday 2026-11-24
        XCTAssertEqual(weekdays1.nextDueDate(currentDueDate: "2026-11-23", completedOn: "2026-11-23"), "2026-11-24")

        let weekdays2 = TaskRecurrence(frequency: .weekdays, interval: 2)
        // Friday + 2 weekdays -> Tuesday 2026-11-24
        XCTAssertEqual(weekdays2.nextDueDate(currentDueDate: "2026-11-20", completedOn: "2026-11-20"), "2026-11-24")
    }

    func testRecurrenceWeeklyMultiWeekdayAndInterval() {
        // Without weekdays: +7 * interval days
        let simpleWeekly = TaskRecurrence(frequency: .weekly, interval: 2)
        XCTAssertEqual(simpleWeekly.nextDueDate(currentDueDate: "2026-11-16", completedOn: "2026-11-16"), "2026-11-30")

        // Mon(2), Wed(4), Fri(6), interval 1
        let mwf = TaskRecurrence(frequency: .weekly, interval: 1, weekdays: [2, 4, 6])
        // Mon 2026-11-16 -> Wed 2026-11-18
        XCTAssertEqual(mwf.nextDueDate(currentDueDate: "2026-11-16", completedOn: "2026-11-16"), "2026-11-18")
        // Wed 2026-11-18 -> Fri 2026-11-20
        XCTAssertEqual(mwf.nextDueDate(currentDueDate: "2026-11-18", completedOn: "2026-11-18"), "2026-11-20")
        // Fri 2026-11-20 -> wraps to next week Mon 2026-11-23
        XCTAssertEqual(mwf.nextDueDate(currentDueDate: "2026-11-20", completedOn: "2026-11-20"), "2026-11-23")

        // Mon(2), Wed(4), Fri(6), interval 2
        let mwfBiweekly = TaskRecurrence(frequency: .weekly, interval: 2, weekdays: [2, 4, 6])
        // Still picks Wed within same week
        XCTAssertEqual(mwfBiweekly.nextDueDate(currentDueDate: "2026-11-16", completedOn: "2026-11-16"), "2026-11-18")
        // From Fri 2026-11-20, wraps +2 weeks from Mon 2026-11-16 -> Mon 2026-11-30
        XCTAssertEqual(mwfBiweekly.nextDueDate(currentDueDate: "2026-11-20", completedOn: "2026-11-20"), "2026-11-30")

        // Sun(1) & Tue(3) in Mon-Sun week
        let sunTue = TaskRecurrence(frequency: .weekly, interval: 1, weekdays: [1, 3])
        // Tue 2026-11-17 -> Sun 2026-11-22 (same Mon-Sun week)
        XCTAssertEqual(sunTue.nextDueDate(currentDueDate: "2026-11-17", completedOn: "2026-11-17"), "2026-11-22")
        // Sun 2026-11-22 -> next week Tue 2026-11-24
        XCTAssertEqual(sunTue.nextDueDate(currentDueDate: "2026-11-22", completedOn: "2026-11-22"), "2026-11-24")
    }

    func testRecurrenceMonthlyAndYearlyClamping() {
        let monthly = TaskRecurrence(frequency: .monthly, interval: 1)
        // Non-leap year Jan 31 -> Feb 28
        XCTAssertEqual(monthly.nextDueDate(currentDueDate: "2026-01-31", completedOn: "2026-01-31"), "2026-02-28")
        // Leap year Jan 31 -> Feb 29
        XCTAssertEqual(monthly.nextDueDate(currentDueDate: "2028-01-31", completedOn: "2028-01-31"), "2028-02-29")
        // Mar 31 -> Apr 30
        XCTAssertEqual(monthly.nextDueDate(currentDueDate: "2026-03-31", completedOn: "2026-03-31"), "2026-04-30")

        // Explicit dayOfMonth = 31 recovers 31st in March after February clamping
        let monthly31 = TaskRecurrence(frequency: .monthly, interval: 1, dayOfMonth: 31)
        XCTAssertEqual(monthly31.nextDueDate(currentDueDate: "2026-02-28", completedOn: "2026-02-28"), "2026-03-31")
        XCTAssertEqual(monthly31.nextDueDate(currentDueDate: "2026-01-31", completedOn: "2026-01-31"), "2026-02-28")

        // Multi-month across year boundary
        let bimonthly = TaskRecurrence(frequency: .monthly, interval: 2)
        XCTAssertEqual(bimonthly.nextDueDate(currentDueDate: "2026-12-15", completedOn: "2026-12-15"), "2027-02-15")

        // Yearly leap day clamping
        let yearly = TaskRecurrence(frequency: .yearly, interval: 1)
        XCTAssertEqual(yearly.nextDueDate(currentDueDate: "2024-02-29", completedOn: "2024-02-29"), "2025-02-28")
        let every4Years = TaskRecurrence(frequency: .yearly, interval: 4)
        XCTAssertEqual(every4Years.nextDueDate(currentDueDate: "2024-02-29", completedOn: "2024-02-29"), "2028-02-29")
    }

    func testRecurrenceAnchorsAndEndDate() {
        let scheduleRule = TaskRecurrence(frequency: .daily, interval: 2, anchor: .schedule)
        let completionRule = TaskRecurrence(frequency: .daily, interval: 2, anchor: .completion)
        // Due 2026-11-10, completed late on 2026-11-15
        XCTAssertEqual(scheduleRule.nextDueDate(currentDueDate: "2026-11-10", completedOn: "2026-11-15"), "2026-11-12")
        XCTAssertEqual(completionRule.nextDueDate(currentDueDate: "2026-11-10", completedOn: "2026-11-15"), "2026-11-17")
        // Schedule anchor with nil currentDueDate falls back to completedOn
        XCTAssertEqual(scheduleRule.nextDueDate(currentDueDate: nil, completedOn: "2026-11-15"), "2026-11-17")

        let bounded = TaskRecurrence(frequency: .daily, interval: 3, endDate: "2026-11-20")
        XCTAssertEqual(bounded.nextDueDate(currentDueDate: "2026-11-17", completedOn: "2026-11-17"), "2026-11-20")
        XCTAssertNil(bounded.nextDueDate(currentDueDate: "2026-11-18", completedOn: "2026-11-18"))
    }

    func testRecurrenceValidationAndSerialization() throws {
        let raw = TaskRecurrence(frequency: .weekly, interval: 1, weekdays: [6, 2, 4, 2], dayOfMonth: 15, anchor: .schedule)
        let encoded = try raw.encodedString()
        let parsed = try XCTUnwrap(TaskRecurrence.parse(encoded))
        XCTAssertEqual(parsed.weekdays, [2, 4, 6])
        XCTAssertNil(parsed.dayOfMonth) // stripped for non-monthly
        XCTAssertNil(try TaskRecurrence.parse(nil))
        XCTAssertNil(try TaskRecurrence.parse("   "))

        XCTAssertThrowsError(try TaskRecurrence(frequency: .daily, interval: 0).validated())
        XCTAssertThrowsError(try TaskRecurrence(frequency: .daily, interval: 366).validated())
        XCTAssertThrowsError(try TaskRecurrence(frequency: .weekly, weekdays: [0]).validated())
        XCTAssertThrowsError(try TaskRecurrence(frequency: .weekly, weekdays: [8]).validated())
        XCTAssertThrowsError(try TaskRecurrence(frequency: .monthly, dayOfMonth: 0).validated())
        XCTAssertThrowsError(try TaskRecurrence(frequency: .monthly, dayOfMonth: 32).validated())
        XCTAssertThrowsError(try TaskRecurrence(frequency: .daily, endDate: "2026-02-29").validated())
        XCTAssertThrowsError(try TaskRecurrence.parse("{not-json"))
    }

    // MARK: - TaskReminder Parsing, Snooze & Shifting

    func testReminderStrictParsingAndSnooze() {
        let valid = TaskReminder(rawValue: "2026-11-20T09:05")
        XCTAssertNotNil(valid)
        XCTAssertEqual(valid?.date, "2026-11-20")
        XCTAssertEqual(valid?.hour, 9)
        XCTAssertEqual(valid?.minute, 5)
        XCTAssertEqual(valid?.timeString, "09:05")
        XCTAssertEqual(valid?.rawValue, "2026-11-20T09:05")
        XCTAssertEqual(valid?.dateComponents().year, 2026)
        XCTAssertEqual(valid?.dateComponents().month, 11)
        XCTAssertEqual(valid?.dateComponents().day, 20)
        XCTAssertEqual(valid?.dateComponents().hour, 9)
        XCTAssertEqual(valid?.dateComponents().minute, 5)
        XCTAssertNotNil(valid?.fireDate(in: calendar()))

        XCTAssertNotNil(TaskReminder(rawValue: "2028-02-29T23:59"))
        XCTAssertNotNil(TaskReminder(date: "2026-01-01", hour: 0, minute: 0))

        // Invalid reminders
        for bad in [
            "",
            "2026-11-20",
            "2026-11-20 09:00",
            "2026-11-20T9:00",
            "2026-11-20T24:00",
            "2026-11-20T12:60",
            "2026-02-29T09:00",
            "2026-04-31T09:00",
            "2026-13-01T09:00",
            "2026-11-20T09:00:00",
        ] {
            XCTAssertNil(TaskReminder(rawValue: bad), "Expected nil for \(bad)")
        }

        XCTAssertTrue(TaskReminder.validateTimeHHMM("00:00"))
        XCTAssertTrue(TaskReminder.validateTimeHHMM("09:30"))
        XCTAssertTrue(TaskReminder.validateTimeHHMM("23:59"))
        for badTime in ["", "9:00", "24:00", "12:60", "ab:cd", "09:00:00"] {
            XCTAssertFalse(TaskReminder.validateTimeHHMM(badTime), "Expected false for \(badTime)")
        }

        // Snooze across midnight and year boundary
        let shanghai = calendar("Asia/Shanghai")
        // 2026-12-31 23:50 Asia/Shanghai == 2026-12-31T15:50:00Z
        let newYearsEve = instant("2026-12-31T15:50:00Z")
        let snoozed = TaskReminder.snoozed(minutes: 25, from: newYearsEve, calendar: shanghai)
        XCTAssertEqual(snoozed.rawValue, "2027-01-01T00:15")

        // Day delta & shifting
        XCTAssertEqual(TaskRecurrence.dayDelta(from: "2026-11-20", to: "2026-11-27"), 7)
        XCTAssertEqual(TaskRecurrence.dayDelta(from: "2026-11-27", to: "2026-11-20"), -7)
        XCTAssertEqual(TaskRecurrence.shiftDate("2026-11-20", byDays: 11), "2026-12-01")
        XCTAssertEqual(TaskRecurrence.shiftReminder("2026-11-20T09:30", byDays: 7), "2026-11-27T09:30")
        XCTAssertNil(TaskRecurrence.shiftReminder("bad", byDays: 1))
    }

    // MARK: - TaskStore Complete-to-Spawn, Idempotency & Undo/Redo

    func testCompleteToSpawnShiftsDatesClonesSubtasksAndIsIdempotent() throws {
        let store = try store()
        let cal = calendar("Asia/Shanghai")
        let completionNow = instant("2026-11-20T04:00:00Z") // 2026-11-20 in Asia/Shanghai

        let weekly = TaskRecurrence(frequency: .weekly, interval: 1)
        let root = try store.addTask(
            title: "Weekly Review #ops",
            category: "work",
            dueDate: "2026-11-20",
            reminderAt: "2026-11-20T09:30",
            repeatRule: weekly
        )
        _ = try store.setStartDate(root.id, date: "2026-11-18")
        XCTAssertEqual(root.parsedReminder?.rawValue, "2026-11-20T09:30")
        XCTAssertEqual(root.parsedRepeat, weekly)
        XCTAssertEqual(root.withTitle("Renamed").repeatRule, root.repeatRule)
        XCTAssertEqual(root.withTitle("Renamed").reminderAt, root.reminderAt)

        // Multi-level subtasks: one already done, one open with dates/reminder, one grandchild, one deleted
        let sub1 = try store.addTask(title: "Collect metrics", parentId: root.id, dueDate: "2026-11-19", reminderAt: "2026-11-19T14:00")
        _ = try store.setStartDate(sub1.id, date: "2026-11-18")
        _ = try store.patchTask(id: sub1.id, completed: true)

        let sub2 = try store.addTask(title: "Write summary", parentId: root.id, dueDate: "2026-11-20")
        let grand = try store.addTask(title: "Check charts", parentId: sub2.id, reminderAt: "2026-11-20T11:00")
        let deletedSub = try store.addTask(title: "Obsolete step", parentId: root.id)
        try store.deleteTask(deletedSub.id)

        // Complete the recurring root task
        let completed = try store.patchTask(id: root.id, completed: true, now: completionNow, calendar: cal)
        XCTAssertTrue(completed.completed)
        XCTAssertNotNil(completed.repeatNextId)

        let next = try XCTUnwrap(store.spawnedNextTask(for: completed))
        XCTAssertNotEqual(next.id, root.id)
        XCTAssertEqual(next.title, "Weekly Review #ops")
        XCTAssertEqual(next.category, "work")
        XCTAssertFalse(next.completed)
        XCTAssertEqual(next.status, .todo)
        XCTAssertEqual(next.dueDate, "2026-11-27")
        XCTAssertEqual(next.startDate, "2026-11-25")
        XCTAssertEqual(next.reminderAt, "2026-11-27T09:30")
        XCTAssertEqual(next.parsedRepeat, weekly)
        XCTAssertNil(next.repeatNextId)

        // Verify cloned descendants: active ones cloned as open, deleted ones omitted, dates shifted +7
        let clonedChildren = try store.children(of: next.id)
        XCTAssertEqual(clonedChildren.map(\.title), ["Collect metrics", "Write summary"])
        let clonedSub1 = clonedChildren[0]
        XCTAssertFalse(clonedSub1.completed)
        XCTAssertEqual(clonedSub1.status, .todo)
        XCTAssertEqual(clonedSub1.dueDate, "2026-11-26")
        XCTAssertEqual(clonedSub1.startDate, "2026-11-25")
        XCTAssertEqual(clonedSub1.reminderAt, "2026-11-26T14:00")
        XCTAssertNil(clonedSub1.repeatRule)

        let clonedSub2 = clonedChildren[1]
        XCTAssertFalse(clonedSub2.completed)
        XCTAssertEqual(clonedSub2.dueDate, "2026-11-27")
        let clonedGrands = try store.children(of: clonedSub2.id)
        XCTAssertEqual(clonedGrands.count, 1)
        XCTAssertEqual(clonedGrands[0].title, grand.title)
        XCTAssertEqual(clonedGrands[0].reminderAt, "2026-11-27T11:00")
        XCTAssertNotEqual(clonedGrands[0].id, grand.id)

        // Idempotency: unchecking and re-checking the old task must NOT spawn a duplicate
        let countBeforeToggle = try store.listTasks().count
        let reopened = try store.patchTask(id: root.id, completed: false, now: completionNow, calendar: cal)
        XCTAssertEqual(reopened.repeatNextId, next.id)
        let recompleted = try store.patchTask(id: root.id, completed: true, now: completionNow, calendar: cal)
        XCTAssertEqual(recompleted.repeatNextId, next.id)
        XCTAssertEqual(try store.listTasks().count, countBeforeToggle)
    }

    func testCompleteRecurringTaskUndoAndRedoAreAtomic() throws {
        let store = try store()
        let cal = calendar("Asia/Shanghai")
        let now = instant("2026-11-20T04:00:00Z")

        let root = try store.addTask(
            title: "Standup",
            category: "work",
            dueDate: "2026-11-20",
            reminderAt: "2026-11-20T09:00",
            repeatRule: TaskRecurrence(frequency: .weekdays, interval: 1)
        )
        let sub = try store.addTask(title: "Prep notes", parentId: root.id)
        let initialTasks = try store.listTasks()

        let patch = try store.captureChanges { s in
            _ = try s.patchTask(id: root.id, completed: true, now: now, calendar: cal)
        }
        XCTAssertFalse(patch.isEmpty)

        let afterComplete = try store.listTasks()
        XCTAssertEqual(afterComplete.count, 4) // old root + old sub + new root + new sub
        let completedRoot = try XCTUnwrap(afterComplete.first { $0.id == root.id })
        let spawnedID = try XCTUnwrap(completedRoot.repeatNextId)
        let spawnedRoot = try XCTUnwrap(afterComplete.first { $0.id == spawnedID })
        XCTAssertEqual(spawnedRoot.dueDate, "2026-11-23") // Fri -> Mon
        XCTAssertEqual(spawnedRoot.reminderAt, "2026-11-23T09:00")

        // Undo must restore root (open, repeatNextId == nil), reopen sub, and soft-delete spawned root + cloned sub
        try store.apply(mutation: patch, redo: false)
        let afterUndo = try store.listTasks()
        XCTAssertEqual(afterUndo.map(\.id), initialTasks.map(\.id))
        let restoredRoot = try XCTUnwrap(afterUndo.first { $0.id == root.id })
        XCTAssertFalse(restoredRoot.completed)
        XCTAssertEqual(restoredRoot.status, .todo)
        XCTAssertNil(restoredRoot.repeatNextId)
        let restoredSub = try XCTUnwrap(afterUndo.first { $0.id == sub.id })
        XCTAssertFalse(restoredSub.completed)
        XCTAssertNil(try store.spawnedNextTask(for: restoredRoot))

        // Redo must cleanly reapply completion and restore spawned occurrence + cloned sub
        try store.apply(mutation: patch, redo: true)
        let afterRedo = try store.listTasks()
        XCTAssertEqual(afterRedo.count, 4)
        let redoneRoot = try XCTUnwrap(afterRedo.first { $0.id == root.id })
        XCTAssertTrue(redoneRoot.completed)
        XCTAssertEqual(redoneRoot.repeatNextId, spawnedID)
        let redoneNext = try XCTUnwrap(store.spawnedNextTask(for: redoneRoot))
        XCTAssertEqual(redoneNext.dueDate, "2026-11-23")
        XCTAssertEqual(try store.children(of: redoneNext.id).map(\.title), ["Prep notes"])
    }

    func testRecurrenceEndDateStopsSpawning() throws {
        let store = try store()
        let cal = calendar("Asia/Shanghai")
        let now = instant("2026-11-20T04:00:00Z")
        let task = try store.addTask(
            title: "Finite sprint",
            dueDate: "2026-11-20",
            repeatRule: TaskRecurrence(frequency: .daily, interval: 1, endDate: "2026-11-20")
        )
        let completed = try store.patchTask(id: task.id, completed: true, now: now, calendar: cal)
        XCTAssertTrue(completed.completed)
        XCTAssertNil(completed.repeatNextId)
        XCTAssertEqual(try store.listTasks().count, 1)
    }

    func testScheduleReminderRepeatConstraintsAndReparentGuard() throws {
        let store = try store()
        let cal = calendar("Asia/Shanghai")
        let now = instant("2026-11-20T04:00:00Z") // 2026-11-20 12:00 Shanghai

        // Invalid reminder rejected
        XCTAssertThrowsError(try store.addTask(title: "Bad reminder", reminderAt: "2026-02-29T09:00"))

        // Schedule-anchored repeat auto-fills dueDate when nil
        let autoDue = try store.addTask(title: "Auto due", repeatRule: TaskRecurrence(frequency: .daily))
        XCTAssertNotNil(autoDue.dueDate)

        // Completion-anchored repeat keeps nil dueDate
        let completionAnchored = try store.addTask(title: "Water plants", repeatRule: TaskRecurrence(frequency: .daily, interval: 3, anchor: .completion))
        XCTAssertNil(completionAnchored.dueDate)

        // Subtasks support repeatRule on creation, setRepeat, setSchedule, and reparenting/indenting/outdenting
        let parent = try store.addTask(title: "Parent", category: "work", dueDate: "2026-11-20", repeatRule: TaskRecurrence(frequency: .weekly))
        let childRepeat = try store.addTask(
            title: "Child repeat",
            parentId: parent.id,
            dueDate: "2026-11-20",
            reminderAt: "2026-11-20T09:00",
            repeatRule: TaskRecurrence(frequency: .daily)
        )
        XCTAssertEqual(childRepeat.parentId, parent.id)
        XCTAssertEqual(childRepeat.parsedRepeat, TaskRecurrence(frequency: .daily))

        let child = try store.addTask(title: "Child", parentId: parent.id)
        let childAfterSetRepeat = try store.setRepeat(child.id, rule: TaskRecurrence(frequency: .daily), now: now, calendar: cal)
        XCTAssertEqual(childAfterSetRepeat.parsedRepeat, TaskRecurrence(frequency: .daily))
        XCTAssertEqual(childAfterSetRepeat.dueDate, "2026-11-20")
        let childAfterSchedule = try store.setSchedule(
            child.id,
            dueDate: "2026-11-21",
            reminderAt: "2026-11-21T10:00",
            repeatRule: TaskRecurrence(frequency: .weekly),
            now: now,
            calendar: cal
        )
        XCTAssertEqual(childAfterSchedule.dueDate, "2026-11-21")
        XCTAssertEqual(childAfterSchedule.reminderAt, "2026-11-21T10:00")
        XCTAssertEqual(childAfterSchedule.parsedRepeat, TaskRecurrence(frequency: .weekly))

        // Completing a repeating subtask spawns a sibling subtask under the same parent with shifted dates, and ⌘Z undo reverts atomically
        let beforeSubCompleteCount = try store.listTasks().count
        let subPatch = try store.captureChanges { s in
            _ = try s.patchTask(id: childRepeat.id, completed: true, now: now, calendar: cal)
        }
        let completedChild = try XCTUnwrap(store.listTasks().first { $0.id == childRepeat.id })
        XCTAssertTrue(completedChild.completed)
        let spawnedSibling = try XCTUnwrap(store.spawnedNextTask(for: completedChild))
        XCTAssertEqual(spawnedSibling.parentId, parent.id)
        XCTAssertEqual(spawnedSibling.category, parent.category)
        XCTAssertEqual(spawnedSibling.dueDate, "2026-11-21")
        XCTAssertEqual(spawnedSibling.reminderAt, "2026-11-21T09:00")
        XCTAssertEqual(spawnedSibling.parsedRepeat, TaskRecurrence(frequency: .daily))
        XCTAssertFalse(spawnedSibling.completed)
        XCTAssertEqual(try store.listTasks().count, beforeSubCompleteCount + 1)

        try store.apply(mutation: subPatch, redo: false)
        XCTAssertEqual(try store.listTasks().count, beforeSubCompleteCount)
        let undoneChild = try XCTUnwrap(store.listTasks().first { $0.id == childRepeat.id })
        XCTAssertFalse(undoneChild.completed)
        XCTAssertNil(undoneChild.repeatNextId)
        XCTAssertNil(try store.spawnedNextTask(for: undoneChild))

        try store.apply(mutation: subPatch, redo: true)
        let redoneChild = try XCTUnwrap(store.listTasks().first { $0.id == childRepeat.id })
        XCTAssertTrue(redoneChild.completed)
        XCTAssertEqual(try store.spawnedNextTask(for: redoneChild)?.id, spawnedSibling.id)

        // Completing a recurring parent cascades cleanly without spawning orphans under the completed parent,
        // and preserves repeat_rule (with nil repeat_next_id) on cloned active children under the next cycle.
        let completedParent = try store.patchTask(id: parent.id, completed: true, now: now, calendar: cal)
        let oldParentChildren = try store.children(of: completedParent.id)
        XCTAssertTrue(oldParentChildren.allSatisfy(\.completed), "Cascading completion must not leave newly spawned open subtasks under the completed parent")
        XCTAssertEqual(oldParentChildren.count, 3) // childRepeat (already done), child, spawnedSibling (cascaded)
        let nextParent = try XCTUnwrap(store.spawnedNextTask(for: completedParent))
        let clonedParentChildren = try store.children(of: nextParent.id)
        let clonedWeeklyChild = try XCTUnwrap(clonedParentChildren.first { $0.title == "Child" })
        XCTAssertEqual(clonedWeeklyChild.parsedRepeat, TaskRecurrence(frequency: .weekly))
        XCTAssertNil(clonedWeeklyChild.repeatNextId)

        // Recurring root can be reparented, indented, reordered under a parent, and outdented back
        let hostParent = try store.addTask(title: "Host parent", category: "work")
        let recurring = try store.addTask(title: "Recurring root", category: "work", dueDate: "2026-11-20", repeatRule: TaskRecurrence(frequency: .daily))
        let reparented = try store.reparent(recurring.id, parentId: hostParent.id)
        XCTAssertEqual(reparented.parentId, hostParent.id)
        XCTAssertEqual(reparented.parsedRepeat, TaskRecurrence(frequency: .daily))
        let outdented = try store.outdent(ids: [recurring.id])
        XCTAssertNil(outdented.first?.parentId)
        let indented = try store.indent(ids: [recurring.id])
        XCTAssertEqual(indented.first?.parentId, hostParent.id)
        try store.commitReorder(recurring.id, groupID: hostParent.category, parentID: hostParent.id, beforeID: nil)
        XCTAssertEqual(try store.listTasks().first { $0.id == recurring.id }?.parentId, hostParent.id)

        // setReminder, snoozeReminder, setSchedule
        let plain = try store.addTask(title: "Plain")
        let reminded = try store.setReminder(plain.id, at: "2026-11-20T10:00")
        XCTAssertEqual(reminded.reminderAt, "2026-11-20T10:00")
        let snoozed = try store.snoozeReminder(plain.id, minutes: 30, now: now, calendar: cal)
        XCTAssertEqual(snoozed.reminderAt, "2026-11-20T12:30")
        XCTAssertThrowsError(try store.snoozeReminder(plain.id, minutes: 0, now: now, calendar: cal))

        let scheduled = try store.setSchedule(
            plain.id,
            dueDate: nil,
            reminderAt: "2026-11-20T15:00",
            repeatRule: TaskRecurrence(frequency: .monthly, interval: 1, dayOfMonth: 20),
            now: now,
            calendar: cal
        )
        XCTAssertEqual(scheduled.dueDate, "2026-11-20") // auto-filled by schedule anchor
        XCTAssertEqual(scheduled.reminderAt, "2026-11-20T15:00")
        XCTAssertEqual(scheduled.parsedRepeat?.frequency, .monthly)
        XCTAssertEqual(scheduled.parsedRepeat?.dayOfMonth, 20)

        let cleared = try store.setSchedule(plain.id, dueDate: nil, reminderAt: nil, repeatRule: nil, now: now, calendar: cal)
        XCTAssertNil(cleared.dueDate)
        XCTAssertNil(cleared.reminderAt)
        XCTAssertNil(cleared.repeatRule)
    }

    // MARK: - SettingsStore Notification Fields

    func testNotificationSettingsDefaultsRoundTripAndValidation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-notif-settings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("settings.json")

        // Defaults on fresh store
        let store = try SettingsStore(path: path)
        let initial = store.current()
        XCTAssertFalse(initial.notificationsEnabled)
        XCTAssertTrue(initial.notificationSound)
        XCTAssertTrue(initial.notificationsAlwaysSystem)
        XCTAssertFalse(initial.dailyDigestEnabled)
        XCTAssertEqual(initial.dailyDigestTime, "09:00")

        // Update and round-trip from disk
        var patch = DotistSettingsPatch()
        patch.notificationsEnabled = true
        patch.notificationSound = false
        patch.notificationsAlwaysSystem = false
        patch.dailyDigestEnabled = true
        patch.dailyDigestTime = "08:15"
        let updated = try store.update(patch)
        XCTAssertTrue(updated.notificationsEnabled)
        XCTAssertFalse(updated.notificationSound)
        XCTAssertFalse(updated.notificationsAlwaysSystem)
        XCTAssertTrue(updated.dailyDigestEnabled)
        XCTAssertEqual(updated.dailyDigestTime, "08:15")

        let reloaded = try SettingsStore(path: path).current()
        XCTAssertEqual(reloaded, updated)

        let jsonObject = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: Any])
        XCTAssertEqual(jsonObject["notifications_enabled"] as? Bool, true)
        XCTAssertEqual(jsonObject["notification_sound"] as? Bool, false)
        XCTAssertEqual(jsonObject["notifications_always_system"] as? Bool, false)
        XCTAssertEqual(jsonObject["daily_digest_enabled"] as? Bool, true)
        XCTAssertEqual(jsonObject["daily_digest_time"] as? String, "08:15")

        // Invalid dailyDigestTime rejected
        for invalid in ["9:00", "24:00", "12:60", "abc", ""] {
            var badPatch = DotistSettingsPatch()
            badPatch.dailyDigestTime = invalid
            XCTAssertThrowsError(try store.update(badPatch), "Expected error for \(invalid)") { error in
                XCTAssertEqual((error as? TaskStoreError)?.message, "提醒时间格式应为 HH:mm")
            }
        }
        XCTAssertEqual(store.current().dailyDigestTime, "08:15")
    }

    // MARK: - Legacy Schema v5 Additive Column Migration

    func testLegacyV5DatabaseAddsReminderAndRepeatColumnsInPlace() throws {
        let store = try store()
        let task = try store.addTask(title: "Existing v5 task", category: "work", dueDate: "2026-11-20")
        _ = try store.setStartDate(task.id, date: "2026-11-19")
        let original = try store.listTasks()

        try store.database.write { db in
            try db.execute(sql: """
                ALTER TABLE tasks DROP COLUMN reminder_at;
                ALTER TABLE tasks DROP COLUMN repeat_rule;
                ALTER TABLE tasks DROP COLUMN repeat_next_id;
                """)
        }

        for _ in 0..<2 {
            let reopened = try TaskStore(databasePath: store.databasePath())
            XCTAssertEqual(try reopened.listTasks(), original)
            XCTAssertEqual(try reopened.database.read { try Int.fetchOne($0, sql: "PRAGMA user_version") }, 5)
            let cols = try reopened.database.read { try $0.columns(in: "tasks").map(\.name) }
            XCTAssertTrue(cols.contains("reminder_at"))
            XCTAssertTrue(cols.contains("repeat_rule"))
            XCTAssertTrue(cols.contains("repeat_next_id"))
        }

        // Verify new columns are immediately usable after migration
        let reopened = try TaskStore(databasePath: store.databasePath())
        let updated = try reopened.setSchedule(
            task.id,
            dueDate: "2026-11-20",
            reminderAt: "2026-11-20T08:00",
            repeatRule: TaskRecurrence(frequency: .daily)
        )
        XCTAssertEqual(updated.reminderAt, "2026-11-20T08:00")
        XCTAssertEqual(updated.parsedRepeat?.frequency, .daily)
    }
}
