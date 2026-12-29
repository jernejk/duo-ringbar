import SwiftUI
import RingBarCore

/// A lab's mark in one colour, or a dot for a provider without one.
struct BrandGlyph: View {
    let provider: ProviderKind
    let color: Color
    var size: CGFloat = 16

    var body: some View {
        if let mark = BrandMark(provider) {
            Path(mark.path(size: size)).fill(color, style: FillStyle(eoFill: true)).frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            Circle().fill(color).frame(width: size * 0.55, height: size * 0.55).frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

/// What's left, split into what this rate will still use before the reset (dots) and what would go unused (solid).
/// All dots means it runs out first. The tick is where an even pace would be.
struct OutlookBar: View {
    let outlook: PaceOutlook
    let ink: Color
    let alert: Color
    let palette: Palette

    var body: some View {
        Canvas { ctx, size in
            let height: CGFloat = 12, y = (size.height - height) / 2, width = size.width
            let track = Path(roundedRect: CGRect(x: 0, y: y, width: width, height: height), cornerRadius: height / 2)
            ctx.fill(track, with: .color(palette.text.opacity(0.075)))
            let left = min(1, outlook.left) * width
            if left > 0 {
                var inside = ctx
                inside.clip(to: track)
                let unused = outlook.projected.map { max(0, 1 - $0) } ?? outlook.left
                let solid = min(left, unused * width)
                inside.fill(Path(CGRect(x: 0, y: y, width: left, height: height)), with: .color(ink.opacity(palette.dark ? 0.24 : 0.2)))
                inside.fill(Path(CGRect(x: 0, y: y, width: solid, height: height)), with: .color(ink))
                var dots = Path()
                var x = solid + 4
                while x < left - 2 {
                    dots.addEllipse(in: CGRect(x: x - 1.6, y: y + height / 2 - 1.6, width: 3.2, height: 3.2))
                    x += 7
                }
                inside.fill(dots, with: .color(outlook.needsCare ? alert : ink))
            }
            if outlook.known, let window = outlook.quota.window {
                let x = min(max((1 - window.elapsedFraction(at: outlook.now)) * width, 1.5), width - 1.5)
                ctx.fill(Path(roundedRect: CGRect(x: x - 3, y: y - 4, width: 6, height: height + 8), cornerRadius: 3), with: .color(palette.paper))
                ctx.fill(Path(roundedRect: CGRect(x: x - 1.25, y: y - 4, width: 2.5, height: height + 8), cornerRadius: 1.25), with: .color(palette.text))
            }
        }.frame(height: 22).accessibilityHidden(true)
    }
}

/// The followed limits as concentric rings, like the menu bar icon: the arc is what's left, the notch an even pace.
private struct OutlookRings: View {
    let items: [PaceOutlook]

    var body: some View {
        Canvas { ctx, size in
            let line: CGFloat = 8, gap: CGFloat = 3.5
            for (i, item) in items.prefix(5).enumerated() {
                let radius = size.width / 2 - line / 2 - CGFloat(i) * (line + gap)
                guard radius > line else { break }
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let color = Color(item.quota.state.color.allowanceColor(.dark))
                func arc(_ from: Double, _ to: Double) -> Path {
                    Path { $0.addArc(center: center, radius: radius, startAngle: .degrees(from * 360 - 90), endAngle: .degrees(to * 360 - 90), clockwise: false) }
                }
                ctx.stroke(arc(0, 1), with: .color(.white.opacity(0.11)), lineWidth: line)
                guard item.known else { continue }
                if item.left > 0.004 {
                    ctx.stroke(arc(0, min(1, item.left)), with: .color(color), style: StrokeStyle(lineWidth: line, lineCap: .round))
                }
                if let window = item.quota.window {
                    let at = 1 - window.elapsedFraction(at: item.now)
                    ctx.stroke(arc(at - 0.012, at + 0.012), with: .color(Color(hex: 0x1C2340)), lineWidth: line + 1)
                    ctx.stroke(arc(at - 0.0045, at + 0.0045), with: .color(.white), lineWidth: line + 1)
                }
            }
        }.frame(width: 118, height: 118).accessibilityHidden(true)
    }
}

extension DashboardView {
    /// Weekly and longer limits, or exactly the starred ones.
    var overviewItems: [PaceOutlook] {
        PaceOutlook.ranked(model.quotas.filter { model.scope == .starred || !$0.short }.map(PaceOutlook.init))
    }

    var overviewPage: some View {
        let items = overviewItems
        return VStack(alignment: .leading, spacing: 16) {
            verdictHero(items)
            paceBoard(items)
            importantUpdates(compact: true)
            weekAhead(items)
            latestResets
            HStack(alignment: .top, spacing: 16) {
                labShare
                integrationsPanel
            }
        }.padding(.horizontal, 24).padding(.bottom, 24)
    }

    // MARK: The answer first

    func verdictHero(_ items: [PaceOutlook]) -> some View {
        let summary = PaceSummary(items)
        let mint = Color(hex: 0x5DE4CB), rose = Color(hex: 0xFF8D9C)
        let next = items.compactMap { item in item.reset.map { (item, $0) } }.filter { $0.1 > model.now }.min { $0.1 < $1.1 }
        let credits = model.cards.compactMap { state in state.manualResets(at: model.now).map { (state, $0) } }
        return HStack(spacing: 22) {
            OutlookRings(items: items)
            VStack(alignment: .leading, spacing: 7) {
                Text(model.scope == .starred ? "YOUR PACE" : "PACE · " + model.scope.title.uppercased())
                    .font(.system(size: 11, weight: .bold)).tracking(1.1).foregroundStyle(summary.alarming ? rose : mint)
                Text(summary.title).font(.system(size: 28, weight: .bold)).tracking(-0.7)
                Text(summary.detail).font(.system(size: 13.5)).foregroundStyle(Color(hex: 0xD0D6F0))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    if let next {
                        heroChip("clock.arrow.circlepath", "\(PaceSummary.short(next.0.label)) resets \(DisplayFormatter().near(next.1, now: model.now))")
                    }
                    ForEach(credits, id: \.0.id) { state, balance in
                        heroChip("hourglass", PaceSummary.short(state.label) + ": " + (balance.count == 1 ? "1 manual reset" : "\(balance.count) manual resets")
                            + (balance.next.map { " · expires " + DisplayFormatter().near($0, now: model.now) } ?? ""),
                                 tint: balance.urgent(at: model.now) ? Color(hex: 0xFFC575) : nil)
                    }
                }.padding(.top, 3)
            }
            Spacer(minLength: 0)
        }.foregroundStyle(.white).padding(.horizontal, 22).padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                LinearGradient(colors: [Color(hex: 0x192039), Color(hex: 0x26294C), Color(hex: 0x373568)], startPoint: .leading, endPoint: .trailing)
                    .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
            }
            .accessibilityElement(children: .combine)
    }

    func heroChip(_ symbol: String, _ text: String, tint: Color? = nil) -> some View {
        Label(text, systemImage: symbol).font(.system(size: 12, weight: .medium)).lineLimit(1)
            .foregroundStyle(tint ?? .white.opacity(0.92))
            .padding(.horizontal, 10).frame(height: 26).background(.white.opacity(0.1), in: Capsule())
    }

    // MARK: Pace board

    func paceBoard(_ items: [PaceOutlook]) -> some View {
        panel {
            HStack(spacing: 8) {
                Text("Pace").font(.system(size: 16, weight: .semibold))
                Spacer(minLength: 0)
                StarPicker(model: model, palette: palette, accent: accent)
            }
            if items.isEmpty {
                note("Nothing starred yet. Choose the limits you plan your week around.").padding(.vertical, 10)
            }
            ForEach(items) { item in
                Rectangle().fill(rule).frame(height: 1)
                HStack(spacing: 8) {
                    star(item.quota)
                    Button { model.inspect(item.quota) } label: {
                        ViewThatFits(in: .horizontal) {
                            paceRow(item, wide: true)
                            paceRow(item, wide: false)
                        }.padding(.vertical, 7).padding(.horizontal, 4)
                    }.buttonStyle(HoverButton(radius: 9)).help("View " + item.label + " usage and forecasts")
                }
                scenario(item)
            }
            if let starProblem = model.starProblem { Text(starProblem).font(.system(size: 12)).foregroundStyle(palette.amber) }
            shortWindows
            HStack(spacing: 14) {
                key("Goes unused at this rate") { Capsule().fill(palette.muted).frame(width: 16, height: 7) }
                key("Still used before the reset") {
                    HStack(spacing: 3) { ForEach(0..<3) { _ in Circle().fill(palette.muted).frame(width: 3.2, height: 3.2) } }
                        .frame(width: 18, height: 7).background(palette.muted.opacity(0.24), in: Capsule())
                }
                key("Even pace") { Capsule().fill(palette.text).frame(width: 2.5, height: 12) }
            }.padding(.top, 2)
        }
    }

    func key<Mark: View>(_ text: String, @ViewBuilder _ mark: () -> Mark) -> some View {
        HStack(spacing: 5) { mark(); note(text) }.accessibilityElement(children: .combine)
    }

    func verdictInk(_ item: PaceOutlook) -> Color {
        switch item.verdict {
        case .usedUp, .over: overText
        case .burn: burnText
        case .onPace, .under: palette.text
        case .waiting, .unlimited, .unknown: palette.muted
        }
    }

    func paceRow(_ item: PaceOutlook, wide: Bool) -> some View {
        let color = ink(item.quota.state.color)
        let formatter = DisplayFormatter()
        let glyph = item.needsCare ? "▲ " : item.verdict == .burn ? "▼ " : ""
        let window = item.quota.window
        return HStack(spacing: 14) {
            BrandGlyph(provider: item.quota.state.provider, color: color, size: 18).frame(width: 34, height: 34)
                .background(color.opacity(dark ? 0.16 : 0.11), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(TraceLine.shortName(item.label)).font(.system(size: 13.5, weight: .semibold)).lineLimit(1).truncationMode(.tail)
                note(window.map { "Resets " + formatter.near($0.end, now: model.now) + " · " + DisplayFormatter.duration($0.end.timeIntervalSince(model.now)) } ?? item.quota.status)
                    .lineLimit(1)
            }.frame(width: 188, alignment: .leading)
            let left = item.known ? (item.atLeast ? "≤ " : "") + DisplayFormatter.percent(item.left) : "—"
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(left).font(.system(size: 19, weight: .semibold, design: .rounded)).modifier(RollValue(text: left))
                if item.known { note("left") }
            }.frame(width: 84, alignment: .leading)
            OutlookBar(outlook: item, ink: item.quota.confirmed ? color : color.opacity(0.6), alert: overText, palette: palette)
                .frame(minWidth: 130, maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 2) {
                Text(glyph + item.headline).font(.system(size: 13, weight: .semibold)).foregroundStyle(verdictInk(item)).lineLimit(1)
                note(item.atLeast ? item.quota.status : item.forecast(formatter).map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? item.quota.status)
                    .lineLimit(1)
            }.frame(width: 176, alignment: .leading)
            if wide {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(item.budget.map { share($0) + (item.hourly ? "/h" : "/day") } ?? "—")
                        .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    note(item.rate.map { "using " + share($0) } ?? "budget").monospacedDigit()
                }.frame(width: 84, alignment: .trailing).help("The most you can use to last until the reset, and the average so far in this window.")
            }
        }
    }

    /// "8%", "2.4%": a daily share needs a decimal while it's small.
    func share(_ fraction: Double) -> String {
        fraction < 0.0995 ? String(format: "%.1f%%", fraction * 100) : DisplayFormatter.percent(fraction)
    }

    /// The 5-hour windows decide what can run right now, so they get one line rather than a row each.
    @ViewBuilder var shortWindows: some View {
        let accounts = Set(model.quotas.map(\.account))
        let listed = Set(overviewItems.map(\.id))
        let short = model.allQuotas.filter { $0.short && $0.confirmed && accounts.contains($0.account) && !listed.contains($0.id) }
        if !short.isEmpty {
            Rectangle().fill(rule).frame(height: 1)
            FlowLegend(spacing: 8) {
                note("Right now").padding(.vertical, 5)
                ForEach(short) { q in
                    let item = PaceOutlook(q)
                    Button { model.inspect(q) } label: {
                        HStack(spacing: 6) {
                            BrandGlyph(provider: q.state.provider, color: ink(q.state.color), size: 12)
                            Text(PaceSummary.short(q.state.label) + " · " + (q.window.map(DisplayFormatter.windowNoun) ?? "short window"))
                            Text(DisplayFormatter.percent(item.left) + " left").fontWeight(.semibold)
                                .foregroundStyle(item.needsCare ? overText : palette.text)
                            if let reset = item.reset { Text(DisplayFormatter.duration(reset.timeIntervalSince(model.now))).foregroundStyle(palette.muted) }
                        }.font(.system(size: 11.5)).monospacedDigit().padding(.horizontal, 9).frame(height: 25)
                            .background(palette.text.opacity(0.05), in: Capsule())
                    }.buttonStyle(HoverButton(radius: 13)).help("View " + q.state.label)
                }
            }
        }
    }

    func star(_ quota: QuotaInsight) -> some View {
        let on = model.config.follows(quota)
        return Button { model.toggleStar(quota) } label: {
            Image(systemName: on ? "star.fill" : "star").font(.system(size: 12, weight: .medium))
                .foregroundStyle(on ? palette.star : palette.muted.opacity(0.7)).frame(width: 24, height: 28)
        }.buttonStyle(HoverButton(radius: 7))
            .help(on ? "Stop following " + quota.state.label : "Follow " + quota.state.label + " in the menu bar, Overview and Burn")
            .accessibilityLabel((on ? "Unstar " : "Star ") + quota.state.label)
            .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: The week ahead

    /// When each limit is usable: until its run-out at this rate, then nothing until the reset, then a fresh allowance.
    func weekAhead(_ items: [PaceOutlook]) -> some View {
        let lanes = items.filter { $0.reset.map { $0 > model.now } ?? false && ($0.known) }
        let start = model.now, span: TimeInterval = 7.25 * 86_400
        let calendar = Calendar.current
        let days = (1...8).compactMap { calendar.date(byAdding: .day, value: $0, to: calendar.startOfDay(for: start)) }
            .filter { $0 < start.addingTimeInterval(span) }
        return panel {
            HStack(alignment: .firstTextBaseline) {
                Text("The week ahead").font(.system(size: 16, weight: .semibold))
                Spacer()
                if model.config.insights.resetNews != false, lanes.contains(where: { ResetScenario($0, signal: model.signal) != nil }) {
                    Label("Possible early reset", systemImage: "diamond").font(.caption).foregroundStyle(accent)
                }
                note("At the current rate of each limit")
            }
            if lanes.isEmpty { note("Appears once a limit has a reading and a reset time.") } else {
                VStack(spacing: 4) {
                    ForEach(lanes) { item in
                        HStack(spacing: 10) {
                            HStack(spacing: 7) {
                                BrandGlyph(provider: item.quota.state.provider, color: ink(item.quota.state.color), size: 13)
                                Text(TraceLine.shortName(item.label)).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            }.frame(width: 166, alignment: .leading)
                            aheadLane(item, start: start, span: span, days: days)
                        }.accessibilityElement(children: .ignore).accessibilityLabel(aheadLabel(item))
                    }
                    HStack(spacing: 10) {
                        Color.clear.frame(width: 166, height: 1)
                        Canvas { ctx, size in
                            let edges = [start] + days + [start.addingTimeInterval(span)]
                            for (i, day) in edges.dropLast().enumerated() {
                                let x = day.timeIntervalSince(start) / span * size.width
                                let room = edges[i + 1].timeIntervalSince(day) / span * size.width
                                guard room > 36 else { continue }
                                let name = i == 0 ? "Today" : day.formatted(.dateTime.weekday(.abbreviated).day())
                                ctx.draw(Text(name).font(.system(size: 11, weight: i == 0 ? .semibold : .regular)).foregroundStyle(palette.muted),
                                         at: CGPoint(x: x + room / 2, y: size.height / 2))
                            }
                        }.frame(height: 18).accessibilityHidden(true)
                    }
                }
            }
        }
    }

    func aheadLabel(_ item: PaceOutlook) -> String {
        let formatter = DisplayFormatter()
        let reset = item.reset.map { formatter.near($0, now: model.now) } ?? "an unknown time"
        if item.verdict == .usedUp { return "\(item.label): used up until \(reset)" }
        if item.overdue { return "\(item.label): may be out by now, back \(reset)" }
        if let runout = item.runout { return "\(item.label): runs out \(formatter.near(runout, now: model.now)), back \(reset)" }
        if item.unsure { return "\(item.label): no forecast yet, reset \(reset)" }
        return "\(item.label): lasts until its reset, \(reset)"
    }

    func aheadLane(_ item: PaceOutlook, start: Date, span: TimeInterval, days: [Date]) -> some View {
        let color = ink(item.quota.state.color)
        let formatter = DisplayFormatter()
        let early = model.config.insights.resetNews == false ? nil : ResetScenario(item, signal: model.signal)?.signal.deadline
        return Canvas { ctx, size in
            func x(_ date: Date) -> CGFloat { min(size.width, max(0, date.timeIntervalSince(start) / span * size.width)) }
            for day in days { ctx.fill(Path(CGRect(x: x(day), y: 0, width: 1, height: size.height)), with: .color(rule)) }
            guard let reset = item.reset else { return }
            defer {
                if let early, early.timeIntervalSince(start) < span {
                    let x = x(early)
                    var marker = Path()
                    marker.addLines([.init(x: x, y: 0), .init(x: x + 5, y: 5), .init(x: x, y: 10), .init(x: x - 5, y: 5)])
                    marker.closeSubpath()
                    ctx.fill(marker, with: .color(surface))
                    ctx.stroke(marker, with: .color(accent), lineWidth: 1.8)
                }
            }
            let bar = CGRect(x: 0, y: 5, width: size.width, height: size.height - 10)
            func piece(_ a: CGFloat, _ b: CGFloat) -> Path {
                Path(roundedRect: CGRect(x: a, y: bar.minY, width: max(0, b - a), height: bar.height), cornerRadius: 4)
            }
            let gone = item.verdict == .usedUp || item.overdue
            let out = gone ? 0 : item.runout.map(x) ?? x(reset)
            let back = x(reset)
            if item.unsure && !gone {
                ctx.fill(piece(0, back), with: .color(color.opacity(0.14)))
                let title = "No forecast yet · resets " + formatter.near(reset, now: start)
                ctx.draw(Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(palette.text),
                         at: CGPoint(x: 8, y: size.height / 2), anchor: .leading)
                return
            }
            if out > 1 { ctx.fill(piece(0, out - (out < back ? 1 : 0)), with: .color(color)) }
            if back - out > 2 {
                let gap = piece(out + 1, back - 1)
                ctx.fill(gap, with: .color(overText.opacity(dark ? 0.17 : 0.11)))
                var hatched = ctx
                hatched.clip(to: gap)
                var lines = Path()
                var at = out - bar.height
                while at < back {
                    lines.move(to: CGPoint(x: at, y: bar.maxY))
                    lines.addLine(to: CGPoint(x: at + bar.height, y: bar.minY))
                    at += 6
                }
                hatched.stroke(lines, with: .color(overText.opacity(0.4)), lineWidth: 1)
                let beyond = reset > start.addingTimeInterval(span)
                let length = DisplayFormatter.duration(reset.timeIntervalSince(gone ? start : item.runout ?? reset))
                let words = ctx.resolve(Text(beyond ? "Out until " + formatter.near(reset, now: start) + " ›" : "Out " + length)
                    .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(overText))
                let wide = words.measure(in: size).width
                if back - out > wide + 18 {
                    let box = CGRect(x: (out + back) / 2 - wide / 2 - 5, y: bar.minY + 2, width: wide + 10, height: bar.height - 4)
                    ctx.fill(Path(roundedRect: box, cornerRadius: 3), with: .color(surface))
                    ctx.draw(words, at: CGPoint(x: box.midX, y: box.midY))
                }
            }
            if back < size.width - 1 {
                ctx.fill(piece(back + 1, size.width), with: .color(color.opacity(dark ? 0.26 : 0.2)))
                ctx.fill(Path(roundedRect: CGRect(x: back - 1, y: 1, width: 2.5, height: size.height - 2), cornerRadius: 1.2), with: .color(palette.text))
                let words = ctx.resolve(Text("Reset " + String(formatter.dayTime(reset))).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(palette.text))
                let wide = words.measure(in: size).width
                if size.width - back > wide + 12 { ctx.draw(words, at: CGPoint(x: back + 8, y: size.height / 2), anchor: .leading) }
            } else {
                let words = ctx.resolve(Text("Resets " + formatter.near(reset, now: start) + " ›").font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(back - out > 2 ? overText : dark ? Color.black.opacity(0.75) : .white))
                let wide = words.measure(in: size).width
                if back - out <= 2 && out > wide + 16 { ctx.draw(words, at: CGPoint(x: size.width - 8, y: size.height / 2), anchor: .trailing) }
            }
        }.frame(height: 28)
    }

    // MARK: Who gets the work

    struct LabTotal: Identifiable {
        let id: String
        let provider: ProviderKind
        var tokens: Int64 = 0
        var value = 0.0
        var unpriced: Int64 = 0
    }

    /// Tokens and API value per lab in the selected range, largest value first.
    var labTotals: [LabTotal] {
        func lab(_ provider: String) -> (String, ProviderKind) {
            switch provider {
            case "claude", "anthropic": ("Anthropic", .claude)
            case "codex", "openai": ("OpenAI", .codex)
            case "copilot": ("GitHub", .copilot)
            case "antigravity", "gemini", "google": ("Google", .antigravity)
            case "grok", "xai": ("xAI", .grok)
            case "foundry": ("Azure Foundry", .fixture)
            default: (provider.capitalized, .fixture)
            }
        }
        var totals: [String: LabTotal] = [:]
        for bucket in model.buckets where bucket.total > 0 {
            let (name, provider) = lab(bucket.provider)
            var row = totals[name] ?? LabTotal(id: name, provider: provider)
            row.tokens += bucket.total
            if let value = model.values[bucket] { row.value += value } else { row.unpriced += bucket.total }
            totals[name] = row
        }
        return totals.values.sorted { ($0.value, $0.tokens, $1.id) > ($1.value, $1.tokens, $0.id) }
    }

    func labInk(_ row: LabTotal) -> Color {
        if let sub = model.config.enabledRings.flatMap(\.subscriptions).first(where: { $0.provider == row.provider }) { return ink(sub.rgba) }
        return Color(hex: dark ? 0xAE9BFF : 0x7455C7)
    }

    var labShare: some View {
        let rows = labTotals
        let leverage = model.leverage
        let value = rows.reduce(0) { $0 + $1.value }, tokens = rows.reduce(Int64(0)) { $0 + $1.tokens }
        let byValue = value > 0
        func part(_ row: LabTotal) -> Double { byValue ? row.value / value : Double(row.tokens) / Double(max(tokens, 1)) }
        return panel {
            HStack(alignment: .firstTextBaseline) {
                Text("Who does the work").font(.system(size: 16, weight: .semibold))
                Spacer()
                note(byValue ? "By API value " + periodPhrase : "By tokens " + periodPhrase)
            }
            if rows.isEmpty { note("No token records in this period.") } else {
                Canvas { ctx, size in
                    var x: CGFloat = 0
                    for row in rows where part(row) > 0 {
                        let width = max(2, part(row) * size.width)
                        ctx.fill(Path(roundedRect: CGRect(x: x, y: 0, width: max(1, width - 2), height: size.height), cornerRadius: 4), with: .color(labInk(row)))
                        x += width
                    }
                }.frame(height: 16).accessibilityHidden(true)
                ForEach(rows) { row in
                    HStack(spacing: 8) {
                        BrandGlyph(provider: row.provider, color: labInk(row), size: 14)
                        Text(row.id).font(.system(size: 12.5, weight: .medium))
                        Spacer(minLength: 4)
                        note(count(row.tokens) + " tokens").monospacedDigit()
                        marked(row.value > 0 ? money(row.value) : "Unpriced").font(.system(size: 12)).monospacedDigit().foregroundStyle(palette.muted)
                            .frame(width: 84, alignment: .trailing)
                        Text(DisplayFormatter.percent(part(row))).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                            .frame(width: 42, alignment: .trailing)
                    }
                }
                if let top = model.models.first {
                    note("Busiest model: \(top.model)" + (top.value > 0 && value > 0 ? ", \(DisplayFormatter.percent(top.value / value)) of the value" : "") + ".")
                }
                note("From this Mac's logs and your cloud reports." + (model.noLogs.isEmpty ? "" : " No logs here from \(model.noLogs.formatted(.list(type: .or)))."))
                    .fixedSize(horizontal: false, vertical: true)
                if let combined = leverage.multiple {
                    Divider()
                    Button { model.providerFilter = nil; model.open(.cost) } label: {
                        HStack {
                            Label("Subscription leverage", systemImage: "bolt.fill").font(.system(size: 13, weight: .semibold))
                            Spacer()
                            Text(factor(combined)).font(.system(size: 22, weight: .bold, design: .rounded))
                                .foregroundStyle(burnText).modifier(RollValue(text: factor(combined)))
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(palette.muted)
                        }
                    }.buttonStyle(HoverButton()).help("See the full calculation on Cost")
                    ForEach(leverage.plans) { line in
                        HStack(spacing: 8) {
                            BrandGlyph(provider: line.plan.provider, color: ink(line.plan.rgba), size: 14)
                            Text(line.plan.label).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(line.multiple.map(factor) ?? "—").font(.system(size: 13, weight: .semibold))
                                .monospacedDigit().modifier(RollValue(text: line.multiple.map(factor) ?? "—"))
                        }
                    }
                    note("Priced local usage ÷ fees for this period. All paid plans count, even without logs.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: Are the readings right?

    var integrationsPanel: some View {
        let working = model.cards.filter { $0.freshness == .fresh }.count
        return panel {
            HStack(alignment: .firstTextBaseline) {
                Text("Integrations").font(.system(size: 16, weight: .semibold))
                Spacer()
                note("\(working) of \(model.cards.count) up to date")
            }
            ForEach(model.cards, id: \.id) { state in
                Rectangle().fill(rule).frame(height: 1)
                integrationRow(state)
            }
            if model.opensAtLogin == false {
                Rectangle().fill(rule).frame(height: 1)
                HStack(spacing: 9) {
                    note("Nothing is recorded while RingBar isn't running.").fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Open at Login") { model.openAtLogin(true) }
                        .font(.system(size: 12, weight: .medium)).buttonStyle(.bordered).controlSize(.small)
                }.padding(.vertical, 2)
            }
            if let problem = model.loginProblem { Text(problem).font(.system(size: 11.5)).foregroundStyle(palette.amber).fixedSize(horizontal: false, vertical: true) }
        }
    }

    func integrationRow(_ state: SubscriptionState) -> some View {
        let fresh = state.freshness == .fresh && state.lastError == nil
        let tint = state.isCopilotOrgPool ? palette.muted : fresh ? burnText : palette.amber
        let source = state.snapshot.flatMap { $0.hasReading ? $0.source : nil }
        let status: String = {
            if state.isCopilotOrgPool { return "Org pool · no personal cap shown" }
            if let age = state.age, state.freshness != .unknown {
                return "Read " + DisplayFormatter.age(age) + (source.map { " from " + $0 } ?? "")
            }
            return state.diagnosis?.cause ?? state.unknownReason ?? "No reading yet"
        }()
        let health = state.snapshot?.sourceHealth ?? []
        return HStack(alignment: .top, spacing: 9) {
            BrandGlyph(provider: state.provider, color: ink(state.color), size: 14).padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(state.label).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    Circle().fill(tint).frame(width: 6, height: 6)
                }
                note(status).fixedSize(horizontal: false, vertical: true)
                if health.count > 1 || health.contains(where: { $0.problem != nil }) {
                    FlowLegend(spacing: 8) {
                        ForEach(health) { item in
                            // A spare source that is down is no cause for alarm while another one delivers.
                            let calm = item.problem != nil && fresh
                            HStack(spacing: 3) {
                                Image(systemName: item.problem == nil ? "checkmark" : calm ? "minus" : item.signedOut ? "person.crop.circle.badge.xmark" : "exclamationmark.triangle")
                                    .font(.system(size: 9, weight: .semibold)).foregroundStyle(item.problem == nil ? burnText : calm ? palette.muted : palette.amber)
                                note(item.label).opacity(calm ? 0.75 : 1)
                            }.help(item.problem.map(\.reason) ?? item.readAt.map { "Read " + DisplayFormatter.age(model.now.timeIntervalSince($0)) } ?? "Working")
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            if let signIn = state.needsSignIn, model.onSignIn != nil {
                Button("Sign In…") { model.onSignIn?(state.id) }
                    .font(.system(size: 12, weight: .medium)).buttonStyle(.bordered).controlSize(.small)
                    .help("Runs “\(signIn.command)” in Terminal")
            }
        }.padding(.vertical, 2)
    }
}

/// Every limit with its star, so following one more doesn't mean hunting for it on another page.
struct StarPicker: View {
    @Bindable var model: DashboardModel
    let palette: Palette
    let accent: Color
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            Label("Choose limits", systemImage: "star").font(.system(size: 12, weight: .medium)).foregroundStyle(palette.muted)
                .padding(.horizontal, 10).frame(height: 28)
                .background(palette.text.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(HoverButton(radius: 9)).popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Follow").font(.system(size: 13, weight: .semibold)).padding(.bottom, 2)
                Text("Starred limits fill the menu bar, Overview, Limits, Burn and Pace.").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .padding(.bottom, 6)
                ForEach(model.allQuotas) { quota in
                    let on = model.config.follows(quota)
                    Button { model.toggleStar(quota) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: on ? "star.fill" : "star").foregroundStyle(on ? palette.star : palette.muted).frame(width: 16)
                            Text(quota.state.label).lineLimit(1)
                            Spacer(minLength: 14)
                            Text(quota.window.map { DisplayFormatter.windowNoun($0).capitalized } ?? "").foregroundStyle(.secondary)
                        }.font(.system(size: 12.5)).padding(.horizontal, 6).frame(height: 27)
                    }.buttonStyle(HoverButton(radius: 7)).accessibilityAddTraits(on ? .isSelected : [])
                }
                if model.config.insights.starred != nil {
                    Divider().padding(.vertical, 5)
                    Button("Follow every weekly limit") { model.resetStars() }.buttonStyle(.link).font(.system(size: 12))
                }
            }.padding(14).frame(width: 340)
        }
    }
}
