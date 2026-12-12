import SwiftUI
import Charts
import RingBarCore

struct TrendSeries: Identifiable {
    let quota: QuotaInsight
    let points: [UsagePoint]
    var id: String { quota.id }

    static func samePeriod(_ a: UsagePoint, _ b: UsagePoint) -> Bool {
        guard let aEnd = a.windowEnd, let bEnd = b.windowEnd else { return false }
        return abs(aEnd.timeIntervalSince(bEnd)) <= 600
    }

    static func deviation(_ p: UsagePoint) -> Double? {
        guard let a = p.windowStart, let b = p.windowEnd, b > a, !p.stale, p.at <= b else { return nil }
        return p.used - UsageWindow(start: a, end: b).elapsedFraction(at: p.at)
    }

    /// Charge only observed increases. A new window starts from zero, independently of the previous window's end.
    func increments(hourly: Bool) -> [Date: Double] {
        var result: [Date: Double] = [:]
        var last: UsagePoint?
        for p in points where !p.stale && p.windowStart != nil && p.windowEnd != nil {
            defer { last = p }
            let prior: Double
            if let last { prior = Self.samePeriod(last, p) ? last.used : 0 }
            else if let start = p.windowStart, abs(start.timeIntervalSince(p.at)) <= 300 { prior = 0 }
            else { continue }
            let date = hourly ? Calendar.current.dateInterval(of: .hour, for: p.at)?.start ?? p.at : Calendar.current.startOfDay(for: p.at)
            result[date, default: 0] += max(0, p.used - prior)
        }
        return result
    }
}

