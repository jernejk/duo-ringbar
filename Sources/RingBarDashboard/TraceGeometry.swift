import Foundation
import SwiftUI
import RingBarCore

/// Split before reducing. Neither the display curve nor inspection may cross a missing bucket or reset.
/// Where nothing was read, `bridges` say what is still known, to be drawn as dots and never as a reading.
struct TraceGeometry {
    struct Sample: Equatable {
        let at: Date
        let value: Double
    }
    /// A stretch without readings. Usage only grows inside a window and starts each window at zero, so both ends hold.
    struct Bridge: Equatable {
        enum Kind {
            /// Between two readings of the same window.
            case gap
            /// Usage fell inside one window: the provider corrected it or reset it without moving the date.
            case drop
            /// From the last reading to the window's reset (or to now). Usage was at least this much.
            case tail
            /// From zero at a reset to the first reading after it.
            case rise
            /// Whole windows without a single reading.
            case unknown
        }
        let kind: Kind
        let from: Sample
        let to: Sample
    }
    let runs: [[Sample]]
    let bridges: [Bridge]
    /// One outline per window with its gaps included, so the fill under a broken line doesn't turn into stripes.
    let areas: [[Sample]]
    let observations: [[Sample]]
    let resets: [Date]
    let drops: [Date]
    let resolution: TimeInterval

    private let exact: Bool
    private let inspectionRadius: TimeInterval

    /// Summarize each uninterrupted run on its own. Keep the start of the run and
    /// the last fresh observation in each bin. Never connect across an outage,
    /// even if it fits inside one of the labelled intervals.
    private static func summary(_ run: [Sample], interval: TimeInterval) -> [Sample] {
        guard let first = run.first, run.count > 2 else { return run }
        var output = [first]
        var slot: Double?
        for sample in run.dropFirst() {
            let bin = floor(sample.at.timeIntervalSince1970 / interval)
            if slot == bin { output.removeLast() }
            output.append(sample)
            slot = bin
        }
        return output
    }

    /// Thin dense runs at long ranges. The observation index remains at source resolution.
    static func interval(span: Double, resolution: Double, window: Double?) -> Double {
        let target = min(span / 120, (window ?? 604800) / 20)
        let choices: [Double] = [300, 600, 900, 1800, 3600, 7200, 10800, 14400, 21600, 43200, 86400]
        return max(resolution, choices.last(where: { $0 <= target }) ?? resolution)
    }

    /// Polls drift by a few seconds, so about once an hour one steps over a five-minute slot. Two fresh readings with one
    /// empty slot between them are no break: a poll that failed would have left a stale point there.
    static let stepped: TimeInterval = 600

    /// A break shorter than this is too narrow to show as dots at a given zoom, so the line runs through it.
    static func joining(span: Double) -> TimeInterval { max(stepped, span / 180) }

    /// `joining` closes breaks too short to see. `until` is where the plot ends, for the dots after the last reading.
    init(_ points: [UsagePoint], pace: Bool, resolution: TimeInterval, span: Double = 0, summary: TimeInterval? = nil,
         joining: TimeInterval = 0, until: Date? = nil) {
        let window = points.last.flatMap { p in p.windowStart.flatMap { a in p.windowEnd.map { $0.timeIntervalSince(a) } } }
        let bin = Self.interval(span: span, resolution: resolution, window: window)
        self.resolution = resolution
        exact = summary == nil && span == 0
        inspectionRadius = max(resolution, summary ?? 0)
        var result: [[Sample]] = []
        var prior: UsagePoint?
        var period: UsagePoint?
        var boundaries: [Date] = []
        var corrections: [Date] = []
        for p in points {
            guard let delta = TrendSeries.deviation(p), p.used.isFinite else {
                prior = nil
                continue
            }
            if let start = p.windowStart, period.map({ !TrendSeries.samePeriod($0, p) }) ?? true {
                boundaries.append(start)
            } else if let period, period.used - p.used > Stabilizer.dropThreshold + 1e-9 {
                // Some providers lower consumption without moving the reset date.
                // Do not draw a plunge or imply a new allowance has started.
                corrections.append(p.at)
                prior = nil
            }
            let next = Sample(at: p.at, value: pace ? delta : p.used)
            // `prior` is fresh here, and so is `p`.
            if let prior, Self.contiguous(prior, p, resolution)
                || joining >= Self.stepped && p.at.timeIntervalSince(prior.at) <= Self.stepped && TrendSeries.samePeriod(prior, p) {
                result[result.count - 1].append(next)
            } else {
                result.append([next])
            }
            prior = p
            period = p
        }
        let joined = Self.connect(points, pace: pace, resolution: resolution, joining: joining, until: until)
        if let summary, summary > resolution {
            observations = result.map { Self.summary($0, interval: summary) }
            runs = joining > 0 ? joined.runs.map { Self.summary($0, interval: summary) } : observations
        } else {
            observations = result
            runs = bin > resolution ? joined.runs.map { Self.thin($0, interval: bin) } : joined.runs
        }
        bridges = joined.bridges
        areas = joined.areas.map { bin > resolution || summary != nil ? Self.thin($0, interval: max(bin, summary ?? 0)) : $0 }
        resets = boundaries
        drops = corrections
    }

