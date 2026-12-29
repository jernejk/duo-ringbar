import Foundation
import Observation
import RingBarCore

public enum DashboardPage: String, CaseIterable, Sendable {
    case overview = "Overview", limits = "Limits", burn = "Burn", pace = "Pace", resets = "Resets", cost = "Cost",
         tokens = "Tokens", history = "History", settings = "Settings"
    /// The sidebar from top to bottom. ⌘1 to ⌘8 open these.
    static let monitor: [Self] = [.overview, .limits, .burn, .pace, .resets]
    static let usage: [Self] = [.tokens, .cost, .history]
    public static let listed = monitor + usage
    var symbol: String {
        switch self {
        case .overview: "rectangle.grid.1x2"
        case .limits: "gauge.with.dots.needle.50percent"
        case .burn: "flame"
        case .pace: "waveform.path.ecg"
        case .resets: "arrow.counterclockwise.circle"
        case .cost: "dollarsign.circle"
        case .tokens: "square.stack.3d.up"
        case .history: "clock.arrow.circlepath"
        case .settings: "gearshape"
        }
    }
}

public enum DashboardRange: String, CaseIterable, Hashable, Sendable {
    case day = "24 h", week = "7 d", month = "30 d", quarter = "90 d", all = "All"
    var days: Int? {
        switch self { case .day: 1; case .week: 7; case .month: 30; case .quarter: 90; case .all: nil }
    }
    var resolution: Double {
        switch self { case .day: 300; case .week: 900; case .month: 3600; case .quarter: 10800; case .all: 21600 }
    }
}

struct ModelTotal: Identifiable {
    let model: String
    let provider: String
    var id: [String] { [provider, model] }
    var input: Int64 = 0, output: Int64 = 0, read: Int64 = 0, write: Int64 = 0, calls: Int64 = 0
    var value = 0.0
    var unpriced = false
}

@Observable @MainActor
public final class DashboardModel {
    public var page: DashboardPage = .overview
    public var onSave: ((RingBarConfig) -> String?)?
    public var onRefresh: (() -> Void)?
    /// Opens the sign-in of the subscription with this id.
    public var onSignIn: ((String) -> Void)?
    /// Plays a made-up celebration with the given effect.
    public var onPreview: ((CelebrationEvent, String) -> Void)?
    /// Whether macOS opens RingBar at login. macOS keeps this one, not the config. nil when this copy can't be opened that way.
    public var opensAtLogin: Bool?
    /// Changes it and returns what the user has to know or do, if anything.
    public var onOpenAtLogin: ((Bool) -> String?)?
    /// Asks macOS how it stands. It can change in System Settings too.
    public var onReadLogin: (() -> Bool?)?
    /// What the last change ended with, until macOS reports a new state.
    private(set) var loginProblem: String?
    /// Why the last star could not be saved.
    var starProblem: String?
    public var scope: ScopeFilter {
        didSet {
            quotaMemo = nil
            if scope != oldValue { selected = nil; providerFilter = nil; accountFilter = nil; ready = false }
        }
    }
    public var selected: String?
    public internal(set) var accountFilter: String?
    var providerFilter: String?
    var weeklyOnly = true
    var needsAttention = false
    var showResets = true

    func openAtLogin(_ on: Bool) {
        loginProblem = nil
        let problem = onOpenAtLogin?(on)
        readLogin()
        loginProblem = problem
    }

    public func readLogin() {
        guard let onReadLogin else { return }
        let now = onReadLogin()
        guard now != opensAtLogin else { return }
        opensAtLogin = now
        loginProblem = nil
    }

    /// The limits of the current scope, most urgent first. In Starred, only the followed ones.
    var quotas: [QuotaInsight] {
        // Touch what the list depends on, so a view that reads the memo still updates when one of them changes.
        _ = (states.isEmpty, config.version, now, scope)
        if let quotaMemo { return quotaMemo }
        let result = quotas(in: scope)
        quotaMemo = result
        return result
    }
    private func quotas(in scope: ScopeFilter) -> [QuotaInsight] {
        let all = QuotaInsight.expand(cards(in: scope), config: config, now: now).sorted(by: QuotaInsight.urgent)
        return scope == .starred ? all.filter(config.follows) : all
    }
    @ObservationIgnored private var quotaMemo: [QuotaInsight]?

    /// Every limit of every enabled subscription, for choosing stars.
    var allQuotas: [QuotaInsight] {
        let everything = config.enabledRings.flatMap { Attention.ringStates($0, states: states, config: config, now: now) }
        return QuotaInsight.expand(everything, config: config, now: now)
    }

    func toggleStar(_ quota: QuotaInsight) {
        apply(config.starring(quota.id, !config.follows(quota), among: allQuotas))
    }

