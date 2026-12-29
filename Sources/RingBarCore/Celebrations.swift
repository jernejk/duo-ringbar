import Foundation

/// Something worth a moment on screen. Each has its own scene, so one look tells what happened.
public enum CelebrationKind: String, Sendable, Equatable, CaseIterable {
    /// A 5-hour, weekly or monthly allowance started over when it was due.
    case shortReset, weeklyReset, monthlyReset
    /// Someone spent a manual reset: the allowance is full again and there is one reset fewer.
    case bankedReset
    /// The provider started everyone over before the time was up. An early reset that can't be told from a manual one is a
    /// plain reset with an `ahead`.
    case surpriseReset
    /// Nothing left.
    case out
    /// Used faster than time goes by. An event that is `far` over gets the heavy weather.
    case overPace
    case modelLaunch, usageBoost, feature

    public var title: String {
        switch self {
        case .shortReset: "5-hour reset"
        case .weeklyReset: "Weekly reset"
        case .monthlyReset: "Monthly reset"
        case .bankedReset: "Manual reset used"
        case .surpriseReset: "Surprise reset"
        case .out: "Nothing left"
        case .overPace: "Over pace"
        case .modelLaunch: "Model launch"
        case .usageBoost: "Temporary increase"
        case .feature: "Major feature"
        }
    }

    public var isReset: Bool { [.shortReset, .weeklyReset, .monthlyReset, .bankedReset, .surpriseReset].contains(self) }

    /// The rarest first, for when several things happen at once.
    var rank: Int {
        switch self {
        case .surpriseReset: 0
        case .bankedReset: 1
        case .monthlyReset: 2
        case .weeklyReset: 3
        case .out: 4
        case .overPace: 5
        case .shortReset: 6
        case .modelLaunch: 7
        case .usageBoost: 8
        case .feature: 9
        }
    }
}

/// One such moment for one limit, with what a scene and a notification need to tell it.
public struct CelebrationEvent: Sendable, Equatable {
    public var kind: CelebrationKind
    public var quotaID: String
    public var subscriptionID: String
    public var provider: ProviderKind
    /// "5h", "Gemini week": which of the account's limits, when it isn't the main one.
    public var part: String?
    /// When it happened. RingBar may notice hours later, after the Mac wakes up.
    public var at: Date
    public var window: UsageWindow?
    /// How the allowance stood just before and just after a reset.
    public var usedBefore: Double
    public var usedAfter: Double
    /// How long before its time a reset came.
    public var ahead: TimeInterval
    /// Manual resets left after one was spent.
    public var creditsLeft: Int?
    /// The public announcement of a surprise reset.
    public var post: ResetPost?
    public var runout: Date?
    /// Far over pace, not just over it.
    public var far: Bool
    public var update: LabUpdate?

    public init(update: LabUpdate, at now: Date) {
        let kind: CelebrationKind = switch update.kind {
        case .launch: .modelLaunch
        case .boost: .usageBoost
        case .feature: .feature
        }
        let id = "news|" + update.id
        self.init(kind: kind, quotaID: id, subscriptionID: id, provider: update.provider, at: now)
        self.update = update
    }

    public init(kind: CelebrationKind, quotaID: String, subscriptionID: String, provider: ProviderKind, part: String? = nil, at: Date,
                window: UsageWindow? = nil, usedBefore: Double = 0, usedAfter: Double = 0, ahead: TimeInterval = 0,
                creditsLeft: Int? = nil, post: ResetPost? = nil, runout: Date? = nil, far: Bool = false) {
        self.kind = kind
        self.quotaID = quotaID
        self.subscriptionID = subscriptionID
        self.provider = provider
        self.part = part
        self.at = at
        self.window = window
        self.usedBefore = usedBefore
        self.usedAfter = usedAfter
        self.ahead = ahead
        self.creditsLeft = creditsLeft
        self.post = post
        self.runout = runout
        self.far = far
    }

