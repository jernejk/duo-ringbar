import Foundation

enum UsageBackfill {
    static func sample(line: Data, account: LogAccount, config: RingBarConfig, now: Date) -> HistorySample? {
        guard let subscription = account.subscription,
              let reading = RolloutLine.reading(line: line, label: "rollouts", now: now) else { return nil }
        let state = StateBuilder.build(subscription, snapshot: UsageSnapshot(reading: reading, fetchedAt: reading.observedAt),
                                       config: config, now: reading.observedAt)
        let point = UsagePoint(subscriptionID: subscription.id, at: HistorySample.slot(reading.observedAt),
                               observedAt: reading.observedAt, used: reading.usedFraction,
                               windowStart: reading.window?.start, windowEnd: reading.window?.end,
                               status: state.pace?.status.rawValue, attention: Attention.score(state), backfilled: true)
        return HistorySample(point: point, recordedAt: now, provider: .codex, scope: account.scope,
                             source: reading.source, plan: reading.plan, catchUp: state.pace?.catchUp)
    }
}
