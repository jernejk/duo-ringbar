import Foundation
import os

/// Owns the live writer and scanner for the active history destination. Opening a database and recording
/// heartbeats happen on this actor, away from AppKit's main actor.
public actor HistoryRecorder {
    private let home: URL
    private let log = Logger(subsystem: "me.jkdev.RingBar", category: "history")
    private var store: HistoryStore?
    private var scanner: TokenScanner?
    private var settings: HistorySettings?
    private var sequence = 0
    private var reportedError = false

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    public func record(states: [SubscriptionState], config: RingBarConfig, now: Date,
                       onImport: (@MainActor @Sendable () -> Void)? = nil) async {
        sequence &+= 1
        let request = sequence
        if settings != config.history {
            let previous = scanner
            settings = config.history
            scanner = nil
            store = nil
            await previous?.cancel()
            guard request == sequence, settings == config.history else { return }
        }
        guard config.history.enabled else { return }
        do {
            let store: HistoryStore
            if let current = self.store {
                store = current
            } else {
                store = try HistoryStore(settings: config.history, home: home)
                self.store = store
                self.scanner = TokenScanner(store: store, home: home)
            }
            var scopes: [String: Scope] = [:]
            for ring in config.enabledRings {
                for sub in ring.orderedSubscriptions where scopes[sub.id] == nil { scopes[sub.id] = config.scope(of: sub, in: ring) }
            }
            let details = QuotaInsight.expand(states, config: config, now: now).filter { $0.account != $0.id }
            for q in details { scopes[q.id] = scopes[q.account] }
            let samples: [HistorySample] = (states + details.map(\.state)).compactMap { state in
                guard !state.provisional, state.freshness != .unknown, let used = state.used, let scope = scopes[state.id],
                      let snapshot = state.snapshot, let observed = snapshot.observedAt else { return nil }
                let point = UsagePoint(subscriptionID: state.id, at: HistorySample.slot(now), observedAt: observed,
                                       used: used, windowStart: snapshot.window?.start, windowEnd: snapshot.window?.end,
                                       status: state.pace?.status.rawValue, attention: Attention.score(state),
                                       stale: state.freshness == .stale || state.lastError != nil || state.hold != nil)
                return HistorySample(point: point, recordedAt: now, provider: state.provider, scope: scope,
                                     source: snapshot.source, plan: snapshot.plan, catchUp: state.pace?.catchUp)
            }
            try await store.record(samples)
            var balances: [String: CreditMark] = [:]
            for state in states {
                guard !state.provisional, let balance = state.snapshot?.manualResets, balance.checkedAt <= now.addingTimeInterval(60) else { continue }
                balances[state.id] = balance.mark
            }
            try await store.recordCredits(balances)
            if request == sequence, self.store === store { await scanner?.signal(config: config, now: now, onCommit: onImport) }
        } catch {
            if !reportedError {
                reportedError = true
                log.notice("History could not record: \(String(describing: error), privacy: .public)")
            }
        }
    }

    public func cancel() async {
        sequence &+= 1
        let previous = scanner
        scanner = nil
        store = nil
        settings = nil
        await previous?.cancel()
    }
}
