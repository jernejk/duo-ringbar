import SwiftUI
import RingBarCore

@MainActor struct UsageTotal: Identifiable {
    nonisolated let id: String
    let label: String
    var input: Int64 = 0, read: Int64 = 0, write: Int64 = 0, output: Int64 = 0, calls: Int64 = 0, reasoning: Int64 = 0
    var tokens: Int64 { input + read + write + output }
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
                    note(totals.azureEstimate.map { "Azure estimate " + money($0) } ?? "No Azure estimate reported")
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
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                heading(dollars ? "API-equivalent value" : "Token activity", dollars
                        ? "List prices in USD. Cloud estimates are shown separately. Overlapping logs and reports may count the same call."
                        : "Uncached input, cache reads, cache writes and output. Reasoning counts within output.")
                Spacer()
                Picker("Account", selection: $model.providerFilter) {
                    Text("All sources").tag(String?.none)
                    ForEach(accounts, id: \.self) { id in Text(model.label(id)).tag(Optional(id)) }
                }.labelsHidden().frame(width: 200)
            }
            HStack(spacing: 12) {
                metric(dollars ? "Priced usage" : "Tokens", rows.isEmpty || (dollars && total.tokens == total.unpriced) ? "—" :
                       dollars ? money(total.cost) : count(total.tokens),
                       total.unpriced > 0 ? count(total.unpriced) + " tokens unpriced" : periodPhrase)
                metric("Model calls", rows.isEmpty ? "—" : count(total.calls), "\(models.count) provider and model pairs")
                metric("Cache hit rate", total.rate, count(total.read) + " tokens read")
                if dollars { metric("Cache savings", rows.isEmpty ? "—" : money(total.savings), "Compared with uncached input", tint: burnText) }
                else { metric("Output", rows.isEmpty ? "—" : count(total.output), count(total.reasoning) + " reasoning tokens") }
            }
            volumePanel(dollars)
            if !rows.isEmpty {
                breakdown("By account", totals(tools, dollars: dollars, labels: true), dollars: dollars)
                breakdown("By model", totals(models, dollars: dollars), dollars: dollars)
                breakdown(model.range == .day ? "By hour" : "By day", intervals, dollars: dollars)
            }
            if !activeReports.isEmpty && (model.providerFilter == nil || activeReports.contains { $0.id == model.providerFilter }) { reportsPanel }
            if !model.noLogs.isEmpty { note("No token records for " + model.noLogs.joined(separator: ", ")) }
        }.padding(20)
    }

    func totals(_ groups: [String: [TokenBucket]], dollars: Bool, labels: Bool = false) -> [UsageTotal] {
        groups.map { key, rows in UsageTotal(labels ? model.label(key) : key, rows: rows, model: model, id: key) }
            .sorted { a,b in
                let x = dollars ? a.cost : Double(a.tokens), y = dollars ? b.cost : Double(b.tokens)
                return x == y ? a.id < b.id : x > y
            }
    }

    func breakdown(_ title: String, _ rows: [UsageTotal], dollars: Bool) -> some View {
        panel {
            Text(title).font(.headline)
            Grid(alignment: .trailing, horizontalSpacing: 17, verticalSpacing: 9) {
                GridRow {
                    Text("Source").gridColumnAlignment(.leading)
                    ForEach(["Calls","Input","Read","Write","Output","Total","Hit rate", dollars ? "Saved" : "Reasoning","API value"], id: \.self) { Text($0) }
                }.foregroundStyle(.secondary).font(.caption)
                Divider()
                ForEach(rows) { row in
                    GridRow {
                        Text(row.label).lineLimit(1).truncationMode(.middle).help(row.label).frame(maxWidth: .infinity, alignment: .leading)
                        Text(count(row.calls))
                        Text(count(row.input))
                        Text(count(row.read))
                        Text(count(row.write))
                        Text(count(row.output))
                        Text(count(row.tokens)).fontWeight(.medium)
                        Text(row.rate)
                        Text(dollars ? money(row.savings) : count(row.reasoning)).foregroundStyle(.secondary)
                        Text(row.tokens == row.unpriced ? "—" : money(row.cost) + (row.unpriced > 0 ? "*" : "")).fontWeight(.medium)
                    }
                }
            }.font(.system(size: 12)).monospacedDigit()
            if rows.contains(where: { $0.unpriced > 0 }) { note("— Unpriced     * Partially priced") }
        }
    }
}