    /// Back to the default: every weekly or longer headline limit.
    func resetStars() {
        var next = config
        next.insights.starred = nil
        apply(next)
    }

    private func apply(_ next: RingBarConfig) {
        if history is FixtureHistory {
            if config.insights.starred != next.insights.starred { historyChanged() }
            config = next
            configVersion += 1
        } else {
            starProblem = onSave?(next)
        }
    }

    /// Opens one limit's detail, or all limits of a subscription whose headline isn't a limit of its own.
    public func reveal(_ id: String) {
        if !quotas.contains(where: { $0.id == id || $0.account == id }) { scope = .unified }
        page = .burn
        let exact = quotas.contains { $0.id == id }
        selected = exact ? id : nil
        accountFilter = exact ? nil : id
    }
    // MARK: The way back

    struct Place: Hashable {
        var page: DashboardPage, scope: ScopeFilter, selected: String?, account: String?
    }
    var place: Place { Place(page: page, scope: scope, selected: selected, account: accountFilter) }
    /// Where someone has been, oldest first.
    private(set) var trail: [Place] = []
    private var returning = false
    /// How far each place was scrolled down.
    @ObservationIgnored var offsets: [Place: Double] = [:]
    /// Where to scroll to once the place we return to is on screen.
    @ObservationIgnored private var returnOffset: Double?

    /// The view reports every change of place, whoever made it.
    func left(_ old: Place) {
        if returning { returning = false; return }
        trail = trail.suffix(49) + [old]
        returnOffset = nil
    }
    public var canGoBack: Bool { trail.contains { past in reachable(past).map { $0 != place } ?? false } || wayOut != place }

    /// Back to where someone came from, or from one limit to all of them when it was opened directly.
    public func goBack() {
        while let last = trail.popLast() {
            if let target = reachable(last), target != place { return go(to: target, offset: offsets[last]) }
        }
        if wayOut != place { go(to: wayOut, offset: nil) }
    }

    /// All limits, from the detail of one.
    private var wayOut: Place { page == .burn ? Place(page: page, scope: scope, selected: nil, account: nil) : place }

    /// Where a past place is now. A limit that left the profile since, say with its star, is shown among all of them. One that
    /// is gone altogether is nowhere to go back to.
    private func reachable(_ past: Place) -> Place? {
        let selectionMatters = past.page == .burn || past.page == .pace || past.page == .history
        guard (selectionMatters && past.selected != nil) || ((selectionMatters || past.page == .limits) && past.account != nil) else { return past }
        func has(_ scope: ScopeFilter) -> Bool {
            quotas(in: scope).contains { q in
                (selectionMatters ? past.selected : nil).map { $0 == q.id } ?? (q.account == past.account)
            }
        }
        if has(past.scope) { return past }
        guard has(.unified) else { return nil }
        var target = past
        target.scope = .unified
        return target
    }

    private func go(to target: Place, offset: Double?) {
        returning = true
        returnOffset = offset
        scope = target.scope
        page = target.page
        selected = target.selected
        accountFilter = target.account
    }
    func takeReturnOffset() -> Double {
        defer { returnOffset = nil }
        return returnOffset ?? 0
    }

    /// The most urgent limit in view, for exercises and previews.
    public var firstLimit: String? { quotas.first?.id }

    /// A direct link from the tray may target an entire account (Antigravity) instead of
    /// one limit. The Burn shortcut always returns to the whole profile in either case.
    public func open(_ next: DashboardPage) {
        if next == .burn || (page == .burn && next != .pace) {
            selected = nil
            accountFilter = nil
        }
        page = next
    }

