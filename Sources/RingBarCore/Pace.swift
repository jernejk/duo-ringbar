import Foundation

public struct PaceSettings: Sendable, Equatable, Codable {
    public var graceFraction: Double
    public var onPaceFrom: Double
    public var yellowAt: Double
    public var orangeAt: Double
    public var redAt: Double
    /// The burn side starts when using the rest by the reset needs at least this multiple of the even rate.
    public var burnFrom: Double
    /// The multiple at which the burn side is at full strength.
    public var burnStrongAt: Double

    public init(graceFraction: Double = 0.03, onPaceFrom: Double = 0.9, yellowAt: Double = 1.0,
                orangeAt: Double = 1.15, redAt: Double = 4.0 / 3.0, burnFrom: Double = 1.5, burnStrongAt: Double = 3.0) {
        self.graceFraction = graceFraction
        self.onPaceFrom = onPaceFrom
        self.yellowAt = yellowAt
        self.orangeAt = orangeAt
        self.redAt = redAt
        self.burnFrom = burnFrom
        self.burnStrongAt = burnStrongAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PaceSettings()
        graceFraction = try c.decodeIfPresent(Double.self, forKey: .graceFraction) ?? d.graceFraction
        onPaceFrom = try c.decodeIfPresent(Double.self, forKey: .onPaceFrom) ?? d.onPaceFrom
        yellowAt = try c.decodeIfPresent(Double.self, forKey: .yellowAt) ?? d.yellowAt
        orangeAt = try c.decodeIfPresent(Double.self, forKey: .orangeAt) ?? d.orangeAt
        redAt = try c.decodeIfPresent(Double.self, forKey: .redAt) ?? d.redAt
        burnFrom = try c.decodeIfPresent(Double.self, forKey: .burnFrom) ?? d.burnFrom
        burnStrongAt = try c.decodeIfPresent(Double.self, forKey: .burnStrongAt) ?? d.burnStrongAt
    }
}

public enum PaceStatus: String, Sendable, Equatable {
    case under = "Under pace"
    case onPace = "On pace"
    case over = "Over pace"
    case farOver = "Far over"
    /// Well under the even line with little of the window left: a lot would go unused, so it's worth using more.
    case burn = "Room to burn"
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
    /// The multiple of the even rate needed to use what's left by the reset: (1 − used) / (1 − elapsed). 0 when used up.
    public var catchUp: Double
    /// The burn side's strength, 0–1, like `shadePosition` on the over side; with `burnOpacity`, 0 unless `status == .burn`.
    public var burnPosition: Double
    public var burnOpacity: Double
    /// Burn side only: the share of the allowance left unused at the reset if the reading's rate continues.
    public var unusedAtReset: Double?
}

public enum Pace {
    public static func ratio(used: Double, elapsed: Double, grace: Double) -> Double {
        used / max(elapsed, grace, 1e-6)
    }

    public static func status(ratio: Double, used: Double, elapsed: Double, settings: PaceSettings) -> PaceStatus {
        if used >= 1 { return .farOver }
        if elapsed < settings.graceFraction && used >= elapsed { return .onPace }
        let ahead = lead(used: used, elapsed: elapsed, settings: settings) > 0
        if ahead && ratio >= settings.redAt { return .farOver }
        if ahead && ratio > settings.yellowAt { return .over }
        if !ahead && used >= elapsed { return .onPace }
        if ratio >= settings.onPaceFrom { return .onPace }
        return .under
    }

    static func lead(used: Double, elapsed: Double, settings: PaceSettings) -> Double {
        guard elapsed >= settings.graceFraction else { return 0 }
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
        var status = status(ratio: r, used: used, elapsed: e, settings: settings)
        // Used up is always full red, even late in the window where the lead over elapsed time is within the grace.
        let exhausted = used >= 1
        let catchUp = catchUp(used: used, elapsed: e)
        var burn = (position: 0.0, opacity: 0.0)
        var unused: Double?
        if status == .under || status == .onPace, let b = burnSide(used: used, elapsed: e, catchUp: catchUp, settings: settings) {
            status = .burn
            burn = b
            unused = max(0, 1 - max(used, 0) / e)
        }
        return PaceResult(
            ratio: r,
            status: status,
            shadePosition: exhausted ? 1 : shadePosition(ratio: r, settings: settings),
            shadeOpacity: exhausted ? 1 : shadeOpacity(used: used, elapsed: e, settings: settings),
            deltaPoints: (used - e) * 100,
            elapsedAtReading: e,
            projection: projection(used: used, elapsed: e, window: window, status: status, settings: settings),
            catchUp: catchUp,
            burnPosition: burn.position,
            burnOpacity: burn.opacity,
            unusedAtReset: unused)
    }

    /// The multiple of the even rate that would use the rest of the allowance by the reset; 0 once it's used up.
    public static func catchUp(used: Double, elapsed: Double) -> Double {
        guard used < 1 else { return 0 }
        return (1 - max(used, 0)) / max(1 - elapsed, 1e-6)
    }

    /// The burn side ("Room to burn"): more than the grace behind the even line, and using the rest by the reset needs at
    /// least `burnFrom`× the even rate. Position runs on a log scale from `burnFrom` (0) to `burnStrongAt` (1); opacity fades
    /// in over the grace past the line, like the over side's shade. Nil when it doesn't apply.
    static func burnSide(used: Double, elapsed: Double, catchUp: Double,
                         settings: PaceSettings) -> (position: Double, opacity: Double)? {
        let behind = elapsed - used - settings.graceFraction
        // A reading at the very end of its window has no time left to act on, so it is never "room to burn".
        guard behind > 1e-9, used < 1, elapsed < 1, catchUp >= settings.burnFrom, settings.burnStrongAt > settings.burnFrom,
              settings.burnFrom > 0 else { return nil }
        let position = min(max((log(catchUp) - log(settings.burnFrom)) / (log(settings.burnStrongAt) - log(settings.burnFrom)), 0), 1)
        let opacity = settings.graceFraction > 0 ? Shade.smoothstep(behind / settings.graceFraction) : 1
        return (position, opacity)
    }

    static func projection(used: Double, elapsed: Double, window: UsageWindow, status: PaceStatus,
                           settings: PaceSettings) -> Projection {
        if elapsed < settings.graceFraction && used > elapsed + settings.graceFraction && used < 1 { return .tooEarly }
        guard status == .over || status == .farOver else { return .none }
        if used >= 1 { return .usedUp }
        guard elapsed > 1e-6, elapsed >= settings.graceFraction, used > 0 else { return .tooEarly }
        let runOut = window.start.addingTimeInterval(window.duration * elapsed / used)
        guard runOut < window.end else { return .none }
        return .runsOut(at: runOut, beforeReset: window.end.timeIntervalSince(runOut))
    }
}
