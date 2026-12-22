import Foundation

public struct RowPresentation: Sendable, Equatable {
    public enum Tone: Sendable, Equatable {
        /// `opportunity` is the burn side's green: plenty left and little time, so use more.
        case secondary, warning, critical, opportunity
    }

    public struct Line: Sendable, Equatable {
        public var text: String
        public var tone: Tone
        public var isDeadline: Bool

        public init(text: String, tone: Tone, isDeadline: Bool = false) {
            self.text = text
            self.tone = tone
            self.isDeadline = isDeadline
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
    /// False when the ring has more subscriptions than the icon draws and this one isn't among them.
    public var inIcon = true
    /// The burn side's strength (0–1) and fade, for drawing it like the over side's shade.
    public var burnPosition = 0.0
    public var burnOpacity = 0.0

    public var accessibilityLabel: String {
        ([title, trailing] + lines.map(\.text) + (inIcon ? [] : ["not in the menu bar icon"])).joined(separator: ", ")
    }
}

public enum RowPresenter {
    public static func present(_ state: SubscriptionState, now: Date, formatter: DisplayFormatter,
                               extra: [RowPresentation.Line] = [], inIcon: Bool = true) -> RowPresentation {
        var lines: [RowPresentation.Line] = []
        func add(_ text: String, _ tone: RowPresentation.Tone = .secondary) {
            lines.append(.init(text: text, tone: tone))
        }

        let credits = state.manualResets(at: now)
        if let credits {
            let count = credits.count
            let name = count == 1 ? "1 manual reset" : "\(count) manual resets"
            let elapsed = now.timeIntervalSince(credits.checkedAt)
            let age = elapsed > 1800 ? " · checked \(DisplayFormatter.age(elapsed))" : ""
            if let expiry = credits.next, credits.urgent(at: now) {
                let left = expiry.timeIntervalSince(now)
                let title = "Manual reset expires in " + DisplayFormatter.duration(left)
                let detail = "\(formatter.dayDateTime(expiry)) · \(count) available" + age
                lines.append(.init(text: title + "\n" + detail, tone: left <= 3600 ? .critical : .warning,
                                   isDeadline: true))
            } else if let expiry = credits.next {
                add("\(name) · \(count == 1 ? "expires" : "next expires") \(formatter.dayDateTime(expiry))" + age)
            } else {
                add(name + " available" + age)
            }
        }

        guard state.freshness != .unknown, let used = state.used, let snapshot = state.snapshot else {
            if let diagnosis = state.diagnosis, state.provider == .claude {
                add("No reading — " + diagnosis.cause, .warning)
                for (i, step) in diagnosis.steps.prefix(2).enumerated() { add("Fix \(i + 1): " + step) }
            } else {
                add("No reliable reading — \(state.unknownReason ?? "unknown")")
            }
            if let error = state.lastError { add("Last refresh: \(error)") }
            lines += extra
            return RowPresentation(title: state.label, trailing: "—", color: state.color, remaining: nil, tick: nil,
                                   shadePosition: 0, shadeOpacity: 0, stale: false, lines: lines, inIcon: inIcon)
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
        } else if snapshot.windowPending {
            add("\(DisplayFormatter.percent(remaining)) left")
        } else {
            add("\(DisplayFormatter.percent(remaining)) left · reset time unknown, so pace is unknown")
        }

        if let end = snapshot.window?.end {
            let kind = credits != nil && snapshot.window?.kind == .week ? "Weekly reset" : "Resets"
            add("\(kind) \(formatter.dayDateTime(end)) · in \(DisplayFormatter.duration(end.timeIntervalSince(now)))")
        }
        if snapshot.windowPending, let note = snapshot.note { add(note) }
        if state.provider != .antigravity {
            for quota in snapshot.quotas {
                guard let w = quota.window, w.end > now else { continue }
                add("\(quota.title) · \(DisplayFormatter.percent(max(0, 1 - quota.used))) left · \(DisplayFormatter.duration(w.end.timeIntervalSince(now))) to reset",
                    quota.used >= 1 ? .warning : .secondary)
            }
        }
        for detail in snapshot.details { add(detail.text, detail.warning ? .warning : .secondary) }

        var source = [snapshot.source]
        if let plan = snapshot.plan {
            let names = ["prolite": "Pro 100", "pro_100": "Pro 100", "pro_200": "Pro 200", "pro_500": "Pro 500",
                         "max_20x": "Ultra", "max_5x": "Max", "ultra": "Ultra"]
            source.append(names[plan.lowercased()] ?? plan)
        }
        if let age = state.age { source.append(DisplayFormatter.age(age) + (stale ? " (stale)" : "")) }
        if let note = snapshot.note, note != "unlimited", !snapshot.windowPending { source.append(note) }
        add(source.joined(separator: " · "))
        if let hold = state.hold { add(hold, .warning) }
        if let error = state.lastError { add("Last refresh: \(error)") }
        lines += extra

        return RowPresentation(title: state.label, trailing: state.isUnlimited ? "Unlimited" : "\(usedText) used", color: state.color,
                               remaining: remaining, tick: state.isUnlimited ? nil : state.expectedRemaining,
                               shadePosition: state.pace?.shadePosition ?? 0, shadeOpacity: state.pace?.shadeOpacity ?? 0,
                               stale: stale, lines: lines, inIcon: inIcon, burnPosition: state.pace?.burnPosition ?? 0,
                               burnOpacity: state.pace?.burnOpacity ?? 0)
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
        case .burn: .opportunity
        }
    }

    static func statusLine(_ pace: PaceResult) -> String {
        let delta = Int(pace.deltaPoints.rounded())
        var text = pace.status.rawValue
        if pace.status == .burn {
            return text + " · \(multiple(pace.catchUp)) pace to use it all"
        }
        if delta > 0 && pace.status != .under { text += " (+\(delta) \(delta == 1 ? "pt" : "pts") ahead)" }
        return text
    }

    /// "1.6×", "5×", "12×": one decimal below 3, whole numbers from there.
    static func multiple(_ value: Double) -> String {
        guard value.isFinite else { return "many×" }
        if value < 3 { return String(format: "%.1f×", (value * 10).rounded(.down) / 10) }
        return "\(Int(value.rounded(.down)))×"
    }

    /// Its own line, so the status line never wraps mid-phrase in the 320 pt row.
    static func projectionLine(_ pace: PaceResult, stale: Bool, now: Date, formatter: DisplayFormatter) -> String? {
        if pace.status == .burn, let unused = pace.unusedAtReset {
            let percent = DisplayFormatter.percent(unused)
            return stale ? "At the reading’s rate ~\(percent) goes unused" : "At this rate ~\(percent) goes unused"
        }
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
            SubscriptionConfig(id: "claude-demo", provider: .fixture, label: "Claude Ultra", color: "#D97757", position: 0,
                               fixture: FixtureSettings(used: 0.09, elapsed: 0.08, ageMinutes: 2, source: "usage-guard cache")),
            SubscriptionConfig(id: "codex-demo", provider: .fixture, label: "Codex · ChatGPT Pro 100", color: "#10A37F", position: 1,
                               fixture: FixtureSettings(used: 0.62, elapsed: 0.48, ageMinutes: 6, plan: "Pro 100",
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
