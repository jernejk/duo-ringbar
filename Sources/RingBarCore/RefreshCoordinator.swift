import Foundation

public struct CoordinatorOutput: Sendable {
    public var states: [SubscriptionState]
    public var generation: Int
    public var polledAt: Date?
}

public actor RefreshCoordinator {
    public typealias Sink = @Sendable (CoordinatorOutput) -> Void

    private var config: RingBarConfig
    private let env: RingBarEnvironment
    private let sink: Sink
    private var subscriptions: [SubscriptionConfig] = []
    private var providers: [String: any UsageProvider] = [:]
    private var accepted: [String: UsageSnapshot] = [:]
    private var holds: [String: String] = [:]
    private var errors: [String: String] = [:]
    private var stabilizers: [String: Stabilizer] = [:]
    private var generation = 0
    private var lastPollAt: Date?
    private var pollTask: Task<Void, Never>?
    private var loopTask: Task<Void, Never>?
    private var wakeTask: Task<Void, Never>?

    public init(config: RingBarConfig, env: RingBarEnvironment, sink: @escaping Sink) {
        self.config = config
        self.env = env
        self.sink = sink
        (subscriptions, providers) = Self.build(config, env: env)
        generation = 1
    }

    private static func build(_ config: RingBarConfig, env: RingBarEnvironment)
        -> ([SubscriptionConfig], [String: any UsageProvider]) {
        let subs = config.enabledRings.flatMap(\.orderedSubscriptions)
        return (subs, Dictionary(uniqueKeysWithValues: subs.map { ($0.id, ProviderFactory.make($0, config: config, env: env)) }))
    }

    private func install(_ config: RingBarConfig) {
        self.config = config
        generation += 1
        (subscriptions, providers) = Self.build(config, env: env)
        accepted = [:]
        holds = [:]
        errors = [:]
        stabilizers = [:]
        lastPollAt = nil
    }

    public func start() {
        loopTask?.cancel()
        loopTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.runLoop()
        }
    }

    public func stop() {
        loopTask?.cancel()
        loopTask = nil
        wakeTask?.cancel()
        wakeTask = nil
    }

    public func apply(config: RingBarConfig) {
        install(config)
        if loopTask != nil { start() }
    }

    public func refreshNow() async {
        await poll()
        publish()
    }

    public func menuWillOpen() async {
        if let lastPollAt, env.clock().timeIntervalSince(lastPollAt) < 60 {
            publish()
            return
        }
        await refreshNow()
    }

    public func systemDidWake() {
        wakeTask?.cancel()
        wakeTask = Task(priority: .utility) { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard let self else { return }
            await self.refreshNow()
        }
    }

    var pollInterval: TimeInterval {
        let info = ProcessInfo.processInfo
        let constrained = info.isLowPowerModeEnabled || info.thermalState == .serious || info.thermalState == .critical
        return config.refreshSeconds * (constrained ? 2 : 1)
    }

    private func runLoop() async {
        while !Task.isCancelled {
            let now = env.clock()
            if lastPollAt.map({ now.timeIntervalSince($0) >= pollInterval - 1 }) ?? true {
                await poll()
            }
            if Task.isCancelled { return }
            publish()
            let (delay, tolerance) = nextWake(now: env.clock())
            do {
                try await Task.sleep(for: .seconds(delay), tolerance: .seconds(tolerance))
            } catch {
                return
            }
        }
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
        if let pollTask {
            await pollTask.value
            return
        }
        let task = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.performPoll()
        }
        pollTask = task
        await task.value
        pollTask = nil
    }

    private func performPoll() async {
        let gen = generation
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
        guard gen == generation else { return }
        for (id, snapshot) in results { accept(snapshot, for: id) }
    }

    func accept(_ snapshot: UsageSnapshot, for id: String) {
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

    public func states(now: Date) -> [SubscriptionState] {
        subscriptions.map {
            StateBuilder.build($0, snapshot: accepted[$0.id], hold: holds[$0.id], lastError: errors[$0.id],
                               config: config, now: now)
        }
    }

    private func publish() {
        sink(CoordinatorOutput(states: states(now: env.clock()), generation: generation, polledAt: lastPollAt))
    }
}
