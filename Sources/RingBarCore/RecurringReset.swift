import Foundation

public struct RecurringReset: Sendable, Equatable {
    public enum Period: Sendable, Equatable {
        case weekly(weekday: Int)
        case monthly(day: Int)
    }

    public var period: Period
    public var hour: Int
    public var minute: Int
    public var timeZone: TimeZone

    static let weekdays = ["SUN": 1, "MON": 2, "TUE": 3, "WED": 4, "THU": 5, "FRI": 6, "SAT": 7]

    public static func parse(_ text: String) -> RecurringReset? {
        let parts = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        let period: Period
        let rest: ArraySlice<String>
        if parts.count == 3, let weekday = weekdays[parts[0].uppercased()] {
            period = .weekly(weekday: weekday)
            rest = parts[1...]
        } else if parts.count == 4, parts[0].uppercased() == "MONTH", let day = Int(parts[1]), (1...28).contains(day) {
            period = .monthly(day: day)
            rest = parts[2...]
        } else {
            return nil
        }
        let hm = rest[rest.startIndex].split(separator: ":")
        guard hm.count == 2, let h = Int(hm[0]), let m = Int(hm[1]), (0...23).contains(h), (0...59).contains(m),
              let zone = TimeZone(identifier: rest[rest.startIndex + 1]) else { return nil }
        return RecurringReset(period: period, hour: h, minute: m, timeZone: zone)
    }

    var matching: DateComponents {
        switch period {
        case .weekly(let weekday): DateComponents(hour: hour, minute: minute, weekday: weekday)
        case .monthly(let day): DateComponents(day: day, hour: hour, minute: minute)
        }
    }

    public func window(containing date: Date) -> UsageWindow? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let end = calendar.nextDate(after: date, matching: matching,
                                          matchingPolicy: .nextTimePreservingSmallerComponents,
                                          repeatedTimePolicy: .first, direction: .forward),
              let start = calendar.nextDate(after: date.addingTimeInterval(1), matching: matching,
                                            matchingPolicy: .nextTimePreservingSmallerComponents,
                                            repeatedTimePolicy: .first, direction: .backward)
        else { return nil }
        return UsageWindow(start: start, end: end)
    }
}
