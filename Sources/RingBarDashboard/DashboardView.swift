import SwiftUI
import Charts
import RingBarCore

extension Color {
    init(_ rgba: RGBA) { self.init(.sRGB, red: rgba.r, green: rgba.g, blue: rgba.b, opacity: rgba.a) }
}

@MainActor public struct DashboardView: View {
    @Bindable var model: DashboardModel
    @Environment(\.colorScheme) var scheme
    @State var byModel = false
    let expanded: Bool
    public init(model: DashboardModel, expanded: Bool = false) {
        self.model = model
        self.expanded = expanded
    }

    var dark: Bool { scheme == .dark }
    @Environment(\.accessibilityReduceMotion) var systemMotion
    var reduceMotion: Bool { model.config.celebrations.reducesMotion(system: systemMotion) }
    @Namespace var placement
    @State var spin = 0.0
    @State var usageGroup = UsageGroup.accounts
    @State var focusedTrace: String?
    @State var hoveredTrace: String?
    @State var showIndividualReadings = false
    @State var allResets = false
    @State var scroll = ScrollPosition(edge: .top)
    var surface: Color { palette.paper }
    var background: Color { palette.canvas }
    var rule: Color { palette.line }
    var appearance: Appearance { dark ? .dark : .light }
    /// The brand colour exactly as the menu bar icon draws it on this appearance (`BrandInk`).
    func ink(_ rgba: RGBA) -> Color { Color(rgba.allowanceColor(appearance)) }
    var burnText: Color { palette.positive }
    var overText: Color { palette.alert }
    func money(_ v: Double) -> String { model.currency.money(v) }
    func count(_ n: Int64) -> String {
        n < 1000 ? String(n) : n.formatted(.number.notation(.compactName).precision(.significantDigits(2...3)))
    }

    public var body: some View {
        HStack(spacing: 0) {
            sidebar
            VStack(spacing: 0) {
                toolbar
                Group {
                    if model.page == .settings {
                        if expanded { settingsContent } else { ScrollView { settingsContent } }
                    } else if let error = model.error {
                        ContentUnavailableView("History unavailable", systemImage: "exclamationmark.circle", description: Text(error))
                    } else if !model.ready {
                        VStack(spacing: 12) {
                            if !reduceMotion { ProgressView().controlSize(.small) }
                            note("Loading " + model.scope.title.lowercased() + " history…")
                        }
                    } else if model.subscriptions.isEmpty && model.points.isEmpty && model.buckets.isEmpty && activeReports.isEmpty {
                        ContentUnavailableView {
                            Label(model.scope == .work ? "No work accounts yet" : "No accounts yet", systemImage: "rectangle.stack")
                        } description: { Text("Assign a subscription or a usage report to this profile.") }
                        actions: { Button("Open Settings") { model.page = .settings } }
                    } else if expanded {
                        pageContent
                    } else {
                        let here = model.place
                        ScrollView { pageContent }.id(model.page == .burn ? model.selected ?? model.accountFilter : nil)
                            .scrollPosition($scroll)
                            .onScrollGeometryChange(for: Double.self, of: { $0.contentOffset.y + $0.contentInsets.top }) { _, y in model.offsets[here] = y }
                            .onAppear { scroll = ScrollPosition(y: model.takeReturnOffset()) }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: model.ready ? .top : .center)
                .id(model.page)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 5)))
                .animation(expanded ? nil : .easeOut(duration: 0.19), value: model.page)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.foregroundStyle(palette.text).background(background)
        .onChange(of: model.place) { old, _ in model.left(old) }
        .onChange(of: model.page) { clearFocus() }
        .onChange(of: model.scope) { clearFocus() }
        .onChange(of: model.range) { clearFocus() }
        .onChange(of: model.selected) { clearFocus() }
        .onChange(of: model.weeklyOnly) { clearFocus() }
        .onChange(of: model.accountFilter) { clearFocus() }
        .preferredColorScheme(model.config.insights.theme == .dark ? .dark : model.config.insights.theme == .light ? .light : nil)
        .tint(accent)
        .environment(\.dashboardStill, reduceMotion || expanded)
        .task(id: Query(scope: model.scope, range: model.range, revision: model.historyRevision, rawTotals: model.needsRawTotals)) {
            // A sample write and a short token import often finish within one frame.
            if model.ready, model.historyRevision > 0 {
                do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
            }
            if !expanded { await model.load() }
        }
    }
    var settingsContent: some View {
        DashboardSettings(model: model, draft: model.config).id(model.configVersion)
    }
    @ViewBuilder var pageContent: some View {
        switch model.page {
        case .overview: overviewPage
        case .history: columns
        case .limits: limitsPage
        case .resets: resetsPage
        case .burn, .pace: trendsPage
        case .cost, .tokens: usagePage
        case .settings: EmptyView()
        }
    }
    private struct Query: Hashable { let scope: ScopeFilter; let range: DashboardRange; let revision: Int; let rawTotals: Bool }

