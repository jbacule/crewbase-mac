import Foundation

/// How often a routine runs (PRD 7.6).
public enum RoutineFrequency: String, Codable, Sendable, CaseIterable {
    case hourly, daily, weekdays, weekly, monthly
}

/// When a routine runs: a frequency, a time of day ("HH:mm"), and for weekly and monthly routines the
/// weekday (0 = Sunday … 6 = Saturday, as in the prototype) or the day of the month (1–28).
///
/// Times are wall-clock times in `calendar`'s time zone, so a 09:00 routine stays at 09:00 across
/// daylight-saving changes. A time that does not exist on a given day (skipped by a spring-forward
/// change) moves to the next valid time; a repeated time runs once, at its first occurrence.
public struct RoutineSchedule: Sendable, Hashable {
    public static let maxMonthday = 28

    public var freq: RoutineFrequency
    public var time: String
    public var weekday: Int
    public var monthday: Int

    public init(freq: RoutineFrequency = .daily, time: String = "09:00", weekday: Int = 1, monthday: Int = 1) {
        self.freq = freq
        self.time = time
        self.weekday = weekday
        self.monthday = monthday
    }

    /// Hour and minute parsed from `time`, clamped to valid values (bad input reads as 00:00).
    public var hourMinute: (hour: Int, minute: Int) {
        let parts = time.split(separator: ":").map { Int($0.trimmingCharacters(in: .whitespaces)) ?? 0 }
        let hour = parts.first ?? 0
        let minute = parts.count > 1 ? parts[1] : 0
        return (min(max(hour, 0), 23), min(max(minute, 0), 59))
    }

    /// The first run strictly after `from` (Unix ms), or nil if none is found within about 400 days.
    public func nextRun(after from: Int64, calendar: Calendar) -> Int64? {
        let start = Date(timeIntervalSince1970: TimeInterval(from) / 1000)
        let (hour, minute) = hourMinute
        if freq == .hourly {
            // The next hh:mm, in absolute hours, so a DST change neither skips nor doubles a run.
            guard let hourStart = calendar.dateInterval(of: .hour, for: start)?.start else { return nil }
            var candidate = hourStart.addingTimeInterval(TimeInterval(minute * 60))
            while Self.millis(candidate) <= from { candidate.addTimeInterval(3600) }
            return Self.millis(candidate)
        }
        var day = calendar.startOfDay(for: start)
        for _ in 0..<400 {
            if matches(day, calendar: calendar),
               let candidate = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day,
                                             matchingPolicy: .nextTime, repeatedTimePolicy: .first,
                                             direction: .forward),
               Self.millis(candidate) > from {
                return Self.millis(candidate)
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
            day = calendar.startOfDay(for: next)
        }
        return nil
    }

    /// Every run in `[start, end)`, at most `limit`, for the calendar view.
    public func occurrences(from start: Int64, to end: Int64, calendar: Calendar, limit: Int = 400) -> [Int64] {
        var out: [Int64] = []
        var cursor = start - 1
        while out.count < limit, let next = nextRun(after: cursor, calendar: calendar), next < end {
            out.append(next)
            cursor = next
        }
        return out
    }

    private func matches(_ day: Date, calendar: Calendar) -> Bool {
        let weekdayIndex = calendar.component(.weekday, from: day) - 1 // 0 = Sunday
        switch freq {
        case .hourly, .daily: return true
        case .weekdays: return (1...5).contains(weekdayIndex)
        case .weekly: return weekdayIndex == ((weekday % 7) + 7) % 7
        case .monthly: return calendar.component(.day, from: day) == min(max(monthday, 1), Self.maxMonthday)
        }
    }

    static func millis(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }
}

extension Calendar {
    /// A Gregorian calendar in `timeZone`, for schedules.
    public static func scheduling(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }
}
