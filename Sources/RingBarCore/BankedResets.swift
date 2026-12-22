import Darwin
import Foundation

public struct SpendClock: Sendable {
    public struct Reading: Codable, Sendable, Equatable {
        public var wall: Date
        public var monotonic: TimeInterval
        public var boot: String

        public init(wall: Date, monotonic: TimeInterval, boot: String) {
            self.wall = wall
            self.monotonic = monotonic
            self.boot = boot
        }

        public func seconds(since earlier: Reading) -> TimeInterval? {
            boot == earlier.boot && monotonic >= earlier.monotonic ? monotonic - earlier.monotonic : nil
        }

        static func unmeasured(at wall: Date) -> Reading { Reading(wall: wall, monotonic: 0, boot: "") }
    }

    let read: @Sendable () -> Reading

    public init(_ read: @escaping @Sendable () -> Reading) { self.read = read }

    public func now() -> Reading { read() }

    public static let system = SpendClock {
        Reading(wall: Date(), monotonic: Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9, boot: bootSession)
    }

    // Without a boot id, each process counts as a new boot, so a hold only counts time this process saw.
    static let bootSession: String = {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 else { return UUID().uuidString }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else { return UUID().uuidString }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }()
}

public struct SpendHold: Codable, Sendable, Equatable {
    public enum Reason: String, Codable, Sendable {
        case noHistory, spent
    }

    public var reason: Reason
    public var counted: TimeInterval
    public var anchor: SpendClock.Reading

    public init(reason: Reason, counted: TimeInterval = 0, anchor: SpendClock.Reading) {
        self.reason = reason
        self.counted = counted
        self.anchor = anchor
    }

    // Only monotonic time within one boot counts, so clock changes and time powered off never shorten a hold.
    public mutating func advance(to now: SpendClock.Reading) {
        counted += now.seconds(since: anchor) ?? 0
        anchor = now
    }

    public func remaining(of length: TimeInterval) -> TimeInterval { max(0, length - counted) }
}

public struct BankedResetAttempt: Codable, Sendable, Equatable {
    public var key: String
    public var creditID: String?
    public var windowEnd: Date?
    public var at: Date
    public var sent: SpendClock.Reading
    public var manual: Bool
    public var tries: Int
    public var outcome: String?
    public var finished: Bool
    public var redeemingSeen = false

    mutating func finish(_ outcome: String) {
        self.outcome = outcome
        finished = true
    }

    enum LegacyKeys: String, CodingKey { case lastSentAt }

    // Older history has no monotonic reading; an unmeasurable one makes the attempt too old to resend.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        creditID = try c.decodeIfPresent(String.self, forKey: .creditID)
        windowEnd = try c.decodeIfPresent(Date.self, forKey: .windowEnd)
        at = try c.decode(Date.self, forKey: .at)
        sent = try c.decodeIfPresent(SpendClock.Reading.self, forKey: .sent) ?? .unmeasured(at: at)
        manual = try c.decode(Bool.self, forKey: .manual)
        tries = try c.decode(Int.self, forKey: .tries)
        outcome = try c.decodeIfPresent(String.self, forKey: .outcome)
        finished = try c.decode(Bool.self, forKey: .finished)
        redeemingSeen = try c.decodeIfPresent(Bool.self, forKey: .redeemingSeen) ?? false
    }

    init(key: String, creditID: String?, windowEnd: Date?, at: Date, sent: SpendClock.Reading, manual: Bool, tries: Int,
         outcome: String?, finished: Bool) {
        self.key = key
        self.creditID = creditID
        self.windowEnd = windowEnd
        self.at = at
        self.sent = sent
        self.manual = manual
        self.tries = tries
        self.outcome = outcome
        self.finished = finished
    }
}

public struct BankedResetState: Codable, Sendable, Equatable {
    public struct Pending: Codable, Sendable, Equatable {
        public var first: SpendClock.Reading
        public var windowEnd: Date?

        enum LegacyKeys: String, CodingKey { case firstAt }

        public init(first: SpendClock.Reading, windowEnd: Date?) {
            self.first = first
            self.windowEnd = windowEnd
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            windowEnd = try c.decodeIfPresent(Date.self, forKey: .windowEnd)
            if let first = try c.decodeIfPresent(SpendClock.Reading.self, forKey: .first) {
                self.first = first
            } else {
                first = .unmeasured(at: try decoder.container(keyedBy: LegacyKeys.self).decode(Date.self, forKey: .firstAt))
            }
        }
    }

