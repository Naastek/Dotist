import Foundation

/// Floating local wall-clock reminder timestamp in `YYYY-MM-DDTHH:mm` format.
public struct TaskReminder: Equatable, Hashable, Sendable {
    public let date: String
    public let hour: Int
    public let minute: Int

    public var timeString: String {
        String(format: "%02d:%02d", hour, minute)
    }

    public var rawValue: String {
        "\(date)T\(timeString)"
    }

    public init?(rawValue: String) {
        let bytes = Array(rawValue.utf8)
        guard bytes.count == 16, bytes[10] == 84 else { return nil } // 'T'
        let datePart = String(decoding: bytes[0..<10], as: UTF8.self)
        let timePart = String(decoding: bytes[11..<16], as: UTF8.self)
        guard let (hour, minute) = Self.parseTimeHHMM(timePart) else { return nil }
        self.init(date: datePart, hour: hour, minute: minute)
    }

    public init?(date: String, hour: Int, minute: Int) {
        guard CivilDate(rawValue: date) != nil,
              (0...23).contains(hour),
              (0...59).contains(minute) else { return nil }
        self.date = date
        self.hour = hour
        self.minute = minute
    }

    public func dateComponents() -> DateComponents {
        let civil = CivilDate(rawValue: date)!
        return DateComponents(year: civil.year, month: civil.month, day: civil.day, hour: hour, minute: minute)
    }

    private static func gregorianCalendar(timeZone: TimeZone) -> Calendar {
        var civil = Calendar(identifier: .gregorian)
        civil.timeZone = timeZone
        return civil
    }

    public func fireDate(in calendar: Calendar = .current) -> Date? {
        Self.gregorianCalendar(timeZone: calendar.timeZone).date(from: dateComponents())
    }

    public static func snoozed(minutes: Int, from now: Date = Date(), calendar: Calendar = .current) -> TaskReminder {
        let civil = gregorianCalendar(timeZone: calendar.timeZone)
        let target = civil.date(byAdding: .minute, value: minutes, to: now)
            ?? now.addingTimeInterval(TimeInterval(minutes * 60))
        let components = civil.dateComponents([.year, .month, .day, .hour, .minute], from: target)
        let dateString = String(
            format: "%04d-%02d-%02d",
            components.year ?? 1970,
            components.month ?? 1,
            components.day ?? 1
        )
        return TaskReminder(date: dateString, hour: components.hour ?? 0, minute: components.minute ?? 0)!
    }

    public static func validateTimeHHMM(_ value: String) -> Bool {
        parseTimeHHMM(value) != nil
    }

    public static func parseTimeHHMM(_ value: String) -> (Int, Int)? {
        let bytes = Array(value.utf8)
        guard bytes.count == 5, bytes[2] == 58 else { return nil } // ':'
        guard let hour = CivilDate.parseDigits(bytes[0..<2]),
              let minute = CivilDate.parseDigits(bytes[3..<5]),
              (0...23).contains(hour),
              (0...59).contains(minute) else { return nil }
        return (hour, minute)
    }
}
