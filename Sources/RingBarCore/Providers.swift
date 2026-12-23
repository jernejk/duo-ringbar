import Foundation

public struct RingBarEnvironment: Sendable {
    public var home: URL
    public var clock: @Sendable () -> Date
    /// Whether a Claude subscription with no reading may ask `claude auth status`. Off by default for tests and fixtures.
    var claudeProbe: ClaudeCLIProbe?
    /// Sources that are off for a day because asking them spent quota, and the wait between calls that all providers share.
    /// Pauses are saved to disk only where real CLIs are asked.
    let pauses: PauseLedger

    public init(home: URL,
                clock: @escaping @Sendable () -> Date = { Date() }, probesCLI: Bool = false) {
        self.home = home
        self.clock = clock
        claudeProbe = probesCLI ? ClaudeCLIProbe(home: home) : nil
        pauses = probesCLI ? PauseLedger(home: home) : PauseLedger()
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
        var readings: [(source: any UsageSource, reading: SourceReading)] = []
        var manualResets: ManualResetBalance?
        var issues: [SourceIssue] = []
        var health: [SourceHealth] = []
        var revoked: [String] = []
        var ownershipRefused = false
        // Sources that answer from files go first, so one that launches a CLI knows whether it is needed.
        for source in sources.filter({ !($0 is ClaudeUsageSource) }) + sources.filter({ $0 is ClaudeUsageSource }) {
            var issue: SourceIssue?
            var lastCall: SourceIssue?
            var readAt: Date?
            func problem(_ kind: SourceIssue.Kind, _ reason: String) -> SourceIssue {
                SourceIssue(sourceID: source.id, label: source.label, kind: kind, reason: reason)
            }
            let outcome = await source.read(now: now, freshest: readings.map(\.reading.observedAt).max())
            switch outcome {
            case .reading(var reading):
                if reading.window == nil, !reading.windowPending, let fallback = resetFallback {
                    reading.window = fallback.window(containing: reading.observedAt)
                    reading.inferredReset = true
                }
                if let reason = ReadingValidator.problem(reading, now: now) {
                    issue = problem(.rejected, reason)
                } else {
                    readings.append((source, reading))
                    if let balance = reading.manualResets, balance.checkedAt > manualResets?.checkedAt ?? .distantPast { manualResets = balance }
                    readAt = reading.observedAt
                    if let note = reading.note, note.hasPrefix("last call failed: ") {
                        lastCall = problem(reading.signedOut ? .signedOut : .unavailable,
                                           String(note.dropFirst("last call failed: ".count)))
                    }
                }
            case .unavailable(let reason): issue = problem(.unavailable, reason)
            case .signedOut(let reason): issue = problem(.signedOut, reason)
            case .revoked(let reason):
                issue = problem(.revoked, reason)
                revoked.append(source.label)
            }
            switch outcome {
            case .unavailable(let reason), .revoked(let reason):
                if source.launchesCommand, reason == SharedPlan.refusal || reason == GrokOwner.teamRefusal { ownershipRefused = true }
            default: break
            }
            if let issue { issues.append(issue) }
            health.append(SourceHealth(id: source.id, label: source.label, readAt: readAt, problem: issue ?? lastCall))
            // A fresher rollout can win the usage comparison, but it carries no reset credits.
            if let codex = source as? CodexAppServerSource {
                manualResets = await codex.manualResets
            }
        }
        if ownershipRefused {
            readings = []
            manualResets = nil
            revoked = sources.map(\.label)
        }
        var snapshot: UsageSnapshot
        // `max` keeps the last of equals; the first configured source wins a tie, so compare strictly.
        let best = readings.reduce(nil as (source: any UsageSource, reading: SourceReading)?) { best, next in
            next.reading.observedAt > best?.reading.observedAt ?? .distantPast ? next : best
        }
        if var best {
            best.reading.quotas = Self.quotas(best.reading, others: readings.map(\.reading), now: now)
            snapshot = UsageSnapshot(reading: best.reading, fetchedAt: now)
            for i in health.indices where health[i].id == best.source.id { health[i].inUse = true }
        } else {
            let reason = issues.isEmpty ? "no sources configured" : issues.map(\.line).joined(separator: "; ")
            snapshot = .unknown(source: sources.map(\.label).joined(separator: ", "), fetchedAt: now, reason: reason)
        }
        snapshot.manualResets = manualResets
        snapshot.revokedSources = revoked
        snapshot.sourceIssues = issues
        snapshot.sourceHealth = health
        return snapshot
    }