    init(_ reset: ResetEvent, kind: CelebrationKind, quota: QuotaInsight) {
        self.init(kind: kind, quotaID: reset.quotaID, subscriptionID: quota.account, provider: reset.provider, part: quota.part, at: reset.at,
                  window: reset.window, usedBefore: reset.usedBefore, usedAfter: reset.usedAfter, ahead: reset.early ? reset.ahead : 0,
                  creditsLeft: reset.creditsLeft, post: reset.post)
    }

    /// A limit of a day or less gets a small scene in the corner instead of the whole screen.
    public var short: Bool { kind == .usageBoost || kind == .feature || (window?.duration ?? .infinity) <= 86_400 }

    public var title: String { update?.title ?? (far ? "Far over pace" : kind.title) }

    /// The rarest first, and far over pace before over pace.
    var rank: Int { kind.rank * 2 + (far ? 0 : 1) }

    /// How much of the window has gone by.
    public var elapsed: Double? { window.map { $0.elapsedFraction(at: at) } }

    /// The share that came back with a reset.
    public var returned: Double { max(0, usedBefore - usedAfter) }

    /// It came before its time, and no manual reset is known to have paid for it.
    public var early: Bool { kind == .surpriseReset || kind.isReset && kind != .bankedReset && ahead > 0 }

    /// Names the announcement behind an early reset, if one was made around then. That also settles what kind it was.
    public mutating func explain(with posts: [ResetPost]) {
        guard early, post == nil, let found = ResetLog.post(for: provider, at: at, from: at, to: at, in: posts) else { return }
        post = found
        kind = .surpriseReset
    }
}

extension QuotaInsight {
    /// What a limit that shares a subscription is called, without the subscription's own name.
    var part: String? { id == account ? nil : state.label.components(separatedBy: " · ").last }
}

/// The words that go with a celebration: what happened, then what it means.
public struct CelebrationCaption: Sendable, Equatable {
    public var title: String
    public var detail: String

    public init(title: String, detail: String) {
        self.title = title
        self.detail = detail
    }

    public init(_ event: CelebrationEvent, now: Date, formatter: DisplayFormatter = DisplayFormatter()) {
        let lab = event.provider.lab
        let name = event.part.map { "\(lab) · \($0)" } ?? lab
        let end = event.window.map { formatter.near($0.end, now: now) }
        let full = end.map { "Full until \($0)" } ?? "Full again"
        let back = event.returned >= 0.01 ? DisplayFormatter.percent(event.returned) + " back" : nil
        func early() -> String? { event.ahead >= 60 ? DisplayFormatter.duration(event.ahead) + " early" : nil }
        func line(_ parts: String?...) -> String { parts.compactMap { $0 }.joined(separator: " · ") }
        if event.early, event.kind != .surpriseReset {
            title = "\(name) · early reset"
            detail = line(early(), back)
            if detail.isEmpty { detail = full }
            return
        }
        switch event.kind {
        case .modelLaunch, .usageBoost, .feature:
            title = event.title
            detail = event.update?.subtitle ?? lab
        case .shortReset:
            title = event.window?.kind == .fiveHours ? "\(lab) · 5 hours back" : "\(name) is back"
            detail = full
        case .weeklyReset:
            title = "\(name) · new week"
            let unused = 1 - event.usedBefore
            detail = line(full, unused >= 0.05 ? DisplayFormatter.percent(unused) + " went unused" : nil)
        case .monthlyReset:
            title = "\(name) · new month"
            detail = full
        case .bankedReset:
            title = "\(lab) · manual reset used"
            let left = event.creditsLeft.map { $0 == 0 ? "That was the last one" : "\($0) left" }
            detail = line(left, back, full)
        case .surpriseReset:
            switch (event.provider, event.post) {
            case (.codex, .some): title = "Tibo pressed the button"
            case (.codex, .none): title = "Codex · surprise reset"
            default: title = "\(lab) · \(event.post == nil ? "surprise reset" : "reset for everyone")"
            }
            detail = line(event.provider == .codex && event.post != nil ? "Codex is full again" : nil, early(), back)
            if detail.isEmpty { detail = full }
        case .out:
            title = "\(name) is out"
            detail = event.window.map {
                "Back \(formatter.near($0.end, now: now)), in \(DisplayFormatter.duration($0.end.timeIntervalSince(now)))"
            } ?? "No reset time known"
        case .overPace:
            title = "\(name) is \(event.far ? "far over" : "over") pace"
            let gone = event.elapsed.map { "\(DisplayFormatter.percent(event.usedBefore)) used, \(DisplayFormatter.percent($0)) of the time gone" }
            detail = line(gone, event.runout.map { "Out \(formatter.near($0, now: now)) at this rate" })
            if detail.isEmpty { detail = "Using it faster than it comes back" }
        }
    }
}

