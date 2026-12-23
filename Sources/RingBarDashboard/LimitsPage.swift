import SwiftUI
import RingBarCore

private struct AllowanceDial: View {
    let fraction: Double
    let tint: Color
    let expanded: Bool
    @Environment(\.dashboardStill) private var reduced
    @State private var revealed = false

    var body: some View {
        let number = DisplayFormatter.percent(fraction)
        let animate = !expanded && !reduced
        ZStack {
            Circle().stroke(.white.opacity(0.135), lineWidth: 8)
            Circle().trim(from: 0, to: animate && !revealed ? 0 : fraction)
                .stroke(AngularGradient(colors: [tint, tint.opacity(0.72), tint], center: .center),
                        style: StrokeStyle(lineWidth: 8, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(animate ? .smooth(duration: 0.61) : nil, value: revealed)
                .animation(animate ? .snappy(duration: 0.38) : nil, value: fraction)
            VStack(spacing: 0) {
                Text(number).font(.system(size: 24, weight: .bold, design: .rounded))
                    .modifier(RollValue(text: number)).lineLimit(1).minimumScaleFactor(0.75)
                Text("left").font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.78))
            }.padding(7)
        }.frame(width: 86, height: 86).padding(5).onAppear { revealed = true }
    }
}

private struct BalanceBar: View {
    var fraction: Double
    var pace: Double?
    let tint: Color
    let palette: Palette
    @Environment(\.dashboardStill) var reduced
    var body: some View {
        GeometryReader { panel in
            let width = panel.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(palette.text.opacity(0.085)).frame(height: 7)
                Capsule().fill(LinearGradient(colors: [tint.opacity(0.78), tint], startPoint: .leading, endPoint: .trailing))
                    .frame(width: width * max(0, min(1, fraction)), height: 7)
                if let pace {
                    Capsule().fill(palette.text).frame(width: 2.5, height: 13)
                        .background(Capsule().fill(palette.paper).padding(-1.6))
                        .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
                        .offset(x: (width - 2.5) * max(0, min(1, pace)))
                }
            }.frame(height: 14)
        }.frame(height: 14)
            .animation(reduced ? nil : .snappy(duration: 0.32), value: fraction)
            .animation(reduced ? nil : .snappy(duration: 0.32), value: pace)
            .accessibilityHidden(true)
    }
}

