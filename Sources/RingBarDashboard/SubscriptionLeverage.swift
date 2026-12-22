import SwiftUI
import RingBarCore

struct PlanValue: Identifiable {
    let plan: SubscriptionConfig
    let monthly: Double?
    let fee: Double?
    var value: Double?
    var unpriced = false
    var id: String { plan.id }

    // Community estimates in USD for one full week. Match named tiers only, never infer one from the bill.
    var fullWeek: ClosedRange<Double>? {
        switch (plan.provider, plan.label) {
        case (.claude, "Claude Ultra"): 1779...2098
        case (.claude, "Claude Max"): 741...826
        case (.claude, "Claude Pro"): 193...213
        case (.codex, "Codex · ChatGPT Pro 100"), (.codex, "Codex Pro 100"): 175...380
        case (.codex, "Codex · ChatGPT Pro 200"), (.codex, "Codex Pro 200"): 828...976
        case (.codex, "Codex · ChatGPT Plus"), (.codex, "Codex Plus"): 99...168
        default: nil
        }
    }
    var fullMonth: ClosedRange<Double>? {
        guard let week = fullWeek else { return nil }
        return (week.lowerBound * 52 / 12)...(week.upperBound * 52 / 12)
    }
    var multiple: Double? {
        guard let fee, fee > 0, let value, (value / fee).isFinite else { return nil }
        return value / fee
    }
}

struct SubscriptionLeverage {
    let plans: [PlanValue]
    var monthly: Double? {
        let prices = plans.compactMap(\.monthly)
        return prices.count == plans.count ? prices.reduce(0, +) : nil
    }
    var fees: Double? { monthly == nil ? nil : plans.compactMap(\.fee).reduce(0, +) }
    var value: Double? {
        let amounts = plans.compactMap(\.value)
        return amounts.isEmpty ? nil : amounts.reduce(0, +)
    }
    var multiple: Double? {
        guard let value, let fees, fees > 0, (value / fees).isFinite else { return nil }
        return value / fees
    }
}

extension DashboardModel {
    /// Count every paid plan in the profile, even when this Mac saw no tokens for it.
    var leverage: SubscriptionLeverage {
        let rates = rateStore.rates
        let rows = analysisBuckets
        var byID: [String: [TokenBucket]] = [:]
        let cloud = Set(UsageReport.Kind.allCases.map(\.rawValue))
        for row in rows where row.total > 0 && row.estimatedUSD == nil && !cloud.contains(row.provider) {
            guard let id = subscriptionID(for: row) else { continue }
            byID[id, default: []].append(row)
        }
        let plans = subscriptions.compactMap { sub -> PlanValue? in
            guard (sub.monthlyPrice ?? 0) > 0, page != .cost || providerFilter == nil || byID[sub.id] != nil else { return nil }
            let monthly = sub.monthlyUSD(rates)
            var result = PlanValue(plan: sub, monthly: monthly, fee: monthly.map { $0 * days / 30.44 })
            for row in byID[sub.id] ?? [] {
                if let value = values[row] { result.value = (result.value ?? 0) + value }
                else { result.unpriced = true }
            }
            return result
        }
        return SubscriptionLeverage(plans: plans.sorted { ($0.multiple ?? -1) > ($1.multiple ?? -1) })
    }
}

extension DashboardView {
    private func factor(_ value: Double) -> String {
        if value > 0 && value < 0.01 { return "<0.01×" }
        return value.formatted(.number.precision(.fractionLength(value < 1 ? 2 : 1))) + "×"
    }