extension ProviderKind {
    /// What people call it.
    public var lab: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .copilot: "GitHub Copilot"
        case .antigravity: "Antigravity"
        case .grok: "SuperGrok"
        case .muse: "Muse"
        case .fixture: "Demo"
        }
    }
}

/// Which crossings of the pace lines are still to be told for one limit: once for going over, and once more if it goes on to be
/// far over. Going back under pace starts it afresh.
public struct PaceArming: Sendable, Equatable {
    var over: Bool
    var far: Bool

    /// Where a limit already is when RingBar first looks is not news.
    init(_ status: PaceStatus?) {
        far = status != .farOver
        over = far && status != .over
    }

    /// Takes the next reading, and says whether it crossed a line that was still to be told.
    mutating func crosses(_ status: PaceStatus, deltaPoints: Double) -> Bool {
        switch status {
        case .farOver:
            defer { (over, far) = (false, false) }
            return over || far
        case .over:
            defer { over = false }
            return over
        case .onPace where deltaPoints > -1: break
        case .under, .burn, .onPace: (over, far) = (true, true)
        }
        return false
    }
}

/// Watches readings go by and says when something worth celebrating happened. One reading only sets the scene; it takes
/// two to see a change.
public struct CelebrationDetector: Sendable {
    struct Memory: Sendable {
        var mark: ResetLog.Mark
        /// Nil when whether it was already over pace isn't known.
        var pace: PaceArming?
        var outArmed: Bool
    }

    struct Held: Sendable {
        var reset: ResetEvent
        var quota: QuotaInsight
        var until: Date
    }

    /// Nothing left, once rounded for display.
    static let empty = 0.995
    /// A reset during the night is still news in the morning. Later it is only history.
    static let newsworthy: TimeInterval = 12 * 3_600
    /// A 5-hour window is worth a word only while it is new, and only when a good part of it had been used.
    static let shortNews: TimeInterval = 1_800
    static let shortUse = 0.25
    /// How long an early reset waits for a fresh count of manual resets, which tells a spent one from a gift.
    public static let patience: TimeInterval = 90

    private var memory: [String: Memory] = [:]
    private var credits: [String: [CreditMark]] = [:]
    private var counted: [String: Date] = [:]
    private var held: [String: Held] = [:]
    private var quietUntil: [String: Date] = [:]

    public init() {}

    /// Early resets that wait for a count of manual resets. Ask for a refresh, then call `settle`.
    public var isWaiting: Bool { !held.isEmpty }

    /// Starts from the last recorded readings, so a reset that happened while RingBar wasn't running is still noticed.
    public mutating func seed(_ marks: [String: ResetLog.Mark], credits: [String: [CreditMark]] = [:], pace: [String: PaceArming] = [:]) {
        for (id, mark) in marks where memory[id] == nil {
            memory[id] = Memory(mark: mark, pace: pace[id], outArmed: mark.used < Self.empty)
        }
        self.credits.merge(credits) { mine, _ in mine }
    }

    /// RingBar spent a manual reset itself and has said so. Don't announce its effect a second time.
    public mutating func suppressReset(for id: String, until: Date) {
        quietUntil[id] = until
        held[id] = nil
    }

    public mutating func forgetBaselines() {
        memory = [:]
        held = [:]
    }

