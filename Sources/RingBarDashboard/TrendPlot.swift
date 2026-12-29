import SwiftUI
import RingBarCore

/// The same palette and series order are used by the plot, isolate buttons and table.
struct TraceLine: Identifiable {
    let trend: TrendSeries
    let trace: TraceGeometry
    let color: Color
    var id: String { trend.id }
    var quota: QuotaInsight { trend.quota }
    var label: String { quota.state.label }
    static func shortName(_ name: String) -> String {
        name.replacingOccurrences(of: " · weekly", with: " · 7d").replacingOccurrences(of: " Models ·", with: " ·")
            .replacingOccurrences(of: " models ·", with: " ·").replacingOccurrences(of: "Claude and GPT", with: "Claude + GPT")
    }
    var legend: String { Self.shortName(label) }
}

struct TrendPlot: View {
    let lines: [TraceLine]
    let start, end: Date
    let pace, detail, preview: Bool
    let focus: String?
    @Environment(\.colorScheme) private var scheme
    @FocusState private var inspecting: Bool
    @State private var selectedTime: Date?
    @State private var pointer: CGPoint?
    @State private var keyOrigin: CGPoint?
    @State private var nearest: String?
    @State private var picked: String?

    var p: Palette { Palette(dark: scheme == .dark) }
    var span: Double { max(1, end.timeIntervalSince(start)) }
    var ticks: [Double] {
        guard pace else { return [1,0.75,0.5,0.25,0] }
        let extent = lines.map { line in
            line.trace.runs.reduce(abs(line.quota.confirmed ? line.quota.delta : 0)) { largest, run in
                max(largest, run.map { abs($0.value) }.max() ?? 0)
            }
        }.max() ?? 1
        let limit = [0.2, 0.4, 0.6, 0.8, 1, 1.5, 2].first { $0 >= extent } ?? 2
        return [limit,limit/2,0,-limit/2,-limit]
    }
    var inspectionLine: TraceLine? {
        if let id = focus ?? picked, let match = lines.first(where: { $0.id == id }) { return match }
        return lines.first { !$0.trace.runs.isEmpty }
    }
    var active: String? { selectedTime != nil ? inspectionLine?.id : focus ?? nearest }

    func step(_ direction: Int) {
        guard let line = inspectionLine else { return }
        let times = (line.trace.stops + line.trace.resets.filter { $0 >= start && $0 < end }).sorted()
        guard !times.isEmpty else { return }
        if let selectedTime {
            self.selectedTime = direction < 0 ? times.last { $0 < selectedTime } ?? times.first
                                             : times.first { $0 > selectedTime } ?? times.last
        } else { selectedTime = direction < 0 ? times.last : times.first }
        if let pointer { keyOrigin = pointer }
        pointer = nil
        nearest = nil
    }
    var summary: String {
        if let date = selectedTime, let line = inspectionLine {
            let reading = line.trace.reading(at: date).map { format($0.value) } ?? "No reading"
            let reset = line.trace.dropped(near: date) ? "Usage decreased in the same period, " :
                line.trace.reset(near: date) == nil ? "" : "Reset, "
            return line.label + ", " + date.formatted(date: .abbreviated, time: .shortened) + ", " + reset + reading
        }
        return lines.map { line in
            line.label + " " + (line.quota.confirmed ? format(pace ? line.quota.delta : line.quota.used) : line.quota.status)
        }.joined(separator: ", ")
    }
    func date(_ value: Double) -> String {
        let at = start.addingTimeInterval(value * span)
        return span <= 86400 ? at.formatted(.dateTime.hour().minute()) : at.formatted(.dateTime.day().month(.abbreviated))
    }
    func format(_ value: Double) -> String {
        pace ? Self.percentagePoints(value) : DisplayFormatter.percent(value)
    }
    static func percentagePoints(_ value: Double) -> String {
        abs(value) < 0.0005 ? "0.0 pp" : String(format: "%+.1f pp", value * 100)
    }
    func axis(_ tick: Double) -> String {
        String(format: pace ? (tick == 0 ? "%.0f pp" : "%+.0f pp") : "%.0f%%", tick * 100)
    }

