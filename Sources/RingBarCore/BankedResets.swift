import Foundation

public struct BankedResetAttempt: Codable, Sendable, Equatable {
    public var key: String
    public var creditID: String?
    public var windowEnd: Date?
    public var at: Date
    public var manual: Bool
    public var tries: Int
    public var outcome: String?
    public var finished: Bool
}

public struct BankedResetState: Codable, Sendable, Equatable {
    public struct Pending: Codable, Sendable, Equatable {
        public var firstAt: Date
        public var windowEnd: Date?
    }

    public var lastCheckAt: Date?
    public var availableResets: Int?
    public var soonestExpiry: Date?
    public var pending: Pending?
    public var attempts: [BankedResetAttempt] = []
    public var notifiedWindowEnd: Date?
    public var lastError: String?

    public init() {}
}

public enum BankedResetStoreError: Error, Sendable, CustomStringConvertible {
    case unsafePath
    case untrusted

    public var description: String {
        switch self {
        case .unsafePath: "the RingBar state file is a symlink, not a regular file, or in a symlinked folder"
        case .untrusted: "ringbar-state.json is unreadable; fix or delete it to re-enable banked resets"
        }
    }
}

public actor BankedResetStore {
    let url: URL?
    private var states: [String: BankedResetState]
    public nonisolated let trusted: Bool

    public init(url: URL?) {
        self.url = url
        guard let url, let stat = FileStat.lstat(url.path) else {
            states = [:]
            trusted = true
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        if stat.isRegular, let data = FileRead.whole(url.path, maxBytes: 1 << 20),
           let decoded = try? decoder.decode([String: BankedResetState].self, from: data) {
            states = decoded
            trusted = true
        } else {
            states = [:]
            trusted = false
        }
    }

    public static func defaultURL(nextTo config: URL) -> URL {
        config.deletingLastPathComponent().appendingPathComponent("ringbar-state.json")
    }

    private var running: Set<String> = []

    public func begin(_ id: String) -> Bool { running.insert(id).inserted }

    public func end(_ id: String) { running.remove(id) }

    public func state(for id: String) -> BankedResetState { states[id] ?? BankedResetState() }

    public func save(_ state: BankedResetState, for id: String) throws {
        states[id] = state
        guard trusted else { throw BankedResetStoreError.untrusted }
        guard let url else { return }
        if let stat = FileStat.lstat(url.path), !stat.isRegular { throw BankedResetStoreError.unsafePath }
        guard ConfigStore.ancestorsAreReal(url.deletingLastPathComponent()) else { throw BankedResetStoreError.unsafePath }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(states).write(to: url, options: .atomic)
    }
}

public enum BankedResetPolicy {
    public static let confirmationGap: TimeInterval = 90
    public static let hintRecheck: TimeInterval = 600
    public static let retryWindow: TimeInterval = 3_600
    public static let maxTries = 3

    public enum Decision: Sendable, Equatable {
        case wait(String)
        case notify
        case consume(creditID: String?)
    }

    public static func hint(_ cached: UsageSnapshot?, settings: BankedResetSettings, now: Date) -> Bool {
        guard let cached, let used = cached.usedFraction, cached.observedAt != nil else { return false }
        if let end = cached.window?.end, end <= now { return false }
        return 1 - used <= settings.whenRemainingBelow + 1e-9
    }

    public static func wantsLiveRead(hint: Bool, state: BankedResetState, settings: BankedResetSettings, now: Date,
                                     windowEnd: Date? = nil) -> Bool {
        guard settings.mode != .off else { return false }
        guard let last = state.lastCheckAt else { return true }
        let since = now.timeIntervalSince(last)
        if since >= settings.checkEveryHours * 3_600 { return true }
        if let pending = state.pending, now.timeIntervalSince(pending.firstAt) >= confirmationGap { return true }
        return hint && since >= hintRecheck && !actionBlocked(state: state, settings: settings, now: now, windowEnd: windowEnd)
    }

    static func actionBlocked(state: BankedResetState, settings: BankedResetSettings, now: Date, windowEnd: Date?) -> Bool {
        if let last = state.attempts.last, now.timeIntervalSince(last.at) < settings.cooldownHours * 3_600 { return true }
        guard let windowEnd else { return false }
        let sameWindow = { (date: Date?) in date.map { abs($0.timeIntervalSince(windowEnd)) <= 300 } ?? false }
        if state.attempts.contains(where: { sameWindow($0.windowEnd) }) { return true }
        return settings.mode == .notify && sameWindow(state.notifiedWindowEnd)
    }

    public static func decide(live: CodexAccountSnapshot, state: inout BankedResetState, settings: BankedResetSettings,
                              now: Date, stateTrusted: Bool) -> Decision {
        guard let weekly = live.weekly, let window = weekly.window, window.end > now else {
            state.pending = nil
            return .wait("the live reading has no current weekly window")
        }
        let remaining = max(0, 1 - weekly.usedFraction)
        guard remaining <= settings.whenRemainingBelow + 1e-9 else {
            state.pending = nil
            return .wait("\(DisplayFormatter.percent(remaining)) left is above the trigger")
        }
        guard live.availableResets > 0 else {
            state.pending = nil
            return .wait("no banked resets available")
        }
        guard window.end.timeIntervalSince(now) >= settings.minHoursToReset * 3_600 else {
            state.pending = nil
            return .wait("the week resets on its own soon")
        }
        if let last = state.attempts.last, now.timeIntervalSince(last.at) < settings.cooldownHours * 3_600 {
            return .wait("cooling down after the last banked reset")
        }
        if state.attempts.contains(where: { $0.windowEnd.map { abs($0.timeIntervalSince(window.end)) <= 300 } ?? false }) {
            return .wait("a banked reset was already tried in this window")
        }
        guard let pending = state.pending, let pendingEnd = pending.windowEnd, abs(pendingEnd.timeIntervalSince(window.end)) <= 300 else {
            state.pending = BankedResetState.Pending(firstAt: now, windowEnd: window.end)
            return .wait("confirming the low reading")
        }
        guard now.timeIntervalSince(pending.firstAt) >= confirmationGap else { return .wait("confirming the low reading") }
        switch settings.mode {
        case .off:
            return .wait("off")
        case .notify:
            if let notified = state.notifiedWindowEnd, abs(notified.timeIntervalSince(window.end)) <= 300 {
                return .wait("already notified for this window")
            }
            state.notifiedWindowEnd = window.end
            return .notify
        case .auto:
            guard stateTrusted else { return .wait("the state file is unreadable, so nothing is spent automatically") }
            return .consume(creditID: live.soonestAvailableCredit?.id)
        }
    }
}

public actor BankedResetController {
    public enum Event: Sendable, Equatable {
        case checked(CodexAccountSnapshot, afterReset: Bool)
        case shouldUse(remaining: Double, available: Int)
        case used(ResetOutcome, manual: Bool)
        case failed(String)
    }

    public struct Summary: Sendable, Equatable {
        public var mode: BankedResetMode
        public var threshold: Double
        public var available: Int?
        public var soonestExpiry: Date?
        public var lastCheckAt: Date?
        public var lastAttempt: BankedResetAttempt?
        public var cooldownUntil: Date?
        public var confirming: Bool
        public var lastError: String?

        public init(mode: BankedResetMode, threshold: Double, available: Int?, soonestExpiry: Date?, lastCheckAt: Date?,
                    lastAttempt: BankedResetAttempt?, cooldownUntil: Date?, confirming: Bool, lastError: String?) {
            self.mode = mode
            self.threshold = threshold
            self.available = available
            self.soonestExpiry = soonestExpiry
            self.lastCheckAt = lastCheckAt
            self.lastAttempt = lastAttempt
            self.cooldownUntil = cooldownUntil
            self.confirming = confirming
            self.lastError = lastError
        }
    }

    public let subscriptionID: String
    let settings: BankedResetSettings
    let client: any BankedResetClient
    let store: BankedResetStore
    let clock: @Sendable () -> Date

    public init(subscriptionID: String, settings: BankedResetSettings, client: any BankedResetClient,
                store: BankedResetStore, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.subscriptionID = subscriptionID
        self.settings = settings
        self.client = client
        self.store = store
        self.clock = clock
    }

    public func evaluate(cached: UsageSnapshot?) async -> (events: [Event], followUp: TimeInterval?) {
        guard settings.mode != .off, await store.begin(subscriptionID) else { return ([], nil) }
        let result = await evaluateLocked(cached: cached)
        await store.end(subscriptionID)
        return result
    }

    private func evaluateLocked(cached: UsageSnapshot?) async -> (events: [Event], followUp: TimeInterval?) {
        var state = await store.state(for: subscriptionID)
        let now = clock()
        var events: [Event] = []

        if settings.mode == .auto, let index = state.attempts.indices.last, !state.attempts[index].finished,
           !state.attempts[index].manual, state.attempts[index].tries < BankedResetPolicy.maxTries,
           now.timeIntervalSince(state.attempts[index].at) < BankedResetPolicy.retryWindow {
            state.attempts[index].tries += 1
            guard (try? await store.save(state, for: subscriptionID)) != nil else {
                return ([.failed("could not record the retry, so nothing was spent")], nil)
            }
            events += await consume(&state, index: index)
            try? await store.save(state, for: subscriptionID)
            return (events, nil)
        }

        let hint = BankedResetPolicy.hint(cached, settings: settings, now: now)
        guard BankedResetPolicy.wantsLiveRead(hint: hint, state: state, settings: settings, now: now,
                                              windowEnd: cached?.window?.end) else {
            return ([], state.pending.map { _ in BankedResetPolicy.confirmationGap })
        }
        do {
            let live = try await client.read()
            state.lastCheckAt = now
            state.availableResets = live.availableResets
            state.soonestExpiry = live.soonestAvailableCredit?.expiresAt
            state.lastError = nil
            events.append(.checked(live, afterReset: false))
            switch BankedResetPolicy.decide(live: live, state: &state, settings: settings, now: now,
                                             stateTrusted: store.trusted) {
            case .wait:
                break
            case .notify:
                events.append(.shouldUse(remaining: max(0, 1 - (live.weekly?.usedFraction ?? 1)), available: live.availableResets))
            case .consume(let creditID):
                state.pending = nil
                state.attempts.append(BankedResetAttempt(key: UUID().uuidString, creditID: creditID,
                                                         windowEnd: live.weekly?.window?.end, at: now, manual: false,
                                                         tries: 1, outcome: nil, finished: false))
                guard (try? await store.save(state, for: subscriptionID)) != nil else {
                    state.attempts.removeLast()
                    return (events + [.failed("could not record the attempt, so nothing was spent")], nil)
                }
                events += await consume(&state, index: state.attempts.count - 1)
            }
        } catch {
            state.lastError = "\(error)"
            events.append(.failed("banked reset check failed: \(error)"))
        }
        state.attempts = Array(state.attempts.suffix(10))
        try? await store.save(state, for: subscriptionID)
        return (events, state.pending.map { _ in BankedResetPolicy.confirmationGap + 5 })
    }

    public func useNow() async -> [Event] {
        guard await store.begin(subscriptionID) else { return [.failed("a banked reset check is already running")] }
        let events = await useNowLocked()
        await store.end(subscriptionID)
        return events
    }

    private func useNowLocked() async -> [Event] {
        var state = await store.state(for: subscriptionID)
        let now = clock()
        if let index = state.attempts.indices.last, !state.attempts[index].finished, state.attempts[index].manual,
           now.timeIntervalSince(state.attempts[index].at) < BankedResetPolicy.retryWindow {
            state.attempts[index].tries += 1
            guard (try? await store.save(state, for: subscriptionID)) != nil else {
                return [.failed("could not record the retry, so nothing was spent")]
            }
            let events = await consume(&state, index: index)
            try? await store.save(state, for: subscriptionID)
            return events
        }
        do {
            let live = try await client.read()
            state.lastCheckAt = now
            state.availableResets = live.availableResets
            state.soonestExpiry = live.soonestAvailableCredit?.expiresAt
            guard live.availableResets > 0 else {
                try? await store.save(state, for: subscriptionID)
                return [.checked(live, afterReset: false), .failed("no banked resets available")]
            }
            state.attempts.append(BankedResetAttempt(key: UUID().uuidString, creditID: live.soonestAvailableCredit?.id,
                                                     windowEnd: live.weekly?.window?.end, at: now, manual: true,
                                                     tries: 1, outcome: nil, finished: false))
            guard (try? await store.save(state, for: subscriptionID)) != nil else {
                return [.checked(live, afterReset: false), .failed("could not record the attempt, so nothing was spent")]
            }
            var events: [Event] = [.checked(live, afterReset: false)]
            events += await consume(&state, index: state.attempts.count - 1)
            state.attempts = Array(state.attempts.suffix(10))
            try? await store.save(state, for: subscriptionID)
            return events
        } catch {
            return [.failed("banked reset failed: \(error)")]
        }
    }

    private func consume(_ state: inout BankedResetState, index: Int) async -> [Event] {
        let attempt = state.attempts[index]
        do {
            let outcome = try await client.consume(idempotencyKey: attempt.key, creditID: attempt.creditID)
            state.attempts[index].outcome = outcome.rawValue
            state.attempts[index].finished = true
            var events: [Event] = [.used(outcome, manual: attempt.manual)]
            if outcome == .reset || outcome == .alreadyRedeemed, let after = try? await client.read() {
                state.availableResets = after.availableResets
                state.soonestExpiry = after.soonestAvailableCredit?.expiresAt
                state.lastCheckAt = clock()
                events.append(.checked(after, afterReset: true))
            }
            return events
        } catch {
            state.attempts[index].outcome = "error: \(error)"
            state.lastError = "\(error)"
            return [.failed("could not use the banked reset: \(error)")]
        }
    }

    public func summary() async -> Summary {
        let state = await store.state(for: subscriptionID)
        let last = state.attempts.last
        let cooldownUntil = last.map { $0.at.addingTimeInterval(settings.cooldownHours * 3_600) }
        return Summary(mode: settings.mode, threshold: settings.whenRemainingBelow, available: state.availableResets,
                       soonestExpiry: state.soonestExpiry, lastCheckAt: state.lastCheckAt, lastAttempt: last,
                       cooldownUntil: cooldownUntil.flatMap { $0 > clock() ? $0 : nil },
                       confirming: state.pending != nil,
                       lastError: store.trusted ? state.lastError : BankedResetStoreError.untrusted.description)
    }
}

public enum BankedResetPresenter {
    public static func lines(_ s: BankedResetController.Summary, formatter: DisplayFormatter) -> [RowPresentation.Line] {
        var lines: [RowPresentation.Line] = []
        let trigger = "≤\(DisplayFormatter.percent(s.threshold)) left"
        let how = s.mode == .auto ? "auto-use at \(trigger)" : "notify at \(trigger)"
        if let available = s.available {
            var text = "Banked resets: \(available) available · \(how)"
            if let expiry = s.soonestExpiry, available > 0 { text += " · next expires \(formatter.dayDateTime(expiry))" }
            lines.append(.init(text: text, tone: .secondary))
        } else {
            lines.append(.init(text: "Banked resets: not checked yet · \(how)", tone: .secondary))
        }
        if s.confirming { lines.append(.init(text: "Low reading seen; confirming before using a banked reset", tone: .warning)) }
        if let last = s.lastAttempt {
            let what = last.outcome.map(describe) ?? "in progress"
            lines.append(.init(text: "Last banked reset: \(formatter.dayDateTime(last.at))\(last.manual ? " (manual)" : "") · \(what)",
                               tone: last.outcome == ResetOutcome.reset.rawValue ? .secondary : .warning))
        }
        if let until = s.cooldownUntil { lines.append(.init(text: "No automatic use before \(formatter.dayDateTime(until))", tone: .secondary)) }
        if let error = s.lastError { lines.append(.init(text: "Banked reset check: \(error)", tone: .warning)) }
        return lines
    }

    static func describe(_ outcome: String) -> String {
        switch ResetOutcome(rawValue: outcome) {
        case .reset: "limits reset"
        case .alreadyRedeemed: "limits reset (confirmed on retry)"
        case .nothingToReset: "nothing to reset"
        case .noCredit: "no credit left"
        case nil: outcome
        }
    }
}