    public mutating func events(for quotas: [QuotaInsight], now: Date) -> [CelebrationEvent] {
        for q in quotas { count(q, now: now) }
        var found: [CelebrationEvent] = []
        for q in quotas {
            guard q.confirmed, !q.state.provisional, let window = q.window, let snapshot = q.state.snapshot, let stamp = snapshot.observedAt else { continue }
            let mark = ResetLog.Mark(at: stamp, used: q.used, window: window, plan: snapshot.plan)
            let fresh = PaceArming(q.state.pace?.status)
            guard var m = memory[q.id] else {
                memory[q.id] = Memory(mark: mark, pace: fresh, outArmed: mark.used < Self.empty)
                continue
            }
            // A source that lags behind another one must not look like a change.
            guard mark.at >= m.mark.at else { continue }
            let before = m.mark
            m.mark = mark
            if ResetLog.isAnotherPlan(before, mark) {
                // Another plan is another allowance: start from here, including whether it is already over pace.
                memory[q.id] = Memory(mark: mark, pace: fresh, outArmed: mark.used < Self.empty)
                continue
            }
            if let reset = ResetLog.event(q.id, provider: q.state.provider, from: before, to: mark) {
                m.pace = fresh
                m.outArmed = mark.used < Self.empty
                memory[q.id] = m
                if let event = celebrate(reset, q, now: now) { found.append(event) }
                continue
            }
            if mark.used >= Self.empty {
                if m.outArmed { found.append(event(.out, q, at: stamp)) }
                m.outArmed = false
            } else if mark.used < Self.empty - 0.02 { m.outArmed = true }
            if !q.short, let pace = q.state.pace {
                var arming = m.pace ?? fresh
                if arming.crosses(pace.status, deltaPoints: pace.deltaPoints), mark.used < Self.empty {
                    var event = event(.overPace, q, at: stamp)
                    event.far = pace.status == .farOver
                    found.append(event)
                }
                m.pace = arming
            }
            memory[q.id] = m
        }
        return Self.best(found + settle(now: now))
    }

    /// Decides the early resets that have waited long enough, or whose manual resets have been counted since.
    public mutating func settle(now: Date) -> [CelebrationEvent] {
        var done: [CelebrationEvent] = []
        for (account, wait) in held where isCounted(account, since: wait.reset) || wait.until <= now {
            held[account] = nil
            if let event = decided(wait.reset, wait.quota) { done.append(event) }
        }
        return Self.best(done)
    }

    private func isCounted(_ account: String, since reset: ResetEvent) -> Bool {
        (counted[account] ?? .distantPast) >= reset.after.addingTimeInterval(-ResetLog.countSlack(from: reset.before, to: reset.after))
    }

    /// A credit fewer: someone spent it. As many as before: a gift. Not counted: just early.
    private mutating func decided(_ reset: ResetEvent, _ q: QuotaInsight) -> CelebrationEvent? {
        let checked = reset.checked(against: credits[q.account] ?? [])
        if checked.cause == .credit {
            // Its credit is accounted for and can't explain the next one.
            credits[q.account] = credits[q.account]?.suffix(1)
            return CelebrationEvent(checked, kind: .bankedReset, quota: q)
        }
        return checked.creditsKnown ? CelebrationEvent(checked, kind: .surpriseReset, quota: q) : plain(checked, q)
    }

    private func plain(_ reset: ResetEvent, _ q: QuotaInsight) -> CelebrationEvent? {
        guard reset.window.duration <= 86_400 else {
            return CelebrationEvent(reset, kind: reset.window.kind == .month ? .monthlyReset : .weeklyReset, quota: q)
        }
        return reset.usedBefore >= Self.shortUse ? CelebrationEvent(reset, kind: .shortReset, quota: q) : nil
    }

    private mutating func count(_ q: QuotaInsight, now: Date) {
        guard let balance = q.manualResets, balance.checkedAt <= now.addingTimeInterval(60),
              balance.checkedAt > counted[q.account] ?? .distantPast else { return }
        counted[q.account] = balance.checkedAt
        credits[q.account] = CreditMark.log((credits[q.account] ?? []) + [balance.mark]).suffix(12)
    }

