import SwiftUI
import RingBarCore

/// A percentage is a fraction of one weekly quota. It is independent of the subscription fee.
struct TheoreticalSpend: Identifiable {
    let id: String
    let label: String
    let weeklyUnits: Double?
    let fullWeek: ClosedRange<Double>

    var usd: ClosedRange<Double>? {
        guard let weeklyUnits else { return nil }
        return (weeklyUnits * fullWeek.lowerBound)...(weeklyUnits * fullWeek.upperBound)
    }

    /// History is ordered by slot. Count each increase once, even if a correction temporarily
    /// lowers the meter. Only assume a zero baseline if the window started in the selected range.
    struct Meter: Sendable {
        // Match the history store’s one-percent tolerance for weekly reset timestamps.
        let tolerance = 7 * 86400.0 * 0.01
        var end: Date?
        var lastObservation: Date?
        var high = 0.0
        var total: Double?
        mutating func record(_ p: UsagePoint, from: Date, to: Date) {
            guard !p.stale, p.at >= from, p.at < to,
                  let start = p.windowStart, let finish = p.windowEnd,
                  abs(finish.timeIntervalSince(start) - 7 * 86400) <= 3600,
                  (start..<finish).contains(p.observedAt), (p.observedAt < to),
                  p.observedAt > (lastObservation ?? .distantPast), (0...1).contains(p.used) else { return }

            if finish.timeIntervalSince(end ?? .distantPast) > tolerance {
                // Reject overlapping corrections to the reset clock. A real early reset starts
                // after the last observed reading, even if it precedes the old scheduled end.
                if let lastObservation, start < lastObservation { return }
                end = finish
                high = 0
                if start < from {
                    high = p.used
                    lastObservation = p.observedAt
                    return
                }
            }
            guard let end, abs(finish.timeIntervalSince(end)) <= tolerance else { return }
            lastObservation = p.observedAt
            if p.observedAt >= from { total = (total ?? 0) + max(0, p.used - high) }
            high = max(high, p.used)
        }
    }


    static func totals(_ points: [UsagePoint], from: Date, to: Date) -> [String: Double] {
        var meters = [String: Meter]()
        for p in points { meters[p.subscriptionID, default: Meter()].record(p, from: from, to: to) }
        return meters.compactMapValues(\.total)
    }

    // The charts downsample longer ranges. Read raw samples a month at a time so that a reset
    // between chart points can't hide the previous week's final increase.
    static func totals(history: any HistoryReading, scope: ScopeFilter, from: Date, to: Date) async throws -> [String: Double] {
        var meters = [String: Meter]()
        var cursor = from
        while cursor < to {
            try Task.checkCancellation()
            let next = min(to, cursor.addingTimeInterval(30 * 86400))
            let points = try await history.usage(scope, from: cursor, to: next, resolution: 300)
            for p in points { meters[p.subscriptionID, default: Meter()].record(p, from: from, to: to) }
            cursor = next
        }
        return meters.compactMapValues(\.total)
    }

    static func sum(_ lines: [Self]) -> ClosedRange<Double>? {
        let ranges = lines.compactMap(\.usd)
        guard !ranges.isEmpty else { return nil }
        return ranges.map(\.lowerBound).reduce(0, +)...ranges.map(\.upperBound).reduce(0, +)
    }
}

extension DashboardModel {
    func theoreticalSpend(for plans: [PlanValue]) -> [TheoreticalSpend] {
        let usage = recordedTotals ?? TheoreticalSpend.totals(points, from: from, to: now)
        return plans.compactMap { line in
            guard let week = line.fullWeek else { return nil }
            let units = usage[line.id]
            return TheoreticalSpend(id: line.id, label: line.plan.label, weeklyUnits: units, fullWeek: week)
        }
    }
}

extension DashboardView {
    private func spendRange(_ range: ClosedRange<Double>) -> String {
        let low = money(range.lowerBound), high = money(range.upperBound)
        return low == high ? low : low + "–" + high
    }

    func theoreticalSpendPanel(_ plans: [PlanValue]) -> some View {
        let lines = model.theoreticalSpend(for: plans)
        let counted = lines.filter { $0.usd != nil }.count
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Theoretical API spend").font(.headline)
                Spacer()
                note("\(counted) of \(plans.count) paid plans · " + model.range.rawValue)
            }
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "asterisk").font(.system(size: 30, weight: .black))
                    .foregroundStyle(palette.amber).accessibilityHidden(true)
                if let total = TheoreticalSpend.sum(lines) {
                    marked(spendRange(total)).font(.system(size: 27, weight: .bold, design: .rounded))
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
                } else {
                    Text("Insufficient weekly readings").font(.callout)
                }
            }
            Text("Very unstable estimate").font(.callout.bold()).foregroundStyle(palette.amber)
            Text("Recorded quota increases × estimated value of a full week. The meter can include cloud work and other devices. Gaps, resets, model mix and changing limits can skew this range. It overlaps with local token value. Don’t add the two or treat this as a bill.")
                .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            ForEach(lines) { line in
                HStack {
                    Text(line.label).font(.callout.weight(.medium))
                    Spacer()
                    if let units = line.weeklyUnits, let range = line.usd {
                        note(units.formatted(.percent.precision(.fractionLength(0...1))) + " of a weekly quota")
                        marked(spendRange(range)).font(.callout.bold()).monospacedDigit()
                    } else { note("Insufficient weekly readings") }
                }
            }
            note("Percentages accumulate across resets. Only plans with a benchmark and usable history count.")
                .fixedSize(horizontal: false, vertical: true)
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.amber.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }
}