    public func retry(manual: Bool) async {
        for source in sources { await source.retry(manual: manual) }
    }

    func remember(_ snapshot: UsageSnapshot) async {
        for source in sources {
            if let codex = source as? CodexAppServerSource { await codex.remember(snapshot) }
        }
    }

    /// This account's manual resets were counted before the launch.
    func recallResets() async {
        for source in sources {
            if let agy = source as? AgySource { await agy.recallResets() }
            if let claude = source as? ClaudeUsageSource { await claude.recallResets() }
        }
    }

    public func glance() async -> UsageSnapshot? {
        let files = sources.filter { !$0.launchesCommand }
        guard !files.isEmpty, files.count < sources.count else { return nil }
        let first = await SourcedProvider(subscriptionID: subscriptionID, sources: files, resetFallback: resetFallback, clock: clock).fetch()
        return first.hasReading ? first : nil
    }

    /// The winning reading's limits, plus any other source's limit it doesn't mention while that limit's window is open.
    /// T3's log names the 5-hour window and Claude Code's `/usage` the per-model weeks, so either alone drops one.
    static func quotas(_ best: SourceReading, others: [SourceReading], now: Date) -> [QuotaReading] {
        var merged = best.quotas
        var keys = Set(merged.map(\.key))
        for other in others.sorted(by: { $0.observedAt > $1.observedAt }) {
            for var quota in other.quotas where quota.window.map({ $0.end > now }) == true && keys.insert(quota.key).inserted {
                quota.observedAt = quota.observedAt ?? other.observedAt
                quota.source = quota.source ?? other.source
                merged.append(quota)
            }
        }
        return merged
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

/// What a provider is made from. One whose inputs didn't change outlives a config reload together with its last reading and
/// its wait, so that changing a colour doesn't ask every CLI again.
struct ProviderInputs: Equatable {
    let subscription: SubscriptionConfig
    let maxAge: Double

    init(_ sub: SubscriptionConfig, config: RingBarConfig) {
        subscription = SubscriptionConfig(id: sub.id, provider: sub.provider, label: "", color: "", configDir: sub.configDir, codexHome: sub.codexHome,
                                          resetFallback: sub.resetFallback, sources: sub.effectiveSources, t3Instance: sub.t3Instance,
                                          fixture: sub.fixture, bankedResets: sub.bankedResets, antigravity: sub.antigravity, copilotOrgPool: sub.copilotOrgPool)
        maxAge = config.maxAgeMinutes
    }
}

/// Providers must depend only on `ProviderInputs` and the environment.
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
        if sub.isCopilotOrgPool { return stub("organization pool configured; no personal quota polled") }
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
                case "claude-cli":
                    ClaudeUsageSource(locate: { ClaudeCLIProbe.defaultBinary(home: env.home) }, home: env.home, pauses: env.pauses)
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
                    CodexAppServerSource(client: CodexAppServerClient(
                        locate: { CodexAppServerClient.defaultBinary(home: env.home, configured: sub.bankedResets?.codexBinary) },
                        codexHome: codexHome, personalHome: env.home, clock: env.clock), account: codexHome, pauses: env.pauses)
                default: nil
                }
            })
        case .copilot:
            return sourced(ids.compactMap { id -> (any UsageSource)? in
                switch id {
                case "usage-guard": UsageGuardSource(lane: .copilot, home: env.home)
                case "copilot-api":
                    CopilotAPISource(locate: { CopilotAPISource.defaultBinary(home: env.home) }, home: env.home, pauses: env.pauses)
                default: nil
                }
            })
        case .antigravity:
            return sourced(ids.compactMap { id -> (any UsageSource)? in
                switch id {
                case "usage-guard": UsageGuardSource(lane: .antigravity, home: env.home)
                case "agy":
                    AgySource(locate: { AgySource.defaultBinary(home: env.home, configured: sub.antigravity?.binary) }, home: env.home, pauses: env.pauses)
                default: nil
                }
            })
        case .grok:
            guard ids.contains("grok-billing") || ids.contains("grok-cache") else { return stub("no Grok source configured (add \"grok-billing\")") }
            var sources: [any UsageSource] = []
            if ids.contains("grok-billing") {
                sources.append(GrokBillingSource(locate: { GrokBillingSource.defaultBinary(home: env.home) }, home: env.home, pauses: env.pauses))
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