    var body: some View {
        let labels = ticks
        let scale = labels[0]
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .trailing, spacing: 0) {
                    ForEach(labels, id: \.self) { tick in
                        Text(axis(tick)).font(.system(size: 11, weight: tick == 0 ? .semibold : .regular))
                            .foregroundStyle(pace && tick == 0 ? p.text : p.muted).monospacedDigit()
                        if tick != labels.last { Spacer() }
                    }
                }.frame(width: pace ? 48 : 34, alignment: .trailing)
                GeometryReader { proxy in
                    let size = proxy.size
                    // Keep the grid still during the trace reveal. Give the endpoint circles
                    // their own bleed area so the mask doesn't cut them in half.
                    Canvas { ctx, plot in drawGrid(&ctx, plot, labels: labels, scale: scale) }
                        .allowsHitTesting(false)
                    Canvas { ctx, _ in
                        ctx.translateBy(x: 6, y: 6)
                        drawTraces(&ctx, size, scale: scale)
                    }
                        .frame(width: size.width + 12, height: size.height + 12)
                        .modifier(TraceReveal(preview: preview))
                        .padding(-6)
                        .allowsHitTesting(false)
                    Button {
                        inspecting = true
                        if let location = pointer {
                            let selection = hit(location, size, scale)
                            picked = selection?.line.id
                            selectedTime = selection?.sample.at ?? time(location, size)
                            keyOrigin = location
                            pointer = nil
                            nearest = nil
                        } else { step(1) }
                    } label: {
                        Color.clear.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityLabel("Inspect readings")
                        .onContinuousHover { event in
                            switch event {
                            case .active(let loc):
                                if selectedTime != nil, let origin = keyOrigin,
                                   hypot(loc.x - origin.x, loc.y - origin.y) < 5 { return }
                                selectedTime = nil
                                keyOrigin = nil
                                picked = nil
                                pointer = loc
                                // A stationary pointer can already be inside a newly opened chart.
                                // Only highlight a nearby trace and leave the rest readable.
                                let match = hit(loc, size, scale)
                                nearest = (match?.distance ?? .infinity) <= 12 ? match?.line.id : nil
                            case .ended:
                                keyOrigin = nil
                                pointer = nil
                                nearest = nil
                            }
                        }
                    if let selectedTime {
                        cursor(CGPoint(x: x(selectedTime, size), y: 0), size: size, scale: scale).allowsHitTesting(false)
                    } else if let pointer {
                        cursor(pointer, size: size, scale: scale)
                            .allowsHitTesting(false)
                    }
                }.padding(.vertical, 7)
            }.frame(height: detail ? 218 : 245)
            HStack(spacing: 0) {
                ForEach(0...6, id: \.self) { i in
                    if i > 0 { Spacer(minLength: 0) }
                    Text(date(Double(i)/6)).font(.system(size: 11)).foregroundStyle(p.muted).monospacedDigit()
                }
            }.padding(.leading, pace ? 60 : 46)
        }
        .padding(6)
        .contentShape(.focusEffect, RoundedRectangle(cornerRadius: 8))
        .focusable(true, interactions: .edit)
        .focused($inspecting)
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onKeyPress(.escape) {
            guard selectedTime != nil || pointer != nil else { return .ignored }
            selectedTime = nil
            pointer = nil
            nearest = nil
            inspecting = false
            return .handled
        }
        .onChange(of: inspecting) { if !inspecting { selectedTime = nil; picked = nil } }
        .onChange(of: focus) { selectedTime = nil; picked = nil }
        .accessibilityElement(children: .ignore)
            .accessibilityLabel(pace ? "Difference from even pace, in percentage points" : "Share of allowance used")
            .accessibilityValue(summary)
            .accessibilityHint("Isolate a series or use the first one. Use the left and right arrows to inspect samples.")
            .accessibilityAdjustableAction { step($0 == .increment ? 1 : -1) }
        .padding(-6)
    }

    func x(_ date: Date, _ size: CGSize) -> CGFloat { date.timeIntervalSince(start) / span * size.width }
    func y(_ value: Double, _ size: CGSize, _ scale: Double) -> CGFloat {
        (scale - value) * size.height / (pace ? 2 * scale : scale)
    }
    func time(_ loc: CGPoint, _ size: CGSize) -> Date {
        start.addingTimeInterval(span * min(1, max(0, loc.x / max(1, size.width))))
    }

    struct Hit {
        let line: TraceLine
        let sample: TraceGeometry.Sample
        let distance: CGFloat
    }
    func hit(_ loc: CGPoint, _ size: CGSize, _ scale: Double) -> Hit? {
        let date = time(loc, size)
        return lines.compactMap { line -> Hit? in
            let only = selectedTime == nil ? focus : inspectionLine?.id
            guard only == nil || only == line.id, let sample = line.trace.reading(at: selectedTime ?? date) else { return nil }
            return Hit(line: line, sample: sample, distance: abs(y(sample.value, size, scale) - loc.y))
        }.min { $0.distance < $1.distance }
    }

    @ViewBuilder func cursor(_ loc: CGPoint, size: CGSize, scale: Double) -> some View {
        let value = hit(loc, size, scale)
        let cursorTime = selectedTime ?? time(loc, size)
        let reset = (value?.line ?? inspectionLine)?.trace.reset(near: cursorTime)
        let date = selectedTime ?? value?.sample.at ?? cursorTime
        let pos = x(date, size)
        let width = min(208.0, size.width * 0.44)
        Rectangle().fill(p.muted.opacity(0.55)).frame(width: 1, height: size.height).offset(x: pos)
        if let value {
            Circle().fill(value.line.color).overlay(Circle().stroke(p.paper, lineWidth: 2))
                .shadow(color: value.line.color.opacity(0.4), radius: 5)
                .frame(width: 11, height: 11)
                .position(x: pos, y: y(value.sample.value, size, scale))
        }
        VStack(alignment: .leading, spacing: 5) {
            Text(date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(p.muted)
            if let reset, reset >= start { Label("Reset " + reset.formatted(.dateTime.day().month().hour().minute()), systemImage: "arrow.clockwise").font(.caption) }
            if let value {
                if value.line.trace.dropped(near: date) {
                    Text("Usage fell within this period").font(.caption).foregroundStyle(p.amber)
                }
                HStack(spacing: 6) {
                    Circle().fill(value.line.color).frame(width: 8,height: 8)
                    Text(value.line.label).lineLimit(2).font(.system(size: 12, weight: .medium))
                }
                Text(format(value.sample.value)).font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit()
            } else if reset == nil {
                Text(detail && date > (lines.first?.quota.now ?? end) ? "Forecast period" : "No reading").fontWeight(.medium)
                if let line = inspectionLine, let around = surroundings(line, cursorTime) {
                    Text(around).font(.caption).foregroundStyle(p.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
        }.padding(12).frame(width: width, alignment: .leading)
            .background(p.paper, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(p.line))
            .shadow(color: .black.opacity(0.13), radius: 8, y: 4)
            .offset(x: pos > size.width/2 ? pos-width-12 : pos+12, y: 5)
    }

    /// What the readings on either side say about a moment without one.
    func surroundings(_ line: TraceLine, _ date: Date) -> String? {
        guard let bridge = line.trace.bridge(at: date) else { return nil }
        let name = line.legend + ": "
        switch bridge.kind {
        case .gap: return name + "\(format(bridge.from.value)) before, \(format(bridge.to.value)) after"
        case .tail: return pace ? nil : name + "at least \(format(bridge.from.value))"
        case .rise: return pace ? nil : name + "\(format(bridge.to.value)) at the first reading after the reset"
        case .drop, .unknown: return nil
        }
    }

    func drawGrid(_ ctx: inout GraphicsContext, _ size: CGSize, labels: [Double], scale: Double) {
        func py(_ value: Double) -> CGFloat { y(value, size, scale) }
        if pace {
            let tint = Gradient(colors: [p.alert.opacity(0.062), p.alert.opacity(0.006)])
            ctx.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: py(0))),
                     with: .linearGradient(tint, startPoint: .zero, endPoint: CGPoint(x: 0, y: py(0))))
        }
        for tick in labels {
            let zero = pace && tick == 0
            ctx.rule(.init(x: 0, y: py(tick)), .init(x: size.width, y: py(tick)),
                 zero ? p.muted.opacity(0.78) : p.line, zero ? 1.25 : 0.8, dash: zero ? [5,5] : [])
        }
        if detail { ctx.rule(.init(x: 0, y: py(0)), .init(x: size.width, y: 0), p.muted.opacity(0.65), 1.4, dash: [6,5]) }
    }

    func drawTraces(_ ctx: inout GraphicsContext, _ size: CGSize, scale: Double) {
        func px(_ date: Date) -> CGFloat { x(date, size) }
        func py(_ value: Double) -> CGFloat { y(value, size, scale) }
        for line in lines.sorted(by: { $0.id != active && $1.id == active }) {
            let q = line.quota
            let key = active == line.id
            let faded = active != nil && !key
            var layer = ctx
            layer.opacity = faded ? (focus == nil && selectedTime == nil ? 0.64 : 0.33) : 1
            if key || lines.count == 1 {
                for reset in line.trace.resets where reset > start && reset < end {
                    let location = px(reset)
                    ctx.rule(CGPoint(x: location, y: 0), CGPoint(x: location, y: size.height), line.color.opacity(0.24))
                    if reset == line.trace.resets.last, location > 46, location < size.width - 46, pointer == nil, selectedTime == nil {
                        let label = Text("Reset").font(.system(size: 10, weight: .medium)).foregroundStyle(p.muted)
                        ctx.draw(label, at: CGPoint(x: location + 5, y: 5), anchor: .topLeading)
                    }
                }
            }
            let area = pace ? 0.0 : key || lines.count == 1 ? 0.20 : 0.059
            line.trace.draw(in: &layer, color: line.color, width: key ? 3.1 : 2.25, area: area,
                            baseline: py(0), x: px, y: py)
            guard q.confirmed, q.now >= start, q.now <= end else { continue }
            let point = CGPoint(x: px(q.now), y: py(pace ? q.delta : q.used))
            if detail {
                ctx.rule(point, CGPoint(x: size.width, y: py(1)), p.positive, 2)
                if q.forecastReady, let elapsed = q.state.pace?.elapsedAtReading {
                    ctx.rule(point, CGPoint(x: px(q.runout ?? end), y: py(min(1,q.used/elapsed))), p.amber, 2, dash: [6,5])
                }
            }
            let cap = Path(ellipseIn: CGRect(x: point.x-3.4,y: point.y-3.4,width: 6.8,height: 6.8))
            layer.stroke(cap, with: .color(p.paper), lineWidth: 3)
            layer.fill(cap, with: .color(line.color))
        }
    }
}

private extension GraphicsContext {
    mutating func rule(_ a: CGPoint, _ b: CGPoint, _ color: Color, _ width: Double = 1, dash: [CGFloat] = []) {
        var path = Path()
        path.move(to: a)
        path.addLine(to: b)
        stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, dash: dash))
    }
}