    /// Joins fresh readings into runs and describes every stretch between them.
    private static func connect(_ points: [UsagePoint], pace: Bool, resolution: TimeInterval, joining: TimeInterval,
                                until: Date?) -> (runs: [[Sample]], bridges: [Bridge], areas: [[Sample]]) {
        var runs: [[Sample]] = [], bridges: [Bridge] = [], areas: [[Sample]] = []
        /// What `used` in `p`'s window looks like at `at`, on this plot's axis.
        func sample(_ p: UsagePoint, used: Double, at: Date) -> Sample {
            guard pace, let a = p.windowStart, let b = p.windowEnd else { return Sample(at: at, value: used) }
            return Sample(at: at, value: used - UsageWindow(start: a, end: b).elapsedFraction(at: at))
        }
        func bridge(_ kind: Bridge.Kind, _ from: Sample, _ to: Sample) {
            guard to.at.timeIntervalSince(from.at) > max(joining, 0) || kind == .drop else { return }
            bridges.append(Bridge(kind: kind, from: from, to: to))
        }
        /// Closes `p`'s window: level until its reset, which a new window or the edge of the plot can bring forward.
        func finish(_ p: UsagePoint, before next: Date?) {
            guard let reset = p.windowEnd else { return }
            let end = next.map { min($0, reset) } ?? reset
            guard end > p.at else { return }
            let last = sample(p, used: p.used, at: p.at), edge = sample(p, used: p.used, at: end)
            bridge(.tail, last, edge)
            areas[areas.count - 1].append(edge)
        }
        /// Weeks with no reading at all still leave a trail along the axis. Even pace already marks zero on a pace plot.
        func skip(from: Date, to: Date) {
            guard !pace, to > from else { return }
            bridge(.unknown, Sample(at: from, value: 0), Sample(at: to, value: 0))
        }
        var last: UsagePoint?
        for p in points where p.used.isFinite && TrendSeries.deviation(p) != nil {
            let here = sample(p, used: p.used, at: p.at)
            if let last, TrendSeries.samePeriod(last, p) {
                let before = sample(last, used: last.used, at: last.at)
                let fell = last.used - p.used > Stabilizer.dropThreshold + 1e-9
                if !fell && (contiguous(last, p, resolution) || p.at.timeIntervalSince(last.at) <= joining) {
                    runs[runs.count - 1].append(here)
                } else {
                    runs.append([here])
                    bridge(fell ? .drop : .gap, before, here)
                }
                areas[areas.count - 1].append(here)
            } else {
                let start = p.windowStart ?? p.at
                if let last {
                    finish(last, before: start)
                    if let end = last.windowEnd { skip(from: end, to: start) }
                }
                runs.append([here])
                areas.append([here])
                if start < p.at {
                    let zero = sample(p, used: 0, at: start)
                    bridge(.rise, zero, here)
                    areas[areas.count - 1].insert(zero, at: 0)
                }
            }
            last = p
        }
        if let last, let until, until > last.at {
            finish(last, before: until)
            if let end = last.windowEnd { skip(from: end, to: until) }
        }
        return (runs, bridges, areas)
    }

