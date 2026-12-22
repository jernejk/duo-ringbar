import Foundation

public struct RingBarEnvironment: Sendable {
    public var home: URL
    public var clock: @Sendable () -> Date
    /// Whether a Claude subscription with no reading may ask `claude auth status`. Off by default for tests and fixtures.
    var claudeProbe: ClaudeCLIProbe?

    public init(home: URL,
                clock: @escaping @Sendable () -> Date = { Date() }, probesCLI: Bool = false) {
        self.home = home
        self.clock = clock
        claudeProbe = probesCLI ? ClaudeCLIProbe(home: home) : nil
    }
}

public struct FixtureSource: UsageSource {
    public let id = "fixture"
    public let label: String
    let settings: FixtureSettings

    public init(settings: FixtureSettings) {
        self.settings = settings
        label = settings.source ?? "fixture"
    }

    public func read(now: Date) async -> SourceOutcome {
        if let reason = settings.unknownReason { return .unavailable(reason) }
        let duration = (settings.windowDays ?? 7) * 86_400
        let observedAt = now.addingTimeInterval(-(settings.ageMinutes ?? 1) * 60)
        let start = observedAt.addingTimeInterval(-(settings.elapsed ?? 0.5) * duration)
        return .reading(SourceReading(
            usedFraction: settings.used ?? 0, window: UsageWindow(start: start, end: start.addingTimeInterval(duration)),
            observedAt: observedAt, source: label, plan: settings.plan, unlimited: settings.unlimited ?? false,
            note: settings.unlimited == true ? "unlimited" : nil))
    }
}

public enum ReadingValidator {
    static let earliest = Date(timeIntervalSince1970: 1_577_836_800)

    public static func problem(_ r: SourceReading, now: Date) -> String? {
        if !r.observedAt.timeIntervalSince1970.isFinite || r.observedAt < earliest { return "reading time is implausible" }
        if r.observedAt > now.addingTimeInterval(120) { return "reading time is in the future" }
        if !r.usedFraction.isFinite || r.usedFraction < 0 || r.usedFraction > 2 { return "usage value out of range" }
        if let w = r.window {
            if !(3_600...45 * 86_400).contains(w.duration) { return "implausible window length" }
            if w.end <= r.observedAt.addingTimeInterval(-60) { return "reading belongs to a window that had already reset" }
            if r.observedAt < w.start.addingTimeInterval(-300) { return "reading lies before its own window" }
        }
        return nil
    }
}

public struct SourcedProvider: UsageProvider {
    public let subscriptionID: String
    let sources: [any UsageSource]
    let resetFallback: RecurringReset?
    let clock: @Sendable () -> Date

    public init(subscriptionID: String, sources: [any UsageSource], resetFallback: RecurringReset?,
                clock: @escaping @Sendable () -> Date) {
        self.subscriptionID = subscriptionID
        self.sources = sources
        self.resetFallback = resetFallback
        self.clock = clock
    }

    public func fetch() async -> UsageSnapshot {
        let now = clock()
        var best: SourceReading?
        var manualResets: ManualResetBalance?
        var reasons: [String] = []
        var issues: [SourceIssue] = []
        var revoked: [String] = []
        for source in sources {
            switch await source.read(now: now) {
            case .reading(var reading):
                if reading.window == nil, !reading.windowPending, let fallback = resetFallback {
                    reading.window = fallback.window(containing: reading.observedAt)
                    reading.inferredReset = true
                }
                if let problem = ReadingValidator.problem(reading, now: now) {
                    reasons.append("\(source.label): \(problem)")
                    issues.append(SourceIssue(sourceID: source.id, label: source.label, kind: .rejected, reason: problem))
                } else if reading.observedAt > best?.observedAt ?? .distantPast {
                    best = reading
                }
            case .unavailable(let reason):
                reasons.append("\(source.label): \(reason)")
                issues.append(SourceIssue(sourceID: source.id, label: source.label, kind: .unavailable, reason: reason))
            case .revoked(let reason):
                reasons.append("\(source.label): \(reason)")
                issues.append(SourceIssue(sourceID: source.id, label: source.label, kind: .revoked, reason: reason))
                revoked.append(source.label)
            }
            // A fresher rollout can win the usage comparison, but it carries no reset credits.
            if let codex = source as? CodexAppServerSource {
                manualResets = await codex.manualResets
            }
        }
        var snapshot: UsageSnapshot
        if let best {
            snapshot = UsageSnapshot(reading: best, fetchedAt: now)
        } else {
            let reason = reasons.isEmpty ? "no sources configured" : reasons.joined(separator: "; ")
            snapshot = .unknown(source: sources.map(\.label).joined(separator: ", "), fetchedAt: now, reason: reason)
        }
        snapshot.manualResets = manualResets
        snapshot.revokedSources = revoked
        snapshot.sourceIssues = issues
        return snapshot
    }
}

