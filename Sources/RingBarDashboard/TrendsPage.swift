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
    private func eachIncrease(_ observe: (Date, Double) -> Void) {
        var last: UsagePoint?
        for p in points where !p.stale && p.windowStart != nil && p.windowEnd != nil {
            defer { last = p }
            let prior: Double
            if let last { prior = Self.samePeriod(last, p) ? last.used : 0 }
            else if let start = p.windowStart, abs(start.timeIntervalSince(p.at)) <= 300 { prior = 0 }
            else { continue }
            observe(p.at, max(0, p.used - prior))
        }
    }

    // The overview only needs a total. Avoid calendar lookups for every five-minute
    // sample each time a legend chip or table row gains focus.
    var totalIncrease: Double? {
        var total: Double?
        eachIncrease { _, value in total = (total ?? 0) + value }
        return total
    }

    func increments(hourly: Bool) -> [Date: Double] {
        let calendar = Calendar.current
        var result: [Date: Double] = [:]
        eachIncrease { at, value in
            let date = hourly ? calendar.dateInterval(of: .hour, for: at)?.start ?? at : calendar.startOfDay(for: at)
            result[date, default: 0] += value
        }
        return result
    }
}

extension DashboardView {
    /// `shown` is the length of time the plot covers, which decides how short a break can be before it stops being visible.
    func traceLines(_ trends: [TrendSeries], pace: Bool, resolution: Double, span: Double? = nil, summary: Double? = nil,
                    shown: Double) -> [TraceLine] {
        trends.enumerated().map { i, trend in
            let q = trend.quota
            var color = ink(q.state.color)
            if trends[..<i].contains(where: { $0.quota.state.color == q.state.color }) {
                let colors = dark ? [0xFFA0C7, 0xFFC671, 0x60D5F3, 0xC1DF7C] : [0xAE4177, 0xAB620A, 0x007892, 0x657B26]
                color = Color(hex: colors[i % colors.count])
            }
            let geometry = TraceGeometry(trend.points, pace: pace, resolution: resolution, span: span ?? 0, summary: summary,
                                         joining: TraceGeometry.joining(span: shown), until: model.now)
            return TraceLine(trend: trend, trace: geometry, color: color)
        }
    }

    var trendsPage: some View {
        let pace = model.page == .pace
        let quotas = model.visibleQuotas
        let confirmed = quotas.filter(\.confirmed)
        let groups = model.pointsByLimit
        let trends = quotas.map { TrendSeries(quota: $0, points: groups[$0.id] ?? []) }
        let interval = TraceGeometry.interval(span: model.now.timeIntervalSince(model.from),
                                              resolution: model.sampleResolution,
                                              window: quotas.compactMap { $0.window?.duration }.min())
        let summarized = !showIndividualReadings && interval > model.sampleResolution
        let lines = traceLines(trends, pace: pace, resolution: model.sampleResolution, summary: summarized ? interval : nil,
                               shown: model.now.timeIntervalSince(model.from))
        let earliest = confirmed.compactMap(\.runout).min()
        return VStack(alignment: .leading, spacing: 16) {
            if let selected = model.selected, let trend = trends.first, !pace {
                HStack {
                    Circle().fill(ink(trend.quota.state.color)).frame(width: 11, height: 11)
                    Text(trend.quota.state.label).font(.title3.bold())
                    Spacer()
                    limitPicker
                }
                detail(trend)
                earlierPeriods(selected)
            } else if trends.isEmpty {
                panel {
                    Text("No matching limits.")
                    Button("Show every limit") { model.selected = nil; model.accountFilter = nil; model.weeklyOnly = false }
                }
            } else {
                panel {
                    HStack {
                        Text(pace ? "Pace over time" : "Allowance used").font(.system(size: 17, weight: .semibold))
                        Spacer(minLength: 0)
                        limitPicker
                        if model.selected == nil {
                            accountPicker
                            if model.scope != .starred {
                                segments([true,false], selection: $model.weeklyOnly, title: { $0 ? "Weekly+" : "All" })
                                    .accessibilityLabel("Window lengths")
                            }
                        }
                    }
                    HStack(spacing: 16) {
                        if pace {
                            extremes(confirmed, over: true)
                            extremes(confirmed, over: false)
                            metric("Average now", mean(confirmed.map(\.delta)), "Confirmed limits")
                            metric("Range average", mean(trends.flatMap { $0.points.compactMap(TrendSeries.deviation) }), "Recorded samples")
                        } else {
                            metric("Over pace", "\(confirmed.filter { $0.delta > 0 }.count) of \(confirmed.count)", "Confirmed limits")
                            metric("At risk", "\(confirmed.filter(\.risk).count)", "Including limits reached",
                                   tint: confirmed.contains(where: \.risk) ? overText : .primary)
                            metric("First forecast", earliest.map { DisplayFormatter().dayTime($0) } ?? "—",
                                   confirmed.first { $0.runout == earliest && earliest != nil }?.state.label ?? "No early forecast")
                        }
                    }.padding(.vertical, 6)
                    if let first = lines.compactMap({ $0.trace.runs.first?.first?.at }).min() {
                        let start = max(model.from, min(first, model.now.addingTimeInterval(-model.range.resolution * 6)))
                        TrendPlot(lines: lines, start: start, end: model.now, pace: pace,
                                  detail: false, preview: expanded, focus: hoveredTrace ?? focusedTrace)
                            .id([model.range.rawValue, pace ? "pace" : "burn", summarized ? String(interval) : "readings"])
                        legend(lines.filter { !$0.trace.runs.isEmpty || $0.quota.confirmed })
                        HStack(spacing: 12) {
                            if interval > model.sampleResolution {
                                segments([false, true], selection: $showIndividualReadings,
                                         title: { $0 ? DisplayFormatter.duration(model.sampleResolution) + " readings" : DisplayFormatter.duration(interval) + " trend" })
                                    .accessibilityLabel("Plot detail")
                            }
                            note(summarized ? "Last value per interval plus each restart. Dots bridge the time without readings."
                                            : "Dots bridge the time without readings. Use ← and → to inspect.")
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            if pace { note("0 pp = even pace").fixedSize() }
                        }
                    } else { note("Waiting for readings with a known period in this range.") }
                }
                trendRows(lines, pace: pace)
            }
        }.padding(.horizontal, 24).padding(.bottom, 24)
    }

