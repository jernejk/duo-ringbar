import Foundation

public struct CoordinatorOutput: Sendable {
    public var states: [SubscriptionState]
    public var generation: Int
    public var polledAt: Date?
}

public actor RefreshCoordinator {
    public typealias Sink = @Sendable (CoordinatorOutput) -> Void
    public typealias ProviderMaker = @Sendable (SubscriptionConfig, RingBarConfig, RingBarEnvironment) -> any UsageProvider

    struct InFlight {
        let generation: Int
        let id: Int
        let task: Task<Void, Never>
    }

    private var config: RingBarConfig
    private let env: RingBarEnvironment
    private let sink: Sink
    private let makeProvider: ProviderMaker
    private var subscriptions: [SubscriptionConfig] = []
    private var providers: [String: any UsageProvider] = [:]
    private var accepted: [String: UsageSnapshot] = [:]
    private var holds: [String: String] = [:]
    private var errors: [String: String] = [:]
    private var stabilizers: [String: Stabilizer] = [:]
    private var generation = 1
    private var lastPollAt: Date?
    private var nextDisplayedReset: Date?
    private var inFlight: InFlight?
    private var pollCounter = 0
    private var loopTask: Task<Void, Never>?
    private var wakeTask: Task<Void, Never>?

    public init(config: RingBarConfig, env: RingBarEnvironment,
                makeProvider: @escaping ProviderMaker = { ProviderFactory.make($0, config: $1, env: $2) },
                sink: @escaping Sink) {
        self.config = config
        self.env = env
        self.sink = sink
        self.makeProvider = makeProvider
        (subscriptions, providers) = Self.build(config, env: env, makeProvider: makeProvider)
    }

    deinit {
        loopTask?.cancel()
        wakeTask?.cancel()
        inFlight?.task.cancel()
    }

    private static func build(_ config: RingBarConfig, env: RingBarEnvironment, makeProvider: ProviderMaker)
        -> ([SubscriptionConfig], [String: any UsageProvider]) {
        let subs = config.enabledRings.flatMap(\.orderedSubscriptions)
        return (subs, Dictionary(uniqueKeysWithValues: subs.map { ($0.id, makeProvider($0, config, env)) }))
    }

    public func start() {
        loopTask?.cancel()
        loopTask = Task(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                guard let wake = await self?.tick() else { return }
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
    }

    @discardableResult
    public func apply(config: RingBarConfig) -> Int {
        self.config = config
        generation += 1
        (subscriptions, providers) = Self.build(config, env: env, makeProvider: makeProvider)
        accepted = [:]
        holds = [:]
        errors = [:]
        stabilizers = [:]
        lastPollAt = nil
        nextDisplayedReset = nil
        wakeTask?.cancel()
        wakeTask = nil
        reschedule()
        return generation
    }

    public func refreshNow() async {
        await poll()
        publish()
        reschedule()
    }

    public func menuWillOpen() async {
        let now = env.clock()
        if let lastPollAt, now.timeIntervalSince(lastPollAt) < 60 {
            publish()
            return
        }
        if !deferAutomaticPollIfNeeded(at: now) { await refreshNow() }
    }

    /// Republish immediately, then read files once the disk has had a moment.
    /// A week that ended while the Mac was asleep goes grey before the refresh, instead of
    /// keeping the old ring for the settle delay.
    public func systemDidWake() {
        publish(afterWake: true)
    }

    private func scheduleWakeRefresh() {
        wakeTask?.cancel()
        wakeTask = Task(priority: .utility) { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            await self?.refreshAfterWake()
        }
    }

    // An overdue timer or menu opening can run before AppKit delivers didWake.
    // Give a still-visible, expired window the same settle delay in either order.
    private func deferAutomaticPollIfNeeded(at now: Date) -> Bool {
        if wakeTask != nil { return true }
        guard displayedWindowExpired(at: now) else { return false }
        systemDidWake()
        return true
    }

    private func refreshAfterWake() async {
        guard !Task.isCancelled else { return }
        wakeTask = nil
        await refreshNow()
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
        if lastPollAt.map({ now.timeIntervalSince($0) >= pollInterval - 1 }) ?? true {
            // The pending refresh restarts the loop when it finishes.
            if deferAutomaticPollIfNeeded(at: now) { return (pollInterval, 0) }
            await poll()
        }
        publish()
        return nextWake(now: env.clock())
    }

    func nextWake(now: Date) -> (delay: TimeInterval, tolerance: TimeInterval) {
        let interval = pollInterval
        let pollAt = (lastPollAt ?? now).addingTimeInterval(interval)
        let transition = subscriptions.compactMap {
            StateBuilder.nextTransition(after: now, snapshot: accepted[$0.id], config: config)
        }.min()
        if let transition, transition < pollAt {
            return (max(transition.timeIntervalSince(now) + 1, 1), 5)
        }
        return (max(pollAt.timeIntervalSince(now), 1), min(interval * 0.2, 60))
    }

    func poll() async {
        guard wakeTask == nil else { return }
        if let current = inFlight, current.generation == generation {
            await current.task.value
            return
        }
        pollCounter += 1
        let id = pollCounter, gen = generation
        let task = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.performPoll(generation: gen)
        }
        inFlight = InFlight(generation: gen, id: id, task: task)
        await task.value
        if inFlight?.id == id { inFlight = nil }
    }

    private func performPoll(generation gen: Int) async {
        guard gen == generation, !Task.isCancelled else { return }
        let providers = providers
        lastPollAt = env.clock()
        let results = await withTaskGroup(of: (String, UsageSnapshot).self,
                                          returning: [(String, UsageSnapshot)].self) { group in
            for (id, provider) in providers {
                group.addTask(priority: .utility) { (id, await provider.fetch()) }
            }
            var out: [(String, UsageSnapshot)] = []
            for await result in group { out.append(result) }
            return out
        }
        // A provider may finish even after cancellation. Never accept that batch.
        guard gen == generation, !Task.isCancelled else { return }
        if displayedWindowExpired(at: env.clock()) {
            systemDidWake()
            return
        }
        for (id, snapshot) in results { accept(snapshot, for: id) }
    }

    func accept(_ snapshot: UsageSnapshot, for id: String) {
        if let trusted = accepted[id], trusted.hasReading, snapshot.revokedSources.contains(trusted.source) {
            accepted[id] = nil
            holds[id] = nil
            stabilizers[id] = nil
            errors[id] = nil
        }
        let trusted = accepted[id]
        guard snapshot.hasReading else {
            if trusted?.hasReading == true {
                errors[id] = snapshot.error
            } else {
                accepted[id] = snapshot
            }
            return
        }
        errors[id] = nil
        var stabilizer = stabilizers[id] ?? Stabilizer()
        let decision = stabilizer.evaluate(snapshot, trusted: trusted?.hasReading == true ? trusted : nil)
        stabilizers[id] = stabilizer
        switch decision {
        case .accept:
            accepted[id] = snapshot
            holds[id] = nil
        case .keepTrusted:
            break
        case .hold(let note):
            holds[id] = note
        }
    }

    public func inject(_ snapshot: UsageSnapshot, for id: String, trusted: Bool, expecting subscription: SubscriptionConfig? = nil) {
        guard providers[id] != nil, snapshot.hasReading else { return }
        if let subscription, subscriptions.first(where: { $0.id == id }) != subscription { return }
        if trusted {
            accepted[id] = snapshot
            stabilizers[id] = nil
            holds[id] = nil
            errors[id] = nil
        } else {
            accept(snapshot, for: id)
        }
        publish()
    }

    public func states(now: Date) -> [SubscriptionState] {
        subscriptions.map {
            StateBuilder.build($0, snapshot: accepted[$0.id], hold: holds[$0.id], lastError: errors[$0.id],
                               config: config, now: now)
        }
    }

    private func displayedWindowExpired(at now: Date) -> Bool {
        guard let nextDisplayedReset else { return false }
        return nextDisplayedReset <= now
    }

    private func publish(afterWake: Bool = false) {
        let now = env.clock()
        let crossedDuringPoll = inFlight != nil && displayedWindowExpired(at: now)
        if crossedDuringPoll {
            // Detach as well as cancel: the post-delay refresh needs its own file
            // read even if an old provider is still draining when the timer fires.
            inFlight?.task.cancel()
            inFlight = nil
        }
        let displayed = states(now: now)
        nextDisplayedReset = displayed.compactMap { $0.used == nil ? nil : $0.snapshot?.window?.end }.min()
        sink(CoordinatorOutput(states: displayed, generation: generation, polledAt: lastPollAt))
        if afterWake || crossedDuringPoll { scheduleWakeRefresh() }
    }
}
