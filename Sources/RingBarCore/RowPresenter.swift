import Foundation

public struct RowPresentation: Sendable, Equatable {
    public enum Tone: Sendable, Equatable {
        case secondary, warning, critical
    }

    public struct Line: Sendable, Equatable {
        public var text: String
        public var tone: Tone

        public init(text: String, tone: Tone) {
            self.text = text
            self.tone = tone
        }
    }

    public var title: String
    public var trailing: String
    public var color: RGBA
    public var remaining: Double?
    public var tick: Double?
    public var shadePosition: Double
    public var shadeOpacity: Double
    public var stale: Bool
    public var lines: [Line]

    public var accessibilityLabel: String {
        ([title, trailing] + lines.map(\.text)).joined(separator: ", ")
    }
}

public enum RowPresenter {
    public static func present(_ state: SubscriptionState, now: Date, formatter: DisplayFormatter,
                               extra: [RowPresentation.Line] = []) -> RowPresentation {
        var lines: [RowPresentation.Line] = []
        func add(_ text: String, _ tone: RowPresentation.Tone = .secondary) {
            lines.append(.init(text: text, tone: tone))
        }

        guard state.freshness != .unknown, let used = state.used, let snapshot = state.snapshot else {
            add("No reliable reading — \(state.unknownReason ?? "unknown")")
            if let error = state.lastError { add("Last refresh: \(error)") }
            lines += extra
            return RowPresentation(title: state.label, trailing: "—", color: state.color, remaining: nil, tick: nil,
                                   shadePosition: 0, shadeOpacity: 0, stale: false, lines: lines)
        }

        let stale = state.freshness == .stale
        let noun = snapshot.window.map(DisplayFormatter.windowNoun) ?? "window"
        let remaining = state.remaining ?? 0
        let usedText = DisplayFormatter.percent(used)

        if state.isUnlimited {
            add("Unlimited plan · no allowance to pace")
        } else if let pace = state.pace {
            let elapsed = DisplayFormatter.percent(pace.elapsedAtReading)
            add("\(DisplayFormatter.percent(remaining)) left · \(elapsed) of \(noun) elapsed\(stale ? " at reading" : "")")
            add(statusLine(pace), tone(pace.status))
            if let projection = projectionLine(pace, stale: stale, now: now, formatter: formatter) {
                add(projection, tone(pace.status))
            }
        } else {
            add("\(DisplayFormatter.percent(remaining)) left · reset time unknown, so pace is unknown")
        }

        if let end = snapshot.window?.end {
            add("Resets \(formatter.dayDateTime(end)) · in \(DisplayFormatter.duration(end.timeIntervalSince(now)))")
        }

        var source = [snapshot.source]
        if let plan = snapshot.plan { source.append(plan) }
        if let age = state.age { source.append(DisplayFormatter.age(age) + (stale ? " (stale)" : "")) }
        if let note = snapshot.note, note != "unlimited" { source.append(note) }
        add(source.joined(separator: " · "))
        if let hold = state.hold { add(hold, .warning) }
        if let error = state.lastError { add("Last refresh: \(error)") }
        lines += extra

        return RowPresentation(title: state.label, trailing: state.isUnlimited ? "Unlimited" : "\(usedText) used", color: state.color,
                               remaining: remaining, tick: state.isUnlimited ? nil : state.expectedRemaining,
                               shadePosition: state.pace?.shadePosition ?? 0, shadeOpacity: state.pace?.shadeOpacity ?? 0,
                               stale: stale, lines: lines)
    }

    /// The status item's VoiceOver text: what's left and the pace for each subscription, with no percentages for
    /// unlimited plans or readings that can't be trusted.
    public static func accessibilitySummary(_ states: [SubscriptionState]) -> String {
        states.map { s in
            guard s.freshness != .unknown, let remaining = s.remaining else { return "\(s.label): unknown" }
            if s.isUnlimited { return "\(s.label): unlimited\(s.freshness == .stale ? ", stale" : "")" }
            let pace = s.pace?.status.rawValue.lowercased() ?? "pace unknown"
            return "\(s.label): \(DisplayFormatter.percent(remaining)) left, \(pace)\(s.freshness == .stale ? ", stale" : "")"
        }.joined(separator: "; ")
    }

    static func tone(_ status: PaceStatus) -> RowPresentation.Tone {
        switch status {
        case .under, .onPace: .secondary
        case .over: .warning
        case .farOver: .critical
        }
    }

    static func statusLine(_ pace: PaceResult) -> String {
        let delta = Int(pace.deltaPoints.rounded())
        var text = pace.status.rawValue
        if delta > 0 && pace.status != .under { text += " (+\(delta) \(delta == 1 ? "pt" : "pts") ahead)" }
        return text
    }

    /// Its own line, so the status line never wraps mid-phrase in the 320 pt row.
    static func projectionLine(_ pace: PaceResult, stale: Bool, now: Date, formatter: DisplayFormatter) -> String? {
        switch pace.projection {
        case .none:
            return nil
        case .tooEarly:
            return "Too early in the window to project a run-out"
        case .usedUp:
            return "Used up as of the reading"
        case .runsOut(let at, let beforeReset):
            if at <= now { return "Projected run-out ~\(formatter.dayTime(at)) has passed" }
            return "Runs out ~\(formatter.dayTime(at)), \(DisplayFormatter.duration(beforeReset)) before reset"
                + (stale ? " (at the reading's rate)" : "")
        }
    }
}

extension RingBarConfig {
    /// Demo rings for --demo: fixture readings that name the source each one stands in for. Reads nothing.
    public static var demo: RingBarConfig {
        let personal = RingConfig(id: "personal", label: "Personal", subscriptions: [
            SubscriptionConfig(id: "claude-demo", provider: .fixture, label: "Claude Max 20x", color: "#D97757", position: 0,
                               fixture: FixtureSettings(used: 0.09, elapsed: 0.08, ageMinutes: 2, source: "usage-guard cache")),
            SubscriptionConfig(id: "codex-demo", provider: .fixture, label: "Codex $100", color: "#10A37F", position: 1,
                               fixture: FixtureSettings(used: 0.62, elapsed: 0.48, ageMinutes: 6, plan: "prolite",
                                                        source: "Codex rollouts")),
        ])
        let extras = RingConfig(id: "extras", label: "Extras", subscriptions: [
            SubscriptionConfig(id: "copilot-demo", provider: .fixture, label: "Copilot Max", color: "#8957E5", position: 0,
                               fixture: FixtureSettings(used: 0.03, elapsed: 0.04, windowDays: 30, ageMinutes: 4,
                                                        plan: "individual_max", source: "usage-guard cache")),
            SubscriptionConfig(id: "antigravity-demo", provider: .fixture, label: "Antigravity", color: "#4285F4", position: 1,
                               fixture: FixtureSettings(unknownReason: "has Antigravity quotas but no reading time, so they cannot be trusted",
                                                        source: "usage-guard cache")),
            SubscriptionConfig(id: "grok-demo", provider: .grok, label: "Grok", color: "#B4B4B8", position: 2),
        ])
        return RingBarConfig(rings: [personal, extras])
    }
}
