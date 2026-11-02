import Darwin
import Foundation
import Synchronization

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
        if now.boot == anchor.boot, now.monotonic >= anchor.monotonic { counted += now.monotonic - anchor.monotonic }
        anchor = now
    }

    public func remaining(of length: TimeInterval) -> TimeInterval { max(0, length - counted) }
}

public struct BankedResetAttempt: Codable, Sendable, Equatable {
    public var key: String
    public var creditID: String?
    public var windowEnd: Date?
    public var at: Date
    public var lastSentAt: Date?
    public var manual: Bool
    public var tries: Int
    public var outcome: String?
    public var finished: Bool

    mutating func finish(_ outcome: String) {
        self.outcome = outcome
        finished = true
    }
}

public struct BankedResetState: Codable, Sendable, Equatable {
    public struct Pending: Codable, Sendable, Equatable {
        public var firstAt: Date
        public var windowEnd: Date?
    }

    public var hold: SpendHold?
    public var lastCheckAt: Date?
    public var availableResets: Int?
    public var soonestExpiry: Date?
    public var pending: Pending?
    public var attempts: [BankedResetAttempt] = []
    public var notifiedWindowEnd: Date?
    public var lastError: String?

    public init(hold: SpendHold? = nil) { self.hold = hold }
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

    static func holdRemaining(_ state: BankedResetState, settings: BankedResetSettings) -> TimeInterval {
        state.hold?.remaining(of: cooldown(settings)) ?? cooldown(settings)
    }

    public static func hint(_ cached: UsageSnapshot?, settings: BankedResetSettings, now: Date) -> Bool {
        guard let cached, let used = cached.usedFraction, cached.observedAt != nil else { return false }
        if let end = cached.window?.end, end <= now { return false }
        return 1 - used <= settings.whenRemainingBelow + 1e-9
    }

    public static func spendProblem(_ live: CodexAccountSnapshot, now: Date) -> String? {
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
        if live.availableResets <= 0 { return "no banked resets available" }
        if let id = attempt.creditID, live.credits.contains(where: { $0.id == id && $0.status != "available" }) {
            return "the credit is no longer available"
        }
        if manual { return nil }
        if let problem = spendProblem(live, now: now) { return problem }
        guard let weekly = live.weekly, let window = weekly.window else { return "the live reading has no weekly window" }
        if !sameWindow(window.end, attempt.windowEnd) { return "the weekly window changed" }
        if 1 - weekly.usedFraction > settings.whenRemainingBelow + 1e-9 { return "usage is no longer low" }
        if window.end.timeIntervalSince(now) < settings.minHoursToReset * 3_600 { return "the week resets on its own soon" }
        return nil
    }

