import SwiftUI
import RingBarCore

extension ResetEvent {
    var symbol: String {
        switch cause {
        case .scheduled: "clock"
        case .credit: "ticket"
        case .early: post != nil ? "megaphone.fill" : "bolt.fill"
        }
    }
}

/// What the recorded resets add up to.
struct ResetTally {
    /// Allowance handed back before its time, in whole windows ("3.4 weeks of Codex").
    var back: Refund?
    /// Average share left when a weekly or longer window ended on time.
    var unused: Double?
    var unusedCount = 0
    /// The limit that loses the most.
    var wasteful: (id: String, left: Double)?
    var early = 0, credits = 0, scheduled = 0

    struct Refund {
        let provider: ProviderKind
        var windows = 0.0
        var count = 0
        var month = false
    }

    init(_ events: [ResetEvent]) {
        let long = events.filter { $0.window.duration > 86_400 }
        early = events.count { $0.cause == .early }
        credits = events.count { $0.cause == .credit }
        scheduled = events.count - early - credits
        var refunds: [ProviderKind: Refund] = [:]
        // A reading from days before the reset doesn't say how the window ended.
        var leftovers: [String: [Double]] = [:]
        for event in long {
            if event.early {
                var refund = refunds[event.provider] ?? Refund(provider: event.provider)
                refund.windows += max(0, event.usedBefore - event.usedAfter)
                refund.count += 1
                refund.month = event.window.kind == .month
                refunds[event.provider] = refund
            } else if event.due.timeIntervalSince(event.before) <= max(12 * 3_600, event.window.duration * 0.05) {
                leftovers[event.quotaID, default: []].append(1 - min(1, event.usedBefore))
            }
        }
        back = refunds.values.max { $0.windows < $1.windows }
        let all = leftovers.values.flatMap { $0 }
        unusedCount = all.count
        guard !all.isEmpty else { return }
        unused = all.reduce(0, +) / Double(all.count)
        for (id, left) in leftovers.sorted(by: { $0.key < $1.key }) {
            let average = left.reduce(0, +) / Double(left.count)
            if average > wasteful?.left ?? -1 { wasteful = (id, average) }
        }
    }
}