    private mutating func celebrate(_ reset: ResetEvent, _ q: QuotaInsight, now: Date) -> CelebrationEvent? {
        guard (quietUntil[q.account] ?? .distantPast) <= now else { return nil }
        let age = now.timeIntervalSince(reset.at)
        guard age <= Self.newsworthy else { return nil }
        if reset.early {
            // Where people can spend a reset themselves, only an account whose resets are counted can tell the difference.
            guard q.state.provider.hasManualResets else { return CelebrationEvent(reset, kind: .surpriseReset, quota: q) }
            guard credits[q.account] != nil, !isCounted(q.account, since: reset) else { return decided(reset, q) }
            if let waiting = held[q.account], waiting.reset.window.duration >= reset.window.duration { return nil }
            held[q.account] = Held(reset: reset, quota: q, until: now.addingTimeInterval(Self.patience))
            return nil
        }
        return reset.window.duration <= 86_400 && age > Self.shortNews ? nil : plain(reset, q)
    }

    private func event(_ kind: CelebrationKind, _ q: QuotaInsight, at: Date) -> CelebrationEvent {
        CelebrationEvent(kind: kind, quotaID: q.id, subscriptionID: q.account, provider: q.state.provider, part: q.part, at: at,
                         window: q.window, usedBefore: q.used, usedAfter: q.used, runout: q.runout)
    }

    /// One per account, the rarest and longest first: a surprise that restarts the week and the 5 hours is one surprise, and a
    /// storm over one limit is told rather than the rain over another.
    static func best(_ events: [CelebrationEvent]) -> [CelebrationEvent] {
        func before(_ a: CelebrationEvent, _ b: CelebrationEvent) -> Bool {
            if a.rank != b.rank { return a.rank < b.rank }
            let x = a.window?.duration ?? 0, y = b.window?.duration ?? 0
            return x != y ? x > y : a.quotaID < b.quotaID
        }
        var seen: Set<String> = []
        return events.sorted(by: before).filter { seen.insert($0.subscriptionID).inserted }
    }
}

/// Celebrations that wait their turn, or wait for someone to be there to see them.
public struct CelebrationQueue: Sendable {
    /// More than this in a row is a show, not a signal.
    static let most = 3
    /// How long one waits for a locked, sleeping or presenting Mac.
    static let patience: TimeInterval = 12 * 3_600

    private var waiting: [CelebrationEvent] = []

    public init() {}

    public var isEmpty: Bool { waiting.isEmpty }

    /// Drops what is no longer news.
    public mutating func prune(now: Date) {
        waiting.removeAll { $0.update?.visible(at: now) == false || now.timeIntervalSince($0.at) > ($0.short ? CelebrationDetector.shortNews : Self.patience) }
    }

    public mutating func add(_ events: [CelebrationEvent], now: Date) {
        for event in events {
            // A later word about the same limit replaces the earlier one: "out" is moot once it was reset.
            waiting.removeAll { $0.quotaID == event.quotaID }
            waiting.append(event)
        }
        prune(now: now)
        waiting = waiting.enumerated().sorted { a, b in
            a.element.rank != b.element.rank ? a.element.rank < b.element.rank : a.offset < b.offset
        }.map(\.element)
        if waiting.count > Self.most { waiting.removeLast(waiting.count - Self.most) }
    }

    public mutating func next(now: Date) -> CelebrationEvent? {
        prune(now: now)
        return waiting.isEmpty ? nil : waiting.removeFirst()
    }
}

public struct CelebrationGate: Sendable {
    public enum Admission: Sendable, Equatable {
        case play(Int)
        case replace(Int)
        case skip
    }

    public static let maxPlay: TimeInterval = 30
    private var current: (id: Int, startedAt: TimeInterval)?
    private var lastID = 0

    public init() {}

    /// Whether a scene is on. One that never reported its end doesn't count.
    public func isBusy(at time: TimeInterval) -> Bool { current.map { time - $0.startedAt < Self.maxPlay } ?? false }

    public mutating func begin(at time: TimeInterval) -> Admission {
        if let current, time - current.startedAt < Self.maxPlay { return .skip }
        let stuck = current != nil
        lastID += 1
        current = (lastID, time)
        return stuck ? .replace(lastID) : .play(lastID)
    }