    public static func wantsLiveRead(hint: Bool, state: BankedResetState, settings: BankedResetSettings, now: Date,
                                     windowEnd: Date? = nil) -> Bool {
        guard settings.mode != .off else { return false }
        guard let last = state.lastCheckAt else { return true }
        let since = now.timeIntervalSince(last)
        if since >= settings.checkEveryHours * 3_600 { return true }
        if let pending = state.pending, now.timeIntervalSince(pending.firstAt) >= confirmationGap { return true }
        return hint && since >= hintRecheck && !actionBlocked(state: state, settings: settings, windowEnd: windowEnd)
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
                              now: Date) -> Decision {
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
        guard let pending = state.pending, sameWindow(pending.windowEnd, window.end) else {
            state.pending = BankedResetState.Pending(firstAt: now, windowEnd: window.end)
            return .wait("confirming the low reading")
        }
        guard now.timeIntervalSince(pending.firstAt) >= confirmationGap else { return .wait("confirming the low reading") }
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
    private nonisolated let revocation = Mutex(false)

    public init(subscriptionID: String, account: String, settings: BankedResetSettings, client: any BankedResetClient,
                store: BankedResetStore, clock: SpendClock = .system) {
        self.subscriptionID = subscriptionID
        self.account = account
        self.settings = settings
        self.client = client
        self.store = store
        self.clock = clock
    }

    public nonisolated func revoke() { revocation.withLock { $0 = true } }

    public nonisolated var isRevoked: Bool { revocation.withLock { $0 } }

    public func evaluate(cached: UsageSnapshot?) async -> (events: [Event], followUp: TimeInterval?) {
        guard settings.mode != .off, !isRevoked, await store.acquire() else { return ([], nil) }
        let result = await evaluateLocked(cached: cached)
        await store.release()
        return result
    }

    private func evaluateLocked(cached: UsageSnapshot?) async -> (events: [Event], followUp: TimeInterval?) {
        guard var state = await prepare() else { return ([], nil) }
        let prepared = state
        if let events = await settle(&state, manual: false) {
            await persist(state)
            return (events, followUp(state))
        }
        let hint = BankedResetPolicy.hint(cached, settings: settings, now: clock.now().wall)
        guard BankedResetPolicy.wantsLiveRead(hint: hint, state: state, settings: settings, now: clock.now().wall,
                                              windowEnd: cached?.window?.end) else {
            if state != prepared { await persist(state) }
            return ([], followUp(state))
        }
        var events: [Event] = []
        do {
            let live = try await client.read()
            let now = clock.now().wall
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
        if let events = await settle(&state, manual: true) {
            await persist(state)
            return events
        }
        do {
            let live = try await client.read()
            record(live, at: clock.now().wall, in: &state)
            var events: [Event] = [.checked(live, afterReset: false)]
            if live.availableResets > 0 {
                events += await reserveAndSend(&state, creditID: live.soonestAvailableCredit?.id,
                                               windowEnd: live.weekly?.window?.end, manual: true)
            } else {
                events.append(.failed("no banked resets available"))
            }
            await persist(state)
            return events
        } catch {
            return [.failed("banked reset failed: \(error)")]
        }
    }

    private var cooldown: TimeInterval { BankedResetPolicy.cooldown(settings) }

    private func prepare() async -> BankedResetState? {
        guard case .ready(var state) = await store.load(account: account) else { return nil }
        let now = clock.now()
        let needsSave: Bool
        if var hold = state.hold {
            let stale = hold.anchor.boot != now.boot || now.monotonic - hold.anchor.monotonic >= BankedResetPolicy.anchorRefresh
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

    private func settle(_ state: inout BankedResetState, manual: Bool) async -> [Event]? {
        guard let index = state.attempts.indices.last, !state.attempts[index].finished else { return nil }
        let attempt = state.attempts[index]
        let now = clock.now().wall
        if attempt.tries >= BankedResetPolicy.maxTries
            || now.timeIntervalSince(attempt.lastSentAt ?? attempt.at) > BankedResetPolicy.retryWindow {
            state.attempts[index].finish("unconfirmed: Codex never answered")
            return nil
        }
        if !manual, let last = state.lastCheckAt, now.timeIntervalSince(last) < BankedResetPolicy.retryDelay { return [] }
        let live: CodexAccountSnapshot
        do {
            live = try await client.read()
        } catch {
            state.lastError = "\(error)"
            return [.failed("could not check the unconfirmed banked reset: \(error)")]
        }
        let checkedAt = clock.now()
        record(live, at: checkedAt.wall, in: &state)
        let status = attempt.creditID.flatMap { id in live.credits.first { $0.id == id } }?.status
        if status == "redeemed" {
            state.attempts[index].finish(ResetOutcome.alreadyRedeemed.rawValue)
            return [.checked(live, afterReset: true), .used(.alreadyRedeemed, manual: attempt.manual)]
        }
        if status == "redeeming" {
            return [.checked(live, afterReset: false), .failed("Codex is still applying the previous banked reset")]
        }
        let mayResend = manual || (settings.mode == .auto && !attempt.manual)
        guard mayResend, !isRevoked else { return [.checked(live, afterReset: false)] }
        if let reason = BankedResetPolicy.resendProblem(live, attempt: attempt, settings: settings, now: checkedAt.wall,
                                                        manual: manual) {
            state.attempts[index].finish("not sent again: \(reason)")
            return [.checked(live, afterReset: false), .failed("the unconfirmed banked reset was not sent again: \(reason)")]
        }
        state.attempts[index].tries += 1
        state.attempts[index].lastSentAt = checkedAt.wall
        state.hold = SpendHold(reason: .spent, anchor: checkedAt)
        guard (try? await store.save(state, account: account)) != nil else {
            return [.checked(live, afterReset: false), .failed("could not record the retry, so nothing was sent")]
        }
        return [.checked(live, afterReset: false)] + (await send(&state, index: index))
    }

    private func reserveAndSend(_ state: inout BankedResetState, creditID: String?, windowEnd: Date?, manual: Bool) async -> [Event] {
        guard !isRevoked else { return [] }
        let now = clock.now()
        state.pending = nil
        state.attempts.append(BankedResetAttempt(key: UUID().uuidString, creditID: creditID, windowEnd: windowEnd, at: now.wall,
                                                 lastSentAt: now.wall, manual: manual, tries: 1, outcome: nil, finished: false))
        state.hold = SpendHold(reason: .spent, anchor: now)
        guard (try? await store.save(state, account: account)) != nil else {
            state.attempts.removeLast()
            return [.failed("could not record the attempt, so nothing was spent")]
        }
        return await send(&state, index: state.attempts.count - 1)
    }

    private func send(_ state: inout BankedResetState, index: Int) async -> [Event] {
        guard !isRevoked else {
            state.attempts[index].finish("not sent: banked reset settings changed")
            return []
        }
        let attempt = state.attempts[index]
        do {
            let outcome = try await client.consume(idempotencyKey: attempt.key, creditID: attempt.creditID)
            state.attempts[index].finish(outcome.rawValue)
            var events: [Event] = [.used(outcome, manual: attempt.manual)]
            if outcome == .reset || outcome == .alreadyRedeemed, let after = try? await client.read() {
                record(after, at: clock.now().wall, in: &state)
                events.append(.checked(after, afterReset: true))
            }
            return events
        } catch {
            state.attempts[index].outcome = "error: \(error)"
            state.lastError = "\(error)"
            return [.failed("could not use the banked reset: \(error)")]
        }
    }

    private func record(_ live: CodexAccountSnapshot, at now: Date, in state: inout BankedResetState) {
        state.lastCheckAt = now
        state.availableResets = live.availableResets
        state.soonestExpiry = live.soonestAvailableCredit?.expiresAt
        state.lastError = live.weekly == nil ? live.weeklyProblem : nil
    }

    private func persist(_ state: BankedResetState) async {
        var state = state
        state.attempts = Array(state.attempts.suffix(10))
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
                       soonestExpiry: state.soonestExpiry, lastCheckAt: state.lastCheckAt, lastAttempt: state.attempts.last,
                       holdUntil: remaining > 0 ? now.wall.addingTimeInterval(remaining) : nil,
                       holdReason: remaining > 0 ? (hold?.reason ?? .noHistory) : nil,
                       confirming: state.pending != nil, lastError: await store.problem ?? state.lastError)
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
