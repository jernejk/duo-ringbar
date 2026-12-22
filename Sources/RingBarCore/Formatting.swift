import Foundation

public struct DisplayFormatter: Sendable {
    public var timeZone: TimeZone
    public var locale: Locale

    /// The default time zone follows the system's, so a long-running app shows local times after the Mac changes zone.
    public init(timeZone: TimeZone = .autoupdatingCurrent, locale: Locale = Locale(identifier: "en_AU")) {
        self.timeZone = timeZone
        self.locale = locale
    }

    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        c.locale = locale
        return c
    }

    private func minuteRounded(_ date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / 60).rounded() * 60)
    }

    public func dayDateTime(_ date: Date) -> String {
        let style = Date.VerbatimFormatStyle(
            format: "\(weekday: .abbreviated) \(day: .defaultDigits) \(month: .abbreviated) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
            locale: locale, timeZone: timeZone, calendar: calendar)
        return minuteRounded(date).formatted(style)
    }

    public func dayTime(_ date: Date) -> String {
        let style = Date.VerbatimFormatStyle(
            format: "\(weekday: .abbreviated) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
            locale: locale, timeZone: timeZone, calendar: calendar)
        return minuteRounded(date).formatted(style)
    }

    /// "08:00"
    public func clock(_ date: Date) -> String { String(dayTime(date).suffix(5)) }

    static let longest: TimeInterval = 100 * 365 * 86_400

    public static func duration(_ seconds: TimeInterval) -> String {
        let s = seconds.isFinite ? min(max(seconds, 0), longest) : 0
        let minutes = Int((s / 60).rounded(.down))
        if minutes < 1 { return "<1m" }
        let d = minutes / 1_440, h = (minutes % 1_440) / 60, m = minutes % 60
        if d > 0 { return h > 0 ? "\(d)d \(h)h" : "\(d)d" }
        if h > 0 { return m > 0 ? "\(h)h \(m)m" : "\(h)h" }
        return "\(m)m"
    }

    public static func age(_ seconds: TimeInterval) -> String {
        let s = seconds.isFinite ? min(max(seconds, 0), longest) : 0
        if s < 60 { return "just now" }
        if s < 3_600 { return "\(Int(s / 60)) min ago" }
        if s < 86_400 { return "\(Int(s / 3_600)) h ago" }
        return "\(Int(s / 86_400)) d ago"
    }

    public static func percent(_ fraction: Double) -> String {
        let p = fraction.isFinite ? min(max(fraction, -10), 10) * 100 : 0
        if p > 0 && p < 0.5 { return "<1%" }
        return "\(Int(p.rounded()))%"
    }

    public static func windowNoun(_ window: UsageWindow) -> String {
        switch window.kind {
        case .week: "week"
        case .month: "month"
        case .fiveHours: "5-hour window"
        case .other: "window"
        }
    }
}