    var resets: [QuotaInsight] { quotas.filter(\.confirmed).sorted { ($0.window?.end ?? .distantFuture) < ($1.window?.end ?? .distantFuture) } }
    var visibleQuotas: [QuotaInsight] {
        quotas.filter { q in
            if let selected { return q.id == selected }
            if let accountFilter, q.account != accountFilter { return false }
            return scope == .starred || !weeklyOnly || !q.short
        }
    }
    func inspect(_ quota: QuotaInsight) {
        // A limit outside the current profile can still be asked for, such as a 5-hour window next to the starred weeks.
        if !quotas.contains(where: { $0.id == quota.id }) { scope = .unified }
        selected = quota.id
        accountFilter = nil
        page = .burn
    }
    func label(_ id: String) -> String {
        if let report = config.reports.first(where: { $0.id == id }) { return report.label }
        if let sub = subscriptions.first(where: { $0.id == id }) { return sub.label }
        if let detail = quotas.first(where: { $0.id == id }) { return detail.state.label }
        return id
    }
    public var range: DashboardRange = .week {
        didSet { if range != oldValue { ready = false } }
    }
    private(set) var history: any HistoryReading
    var states: [SubscriptionState] { didSet { quotaMemo = nil } }
    var configVersion = 0
    var analysisBuckets: [TokenBucket] {
        guard page == .cost || page == .tokens, let providerFilter else { return buckets }
        return buckets.filter { $0.account == providerFilter }
    }
    var config: RingBarConfig { didSet { quotaMemo = nil } }
    private(set) var price: (TokenBucket) -> Double?
    var now: Date { didSet { quotaMemo = nil } }
    var from: Date
    var coverage = HistoryCoverage()
    var points: [UsagePoint] = [] {
        didSet { pointsByLimit = Dictionary(grouping: points, by: \.subscriptionID) }
    }
    private(set) var pointsByLimit: [String: [UsagePoint]] = [:]
    var recordedTotals: [String: Double]?
    var needsRawTotals: Bool { page == .cost && sampleResolution > 300 }
    // Keep short-lived readings available even if a later sample in a display interval went stale.
    var sampleResolution: TimeInterval {
        switch range { case .day, .week, .month: 300; case .quarter: 900; case .all: 3600 }
    }
    var currentResolution: TimeInterval = 3600
    var currentPoints: [String: [UsagePoint]] = [:]
    var buckets: [TokenBucket] = []
    var values: [TokenBucket: Double] = [:]
    var outcomes: [WindowOutcome] = []
    /// Recorded resets since `resetsFrom`, newest first, each with its announcement when there was one.
    var resetLog: [ResetEvent] { ResetLog.explain(recordedResets, with: news) }
    private var recordedResets: [ResetEvent] = []
    /// Resets are days apart, so their page never shows less than a month.
    var resetsFrom: Date
    /// Public reset announcements, newest first.
    public var news: [ResetPost] = []
    public var signal: ResetSignal?
    public var labUpdates: [LabUpdate] = []
    var models: [ModelTotal] = []
    var error: String?
    var ready = false
    private(set) var loading = false
    public var refreshing = false
    public private(set) var historyRevision = 0
    public func historyChanged() { historyRevision &+= 1 }
    public init(history: any HistoryReading, states: [SubscriptionState], config: RingBarConfig, now: Date,
                scope: ScopeFilter = .personal, price: @escaping (TokenBucket) -> Double?) {
        self.history = history
        self.states = states
        self.config = config
        self.now = now
        self.from = now
        self.resetsFrom = now
        self.scope = scope
        self.price = price
    }

    /// Points an open dashboard at a reloaded config's history file and prices, then reloads what it shows.
    public func rebind(history: any HistoryReading, price: @escaping (TokenBucket) -> Double?, config: RingBarConfig) {
        self.history = history
        self.price = price
        self.config = config
        configVersion += 1
        selected = nil
        providerFilter = nil
        accountFilter = nil
        ready = false
        loadedQuery = nil
        Task { await load() }
    }

    func advance(to date: Date) {
        let sources = config.enabledRings.flatMap(\.subscriptions)
        states = states.compactMap { state in
            guard let sub = sources.first(where: { $0.id == state.id }) else { return nil }
            var next = StateBuilder.build(sub, snapshot: state.snapshot, hold: state.hold, lastError: state.lastError, config: config, now: date)
            next.provisional = state.provisional
            return next
        }
        now = date
    }

    public func update(states: [SubscriptionState], config: RingBarConfig, now: Date) {
        if self.config.insights.starred != config.insights.starred { historyChanged() }
        if self.config != config { configVersion += 1 }
        self.states = states
        self.config = config
        self.now = now
    }

    var subscriptions: [SubscriptionConfig] {
        config.visibleRings(scope).flatMap(\.orderedSubscriptions)
    }
    var cards: [SubscriptionState] { cards(in: scope) }
    private func cards(in scope: ScopeFilter) -> [SubscriptionState] {
        config.visibleRings(scope)
            .flatMap { Attention.ringStates($0, states: states, config: config, now: now) }
            .sorted { Attention.score($0) > Attention.score($1) }
    }
    var days: Double { now.timeIntervalSince(from) / 86400 }
    /// The subscription a token bucket belongs to, among subscriptions of the scope the bucket was collected under:
    /// its account when that is a subscription id, else the only one with the bucket's provider. Nil when it can't be
    /// told apart, so Personal tokens are never charged to a Work plan in Unified.
    func subscriptionID(for bucket: TokenBucket) -> String? {
        let candidates = config.visibleRings(bucket.scope == .work ? .work : .personal).flatMap(\.orderedSubscriptions)
            .filter { $0.provider.rawValue == bucket.provider }
        if candidates.contains(where: { $0.id == bucket.account }) { return bucket.account }
        return candidates.count == 1 ? candidates[0].id : nil
    }
    var rateStore = RateStore.shared
    var currency: DisplayMoney { DisplayMoney(config.insights, rates: rateStore.rates) }
    var noLogs: [String] { subscriptions.filter { coverage.tokensSince[$0.provider.rawValue] == nil }.map(\.label) }
    /// Whether history recorded under a quota id belongs on screen. In Starred, limits that are known and not followed
    /// are left out; one that has no reading right now keeps its history.
    private func followed() -> (String) -> Bool {
        let all = allQuotas
        // Antigravity's headline is one of its own model groups, so its line would be drawn twice.
        let doubled = Set(all.map(\.account)).subtracting(all.map(\.id))
        guard scope == .starred else { return { !doubled.contains($0) } }
        if let starred = config.insights.starred { return Set(starred).contains }
        let hidden = doubled.union(all.filter { !config.follows($0) }.map(\.id))
        return { !hidden.contains($0) && !$0.hasSuffix("-5h") }
    }