    public var hold: SpendHold?
    public var lastCheck: SpendClock.Reading?
    public var availableResets: Int?
    public var soonestExpiry: Date?
    public var pending: Pending?
    public var attempts: [BankedResetAttempt] = []
    public var notifiedWindowEnd: Date?
    public var lastError: String?

    public init(hold: SpendHold? = nil) { self.hold = hold }

    enum LegacyKeys: String, CodingKey { case lastCheckAt }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hold = try c.decodeIfPresent(SpendHold.self, forKey: .hold)
        lastCheck = try c.decodeIfPresent(SpendClock.Reading.self, forKey: .lastCheck)
            ?? decoder.container(keyedBy: LegacyKeys.self).decodeIfPresent(Date.self, forKey: .lastCheckAt).map(SpendClock.Reading.unmeasured)
        availableResets = try c.decodeIfPresent(Int.self, forKey: .availableResets)
        soonestExpiry = try c.decodeIfPresent(Date.self, forKey: .soonestExpiry)
        pending = try c.decodeIfPresent(Pending.self, forKey: .pending)
        attempts = try c.decodeIfPresent([BankedResetAttempt].self, forKey: .attempts) ?? []
        notifiedWindowEnd = try c.decodeIfPresent(Date.self, forKey: .notifiedWindowEnd)
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
    }
}

public enum BankedResetStoreError: Error, Sendable, CustomStringConvertible {
    case unsafePath
    case unreadable

    public var description: String {
        switch self {
        case .unsafePath: "the banked reset history is a symlink, not a regular file, or in a symlinked folder"
        case .unreadable: "banked-resets.json is unreadable, so no banked resets are used. Fix the file; removing it restarts the full hold"
        }
    }
}