public struct StubProvider: UsageProvider {
    public let subscriptionID: String
    let reason: String
    let clock: @Sendable () -> Date

    public init(subscriptionID: String, reason: String, clock: @escaping @Sendable () -> Date) {
        self.subscriptionID = subscriptionID
        self.reason = reason
        self.clock = clock
    }

    public func fetch() async -> UsageSnapshot {
        .unknown(source: "none", fetchedAt: clock(), reason: reason)
    }
}

public enum ProviderFactory {
    public static func make(_ sub: SubscriptionConfig, config: RingBarConfig, env: RingBarEnvironment) -> any UsageProvider {
        let maxAge = config.maxAgeMinutes * 60
        let fallback = sub.resetFallback.flatMap(RecurringReset.parse)
        func sourced(_ sources: [any UsageSource]) -> any UsageProvider {
            SourcedProvider(subscriptionID: sub.id, sources: sources, resetFallback: fallback, clock: env.clock)
        }
        func stub(_ reason: String) -> any UsageProvider {
            StubProvider(subscriptionID: sub.id, reason: reason, clock: env.clock)
        }
        let ids = sub.effectiveSources

        switch sub.provider {
        case .claude:
            guard case .success = PathGuard.validate(sub.configDir ?? "~/.claude", as: .claude, home: env.home) else {
                return stub("configDir is not the personal ~/.claude")
            }
            return sourced(ids.compactMap { id -> (any UsageSource)? in
                switch id {
                case "usage-guard": UsageGuardSource(lane: .claude, home: env.home)
                case "statusline": StatuslineSource(home: env.home)
                case "t3-logs": T3LogSource(instance: sub.t3Instance ?? "claudeAgent", home: env.home, maxAge: maxAge)
                default: nil
                }
            })
        case .codex:
            guard case .success(let codexHome) = PathGuard.validate(sub.codexHome ?? "~/.codex", as: .codex, home: env.home) else {
                return stub("codexHome is not the personal ~/.codex")
            }
            return sourced(ids.compactMap { id -> (any UsageSource)? in
                switch id {
                case "rollouts": RolloutSource(codexHome: codexHome, maxAge: maxAge)
                case "usage-guard": UsageGuardSource(lane: .codex, home: env.home)
                case "app-server":
                    CodexAppServerClient.defaultBinary(home: env.home, configured: sub.bankedResets?.codexBinary).map {
                        CodexAppServerSource(client: CodexAppServerClient(binary: $0, codexHome: codexHome, personalHome: env.home, clock: env.clock))
                    } ?? MissingCLISource(id: id, label: "Codex app-server", reason: "no codex binary found")
                default: nil
                }
            })
        case .copilot:
            return sourced(ids.compactMap { id -> (any UsageSource)? in
                switch id {
                case "usage-guard": UsageGuardSource(lane: .copilot, home: env.home)
                case "copilot-api":
                    CopilotAPISource.defaultBinary(home: env.home).map { CopilotAPISource(gh: $0, home: env.home) }
                        ?? MissingCLISource(id: id, label: "GitHub Copilot API", reason: "no gh binary found")
                default: nil
                }
            })
        case .antigravity:
            return sourced(ids.compactMap { id -> (any UsageSource)? in
                switch id {
                case "usage-guard": UsageGuardSource(lane: .antigravity, home: env.home)
                case "agy":
                    AgySource.defaultBinary(home: env.home, configured: sub.antigravity?.binary).map {
                        AgySource(binary: $0, home: env.home)
                    } ?? MissingCLISource(id: id, label: "Antigravity /usage", reason: "no usable agy binary found")
                default: nil
                }
            })
        case .grok:
            guard ids.contains("grok-billing") || ids.contains("grok-cache") else { return stub("no Grok source configured (add \"grok-billing\")") }
            var sources: [any UsageSource] = []
            if ids.contains("grok-billing") {
                sources.append(GrokBillingSource.defaultBinary(home: env.home).map { GrokBillingSource(grok: $0, home: env.home) }
                               ?? MissingCLISource(id: "grok-billing", label: "Grok billing", reason: "no grok binary found"))
            }
            if ids.contains("grok-cache") { sources.append(GrokCache(home: env.home)) }
            return sourced(sources)
        case .muse:
            return stub("Muse has no read-only usage source")
        case .fixture:
            return sourced([FixtureSource(settings: sub.fixture ?? FixtureSettings())])
        }
    }
}
