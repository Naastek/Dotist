import DotistCore
import Foundation

@MainActor
private enum DotistDateFormatCache {
    private static var localizedFormatters: [String: DateFormatter] = [:]
    private static var intervalFormatters: [String: DateIntervalFormatter] = [:]
    private static var shortWeekdays: [String: [String]] = [:]

    static func localizedDateFormatter(language: String, template: String) -> DateFormatter {
        let key = "\(language)|\(template)"
        if let cached = localizedFormatters[key] { return cached }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: language)
        formatter.setLocalizedDateFormatFromTemplate(template)
        localizedFormatters[key] = formatter
        return formatter
    }

    static func intervalFormatter(language: String, template: String) -> DateIntervalFormatter {
        let key = "\(language)|\(template)"
        if let cached = intervalFormatters[key] { return cached }
        let formatter = DateIntervalFormatter()
        formatter.locale = Locale(identifier: language)
        formatter.dateTemplate = template
        intervalFormatters[key] = formatter
        return formatter
    }

    static func shortWeekdaySymbols(language: String) -> [String] {
        if let cached = shortWeekdays[language] { return cached }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: language)
        let symbols = formatter.shortWeekdaySymbols ?? []
        shortWeekdays[language] = symbols
        return symbols
    }
}

@MainActor
extension AppModel {
    var language: String {
        let setting = settings.language
        let code = setting == "system" ? (Locale.preferredLanguages.first ?? "en") : setting
        let lower = code.lowercased()
        if lower.hasPrefix("zh") { return "zh-CN" }
        if lower.hasPrefix("fr") { return "fr" }
        return "en"
    }

    func text(_ source: String) -> String { dictionary[language]?[source] ?? source }

    func todayCountLabel(_ count: Int) -> String {
        text("今天还有 {n} 件未完成任务（含逾期）").replacingOccurrences(of: "{n}", with: "\(count)")
    }

    func dueLabel(_ value: String) -> String {
        guard let date = Date.dotistDay(value) else { return value }
        let now = Date()
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        if days == -1 { return text("昨天") }
        if days == 0 { return text("今天") }
        if days == 1 { return text("明天") }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        let template = sameYear ? "MMMd" : "yyyyMMMd"
        return DotistDateFormatCache.localizedDateFormatter(language: language, template: template).string(from: date)
    }

    /// Formats a custom calendar date or date-range filter unambiguously using native locale rules,
    /// avoiding confusing mixed labels like "12月1日 – 周五" when one endpoint falls within the next 6 days.
    func dateRangeLabel(start: String, end: String, now: Date = Date()) -> String {
        guard let startDate = Date.dotistDay(start) else { return start == end ? start : "\(start) – \(end)" }
        let endDate = Date.dotistDay(end) ?? startDate
        let calendar = Calendar.current
        let currentYear = calendar.component(.year, from: now)

        if start == end {
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: startDate)).day ?? 0
            if days == -1 { return text("昨天") }
            if days == 0 { return text("今天") }
            if days == 1 { return text("明天") }
            let sameYear = calendar.component(.year, from: startDate) == currentYear
            let template = sameYear ? "MMMd" : "yyyyMMMd"
            return DotistDateFormatCache.localizedDateFormatter(language: language, template: template).string(from: startDate)
        }

        let low = min(startDate, endDate)
        let high = max(startDate, endDate)
        let sameYearAsNow = calendar.component(.year, from: low) == currentYear
            && calendar.component(.year, from: high) == currentYear
        let template = sameYearAsNow ? "MMMd" : "yyyyMMMd"
        return DotistDateFormatCache.intervalFormatter(language: language, template: template).string(from: low, to: high)
    }

    func repeatSummary(for rule: TaskRecurrence) -> String {
        if rule.interval == 1 {
            switch rule.frequency {
            case .daily:
                return text("每天")
            case .weekdays:
                return text("每个工作日")
            case .weekly:
                if let weekdays = rule.weekdays, !weekdays.isEmpty {
                    let symbols = DotistDateFormatCache.shortWeekdaySymbols(language: language)
                    let labels = weekdays.compactMap { day -> String? in
                        let idx = day - 1
                        return symbols.indices.contains(idx) ? symbols[idx] : nil
                    }
                    if !labels.isEmpty {
                        let sep = language.hasPrefix("zh") ? "、" : ", "
                        return text("每周 {days}").replacingOccurrences(of: "{days}", with: labels.joined(separator: sep))
                    }
                }
                return text("每周")
            case .monthly:
                if let day = rule.dayOfMonth {
                    return text("每月 {day} 日").replacingOccurrences(of: "{day}", with: "\(day)")
                }
                return text("每月")
            case .yearly:
                return text("每年")
            }
        }
        let n = "\(rule.interval)"
        switch rule.frequency {
        case .daily:
            return text("每 {n} 天").replacingOccurrences(of: "{n}", with: n)
        case .weekdays:
            return text("每 {n} 个工作日").replacingOccurrences(of: "{n}", with: n)
        case .weekly:
            return text("每 {n} 周").replacingOccurrences(of: "{n}", with: n)
        case .monthly:
            return text("每 {n} 个月").replacingOccurrences(of: "{n}", with: n)
        case .yearly:
            return text("每 {n} 年").replacingOccurrences(of: "{n}", with: n)
        }
    }

    func reminderLabel(_ rawValue: String, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let reminder = TaskReminder(rawValue: rawValue),
              let date = Date.dotistDay(reminder.date) else { return rawValue }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        if days == -1 { return "\(text("昨天")) \(reminder.timeString)" }
        if days == 0 { return "\(text("今天")) \(reminder.timeString)" }
        if days == 1 { return "\(text("明天")) \(reminder.timeString)" }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        let template = sameYear ? "MMMd" : "yyyyMMMd"
        let formattedDate = DotistDateFormatCache.localizedDateFormatter(language: language, template: template).string(from: date)
        return "\(formattedDate) \(reminder.timeString)"
    }
}

extension Date {
    private static let dotistDayLock = NSLock()
    private static let dotistDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    var dotistDay: String {
        Self.dotistDayLock.withLock {
            Self.dotistDayFormatter.timeZone = TimeZone.current
            return Self.dotistDayFormatter.string(from: self)
        }
    }

    static func dotistDay(_ value: String) -> Date? {
        dotistDayLock.withLock {
            dotistDayFormatter.timeZone = TimeZone.current
            return dotistDayFormatter.date(from: value)
        }
    }
}
