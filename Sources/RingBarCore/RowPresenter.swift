import Foundation

public struct RowPresentation: Sendable, Equatable {
    public enum Tone: Sendable, Equatable {
        /// `opportunity` is the burn side's green: plenty left and little time, so use more.
        case secondary, warning, critical, opportunity
    }

    public struct Line: Sendable, Equatable {
        /// A glyph before the text, so a pace reads at a glance and without colour.
        public enum Mark: Sendable, Equatable { case calm, over, burn }
        public var text: String
        public var tone: Tone
        public var isDeadline: Bool
        /// Drawn at the right edge of the same line.
        public var trailing: String?
        public var mark: Mark?

        public init(text: String, tone: Tone, isDeadline: Bool = false, trailing: String? = nil, mark: Mark? = nil) {
            self.text = text
            self.tone = tone
            self.isDeadline = isDeadline
            self.trailing = trailing
            self.mark = mark
        }
    }

    public var title: String
    public var trailing: String
    public var color: RGBA
    /// The lab's logo, drawn in place of the colour dot.
    public var mark: BrandMark?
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
        let spoken = lines.map { line in line.text + (line.trailing.map { ", resets in " + $0 } ?? "") }
        return ([title, trailing] + spoken + (inIcon ? [] : ["not in the menu bar icon"])).joined(separator: ", ")
    }
}