extension DashboardView {
    var trendsPage: some View {
        let pace = model.page == .pace
        let quotas = model.visibleQuotas
        let confirmed = quotas.filter(\.confirmed)
        let groups = Dictionary(grouping: model.points, by: \.subscriptionID)
        let trends = quotas.map { TrendSeries(quota: $0, points: groups[$0.id] ?? []) }
        let values = confirmed.map(\.delta)
        let samples = trends.flatMap { $0.points.compactMap(TrendSeries.deviation) }
        let earliest = confirmed.compactMap(\.runout).min()
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                heading(pace ? "Distance from pace" : "Allowance burn",
                        pace ? "Usage minus elapsed time, in percentage points." : "Each line starts a new period at reset.")
                Spacer()
                Picker("Quota", selection: $model.selected) {
                    Text("All limits").tag(String?.none)
                    ForEach(model.quotas) { q in Text(q.state.label).tag(Optional(q.id)) }
                }.labelsHidden().frame(width: 220)
                if model.selected == nil {
                    accountPicker
                    Picker("Periods", selection: $model.weeklyOnly) {
                        Text("Weekly+").tag(true)
                        Text("All").tag(false)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 142)
                }
            }
            if let selected = model.selected, let trend = trends.first, !pace {
                detail(trend)
                earlierPeriods(selected)
            } else if trends.isEmpty {
                panel {
                    Text("No matching limits.")
                    Button("Show every limit") { model.selected = nil; model.accountFilter = nil; model.weeklyOnly = false }
                }
            } else {
                if pace {
                    HStack(spacing: 12) {
                        extremes(confirmed, over: true)
                        extremes(confirmed, over: false)
                        metric("Average now", mean(values), "Across confirmed limits")
                        metric("Range average", mean(samples), "Across recorded samples")
                    }
                } else {
                    HStack(spacing: 12) {
                        metric("Over pace", "\(confirmed.filter { $0.delta > 0 }.count) of \(confirmed.count)", "Confirmed limits")
                        metric("Early runouts", "\(confirmed.filter(\.risk).count)", "Includes exhausted limits", tint: overText)
                        metric("First forecast", earliest.map { DisplayFormatter().dayTime($0) } ?? "—",
                               confirmed.first { $0.runout == earliest && earliest != nil }?.state.label ?? "No early forecast")
                    }
                }
                panel {
                    Text(pace ? "Pace over time" : "Share used").font(.headline)
                    if trends.contains(where: { !$0.points.isEmpty }) {
                        TrendPlot(series: trends, start: model.from, end: model.now, pace: pace, detail: false,
                                  resolution: model.range.resolution)
                    } else { note("Waiting for history in this range.") }
                }
                trendRows(trends, pace: pace)
            }
        }.padding(20)
    }
    func mean(_ values: [Double]) -> String { values.isEmpty ? "—" : signed(values.reduce(0,+) / Double(values.count)) }
    func extremes(_ data: [QuotaInsight], over: Bool) -> some View {
        let q = over ? data.max { $0.delta < $1.delta } : data.min { $0.delta < $1.delta }
        let match = q.flatMap { (over ? $0.delta > 0 : $0.delta < 0) ? $0 : nil }
        return metric(over ? "Furthest over" : "Furthest under", match.map { signed($0.delta) } ?? "—",
                      match?.state.label ?? "None", tint: over ? overText : burnText)
    }
    func trendRows(_ trends: [TrendSeries], pace: Bool) -> some View {
        panel {
            HStack {
                Text("Limits").font(.headline)
                Spacer()
                note("Burn counts observed increases across resets. Select a row for detail.")
            }
            ForEach(trends) { t in
                let q = t.quota
                let increments = t.increments(hourly: false)
                Divider()
                Button { model.inspect(q) } label: {
                    HStack(spacing: 14) {
                        dot(q.state.label, ink(q.state.color)).frame(maxWidth: .infinity, alignment: .leading)
                        if pace && q.confirmed { diverging(q.delta) }
                        Text(q.confirmed ? signed(q.delta) : "—").frame(width: 78, alignment: .trailing)
                            .foregroundStyle(!q.confirmed ? Color.secondary : q.delta > 0 ? overText : burnText)
                        Text(increments.isEmpty ? "—" : String(format: "%.0f%% burned", increments.values.reduce(0,+) * 100))
                            .frame(width: 100, alignment: .trailing)
                        Text(q.runout.map { "Out " + DisplayFormatter().dayTime($0) } ?? q.status)
                            .frame(width: 154, alignment: .trailing).foregroundStyle(q.risk ? overText : .secondary)
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }.font(.callout).monospacedDigit().contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }
    func diverging(_ delta: Double) -> some View {
        ZStack {
            Capsule().fill(rule).frame(width: 164, height: 7)
            let width = min(abs(delta), 1) * 82
            Capsule().fill(delta > 0 ? overText : burnText).frame(width: width, height: 7)
                .offset(x: delta > 0 ? width/2 : -width/2)
            Rectangle().fill(.secondary).frame(width: 1, height: 12)
        }
    }
    @ViewBuilder func detail(_ trend: TrendSeries) -> some View {
        let q = trend.quota
        let w = q.window
        HStack(spacing: 12) {
            metric("Remaining", q.state.remaining.map(DisplayFormatter.percent) ?? "—", q.state.label, tint: ink(q.state.color))
            metric("Against pace", q.confirmed ? signed(q.delta) : "—", q.status, tint: q.risk ? overText : .primary)
            metric("Sustainable rate", q.budget.map { rate($0, for: q) } ?? "—",
                   q.reduction.map { "Reduce by " + DisplayFormatter.percent($0) } ?? "Until reset")
            metric("Reset", q.confirmed ? w.map { DisplayFormatter().dayTime($0.end) } ?? "—" : "—",
                   q.runout.map { "Out " + DisplayFormatter().dayTime($0) } ?? "Local time")
        }
        panel {
            HStack {
                Text("Current period").font(.headline)
                Spacer()
                dot("Even pace", .secondary)
                if q.forecastReady { dot("Forecast", .orange) }
                if q.confirmed { dot("Budget", .green) }
            }
            if let w, w.end > w.start {
                let points = (model.currentPoints[q.id] ?? []).filter { abs(($0.windowEnd ?? .distantPast).timeIntervalSince(w.end)) <= 600 }
                TrendPlot(series: [TrendSeries(quota: q, points: points)], start: w.start, end: w.end, pace: false,
                          detail: true, resolution: max(3600, model.range.resolution))
            }
            if !q.confirmed { note("Forecast paused until a confirmed reading arrives.") }
            else if !q.forecastReady && !q.exhausted { note(q.status) }
        }
        let hourly = q.short || model.range == .day
        let increments = trend.increments(hourly: hourly)
        panel {
            Text(hourly ? "Hourly burn" : "Daily burn").font(.headline)
            if increments.isEmpty { note("Two observations are needed to measure a change.") }
            else {
                Chart {
                    ForEach(increments.keys.sorted(), id: \.self) { day in
                        BarMark(x: .value("Date", day, unit: hourly ? .hour : .day), y: .value("Burn", increments[day] ?? 0))
                            .foregroundStyle(ink(q.state.color))
                    }
                    if let w, w.duration > 0 {
                        RuleMark(y: .value("Even allowance", (hourly ? 3600 : 86400) / w.duration))
                            .foregroundStyle(.secondary).lineStyle(.init(lineWidth: 1, dash: [4, 4]))
                    }
                }.chartYAxis { AxisMarks { AxisGridLine(); AxisValueLabel(format: FloatingPointFormatStyle<Double>.Percent.percent) } }
                    .frame(height: 120)
                note("Dashed line shows the even allowance. Gaps indicate missing readings.")
            }
        }
    }
    func earlierPeriods(_ id: String) -> some View {
        let rows = model.outcomes.filter { $0.subscriptionID == id && $0.ending != .running }
        return panel {
            Text("Earlier periods").font(.headline)
            if rows.isEmpty { note("No completed periods in this range.") }
            ForEach(rows, id: \.windowEnd) { row in
                Divider()
                HStack {
                    Text(DisplayFormatter().dayDateTime(row.windowStart) + " – " + DisplayFormatter().dayDateTime(row.windowEnd))
                    Spacer()
                    if row.ending == .final {
                        Text(DisplayFormatter.percent(row.finalUsed) + " used")
                        Text(DisplayFormatter.percent(max(0,1-row.finalUsed)) + " unused").foregroundStyle(.secondary)
                    } else { note("Final reading missing") }
                }.font(.callout).monospacedDigit()
            }
        }
    }
}