    func clearFocus() { hoveredTrace = nil; focusedTrace = nil }

    var columns: some View {
        VStack(alignment: .leading, spacing: 16) {
            historyPanel
            HStack(alignment: .top, spacing: 14) { volumePanel(false); volumePanel(true) }
            outcomesPanel
            if !model.cards.isEmpty {
                Text("Current windows").font(.title3.bold())
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 195), alignment: .top)], spacing: 10) {
                    ForEach(model.cards, id: \.id) { state in card(state) }
                }
            }
            modelsPanel
        }.padding(.horizontal, 24).padding(.bottom, 24)
    }
    /// "over the last 24 hours", "over these 30 days", "over these 12.5 days" (All, measured from the first sample).
    var periodPhrase: String {
        if model.range == .day { return "over the last 24 hours" }
        return "over these " + model.days.formatted(.number.precision(.fractionLength(0...1))) + " days"
    }

    func card(_ s: SubscriptionState) -> some View {
        let confirmed = QuotaInsight(s, config: model.config, now: model.now).confirmed
        let pace = confirmed ? s.pace : nil
        let active = confirmed && Attention.score(s) >= 2
        let burn = pace?.status == .burn
        let tone: Color = !active ? .secondary : burn ? burnText : overText
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Circle().fill(ink(s.color)).frame(width: 7,height: 7)
                Text(s.label).font(.system(size: 13, weight: .semibold))
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(s.isUnlimited ? "Unlimited" : s.remaining.map(DisplayFormatter.percent) ?? "—").font(.system(size: 23, weight: .medium)).monospacedDigit()
                if s.remaining != nil && !s.isUnlimited { Text("left").foregroundStyle(.secondary) }
                Spacer()
                if let w = s.snapshot?.window { spark(s, w) }
            }
            HStack(spacing: 4) {
                if active {
                    let wedge = Shade.indicator(burn: burn, position: 1, opacity: 1, appearance: appearance).withAlpha(1)
                    Text(burn ? "▼" : "▲").font(.system(size: 8, weight: .bold)).foregroundStyle(Color(wedge))
                }
                Text(s.isUnlimited ? "Unlimited plan" : (s.used ?? 0) >= 1 ? "Used up"
                     : pace?.status.rawValue ?? (s.snapshot?.note == "week starts on first use" ? "Week starts on first use" : "Pace unknown"))
                    .foregroundStyle(tone).font(.system(size: 11, weight: .semibold))
            }
            if s.freshness == .stale, let age = s.age {
                Text("Reading " + DisplayFormatter.age(age).replacingOccurrences(of: " ago", with: "") + " old · stale")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let unused = pace?.unusedAtReset { Text("~" + DisplayFormatter.percent(unused) + " unused at reset").font(.caption) }
            if case let .runsOut(at, _) = pace?.projection {
                Text(at <= model.now ? "Projected run-out ~" + DisplayFormatter().dayTime(at) + " has passed"
                                     : "Runs out ~" + DisplayFormatter().dayTime(at)).font(.caption)
            }
            if pace?.projection == .usedUp { Text("Allowance used up").font(.caption) }
            if pace?.projection == .tooEarly { Text("Too early to project").font(.caption) }
            if confirmed, let w = s.snapshot?.window, let used = s.used {
                Text(DisplayFormatter.percent(used) + " used · resets in " + DisplayFormatter.duration(w.end.timeIntervalSince(model.now)))
                    .foregroundStyle(.secondary).font(.caption)
            }
        }.padding(11).frame(maxWidth: .infinity, alignment: .leading)
            .opacity(s.freshness == .stale ? 0.72 : 1)
            .background { RoundedRectangle(cornerRadius: 9).fill(surface).overlay { RoundedRectangle(cornerRadius: 9).fill(active ? tone.opacity(dark ? 0.065 : 0.045) : .clear) } }
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(active ? tone.opacity(0.31) : rule))
    }
    func spark(_ s: SubscriptionState, _ w: UsageWindow) -> some View {
        let data = (model.currentPoints[s.id] ?? []).filter { $0.windowStart == w.start }
        let trace = TraceGeometry(data, pace: false, resolution: model.currentResolution, span: w.duration,
                                  joining: max(TraceGeometry.stepped, w.duration / 40), until: model.now)
        return Canvas { context, size in
            var even = Path()
            even.move(to: .init(x: 0, y: size.height))
            even.addLine(to: .init(x: size.width, y: 0))
            context.stroke(even, with: .color(palette.muted.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [4,4]))
            trace.draw(in: &context, color: ink(s.color), width: 1.75, area: 0.14, baseline: size.height,
                       x: { size.width * w.elapsedFraction(at: $0) }, y: { size.height * (1 - min(1,$0)) })
        }.frame(width: 55, height: 24).accessibilityLabel("Current usage against even pace")
    }
    func panel<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content).padding(18)
            .frame(maxWidth: .infinity, alignment: .leading).modifier(Paper())
    }
    func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(palette.muted)
    }
    func dot(_ label: String, _ color: Color) -> some View {
        HStack(spacing: 4) { Circle().fill(color).frame(width: 6,height: 6); Text(label).font(.caption).foregroundStyle(.secondary) }
    }

    /// One trace per subscription, on the same time axis. Each lane shows the observed used share
    /// over a soft area, a dashed even-pace diagonal per window (0 % at the window's start, 100 % at its reset), a
    /// faint rule at each reset so the drop reads, and the latest value as a pill at the end.
    var historyPanel: some View {
        let groups = model.pointsByLimit
        let configured = model.subscriptions.map(\.id).filter { groups[$0] != nil }
        let ids = configured + groups.keys.filter { !configured.contains($0) }.sorted()
        return panel {
            HStack(alignment: .firstTextBaseline) {
                Text("Usage history").font(.headline)
                Text("Used % of each window · dashed line is even pace").font(.caption).foregroundStyle(.secondary)
                Spacer()
                note(model.from.formatted(.dateTime.day().month(.abbreviated)) + " – " + model.now.formatted(.dateTime.day().month(.abbreviated).year()))
            }
            if ids.isEmpty { note("Usage history appears after the first reading.") } else {
                VStack(spacing: 0) {
                    ForEach(ids, id: \.self) { id in
                        lane(id, groups[id] ?? [])
                        Rectangle().fill(rule.opacity(0.6)).frame(height: 1).padding(.leading, Self.laneLabel + 10)
                    }
                    HStack(spacing: 10) {
                        Color.clear.frame(width: Self.laneLabel, height: 1)
                        Chart { RuleMark(y: .value("Base", 0)).foregroundStyle(.clear) }
                            .chartXScale(domain: model.from...model.now).chartYAxis(.hidden).chartXAxis { timeAxis }
                            .frame(height: 22).accessibilityHidden(true)
                        Color.clear.frame(width: Self.lanePill, height: 1)
                    }
                }
                if model.points.contains(where: \.stale) { note("* Last available reading was stale. Curves use fresh observations only.") }
                if model.points.contains(where: \.backfilled) { note("Earlier readings include usage reconstructed from local logs.") }
            }
        }
    }

    static let laneLabel: CGFloat = 137
    static let lanePill: CGFloat = 58

    struct PaceSegment: Identifiable {
        let id: Int
        let start: Date, end: Date
        let from: Double, to: Double
    }

    /// Each window's even-pace line, clipped to the visible range.
    func paceSegments(_ points: [UsagePoint]) -> [PaceSegment] {
        var seen = Set<Date>()
        var result: [PaceSegment] = []
        for p in points {
            guard let start = p.windowStart, let end = p.windowEnd, seen.insert(start).inserted else { continue }
            let length = end.timeIntervalSince(start)
            guard length > 0 else { continue }
            let a = max(start, model.from), b = min(end, model.now)
            guard a < b else { continue }
            result.append(PaceSegment(id: result.count, start: a, end: b,
                                      from: a.timeIntervalSince(start) / length, to: b.timeIntervalSince(start) / length))
        }
        return result
    }

    func windowNoun(_ points: [UsagePoint]) -> String {
        guard let p = points.last, let start = p.windowStart, let end = p.windowEnd else { return "No window" }
        let days = end.timeIntervalSince(start) / 86_400
        return days >= 25 ? "Monthly window" : days >= 6 ? "Weekly window" : DisplayFormatter.duration(days * 86_400) + " window"
    }

    func lane(_ id: String, _ points: [UsagePoint]) -> some View {
        let color = subscriptionInk(id)
        let name = model.label(id)
        let paces = paceSegments(points)
        let from = model.from
        let span = max(1, model.now.timeIntervalSince(from))
        let trace = TraceGeometry(points, pace: false, resolution: model.sampleResolution, span: span,
                                  joining: TraceGeometry.joining(span: span), until: model.now)
        let last = points.last
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(TraceLine.shortName(name)).font(.system(size: 12, weight: .semibold)).lineLimit(2).help(name)
                note(windowNoun(points))
            }.frame(width: Self.laneLabel, alignment: .leading)
            Canvas { ctx, size in
                func x(_ d: Date) -> CGFloat { d.timeIntervalSince(from) * size.width / span }
                func y(_ fraction: Double) -> CGFloat { size.height * (1 - min(1, max(0, fraction))) }
                for w in paces {
                    var even = Path()
                    even.move(to: .init(x: x(w.start), y: y(w.from)))
                    even.addLine(to: .init(x: x(w.end), y: y(w.to)))
                    ctx.stroke(even, with: .color(palette.muted.opacity(0.48)), style: .init(lineWidth: 1, dash: [5,4]))
                }
                for at in trace.resets where at > model.from && at < model.now {
                    ctx.fill(Path(CGRect(x: x(at), y: 0, width: 1, height: size.height)), with: .color(rule))
                }
                trace.draw(in: &ctx, color: color, width: 2, area: 0.24, baseline: size.height, x: x, y: y)
            }.frame(height: 46).padding(.vertical, 9)
                .modifier(TraceReveal(preview: expanded))
                .accessibilityLabel("\(name) usage over time")
            HStack {
                Spacer(minLength: 0)
                if let last { pill(DisplayFormatter.percent(last.used) + (last.stale ? "*" : ""), color) }
            }.frame(width: Self.lanePill)
        }
    }

    /// A small value pill in the brand's ink.
    func pill(_ text: String, _ color: Color) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold)).monospacedDigit()
            .foregroundStyle(dark ? Color.primary : color)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(color.opacity(dark ? 0.26 : 0.13), in: Capsule())
            .overlay(Capsule().strokeBorder(color.opacity(dark ? 0.5 : 0.35), lineWidth: 0.5))
    }

    var timeAxis: some AxisContent {
        AxisMarks(values: .automatic(desiredCount: 4)) { value in
            AxisGridLine()
            if let date = value.as(Date.self) {
                AxisValueLabel(collisionResolution: .greedy, horizontalSpacing: 4) {
                    Text(model.range == .day ? date.formatted(.dateTime.hour()) : date.formatted(.dateTime.day().month(.abbreviated)))
                        .fixedSize()
                }
            }
        }
    }
    /// A model's colour: its provider's brand ink, stepped in OKLCH lightness by the model's rank in that provider's
    /// spend, so Claude's models read as three shades of terracotta and Codex's as two of green.
    func modelInk(_ name: String, provider: String) -> Color {
        guard let sub = model.subscriptions.first(where: { $0.provider.rawValue == provider }) else { return .secondary }
        let siblings = model.models.filter { $0.provider == provider }.map(\.model)
        let rank = Double(siblings.firstIndex(of: name) ?? 0)
        var lch = BrandInk.lch(sub.rgba, appearance)
        // A long list takes smaller steps, so the last model is still visible against the page.
        let step = min(0.11, 0.33 / Double(max(1, siblings.count - 1)))
        lch.l += (dark ? -step : step) * rank
        return Color(RGBA.gamutMapped(lch))
    }

    func subscriptionInk(_ id: String) -> Color {
        model.subscriptions.first { $0.id == id }.map { ink($0.rgba) } ?? model.quotas.first { $0.id == id }.map { ink($0.state.color) } ?? .secondary
    }

    struct Bar: Identifiable, Hashable {
        let at: Date
        let group: String
        let amount: Double
        var id: Self { self }
    }
    func volumePanel(_ dollars: Bool) -> some View {
        panel {
            HStack {
                Text(dollars ? "API-equivalent value" : "Tokens").font(.headline)
                Spacer()
                if !dollars {
                    segments([false,true], selection: $byModel, title: { $0 ? "Model" : "Provider" })
                }
            }
            let total = model.buckets.reduce(0.0) { sum,b in sum + (dollars ? (model.values[b] ?? 0) : Double(b.total)) }
            let known = dollars ? !model.values.isEmpty : !model.buckets.isEmpty
            let text = !known ? "—" : dollars ? money(total) : count(Int64(total))
            marked(text).font(.system(size: 27, weight: .semibold, design: .rounded)).modifier(RollValue(text: text))
            volumeChart(dollars, compact: true)
            if dollars { planComparison }
        }
    }

    @ViewBuilder var planComparison: some View {
        let estimate = model.leverage
        if let multiple = estimate.multiple, let value = estimate.value, let fees = estimate.fees {
            HStack(spacing: 8) {
                pill(multiple.formatted(.number.precision(.fractionLength(1))) + "×", burnText)
                marked(money(value) + " of local API value vs " + money(fees) + " in fees " + periodPhrase +
                       ". Cloud work and other devices may be missing.")
                    .font(.caption).foregroundStyle(palette.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    func volumeChart(_ dollars: Bool, compact: Bool = false) -> some View {
        let rows = model.analysisBuckets
        let grouped = Dictionary(grouping: rows, by: \.start)
        let raw: [Bar] = grouped.keys.sorted().flatMap { date in
            Dictionary(grouping: grouped[date] ?? [], by: { byModel ? $0.model : $0.provider })
                .sorted { $0.key < $1.key }.compactMap { group, buckets in
                    let values = buckets.compactMap { dollars ? model.values[$0] : Double($0.total) }
                    return values.isEmpty ? nil : Bar(at: date, group: group, amount: values.reduce(0, +))
                }
        }
        let totals = Dictionary(grouping: raw, by: \.group).mapValues { $0.reduce(0) { $0 + $1.amount } }
        let ranks = totals.keys.sorted { (totals[$0] ?? 0, $0) > (totals[$1] ?? 0, $1) }
        let groups = ranks.count <= 7 ? ranks : Array(ranks.prefix(6)) + ["Other"]
        let bars = raw.map { groups.contains($0.group) ? $0 : Bar(at: $0.at, group: "Other", amount: $0.amount) }
        let colors: [Color] = groups.enumerated().map { i, group in
            if group == "Other" { return palette.muted }
            if !byModel, let sub = model.subscriptions.first(where: { $0.provider.rawValue == group }) { return ink(sub.rgba) }
            if !byModel && group == "foundry" { return Color(hex: dark ? 0xAE9BFF : 0x7455C7) }
            let keys = dark ? [0x918BFF, 0x52D9BE, 0xFFB16E, 0x60BDF5, 0xF487B2, 0xBBD784, 0xC8CBDF] :
                                [0x6053D6, 0x008D76, 0xD88132, 0x3182C4, 0xC44579, 0x75852B, 0x858AA8]
            return Color(hex: keys[i % keys.count])
        }
        let hourly = model.range == .day
        let currency = model.currency
        let displayed = dollars ? bars.map { Bar(at: $0.at, group: $0.group, amount: currency.displayAmount($0.amount)) } : bars
        let columns = VolumePlot.series(displayed, from: model.from, to: model.now, hourly: hourly, groups: groups)
        return Group {
            if bars.isEmpty {
                note(rows.isEmpty ? "No token records in this period." : "No price available for these models.")
            } else {
                VolumePlot(columns: columns, groups: groups, colors: colors, hourly: hourly,
                           compact: compact, preview: expanded, dollars: dollars, currencySymbol: currency.symbol, marker: currency.marker,
                           label: { dollars ? currency.formatDisplayAmount($0) : count(Int64($0)) })
                    .id([model.range.rawValue, model.providerFilter ?? "", byModel ? "model" : "provider"])
            }
        }
    }

    var outcomesPanel: some View {
        let present = Set(model.outcomes.map(\.subscriptionID))
        let configured = model.subscriptions.map(\.id).filter(present.contains)
        let ids = configured + present.subtracting(configured).sorted()
        return panel {
            HStack { Text("How each window ended").font(.headline); Spacer(); note("Oldest to newest  →") }
            if ids.isEmpty { note("Window outcomes appear once usage has been recorded.") }
            else {
                HStack(alignment: .top, spacing: 18) {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(ids, id: \.self) { dot(model.label($0), subscriptionInk($0)).lineLimit(1).frame(height: 34) }
                    }.fixedSize()
                    // The newest windows matter most, so a long record starts scrolled to its end. A still picture can't
                    // scroll, and leaves a scroll view empty.
                    if expanded { outcomeGrid(ids).fixedSize().frame(maxWidth: .infinity, alignment: .trailing).clipped() } else {
                        ScrollView(.horizontal) { outcomeGrid(ids) }.defaultScrollAnchor(.trailing).scrollBounceBehavior(.basedOnSize)
                    }
                }
            }
        }
    }
    func outcomeGrid(_ ids: [String]) -> some View {
        let groups = Dictionary(grouping: model.outcomes, by: \.subscriptionID)
        let columns = groups.values.map(\.count).max() ?? 0
        return Grid(alignment: .leading, horizontalSpacing: 13, verticalSpacing: 7) {
            ForEach(ids, id: \.self) { id in
                GridRow {
                    let windows = groups[id] ?? []
                    ForEach(0..<(columns - windows.count), id: \.self) { _ in Color.clear.frame(width: 62, height: 34) }
                    ForEach(windows.sorted { $0.windowStart < $1.windowStart }, id: \.windowStart) { w in
                        let label = w.ending == .unknownFinal ? "Unknown" : DisplayFormatter.percent(w.finalUsed) + (w.ending == .running ? " live" : w.ending == .early ? " early" : "")
                        VStack(alignment: .leading, spacing: 3) {
                            Text(w.windowEnd.formatted(.dateTime.day().month(.abbreviated))).font(.system(size: 9)).foregroundStyle(.secondary)
                            Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(w.ending == .final || w.ending == .early ? Color.primary : .secondary)
                            Capsule().fill(rule).frame(width: 62,height: 3).overlay(alignment: .leading) {
                                if w.ending != .unknownFinal {
                                    Capsule().fill(subscriptionInk(id).opacity(w.ending == .running ? 0.55 : 1))
                                        .frame(width: 62 * min(1, max(0, w.finalUsed)))
                                }
                            }
                        }.frame(height: 34).help((w.ending == .early ? "Reset before " : "") + w.windowEnd.formatted(date: .abbreviated, time: .shortened) + " · " + label)
                    }
                }
            }
        }
    }
    var modelsPanel: some View {
        panel {
            Text("By model").font(.headline)
            if model.models.isEmpty { note("No model usage in this period.") } else {
                Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 7) {
                    GridRow {
                        ForEach(["Model", "Provider", "Input", "Output", "Cache read", "Cache write", "Requests", "API value"], id: \.self) { Text($0) }
                    }.font(.caption).foregroundStyle(.secondary)
                    Divider()
                    ForEach(model.models) { t in
                        GridRow {
                            HStack(spacing: 6) {
                                Circle().fill(modelInk(t.model, provider: t.provider)).frame(width: 6, height: 6)
                                Text(t.model)
                            }.gridColumnAlignment(.leading)
                            Text(t.provider.capitalized).gridColumnAlignment(.leading).foregroundStyle(.secondary)
                            ForEach([t.input, t.output, t.read, t.write, t.calls].indices, id: \.self) { i in
                                Text(count([t.input, t.output, t.read, t.write, t.calls][i]))
                            }
                            marked(t.unpriced ? "Unpriced" : money(t.value)).fontWeight(.medium)
                        }
                    }
                }.font(.system(size: 11)).monospacedDigit().frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.models.contains(where: \.unpriced) { note("API totals include priced tokens only.") }
            if !model.noLogs.isEmpty { Divider(); note("No local token logs · " + model.noLogs.joined(separator: ", ")) }
        }
    }
}
