import SwiftUI
import RingBarCore

/// Canvas keeps a multi-month selection lightweight. The crosshair reads from the same samples as the paths.
struct TrendPlot: View {
    let series: [TrendSeries]
    let start, end: Date
    let pace, detail: Bool
    let resolution: Double
    @Environment(\.colorScheme) var scheme
    @State private var hover: Double?

    var span: Double { max(1, end.timeIntervalSince(start)) }
    var ticks: [Double] { pace ? [1,0.5,0,-0.5,-1] : [1,0.75,0.5,0.25,0] }
    func color(_ row: TrendSeries) -> Color {
        Color(row.quota.state.color.allowanceColor(scheme == .dark ? .dark : .light))
    }
    func date(_ value: Double) -> String {
        let at = start.addingTimeInterval(value * span)
        return span <= 86400 ? at.formatted(.dateTime.hour().minute()) : at.formatted(.dateTime.day().month(.abbreviated))
    }
    func annotation(_ t: TrendSeries) -> String {
        guard let hover else { return t.quota.state.label }
        let at = start.addingTimeInterval(span * hover)
        guard let point = t.points.last(where: { $0.at <= at }), !point.stale, at.timeIntervalSince(point.at) <= resolution * 2,
              let delta = TrendSeries.deviation(point) else { return t.quota.state.label + "  —" }
        let text = pace ? String(format: "%+.1f pp", 100 * delta) : DisplayFormatter.percent(point.used)
        return t.quota.state.label + "  " + text
    }

    var body: some View {
        VStack(spacing: 9) {
            HStack(spacing: 8) {
                VStack(alignment: .trailing, spacing: 0) {
                    ForEach(ticks, id: \.self) { tick in
                        Text("\(Int(tick*100))%").font(.caption2).foregroundStyle(.secondary)
                        if tick != ticks.last { Spacer() }
                    }
                }.frame(width: 38, alignment: .trailing)
                GeometryReader { proxy in
                    Canvas { context, size in draw(&context, size) }
                        .contentShape(Rectangle()).onContinuousHover { event in
                            switch event {
                            case .active(let location): hover = min(1,max(0,location.x/max(proxy.size.width,1)))
                            case .ended: hover = nil
                            }
                        }
                }.padding(.vertical, 6)
            }.frame(height: detail ? 204 : 240)
            HStack(spacing: 0) {
                ForEach(0...6, id: \.self) { i in
                    if i > 0 { Spacer() }
                    Text(date(Double(i)/6)).font(.caption2).foregroundStyle(.secondary)
                }
            }.padding(.leading, 46)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 206), alignment: .leading)], alignment: .leading, spacing: 5) {
                ForEach(series) { row in
                    HStack(spacing: 5) {
                        Circle().fill(color(row)).frame(width: 7, height: 7)
                        Text(annotation(row)).font(.caption).monospacedDigit()
                    }
                }
            }
            if let hover { Text(start.addingTimeInterval(span * hover).formatted(date: .abbreviated, time: .shortened)).font(.caption) }
        }.accessibilityElement(children: .combine)
    }

    func draw(_ ctx: inout GraphicsContext, _ size: CGSize) {
        func x(_ d: Date) -> CGFloat { d.timeIntervalSince(start) / span * size.width }
        func y(_ v: Double) -> CGFloat { (1 - v) * size.height / (pace ? 2 : 1) }
        func line(_ a: CGPoint, _ b: CGPoint, color: Color, width: Double = 1, dash: [CGFloat] = []) {
            var path = Path()
            path.move(to: a)
            path.addLine(to: b)
            ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, dash: dash))
        }
        let rect = CGRect(origin: .zero, size: size)
        if pace {
            let gradient = Gradient(colors: [.red.opacity(0.17),.orange.opacity(0.085),.clear,.green.opacity(0.08),.green.opacity(0.17)])
            ctx.fill(Path(rect), with: .linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
        }
        for tick in ticks {
            line(CGPoint(x: 0, y: y(tick)), CGPoint(x: size.width, y: y(tick)), color: .secondary.opacity(tick == 0 ? 0.6 : 0.22))
        }
        if detail { line(CGPoint(x: 0, y: y(0)), CGPoint(x: size.width, y: 0), color: .secondary, dash: [5,4]) }
        ctx.clip(to: Path(rect.insetBy(dx: -2, dy: -2)))
        for (idx, t) in series.enumerated() {
            let q = t.quota
            var path = Path()
            var previous: UsagePoint?
            for p in t.points {
                guard let delta = TrendSeries.deviation(p) else { previous = nil; continue }
                let position = CGPoint(x: x(p.at), y: y(pace ? delta : p.used))
                if let last = previous, TrendSeries.samePeriod(p,last), p.at.timeIntervalSince(last.at) <= resolution * 1.9 {
                    path.addLine(to: CGPoint(x: position.x, y: y(pace ? delta - p.used + last.used : last.used)))
                    path.addLine(to: position)
                } else {
                    if let reset = p.windowStart, reset >= start, abs(p.at.timeIntervalSince(reset)) <= resolution * 1.9 {
                        path.move(to: CGPoint(x: x(reset), y: y(0)))
                        path.addLine(to: position)
                    } else { path.move(to: position) }
                }
                previous = p
            }
            let dashed = series[..<idx].contains(where: { $0.quota.account == q.account })
            ctx.stroke(path, with: .color(color(t)), style: StrokeStyle(lineWidth: 1.8, lineJoin: .round, dash: dashed ? [5,3] : []))
            guard q.confirmed else { continue }
            let point = CGPoint(x: x(q.now), y: y(pace ? q.delta : q.used))
            if detail {
                line(point, CGPoint(x: size.width, y: y(1)), color: .green, width: 2)
                if q.forecastReady, let elapsed = q.state.pace?.elapsedAtReading {
                    line(point, CGPoint(x: x(q.runout ?? end), y: y(min(1,q.used/elapsed))), color: .orange, width: 2, dash: [5,3])
                }
            }
            ctx.fill(Path(ellipseIn: CGRect(x: point.x-3,y: point.y-3,width: 6,height: 6)), with: .color(color(t)))
        }
        if let hover {
            let x = size.width * hover
            line(CGPoint(x: x,y: 0),CGPoint(x: x,y: size.height),color: .secondary)
        }
    }
}
