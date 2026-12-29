import SwiftUI
import RingBarCore

enum UsageGroup: String, CaseIterable { case accounts = "Accounts", models = "Models", intervals = "Days" }

@MainActor struct UsageTotal: Identifiable {
    nonisolated let id: String
    let label: String
    var input: Int64 = 0, read: Int64 = 0, write: Int64 = 0, output: Int64 = 0, calls: Int64 = 0, reasoning: Int64 = 0
    var tokens: Int64 { input + read + write + output }
    var uncached: Int64 { input + write + output }
    var cost = 0.0, savings = 0.0
    var unpriced: Int64 = 0
    var azureEstimate: Double?
    var rate: String { input + read + write == 0 ? "—" : DisplayFormatter.percent(Double(read) / Double(input + read + write)) }

    init(_ label: String, rows: [TokenBucket], model: DashboardModel, id: String? = nil) {
        self.id = id ?? label
        self.label = label
        for b in rows {
            input += b.input
            output += b.output
            read += b.cacheRead
            write += b.cacheWrite
            reasoning += b.reasoning
            calls += b.requests
            if let amount = b.estimatedUSD { azureEstimate = (azureEstimate ?? 0) + amount }
            guard let value = model.values[b] else { unpriced += b.total; continue }
            cost += value
            if b.cacheRead > 0 {
                var regular = b
                regular.input += regular.cacheRead
                regular.cacheRead = 0
                if let plain = model.price(regular) { savings += max(0, plain - value) }
            }
        }
    }
}

extension DashboardView {
    var activeReports: [UsageReport] {
        model.config.reports.filter { $0.enabled != false && model.scope.includes($0.scope) }
    }

