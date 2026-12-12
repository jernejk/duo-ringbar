import Foundation

enum UsageBackfill {
    static func samples(line: Data, account: LogAccount, config: RingBarConfig, now: Date) -> [HistorySample] {
        guard let subscription = account.subscription,
              let reading = RolloutLine.reading(line: line, label: "rollouts", now: now) else { return [] }
        let state = StateBuilder.build(subscription, snapshot: UsageSnapshot(reading: reading, fetchedAt: reading.observedAt),
                                       config: config, now: reading.observedAt)
        return QuotaInsight.expand([state], config: config, now: reading.observedAt).compactMap { q in
            guard let used = q.state.used else { return nil }
            let point = UsagePoint(subscriptionID: q.id, at: HistorySample.slot(reading.observedAt),
                                   observedAt: reading.observedAt, used: used,
                                   windowStart: q.window?.start, windowEnd: q.window?.end,
                                   status: q.state.pace?.status.rawValue, attention: Attention.score(q.state), backfilled: true)
            return HistorySample(point: point, recordedAt: now, provider: .codex, scope: account.scope,
                                 source: reading.source, plan: reading.plan, catchUp: q.state.pace?.catchUp)
        }
    }
}