    /// The readings on either side of a moment nobody measured.
    func bridge(at date: Date) -> Bridge? {
        bridges.first { $0.from.at <= date && date <= $0.to.at }
    }

    /// Preserve run endpoints and real peaks, including a short burst followed by a correction.
    private static func thin(_ run: [Sample], interval: TimeInterval) -> [Sample] {
        guard run.count > 2 else { return run }
        var indices = IndexSet([0, run.count - 1])
        var cursor = 0
        while cursor < run.count {
            let bucket = floor(run[cursor].at.timeIntervalSince1970 / interval)
            var low = cursor, high = cursor
            repeat {
                if run[cursor].value < run[low].value { low = cursor }
                if run[cursor].value >= run[high].value { high = cursor }
                cursor += 1
            } while cursor < run.count && floor(run[cursor].at.timeIntervalSince1970 / interval) == bucket
            indices.insert(low)
            indices.insert(high)
        }
        return indices.map { run[$0] }
    }

    func dropped(near date: Date) -> Bool {
        drops.contains { abs($0.timeIntervalSince(date)) <= resolution / 2 }
    }

    func reset(near date: Date) -> Date? {
        resets.first { abs($0.timeIntervalSince(date)) <= resolution / 2 }
    }

    /// Step over actual observations and the first empty slot of each gap. Navigation
    /// takes the same path in a long outage as it does across a few missing readings.
    var stops: [Date] {
        var times = [Date]()
        for run in observations {
            if let prior = times.last, let first = run.first, slot(first.at) - slot(prior) > 1 {
                times.append(Date(timeIntervalSince1970: (slot(prior) + 1) * resolution))
            }
            times.append(contentsOf: run.map(\.at))
        }
        return times
    }

    static func contiguous(_ a: UsagePoint, _ b: UsagePoint, _ resolution: TimeInterval) -> Bool {
        guard resolution > 0, a.at < b.at, TrendSeries.samePeriod(a, b), !a.stale, !b.stale else { return false }
        // A partial last bucket can be much closer to its neighbour than a complete one.
        let left = floor(a.at.timeIntervalSince1970 / resolution)
        let right = floor(b.at.timeIntervalSince1970 / resolution)
        return right - left <= 1
    }

    private func slot(_ date: Date) -> Double {
        floor(date.timeIntervalSince1970 / resolution)
    }

    func reading(at date: Date) -> Sample? {
        // Bin edges matter for irregular providers. A reading at 05:55 is not evidence
        // for an empty 06:00–12:00 interval, even when the cursor is only minutes away.
        let target = slot(date)
        var closest: Sample?
        var distance = inspectionRadius
        for run in observations {
            guard let first = run.first, let last = run.last,
                  target >= slot(first.at), target <= slot(last.at) else { continue }
            var lower = 0, upper = run.count
            while lower < upper {
                let mid = (lower + upper) / 2
                if run[mid].at < date { lower = mid + 1 } else { upper = mid }
            }
            for index in [lower - 1, lower] where run.indices.contains(index) {
                let dt = abs(run[index].at.timeIntervalSince(date))
                if dt <= distance { distance = dt; closest = run[index] }
            }
        }
        return closest
    }

    /// Keep run endpoints. Remove small bends that otherwise form a sawtooth
    /// at low zoom. Raw observations are retained for the cursor and all calculations.
    static func simplify(_ pts: [CGPoint], tolerance: CGFloat = 0.68) -> [CGPoint] {
        guard pts.count > 2 else { return pts }
        var keep = IndexSet([0, pts.count - 1])
        var stack = [(0, pts.count - 1)]
        while let (a, b) = stack.popLast() {
            let p = pts[a], q = pts[b]
            let dx = q.x - p.x, dy = q.y - p.y
            var worst = tolerance * max(hypot(dx,dy), 0.001)
            var pivot: Int?
            for i in (a + 1)..<b {
                let d = abs((pts[i].x - p.x) * dy - (pts[i].y - p.y) * dx)
                if d > worst { worst = d; pivot = i }
            }
            if let i = pivot {
                keep.insert(i)
                if i > a + 1 { stack.append((a,i)) }
                if b > i + 1 { stack.append((i,b)) }
            }
        }
        return keep.map { pts[$0] }
    }