public enum RowPresenter {
    public static func present(_ state: SubscriptionState, now: Date, formatter: DisplayFormatter,
                               extra: [RowPresentation.Line] = [], inIcon: Bool = true) -> RowPresentation {
        var lines: [RowPresentation.Line] = []
        func add(_ text: String, _ tone: RowPresentation.Tone = .secondary) {
            lines.append(.init(text: text, tone: tone))
        }

        if state.isCopilotOrgPool {
            add("No personal cap shown · Check GitHub for actual usage")
            return RowPresentation(title: state.label, trailing: "Org pool", color: state.color, mark: BrandMark(state.provider), remaining: nil, tick: nil,
                                   shadePosition: 0, shadeOpacity: 0, stale: false, lines: lines + extra, inIcon: inIcon)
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
        if let plan = snapshot.plan { source.append(PlanName.display(plan)) }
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

    /// Two short lines per subscription: how it stands against an even pace and where that leads, with the time to the
    /// reset at the right. Anything else (another limit, a problem, a sign-in) appears only when it matters.
    public static func glance(_ state: SubscriptionState, config: RingBarConfig, now: Date, formatter: DisplayFormatter,
                              extra: [RowPresentation.Line] = [], inIcon: Bool = true) -> RowPresentation {
        if state.isCopilotOrgPool { return present(state, now: now, formatter: formatter, extra: extra, inIcon: inIcon) }
        var lines: [RowPresentation.Line] = []
        let credits = state.manualResets(at: now)
        if let credits, let expiry = credits.next, credits.urgent(at: now) {
            let left = expiry.timeIntervalSince(now)
            lines.append(.init(text: "Manual reset expires in " + DisplayFormatter.duration(left) + "\n"
                               + formatter.dayDateTime(expiry) + " · \(credits.count) available",
                               tone: left <= 3600 ? .critical : .warning, isDeadline: true))
        }
        let lead = config.lead(state, now: now)
        let main = PaceOutlook(lead)
        let shown = lead.state
        let calmCredits = credits.flatMap { c -> RowPresentation.Line? in
            guard !c.urgent(at: now) else { return nil }
            let name = c.count == 1 ? "1 manual reset" : "\(c.count) manual resets"
            return .init(text: name + (c.next.map { " · expires " + formatter.near($0, now: now) } ?? " available"), tone: .secondary)
        }

        guard shown.freshness != .unknown, shown.used != nil, let snapshot = shown.snapshot else {
            if let signIn = state.needsSignIn {
                lines.append(.init(text: "\(signIn.name) is signed out", tone: .warning))
            } else {
                let cause = state.diagnosis?.cause ?? state.unknownReason ?? "No reading yet"
                lines.append(.init(text: cause.prefix(1).uppercased() + cause.dropFirst(), tone: .warning))
            }
            if let calmCredits { lines.append(calmCredits) }
            return RowPresentation(title: state.label, trailing: "—", color: state.color, mark: BrandMark(state.provider),
                                   remaining: nil, tick: nil, shadePosition: 0, shadeOpacity: 0, stale: false,
                                   lines: lines + extra, inIcon: inIcon)
        }

        func line(_ o: PaceOutlook, name: String? = nil) -> RowPresentation.Line {
            let tone: RowPresentation.Tone = switch o.verdict {
            case .usedUp: .critical
            case .over: o.quota.state.pace?.status == .farOver ? .critical : .warning
            case .burn: .opportunity
            default: .secondary
            }
            let mark: RowPresentation.Line.Mark? = switch o.verdict {
            case .usedUp, .over: .over
            case .burn: .burn
            case .onPace, .under: .calm
            default: nil
            }
            let words = [name, name == nil ? nil : DisplayFormatter.percent(o.left) + " left", o.headline, o.forecast(formatter, brief: true)]
            return .init(text: words.compactMap { $0 }.joined(separator: " · "), tone: tone,
                         trailing: o.reset.map { DisplayFormatter.duration($0.timeIntervalSince(now)) }, mark: mark)
        }
        func part(_ quota: QuotaInsight) -> String { quota.state.label.replacingOccurrences(of: state.label + " · ", with: "") }
        lines.append(shown.isUnlimited ? .init(text: "No allowance to pace", tone: .secondary) : line(main))
        if lead.id != state.id, !lines.isEmpty { lines[lines.count - 1].text = part(lead) + " · " + lines[lines.count - 1].text }
        // Another limit of the same subscription, when it's starred or about to stop the work.
        for quota in QuotaInsight.expand([state], config: config, now: now)
        where quota.id != state.id && quota.id != lead.id && quota.state.used != nil {
            let starred = config.insights.starred?.contains(quota.id) == true
            guard quota.window?.end != snapshot.window?.end || quota.used != shown.used, starred || quota.risk else { continue }
            lines.append(line(PaceOutlook(quota), name: part(quota)))
        }
        if let calmCredits { lines.append(calmCredits) }
        if main.atLeast, let age = shown.age {
            let why = state.needsSignIn.map { " · \($0.name) is signed out" } ?? ""
            lines.append(.init(text: "Last read " + DisplayFormatter.age(age) + why, tone: .warning))
        }
        if let hold = state.hold { lines.append(.init(text: hold.prefix(1).uppercased() + hold.dropFirst(), tone: .warning)) }
        if !main.atLeast, let error = state.lastError { lines.append(.init(text: "Last refresh: \(error)", tone: .secondary)) }
        let trailing = shown.isUnlimited ? "Unlimited" : (main.atLeast ? "≤ " : "") + DisplayFormatter.percent(shown.remaining ?? 0) + " left"
        return RowPresentation(title: state.label, trailing: trailing, color: state.color, mark: BrandMark(state.provider),
                               remaining: shown.remaining,
                               tick: shown.isUnlimited ? nil : snapshot.window.map { 1 - $0.elapsedFraction(at: now) },
                               shadePosition: shown.pace?.shadePosition ?? 0, shadeOpacity: shown.pace?.shadeOpacity ?? 0,
                               stale: shown.freshness == .stale, lines: lines + extra, inIcon: inIcon,
                               burnPosition: shown.pace?.burnPosition ?? 0, burnOpacity: shown.pace?.burnOpacity ?? 0)
    }

    /// The status item's VoiceOver text: what's left and the pace for each subscription, with no percentages for
    /// unlimited plans or readings that can't be trusted.
    public static func accessibilitySummary(_ states: [SubscriptionState]) -> String {
        states.map { s in
            if s.isCopilotOrgPool { return "\(s.label): organization pool, no personal cap shown" }
            guard s.freshness != .unknown, let remaining = s.remaining else { return "\(s.label): unknown" }
            if s.isUnlimited { return "\(s.label): unlimited\(s.freshness == .stale ? ", stale" : "")" }
            let pace = s.pace?.projection == .tooEarly ? "fast start, too early to project" :
                (s.pace?.status.rawValue.lowercased() ?? "pace unknown")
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
        var text = pace.projection == .tooEarly ? "Fast start" : pace.status.rawValue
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

/// Plan ids as people say them.
public enum PlanName {
    public static func display(_ plan: String) -> String {
        let names = ["prolite": "Pro 100", "pro_100": "Pro 100", "pro_200": "Pro 200", "pro_500": "Pro 500",
                     "max_20x": "Ultra", "max_5x": "Max", "ultra": "Ultra", "individual_max": "Max", "individual_pro": "Pro",
                     "individual": "Pro", "individual_free": "Free", "super": "Super", "supergrok": "Super"]
        return names[plan.lowercased()] ?? plan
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
