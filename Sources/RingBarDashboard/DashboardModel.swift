import Foundation
import Observation
import RingBarCore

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
    public var scope: ScopeFilter
    public var range: DashboardRange = .month
    let history: any HistoryReading
    let states: [SubscriptionState]
    let config: RingBarConfig
    let price: (TokenBucket) -> Double?
    let now: Date
    var from: Date
    var coverage = HistoryCoverage()
    var points: [UsagePoint] = []
    var currentPoints: [String: [UsagePoint]] = [:]
    var buckets: [TokenBucket] = []
    var outcomes: [WindowOutcome] = []
    var models: [ModelTotal] = []
    var error: String?
    var ready = false
    public init(history: any HistoryReading, states: [SubscriptionState], config: RingBarConfig, now: Date,
                scope: ScopeFilter = .personal, price: @escaping (TokenBucket) -> Double?) {
        self.history = history
        self.states = states
        self.config = config
        self.now = now
        self.from = now
        self.scope = scope
        self.price = price
    }

    var subscriptions: [SubscriptionConfig] {
        config.rings.filter { $0.enabled && scope.includes($0.scope) }.flatMap(\.orderedSubscriptions)
    }
    var cards: [SubscriptionState] {
        Attention.menuOrder(config.rings.filter { $0.enabled && scope.includes($0.scope) }
            .flatMap { Attention.ringStates($0, states: states, config: config, now: now) })
    }
    var days: Double { now.timeIntervalSince(from) / 86400 }
    var pricedSubscriptions: [SubscriptionConfig] {
        subscriptions.filter { $0.monthlyPrice != nil && coverage.tokensSince[$0.provider.rawValue].map { $0 < now } == true }
    }
    var planCost: Double { pricedSubscriptions.compactMap(\.monthlyPrice).reduce(0, +) * days / 30.44 }
    var comparableValue: Double {
        let ids = Set(pricedSubscriptions.map(\.id))
        return buckets.filter { ids.contains($0.account) }.compactMap(price).reduce(0, +)
    }
    var noLogs: [String] { subscriptions.filter { coverage.tokensSince[$0.provider.rawValue] == nil }.map(\.label) }
    public func load() async {
        let filter = scope, period = range
        ready = false
        error = nil
        do {
            let c = try await history.coverage(filter)
            let first = (Array(c.usageSince.values) + c.tokensSince.values).min() ?? now
            let start = period.days.map { now.addingTimeInterval(-86400 * Double($0)) } ?? min(first, now)
            async let samples = history.usage(filter, from: start, to: now, resolution: period.resolution)
            async let tokens = history.tokens(filter, from: start, to: now, granularity: period == .day ? .hour : .day)
            let limit = max(8, Int(ceil(now.timeIntervalSince(start) / 86400)) + 1)
            async let windows = history.windowOutcomes(filter, limit: limit, now: now)
            let (p, b, w) = try await (samples, tokens, windows)
            let oldestWindow = cards.compactMap { $0.snapshot?.window?.start }.min() ?? start
            let sparkData = oldestWindow < start ? try await history.usage(filter, from: oldestWindow, to: now, resolution: 3600) : p
            guard !Task.isCancelled, filter == scope, period == range else { return }
            from = start
            coverage = c
            points = p
            currentPoints = Dictionary(grouping: sparkData, by: \.subscriptionID)
            buckets = b
            outcomes = w.filter { $0.windowEnd > start && $0.windowStart < now }
            var totals: [[String]: ModelTotal] = [:]
            for bucket in b {
                let key = [bucket.provider, bucket.model]
                var t = totals[key] ?? ModelTotal(model: bucket.model, provider: bucket.provider)
                t.input += bucket.input
                t.output += bucket.output
                t.read += bucket.cacheRead
                t.write += bucket.cacheWrite
                t.calls += bucket.requests
                if let cost = price(bucket) { t.value += cost } else { t.unpriced = true }
                totals[key] = t
            }
            models = totals.values.sorted { ($0.value, $0.model) > ($1.value, $1.model) }
            ready = true
        } catch {
            guard !Task.isCancelled, filter == scope, period == range else { return }
            self.error = error.localizedDescription
        }
    }
}
