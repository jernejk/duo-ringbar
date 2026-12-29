import SwiftUI
import RingBarCore

extension DashboardView {
    @ViewBuilder func scenario(_ item: PaceOutlook) -> some View {
        if model.config.insights.resetNews != false, let signal = model.signal, item.quota.state.provider == .codex {
            if let plan = ResetScenario(item, signal: signal) {
                let cap = model.allQuotas.first { $0.account == item.id && $0.short && $0.confirmed }
                let auto = model.subscriptions.first { $0.id == item.id }?.bankedResets?.mode == .auto
                ScenarioView(plan: plan, observed: item.rate.map { item.hourly ? $0 : $0 / 24 },
                             cap: cap, auto: auto, tint: accent, muted: palette.muted)
                    .id(item.id + signal.post.absoluteString)
            } else if signal.conflict && signal.active(at: model.now) && item.id == item.quota.account {
                note("The reset trackers disagree. Plan around your scheduled reset.")
            }
        }
    }

    @ViewBuilder func importantUpdates(compact: Bool) -> some View {
        let providers = Set(model.quotas.map(\.state.provider))
        let updates = model.labUpdates.filter {
            (!compact || $0.kind == .boost) && providers.contains($0.provider) && $0.visible(at: model.now)
        }.sorted { $0.date > $1.date }
        if model.config.insights.resetNews != false && model.config.insights.labNews != false && !updates.isEmpty {
            panel {
                Text(compact ? "Temporary limits" : "From the labs").font(.system(size: 16, weight: .semibold))
                let layout = compact ? AnyLayout(HStackLayout(alignment: .top, spacing: 12)) : AnyLayout(VStackLayout(spacing: 12))
                layout {
                    ForEach(updates.prefix(compact ? 2 : 5)) { update in
                        HStack(spacing: 10) {
                            Image(systemName: update.kind == .boost ? "bolt.circle.fill" : "sparkles")
                                .foregroundStyle(providerInk(update.provider)).frame(width: 18)
                            VStack(alignment: .leading, spacing: 3) {
                                Link(destination: update.url) {
                                    Text(update.title + " ↗").font(.system(size: 13, weight: .semibold))
                                }.fixedSize(horizontal: false, vertical: true)
                                note(update.subtitle)
                            }
                            Spacer(minLength: 0)
                            if !compact, let preview = model.onPreview {
                                Button {
                                    let event = CelebrationEvent(update: update, at: model.now)
                                    preview(event, model.config.celebrations[event.kind])
                                } label: { Image(systemName: "play.circle") }
                                .buttonStyle(.plain).accessibilityLabel("Replay " + update.title)
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct ScenarioView: View {
    let plan: ResetScenario
    let observed: Double?
    let cap: QuotaInsight?
    let auto: Bool
    let tint, muted: Color
    @State private var risk = 0.0
    private var spend: Double { plan.normalSpend + risk * plan.atRisk }
    private func pct(_ value: Double) -> String { value.formatted(.percent.precision(.fractionLength(0...(value < 0.01 ? 2 : 1)))) }

    var body: some View {
        let signal = plan.signal
        let time = DisplayFormatter().dayDateTime(signal.deadline)
        let pace = abs(plan.earlyLead) < 60 ? "on pace" :
            PaceOutlook.span(abs(plan.earlyLead)) + (plan.earlyLead > 0 ? " over pace" : " under pace")
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("If Codex resets by \(time)", systemImage: "clock.badge.questionmark").font(.headline)
                Spacer(minLength: 4)
                Text(String(format: "%.1f× the scheduled pace", plan.multiplier))
                    .font(.system(size: 13, weight: .bold)).foregroundStyle(tint)
            }
            HStack(spacing: 12) {
                Text("Scheduled  \(pct(plan.normalRate))/h")
                Image(systemName: "arrow.right").foregroundStyle(muted)
                Text("Early  \(pct(plan.earlyRate))/h").fontWeight(.semibold)
                Text(pace).foregroundStyle(muted)
                Spacer(minLength: 0)
                if let observed { Text("Using \(pct(observed))/h").foregroundStyle(muted) }
            }.monospacedDigit()
            if let observed, observed > plan.earlyRate {
                Label("At this rate you could run out \(PaceOutlook.span((plan.earlyHours - plan.left / observed) * 3600)) before the early deadline.", systemImage: "exclamationmark.triangle")
                    .fontWeight(.medium)
            }
            HStack(spacing: 5) {
                Link(signal.source == .both ? "Two trackers · one post ↗" : signal.source.rawValue + " ↗", destination: signal.post)
                if let score = signal.score { Text("· Signal \(score)/100") }
                Text("· Account unconfirmed")
            }.foregroundStyle(muted)
            if auto { Label("Auto reset is on. Running low may spend a manual reset first.", systemImage: "ticket").fontWeight(.medium) }
            if let cap {
                Text("Separate \(cap.state.label) limit · \(pct(max(0, 1 - cap.used))) left until \(cap.window.map { DisplayFormatter().dayTime($0.end) } ?? "reset")")
            }
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 7) {
                    Slider(value: $risk, in: 0...1) { Text("Extra usage") }
                        .accessibilityValue(pct(spend) + " of the week before the deadline")
                    Text("Use \(pct(spend)) by then at \(pct(spend / plan.earlyHours))/h. If it misses, \(pct(max(0, plan.left - spend))) remains for \(PaceOutlook.span((plan.normalHours - plan.earlyHours) * 3600)) (\(pct(plan.remainingDailyBudget(spending: spend)))/day).")
                        .monospacedDigit().fontWeight(.medium)
                    Text("The signal rates the wording of the post. Your eligibility and the time may change. Each percentage here is a share of the weekly limit.")
                        .foregroundStyle(muted)
                    HStack {
                        Link("codex-reset.com ↗", destination: URL(string: "https://codex-reset.com/")!)
                        Link("codex-resets.com ↗", destination: URL(string: "https://codex-resets.com/")!)
                        Text("Updated " + DisplayFormatter().dayTime(signal.checked)).foregroundStyle(muted)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 7)
            } label: {
                Text("Plan for a miss · \(pct(plan.normalSpend)) to spend at even pace, up to \(pct(plan.atRisk)) extra at risk")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.font(.system(size: 12)).tint(tint)
            .padding(14).background(tint.opacity(0.075), in: RoundedRectangle(cornerRadius: 12))
    }
}
