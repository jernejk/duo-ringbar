import Foundation
import Testing
@testable import RingBarCore
@testable import RingBarDashboard

struct QuotaInsightTests {
    let now = HistoryFixture.time
    let sub = T.sub("one", provider: .codex)
    func quota(used: Double = 0.8, elapsed: Double = 0.5, age: Double = 0, hold: String? = nil, error: String? = nil,
               duration: Double = T.week) -> QuotaInsight {
        let config = T.config([sub])
        let snapshot = T.snapshot(used: used, elapsed: elapsed, at: now.addingTimeInterval(-age), length: duration)
        let state = StateBuilder.build(sub, snapshot: snapshot, hold: hold, lastError: error, config: config, now: now)
        return QuotaInsight(state, config: config, now: now)
    }

    @Test func budgetsAndRunoutsUseRemainingTimeIncludingShortPeriods() throws {
        let daily = quota()
        #expect(abs(try #require(daily.budget) - 0.2 / 3.5) < 0.00001)
        #expect(abs(try #require(daily.reduction) - 0.75) < 0.00001)
        let short = quota(used: 0.51, duration: 18000)
        #expect(!short.risk && short.short)
        #expect(quota(used: 0.6, duration: 18000).risk)
        #expect(abs(try #require(short.budget) - 0.196) < 0.00001)
        #expect(!quota(used: 0.1).risk)
        #expect(quota(used: 1.0).exhausted)
        #expect(quota(used: 1.0).budget == 0)
    }

    @Test func forecastRespectsGraceAndTheTimeOfTheReading() throws {
        let justReset = quota(used: 0.07, elapsed: 0.01)
        #expect(justReset.confirmed && !justReset.forecastReady && !justReset.risk)
        #expect(justReset.status.contains("too early"))
        let withinGrace = quota(used: 0.90, elapsed: 0.89)
        #expect(!withinGrace.risk && withinGrace.status == "On pace")
        let aging = quota(used: 0.75, elapsed: 0.4, age: 500)
        guard case .runsOut(let date, _) = aging.state.pace?.projection else {
            Issue.record("Expected an over-pace projection")
            return
        }
        #expect(aging.runout == date)
        let sustainable = 0.25 / (0.6 * T.week - 500)
        let actual = 0.75 / (0.4 * T.week)
        #expect(abs(try #require(aging.reduction) - (1 - sustainable / actual)) < 0.00001)
        let passed = quota(used: 0.99, elapsed: 0.5, age: 300, duration: 18000)
        #expect(!passed.forecastReady && !passed.risk)
    }

    @Test func unconfirmedReadingsNeverAdvise() {
        for q in [quota(age: 1801), quota(error: "offline"), quota(hold: "checking"), quota(elapsed: 1), quota(age: -121)] {
            #expect(!q.confirmed)
            #expect(q.budget == nil)
            #expect(q.runout == nil)
            #expect(q.reduction == nil)
        }
    }

    @Test func warningsAndCriticalDoNotRepeatWithJitterOrAfterRestart() {
        var settings = InsightsSettings()
        settings.warning = 75
        settings.critical = 90
        var marks: [String: Double] = [:]
        #expect(QuotaAlerts.evaluate([quota(age: 1801)], settings: settings, marks: &marks).isEmpty)
        #expect(QuotaAlerts.evaluate([quota()], settings: settings, marks: &marks).count == 1)
        #expect(QuotaAlerts.evaluate([quota(age: 5)], settings: settings, marks: &marks).isEmpty)
        #expect(QuotaAlerts.evaluate([quota(used: 0.91)], settings: settings, marks: &marks).count == 1)
        var restored = marks
        #expect(QuotaAlerts.evaluate([quota(used: 0.95)], settings: settings, marks: &restored).isEmpty)
        #expect(QuotaAlerts.evaluate([quota(used: 0.92, elapsed: 0.2)], settings: settings, marks: &restored).count == 1)
        #expect(QuotaAlerts.evaluate([quota(used: 0.80, elapsed: 0.2)], settings: settings, marks: &restored).isEmpty)
    }

    @Test func codexShortWindowSurvivesTransportAndRecording() async throws {
        let reset = now.addingTimeInterval(3600).timeIntervalSince1970
        let response = #"{"rateLimits":{"primary":{"usedPercent":99,"resetsAt":\#(reset),"windowDurationMins":300},"secondary":{"usedPercent":11,"resetsAt":\#(reset),"windowDurationMins":10080}}}"#
        let result = try AppServerWire.snapshot(from: Data(response.utf8), observedAt: now)
        let r = try #require(result.weekly)
        let f = try HistoryFixture()
        let c = f.config
        let snapshot = UsageSnapshot(reading: r, fetchedAt: now)
        let state = StateBuilder.build(c.rings[0].subscriptions[0], snapshot: snapshot, config: c, now: now)
        let qs = QuotaInsight.expand([state], config: c, now: now)
        #expect(qs.map(\.id) == ["codex-one", "codex-one:5h"])
        #expect(qs.last?.used == 0.99)
        let recorder = HistoryRecorder(home: f.home)
        await recorder.record(states: [state], config: c, now: now)
        await recorder.cancel()
        let db = try f.store(readOnly: true)
        let rows = try await db.usage(.work, from: now, to: now.addingTimeInterval(1), resolution: nil)
        #expect(rows.map(\.subscriptionID) == qs.map(\.id))
        #expect(try await db.usage(.personal, from: now, to: now.addingTimeInterval(1), resolution: nil).isEmpty)
    }

