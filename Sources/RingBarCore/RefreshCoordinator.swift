import Foundation

public struct CoordinatorOutput: Sendable {
    public var states: [SubscriptionState]
    public var generation: Int
    public var polledAt: Date?
    public var refreshing = false
}

public actor RefreshCoordinator {
    public typealias Sink = @Sendable (CoordinatorOutput) -> Void
    public typealias ProviderMaker = @Sendable (SubscriptionConfig, RingBarConfig, RingBarEnvironment) -> any UsageProvider

    struct InFlight {
        let generation: Int
        let id: Int
        let task: Task<Void, Never>
        var manual: Bool
    }

    private var config: RingBarConfig
    private let env: RingBarEnvironment
    private let sink: Sink
    private let makeProvider: ProviderMaker
    private var subscriptions: [SubscriptionConfig] = []
    private var providers: [String: any UsageProvider] = [:]
    private var inputs: [String: ProviderInputs] = [:]
    /// Providers that a changed setting made again. If their command was failing, the change may be the fix, so the next poll
    /// doesn't wait out its back-off.
    private var remade: Set<String> = []
    private var accepted: [String: UsageSnapshot] = [:] {
        didSet { revision &+= 1 }
    }
    /// Bumped whenever what is shown changes; `scheduledRevision` is the revision the running loop's wake was computed from.
    private var revision = 0
    private var scheduledRevision = -1
    /// First readings taken from files alone, shown until the whole answer is in. They never count as accepted.
    private var glances: [String: (poll: Int, snapshot: UsageSnapshot)] = [:] {
        didSet { revision &+= 1 }
    }
    private var holds: [String: String] = [:]
    private var errors: [String: String] = [:]
    private var stabilizers: [String: Stabilizer] = [:]
    private var generation = 1
    private var lastPollAt: Date?
    private var displayedReset: Date?
    private var inFlight: InFlight?
    private var pollCounter = 0
    private var loopTask: Task<Void, Never>?
    private var wakeTask: Task<Void, Never>?

    /// The subscriptions whose manual resets were counted before the launch, for which a reply without any means none. Nothing is
    /// read until this is known, whoever asks first.
    private var resetsCounted: Task<Set<String>, Never>?

    public init(config: RingBarConfig, env: RingBarEnvironment,
                makeProvider: @escaping ProviderMaker = { ProviderFactory.make($0, config: $1, env: $2) },
                resetsCounted: Task<Set<String>, Never>? = nil, sink: @escaping Sink) {
        self.config = config
        self.resetsCounted = resetsCounted
        self.env = env
        self.sink = sink
        self.makeProvider = makeProvider
        subscriptions = config.enabledRings.flatMap(\.orderedSubscriptions)
        for sub in subscriptions {
            providers[sub.id] = makeProvider(sub, config, env)
            inputs[sub.id] = ProviderInputs(sub, config: config)
        }
    }

    deinit {
        loopTask?.cancel()
        wakeTask?.cancel()
        inFlight?.task.cancel()
    }

    /// Makes the providers whose inputs changed and keeps the others. A stub is always tried again: what it lacked may be
    /// there now.
    private func rebuild() {
        let old = (providers: providers, inputs: inputs)
        subscriptions = config.enabledRings.flatMap(\.orderedSubscriptions)
        providers = [:]
        inputs = [:]
        for sub in subscriptions {
            let needs = ProviderInputs(sub, config: config)
            let kept = old.inputs[sub.id] == needs ? old.providers[sub.id].flatMap { $0 is StubProvider ? nil : $0 } : nil
            if kept == nil { remade.insert(sub.id) }
            providers[sub.id] = kept ?? makeProvider(sub, config, env)
            inputs[sub.id] = needs
        }
    }

    /// How many times the scheduler loop has been (re)started (for tests that restarts settle).
    private(set) var loopStarts = 0

    public func start() {
        loopStarts += 1
        loopTask?.cancel()
        loopTask = Task(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                guard let wake = await self?.tick() else { return }
                // Replaced mid-tick (say while its poll was in flight): if readings changed after the running loop last
                // computed its wake, restart that loop. Restarts need new readings, so they can't ping-pong.
                if Task.isCancelled {
                    await self?.rescheduleIfStale()
                    return
                }
                do {
                    try await Task.sleep(for: .seconds(wake.delay), tolerance: .seconds(wake.tolerance))
                } catch {
                    return
                }
            }
        }
    }

    public func stop() {
        loopTask?.cancel()
        loopTask = nil
        wakeTask?.cancel()
        wakeTask = nil
        inFlight?.task.cancel()
        inFlight = nil
        glances = [:]
    }

    @discardableResult
    public func apply(config: RingBarConfig) async -> Int {
        // A controller may know about a reset newer than the source's last poll.
        for (id, snapshot) in accepted {
            if let provider = providers[id] as? SourcedProvider { await provider.remember(snapshot) }
        }
        self.config = config
        generation += 1
        rebuild()
        accepted = [:]
        glances = [:]
        holds = [:]
        errors = [:]
        stabilizers = [:]
        lastPollAt = nil
        displayedReset = nil
        wakeTask?.cancel()
        wakeTask = nil
        inFlight?.task.cancel()
        inFlight = nil
        reschedule()
        return generation
    }

    public func refreshNow(manual: Bool = false) async {
        if manual { await retrySources(manual: true) }
        await poll(manual: manual)
        publish()
        reschedule()
    }

    public func menuWillOpen() async {
        if wakeTask != nil { publish(); return }
        if retireExpiredDisplay() { return }
        if let lastPollAt, env.clock().timeIntervalSince(lastPollAt) < 60 {
            publish()
            return
        }
        await refreshNow()
    }

    /// Republish immediately, then read files once the disk has had a moment.
    /// A week that ended while the Mac was asleep goes grey before the refresh, instead of
    /// keeping the old ring for the settle delay.
    public func systemDidWake() {
        // Invalidate a pre-sleep read even if a provider ignores cancellation.
        inFlight?.task.cancel()
        inFlight = nil
        glances = [:]
        publish()
        wakeTask?.cancel()
        wakeTask = Task(priority: .utility) { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            await self?.finishWake()
        }
    }

    private func finishWake() async {
        guard !Task.isCancelled else { return }
        wakeTask = nil
        await retrySources(manual: false)
        await refreshNow()
    }

    /// A source that failed while the Mac slept or was offline shouldn't sit out its back-off after waking.
    private func retrySources(manual: Bool) async {
        for provider in providers.values { await provider.retry(manual: manual) }
    }

    private func retireExpiredDisplay() -> Bool {
        guard let end = displayedReset, end <= env.clock() else { return false }
        systemDidWake()
        return true
    }

    private func reschedule() {
        if loopTask != nil { start() }
    }

    var pollInterval: TimeInterval {
        let info = ProcessInfo.processInfo
        let constrained = info.isLowPowerModeEnabled || info.thermalState == .serious || info.thermalState == .critical
        return config.refreshSeconds * (constrained ? 2 : 1)
    }

    func tick() async -> (delay: TimeInterval, tolerance: TimeInterval) {
        let now = env.clock()
        if retireExpiredDisplay() || wakeTask != nil { return (pollInterval, 0) }
        if lastPollAt.map({ now.timeIntervalSince($0) >= pollInterval - 1 }) ?? true {
            await poll()
        }
        publish()
        let wake = nextWake(now: env.clock())
        if !Task.isCancelled { scheduledRevision = revision }
        return wake
    }

    func rescheduleIfStale() {
        if scheduledRevision != revision { reschedule() }
    }

    func nextWake(now: Date) -> (delay: TimeInterval, tolerance: TimeInterval) {
        let interval = pollInterval
        let pollAt = (lastPollAt ?? now).addingTimeInterval(interval)
        let transition = subscriptions.compactMap { sub -> Date? in
            let snapshot = accepted[sub.id]
            let state = StateBuilder.nextTransition(after: now, snapshot: snapshot, config: config)
            let advisory = snapshot?.observedAt?.addingTimeInterval(max(900, 3 * config.refreshSeconds))
            let expiry = snapshot?.manualResets?.active(at: now)?.next
            let warning = expiry?.addingTimeInterval(-ManualResetBalance.warningInterval)
            return [state, advisory, expiry, warning].compactMap { $0 }.filter { $0 > now }.min()
        }.min()
        if let transition, transition < pollAt {
            return (max(transition.timeIntervalSince(now) + 1, 1), 5)
        }
        return (max(pollAt.timeIntervalSince(now), 1), min(interval * 0.2, 60))
    }

    /// How many poll requests have joined one already in flight (for tests of the dedupe).
    private(set) var joinedPolls = 0

    func poll(manual: Bool = false) async {
        if let resetsCounted {
            for id in await resetsCounted.value {
                if let provider = providers[id] as? SourcedProvider { await provider.recallResets() }
            }
            self.resetsCounted = nil
        }
        guard wakeTask == nil, !retireExpiredDisplay() else { return }
        if let current = inFlight, current.generation == generation {
            if manual { inFlight?.manual = true }
            joinedPolls += 1
            await current.task.value
            if manual, current.generation == generation {
                if inFlight?.id == current.id { inFlight = nil }
                await poll(manual: true)
            }
            return
        }
        pollCounter += 1
        let id = pollCounter, gen = generation
        glances = [:]
        let task = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.performPoll(generation: gen, poll: id)
        }
        inFlight = InFlight(generation: gen, id: id, task: task, manual: manual)
        await task.value
        if inFlight?.id == id { inFlight = nil }
    }

    private func performPoll(generation gen: Int, poll: Int) async {
        guard gen == generation, inFlight?.id == poll, !Task.isCancelled else { return }
        let providers = providers, remade = remade
        self.remade = []
        lastPollAt = env.clock()
        // One command can take half a minute. What the others say meanwhile shows without waiting for it.
        let before = revision
        let progress = Task(priority: .utility) { [weak self] in await self?.showProgress(since: before, generation: gen) }
        defer { progress.cancel() }
        let complete = await withTaskGroup(of: (String, UsageSnapshot).self, returning: Bool.self) { group in
            for (id, provider) in providers {
                let first = accepted[id]?.hasReading != true
                group.addTask(priority: .utility) { [weak self] in
                    if remade.contains(id) { await provider.retry(manual: false) }
                    if first, let glance = await provider.glance() { await self?.show(glance, for: id, generation: gen, poll: poll) }
                    return (id, await provider.fetch())
                }
            }
            for await (id, snapshot) in group {
                guard gen == generation, inFlight?.id == poll, !Task.isCancelled, !retireExpiredDisplay() else {
                    group.cancelAll()
                    return false
                }
                let glance = glances[id].flatMap { $0.poll == poll ? $0.snapshot : nil }
                if glance != nil { glances[id] = nil }
                accept(Self.answer(snapshot, after: glance), for: id)
            }
            return true
        }
        guard complete, gen == generation, !Task.isCancelled else { return }

        // Only the accepted state accounts for retained readings, resets and withdrawals.
        // All Claude subscriptions use the same personal account.
        guard let probe = env.claudeProbe else { return }
        let now = env.clock()
        let missing = subscriptions.filter { sub in
            guard sub.provider == .claude, let snapshot = accepted[sub.id], snapshot.source != "none",
                  case .success = PathGuard.validate(sub.configDir ?? "~/.claude", as: .claude, home: env.home)
            else { return false }
            return StateBuilder.reading(sub, snapshot: snapshot, hold: nil, lastError: nil, config: config, now: now).freshness == .unknown
        }
        guard !missing.isEmpty else { return }
        let facts = await probe.facts(now: now, force: inFlight?.manual == true)
        guard gen == generation, !Task.isCancelled else { return }
        for sub in missing { accepted[sub.id]?.claudeCLI = facts }
    }

    static let progressInterval: Duration = .milliseconds(400)

    /// Publishes what came in while a slow command still runs. A quick poll ends before the first look.
    private func showProgress(since before: Int, generation gen: Int) async {
        var shown = before
        while (try? await Task.sleep(for: Self.progressInterval)) != nil {
            guard gen == generation else { return }
            if revision != shown {
                shown = revision
                publish()
            }
        }
    }

    private func show(_ glance: UsageSnapshot, for id: String, generation gen: Int, poll: Int) {
        guard gen == generation, inFlight?.id == poll, !Task.isCancelled, accepted[id]?.hasReading != true else { return }
        glances[id] = (poll, glance)
    }

    /// The whole answer, unless a file that was read a moment earlier is gone by now and had something newer to say. What a
    /// source has withdrawn stays withdrawn.
    static func answer(_ whole: UsageSnapshot, after glance: UsageSnapshot?) -> UsageSnapshot {
        guard var result = glance, let seen = glance?.observedAt, seen > whole.observedAt ?? .distantPast,
              !whole.revokedSources.contains(result.source) else { return whole }
        result.quotas.removeAll { quota in quota.source.map(whole.revokedSources.contains) ?? false }
        let known = Set(result.quotas.map(\.key))
        result.quotas += whole.namedQuotas.filter { !known.contains($0.key) }
        result.manualResets = whole.manualResets
        result.revokedSources = whole.revokedSources
        result.sourceIssues = whole.sourceIssues
        result.sourceHealth = whole.sourceHealth
        result.claudeCLI = whole.claudeCLI
        return result
    }

    func accept(_ snapshot: UsageSnapshot, for id: String) {
        // Stabilizing usage must neither discard a changed balance nor restore a spent
        // credit from the throttled CLI cache after a newer controller check.
        let old = accepted[id]?.manualResets
        let update = snapshot.manualResets
        let balance = snapshot.revokedSources.contains(where: ManualResetBalance.sources.contains) ? nil
            : (old?.checkedAt ?? .distantPast) > (update?.checkedAt ?? .distantPast) ? old : update
        defer {
            if accepted[id]?.manualResets != balance { accepted[id]?.manualResets = balance }
        }
        if let trusted = accepted[id], trusted.hasReading, snapshot.revokedSources.contains(trusted.source) {
            accepted[id] = nil
            holds[id] = nil
            stabilizers[id] = nil
            errors[id] = nil
        }
        // A kept reading must not keep a limit that came from a source which has been withdrawn since.
        if !snapshot.revokedSources.isEmpty, let kept = accepted[id]?.quotas {
            let left = kept.filter { quota in quota.source.map { !snapshot.revokedSources.contains($0) } ?? true }
            if left.count != kept.count { accepted[id]?.quotas = left }
        }
        let trusted = accepted[id]
        guard snapshot.hasReading else {
            if trusted?.hasReading == true {
                errors[id] = snapshot.error
                // The kept reading may have aged out; the new attempt's diagnostics explain why nothing replaced it.
                accepted[id]?.sourceIssues = snapshot.sourceIssues
                accepted[id]?.sourceHealth = snapshot.sourceHealth
                accepted[id]?.claudeCLI = snapshot.claudeCLI
            } else {
                accepted[id] = snapshot
            }
            return
        }
        errors[id] = snapshot.error ?? (snapshot.note?.hasPrefix("last call failed:") == true ? snapshot.note : nil)
        var stabilizer = stabilizers[id] ?? Stabilizer()
        let decision = stabilizer.evaluate(snapshot, trusted: trusted?.hasReading == true ? trusted : nil)
        stabilizers[id] = stabilizer
        switch decision {
        case .accept:
            accepted[id] = snapshot
            holds[id] = nil
        case .keepTrusted:
            accepted[id]?.sourceIssues = snapshot.sourceIssues
            accepted[id]?.sourceHealth = snapshot.sourceHealth
            // The headline can stay put while another source brings a limit it doesn't mention.
            if let trusted = accepted[id], trusted.window == snapshot.window, snapshot.observedAt == trusted.observedAt {
                accepted[id]?.quotas = snapshot.namedQuotas
            }
            accepted[id]?.claudeCLI = snapshot.claudeCLI
        case .hold(let note):
            holds[id] = note
            accepted[id]?.sourceHealth = snapshot.sourceHealth
        }
    }

    public func injectAccount(_ live: CodexAccountSnapshot, afterReset: Bool, expecting sub: SubscriptionConfig) {
        guard sub.provider == .codex, subscriptions.contains(sub) else { return }
        let now = env.clock()
        // A reply without a count leaves the last one standing.
        let balance = ManualResetBalance(live, checkedAt: now) ?? accepted[sub.id]?.manualResets
        if let reading = live.weekly {
            var snapshot = UsageSnapshot(reading: reading, fetchedAt: now)
            snapshot.manualResets = balance
            inject(snapshot, for: sub.id, trusted: afterReset, expecting: sub)
        } else {
            var snapshot = accepted[sub.id] ?? .unknown(source: "Codex app-server", fetchedAt: now,
                                                        reason: "No weekly reading")
            snapshot.manualResets = balance
            accepted[sub.id] = snapshot
            publish()
            reschedule()
        }
    }

    public func inject(_ snapshot: UsageSnapshot, for id: String, trusted: Bool, expecting subscription: SubscriptionConfig? = nil) {
        guard providers[id] != nil, snapshot.hasReading else { return }
        if let subscription, subscriptions.first(where: { $0.id == id }) != subscription { return }
        glances[id] = nil
        if trusted {
            accepted[id] = snapshot
            stabilizers[id] = nil
            holds[id] = nil
            errors[id] = nil
        } else {
            accept(snapshot, for: id)
        }
        publish()
        // The injected reading may go stale or expire before the loop's current sleep ends.
        reschedule()
    }

    public func states(now: Date) -> [SubscriptionState] {
        subscriptions.map { sub in
            guard accepted[sub.id]?.hasReading != true, let first = glances[sub.id], first.poll == inFlight?.id else {
                return StateBuilder.build(sub, snapshot: accepted[sub.id], hold: holds[sub.id], lastError: errors[sub.id],
                                          config: config, now: now)
            }
            var state = StateBuilder.build(sub, snapshot: first.snapshot, config: config, now: now)
            state.provisional = true
            return state
        }
    }

    private func publish() {
        let now = env.clock()
        let current = states(now: now)
        displayedReset = current.flatMap { state -> [Date] in
            guard let snapshot = state.snapshot, state.used != nil else { return [] }
            return ([snapshot.window?.end] + snapshot.quotas.map { $0.window?.end }).compactMap { $0 }.filter { $0 > now }
        }.min()
        sink(CoordinatorOutput(states: current, generation: generation, polledAt: lastPollAt, refreshing: inFlight != nil))
    }
}