    var reportsPanel: some View {
        panel {
            Label("Cloud usage", systemImage: "cloud").font(.headline)
            ForEach(activeReports.filter { model.page == .limits || model.providerFilter == nil || model.providerFilter == $0.id }) { r in
                let status = model.coverage.reports[r.id]
                let rows = model.buckets.filter { $0.account == r.id }
                let totals = UsageTotal(r.label, rows: rows, model: model)
                Divider()
                HStack {
                    Text(r.label).fontWeight(.medium)
                    Spacer()
                    Text(rows.isEmpty ? "—" : count(totals.tokens) + " tokens").monospacedDigit()
                }
                if let message = status?.message { Text(message).font(.caption).foregroundStyle(.orange) }
                if r.provider == .foundry {
                    marked(totals.azureEstimate.map { "Azure estimate " + money($0) } ?? "No Azure estimate reported")
                }
                if let stamp = status?.succeeded {
                    note("Last sync " + stamp.formatted(date: .abbreviated, time: .shortened))
                } else if status == nil { note("Waiting for first sync") }
            }
            if activeReports.contains(where: { $0.provider == .foundry && (model.page == .limits || model.providerFilter == nil || model.providerFilter == $0.id) }) {
                note("Azure estimates may be incomplete. Invoice adjustments are excluded.")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var usagePage: some View {
        let dollars = model.page == .cost
        let rows = model.analysisBuckets
        let total = UsageTotal("Total", rows: rows, model: model)
        let accounts = Set(model.buckets.map(\.account)).union(activeReports.map(\.id)).sorted()
        let models = Dictionary(grouping: rows) { $0.provider + " · " + $0.model }
        let tools = Dictionary(grouping: rows, by: \.account)
        let dates = Dictionary(grouping: rows, by: \.start)
        let intervals = dates.keys.sorted(by: >).map { date in
            UsageTotal(model.range == .day ? date.formatted(.dateTime.day().month().hour()) : date.formatted(.dateTime.weekday().month().day().year()),
                       rows: dates[date] ?? [], model: model, id: String(date.timeIntervalSince1970))
        }
        let unknown = rows.isEmpty || (dollars && total.tokens == total.unpriced)
        let headline = unknown ? "—" : dollars ? money(total.cost) : count(total.tokens)
        let breakdownRows = switch usageGroup {
        case .accounts: totals(tools, dollars: dollars, labels: true)
        case .models: totals(models, dollars: dollars)
        case .intervals: intervals
        }
        return VStack(alignment: .leading, spacing: 16) {
            panel {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(dollars ? "API-equivalent value" : "Total tokens").font(.system(size: 15, weight: .semibold))
                        marked(headline).font(.system(size: 36, weight: .bold, design: .rounded)).tracking(-0.9)
                            .modifier(RollValue(text: headline)).lineLimit(1).minimumScaleFactor(0.75)
                        if !dollars && !unknown {
                            note("(\(count(total.uncached)) uncached, including output)").monospacedDigit()
                                .modifier(RollValue(text: count(total.uncached)))
                                .help("Fresh input, including cache writes, plus output. Reasoning is already in output.")
                        }
                    }
                    Spacer(minLength: 4)
                    filterMenu(model.providerFilter.map(model.label) ?? "All sources", symbol: "line.3.horizontal.decrease") {
                        Picker("Account", selection: $model.providerFilter) {
                            Text("All sources").tag(String?.none)
                            ForEach(accounts, id: \.self) { id in Text(model.label(id)).tag(Optional(id)) }
                        }.pickerStyle(.inline)
                    }.frame(maxWidth: 182)
                    segments([false,true], selection: $byModel, title: { $0 ? "Model" : "Provider" })
                        .accessibilityLabel("Group chart by")
                }
                if total.unpriced > 0 && dollars {
                    note(count(total.unpriced) + " unpriced tokens excluded from estimates")
                }
                volumeChart(dollars)
                Divider()
                if !unknown && total.tokens > 0 {
                    usageMix(total, dollars: dollars)
                    Divider()
                }
                HStack(spacing: 20) {
                    metric("Model calls", rows.isEmpty ? "—" : count(total.calls), "\(models.count) provider and model pairs")
                    metric("Cache hit rate", total.rate, count(total.read) + " tokens read")
                    if dollars { metric("Cache savings", unknown ? "—" : money(total.savings), "Compared with uncached input", tint: burnText) }
                    else { metric("Output", rows.isEmpty ? "—" : count(total.output), count(total.reasoning) + " reasoning tokens") }
                }
                if dollars {
                    if model.currency.fallback { marked("* Showing USD until the first RBA sync.").font(.caption) }
                    else if let date = model.currency.rates?.date { note("RBA · " + date + " · " + model.currency.mainCurrency) }
                }
            }
            if dollars { leveragePanel }
            if !rows.isEmpty { breakdown(breakdownRows, dollars: dollars) }
            if !activeReports.isEmpty && (model.providerFilter == nil || activeReports.contains { $0.id == model.providerFilter }) { reportsPanel }
            note(dollars ? "Converted from USD list prices. Cloud estimates appear separately when available. Logs and reports can overlap."
                 : "Reasoning counts within output. Logs and cloud reports can include the same calls.")
            if !model.noLogs.isEmpty { note("No token records for " + model.noLogs.joined(separator: ", ")) }
        }.padding(.horizontal, 24).padding(.bottom, 24)
    }

    func totals(_ groups: [String: [TokenBucket]], dollars: Bool, labels: Bool = false) -> [UsageTotal] {
        groups.map { key, rows in UsageTotal(labels ? model.label(key) : key, rows: rows, model: model, id: key) }
            .sorted { a,b in
                let x = dollars ? a.cost : Double(a.tokens), y = dollars ? b.cost : Double(b.tokens)
                return x == y ? a.id < b.id : x > y
            }
    }

    func breakdown(_ rows: [UsageTotal], dollars: Bool) -> some View {
        panel {
            HStack {
                Text("Breakdown").font(.system(size: 16, weight: .semibold))
                Spacer()
                segments(UsageGroup.allCases, selection: $usageGroup, title: {
                    $0 == .intervals && model.range == .day ? "Hours" : $0.rawValue
                })
            }
            ViewThatFits(in: .horizontal) {
                usageGrid(rows, dollars: dollars)
                ScrollView(.horizontal) { usageGrid(rows, dollars: dollars).padding(.bottom, 6) }
                    .scrollBounceBehavior(.basedOnSize)
            }
            if rows.contains(where: { $0.unpriced > 0 }) { note("— Unpriced     † Partially priced") }
        }
    }

    func usageGrid(_ rows: [UsageTotal], dollars: Bool) -> some View {
        Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 14) {
            GridRow {
                Text(usageGroup == .intervals ? "Date" : "Source").gridColumnAlignment(.leading)
                ForEach(["Calls","Input","Read","Write","Output","Total","Hit rate", dollars ? "Saved" : "Reasoning","API value"], id: \.self) { Text($0) }
            }.foregroundStyle(palette.muted).font(.system(size: 12, weight: .medium))
            Divider()
            ForEach(rows) { row in
                GridRow {
                    Text(row.label).lineLimit(1).truncationMode(.middle).help(row.label).frame(maxWidth: .infinity, alignment: .leading)
                    Text(count(row.calls))
                    Text(count(row.input))
                    Text(count(row.read))
                    Text(count(row.write))
                    Text(count(row.output))
                    Text(count(row.tokens)).fontWeight(.semibold).foregroundStyle(dollars ? palette.text : accent)
                    Text(row.rate)
                    marked(dollars ? row.tokens == row.unpriced ? "—" : money(row.savings) : count(row.reasoning)).foregroundStyle(.secondary)
                    marked(row.tokens == row.unpriced ? "—" : money(row.cost) + (row.unpriced > 0 ? "†" : "")).fontWeight(.semibold).foregroundStyle(dollars ? accent : palette.text)
                }
            }
        }.font(.system(size: 13)).monospacedDigit().lineLimit(1)
    }
}
