import SwiftUI
import RingBarCore

struct VolumePlot: View {
    struct Column: Identifiable {
        var id: Date
        var amounts: [Double]
        var hasData: Bool
        var total: Double { amounts.reduce(0, +) }
    }
    let columns: [Column]
    let groups: [String]
    let colors: [Color]
    let hourly: Bool
    let compact: Bool
    let preview: Bool
    let dollars: Bool
    let currencySymbol: String
    let marker: String
    let label: (Double) -> String
    @Environment(\.dashboardStill) private var reduced
    @State private var revealed = false
    @State private var hover: Int?
    @FocusState private var inspecting: Bool
    @State private var keyboard = false
    @State private var lastPointerColumn: Int?
    func step(_ direction: Int) {
        guard !columns.isEmpty else { return }
        keyboard = true
        hover = min(columns.count - 1, max(0, (hover ?? (direction > 0 ? -1 : columns.count)) + direction))
    }
    var spoken: String {
        guard let hover, columns.indices.contains(hover) else { return "\(columns.count) periods" }
        let col = columns[hover]
        let value = col.hasData ? label(col.total) : "No recorded value"
        let details = groups.indices.filter { col.amounts[$0] > 0 }.map { groupName(groups[$0]) + " " + label(col.amounts[$0]) }
        return ([date(col.id, full: true), value] + details).joined(separator: ", ")
    }
    @State private var highlight: String?
    @Environment(\.colorScheme) private var scheme
    var p: Palette { Palette(dark: scheme == .dark) }

    static func series(_ rows: [DashboardView.Bar], from: Date, to: Date, hourly: Bool, groups: [String],
                       calendar: Calendar = .current) -> [Column] {
        let component: Calendar.Component = hourly ? .hour : .day
        func floor(_ d: Date) -> Date { calendar.dateInterval(of: component, for: d)?.start ?? d }
        let index = Dictionary(grouping: rows, by: { floor($0.at) })
        // Include empty dates and retain local day boundaries through time zone changes.
        var at = floor(from)
        var result: [Column] = []
        while at < to {
            let values = Dictionary(grouping: index[at] ?? [], by: \.group)
            let amounts = groups.map { group in values[group]?.reduce(0) { $0 + $1.amount } ?? 0 }
            result.append(Column(id: at, amounts: amounts, hasData: !values.isEmpty))
            guard let next = calendar.date(byAdding: component, value: 1, to: at), next > at else { break }
            at = next
        }
        return result
    }

    static func ceiling(_ value: Double) -> Double {
        guard value.isFinite, value > 0 else { return 1 }
        let unit = pow(10, floor(log10(value)))
        return ceil(value / unit * 2) * unit / 2
    }

