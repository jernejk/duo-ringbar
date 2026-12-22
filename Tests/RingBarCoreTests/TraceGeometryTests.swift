import Foundation
import Testing
import SwiftUI
import RingBarCore
@testable import RingBarDashboard

struct TraceGeometryTests {
    @Test func dashboardAndMenuMotionRespectTheSelectedPolicy() {
        var settings = CelebrationSettings()
        #expect(settings.reducesMotion(system: true))
        #expect(!settings.reducesMotion(system: false))
        settings.reduceMotion = "ignore"
        #expect(!settings.reducesMotion(system: true))
        settings.reduceMotion = "always"
        #expect(settings.reducesMotion(system: false))
    }

    private let base = Date(timeIntervalSince1970: 1_728_000_000)

    func point(_ i: Int, _ value: Double, reset: Double = 604800, stale: Bool = false) -> UsagePoint {
        .init(subscriptionID: "example", at: base.addingTimeInterval(Double(i) * 300), used: value,
              windowStart: base.addingTimeInterval(reset - 604800), windowEnd: base.addingTimeInterval(reset),
              stale: stale, backfilled: false)
    }

    @Test func splitAtMissingSlotsStaleReadingsAndResets() {
        let points = [point(0,0.2), point(1,0.3), point(2,0.3,stale: true), point(3,0.5),
                      point(5,0.6), point(6,0.1,reset: 606600)]
        let trace = TraceGeometry(points, pace: false, resolution: 300)
        #expect(trace.runs.map(\.count) == [2,1,1,1])
        #expect(trace.resets.count == 2)
        #expect(trace.reading(at: points[2].at) == nil)
        #expect(trace.reading(at: base.addingTimeInterval(1200)) == nil)
        #expect(trace.reading(at: points[5].at)?.value == 0.1)
    }

    @Test func sparseRangeKeepsActualFreshTimestampsAndDropsEmptyBins() {
        let trace = TraceGeometry([point(2,0.1),point(8,0.5),point(9,0.5,stale: true),
                                   point(75,0.9,stale: true),point(150,0.9)], pace: false, resolution: 900, span: 30 * 86400)
        #expect(trace.resolution == 900)
        #expect(trace.runs.count == 3)
        #expect(trace.runs[1] == [.init(at: point(8,0.5).at, value: 0.5)])
        #expect(trace.reading(at: point(75,0.5).at) == nil)
        let short = TraceGeometry.interval(span: 30 * 86400, resolution: 300, window: 18000)
        #expect(short <= 900)
    }

    @Test func aLongRangeNeverJoinsAcrossAStaleBoundaryWithinOneDisplayBin() {
        let points = (0...65).map { point($0, Double($0) / 100, stale: $0 == 11) }
        let trace = TraceGeometry(points, pace: false, resolution: 300, span: 30 * 86400)
        #expect(trace.runs.count == 2)
        #expect(trace.runs.first?.last?.at == points[10].at)
        #expect(trace.runs.last?.first?.at == points[12].at)
        #expect(trace.stops.contains(points[11].at))
        #expect(trace.reading(at: points[11].at) == nil)
        #expect(trace.reading(at: points[43].at)?.value == 0.43)
        #expect(trace.reset(near: points[0].at) == base)
    }

    @Test func summaryUsesLastFreshPerWindowAndKeepsEmptyBinsEmpty() {
        let points = [point(0,0.1),point(1,0.5),point(2,0.5,stale: true),point(4,0.1,reset: 606000),
                      point(20,0.3,reset: 606000)]
        let trace = TraceGeometry(points, pace: false, resolution: 300, summary: 1800)
        #expect(trace.runs[0].map(\.at) == [points[0].at, points[1].at])
        #expect(trace.runs.count == 3 && trace.resets.count == 2)
        #expect(trace.reading(at: point(12,0).at) == nil)
    }