    public mutating func end(_ id: Int) {
        if current?.id == id { current = nil }
    }
}

extension CelebrationEvent {
    /// Made-up moments for the previews, one for every scene.
    public static func samples(now: Date) -> [CelebrationEvent] {
        let hour: TimeInterval = 3_600, day = 86_400.0
        func sample(_ kind: CelebrationKind, _ provider: ProviderKind, length: TimeInterval = 7 * 86_400, in left: TimeInterval? = nil, until: Date? = nil,
                    used: Double = 0.78, ahead: TimeInterval = 0, credits: Int? = nil, runout: TimeInterval? = nil, post: Bool = false, far: Bool = false) -> CelebrationEvent {
            let end = until ?? now.addingTimeInterval(left ?? length)
            let news = post ? URL(string: "https://tokenusage.dev/resets").map { ResetPost(id: "sample", provider: provider, url: $0, postedAt: now, kind: .automatic) } : nil
            return CelebrationEvent(kind: kind, quotaID: provider.rawValue, subscriptionID: provider.rawValue, provider: provider, at: now,
                                    window: .fixed(end: end, length: length), usedBefore: used, usedAfter: kind.isReset ? 0 : used, ahead: ahead,
                                    creditsLeft: credits, post: news, runout: runout.map { now.addingTimeInterval($0) }, far: far)
        }
        // Copilot's month is the calendar's, in Greenwich.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let next = calendar.dateInterval(of: .month, for: now)?.end ?? now, after = calendar.date(byAdding: .month, value: 1, to: next) ?? next
        return [
            sample(.surpriseReset, .codex, used: 0.64, ahead: 2 * day + 4 * hour, post: true),
            sample(.bankedReset, .codex, used: 0.97, ahead: 3 * day, credits: 2),
            sample(.weeklyReset, .codex),
            sample(.out, .codex, in: 2 * day + 5 * hour, used: 1),
            sample(.overPace, .codex, in: 4 * day, used: 0.55, runout: 2.4 * day),
            sample(.overPace, .codex, in: 4.5 * day, used: 0.81, runout: 0.6 * day, far: true),
            sample(.surpriseReset, .claude, used: 0.71, ahead: day + 6 * hour),
            sample(.bankedReset, .claude, in: 2 * day, used: 0.95, ahead: 2 * day, credits: 1),
            sample(.weeklyReset, .claude, used: 0.93),
            sample(.shortReset, .claude, length: 5 * hour, used: 0.88),
            sample(.out, .claude, in: day + 3 * hour, used: 1),
            sample(.overPace, .claude, in: 4 * day, used: 0.56, runout: 2.4 * day),
            sample(.overPace, .claude, in: 4.5 * day, used: 0.84, runout: 0.5 * day, far: true),
            sample(.monthlyReset, .copilot, length: after.timeIntervalSince(next), until: after, used: 1),
            sample(.out, .copilot, length: 30 * day, until: next, used: 1),
            sample(.overPace, .copilot, length: 30 * day, in: 18 * day, used: 0.52, runout: 11 * day),
            sample(.overPace, .copilot, length: 30 * day, in: 20 * day, used: 0.79, runout: 2.7 * day, far: true),
            sample(.weeklyReset, .antigravity, used: 0.31),
            sample(.bankedReset, .antigravity, in: 3 * day, used: 0.86, ahead: 3 * day, credits: 0),
            sample(.out, .antigravity, in: 3 * day, used: 1),
            sample(.overPace, .antigravity, in: 4 * day, used: 0.57, runout: 2.3 * day),
            sample(.overPace, .antigravity, in: 5 * day, used: 0.74, runout: 0.7 * day, far: true),
            sample(.weeklyReset, .grok, used: 0.52),
            sample(.out, .grok, in: 2 * day, used: 1),
            sample(.overPace, .grok, in: 4 * day, used: 0.58, runout: 2.2 * day),
            sample(.overPace, .grok, in: 4.5 * day, used: 0.86, runout: 0.4 * day, far: true),
        ] + LabUpdate.samples(now: now).map { CelebrationEvent(update: $0, at: now) }
    }
}