    var body: some View {
        let maxY = Self.ceiling(columns.map(\.total).max() ?? 0)
        let ticks = compact ? 2 : 4
        let selected = highlight.flatMap { groups.firstIndex(of: $0) }
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .trailing, spacing: 0) {
                    ForEach(0...ticks, id: \.self) { n in
                        if n > 0 { Spacer() }
                        let amount = maxY * Double(ticks-n) / Double(ticks)
                        marked(axis(amount)).font(.system(size: 11)).foregroundStyle(p.muted).monospacedDigit()
                    }
                }.frame(width: dollars ? 78 : 50, alignment: .trailing)
                GeometryReader { geo in
                    let w = geo.size.width / Double(max(columns.count, 1))
                    Canvas { ctx, size in
                        for i in 0...ticks {
                            let y = size.height * Double(i) / Double(ticks)
                            ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(p.line))
                        }
                    }.allowsHitTesting(false)
                    Canvas { ctx, size in
                        for (i, column) in columns.enumerated() where column.total > 0 {
                            let h = size.height * column.total / maxY
                            let rect = CGRect(x: w * (Double(i) + 0.115), y: size.height - h, width: w * 0.77, height: h)
                            let radius = min(5, rect.width / 3, h/2)
                            var layer = ctx
                            layer.clip(to: Path(roundedRect: rect, cornerRadius: radius))
                            var bottom = size.height
                            for (j, value) in column.amounts.enumerated() where value > 0 {
                                let height = size.height * value / maxY
                                let band = CGRect(x: rect.minX, y: bottom-height, width: rect.width, height: height + 0.3)
                                let dim = (hover != nil && hover != i) || (selected != nil && selected != j)
                                let color = colors[j].opacity(dim ? 0.28 : 1)
                                let gradient = Gradient(colors: [color, color.opacity(0.83)])
                                layer.fill(Path(band), with: .linearGradient(gradient,
                                    startPoint: .init(x: 0, y: band.minY), endPoint: .init(x: 0, y: bottom)))
                                bottom -= height
                            }
                        }
                    }
                    .scaleEffect(x: 1, y: reduced || preview || revealed ? 1 : 0, anchor: .bottom)
                    .animation(reduced || preview ? nil : .smooth(duration: 0.44), value: revealed)
                    .onAppear { revealed = true }
                    .allowsHitTesting(false)
                    Button {
                        inspecting = true
                        if hover == nil { step(1) }
                        keyboard = true
                    } label: {
                        Color.clear.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .accessibilityLabel("Inspect values")
                    .onContinuousHover { phase in
                        if case .active(let pos) = phase, w > 0 {
                            let column = min(columns.count-1, max(0, Int(pos.x / w)))
                            guard !keyboard || column != lastPointerColumn else { return }
                            keyboard = false
                            lastPointerColumn = column
                            hover = column
                        } else {
                            lastPointerColumn = nil
                            if !keyboard { hover = nil }
                        }
                    }
                    if let hover, columns.indices.contains(hover) {
                        let col = columns[hover]
                        let center = w * (Double(hover)+0.5)
                        let width = min(195, geo.size.width * 0.48)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(date(col.id, full: true)).font(.caption).foregroundStyle(p.muted)
                            marked(col.hasData ? label(col.total) : "No recorded value")
                                .font(.system(size: 16, weight: .semibold, design: .rounded))
                            if !compact {
                                ForEach(groups.indices, id: \.self) { j in
                                    if col.amounts[j] > 0 {
                                        HStack(spacing: 5) {
                                            Circle().fill(colors[j]).frame(width: 6, height: 6)
                                            Text(groupName(groups[j])).lineLimit(1).truncationMode(.middle)
                                            Spacer()
                                            marked(label(col.amounts[j]))
                                        }.font(.system(size: 11))
                                    }
                                }
                            }
                        }.padding(10).frame(width: width, alignment: .leading)
                            .background(p.paper, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(p.line))
                            .shadow(color: .black.opacity(0.12), radius: 7, y: 3)
                            .offset(x: center < geo.size.width/2 ? min(center + w, geo.size.width-width) : max(0, center - w - width))
                            .allowsHitTesting(false)
                    }
                }.padding(.vertical, 6)
            }.frame(height: compact ? 105 : 203)
            HStack(spacing: 0) {
                let steps = max(0,min(compact ? 3 : 6, columns.count - 1))
                ForEach(0...steps, id: \.self) { i in
                    if !columns.isEmpty {
                        if i > 0 { Spacer(minLength: 0) }
                        Text(date(columns[(columns.count - 1) * i / max(1,steps)].id)).font(.system(size: 11)).foregroundStyle(p.muted)
                    }
                }
            }.padding(.leading, 60)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: groups.contains(where: { $0.count > 13 }) ? 148 : 105),
                                              alignment: .leading)], alignment: .leading, spacing: 7) {
                ForEach(groups.indices, id: \.self) { i in
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 3).fill(colors[i]).frame(width: 9, height: 9)
                        Text(groupName(groups[i])).lineLimit(1).truncationMode(.middle).font(.system(size: 11.5, weight: .medium))
                    }.help(groups[i]).onHover { inside in highlight = inside ? groups[i] : nil }
                }
            }.padding(.top, 5)
        }
        .padding(6)
        .contentShape(.focusEffect, RoundedRectangle(cornerRadius: 8))
        .focusable(true, interactions: .edit)
        .focused($inspecting)
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onKeyPress(.escape) {
            guard hover != nil else { return .ignored }
            hover = nil
            keyboard = false
            inspecting = false
            return .handled
        }
        .onChange(of: inspecting) { if !inspecting { keyboard = false; hover = nil } }
        .accessibilityElement(children: .ignore)
            .accessibilityLabel(dollars ? "Estimated API value by period" : "Token use by period")
            .accessibilityValue(spoken)
            .accessibilityHint("Use the left and right arrows to inspect values.")
            .accessibilityAdjustableAction { step($0 == .increment ? 1 : -1) }
        .padding(-6)
    }
    private func groupName(_ group: String) -> String {
        ["codex": "Codex", "claude": "Claude", "openai": "OpenAI", "anthropic": "Claude API",
         "copilot": "Copilot", "foundry": "Foundry", "antigravity": "Antigravity", "grok": "Grok"][group] ?? group
    }
    private func axis(_ value: Double) -> String {
        if dollars && value < 1 && value > 0 { return label(value) }
        return (dollars ? currencySymbol : "") + value.formatted(.number.notation(.compactName).precision(.significantDigits(1...3))) + (dollars ? marker : "")
    }
    private func date(_ date: Date, full: Bool = false) -> String {
        if full { return date.formatted(date: .abbreviated, time: hourly ? .shortened : .omitted) }
        return hourly ? date.formatted(.dateTime.hour()) : date.formatted(.dateTime.day().month(.abbreviated))
    }
}
