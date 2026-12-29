import SwiftUI
import RingBarCore

/// Cache writes are new work. Reasoning is already included in output.
struct UsageMix: Equatable {
    var fresh = 0.0, cached = 0.0, output = 0.0
    var sum: Double { fresh + cached + output }

    @MainActor init(_ total: UsageTotal) {
        fresh = Double(total.input + total.write)
        cached = Double(total.read)
        output = Double(total.output)
    }

    @MainActor init(costIn model: DashboardModel) {
        for row in model.analysisBuckets {
            guard let cost = model.values[row], cost > 0 else { continue }
            var part = row
            part.input = 0
            part.cacheWrite = 0
            part.output = 0
            part.reasoning = 0
            let hit = row.cacheRead == 0 ? 0 : min(cost, model.price(part) ?? 0)
            part.cacheRead = 0
            part.output = row.output
            let out = row.output == 0 ? 0 : min(cost - hit, model.price(part) ?? 0)
            fresh += cost - hit - out
            cached += hit
            output += out
        }
    }
}

extension DashboardView {
    func usageMix(_ total: UsageTotal, dollars: Bool) -> some View {
        let mix = dollars ? UsageMix(costIn: model) : UsageMix(total)
        let parts = [mix.fresh, mix.cached, mix.output]
        let labels = ["Uncached input", "Cached input", "Output"]
        let colors = [Color(hex: dark ? 0x79AAFF : 0x386FE0), Color(hex: dark ? 0x42DCBD : 0x009678),
                      Color(hex: dark ? 0xBC99FF : 0x8B5AD8)]
        let share = parts.map { mix.sum > 0 ? $0 / mix.sum : 0 }
        let saved = total.cost + total.savings
        let middle = dollars ? (saved > 0 ? DisplayFormatter.percent(total.savings / saved) : "—") : total.rate
        return HStack(spacing: 22) {
            ZStack {
                Canvas { context, size in
                    let point = CGPoint(x: size.width / 2, y: size.height / 2)
                    var angle = -90.0
                    for i in parts.indices where share[i] > 0 {
                        let sweep = 360 * share[i]
                        let gap = share[i] == 1 ? 0 : min(1.35, sweep * 0.09)
                        var path = Path()
                        path.addArc(center: point, radius: point.x - 7, startAngle: .degrees(angle + gap),
                                    endAngle: .degrees(angle + sweep - gap), clockwise: false)
                        context.stroke(path, with: .color(colors[i]), lineWidth: 13)
                        angle += sweep
                    }
                }.accessibilityHidden(true)
                VStack(spacing: 0) {
                    Text(middle).font(.system(size: 18, weight: .bold, design: .rounded)).modifier(RollValue(text: middle))
                    Text(dollars ? "saved" : "hits").font(.system(size: 10)).foregroundStyle(palette.muted)
                }
            }.frame(width: 94, height: 94)
            VStack(spacing: 7) {
                ForEach(parts.indices, id: \.self) { i in
                    HStack(spacing: 8) {
                        Circle().fill(colors[i]).frame(width: 9, height: 9)
                        Text(labels[i])
                        Spacer(minLength: 8)
                        marked(dollars ? money(parts[i]) : count(Int64(parts[i]))).fontWeight(.semibold)
                        Text(mix.sum > 0 ? DisplayFormatter.percent(share[i]) : "—")
                            .foregroundStyle(palette.muted).frame(width: 48, alignment: .trailing)
                    }.font(.system(size: 12.5)).monospacedDigit().accessibilityElement(children: .combine)
                }
            }.frame(minWidth: 265, maxWidth: 385)
            VStack(alignment: .leading, spacing: 4) {
                Text(dollars ? "Without cache hits" : "Cache writes are fresh input").font(.system(size: 12.5, weight: .semibold))
                if dollars {
                    marked(money(saved)).font(.system(size: 19, weight: .bold, design: .rounded))
                    note("At regular input prices for reads. Priced tokens only.")
                } else {
                    note("\(count(total.write)) written to cache. Hit rate counts input only. The ring includes output.")
                }
            }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.vertical, 4)
    }
}