    var leveragePanel: some View {
        let estimate = model.leverage
        let peak = max(1, estimate.plans.compactMap(\.multiple).max() ?? 1)
        return panel {
            HStack {
                Label("Subscription leverage", systemImage: "bolt.fill").font(.headline).foregroundStyle(accent)
                Spacer()
                if let monthly = estimate.monthly, monthly > 0 {
                    marked(model.currency.money(monthly, precise: true) + " / month").monospacedDigit().font(.callout)
                }
            }
            if estimate.plans.isEmpty {
                note(model.providerFilter == nil ? "Add monthly prices in Settings to compare your subscriptions." :
                    "Select All sources or a paid subscription to see leverage.")
            } else {
                if let multiple = estimate.multiple, let value = estimate.value, let fees = estimate.fees {
                    HStack(spacing: 16) {
                        Text(factor(multiple)).font(.system(size: 42, weight: .bold, design: .rounded))
                            .foregroundStyle(burnText).modifier(RollValue(text: factor(multiple)))
                        VStack(alignment: .leading, spacing: 4) {
                            marked(model.currency.formatDisplayAmount(multiple, precise: true) +
                                   " of estimated API value per " + model.currency.symbol + "1 in fees")
                                .font(.system(size: 15, weight: .semibold))
                            marked(money(value) + " in local usage ÷ " + money(fees) + " in prorated fees " + periodPhrase)
                                .foregroundStyle(palette.muted).font(.callout)
                        }
                    }
                } else {
                    note(estimate.fees == nil ? "Waiting for exchange rates to combine fees." : "No priced local activity in this period.")
                }
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "info.circle.fill").foregroundStyle(palette.amber)
                    Text("Estimate only. This counts priced tokens recorded on this Mac. Cloud work and other devices may be missing. All selected paid plans count toward fees, even without local logs. API list value is not cash saved.")
                        .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                }.padding(10).background(palette.amber.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                HStack {
                    headingLabel("Monthly bill")
                    Spacer()
                    headingLabel("Local API value · leverage")
                }
                ForEach(estimate.plans) { line in
                    leverageRow(line, peak: peak)
                }
                if estimate.plans.contains(where: { $0.fullWeek != nil }) {
                    theoreticalSpendPanel(estimate.plans)
                    Divider()
                    headingLabel("What would 100% use be worth?")
                    ForEach(estimate.plans) { line in
                        if let range = line.fullMonth {
                            HStack {
                                Text(line.plan.label).font(.callout.weight(.medium))
                                Spacer()
                                marked(money(range.lowerBound) + "–" + money(range.upperBound) + " / month")
                                    .monospacedDigit()
                                if let fee = line.monthly, fee > 0 {
                                    pill(factor(range.lowerBound / fee) + "–" + factor(range.upperBound / fee), accent)
                                }
                            }
                        }
                    }
                    Text("Community estimates at API prices for a full quota every week. Actual value varies with models, caching and limits. Pro 100 studies disagree. Only matched tiers are shown.")
                        .font(.caption).foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Link("Wokey · 14 Dec 2026", destination: URL(string: "https://wokey.ai/coding-plan-comparison")!)
                        Link("Pro 100 studies · Which Model HQ", destination: URL(string: "https://whichmodelhq.com/guides/plan-multiples-compared")!)
                    }.font(.caption)
                }
            }
        }
    }

    private func leverageRow(_ line: PlanValue, peak: Double) -> some View {
        let tint = ink(line.plan.rgba)
        let bill = (line.plan.currency ?? "USD") + " " + (line.plan.monthlyPrice ?? 0).formatted() + "/mo"
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(line.plan.label).font(.callout.weight(.medium))
                note(bill)
            }.frame(width: 180, alignment: .leading)
            GeometryReader { g in
                let filled = CGFloat((line.multiple ?? 0) / peak)
                ZStack(alignment: .leading) {
                    Capsule().fill(tint.opacity(0.12))
                    Capsule().fill(tint.gradient).frame(width: g.size.width * filled)
                }
            }.frame(height: 9).accessibilityHidden(true)
            if let value = line.value {
                marked(money(value) + (line.unpriced ? "†" : "")).font(.callout).monospacedDigit()
                Text(line.multiple.map(factor) ?? "—").font(.body.bold()).monospacedDigit().frame(minWidth: 62, alignment: .trailing)
            } else { note(line.unpriced ? "Unpriced tokens" : "No local logs") }
        }
    }
}
