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
    var surface: Color { dark ? Color(white: 0.132) : .white }
    var background: Color { dark ? Color(white: 0.093) : Color(red: 0.957, green: 0.958, blue: 0.965) }
    var rule: Color { Color.primary.opacity(dark ? 0.115 : 0.105) }
    var appearance: Appearance { dark ? .dark : .light }
    /// The brand colour exactly as the menu bar icon draws it on this appearance (`BrandInk`).
    func ink(_ rgba: RGBA) -> Color { Color(rgba.allowanceColor(appearance)) }
    var burnText: Color { Color(IndicatorInk.burnText(appearance)) }
    var overText: Color { Color(IndicatorInk.overText(appearance)) }
    func money(_ v: Double) -> String {
        if v > 0 && v < 0.01 { return "<$0.01" }
        return v.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")).precision(.fractionLength(v < 10 ? 2 : 0)))
    }
    func count(_ n: Int64) -> String {
        n < 1000 ? String(n) : n.formatted(.number.notation(.compactName).precision(.significantDigits(2...3)))
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "gauge.with.dots.needle.50percent").font(.title2).foregroundStyle(.secondary)
                Text("RingBar").font(.system(size: 18, weight: .semibold))
                Divider().frame(height: 18)
                Text(model.page.rawValue).foregroundStyle(.secondary)
                if model.history is FixtureHistory { note("Sample history") }
                Spacer()
                segments(ScopeFilter.allCases, selection: $model.scope, title: { $0.title })
                if model.page != .settings {
                    segments(DashboardRange.allCases, selection: $model.range, title: { $0.rawValue })
                }
            }.padding(.horizontal, 20).frame(height: 56).background(surface)
            Divider()
            HStack(spacing: 4) {
                ForEach(DashboardPage.allCases, id: \.self) { page in
                    Button { model.page = page } label: {
                        Label(page.rawValue, systemImage: page.symbol).font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 11).frame(height: 28)
                            .foregroundStyle(page == model.page ? Color.accentColor : Color.secondary)
                            .background(page == model.page ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 7))
                    }.buttonStyle(.plain).accessibilityAddTraits(page == model.page ? .isSelected : [])
                }
                Spacer()
                if model.onRefresh != nil && model.page != .settings {
                    Button { model.onRefresh?() } label: { Image(systemName: "arrow.clockwise") }.help("Refresh usage")
                }
            }.padding(.horizontal, 16).frame(height: 44).background(surface)
            Divider()
            if model.page == .settings {
                if expanded { settingsContent } else { ScrollView { settingsContent } }
            } else if let error = model.error {
                ContentUnavailableView("History unavailable", systemImage: "exclamationmark.circle", description: Text(error))
            } else if !model.ready {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.subscriptions.isEmpty && model.points.isEmpty && model.buckets.isEmpty && model.config.reports.filter({ model.scope.includes($0.scope) && $0.enabled != false }).isEmpty {
                ContentUnavailableView(model.scope == .work ? "No work subscriptions in the config yet" : "No subscriptions yet",
                                       systemImage: "rectangle.stack", description: Text("Use Settings to assign subscriptions to this profile."))
            } else if expanded {
                pageContent
            } else {
                ScrollView { pageContent }.id(model.page)
            }
        }.background(background)
        .preferredColorScheme(model.config.insights.theme == .dark ? .dark : model.config.insights.theme == .light ? .light : nil)
        .tint(model.config.insights.accent == .ocean ? .teal : model.config.insights.accent == .ember ? .orange : .accentColor)
        .task(id: Query(scope: model.scope, range: model.range, updated: model.now)) {
            if !expanded { await model.load() }
        }
    }
    var settingsContent: some View {
        DashboardSettings(model: model, draft: model.config).id(model.configVersion)
    }
    @ViewBuilder var pageContent: some View {
        switch model.page {
        case .overview: columns
        case .limits: limitsPage
        case .burn, .pace: trendsPage
        case .cost, .tokens: usagePage
        case .settings: EmptyView()
        }
    }
    private struct Query: Hashable { let scope: ScopeFilter; let range: DashboardRange; let updated: Date }

    func segments<T: Hashable>(_ choices: [T], selection: Binding<T>, title: @escaping (T) -> String) -> some View {
        HStack(spacing: 1) {
            ForEach(choices, id: \.self) { choice in
                Button { selection.wrappedValue = choice } label: {
                    Text(title(choice)).font(.system(size: 12, weight: selection.wrappedValue == choice ? .semibold : .regular))
                        .padding(.horizontal, 9).frame(height: 23)
                        .background(selection.wrappedValue == choice ? surface : .clear, in: RoundedRectangle(cornerRadius: 4))
                }.buttonStyle(.plain).accessibilityAddTraits(selection.wrappedValue == choice ? .isSelected : [])
            }
        }.padding(3).background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 6))
    }
    var columns: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack { Text("Current windows").font(.headline); Spacer(); Text("\(model.cards.count)").foregroundStyle(.secondary) }
                ForEach(model.cards, id: \.id) { state in card(state) }
            }.padding(16).frame(width: 234)
            Rectangle().fill(rule).frame(width: 1)
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text(model.range == .all ? "All recorded history" : model.range == .day ? "Last 24 hours" : "Last \(model.range.days ?? 30) days").font(.system(size: 26, weight: .semibold))
                    Spacer()
                    if model.history is FixtureHistory { note("Sample history") }
                    if let date = model.cards.compactMap({ $0.snapshot?.observedAt }).max() {
                        Text("Updated " + DisplayFormatter.age(model.now.timeIntervalSince(date))).font(.caption).foregroundStyle(.secondary)
                    }
                }
                historyPanel
                HStack(alignment: .top, spacing: 12) { volumePanel(false); volumePanel(true) }
                outcomesPanel
                modelsPanel
            }.padding(18).frame(maxWidth: .infinity)
        }.fixedSize(horizontal: false, vertical: true)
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
        return Canvas { context, size in
            var even = Path()
            even.move(to: .init(x: 0, y: size.height))
            even.addLine(to: .init(x: size.width, y: 0))
            context.stroke(even, with: .color(.secondary.opacity(0.65)), style: StrokeStyle(lineWidth: 1, dash: [2,2]))
            var line = Path()
            for (index, p) in data.enumerated() {
                let pt = CGPoint(x: size.width * w.elapsedFraction(at: p.at), y: size.height * (1 - p.used))
                if index == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
            }
            context.stroke(line, with: .color(ink(s.color)), lineWidth: 2)
        }.frame(width: 64, height: 25).accessibilityLabel("Current usage against even pace")
    }
    func panel<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9, content: content).padding(14)
            .frame(maxWidth: .infinity, alignment: .leading).background(surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(rule))
    }
    func note(_ text: String) -> some View { Text(text).font(.caption).foregroundStyle(.secondary) }
    func dot(_ label: String, _ color: Color) -> some View {
        HStack(spacing: 4) { Circle().fill(color).frame(width: 6,height: 6); Text(label).font(.caption).foregroundStyle(.secondary) }
    }

    /// Small multiples: one lane per subscription on a shared time axis. Each lane has its used % as a step line
    /// over a soft area, a dashed even-pace diagonal per window (0 % at the window's start, 100 % at its reset), a
    /// faint rule at each reset so the drop reads, and the latest value as a pill at the end.
    var historyPanel: some View {
        let groups = Dictionary(grouping: model.points, by: \.subscriptionID)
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
                if model.points.contains(where: \.backfilled) { note("Earlier readings include usage reconstructed from local logs.") }
            }
        }
    }

    static let laneLabel: CGFloat = 118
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
        let steps = samples(points)
        let paces = paceSegments(points)
        let resets = Array(Set(points.compactMap(\.windowStart))).filter { $0 > model.from && $0 < model.now }.sorted()
        let last = points.last
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                Text(windowNoun(points)).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            }.frame(width: Self.laneLabel, alignment: .leading)
            Chart {
                ForEach(resets, id: \.self) { r in
                    RuleMark(x: .value("Reset", r)).foregroundStyle(Color.primary.opacity(dark ? 0.16 : 0.12))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                }
                ForEach(paces) { w in
                    LineMark(x: .value("Date", w.start), y: .value("Even pace", w.from), series: .value("Series", "pace\(w.id)"))
                        .foregroundStyle(Color.primary.opacity(dark ? 0.42 : 0.38))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    LineMark(x: .value("Date", w.end), y: .value("Even pace", w.to), series: .value("Series", "pace\(w.id)"))
                        .foregroundStyle(Color.primary.opacity(dark ? 0.42 : 0.38))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
                ForEach(steps, id: \.point.at) { sample in
                    AreaMark(x: .value("Date", sample.point.at), y: .value("Used", sample.point.used),
                             series: .value("Series", "area\(sample.series)"), stacking: .unstacked)
                        .interpolationMethod(.stepEnd).foregroundStyle(color.opacity(dark ? 0.2 : 0.16))
                    LineMark(x: .value("Date", sample.point.at), y: .value("Used", sample.point.used),
                             series: .value("Series", "used\(sample.series)"))
                        .interpolationMethod(.stepEnd).foregroundStyle(color).lineStyle(StrokeStyle(lineWidth: 1.6))
                }
                if let last {
                    PointMark(x: .value("Date", last.at), y: .value("Used", last.used)).symbolSize(22).foregroundStyle(color)
                }
            }
            .chartXScale(domain: model.from...model.now).chartYScale(domain: 0...1)
            .chartYAxis { AxisMarks(values: [0.0, 1.0]) { _ in AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)) } }
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { _ in AxisGridLine() } }
            .chartPlotStyle { $0.clipped() }
            .frame(height: 38).padding(.vertical, 5)
            .accessibilityLabel("\(name): used share of each window over time" + (last.map { ", now \(DisplayFormatter.percent($0.used))" } ?? ""))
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
    struct Sample { let point: UsagePoint; let series: Int }
    func samples(_ points: [UsagePoint]) -> [Sample] {
        // Keep steps and their endpoints. Break the series across missing buckets.
        var result: [Sample] = [], series = 0
        for (i, p) in points.enumerated() {
            if i > 0 && p.at.timeIntervalSince(points[i-1].at) > model.range.resolution * 1.8 { series += 1 }
            if i == 0 || i == points.count - 1 || points[i-1].used != p.used || points[i+1].used != p.used ||
                points[i+1].at.timeIntervalSince(p.at) > model.range.resolution * 1.8 ||
                p.at.timeIntervalSince(points[i-1].at) > model.range.resolution * 1.8 {
                result.append(Sample(point: p, series: series))
            }
        }
        return result
    }
    /// A model's colour: its provider's brand ink, stepped in OKLCH lightness by the model's rank in that provider's
    /// spend, so Claude's models read as three shades of terracotta and Codex's as two of green.
    func modelInk(_ name: String, provider: String) -> Color {
        guard let sub = model.subscriptions.first(where: { $0.provider.rawValue == provider }) else { return .secondary }
        let siblings = model.models.filter { $0.provider == provider }.map(\.model)
        let rank = Double(siblings.firstIndex(of: name) ?? 0)
        var lch = BrandInk.lch(sub.rgba, appearance)
        lch.l += (dark ? -0.11 : 0.12) * rank
        return Color(RGBA.gamutMapped(lch))
    }

    func subscriptionInk(_ id: String) -> Color {
        model.subscriptions.first { $0.id == id }.map { ink($0.rgba) } ?? model.quotas.first { $0.id == id }.map { ink($0.state.color) } ?? .secondary
    }

    struct Bar: Identifiable {
        let at: Date
        let group: String
        let amount: Double
        var id: Self { self }
    }
    func volumePanel(_ dollars: Bool) -> some View {
        let perModel = byModel
        let grouped = Dictionary(grouping: model.analysisBuckets, by: \.start)
        let bars: [Bar] = grouped.keys.sorted().flatMap { date in
            Dictionary(grouping: grouped[date] ?? [], by: { perModel ? $0.model : $0.provider })
                .sorted { $0.key < $1.key }.compactMap { group, buckets in
                    let values = buckets.compactMap { dollars ? model.values[$0] : Double($0.total) }
                    return values.isEmpty ? nil : Bar(at: date, group: group, amount: values.reduce(0, +))
                }
        }
        let groups = Set(bars.map(\.group)).sorted()
        let total = bars.reduce(0) { $0 + $1.amount }
        let colors: [Color] = groups.enumerated().map { i, group in
            if !perModel, let sub = model.subscriptions.first(where: { $0.provider.rawValue == group }) { return ink(sub.rgba) }
            if perModel, let provider = bars.first(where: { $0.group == group }).flatMap({ bar in
                model.buckets.first { $0.model == bar.group }?.provider }) {
                return modelInk(group, provider: provider)
            }
            return [Color.orange, .teal, .purple, .blue, .pink][i % 5]
        }
        return panel {
            HStack {
                Text(dollars ? "API-equivalent value" : "Tokens burnt").font(.headline)
                Spacer()
                if model.page != .overview || !dollars {
                    Button { byModel.toggle() } label: {
                        HStack(spacing: 3) { Text(byModel ? "By model" : "By provider"); Image(systemName: "chevron.up.chevron.down").imageScale(.small) }
                    }
                        .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                        .help("Switch token grouping between provider and model")
                }
            }
            if bars.isEmpty { note(model.analysisBuckets.isEmpty ? "No token records in this period." : "No price available for these models.") }
            else {
                Text(dollars ? money(total) : count(Int64(total))).font(.system(size: 25, weight: .semibold)).monospacedDigit()
                Chart(bars) { b in
                    BarMark(x: .value("Date", b.at, unit: model.range == .day ? .hour : .day), y: .value(dollars ? "USD" : "Tokens", b.amount))
                        .foregroundStyle(by: .value("Group", b.group))
                }.chartForegroundStyleScale(domain: groups, range: colors).chartLegend(.hidden)
                    .chartXAxis { timeAxis }
                    .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { AxisGridLine(); AxisValueLabel(format: FloatingPointFormatStyle<Double>.number.notation(.compactName)) } }
                    .frame(height: model.page == .overview ? 68 : 164).accessibilityLabel(dollars ? "API-equivalent value by provider" : "Token usage by " + (perModel ? "model" : "provider"))
                if dollars && model.planCost > 0 && (model.page == .overview || model.providerFilter == nil) {
                    note("Plans with prices · ≈ " + money(model.comparableValue) + " of API value vs " + money(model.planCost) + " of plan cost " +
                         periodPhrase + " (" +
                         (model.comparableValue / model.planCost).formatted(.number.precision(.fractionLength(1))) + "×)")
                }
                if model.page != .overview || !dollars || model.planCost == 0 {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: perModel ? 180 : 102), alignment: .leading)]) {
                        ForEach(groups.indices, id: \.self) { i in dot(groups[i], colors[i]) }
                    }
                }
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
                ViewThatFits(in: .horizontal) {
                    outcomeGrid(ids).fixedSize(horizontal: true, vertical: false)
                    ScrollView(.horizontal) { outcomeGrid(ids) }.scrollBounceBehavior(.basedOnSize)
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
                    dot(model.label(id), subscriptionInk(id))
                    let windows = groups[id] ?? []
                    ForEach(0..<(columns - windows.count), id: \.self) { _ in Color.clear.frame(width: 62, height: 1) }
                    ForEach(windows.sorted { $0.windowStart < $1.windowStart }, id: \.windowStart) { w in
                        let label = w.ending == .unknownFinal ? "Unknown" : DisplayFormatter.percent(w.finalUsed) + (w.ending == .running ? " live" : "")
                        VStack(alignment: .leading, spacing: 3) {
                            Text(w.windowEnd.formatted(.dateTime.day().month(.abbreviated))).font(.system(size: 9)).foregroundStyle(.secondary)
                            Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(w.ending == .final ? Color.primary : .secondary)
                            Capsule().fill(rule).frame(width: 62,height: 3).overlay(alignment: .leading) {
                                if w.ending != .unknownFinal {
                                    Capsule().fill(subscriptionInk(id).opacity(w.ending == .running ? 0.55 : 1))
                                        .frame(width: 62 * min(1, max(0, w.finalUsed)))
                                }
                            }
                        }.help(w.windowEnd.formatted(date: .abbreviated, time: .shortened) + " · " + label)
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
                            Text(t.unpriced ? "Unpriced" : money(t.value)).fontWeight(.medium)
                        }
                    }
                }.font(.system(size: 11)).monospacedDigit().frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.models.contains(where: \.unpriced) { note("API totals include priced tokens only.") }
            if !model.noLogs.isEmpty { Divider(); note("No local token logs · " + model.noLogs.joined(separator: ", ")) }
        }
    }
}
extension DashboardView.Bar: Hashable {}
