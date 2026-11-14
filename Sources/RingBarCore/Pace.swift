import Foundation

public struct PaceSettings: Sendable, Equatable, Codable {
    public var graceFraction: Double
    public var onPaceFrom: Double
    public var yellowAt: Double
    public var orangeAt: Double
    public var redAt: Double

    public init(graceFraction: Double = 0.03, onPaceFrom: Double = 0.9, yellowAt: Double = 1.0,
                orangeAt: Double = 1.15, redAt: Double = 4.0 / 3.0) {
        self.graceFraction = graceFraction
        self.onPaceFrom = onPaceFrom
        self.yellowAt = yellowAt
        self.orangeAt = orangeAt
        self.redAt = redAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PaceSettings()
        graceFraction = try c.decodeIfPresent(Double.self, forKey: .graceFraction) ?? d.graceFraction
        onPaceFrom = try c.decodeIfPresent(Double.self, forKey: .onPaceFrom) ?? d.onPaceFrom
        yellowAt = try c.decodeIfPresent(Double.self, forKey: .yellowAt) ?? d.yellowAt
        orangeAt = try c.decodeIfPresent(Double.self, forKey: .orangeAt) ?? d.orangeAt
        redAt = try c.decodeIfPresent(Double.self, forKey: .redAt) ?? d.redAt
    }
}

public enum PaceStatus: String, Sendable, Equatable {
    case under = "Under pace"
    case onPace = "On pace"
    case over = "Over pace"
    case farOver = "Far over"
}

public enum Projection: Sendable, Equatable {
    case none
    case tooEarly
    case usedUp
    case runsOut(at: Date, beforeReset: TimeInterval)
}

public struct PaceResult: Sendable, Equatable {
    public var ratio: Double
    public var status: PaceStatus
    public var shadePosition: Double
    public var shadeOpacity: Double
    public var deltaPoints: Double
    public var elapsedAtReading: Double
    public var projection: Projection
}

public enum Pace {
    public static func ratio(used: Double, elapsed: Double, grace: Double) -> Double {
        used / max(elapsed, grace, 1e-6)
    }

    public static func status(ratio: Double, used: Double, elapsed: Double, settings: PaceSettings) -> PaceStatus {
        if used >= 1 { return .farOver }
        let ahead = lead(used: used, elapsed: elapsed, settings: settings) > 0
        if ahead && ratio >= settings.redAt { return .farOver }
        if ahead && ratio > settings.yellowAt { return .over }
        if ratio >= settings.onPaceFrom { return .onPace }
        return .under
    }

    static func lead(used: Double, elapsed: Double, settings: PaceSettings) -> Double {
        let beyondGrace = used - elapsed - settings.graceFraction
        return beyondGrace > 1e-9 ? beyondGrace : 0
    }

    public static func shadeOpacity(used: Double, elapsed: Double, settings: PaceSettings) -> Double {
        let lead = lead(used: used, elapsed: elapsed, settings: settings)
        guard lead > 0 else { return 0 }
        return settings.graceFraction > 0 ? Shade.smoothstep(lead / settings.graceFraction) : 1
    }

    public static func shadePosition(ratio: Double, settings: PaceSettings) -> Double {
        let s = settings
        guard ratio > s.yellowAt else { return 0 }
        if ratio < s.orangeAt { return 0.5 * (ratio - s.yellowAt) / (s.orangeAt - s.yellowAt) }
        if ratio < s.redAt { return 0.5 + 0.5 * (ratio - s.orangeAt) / (s.redAt - s.orangeAt) }
        return 1
    }

    public static func evaluate(used: Double, window: UsageWindow, observedAt: Date,
                                settings: PaceSettings) -> PaceResult {
        let e = window.elapsedFraction(at: observedAt)
        let r = ratio(used: used, elapsed: e, grace: settings.graceFraction)
        let status = status(ratio: r, used: used, elapsed: e, settings: settings)
        // Used up is always full red, even late in the window where the lead over elapsed time is within the grace.
        let exhausted = used >= 1
        return PaceResult(
            ratio: r,
            status: status,
            shadePosition: exhausted ? 1 : shadePosition(ratio: r, settings: settings),
            shadeOpacity: exhausted ? 1 : shadeOpacity(used: used, elapsed: e, settings: settings),
            deltaPoints: (used - e) * 100,
            elapsedAtReading: e,
            projection: projection(used: used, elapsed: e, window: window, status: status, settings: settings))
    }

    static func projection(used: Double, elapsed: Double, window: UsageWindow, status: PaceStatus,
                           settings: PaceSettings) -> Projection {
        guard status == .over || status == .farOver else { return .none }
        if used >= 1 { return .usedUp }
        guard elapsed > 1e-6, elapsed >= settings.graceFraction, used > 0 else { return .tooEarly }
        let runOut = window.start.addingTimeInterval(window.duration * elapsed / used)
        guard runOut < window.end else { return .none }
        return .runsOut(at: runOut, beforeReset: window.end.timeIntervalSince(runOut))
    }
}