    private var generation = 0
    private var loadedQuery: (ScopeFilter, DashboardRange)?

    /// Loads the selected scope and range. A refresh of what's already shown (a new reading, a config reload) keeps the
    /// current content on screen until the new data arrives; only a new scope or range shows the spinner.
    public func load() async {
        let filter = scope, period = range, now = self.now
        generation += 1
        let mine = generation
        loading = true
        defer { if mine == generation { loading = false } }
        // What's on screen is this query's data exactly when it was the last one to load (data is only replaced on
        // success), so coming back to it after a cancelled detour shows it at once.
        ready = loadedQuery.map { $0 == (filter, period) } ?? false
        error = nil
        do {
            let c = try await history.coverage(filter)
            try Task.checkCancellation()
            guard mine == generation else { return }
            let first = (Array(c.usageSince.values) + c.tokensSince.values).min() ?? now
            let start = period.days.map { now.addingTimeInterval(-86400 * Double($0)) } ?? min(first, now)
            let sampleStep = sampleResolution
            let rawTotals = needsRawTotals
            async let samples = history.usage(filter, from: start, to: now, resolution: sampleStep)
            async let tokens = history.tokens(filter, from: start, to: now, granularity: period == .day ? .hour : .day)
            let limit = max(8, Int(ceil(now.timeIntervalSince(start) / 18000)) + 1)
            async let windows = history.windowOutcomes(filter, limit: limit, now: now)
            let resetStart = min(start, now.addingTimeInterval(-30 * 86400))
            async let log = history.resets(filter, from: resetStart, to: now.addingTimeInterval(1))
            let (p, recorded, w, events) = try await (samples, tokens, windows, log)
            try Task.checkCancellation()
            guard mine == generation else { return }
            let totalsByPlan = rawTotals
                ? try await TheoreticalSpend.totals(history: history, scope: filter, from: start, to: now) : nil
            let oldestWindow = quotas.compactMap { $0.window?.start }.min() ?? start
            let resolution: TimeInterval = 300
            let extra = oldestWindow < start || sampleStep > resolution
            let sparkData = extra ? try await history.usage(filter, from: oldestWindow, to: now, resolution: resolution) : p
            guard !Task.isCancelled, mine == generation, filter == scope, period == range else { return }
            let follows = followed()
            let everyone = filter != .starred || config.insights.starred == nil
            let b = everyone ? recorded : recorded.filter { subscriptionID(for: $0).map(config.followsAccount) == true }
            from = start
            coverage = c
            points = p.filter { follows($0.subscriptionID) }
            recordedTotals = totalsByPlan
            currentResolution = resolution
            currentPoints = Dictionary(grouping: sparkData, by: \.subscriptionID)
            buckets = b
            resetsFrom = max(resetStart, c.usageSince.values.min() ?? resetStart)
            recordedResets = events.filter { follows($0.quotaID) }
            outcomes = w.filter { $0.windowEnd > start && $0.windowStart < now && follows($0.subscriptionID) }
            var prices: [TokenBucket: Double] = [:]
            var totals: [[String]: ModelTotal] = [:]
            for bucket in b {
                let key = [bucket.provider, bucket.model]
                var t = totals[key] ?? ModelTotal(model: bucket.model, provider: bucket.provider)
                t.input += bucket.input
                t.output += bucket.output
                t.read += bucket.cacheRead
                t.write += bucket.cacheWrite
                t.calls += bucket.requests
                if let cost = price(bucket) {
                    t.value += cost
                    prices[bucket] = cost
                } else { t.unpriced = true }
                totals[key] = t
            }
            values = prices
            // Zero-token rows (Claude Code's synthetic messages in older history) aren't models anyone used.
            models = totals.values.filter { $0.input + $0.output + $0.read + $0.write > 0 }
                .sorted { ($0.value, $0.model) > ($1.value, $1.model) }
            loadedQuery = (filter, period)
            ready = true
        } catch {
            guard !Task.isCancelled, mine == generation, filter == scope, period == range else { return }
            self.error = error.localizedDescription
        }
    }
}