    /// Hermite tangents are zero at extrema. The harmonic mean on each side keeps
    /// both control points inside the range of their segment, including plateaus.
    static func controls(_ points: [CGPoint], at i: Int) -> (CGPoint, CGPoint) {
        func slope(_ j: Int) -> CGFloat {
            let a = points[j], b = points[j+1]
            return (b.y - a.y) / max(b.x - a.x, 0.00001)
        }
        func tangent(_ j: Int) -> CGFloat {
            if j == 0 { return slope(0) }
            if j == points.count - 1 { return slope(j - 1) }
            let a = slope(j-1), b = slope(j)
            return a * b > 0 ? 2 * a * b / (a + b) : 0
        }
        let a = points[i], b = points[i+1], third = (b.x - a.x) / 3
        return (CGPoint(x: a.x + third, y: a.y + third * tangent(i)),
                CGPoint(x: b.x - third, y: b.y - third * tangent(i + 1)))
    }

    static func curve(_ points: [CGPoint], tolerance: CGFloat = 0.68) -> Path {
        let reduced = simplify(points, tolerance: tolerance)
        var path = Path()
        guard let first = reduced.first else { return path }
        path.move(to: first)
        for i in reduced.indices.dropLast() {
            let (c1,c2) = controls(reduced, at: i)
            path.addCurve(to: reduced[i+1], control1: c1, control2: c2)
        }
        return path
    }

    /// Round dots about two and a half widths apart. Shorter bridges keep at least one dot between their ends.
    static func dots(_ width: CGFloat) -> StrokeStyle {
        StrokeStyle(lineWidth: max(1.5, width * 0.86), lineCap: .round, dash: [0.01, max(4.5, width * 2.5)])
    }

    func draw(in ctx: inout GraphicsContext, color: Color, width: CGFloat, area: Double, baseline: CGFloat,
              x: (Date) -> CGFloat, y: (Double) -> CGFloat) {
        func point(_ s: Sample) -> CGPoint { CGPoint(x: x(s.at), y: y(s.value)) }
        if area > 0 {
            var fills = Path()
            for outline in areas where outline.count > 1 {
                let reduced = Self.simplify(outline.map(point), tolerance: 1)
                fills.move(to: CGPoint(x: reduced[0].x, y: baseline))
                for p in reduced { fills.addLine(to: p) }
                fills.addLine(to: CGPoint(x: reduced[reduced.count - 1].x, y: baseline))
                fills.closeSubpath()
            }
            let tint = Gradient(colors: [color.opacity(area), color.opacity(area * 0.05)])
            ctx.fill(fills, with: .linearGradient(tint, startPoint: .zero, endPoint: .init(x: 0, y: max(1, baseline))))
        }
        // Each bridge is its own stroke, so the dots start at its first reading rather than mid-pattern.
        for bridge in bridges {
            var path = Path()
            path.move(to: point(bridge.from))
            path.addLine(to: point(bridge.to))
            let strength = switch bridge.kind {
            case .unknown: 0.28
            case .tail, .rise: 0.55
            case .gap, .drop: 0.72
            }
            ctx.stroke(path, with: .color(color.opacity(strength)), style: Self.dots(width))
        }
        // Stroke a whole path in one pass. Separate caps on every tiny step look like beads.
        var strokes = Path()
        for run in runs {
            let points = run.map(point)
            guard let first = points.first else { continue }
            if points.count == 1 {
                // A lone reading gets a short mark, never a made-up slope to its neighbours.
                strokes.move(to: CGPoint(x: first.x - 0.6, y: first.y))
                strokes.addLine(to: CGPoint(x: first.x + 0.6, y: first.y))
                continue
            }
            // Whole-percent providers quantize the signal. Suppress at most one tick of that staircase.
            let tolerance = exact ? 0.3 : max(0.75, min(2.5, abs(y(0.0101) - y(0))))
            strokes.addPath(Self.curve(points, tolerance: tolerance))
        }
        ctx.stroke(strokes, with: .color(color), style: .init(lineWidth: width, lineCap: .round, lineJoin: .round))
    }
}