    var limitPicker: some View {
        filterMenu(model.selected.map(model.label) ?? "All limits", symbol: "slider.horizontal.3") {
            Picker("Quota", selection: $model.selected) {
                Text("All limits").tag(String?.none)
                ForEach(model.quotas) { q in Text(q.state.label).tag(Optional(q.id)) }
            }.pickerStyle(.inline)
        }.frame(maxWidth: model.selected == nil ? 115 : 230)
    }

    func legend(_ lines: [TraceLine]) -> some View {
        let chosen = hoveredTrace ?? focusedTrace
        return FlowLegend(spacing: 6) {
            ForEach(lines) { line in
                let selected = focusedTrace == line.id
                Button { focusedTrace = selected ? nil : line.id } label: {
                    HStack(spacing: 6) {
                        Capsule().fill(line.color).frame(width: 15, height: 3.5)
                        Text(line.legend).lineLimit(1).truncationMode(.middle)
                            .font(.system(size: 12, weight: .medium))
                        if selected { Image(systemName: "xmark").font(.caption2) }
                    }.padding(.horizontal, 8).frame(height: 29)
                        .background(line.color.opacity(selected ? 0.16 : 0.075), in: Capsule())
                        .opacity(chosen == nil || line.id == chosen ? 1 : 0.55)
                }.buttonStyle(HoverButton(radius: 15)).onHover { on in highlight(line.id, on) }
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .help(selected ? "Show all limits" : "Isolate " + line.label)
            }
        }
    }
    func highlight(_ id: String, _ on: Bool) {
        if on { hoveredTrace = id } else if hoveredTrace == id { hoveredTrace = nil }
    }
    func mean(_ values: [Double]) -> String { values.isEmpty ? "—" : signed(values.reduce(0,+) / Double(values.count)) }
    func extremes(_ data: [QuotaInsight], over: Bool) -> some View {
        let q = over ? data.max { $0.delta < $1.delta } : data.min { $0.delta < $1.delta }
        let match = q.flatMap { (over ? $0.delta > 0 : $0.delta < 0) ? $0 : nil }
        return metric(over ? "Furthest over" : "Furthest under", match.map { signed($0.delta) } ?? "—",
                      match.map { TraceLine.shortName($0.state.label) } ?? "None", tint: over ? overText : burnText)
    }
    func trendRows(_ lines: [TraceLine], pace: Bool) -> some View {
        panel {
            HStack {
                Text("Limits").font(.headline)
                Spacer()
                note("Usage adds up across resets. 1× is one full allowance.")
            }
            ForEach(lines) { line in
                let t = line.trend
                let q = t.quota
                let total = t.totalIncrease
                Divider()
                HStack(spacing: 4) {
                star(q)
                Button { model.inspect(q) } label: {
                    HStack(spacing: 14) {
                        HStack(spacing: 7) {
                            Circle().fill(line.color).frame(width: 8, height: 8)
                            Text(line.legend).font(.system(size: 12.5, weight: .medium)).lineLimit(2)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        if pace { diverging(q.delta).opacity(q.confirmed ? 1 : 0) }
                        Text(q.confirmed ? signed(q.delta) : "—").frame(width: 78, alignment: .trailing)
                            .foregroundStyle(!q.confirmed ? Color.secondary : q.delta > 0 ? overText : burnText)
                        Text(total.map { String(format: "%.2f× used", $0) } ?? "—")
                            .frame(width: 100, alignment: .trailing)
                        Text(q.runout.map { "Out " + DisplayFormatter().dayTime($0) } ?? q.status)
                            .frame(width: 154, alignment: .trailing).foregroundStyle(q.risk ? overText : .secondary)
                            .help(q.state.diagnosis.map { $0.cause + ". " + ($0.steps.first ?? "") } ?? "")
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }.font(.callout).monospacedDigit().padding(.horizontal, 5).padding(.vertical, 3)
                }.buttonStyle(HoverButton()).onHover { on in highlight(line.id, on) }
                }
                if let diagnosis = q.state.diagnosis, q.id == q.account {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(palette.amber)
                        Text(diagnosis.cause + ". ").foregroundStyle(palette.amber)
                            + Text(diagnosis.steps.first.map { "Fix: " + $0 } ?? "").foregroundStyle(palette.muted)
                        Spacer(minLength: 0)
                        if model.onRefresh != nil {
                            Button("Retry") { model.onRefresh?() }.buttonStyle(HoverButton())
                                .font(.system(size: 12, weight: .medium)).help("Read every source again now")
                        }
                    }.font(.system(size: 12)).padding(.horizontal, 20).padding(.bottom, 4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
    func diverging(_ delta: Double) -> some View {
        ZStack {
            Capsule().fill(rule).frame(width: 108, height: 7)
            let width = min(abs(delta), 1) * 54
            Capsule().fill(delta > 0 ? overText : burnText).frame(width: width, height: 7)
                .offset(x: delta > 0 ? width/2 : -width/2)
            Rectangle().fill(.secondary).frame(width: 1, height: 12)
        }
    }
    @ViewBuilder func detail(_ trend: TrendSeries) -> some View {
        let q = trend.quota
        let w = q.window
        HStack(spacing: 12) {
            metric("Remaining", q.state.remaining.map(DisplayFormatter.percent) ?? "—", w.map { DisplayFormatter.windowNoun($0).capitalized } ?? "Window unknown", tint: palette.text)
            metric("Against pace", q.confirmed ? signed(q.delta) : "—", q.status, tint: q.risk ? overText : .primary)
            metric("Sustainable rate", q.budget.map { rate($0, for: q) } ?? "—",
                   q.reduction.map { "Reduce by " + DisplayFormatter.percent($0) } ?? "Until reset")
            metric("Reset", q.confirmed ? w.map { DisplayFormatter().dayTime($0.end) } ?? "—" : "—",
                   q.runout.map { "Out " + DisplayFormatter().dayTime($0) } ?? "Local time")
        }
        scenario(PaceOutlook(q))
        if q.state.provider == .grok {
            note("Grok reports the weekly total here. Open Grok Bot usage for the split by source, bot or routine.")
        }
        panel {
            HStack {
                Text("Current period").font(.headline)
                Spacer()
                dot("Even pace", .secondary)
                if q.forecastReady { dot("Forecast", palette.amber) }
                if q.confirmed { dot("Budget", palette.positive) }
            }
            if let w, w.end > w.start {
                let points = (model.currentPoints[q.id] ?? []).filter { abs(($0.windowEnd ?? .distantPast).timeIntervalSince(w.end)) <= 600 }
                let lines = traceLines([TrendSeries(quota: q, points: points)], pace: false, resolution: model.currentResolution, span: w.duration, shown: w.duration)
                TrendPlot(lines: lines, start: w.start, end: w.end, pace: false,
                          detail: true, preview: expanded, focus: nil)
            }
            if !q.confirmed { note(q.state.diagnosis.map { "Forecast paused: " + $0.cause + ". " + ($0.steps.first ?? "") }
                                   ?? "Forecast paused until a confirmed reading arrives.") }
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
                }.chartXAxis { timeAxis }
                    .chartYAxis { AxisMarks { AxisGridLine(); AxisValueLabel(format: FloatingPointFormatStyle<Double>.Percent.percent) } }
                    .frame(height: 120).padding(.vertical, 8).modifier(TraceReveal(preview: expanded))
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