extension DashboardView {
    func metric(_ name: String, _ value: String, _ detail: String, tint: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.system(size: 12, weight: .medium)).foregroundStyle(palette.muted)
            marked(value).font(.system(size: 25, weight: .semibold, design: .rounded)).tracking(-0.55)
                .modifier(RollValue(text: value)).foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.73)
            Text(detail).font(.system(size: 11.5)).foregroundStyle(palette.muted).lineLimit(1)
                .truncationMode(.middle).help(detail)
        }.frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
    }

    var limitsPage: some View {
        let quotas = model.quotas
        let confirmed = quotas.filter(\.confirmed)
        let risk = confirmed.filter(\.risk)
        let urgentCredits = Set(model.cards.filter { $0.manualResets(at: model.now)?.urgent(at: model.now) == true }.map(\.id))
        let gaps = quotas.filter { !$0.confirmed && !$0.state.isCopilotOrgPool && !$0.state.isUnlimited && $0.state.snapshot?.windowPending != true }
        let visible = quotas.filter { q in
            (!model.needsAttention || q.risk || urgentCredits.contains(q.id) || gaps.contains(where: { $0.id == q.id })) &&
                (model.accountFilter == nil || model.accountFilter == q.account)
        }
        return HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 16) {
                if let watch = risk.first ?? model.resets.first {
                    spotlight(watch)
                }
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Text("Allowances").font(.system(size: 16, weight: .semibold))
                        Spacer(minLength: 0)
                        accountPicker
                        Button { model.needsAttention.toggle() } label: {
                            Label("Attention", systemImage: model.needsAttention ? "checkmark.circle.fill" : "line.3.horizontal.decrease")
                                .font(.system(size: 12, weight: .medium))
                                .padding(.horizontal, 10).frame(height: 30)
                                .foregroundStyle(model.needsAttention ? accent : palette.muted)
                                .background((model.needsAttention ? accent : palette.text).opacity(model.needsAttention ? 0.11 : 0.05),
                                            in: RoundedRectangle(cornerRadius: 9))
                        }.buttonStyle(HoverButton()).help("Show at-risk limits, expiring manual resets and data gaps")
                            .accessibilityAddTraits(model.needsAttention ? .isSelected : [])
                    }
                    HStack(spacing: 8) {
                        Text("\(confirmed.count) of \(quotas.count) confirmed")
                        Text("·")
                        Text("\(risk.count) at risk").foregroundStyle(risk.isEmpty ? palette.muted : overText)
                        Text("·")
                        Text(gaps.count == 1 ? "1 data gap" : "\(gaps.count) data gaps")
                    }.font(.system(size: 12, weight: .medium)).foregroundStyle(palette.muted)
                        .padding(.top, 6).padding(.bottom, 14)
                    if visible.isEmpty {
                        note(model.needsAttention ? "Nothing needs attention in this selection." : "No quotas for this selection.")
                            .padding(.vertical, 16)
                    }
                    ForEach(visible) { q in
                        Rectangle().fill(rule).frame(height: 1)
                        HStack(alignment: .top, spacing: 4) {
                            star(q).padding(.top, 6)
                            Button { model.inspect(q) } label: { limitCard(q) }
                                .buttonStyle(HoverButton(radius: 9)).help("View " + q.state.label + " usage and forecasts")
                        }
                    }
                    if !visible.isEmpty {
                        HStack(spacing: 6) {
                            Capsule().fill(palette.muted).frame(width: 2.5, height: 11)
                            note("Even pace")
                            Spacer()
                            note("Select a limit for details")
                        }.padding(.top, 6)
                    }
                }.padding(17).frame(maxWidth: .infinity, alignment: .leading).modifier(Paper())
            }.frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 16) {
                ForEach(model.cards, id: \.id) { state in
                    if let diagnosis = state.diagnosis, model.accountFilter == nil || model.accountFilter == state.id {
                        diagnosisPanel(state, diagnosis)
                    }
                }
                manualResetPanel(model.cards.filter { model.accountFilter == nil || model.accountFilter == $0.id })
                resetTimeline
                if !activeReports.isEmpty { reportsPanel }
            }.frame(width: 255)
        }.padding(.horizontal, 24).padding(.bottom, 24)
    }

    func spotlight(_ q: QuotaInsight) -> some View {
        let color = Color(hex: q.risk ? 0xFF8D9C : 0x5DE4CB)
        let context = q.exhausted ? "Limit reached" : q.risk ? "Projected runout" : "Next reset"
        let name = TraceLine.shortName(q.state.label)
        return Button { model.inspect(q) } label: {
            HStack(spacing: 19) {
                AllowanceDial(fraction: max(0, 1-q.used), tint: color, expanded: expanded)
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Image(systemName: q.risk ? "exclamationmark.triangle.fill" : "clock.arrow.circlepath")
                        Text(context.uppercased()).tracking(1.1)
                    }.font(.system(size: 11, weight: .bold)).foregroundStyle(color)
                    Text(name).font(.system(size: 22, weight: .bold)).tracking(-0.4).lineLimit(2).minimumScaleFactor(0.78)
                    if let end = q.window?.end {
                        if let date = q.runout {
                            Text(DisplayFormatter().dayTime(date) + " · " + DisplayFormatter.duration(end.timeIntervalSince(date)) + " early")
                                .font(.system(size: 13, weight: .medium))
                        } else {
                            Text("Resets in " + DisplayFormatter.duration(end.timeIntervalSince(model.now)) + " · " + DisplayFormatter().dayTime(end))
                                .font(.system(size: 13, weight: .medium))
                        }
                    }
                    if let cut = q.reduction {
                        Text("Reduce use by \(DisplayFormatter.percent(cut)) to last until reset.")
                            .font(.system(size: 12)).foregroundStyle(Color(hex: 0xD0D6F0))
                    } else if !q.exhausted {
                        Text(q.status).font(.system(size: 12)).foregroundStyle(Color(hex: 0xD0D6F0))
                    }
                }.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right").font(.system(size: 13, weight: .semibold))
                    .frame(width: 28, height: 28).background(.white.opacity(0.115), in: Circle())
            }.foregroundStyle(.white).padding(.horizontal, 20).padding(.vertical, 19)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    LinearGradient(colors: [Color(hex: 0x192039), Color(hex: 0x26294C), Color(hex: 0x373568)],
                                   startPoint: .leading, endPoint: .trailing)
                        .overlay {
                            Canvas { ctx, size in
                                for i in 0..<4 {
                                    let d = CGFloat(125 + i * 44)
                                    let bounds = CGRect(x: size.width + 19 - d / 2, y: (size.height - d) / 2 + 20,
                                                        width: d, height: d)
                                    ctx.stroke(Path(ellipseIn: bounds), with: .color(.white.opacity(0.065)), lineWidth: 1)
                                }
                            }
                        }.clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                }
        }.buttonStyle(HoverButton(radius: 17, lift: true)).help("Open the current period for " + name)
    }

    /// Why a subscription has no reading and how to get one back, with a retry that refreshes every source now.
    func diagnosisPanel(_ state: SubscriptionState, _ diagnosis: ReadingDiagnosis) -> some View {
        panel {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(palette.amber)
                Text("No reading").font(.system(size: 15, weight: .semibold))
                Spacer(minLength: 2)
                if model.onRefresh != nil {
                    Button { model.onRefresh?() } label: {
                        Label("Retry", systemImage: "arrow.clockwise").font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 9).frame(height: 26)
                            .background(palette.text.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(HoverButton()).help("Read every source again now").accessibilityLabel("Retry \(state.label)")
                }
            }
            HStack(spacing: 6) {
                Circle().fill(ink(state.color)).frame(width: 8, height: 8)
                Text(state.label).font(.system(size: 12.5, weight: .medium))
            }
            Text(diagnosis.cause).font(.system(size: 12.5)).foregroundStyle(palette.amber)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(diagnosis.steps.enumerated()), id: \.offset) { i, step in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(i + 1).").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                        Text(.init(step)).font(.system(size: 12)).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !diagnosis.details.isEmpty {
                DisclosureGroup("What each source said") {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(diagnosis.details, id: \.self) { note($0).fixedSize(horizontal: false, vertical: true) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                }.font(.system(size: 11.5)).foregroundStyle(palette.muted)
            }
        }
    }

    /// Every subscription, whether or not RingBar can count its manual resets: how many are left, when they expire, and
    /// where to look when no count is reported.
    @ViewBuilder func manualResetPanel(_ states: [SubscriptionState]) -> some View {
        let order = states.enumerated().map { ($0.offset, $0.element, $0.element.manualResetStatus(at: model.now)) }.sorted { a, b in
            let x = Self.rank(a.2), y = Self.rank(b.2)
            return x != y ? x < y : a.0 < b.0
        }
        if !order.isEmpty {
            panel {
                HStack(spacing: 8) {
                    Image(systemName: "hourglass").foregroundStyle(accent)
                    Text("Manual resets").font(.system(size: 15, weight: .semibold))
                }
                ForEach(order, id: \.1.id) { _, state, status in
                    Rectangle().fill(rule).frame(height: 1)
                    manualResetRow(state, status)
                }
            }
        }
    }

    private static func rank(_ status: ManualResetStatus) -> Int {
        switch status {
        case .held: 0
        case .none: 1
        case .notReported: 2
        case .notOffered: 3
        }
    }

    func manualResetRow(_ state: SubscriptionState, _ status: ManualResetStatus) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                BrandGlyph(provider: state.provider, color: ink(state.color), size: 13)
                Text(TraceLine.shortName(state.label)).font(.system(size: 12.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
                switch status {
                case .held(let balance):
                    let tint = balance.urgent(at: model.now) ? palette.amber : accent
                    Text("\(balance.count)").font(.system(size: 12, weight: .bold, design: .rounded))
                        .padding(.horizontal, 7).padding(.vertical, 3).foregroundStyle(tint)
                        .background(tint.opacity(0.12), in: Capsule()).accessibilityLabel("\(balance.count) available")
                case .none: Text("0").font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(palette.muted).accessibilityLabel("None left")
                case .notReported: note("No count")
                case .notOffered: note("–").accessibilityLabel("None known")
                }
            }
            switch status {
            case .held(let balance): manualResetDetail(balance)
            case .none(let checkedAt): checked(checkedAt)
            case .notReported, .notOffered:
                Text(.init(state.provider.manualResetHint)).font(.system(size: 11.5)).foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }.accessibilityElement(children: .combine)
    }

    @ViewBuilder private func manualResetDetail(_ balance: ManualResetBalance.Active) -> some View {
        let tint = balance.urgent(at: model.now) ? palette.amber : accent
        if let expiry = balance.next {
            VStack(alignment: .leading, spacing: 4) {
                Text("Expires in " + DisplayFormatter.duration(expiry.timeIntervalSince(model.now)))
                    .font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(DisplayFormatter().dayDateTime(expiry)).font(.system(size: 12))
            }.frame(maxWidth: .infinity, alignment: .leading)
                .padding(10).foregroundStyle(tint).background(tint.opacity(0.085), in: RoundedRectangle(cornerRadius: 10))
            ForEach(balance.expiries.indices.dropFirst(), id: \.self) { index in
                note("Also expires " + DisplayFormatter().dayDateTime(balance.expiries[index]))
            }
        }
        let undated = balance.count - balance.expiries.count
        if undated > 0 { note("\(undated) with no reported expiry") }
        checked(balance.checkedAt)
    }

    @ViewBuilder private func checked(_ at: Date) -> some View {
        let age = model.now.timeIntervalSince(at)
        if age > 1800 { note("Last checked " + DisplayFormatter.age(age)) }
    }

    var resetTimeline: some View {
        let all = model.resets
        return panel {
            Button { model.showResets.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath").foregroundStyle(accent)
                    Text("Upcoming resets").font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold))
                        .rotationEffect(.degrees(model.showResets ? 0 : -90)).foregroundStyle(palette.muted)
                }.padding(.vertical, 3)
            }.buttonStyle(HoverButton()).accessibilityValue(model.showResets ? "Expanded" : "Collapsed")
            if model.showResets {
                if all.isEmpty { note("Waiting for a confirmed reset.") }
                VStack(spacing: 0) {
                    ForEach(all) { q in
                        if let w = q.window {
                            Button { model.inspect(q) } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    ZStack(alignment: .top) {
                                        if q.id != all.last?.id {
                                            Rectangle().fill(rule).frame(width: 1.5).offset(y: 13)
                                        }
                                        Circle().fill(ink(q.state.color)).frame(width: 9, height: 9)
                                            .background(Circle().fill(surface).padding(-2)).padding(.top, 12)
                                    }.frame(width: 11)
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                                            Text(TraceLine.shortName(q.state.label).replacingOccurrences(of: " · 7d", with: "").replacingOccurrences(of: " · 5h", with: "")).font(.system(size: 12.5, weight: .semibold))
                                                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                            Spacer(minLength: 0)
                                            Text(DisplayFormatter.duration(w.end.timeIntervalSince(model.now)))
                                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                                .monospacedDigit().foregroundStyle(accent).fixedSize()
                                        }
                                        note(DisplayFormatter().dayDateTime(w.end))
                                        note("\(DisplayFormatter.percent(1 - min(q.used, 1))) left  ·  \(DisplayFormatter.windowNoun(w))")
                                    }.padding(.vertical, 9)
                                }.fixedSize(horizontal: false, vertical: true)
                            }.buttonStyle(HoverButton()).help(q.state.label)
                        }
                    }
                }
                Divider()
                note("Full profile · local time")
            }
        }.animation(reduceMotion || expanded ? nil : .snappy(duration: 0.3), value: model.showResets)
    }

    var accountPicker: some View {
        filterMenu(model.accountFilter.map(model.label) ?? "Subscriptions", symbol: "square.stack") {
            Picker("Subscription", selection: $model.accountFilter) {
                Text("All subscriptions").tag(String?.none)
                ForEach(model.subscriptions, id: \.id) { sub in Text(sub.label).tag(Optional(sub.id)) }
            }.pickerStyle(.inline)
        }.frame(maxWidth: 140)
    }

    func limitCard(_ q: QuotaInsight) -> some View {
        let state = q.state
        let tone = q.risk ? overText : !q.confirmed ? palette.muted : q.delta > 0.03 ? palette.amber : burnText
        let text = q.status
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                BrandGlyph(provider: state.provider, color: ink(state.color), size: 14)
                Text(TraceLine.shortName(state.label)).font(.system(size: 13.5, weight: .semibold)).lineLimit(2)
                if q.id == q.account, let window = q.window { note(DisplayFormatter.windowNoun(window).capitalized) }
                Spacer(minLength: 0)
                Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(tone)
                    .padding(.horizontal, 8).padding(.vertical, 4).background(tone.opacity(0.092), in: Capsule())
                    .lineLimit(1).minimumScaleFactor(0.88)
            }
            if let remaining = state.remaining, !state.isUnlimited {
                HStack(spacing: 12) {
                    let value = DisplayFormatter.percent(remaining)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(value).font(.system(size: 19, weight: .semibold, design: .rounded)).modifier(RollValue(text: value))
                        note("left")
                    }.frame(width: 78, alignment: .leading).fixedSize()
                    BalanceBar(fraction: remaining, pace: q.confirmed ? 1 - q.elapsed : nil,
                               tint: q.confirmed ? tone : palette.muted.opacity(0.58),
                               palette: palette)
                    Text(DisplayFormatter.percent(q.used) + " used").font(.system(size: 11.5)).foregroundStyle(palette.muted)
                        .monospacedDigit().frame(width: 64, alignment: .trailing)
                }
            }
            if state.isCopilotOrgPool {
                note("No personal cap shown. Check GitHub for actual usage.")
            } else if q.confirmed, let w = q.window, let budget = q.budget {
                HStack(spacing: 6) {
                    Text("Reset in " + DisplayFormatter.duration(w.end.timeIntervalSince(model.now)))
                    Text("·")
                    Text("Budget " + rate(budget, for: q))
                    Spacer(minLength: 0)
                    if let runout = q.runout { Text("Out " + DisplayFormatter().dayTime(runout)).foregroundStyle(overText) }
                    else { Text(signed(q.delta) + " vs pace") }
                }.font(.system(size: 11.5)).foregroundStyle(palette.muted)
            } else {
                note(state.diagnosis.map { "No reading · " + $0.cause } ?? state.lastError ?? state.hold ?? state.unknownReason ?? (state.snapshot?.windowPending == true
                    ? "Waiting for first use." : state.isUnlimited ? "No metered limit." :
                    "Advice paused · " + (state.snapshot?.source ?? "") + " · " + DisplayFormatter.age(state.age ?? 0)))
            }
            if let balance = state.manualResets(at: model.now), balance.urgent(at: model.now), let expiry = balance.next {
                Label("Manual reset expires " + DisplayFormatter().dayDateTime(expiry), systemImage: "hourglass")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(palette.amber)
            }
        }.padding(.vertical, 12).padding(.horizontal, 3)
    }

    func signed(_ fraction: Double) -> String { TrendPlot.percentagePoints(fraction) }
    func rate(_ fraction: Double, for quota: QuotaInsight) -> String {
        let left = quota.window?.end.timeIntervalSince(quota.now) ?? 0
        let perHour = quota.short ? fraction : fraction / 24
        if left < 3600 { return String(format: "%.2f%%/min", perHour * 100 / 60) }
        if quota.short || left < 86400 { return String(format: "%.1f%%/h", perHour * 100) }
        return String(format: "%.1f%%/day", fraction * 100)
    }
}