    @Test func unusedAntigravityGroupCanOmitReset() throws {
        let reply = #"{"status":"SUCCESS","num_turns":0,"usage":{"total_tokens":0},"command":{"name":"usage","data":{"groups":[{"name":"Gemini","buckets":[{"window":"weekly","remaining_fraction":1},{"window":"5h","remaining_fraction":1}]}]}}}"#
        let r = try AgyUsage.reading(from: Data(reply.utf8), now: now, label: "agy")
        #expect(r.windowPending)
        #expect(r.quotas.count == 2 && r.quotas.allSatisfy { $0.window == nil })
        #expect(throws: AgyUsage.Failure.invalidReset) {
            try AgyUsage.reading(from: Data(reply.replacingOccurrences(of: "fraction\":1", with: "fraction\":0.8").utf8),
                                 now: now, label: "agy")
        }
    }

    @Test func grokCacheRetainsTimeAndRefusesUnrelatedKeys() throws {
        let cache = #"{"value":{"kind":"present","reading":{"readAtMs":1780000000000,"usage":{"percentUsed":23,"nextResetMs":1780001000000}}}}"#
        let r = try #require(GrokCache.parse(Data(cache.utf8)))
        #expect(r.observedAt.timeIntervalSince1970 == 1780000000)
        #expect(r.window?.end.timeIntervalSince1970 == 1780001000)
        #expect(r.usedFraction == 0.23)
        #expect(!GrokCache.usageFile("not-a-cache"))
        #expect(GrokCache.usageFile("MV4GC3LQNRSS453FMVVWY6JNOVZWCZ3FFZRWCY3IMU".lowercased()))
    }

    @Test func burnNeverSubtractsAWholeReset() {
        func point(_ t: Double, _ u: Double, end: Double) -> UsagePoint {
            .init(subscriptionID: "t", at: now.addingTimeInterval(t), used: u,
                  windowStart: now.addingTimeInterval(end-18000), windowEnd: now.addingTimeInterval(end))
        }
        let series = TrendSeries(quota: quota(), points: [point(0,0.8,end: 900),point(300,0.94,end: 905),
                                                          point(1200,0.05,end: 18900),point(1500,0.06,end: 18900)])
        #expect(abs(series.increments(hourly: false).values.reduce(0,+) - 0.20) < 0.0001)
        #expect(abs((series.totalIncrease ?? 0) - 0.20) < 0.0001)
    }
}

struct RingSettingsTests {
    @Test func savePreservesFieldsAndRejectsConcurrentEdits() throws {
        let home = try TempHome()
        let url = try home.write("config.json", RingBarConfig.defaultJSON.replacingOccurrences(of: "\"version\":", with: "\"_keep\":42, \"version\":"))
        let store = ConfigStore(url: url, home: home.url)
        let current = store.load(createIfMissing: false, lastGood: nil)
        var c = current.config
        c.insights.tray = .work
        c.insights.scopes = ["codex-personal": .work]
        c.icon.style = .nested
        c.celebrations.reduceMotion = "always"
        c.celebrations.weeklyReset = "confetti"
        c.rings[0].subscriptions[0].monthlyPrice = 100
        try store.saveSettings(c, expected: current.stamp).get()
        #expect(store.load(createIfMissing: false, lastGood: nil).config == c)
        #expect((try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])?["_keep"] as? Int == 42)
        #expect(throws: ConfigWriteError.changedOnDisk) { try store.saveSettings(c, expected: current.stamp).get() }
        #expect(c.trayRings.flatMap(\.subscriptions).map(\.id) == ["codex-personal"])
        #expect(c.visibleRings(.personal).flatMap(\.subscriptions).map(\.id) == ["claude-personal"])
    }