    @Test func readingsAndTrendsUseOnlyTheSelectedResolutionAndShareGapBoundaries() {
        let points = (0...144).map { point($0, Double($0) / 200, stale: $0 == 40) }
        let raw = TraceGeometry(points, pace: true, resolution: 300)
        #expect(raw.runs.map(\.count) == [40, 104])
        #expect(raw.runs == raw.observations)
        let overview = TraceGeometry(points, pace: true, resolution: 300, summary: 21600)
        #expect(overview.runs.map { $0.map(\.at) } == [[points[0].at, points[39].at],
                                                       [points[41].at, points[71].at, points[143].at, points[144].at]])
        #expect(overview.reading(at: points[40].at) == nil)
        #expect(overview.stops.contains(points[40].at))
        let missing = points.filter { $0.at < points[1].at || $0.at >= points[101].at }
        let gap = TraceGeometry(missing, pace: false, resolution: 300, summary: 21600)
        #expect(gap.runs.count == 2)
        #expect(gap.reading(at: points[72].at) == nil)
    }

    @Test func emptyTrendIntervalsRemainInspectableEvenWhenReadingsHugTheirEdges() {
        let before = point(71, 0.1), after = point(144, 0.4)
        let trace = TraceGeometry([before, after], pace: false, resolution: 21600)
        let empty = base.addingTimeInterval(21600)
        #expect(trace.stops == [before.at, empty, after.at])
        #expect(trace.reading(at: empty) == nil)
        #expect(trace.reading(at: after.at.addingTimeInterval(-1)) == nil)
        #expect(trace.reading(at: before.at)?.value == 0.1)
        #expect(trace.reading(at: after.at)?.value == 0.4)
    }

    @Test @MainActor func changingRangeHidesOldValuesBeforeTheNextQueryStarts() async {
        let fixture = FixtureHistory()
        let model = DashboardModel(history: fixture, states: fixture.states, config: FixtureHistory.config,
                                   now: fixture.end, price: FixtureHistory.price)
        await model.load()
        #expect(model.ready)
        model.range = .day
        #expect(!model.ready)
        await model.load()
        #expect(model.ready && model.days == 1)
    }

    @Test func ringRefillsFinishOnTheExactModelAndNeverBlendUnknownData() throws {
        func model(_ remaining: Double?) -> RingRenderModel {
            let s = SegmentModel(color: RGBA(0.1,0.3,0.8), remaining: remaining, shadePosition: 0, style: .known)
            return RingRenderModel(rings: [[s]], appearance: .dark, monochrome: false, icon: .init())
        }
        let full = model(1), empty = model(0)
        let frames = full.sweep(from: empty)
        #expect(frames.count == 16 && frames.last == full)
        let values = frames.map { $0.rings[0][0].remaining }
        #expect(values.sorted() == values)
        #expect(empty.sweep(from: full).last == empty)
        #expect(full.sweep(from: model(nil)).isEmpty)
        #expect(full.sweep(from: model(0.99)).isEmpty)
        #expect(model(nil).sweep(from: full).isEmpty)
    }

    @Test func largeCorrectionsDoNotDrawFalseResetCliffs() {
        let points = [point(0,0.8), point(1,0.9), point(2,0.02), point(3,0.04)]
        for summary: TimeInterval? in [nil, 21600] {
            let trace = TraceGeometry(points, pace: false, resolution: 300, summary: summary)
            #expect(trace.runs.map(\.count) == [2,2])
            #expect(trace.resets == [base])
            #expect(trace.dropped(near: points[2].at))
        }
    }

    @Test func dotsBridgeEveryStretchWithoutReadings() {
        // A window read twice with a break between, then a second window first read an hour in.
        let hour = 12
        let points = [point(hour, 0.1), point(hour + 1, 0.1), point(60 * hour, 0.4),
                      point(2016 + hour, 0.05, reset: 2 * 604800)]
        let end = point(2016 + 24 * hour, 0).at
        let trace = TraceGeometry(points, pace: false, resolution: 300, until: end)
        #expect(trace.bridges.map(\.kind) == [.rise, .gap, .tail, .rise, .tail])
        #expect(trace.bridges[0].from == .init(at: base, value: 0) && trace.bridges[0].to.value == 0.1)
        #expect(trace.bridges[1].from.value == 0.1 && trace.bridges[1].to.value == 0.4)
        // Usage can't fall inside a window, so it stays level until the reset and restarts at zero.
        #expect(trace.bridges[2].from.value == 0.4 && trace.bridges[2].to == .init(at: base.addingTimeInterval(604800), value: 0.4))
        #expect(trace.bridges[3].from == .init(at: base.addingTimeInterval(604800), value: 0))
        #expect(trace.bridges[4].to == .init(at: end, value: 0.05))
        #expect(trace.runs.map(\.count) == [2, 1, 1])
        #expect(trace.areas.count == 2)
    }

    @Test func dotsNeverPassForReadings() {
        let points = [point(0, 0.1), point(100, 0.4)]
        let trace = TraceGeometry(points, pace: false, resolution: 300, joining: 7200, until: point(150, 0).at)
        let middle = point(50, 0).at
        #expect(trace.reading(at: middle) == nil)
        #expect(trace.bridge(at: middle)?.kind == .gap)
        #expect(trace.bridge(at: point(140, 0).at)?.kind == .tail)
        #expect(trace.observations.map(\.count) == [1, 1])
    }

    @Test func breaksTooShortToSeeAreJoinedOnlyInTheDrawing() {
        let points = [point(0, 0.1), point(1, 0.1), point(4, 0.12), point(5, 0.12)]
        let trace = TraceGeometry(points, pace: false, resolution: 300, joining: TraceGeometry.joining(span: 30 * 86400))
        #expect(trace.runs.map(\.count) == [4] && trace.bridges.isEmpty)
        #expect(trace.observations.map(\.count) == [2, 2])
        #expect(trace.reading(at: point(3, 0).at) == nil)
        #expect(TraceGeometry.joining(span: 86400) == 600)
    }

    @Test func aSlotThatAPollSteppedOverIsNoBreak() {
        let joining = TraceGeometry.joining(span: 86400)
        let trace = TraceGeometry([point(0, 0.1), point(1, 0.1), point(3, 0.12), point(4, 0.12)], pace: false,
                                  resolution: 300, joining: joining)
        #expect(trace.runs.map(\.count) == [4] && trace.bridges.isEmpty)
        // The cursor finds the nearest reading anywhere in the empty slot, and the arrow keys don't stop there.
        #expect(trace.reading(at: point(2, 0).at) != nil)
        #expect(trace.reading(at: point(2, 0).at.addingTimeInterval(60))?.at == point(3, 0).at)
        #expect(trace.reading(at: point(3, 0).at.addingTimeInterval(-1))?.at == point(3, 0).at)
        #expect(trace.stops == [0, 1, 3, 4].map { point($0, 0).at })

        // A poll without a fresh reading, a new window and a second empty slot still count.
        let stale = TraceGeometry([point(1, 0.1), point(2, 0.1, stale: true), point(3, 0.12)], pace: false,
                                  resolution: 300, joining: joining)
        #expect(stale.reading(at: point(2, 0).at) == nil && stale.stops.contains(point(2, 0).at))
        let renewed = TraceGeometry([point(1, 0.1), point(3, 0.12, reset: 2 * 604800)], pace: false, resolution: 300, joining: joining)
        #expect(renewed.reading(at: point(2, 0).at) == nil)
        let two = TraceGeometry([point(1, 0.1), point(4, 0.12)], pace: false, resolution: 300, joining: joining)
        #expect(two.reading(at: point(2, 0).at) == nil && two.bridges.map(\.kind).contains(.gap))
    }

    @Test func aResetWithoutANewDateIsBridgedAsADropNotAClimb() {
        let trace = TraceGeometry([point(0, 0.8), point(1, 0.9), point(2, 0.02), point(3, 0.04)], pace: false,
                                  resolution: 300, joining: 7200)
        #expect(trace.runs.map(\.count) == [2, 2])
        #expect(trace.bridges.map(\.kind) == [.drop])
    }

    @Test func wholeWindowsWithoutReadingsLeaveATrailAlongTheAxis() {
        let week = 2016
        let points = [point(week - 1, 0.5), point(3 * week, 0.1, reset: 4 * 604800)]
        let burn = TraceGeometry(points, pace: false, resolution: 300)
        #expect(burn.bridges.contains { $0.kind == .unknown && $0.from.value == 0 && $0.to.value == 0 })
        let pace = TraceGeometry(points, pace: true, resolution: 300)
        #expect(!pace.bridges.contains { $0.kind == .unknown })
        // On a pace plot the same level usage falls behind as time passes.
        let tail = TraceGeometry([point(0, 0.2)], pace: true, resolution: 300, until: point(1008, 0).at).bridges.last
        #expect(tail?.kind == .tail && abs((tail?.to.value ?? 0) + 0.3) < 0.000001)
    }

    @Test @MainActor func nearEvenPaceDoesNotDisplayNegativeZero() {
        #expect(TrendPlot.percentagePoints(-0.0004) == "0.0 pp")
        #expect(TrendPlot.percentagePoints(0.15) == "+15.0 pp")
    }

    @Test func instrumentShowsPointsRelativeToEvenPace() {
        let p = point(1008, 0.6)
        let trace = TraceGeometry([p], pace: true, resolution: 300)
        #expect(abs((trace.reading(at: p.at)?.value ?? 0) - 0.1) < 0.000001)
    }

    @Test func controlPointsCannotCreateSpikesOrReverseTime() {
        let values = [0.1, 0.9, 0.9, 0.2, 0.3, 0.35, 0.35, 0.7, 0.05, 1.0]
        let pts = values.enumerated().map { CGPoint(x: Double($0.offset * $0.offset), y: $0.element) }
        for i in pts.indices.dropLast() {
            let (a,b) = TraceGeometry.controls(pts, at: i)
            let range = min(pts[i].y, pts[i+1].y)...max(pts[i].y, pts[i+1].y)
            #expect(range.contains(a.y) && range.contains(b.y))
            #expect(pts[i].x < a.x && a.x < b.x && b.x < pts[i+1].x)
        }
    }

    @Test func simplificationRemovesQuantizationButPreservesThePeak() {
        var pts = (0..<1000).map { CGPoint(x: Double($0), y: Double($0 % 2) * 0.2) }
        pts[498].y = 50
        let simple = TraceGeometry.simplify(pts)
        #expect(simple.count < 10)
        #expect(simple.first == pts.first && simple.last == pts.last)
        #expect(simple.contains(pts[498]))
    }

    @Test @MainActor func dailyColumnsKeepMissingDaysAndCrossDaylightSaving() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 7)))
        let third = try #require(calendar.date(byAdding: .day, value: 2, to: start))
        let end = third.addingTimeInterval(120)
        let bars = [DashboardView.Bar(at: start, group: "a", amount: 4),
                    .init(at: third, group: "b", amount: 0.2), .init(at: third, group: "b", amount: 0.5)]
        let cols = VolumePlot.series(bars, from: start, to: end, hourly: false, groups: ["a","b"], calendar: calendar)
        #expect(cols.count == 3)
        #expect(cols[0].amounts == [4,0] && cols[1].total == 0 && cols[2].amounts == [0,0.7])
        #expect(cols.map(\.hasData) == [true, false, true])
        #expect(cols[2].id.timeIntervalSince(cols[1].id) == 23 * 3600)
    }

    @Test @MainActor func chartCeilingIncludesTheLargestColumn() {
        for amount in [0.00015, 0, 0.35, 999, 3141.59, 34_002_933_000] {
            #expect(VolumePlot.ceiling(amount) >= amount)
        }
    }

    @Test func semanticTonesMeetTextContrast() {
        for dark in [false,true] {
            let p = Palette(dark: dark)
            func rgba(_ color: Color) -> RGBA {
                let c = color.resolve(in: EnvironmentValues())
                return RGBA(Double(c.red), Double(c.green), Double(c.blue))
            }
            for fg in [p.text, p.muted, p.positive, p.alert, p.amber, p.accent(nil), p.accent(.ocean), p.accent(.ember)] {
                #expect(RGBA.contrast(rgba(fg), rgba(p.paper)) >= 4.5)
                #expect(RGBA.contrast(rgba(fg), rgba(p.canvas)) >= 4.5)
            }
        }
    }
}
