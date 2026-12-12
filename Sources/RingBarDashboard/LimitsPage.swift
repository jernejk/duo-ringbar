import SwiftUI
import RingBarCore

extension DashboardView {
    func metric(_ name: String, _ value: String, _ detail: String, tint: Color = .primary) -> some View {
        panel {
            Text(name).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.65)
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(detail)
        }
    }

    func heading(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 24, weight: .semibold))
            Text(subtitle).font(.callout).foregroundStyle(.secondary)
        }
    }

    var limitsPage: some View {
        let quotas = model.quotas
        let current = quotas.filter(\.confirmed)
        let risk = current.filter(\.risk)
        let gaps = quotas.filter { !$0.confirmed && !$0.state.isUnlimited && $0.state.snapshot?.windowPending != true }
        let next = model.resets.first
        let visible = quotas.filter { q in
            (!model.needsAttention || q.risk || gaps.contains(where: { $0.id == q.id })) &&
                (model.accountFilter == nil || model.accountFilter == q.account)
        }
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                heading("Allowance now", "Select a limit to see its burn rate, forecast and earlier resets.")
                Spacer()
                accountPicker
                Toggle("Needs attention", isOn: $model.needsAttention).toggleStyle(.button)
            }
            HStack(spacing: 12) {
                metric("Confirmed limits", "\(current.count) of \(quotas.count)", "\(model.cards.count) subscriptions")
                metric("At risk", "\(risk.count)", risk.first?.state.label ?? "No early runouts", tint: risk.isEmpty ? burnText : overText)
                metric("Next reset", next?.window.map { DisplayFormatter.duration($0.end.timeIntervalSince(model.now)) } ?? "—",
                       next?.state.label ?? "No confirmed reset")
                metric("Data gaps", "\(gaps.count)", gaps.first?.state.label ?? "No missing readings", tint: gaps.isEmpty ? .primary : .orange)
            }
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 10) {
                    if visible.isEmpty {
                        panel { Text(model.needsAttention ? "Nothing needs attention." : "No quota readings for this profile.") }
                    }
                    ForEach(visible) { q in
                        Button { model.inspect(q) } label: { limitCard(q) }.buttonStyle(.plain).contentShape(Rectangle())
                    }
                }.frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 12) {
                    panel {
                        DisclosureGroup(isExpanded: $model.showResets) {
                            VStack(alignment: .leading, spacing: 10) {
                                if model.resets.isEmpty { note("No confirmed reset times.") }
                                ForEach(model.resets) { q in
                                    if let w = q.window {
                                        Divider()
                                        Button { model.inspect(q) } label: {
                                            VStack(alignment: .leading, spacing: 5) {
                                                HStack {
                                                    Text(DisplayFormatter().dayDateTime(w.end)).font(.system(size: 12, weight: .medium))
                                                    Spacer()
                                                    Text(DisplayFormatter.duration(w.end.timeIntervalSince(model.now))).monospacedDigit()
                                                        .foregroundStyle(.secondary).font(.caption)
                                                }
                                                dot(q.state.label, ink(q.state.color))
                                                note("\(DisplayFormatter.percent(1 - min(q.used, 1))) left  ·  \(DisplayFormatter.windowNoun(w))")
                                            }.contentShape(Rectangle())
                                        }.buttonStyle(.plain)
                                    }
                                }
                            }
                        } label: { Label("Reset tracker", systemImage: "clock.arrow.circlepath").font(.headline) }
                        note("Full profile · local time · confirmed only")
                    }
                    if let q = risk.first {
                        panel {
                            Label(q.exhausted ? "Limit reached" : "First projected runout", systemImage: "exclamationmark.circle")
                                .font(.headline).foregroundStyle(overText)
                            Text(q.state.label).fontWeight(.medium)
                            if let date = q.runout { Text(DisplayFormatter().dayDateTime(date)).monospacedDigit() }
                            if let cut = q.reduction { note("Reduce the average rate by \(DisplayFormatter.percent(cut)) to reach reset.") }
                            Button("View burn") { model.inspect(q) }
                        }
                    }
                    if !activeReports.isEmpty { reportsPanel }
                }.frame(width: 284)
            }
        }.padding(20)
    }

    var accountPicker: some View {
        Picker("Subscription", selection: $model.accountFilter) {
            Text("All subscriptions").tag(String?.none)
            ForEach(model.subscriptions, id: \.id) { sub in Text(sub.label).tag(Optional(sub.id)) }
        }.labelsHidden().frame(width: 176)
    }

    func limitCard(_ q: QuotaInsight) -> some View {
        let state = q.state
        let tone = q.risk ? overText : !q.confirmed ? .secondary : q.forecastReady ? burnText : .orange
        let brand = ink(state.color)
        return panel {
            HStack {
                Circle().fill(brand).frame(width: 9, height: 9)
                Text(state.label).font(.headline)
                if q.id == q.account, let window = q.window { note(DisplayFormatter.windowNoun(window).capitalized) }
                Spacer()
                Text(q.status).font(.callout.weight(.medium)).foregroundStyle(tone)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            if let remaining = state.remaining, !state.isUnlimited {
                HStack(spacing: 15) {
                    Text(DisplayFormatter.percent(remaining) + " left")
                        .font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit().frame(width: 93, alignment: .leading)
                    Canvas { context, size in
                        let frame = CGRect(origin: .zero, size: size)
                        context.clip(to: Path(roundedRect: frame, cornerRadius: 4))
                        context.fill(Path(frame), with: .color(brand.opacity(0.1)))
                        for x in stride(from: 0.0, through: size.width + size.height, by: 5) {
                            var stripe = Path()
                            stripe.move(to: CGPoint(x: x, y: 0))
                            stripe.addLine(to: CGPoint(x: x - size.height, y: size.height))
                            context.stroke(stripe, with: .color(brand.opacity(0.27)), lineWidth: 1)
                        }
                        context.fill(Path(CGRect(x: 0, y: 0, width: size.width * remaining, height: size.height)),
                                     with: .color(brand.opacity(q.confirmed ? 1 : 0.45)))
                        if q.confirmed {
                            let x = (1 - q.elapsed) * size.width
                            context.fill(Path(CGRect(x: x - 1.5, y: 0, width: 3, height: size.height)), with: .color(surface))
                            context.fill(Path(CGRect(x: x - 0.7, y: 0, width: 1.4, height: size.height)), with: .color(.primary))
                        }
                    }.frame(height: 13).accessibilityLabel("Remaining allowance. Tick shows even pace.")
                    Text(DisplayFormatter.percent(q.used) + " used").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            if q.confirmed, let w = q.window, let budget = q.budget {
                HStack {
                    Text("Reset in " + DisplayFormatter.duration(w.end.timeIntervalSince(model.now)))
                    Text("·")
                    Text("Budget " + rate(budget, for: q))
                    Spacer()
                    if let runout = q.runout { Text("Out " + DisplayFormatter().dayTime(runout)).foregroundStyle(overText) }
                    else { Text(signed(q.delta) + " vs pace") }
                }.font(.caption).foregroundStyle(.secondary)
            } else {
                note(state.lastError ?? state.hold ?? state.unknownReason ?? (state.snapshot?.windowPending == true
                    ? "Waiting for the first use in this period." : state.isUnlimited ? "No metered limit." :
                    "Advice paused · " + (state.snapshot?.source ?? "") + " · " + DisplayFormatter.age(state.age ?? 0)))
            }
        }.contentShape(Rectangle())
    }

    func signed(_ fraction: Double) -> String { String(format: "%+.1f pp", fraction * 100) }
    func rate(_ fraction: Double, for quota: QuotaInsight) -> String {
        let left = quota.window?.end.timeIntervalSince(quota.now) ?? 0
        let perHour = quota.short ? fraction : fraction / 24
        if left < 3600 { return String(format: "%.2f%%/min", perHour * 100 / 60) }
        if quota.short || left < 86400 { return String(format: "%.1f%%/h", perHour * 100) }
        return String(format: "%.1f%%/day", fraction * 100)
    }
}