    @Test func profileAndStylesChooseAcrossConfigRings() throws {
        var c = FixtureHistory.config
        let fixture = FixtureHistory()
        c.insights.scopes = ["codex": .work]
        c.insights.focus = ["unified":"grok"]
        c.rings.append(RingConfig(id: "extra", subscriptions: [T.sub("c")]))
        func chosen() -> [SubscriptionState] {
            Attention.iconSelection(for: c.trayRings[0], states: fixture.states, config: c, now: fixture.end)
        }
        c.icon.style = .highestPrice
        #expect(chosen().map(\.id) == ["claude"])
        c.icon.style = .focus
        #expect(chosen().map(\.id) == ["grok"])
        c.icon.style = .mostUsed
        #expect(chosen().map(\.id) == ["copilot"])
        c.insights.tray = .work
        #expect(chosen().map(\.id) == ["codex"])
        c.insights.tray = .unified
        for style in [RingStyle.individual, .nested] {
            c.icon.style = style
            for limit in 1...4 {
                c.icon.maxSegments = limit
                let model = RingRenderModel(states: [chosen()], appearance: .dark, monochrome: false, icon: c.icon)
                #expect(model.rings.count == (style == .individual ? limit : 1))
                for scale in [1,2,3] {
                    let image = try #require(RingRenderer.render(model, scale: CGFloat(scale)))
                    #expect(image.width == Int(model.pointSize.width) * scale && image.height == 18 * scale)
                }
            }
        }
    }
}

struct InsightsIntegrationTests {
    @Test func reportEditsPersistWithoutStoringAdminCredentials() throws {
        let temp = try TempHome()
        let url = try temp.write("config.json", RingBarConfig.defaultJSON)
        let store = ConfigStore(url: url, home: temp.url)
        let first = store.load(createIfMissing: false, lastGood: nil)
        var edited = first.config
        edited.reports.append(.init(id: "oa", label: "Team", provider: .openai, scope: .work, keyID: "key_public"))
        try store.saveSettings(edited, expected: first.stamp).get()
        let second = store.load(createIfMissing: false, lastGood: nil)
        #expect(second.config == edited)
        edited.reports[0].enabled = false
        edited.reports[0].scope = .personal
        try store.saveSettings(edited, expected: second.stamp).get()
        #expect(store.load(createIfMissing: false, lastGood: nil).config == edited)
        #expect(!String(decoding: try Data(contentsOf: url), as: UTF8.self).contains("ADMIN_KEY"))
    }

    @Test func wakeRecomputesExpiredLimitsBeforeWaitingForSources() async throws {
        let instant = HistoryFixture.time
        let box = CoordinatorTests.Box()
        let home = try TempHome()
        let coordinator = RefreshCoordinator(config: T.config([T.sub()]), env: RingBarEnvironment(home: home.url, clock: { instant })) { box.add($0) }
        await coordinator.accept(T.snapshot(used: 0.6, elapsed: 1, at: instant.addingTimeInterval(-60)), for: "s")
        await coordinator.systemDidWake()
        let latest = try #require(box.lock.withLock { box.outputs.last?.states.first })
        #expect(latest.freshness == .unknown && latest.used == nil)
        await coordinator.stop()
    }

    @Test func configuredResetCannotBecomeAConfirmedForecast() async throws {
        struct NoReset: UsageSource {
            let id = "test", label = "test"
            func read(now: Date) async -> SourceOutcome {
                .reading(SourceReading(usedFraction: 0.89, window: nil, observedAt: now, source: label))
            }
        }
        let now = HistoryFixture.time
        let provider = SourcedProvider(subscriptionID: "s", sources: [NoReset()], resetFallback: RecurringReset.parse("SUN 10:00 Australia/Brisbane"), clock: { now })
        let snap = await provider.fetch()
        #expect(snap.window != nil && snap.inferredReset)
        let config = T.config([T.sub()])
        let state = StateBuilder.build(T.sub(), snapshot: snap, config: config, now: now)
        #expect(!QuotaInsight(state, config: config, now: now).confirmed)
    }

    @Test func pricingMatchesTheLongestModelFamilyAndModelVersions() {
        let pricing = Pricing(overrides: ["model": .init(input: 1, output: 1), "model-v2.2": .init(input: 2, output: 3)])
        let bucket = TokenBucket(start: HistoryFixture.time, provider: "copilot", account: "demo", scope: .personal,
                                 model: "model-v2-2-latest", input: 1_000_000)
        #expect(pricing.cost(of: bucket) == 2)
    }

    @Test @MainActor func selectingAProfileClearsDetailAndUnsupportedCoverage() async throws {
        let fixture = FixtureHistory()
        var config = FixtureHistory.config
        config.insights.scopes = ["codex":.work]
        let model = DashboardModel(history: fixture, states: fixture.states, config: config, now: fixture.end, price: FixtureHistory.price)
        await model.load()
        let first = try #require(model.quotas.first)
        model.inspect(first)
        #expect(model.selected != nil && model.page == .burn)
        model.scope = .work
        #expect(!model.ready && model.selected == nil)
        await model.load()
        #expect(model.quotas.map(\.id) == ["codex"])
        #expect(model.buckets.isEmpty && model.outcomes.isEmpty)
        model.advance(to: fixture.end.addingTimeInterval(45 * 60))
        #expect(model.resets.isEmpty)
    }
}