extension DashboardView {
    var resetsPage: some View {
        VStack(alignment: .leading, spacing: 16) {
            resetTiles
            windowTimeline
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 16) { resetLogPanel }
                VStack(spacing: 16) { comingUp; importantUpdates(compact: false); announcements }.frame(maxWidth: 380)
            }
        }.padding(.horizontal, 24).padding(.bottom, 24)
    }

    // MARK: What they add up to

    var resetTiles: some View {
        let tally = ResetTally(model.resetLog)
        let posts = model.news.filter { $0.provider == .codex && $0.reportsAutomaticReset && $0.postedAt > model.now.addingTimeInterval(-90 * 86_400) }
        return HStack(alignment: .top, spacing: 16) {
            if let back = tally.back, back.windows >= 0.05 {
                let amount = back.windows.formatted(.number.precision(.fractionLength(1)))
                tile("Handed back early", "\(amount) \(back.month ? "months" : "weeks")", tint: burnText,
                     "of \(back.provider.lab) allowance, over \(back.count) early \(back.count == 1 ? "reset" : "resets")")
            } else {
                tile("Handed back early", "None", tint: palette.text, "Every window ran to its announced time")
            }
            if let unused = tally.unused {
                tile("Left when time was up", DisplayFormatter.percent(unused), tint: unused > 0.25 ? palette.amber : palette.text,
                     tally.wasteful.map { "on average. Most: \(TraceLine.shortName(model.label($0.id))), \(DisplayFormatter.percent($0.left))" }
                        ?? "on average")
            } else {
                tile("Left when time was up", "—", tint: palette.muted, "Appears after the first full window")
            }
            if let last = posts.first {
                // An average would hide the pattern: posts come in bursts, then nothing for weeks.
                let gaps = zip(posts, posts.dropFirst()).map { $0.postedAt.timeIntervalSince($1.postedAt) }
                let longest = Int((max(gaps.max() ?? 0, model.now.timeIntervalSince(last.postedAt)) / 86_400).rounded())
                tile("OpenAI pressed the button", "\(posts.count)×", tint: palette.text,
                     "in 90 days. Last: " + DisplayFormatter.age(model.now.timeIntervalSince(last.postedAt))
                        + (longest > 1 ? ". Longest wait: \(longest) days" : ""))
            } else {
                tile("Resets recorded", "\(model.resetLog.count)", tint: palette.text,
                     "\(tally.scheduled) on time, \(tally.credits) manual, \(tally.early) early")
            }
        }
    }

    func tile(_ title: String, _ value: String, tint: Color, _ detail: String) -> some View {
        panel {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(palette.muted)
                Text(value).font(.system(size: 26, weight: .semibold, design: .rounded)).foregroundStyle(tint).modifier(RollValue(text: value))
                note(detail).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
        }.accessibilityElement(children: .combine)
    }

    // MARK: Windows as they really ran

    struct Stretch: Identifiable {
        let id: String
        let start: Date, end: Date
        let used: Double
        /// How it ended; nil while it runs.
        let ending: ResetEvent?
    }

    /// Weekly and longer windows of one limit, cut where each really ended.
    func stretches(_ events: [ResetEvent], current: QuotaInsight?) -> [Stretch] {
        let ordered = events.sorted { $0.at < $1.at }
        var result: [Stretch] = []
        for (i, event) in ordered.enumerated() {
            let opened = event.due.addingTimeInterval(-event.window.duration)
            let start = i > 0 ? max(ordered[i - 1].at, opened) : opened
            result.append(Stretch(id: event.id, start: min(start, event.at), end: event.at, used: event.usedBefore, ending: event))
        }
        if let current, let window = current.window, window.end > model.now {
            let start = max(window.start, ordered.last?.at ?? window.start)
            result.append(Stretch(id: current.id, start: start, end: model.now, used: current.used, ending: nil))
        }
        return result
    }

    var windowTimeline: some View {
        let long = model.resetLog.filter { $0.window.duration > 86_400 }
        let groups = Dictionary(grouping: long, by: \.quotaID)
        let current = Dictionary(model.quotas.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let ordered = model.quotas.filter { !$0.short }.map(\.id)
        let ids = ordered + groups.keys.filter { !ordered.contains($0) }.sorted()
        let from = model.resetsFrom, span = max(1, model.now.timeIntervalSince(from))
        return panel {
            HStack(alignment: .firstTextBaseline) {
                Text("Every window, as it really ran").font(.system(size: 16, weight: .semibold))
                Spacer()
                HStack(spacing: 14) {
                    key("Announced") { Image(systemName: "megaphone.fill").font(.system(size: 9)).foregroundStyle(palette.amber) }
                    key("Early") { Image(systemName: "bolt.fill").font(.system(size: 9)).foregroundStyle(palette.amber) }
                    key("Manual") { Image(systemName: "ticket").font(.system(size: 9)).foregroundStyle(accent) }
                }
            }
            if ids.isEmpty { note("Windows appear here after their first reset.") } else {
                VStack(spacing: 7) {
                    ForEach(ids, id: \.self) { id in
                        HStack(spacing: 10) {
                            HStack(spacing: 7) {
                                BrandGlyph(provider: groups[id]?.first?.provider ?? current[id]?.state.provider ?? .fixture, color: subscriptionInk(id), size: 13)
                                Text(TraceLine.shortName(model.label(id))).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            }.frame(width: 150, alignment: .leading)
                            stretchLane(stretches(groups[id] ?? [], current: current[id]), color: subscriptionInk(id), from: from, span: span)
                        }
                    }
                    HStack(spacing: 10) {
                        Color.clear.frame(width: 150, height: 1)
                        dayTicks(from: from, span: span)
                    }
                }
                note("The fill is what had been used when each window ended.")
            }
        }
    }

    func dayTicks(from: Date, span: TimeInterval) -> some View {
        Canvas { ctx, size in
            let calendar = Calendar.current
            let step = max(1, Int((span / 86_400 / Double(max(2, size.width / 95))).rounded(.up)))
            var day = calendar.startOfDay(for: model.now)
            while day > from {
                let x = day.timeIntervalSince(from) / span * size.width
                let words = ctx.resolve(Text(day.formatted(.dateTime.day().month(.abbreviated))).font(.system(size: 10.5)).foregroundStyle(palette.muted))
                let wide = words.measure(in: size).width
                if x > wide / 2, x < size.width - wide / 2 { ctx.draw(words, at: CGPoint(x: x, y: size.height / 2)) }
                guard let earlier = calendar.date(byAdding: .day, value: -step, to: day) else { break }
                day = earlier
            }
        }.frame(height: 16).accessibilityHidden(true)
    }

    func stretchLane(_ rows: [Stretch], color: Color, from: Date, span: TimeInterval) -> some View {
        Canvas { ctx, size in
            func x(_ date: Date) -> CGFloat { date.timeIntervalSince(from) / span * size.width }
            let top: CGFloat = 13, height = size.height - top
            for row in rows where row.end > from {
                let a = max(0, x(row.start)) + 1, b = min(size.width, x(row.end)) - 1
                guard b - a > 1 else { continue }
                let box = Path(roundedRect: CGRect(x: a, y: top, width: b - a, height: height), cornerRadius: 4)
                ctx.fill(box, with: .color(color.opacity(dark ? 0.17 : 0.13)))
                var inside = ctx
                inside.clip(to: box)
                let fill = min(1, max(0, row.used)) * height
                inside.fill(Path(CGRect(x: a, y: top + height - fill, width: b - a, height: fill)), with: .color(color.opacity(row.ending == nil ? 0.55 : 0.95)))
                let label = DisplayFormatter.percent(row.used)
                let high = row.used > 0.62
                let words = ctx.resolve(Text(label).font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(high && row.ending != nil ? (dark ? Color.black.opacity(0.78) : .white) : palette.text))
                let wide = words.measure(in: size)
                if b - a > wide.width + 8 {
                    ctx.draw(words, at: CGPoint(x: (a + b) / 2, y: high ? top + height / 2 + 1 : top + max(wide.height / 2 + 1, (height - fill) / 2)))
                }
                if let event = row.ending, event.early, x(event.at) > 6 {
                    let mark = ctx.resolve(Image(systemName: event.symbol))
                    var tinted = ctx
                    tinted.translateBy(x: min(size.width - 6, x(event.at)), y: 5.5)
                    let scale = 11 / max(mark.size.width, mark.size.height)
                    tinted.scaleBy(x: scale, y: scale)
                    tinted.addFilter(.colorMultiply(event.cause == .credit ? accent : palette.amber))
                    var white = mark
                    white.shading = .color(.white)
                    tinted.draw(white, at: .zero)
                }
            }
        }.frame(height: 46).accessibilityElement(children: .ignore)
            .accessibilityLabel(rows.map { row in
                DisplayFormatter.percent(row.used) + " used " + (row.ending.map { "by the \($0.title.lowercased()) on " + $0.at.formatted(date: .abbreviated, time: .omitted) } ?? "so far")
            }.joined(separator: ", "))
    }

    // MARK: The log

    var resetLogPanel: some View {
        let rows = model.resetLog
        let shown = allResets || expanded ? rows : Array(rows.prefix(10))
        return panel {
            HStack(alignment: .firstTextBaseline) {
                Text("Reset log").font(.system(size: 16, weight: .semibold))
                Spacer()
                note(rows.isEmpty ? "" : "\(rows.count) since " + model.resetsFrom.formatted(.dateTime.day().month(.abbreviated)))
            }
            if rows.isEmpty { note("No reset recorded in this period.") }
            ForEach(shown) { event in
                Rectangle().fill(rule).frame(height: 1)
                resetRow(event)
            }
            if shown.count < rows.count {
                Button("Show all \(rows.count)") { allResets = true }.buttonStyle(.link).font(.system(size: 12))
            }
        }
    }

    func resetInk(_ event: ResetEvent) -> Color {
        switch event.cause {
        case .scheduled: palette.muted
        case .credit: accent
        case .early: palette.amber
        }
    }

    func resetDetail(_ event: ResetEvent) -> String {
        let used = DisplayFormatter.percent(event.usedBefore)
        switch event.cause {
        case .scheduled:
            let late = event.due.timeIntervalSince(event.before) > max(12 * 3_600, event.window.duration * 0.05)
            return late ? "\(used) used at the last reading before it" : "\(used) used, \(DisplayFormatter.percent(1 - min(1, event.usedBefore))) went unused"
        case .credit:
            let left = event.creditsLeft.map { $0 == 0 ? ", none left" : ", \($0) left" } ?? ""
            return "\(used) back, \(DisplayFormatter.duration(event.ahead)) early" + left
        case .early:
            return "\(used) back, \(DisplayFormatter.duration(event.ahead)) before it was due"
        }
    }

    func resetRow(_ event: ResetEvent) -> some View {
        let color = subscriptionInk(event.quotaID)
        return HStack(spacing: 11) {
            BrandGlyph(provider: event.provider, color: color, size: 16).frame(width: 32, height: 32)
                .background(color.opacity(dark ? 0.16 : 0.11), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(alignment: .bottomTrailing) {
                    if event.early {
                        Image(systemName: event.symbol).font(.system(size: 8, weight: .bold)).foregroundStyle(dark ? Color.black.opacity(0.8) : .white)
                            .frame(width: 15, height: 15).background(resetInk(event), in: Circle())
                            .overlay(Circle().strokeBorder(surface, lineWidth: 1.5)).offset(x: 4, y: 4)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(TraceLine.shortName(model.label(event.quotaID))).font(.system(size: 13, weight: .semibold))
                    Text(event.title).font(.system(size: 12, weight: event.early ? .semibold : .regular)).foregroundStyle(resetInk(event))
                }.lineLimit(1)
                note(resetDetail(event)).lineLimit(1)
            }
            Spacer(minLength: 6)
            if let post = event.post {
                Link(destination: post.url) { Image(systemName: "arrow.up.right.square").font(.system(size: 12)) }
                    .help("Open the announcement").accessibilityLabel("Open the announcement")
            }
            VStack(alignment: .trailing, spacing: 2) {
                Text(event.at.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))).font(.system(size: 12, weight: .medium))
                note(DisplayFormatter().clock(event.at))
            }.monospacedDigit()
        }.padding(.vertical, 2).accessibilityElement(children: .combine)
    }

    // MARK: What comes next

    var comingUp: some View {
        struct Item: Identifiable {
            let id: String, at: Date, provider: ProviderKind, title: String, detail: String, warn: Bool
        }
        let formatter = DisplayFormatter()
        var items = overviewItems.compactMap { item -> Item? in
            guard let reset = item.reset, reset > model.now else { return nil }
            // What is left now says nothing about what will be left then, so without a projection there is no forecast. Nor
            // does an old reading, however much was left when it was taken.
            let unused = item.atLeast ? nil : item.projected.map { max(0, 1 - $0) }
            let detail: String
            if item.verdict == .usedUp { detail = "Used up until then" }
            else if item.overdue { detail = "May be used up by now, at this rate" }
            else if item.runout != nil { detail = "Runs out before it, at this rate" }
            else if !item.known { detail = item.quota.status }
            else if item.atLeast { detail = DisplayFormatter.percent(item.left) + " left at most. No recent reading to tell more" }
            else if !item.quota.confirmed { detail = item.quota.status }
            else if let unused { detail = unused < 0.005 ? "Nothing left over by then" : DisplayFormatter.percent(unused) + " goes unused at this rate" }
            else { detail = DisplayFormatter.percent(item.left) + " left. Too early for a forecast" }
            return Item(id: item.id, at: reset, provider: item.quota.state.provider, title: TraceLine.shortName(item.label), detail: detail,
                        warn: (unused ?? 0) > 0.25 && item.verdict != .usedUp && item.runout == nil)
        }
        for state in model.cards {
            guard let balance = state.manualResets(at: model.now), let next = balance.next else { continue }
            items.append(Item(id: state.id + "/credit", at: next, provider: state.provider, title: PaceSummary.short(state.label) + " manual reset",
                              detail: balance.count == 1 ? "Expires. Use it before then." : "One of \(balance.count) expires. Use it before then.", warn: true))
        }
        return panel {
            Text("Coming up").font(.system(size: 16, weight: .semibold))
            if items.isEmpty { note("Appears once a limit has a reset time.") }
            ForEach(items.sorted { $0.at < $1.at }) { item in
                Rectangle().fill(rule).frame(height: 1)
                HStack(alignment: .top, spacing: 9) {
                    BrandGlyph(provider: item.provider, color: providerInk(item.provider), size: 14).padding(.top, 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                        Text(item.detail).font(.system(size: 11.5)).foregroundStyle(item.warn ? palette.amber : palette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(formatter.near(item.at, now: model.now)).font(.system(size: 12, weight: .medium))
                        note("in " + DisplayFormatter.duration(item.at.timeIntervalSince(model.now)))
                    }.monospacedDigit()
                }.accessibilityElement(children: .combine)
            }
        }
    }

    func providerInk(_ provider: ProviderKind) -> Color {
        model.config.enabledRings.flatMap(\.subscriptions).first { $0.provider == provider }.map { ink($0.rgba) } ?? palette.muted
    }

    // MARK: News

    var announcements: some View {
        let on = model.config.insights.resetNews != false
        let wanted = Set(model.config.enabledRings.flatMap(\.subscriptions).map(\.provider))
        let posts = model.news.filter { wanted.contains($0.provider) }.prefix(7)
        let seen = Dictionary(model.resetLog.compactMap { event in event.post.map { ($0.id, event) } }, uniquingKeysWith: { a, _ in a })
        return panel {
            HStack(alignment: .firstTextBaseline) {
                Text("Announcements").font(.system(size: 16, weight: .semibold))
                Spacer()
                Link(ResetNews.credit, destination: ResetNews.site).font(.system(size: 11))
            }
            if !on { note("Reset news is off. You can turn it on in Settings.") }
            else if posts.isEmpty { note("No announcement yet. RingBar checks a few times an hour.") }
            ForEach(Array(posts)) { post in
                Rectangle().fill(rule).frame(height: 1)
                HStack(alignment: .top, spacing: 9) {
                    BrandGlyph(provider: post.provider, color: providerInk(post.provider), size: 14).padding(.top, 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Link(destination: post.url) { Text(post.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(palette.text) }
                            .help("Open the post")
                        note(seen[post.id].map { "Yours: " + DisplayFormatter().dayTime($0.at) + ", " + DisplayFormatter.percent($0.usedBefore) + " back" } ?? post.author).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    note(post.postedAt.formatted(.dateTime.day().month(.abbreviated))).monospacedDigit()
                }.accessibilityElement(children: .combine)
            }
            if on, !posts.isEmpty {
                note("Codex and Antigravity announce resets in public. A post doesn't mean that every account was reset.")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: On the Overview

    @ViewBuilder var latestResets: some View {
        let recent = model.resetLog.filter { $0.window.duration > 86_400 }.prefix(3)
        if !recent.isEmpty {
            panel {
                HStack(alignment: .firstTextBaseline) {
                    Text("Latest resets").font(.system(size: 16, weight: .semibold))
                    Spacer()
                    Button("All resets") { model.page = .resets }.buttonStyle(.link).font(.system(size: 12))
                }
                HStack(alignment: .top, spacing: 18) {
                    ForEach(Array(recent)) { event in
                        Button { model.page = .resets } label: {
                            HStack(alignment: .top, spacing: 9) {
                                BrandGlyph(provider: event.provider, color: subscriptionInk(event.quotaID), size: 16).padding(.top, 1)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 5) {
                                        Image(systemName: event.symbol).font(.system(size: 9.5, weight: .bold))
                                        Text(event.title).font(.system(size: 12.5, weight: .semibold))
                                    }.foregroundStyle(event.early ? resetInk(event) : palette.text).lineLimit(1)
                                    note(TraceLine.shortName(model.label(event.quotaID)) + " · " + DisplayFormatter().dayDateTime(event.at)).lineLimit(1)
                                    note(resetDetail(event)).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }.padding(6)
                        }.buttonStyle(HoverButton(radius: 9)).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.padding(.horizontal, -6)
            }
        }
    }
}
