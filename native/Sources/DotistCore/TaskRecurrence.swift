import Foundation

/// Gregorian civil date (`YYYY-MM-DD`) arithmetic without time zone or DST drift.
struct CivilDate: Equatable, Comparable, Hashable, Sendable {
    let year: Int
    let month: Int
    let day: Int

    init?(year: Int, month: Int, day: Int) {
        guard (1...9999).contains(year), (1...12).contains(month) else { return nil }
        let maxDay = Self.daysInMonth(year: year, month: month)
        guard (1...maxDay).contains(day) else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    init?(rawValue: String) {
        let bytes = Array(rawValue.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45 else { return nil } // '-'
        guard let y = Self.parseDigits(bytes[0..<4]),
              let m = Self.parseDigits(bytes[5..<7]),
              let d = Self.parseDigits(bytes[8..<10]) else { return nil }
        self.init(year: y, month: m, day: d)
    }

    var formatted: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    /// Days since 1970-01-01 (Howard Hinnant's Gregorian civil algorithm).
    var daysSinceEpoch: Int {
        let y = year - (month <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    /// Gregorian weekday matching Foundation (`1` = Sunday ... `7` = Saturday).
    var weekday: Int {
        Self.weekday(forDaysSinceEpoch: daysSinceEpoch)
    }

    static func weekday(forDaysSinceEpoch days: Int) -> Int {
        ((days + 4) % 7 + 7) % 7 + 1
    }

    static func from(daysSinceEpoch z: Int) -> CivilDate? {
        let shifted = z + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let doe = shifted - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp + (mp < 10 ? 3 : -9)
        return CivilDate(year: y + (m <= 2 ? 1 : 0), month: m, day: d)
    }

    static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2: return isLeapYear(year) ? 29 : 28
        default: return 0
        }
    }

    static func isLeapYear(_ year: Int) -> Bool {
        (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
    }

    static func parseDigits(_ slice: ArraySlice<UInt8>) -> Int? {
        var result = 0
        for byte in slice {
            guard byte >= 48 && byte <= 57 else { return nil } // '0'...'9'
            result = result * 10 + Int(byte - 48)
        }
        return result
    }

    static func < (lhs: CivilDate, rhs: CivilDate) -> Bool {
        if lhs.year != rhs.year { return lhs.year < rhs.year }
        if lhs.month != rhs.month { return lhs.month < rhs.month }
        return lhs.day < rhs.day
    }
}

public struct TaskRecurrence: Codable, Equatable, Hashable, Sendable {
    public enum Frequency: String, Codable, CaseIterable, Sendable {
        case daily, weekdays, weekly, monthly, yearly

        public var presetLabelKey: String {
            switch self {
            case .daily: return "每天"
            case .weekdays: return "每个工作日"
            case .weekly: return "每周"
            case .monthly: return "每月"
            case .yearly: return "每年"
            }
        }
    }

    public enum Anchor: String, Codable, CaseIterable, Sendable {
        case schedule, completion
    }

    public var frequency: Frequency
    public var interval: Int
    public var weekdays: [Int]?
    public var dayOfMonth: Int?
    public var anchor: Anchor
    public var endDate: String?

    public init(
        frequency: Frequency,
        interval: Int = 1,
        weekdays: [Int]? = nil,
        dayOfMonth: Int? = nil,
        anchor: Anchor = .schedule,
        endDate: String? = nil
    ) {
        self.frequency = frequency
        self.interval = interval
        self.weekdays = weekdays
        self.dayOfMonth = dayOfMonth
        self.anchor = anchor
        self.endDate = endDate
    }

    private enum CodingKeys: String, CodingKey {
        case frequency, interval, weekdays, dayOfMonth, anchor, endDate
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        frequency = try container.decode(Frequency.self, forKey: .frequency)
        interval = try container.decodeIfPresent(Int.self, forKey: .interval) ?? 1
        weekdays = try container.decodeIfPresent([Int].self, forKey: .weekdays)
        dayOfMonth = try container.decodeIfPresent(Int.self, forKey: .dayOfMonth)
        anchor = try container.decodeIfPresent(Anchor.self, forKey: .anchor) ?? .schedule
        endDate = try container.decodeIfPresent(String.self, forKey: .endDate)
    }

    public static func parse(_ raw: String?) throws -> TaskRecurrence? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let decoded: TaskRecurrence
        do {
            decoded = try JSONDecoder().decode(TaskRecurrence.self, from: Data(trimmed.utf8))
        } catch {
            throw TaskStoreError("重复规则格式无效")
        }
        return try decoded.validated()
    }

    public func validated() throws -> TaskRecurrence {
        guard (1...365).contains(interval) else {
            throw TaskStoreError("重复间隔需在 1 到 365 之间")
        }
        if let endDate {
            guard CivilDate(rawValue: endDate) != nil else {
                throw TaskStoreError("结束日期格式应为 YYYY-MM-DD")
            }
        }
        var normalizedWeekdays: [Int]? = nil
        if let weekdays {
            guard weekdays.allSatisfy({ (1...7).contains($0) }) else {
                throw TaskStoreError("重复星期需在 1 到 7 之间")
            }
            if frequency == .weekly {
                let uniqueSorted = Array(Set(weekdays)).sorted()
                normalizedWeekdays = uniqueSorted.isEmpty ? nil : uniqueSorted
            }
        }
        var normalizedDayOfMonth: Int? = nil
        if let dayOfMonth {
            guard (1...31).contains(dayOfMonth) else {
                throw TaskStoreError("每月日期需在 1 到 31 之间")
            }
            if frequency == .monthly {
                normalizedDayOfMonth = dayOfMonth
            }
        }
        return TaskRecurrence(
            frequency: frequency,
            interval: interval,
            weekdays: normalizedWeekdays,
            dayOfMonth: normalizedDayOfMonth,
            anchor: anchor,
            endDate: endDate
        )
    }

    public func encodedString() throws -> String {
        let normalized = try validated()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(normalized), as: UTF8.self)
    }

    public func nextDueDate(currentDueDate: String?, completedOn: String, calendar: Calendar = .current) -> String? {
        _ = calendar // Civil-date math uses Gregorian dates independent of non-Gregorian calendars.
        guard (1...365).contains(interval) else { return nil }
        let baseString = (anchor == .completion) ? completedOn : (currentDueDate ?? completedOn)
        guard let base = CivilDate(rawValue: baseString) else { return nil }
        if let endDate, CivilDate(rawValue: endDate) == nil { return nil }

        let next: CivilDate?
        switch frequency {
        case .daily:
            next = CivilDate.from(daysSinceEpoch: base.daysSinceEpoch + interval)

        case .weekdays:
            var cursor = base.daysSinceEpoch
            var remaining = interval
            while remaining > 0 {
                cursor += 1
                let w = CivilDate.weekday(forDaysSinceEpoch: cursor)
                if (2...6).contains(w) {
                    remaining -= 1
                }
            }
            next = CivilDate.from(daysSinceEpoch: cursor)

        case .weekly:
            let matching = Set((weekdays ?? []).filter { (1...7).contains($0) })
            if matching.isEmpty {
                next = CivilDate.from(daysSinceEpoch: base.daysSinceEpoch + 7 * interval)
            } else {
                let baseDays = base.daysSinceEpoch
                // Mon=0, Tue=1, Wed=2, Thu=3, Fri=4, Sat=5, Sun=6
                let mondayOffset = (base.weekday + 5) % 7
                let weekMonday = baseDays - mondayOffset
                let weekSunday = weekMonday + 6
                var found: Int? = nil
                if baseDays < weekSunday {
                    for day in (baseDays + 1)...weekSunday {
                        if matching.contains(CivilDate.weekday(forDaysSinceEpoch: day)) {
                            found = day
                            break
                        }
                    }
                }
                if found == nil {
                    let targetMonday = weekMonday + 7 * interval
                    for offset in 0...6 {
                        let candidate = targetMonday + offset
                        if matching.contains(CivilDate.weekday(forDaysSinceEpoch: candidate)) {
                            found = candidate
                            break
                        }
                    }
                }
                next = found.flatMap(CivilDate.from(daysSinceEpoch:))
            }

        case .monthly:
            let totalMonths = (base.year * 12 + (base.month - 1)) + interval
            let targetYear = totalMonths / 12
            let targetMonth = (totalMonths % 12) + 1
            let desiredDay = dayOfMonth ?? base.day
            let clampedDay = min(max(desiredDay, 1), CivilDate.daysInMonth(year: targetYear, month: targetMonth))
            next = CivilDate(year: targetYear, month: targetMonth, day: clampedDay)

        case .yearly:
            let targetYear = base.year + interval
            let targetMonth = base.month
            let clampedDay = min(base.day, CivilDate.daysInMonth(year: targetYear, month: targetMonth))
            next = CivilDate(year: targetYear, month: targetMonth, day: clampedDay)
        }

        guard let next else { return nil }
        let formatted = next.formatted
        if let endDate, formatted > endDate { return nil }
        return formatted
    }

    public static func dayDelta(from: String, to: String) -> Int? {
        guard let start = CivilDate(rawValue: from), let end = CivilDate(rawValue: to) else { return nil }
        return end.daysSinceEpoch - start.daysSinceEpoch
    }

    public static func shiftDate(_ day: String, byDays delta: Int) -> String? {
        guard let civil = CivilDate(rawValue: day) else { return nil }
        return CivilDate.from(daysSinceEpoch: civil.daysSinceEpoch + delta)?.formatted
    }

    public static func shiftReminder(_ reminderAt: String, byDays delta: Int) -> String? {
        guard let reminder = TaskReminder(rawValue: reminderAt),
              let shiftedDate = shiftDate(reminder.date, byDays: delta) else { return nil }
        return TaskReminder(date: shiftedDate, hour: reminder.hour, minute: reminder.minute)?.rawValue
    }

    public static func civilDateString(for date: Date, calendar: Calendar = .current) -> String {
        var civil = Calendar(identifier: .gregorian)
        civil.timeZone = calendar.timeZone
        let components = civil.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year ?? 1970, components.month ?? 1, components.day ?? 1)
    }
}