public actor BankedResetStore {
    public enum Loaded: Sendable, Equatable {
        case ready(BankedResetState)
        case unreadable(String)
    }

    struct File: Codable {
        var version = 2
        var accounts: [String: BankedResetState] = [:]
    }

    let url: URL?
    private var file = File()
    private var loaded = false
    private var busy = false
    private var lockFD: Int32 = -1
    private(set) var problem: String?

    public init(url: URL?) { self.url = url }

    public static func defaultURL(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/RingBar/banked-resets.json")
    }

    func acquire() -> Bool {
        guard !busy else { return false }
        if let url {
            let lock = url.deletingPathExtension().appendingPathExtension("lock")
            let folder = lock.deletingLastPathComponent()
            guard ConfigStore.ancestorsAreReal(folder),
                  (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return false }
            let fd = open(lock.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { return false }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                close(fd)
                return false
            }
            lockFD = fd
        }
        busy = true
        return true
    }

    func release() {
        if lockFD >= 0 {
            flock(lockFD, LOCK_UN)
            close(lockFD)
            lockFD = -1
        }
        busy = false
    }

    func load(account: String) -> Loaded {
        switch read() {
        case .success(let fresh):
            file = fresh
            loaded = true
            problem = nil
            return .ready(fresh.accounts[account] ?? BankedResetState())
        case .failure(let error):
            problem = error.description
            return .unreadable(error.description)
        }
    }

    func cached(account: String) -> BankedResetState? {
        if !loaded, case .success(let fresh) = read() {
            file = fresh
            loaded = true
        }
        return file.accounts[account]
    }

    func save(_ state: BankedResetState, account: String) throws {
        if let problem { throw StoreProblem(message: problem) }
        var next = file
        next.accounts[account] = state
        if let url {
            do {
                if let stat = FileStat.lstat(url.path), !stat.isRegular { throw BankedResetStoreError.unsafePath }
                guard ConfigStore.ancestorsAreReal(url.deletingLastPathComponent()) else { throw BankedResetStoreError.unsafePath }
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .secondsSince1970
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try encoder.encode(next).write(to: url, options: .atomic)
            } catch {
                problem = "could not save the banked reset history: \(error)"
                throw error
            }
        }
        file = next
        loaded = true
    }

    private func read() -> Result<File, BankedResetStoreError> {
        guard let url else { return .success(file) }
        // Also for the menu's summary, which takes no lock: a linked folder could show another account's credits.
        guard ConfigStore.ancestorsAreReal(url.deletingLastPathComponent()) else { return .failure(.unsafePath) }
        var st = Darwin.stat()
        guard Darwin.lstat(url.path, &st) == 0 else { return errno == ENOENT ? .success(File()) : .failure(.unreadable) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard st.st_mode & S_IFMT == S_IFREG, let data = FileRead.whole(url.path, maxBytes: 1 << 20),
              let decoded = try? decoder.decode(File.self, from: data), decoded.version == 2 else { return .failure(.unreadable) }
        return .success(decoded)
    }
}

struct StoreProblem: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

public enum BankedResetPolicy {
    public static let confirmationGap: TimeInterval = 90
    public static let hintRecheck: TimeInterval = 600
    public static let retryDelay: TimeInterval = 120
    public static let retryWindow: TimeInterval = 3_600
    public static let slowRecheck: TimeInterval = 1_800
    public static let maxTries = 3
    static let anchorRefresh: TimeInterval = 600

    public enum Decision: Sendable, Equatable {
        case wait(String)
        case notify
        case consume(creditID: String?)
    }

    static func sameWindow(_ a: Date?, _ b: Date?) -> Bool {
        guard let a, let b else { return false }
        return abs(a.timeIntervalSince(b)) <= 300
    }

    static func cooldown(_ settings: BankedResetSettings) -> TimeInterval { settings.cooldownHours * 3_600 }

    static func since(_ earlier: SpendClock.Reading?, _ now: SpendClock.Reading) -> TimeInterval {
        earlier.flatMap { now.seconds(since: $0) } ?? .infinity
    }

    static func holdRemaining(_ state: BankedResetState, settings: BankedResetSettings) -> TimeInterval {
        state.hold?.remaining(of: cooldown(settings)) ?? cooldown(settings)
    }

    public static func hint(_ cached: UsageSnapshot?, settings: BankedResetSettings, now: Date) -> Bool {
        guard let cached, let used = cached.usedFraction, cached.observedAt != nil else { return false }
        if let end = cached.window?.end, end <= now { return false }
        return 1 - used <= settings.whenRemainingBelow + 1e-9
    }

    /// Nobody but the owner may spend a credit, by hand either.
    static func ownerProblem(_ live: CodexAccountSnapshot) -> String? {
        if SharedPlan.named(live.plan) || SharedPlan.named(live.weekly?.plan) { return SharedPlan.refusal }
        guard SharedPlan.personalCodex(live.plan ?? live.weekly?.plan) else {
            return "the plan is missing or is not a known personal Codex plan"
        }
        return nil
    }

    public static func spendProblem(_ live: CodexAccountSnapshot, now: Date) -> String? {
        if let problem = ownerProblem(live) { return problem }
        guard let weekly = live.weekly, let window = weekly.window else {
            return live.weeklyProblem ?? "the live reading has no weekly window"
        }
        if let problem = ReadingValidator.problem(weekly, now: now) { return problem }
        if !(0...1.01).contains(weekly.usedFraction) { return "usage value out of range" }
        if abs(window.duration - RolloutLine.weeklyMinutes * 60) > 60 { return "the window is not a week long" }
        if now < window.start.addingTimeInterval(-300) || now >= window.end { return "the window does not contain the current time" }
        if abs(now.timeIntervalSince(weekly.observedAt)) > 300 { return "the reading is not current" }
        return nil
    }

    static func resendProblem(_ live: CodexAccountSnapshot, attempt: BankedResetAttempt, settings: BankedResetSettings,
                              now: Date, manual: Bool) -> String? {
        if let problem = ownerProblem(live) { return problem }
        if live.availableResets <= 0 { return "no banked resets available" }
        if let id = attempt.creditID, !live.credits.contains(where: { $0.id == id && $0.status == "available" }) {
            return "the credit is no longer available"
        }
        if let problem = spendProblem(live, now: now) { return problem }
        guard let weekly = live.weekly, let window = weekly.window else { return "the live reading has no weekly window" }
        if !sameWindow(window.end, attempt.windowEnd) { return "the weekly window changed" }
        if manual { return nil }
        if 1 - weekly.usedFraction > settings.whenRemainingBelow + 1e-9 { return "usage is no longer low" }
        if window.end.timeIntervalSince(now) < settings.minHoursToReset * 3_600 { return "the week resets on its own soon" }
        return nil
    }

    public static func wantsLiveRead(hint: Bool, state: BankedResetState, settings: BankedResetSettings,
                                     now: SpendClock.Reading, windowEnd: Date? = nil) -> Bool {
        guard settings.mode != .off else { return false }
        let elapsed = since(state.lastCheck, now)
        if elapsed >= settings.checkEveryHours * 3_600 { return true }
        if let pending = state.pending, since(pending.first, now) >= confirmationGap { return true }
        return hint && elapsed >= hintRecheck && !actionBlocked(state: state, settings: settings, windowEnd: windowEnd)
    }

    static func actionBlocked(state: BankedResetState, settings: BankedResetSettings, windowEnd: Date?) -> Bool {
        if state.attempts.contains(where: { sameWindow($0.windowEnd, windowEnd) }) { return true }
        switch settings.mode {
        case .off: return true
        case .notify: return sameWindow(state.notifiedWindowEnd, windowEnd)
        case .auto: return holdRemaining(state, settings: settings) > 0
        }
    }

    public static func decide(live: CodexAccountSnapshot, state: inout BankedResetState, settings: BankedResetSettings,
                              now reading: SpendClock.Reading) -> Decision {
        let now = reading.wall
        if let problem = spendProblem(live, now: now) {
            state.pending = nil
            return .wait(problem)
        }
        guard let weekly = live.weekly, let window = weekly.window else { return .wait("the live reading has no weekly window") }
        let remaining = max(0, 1 - weekly.usedFraction)
        let blocked: String? = if remaining > settings.whenRemainingBelow + 1e-9 {
            "\(DisplayFormatter.percent(remaining)) left is above the trigger"
        } else if live.availableResets <= 0 {
            "no banked resets available"
        } else if window.end.timeIntervalSince(now) < settings.minHoursToReset * 3_600 {
            "the week resets on its own soon"
        } else if state.attempts.contains(where: { sameWindow($0.windowEnd, window.end) }) {
            "a banked reset was already tried in this window"
        } else if settings.mode == .off {
            "off"
        } else if settings.mode == .notify && sameWindow(state.notifiedWindowEnd, window.end) {
            "already notified for this window"
        } else if settings.mode == .auto && holdRemaining(state, settings: settings) > 0 {
            "holding for \(DisplayFormatter.duration(holdRemaining(state, settings: settings)))"
        } else {
            nil
        }
        if let blocked {
            state.pending = nil
            return .wait(blocked)
        }
        guard let pending = state.pending, sameWindow(pending.windowEnd, window.end),
              let gap = reading.seconds(since: pending.first) else {
            state.pending = BankedResetState.Pending(first: reading, windowEnd: window.end)
            return .wait("confirming the low reading")
        }
        guard gap >= confirmationGap else { return .wait("confirming the low reading") }
        state.pending = nil
        if settings.mode == .notify {
            state.notifiedWindowEnd = window.end
            return .notify
        }
        return .consume(creditID: live.soonestAvailableCredit?.id)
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
        public var holdUntil: Date?
        public var holdReason: SpendHold.Reason?
        public var confirming: Bool
        public var lastError: String?

        public init(mode: BankedResetMode, threshold: Double, available: Int?, soonestExpiry: Date?, lastCheckAt: Date?,
                    lastAttempt: BankedResetAttempt?, holdUntil: Date?, holdReason: SpendHold.Reason?, confirming: Bool,
                    lastError: String?) {
            self.mode = mode
            self.threshold = threshold
            self.available = available
            self.soonestExpiry = soonestExpiry
            self.lastCheckAt = lastCheckAt
            self.lastAttempt = lastAttempt
            self.holdUntil = holdUntil
            self.holdReason = holdReason
            self.confirming = confirming
            self.lastError = lastError
        }
    }

    public let subscriptionID: String
    public let account: String
    let settings: BankedResetSettings
    let client: any BankedResetClient
    let store: BankedResetStore
    let clock: SpendClock
    private nonisolated let permit = SendPermit()

    public init(subscriptionID: String, account: String, settings: BankedResetSettings, client: any BankedResetClient,
                store: BankedResetStore, clock: SpendClock = .system) {
        self.subscriptionID = subscriptionID
        self.account = account
        self.settings = settings
        self.client = client
        self.store = store
        self.clock = clock
    }

    public nonisolated func revoke() { permit.revoke() }

    public nonisolated var isRevoked: Bool { permit.isRevoked }

    public func evaluate(cached: UsageSnapshot?) async -> (events: [Event], followUp: TimeInterval?) {
        guard settings.mode != .off, !isRevoked, await store.acquire() else { return ([], nil) }
        let result = await evaluateLocked(cached: cached)
        await store.release()
        return result
    }

    private enum Settled {
        case none
        case handled([Event])
        case closed([Event])
    }

    private func evaluateLocked(cached: UsageSnapshot?) async -> (events: [Event], followUp: TimeInterval?) {
        guard var state = await prepare() else { return ([], nil) }
        switch await settle(&state, manual: false) {
        case .none:
            break
        case .handled(let events), .closed(let events):
            await persist(state)
            return (events, followUp(state))
        }
        let now = clock.now()
        let hint = BankedResetPolicy.hint(cached, settings: settings, now: now.wall)
        guard BankedResetPolicy.wantsLiveRead(hint: hint, state: state, settings: settings, now: now,
                                              windowEnd: cached?.window?.end) else {
            return ([], followUp(state))
        }
        var events: [Event] = []
        do {
            let live = try await client.read()
            let now = clock.now()
            record(live, at: now, in: &state)
            events.append(.checked(live, afterReset: false))
            switch BankedResetPolicy.decide(live: live, state: &state, settings: settings, now: now) {
            case .wait:
                break
            case .notify:
                events.append(.shouldUse(remaining: max(0, 1 - (live.weekly?.usedFraction ?? 1)), available: live.availableResets))
            case .consume(let creditID):
                events += await reserveAndSend(&state, creditID: creditID, windowEnd: live.weekly?.window?.end, manual: false)
            }
        } catch {
            state.lastError = "\(error)"
            events.append(.failed("banked reset check failed: \(error)"))
        }
        await persist(state)
        return (events, followUp(state))
    }

    public func useNow() async -> [Event] {
        guard !isRevoked else { return [.failed("banked reset settings just changed; try again")] }
        guard await store.acquire() else { return [.failed("a banked reset check is already running")] }
        let events = await useNowLocked()
        await store.release()
        return events
    }

    private func useNowLocked() async -> [Event] {
        guard var state = await prepare() else {
            return [.failed(await store.problem ?? "the banked reset history could not be saved")]
        }
        var events: [Event] = []
        switch await settle(&state, manual: true) {
        case .none:
            break
        case .handled(let settled):
            await persist(state)
            return settled
        case .closed(let settled):
            events = settled
        }
        do {
            let live = try await client.read()
            record(live, at: clock.now(), in: &state)
            events.append(.checked(live, afterReset: false))
            if let problem = BankedResetPolicy.spendProblem(live, now: clock.now().wall) {
                events.append(.failed(problem))
            } else if live.availableResets > 0 {
                events += await reserveAndSend(&state, creditID: live.soonestAvailableCredit?.id,
                                               windowEnd: live.weekly?.window?.end, manual: true)
            } else {
                events.append(.failed("no banked resets available"))
            }
        } catch {
            events.append(.failed("banked reset failed: \(error)"))
        }
        await persist(state)
        return events
    }

    private var cooldown: TimeInterval { BankedResetPolicy.cooldown(settings) }

    private func prepare() async -> BankedResetState? {
        guard case .ready(var state) = await store.load(account: account) else { return nil }
        let now = clock.now()
        let needsSave: Bool
        if var hold = state.hold {
            let stale = BankedResetPolicy.since(hold.anchor, now) >= BankedResetPolicy.anchorRefresh
            hold.advance(to: now)
            state.hold = hold
            needsSave = stale && hold.remaining(of: cooldown) > 0
        } else {
            state.hold = SpendHold(reason: .noHistory, anchor: now)
            needsSave = true
        }
        if needsSave, (try? await store.save(state, account: account)) == nil { return nil }
        return state
    }

    // Reconciles before giving up: a lost reply to a send that worked must still be found.
    private func settle(_ state: inout BankedResetState, manual: Bool) async -> Settled {
        guard let index = state.attempts.indices.last, !state.attempts[index].finished else { return .none }
        let attempt = state.attempts[index]
        if !manual {
            let started = clock.now()
            let spacing = BankedResetPolicy.since(attempt.sent, started) <= BankedResetPolicy.retryWindow
                ? BankedResetPolicy.retryDelay : BankedResetPolicy.slowRecheck
            if BankedResetPolicy.since(state.lastCheck, started) < spacing { return .handled([]) }
        }
        let live: CodexAccountSnapshot
        do {
            live = try await client.read()
        } catch {
            state.lastError = "\(error)"
            return .handled([.failed("could not check the unconfirmed banked reset: \(error)")])
        }
        let now = clock.now()
        record(live, at: now, in: &state)
        let checked = Event.checked(live, afterReset: false)
        let age = BankedResetPolicy.since(attempt.sent, now)
        let stillApplying = Event.failed("Codex is still applying the previous banked reset")
        switch attempt.creditID.flatMap({ id in live.credits.first { $0.id == id } })?.status {
        case "redeemed":
            close(&state, index: index, ResetOutcome.alreadyRedeemed.rawValue, at: now)
            return .handled([.checked(live, afterReset: true), .used(.alreadyRedeemed, manual: attempt.manual)])
        case "redeeming":
            state.attempts[index].redeemingSeen = true
            return .handled([checked, stillApplying])
        case "available":
            break
        default:
            // Once Codex said "redeeming", only a final status may settle it; a missing credit proves nothing.
            if attempt.redeemingSeen { return .handled([checked, stillApplying]) }
        }
        if attempt.tries >= BankedResetPolicy.maxTries || age > BankedResetPolicy.retryWindow {
            close(&state, index: index, "unconfirmed: Codex never answered", at: now)
            return .closed([checked])
        }
        guard manual || (settings.mode == .auto && !attempt.manual), !isRevoked else { return .handled([checked]) }
        if let reason = BankedResetPolicy.resendProblem(live, attempt: attempt, settings: settings, now: now.wall,
                                                        manual: manual) {
            close(&state, index: index, "not sent again: \(reason)", at: now)
            return .closed([checked, .failed("the unconfirmed banked reset was not sent again: \(reason)")])
        }
        state.attempts[index].tries += 1
        state.hold = SpendHold(reason: .spent, anchor: now)
        guard (try? await store.save(state, account: account)) != nil else {
            return .handled([checked, .failed("could not record the retry, so nothing was sent")])
        }
        return .handled([checked] + (await send(&state, index: index)))
    }

    private func close(_ state: inout BankedResetState, index: Int, _ outcome: String, at now: SpendClock.Reading) {
        state.attempts[index].finish(outcome)
        state.hold = SpendHold(reason: .spent, anchor: now)
    }

    private func reserveAndSend(_ state: inout BankedResetState, creditID: String?, windowEnd: Date?, manual: Bool) async -> [Event] {
        guard !isRevoked else { return [] }
        let now = clock.now()
        state.pending = nil
        state.attempts.append(BankedResetAttempt(key: UUID().uuidString, creditID: creditID, windowEnd: windowEnd, at: now.wall,
                                                 sent: now, manual: manual, tries: 1, outcome: nil, finished: false))
        state.hold = SpendHold(reason: .spent, anchor: now)
        guard (try? await store.save(state, account: account)) != nil else {
            state.attempts.removeLast()
            return [.failed("could not record the attempt, so nothing was spent")]
        }
        return await send(&state, index: state.attempts.count - 1)
    }

    // The hold restarts once the exchange ends too, because the request may reach Codex any time before then.
    private func send(_ state: inout BankedResetState, index: Int) async -> [Event] {
        let attempt = state.attempts[index]
        do {
            permit.expect(windowEnd: attempt.windowEnd)
            let outcome = try await client.consume(idempotencyKey: attempt.key, creditID: attempt.creditID, permit: permit)
            state.hold = SpendHold(reason: .spent, anchor: clock.now())
            state.attempts[index].finish(outcome.rawValue)
            var events: [Event] = [.used(outcome, manual: attempt.manual)]
            if outcome == .reset || outcome == .alreadyRedeemed, let after = try? await client.read() {
                record(after, at: clock.now(), in: &state)
                events.append(.checked(after, afterReset: true))
            }
            return events
        } catch AppServerError.spendRefused(let live, let reason) {
            record(live, at: clock.now(), in: &state)
            state.attempts[index].finish("not sent: \(reason)")
            return [.checked(live, afterReset: true), .failed(reason)]
        } catch AppServerError.revoked {
            state.attempts[index].finish("not sent: banked reset settings changed")
            return []
        } catch {
            state.hold = SpendHold(reason: .spent, anchor: clock.now())
            state.attempts[index].outcome = "error: \(error)"
            state.lastError = "\(error)"
            return [.failed("could not use the banked reset: \(error)")]
        }
    }

    private func record(_ live: CodexAccountSnapshot, at now: SpendClock.Reading, in state: inout BankedResetState) {
        state.lastCheck = now
        state.availableResets = live.availableResets
        state.soonestExpiry = live.soonestAvailableCredit?.expiresAt
        state.lastError = live.weekly == nil ? live.weeklyProblem : nil
    }

    // Attempts in a window that hasn't ended are kept past the display limit: they enforce one try per window.
    private func persist(_ state: BankedResetState) async {
        var state = state
        let now = clock.now().wall
        let recent = state.attempts.count - 10
        state.attempts = state.attempts.enumerated().filter { index, attempt in
            index >= recent || !attempt.finished || (attempt.windowEnd.map { $0 > now.addingTimeInterval(-300) } ?? false)
        }.map(\.element)
        try? await store.save(state, account: account)
    }

    private func followUp(_ state: BankedResetState) -> TimeInterval? {
        if state.pending != nil { return BankedResetPolicy.confirmationGap + 5 }
        if let last = state.attempts.last, !last.finished { return BankedResetPolicy.retryDelay + 5 }
        return nil
    }

    public func summary() async -> Summary {
        let state = await store.cached(account: account) ?? BankedResetState()
        let now = clock.now()
        var hold = state.hold
        hold?.advance(to: now)
        let remaining = settings.mode == .auto ? (hold?.remaining(of: cooldown) ?? cooldown) : 0
        return Summary(mode: settings.mode, threshold: settings.whenRemainingBelow, available: state.availableResets,
                       soonestExpiry: state.soonestExpiry, lastCheckAt: state.lastCheck?.wall, lastAttempt: state.attempts.last,
                       holdUntil: remaining > 0 ? now.wall.addingTimeInterval(remaining) : nil,
                       holdReason: remaining > 0 ? (hold?.reason ?? .noHistory) : nil,
                       confirming: state.pending != nil, lastError: await store.problem ?? state.lastError)
    }
}

public enum BankedResetPresenter {
    public static func lines(_ s: BankedResetController.Summary, formatter: DisplayFormatter,
                             balance: ManualResetBalance? = nil, now: Date = Date()) -> [RowPresentation.Line] {
        var lines: [RowPresentation.Line] = []
        let trigger = "≤\(DisplayFormatter.percent(s.threshold)) left"
        let how = s.mode == .auto ? "auto-use at \(trigger)" : "notify at \(trigger)"
        if let balance {
            // Positive balances already have their own countdown in the main part of the row.
            let status = balance.active(at: now) == nil ? "No manual resets available" : "Banked resets"
            lines.append(.init(text: "\(status) · \(how)", tone: .secondary))
        } else if let expiry = s.soonestExpiry, expiry <= now, (s.available ?? 0) > 0 {
            lines.append(.init(text: "Reset credit expired · awaiting a new count", tone: .secondary))
        } else if let available = s.available {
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
        if let until = s.holdUntil {
            let why = s.holdReason == .spent ? "cooldown" : "arming"
            lines.append(.init(text: "No automatic use before \(formatter.dayDateTime(until)) · \(why)", tone: .secondary))
        }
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

/// Banked resets act on a real Codex account, so only the production build ever constructs their controllers. A dev
/// build (`build-app.sh --dev`, `me.jkdev.RingBar.dev`) or `swift run` (no bundle) never does, whatever its config says,
/// so a copied config with `"mode": "auto"` can't spend a credit from a test run.
public enum BankedResetBuildGate {
    public static let productionBundleIdentifier = "me.jkdev.RingBar"

    public static func allowed(bundleIdentifier: String?) -> Bool { bundleIdentifier == productionBundleIdentifier }
}
