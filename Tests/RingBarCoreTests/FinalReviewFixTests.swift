import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import RingBarCore

/// Fixes for Astra 6.2's final review (review A) that the lead made at the app and source level.
struct FinalReviewFixTests {
    let now = T.date(2026, 11, 24, 3)

    // A1 (critical): only the production bundle may construct banked-reset controllers.
    @Test func onlyTheProductionBuildMayUseBankedResets() {
        #expect(BankedResetBuildGate.allowed(bundleIdentifier: "me.jkdev.RingBar"))
        #expect(!BankedResetBuildGate.allowed(bundleIdentifier: "me.jkdev.RingBar.dev"))
        #expect(!BankedResetBuildGate.allowed(bundleIdentifier: nil))
    }

    // A23: a headline-group switch seeds the over-pace latch from the new group, so its existing state isn't a crossing.
    @Test func aSwitchToAGroupAlreadyOverPaceIsNotCelebratedLater() {
        let sub = T.sub("agy")
        let config = T.config([sub])
        func state(used: Double, elapsed: Double, plan: String) -> QuotaInsight {
            let snapshot = T.snapshot(used: used, elapsed: elapsed, at: now, plan: plan)
            return QuotaInsight(StateBuilder.build(sub, snapshot: snapshot, config: config, now: now), config: config, now: now)
        }
        var detector = CelebrationDetector()
        #expect(detector.events(for: [state(used: 0.20, elapsed: 0.40, plan: "Gemini Models")], now: now).isEmpty)
        let switched = state(used: 0.70, elapsed: 0.40, plan: "Claude and GPT models")
        #expect(switched.state.pace?.status == .farOver)
        #expect(detector.events(for: [switched], now: now).isEmpty)
        #expect(detector.events(for: [switched], now: now).isEmpty)  // the next identical reading isn't a crossing either
    }

    // A24: the menu rounds a score's fraction to the nearest tenth, so 0.06 outranks 0.04 within a tier.
    @Test func menuOrderRoundsToTheNearestTenth() {
        let a = Attention.menuKey(StateBuilder.build(T.sub("a"), snapshot: T.snapshot(used: 0.47, elapsed: 0.5, at: now),
                                                     config: T.config([T.sub("a")]), now: now))
        #expect(a.tier == 1)
        func calm(_ id: String, catchUp: Double) -> SubscriptionState {
            // used = 1 − catchUp·(1 − e) at e = 0.5 gives the wanted catchUp while staying calm.
            let used = 1 - catchUp * 0.5
            return StateBuilder.build(T.sub(id), snapshot: T.snapshot(used: used, elapsed: 0.5, at: now),
                                      config: T.config([T.sub(id)]), now: now)
        }
        let low = calm("low", catchUp: exp(0.04 * 3 / 0.999))   // fraction ≈ 0.04
        let high = calm("high", catchUp: exp(0.06 * 3 / 0.999))  // fraction ≈ 0.06
        #expect(Attention.menuOrder([low, high]).map(\.id) == ["high", "low"])
    }

    // A5: a cached T3 binding doesn't outlive ~/.claude being redirected to another account.
    @Test func aRedirectedClaudeRootRevokesTheCachedBinding() async throws {
        let home = try TempHome()
        try home.writeT3Settings("{}")
        let source = T3LogSource(instance: "claudeAgent", home: home.url, maxAge: 720 * 60)
        #expect(await source.bindingProblem() == nil)
        try FileManager.default.removeItem(at: home.path(".claude"))
        try home.symlink(".claude", to: home.path(".claude-client").path)
        #expect(await source.bindingProblem()?.contains("~/.claude") == true)
    }

    // A4: a failed agy run whose output says a model turn ran revokes; an ordinary failure is retried with back-off.
    @Test(arguments: [true, false])
    func aFailedRunThatReportsWorkRevokes(_ reportsWork: Bool) async throws {
        let home = try TempHome()
        try home.write(".gemini/fixture", "")
        let calls = Mutex(0)
        let output = reportsWork ? #"{"status":"ERROR","num_turns":1,"usage":{"total_tokens":512}}"# : "unexpected error"
        let source = AgySource(binary: home.path("agy"), home: home.url) { _, args, _, _, _ in
            if args == ["--version"] { return Data("1.5.15\n".utf8) }
            calls.withLock { $0 += 1 }
            throw CLIRunner.Exit(status: 1, output: Data(output.utf8))
        }
        let outcome = await source.read(now: now)
        if reportsWork {
            guard case .revoked(let reason) = outcome else { Issue.record("expected a withdrawn reading"); return }
            #expect(reason.hasPrefix("Antigravity /usage reported a model turn · paused until "))
            _ = await source.read(now: now.addingTimeInterval(86_399))
            #expect(calls.withLock { $0 } == 1)
            _ = await source.read(now: now.addingTimeInterval(86_400))
            #expect(calls.withLock { $0 } == 2)
        } else {
            guard case .unavailable(let reason) = outcome else { Issue.record("expected a retryable failure"); return }
            #expect(reason.contains("exited with status 1"))
        }
    }
}

/// Fixes for Sol 6.2's final review (review B) in core rendering.
struct FinalReviewBFixTests {
    let now = T.date(2026, 11, 24, 3)

    // B5: a reliable used-up reading without a reset time still draws the full over mark.
    @Test func usedUpWithoutAWindowDrawsTheFullOverMark() {
        let sub = T.sub("x")
        let snapshot = UsageSnapshot(usedFraction: 1, window: nil, source: "t", observedAt: now, fetchedAt: now)
        let state = StateBuilder.build(sub, snapshot: snapshot, config: T.config([sub]), now: now)
        #expect(state.pace == nil && Attention.score(state) == 3)
        let segment = SegmentModel(state: state)
        #expect(segment.shade == SegmentModel.shadeSteps && segment.opacity == SegmentModel.opacitySteps)
    }

    // B7: a configured colour's alpha is honoured when drawing what's left.
    @Test func aTransparentBrandColourDrawsNoFill() throws {
        func render(_ hex: String) -> CGImage? {
            let seg = SegmentModel(color: RGBA(hex: hex)!, remaining: 1, shadePosition: 0, style: .known)
            let model = RingRenderModel(rings: [[seg]], appearance: .dark, monochrome: false, icon: IconSettings())
            return RingRenderer.render(model, scale: 2)
        }
        func alphaSum(_ image: CGImage?) -> Int {
            guard let image, let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return -1 }
            var sum = 0
            for i in stride(from: 3, to: CFDataGetLength(data), by: 4) { sum += Int(bytes[i]) }
            return sum
        }
        let opaque = alphaSum(render("#E35C8BFF")), clear = alphaSum(render("#E35C8B00"))
        #expect(clear < opaque / 2)
    }
}

/// Fixes for Astra 6.2's re-check of the review fixes.
struct RecheckFixTests {
    let now = T.date(2026, 11, 24, 3)

    // R3: evidence of a model turn counts field by field, even in malformed or non-JSON output.
    @Test func workEvidenceIsReadFieldByField() {
        #expect(AgyUsage.reportsWork(Data(#"{"num_turns":1,"usage":{"total_tokens":"oops"}}"#.utf8)))
        #expect(AgyUsage.reportsWork(Data(#"{"num_turns":0,"usage":{"input_tokens":12}}"#.utf8)))
        #expect(AgyUsage.reportsWork(Data(#"partial {"num_turns": 2, "usage": {"#.utf8)))
        #expect(!AgyUsage.reportsWork(Data(#"{"num_turns":0,"usage":{"input_tokens":0,"total_tokens":0}}"#.utf8)))
        #expect(!AgyUsage.reportsWork(Data("error: not signed in".utf8)))
    }

    // R7: relative paths are not model names.
    @Test func dotPathsAreNotModelNames() {
        #expect(HistoryIdentifier.model("./secret") == "unknown-model")
        #expect(HistoryIdentifier.model(".hidden") == "unknown-model")
        #expect(HistoryIdentifier.model("models/./x") == "unknown-model")
        #expect(HistoryIdentifier.model("openai/gpt-oss-120b") == "openai/gpt-oss-120b")
        #expect(HistoryIdentifier.model("claude-opus-5-5") == "claude-opus-5-5")
    }

    // R7 + R8: stored values are sanitised on read, and legacy all-zero Claude rows aren't requests.
    @Test func legacyRowsAreSanitisedAndZeroRowsDropped() async throws {
        let home = try TempHome()
        let store = try HistoryStore(settings: HistorySettings(path: home.path("h.sqlite").path), home: home.url)
        let hour = Int64(floor(now.timeIntervalSince1970 / 3600) * 3600)
        try await store.insertLegacyClaudeRows(hour: hour)
        let buckets = try await store.tokens(.unified, from: now.addingTimeInterval(-7200), to: now.addingTimeInterval(3600),
                                             granularity: .hour)
        #expect(buckets.map(\.model) == ["unknown-model"])
        #expect(buckets.first?.requests == 1 && buckets.first?.input == 10)
    }

    // R9: a read-only open doesn't require owning the folder (a copy in /private/tmp can be read).
    @Test func aReadOnlyCopyInASharedFolderOpens() async throws {
        let home = try TempHome()
        let original = home.path("h.sqlite")
        let writer = try HistoryStore(settings: HistorySettings(path: original.path), home: home.url)
        _ = try await writer.coverage(.unified)
        let copy = URL(fileURLWithPath: "/private/tmp/ringbar-readonly-\(UUID().uuidString).sqlite")
        try FileManager.default.copyItem(at: original, to: copy)
        defer { try? FileManager.default.removeItem(at: copy) }
        let reader = try HistoryStore(settings: HistorySettings(path: copy.path), home: home.url, readOnly: true)
        #expect(try await reader.coverage(.unified) == HistoryCoverage())
    }

    func sample(_ used: Double, observed: Date, end: Date, backfilled: Bool, slot: Date,
                length: TimeInterval = T.week) -> HistorySample {
        let point = UsagePoint(subscriptionID: "codex", at: HistorySample.slot(slot), observedAt: observed, used: used,
                               windowStart: end.addingTimeInterval(-length), windowEnd: end, backfilled: backfilled)
        return HistorySample(point: point, recordedAt: slot, provider: .codex, scope: .personal, source: "rollouts",
                             plan: nil, catchUp: nil)
    }

    // R11: at the same observation time, a live sample beats a backfilled one across jittered window ends.
    @Test func liveBeatsBackfillAcrossJitter() async throws {
        let home = try TempHome()
        let store = try HistoryStore(settings: HistorySettings(path: home.path("h.sqlite").path), home: home.url)
        let end = now.addingTimeInterval(86_400), observed = now.addingTimeInterval(-600)
        // The backfill carries the later reset estimate, so it sorts first; the old code kept it on the equal
        // observation time. The live sample must win.
        try await store.record([sample(0.30, observed: observed, end: end.addingTimeInterval(2), backfilled: true,
                                       slot: now.addingTimeInterval(-600)),
                                sample(0.90, observed: observed, end: end, backfilled: false, slot: now)])
        let outcomes = try await store.windowOutcomes(.personal, limit: 4, now: now)
        #expect(outcomes.count == 1 && outcomes.first?.finalUsed == 0.90)
    }

    // R12: which sample represents a cluster doesn't change how many windows there are.
    @Test(arguments: [false, true])
    func clusteringDoesNotDependOnObservationOrder(_ reversed: Bool) async throws {
        let home = try TempHome()
        let store = try HistoryStore(settings: HistorySettings(path: home.path("h.sqlite").path), home: home.url)
        let end = now.addingTimeInterval(86_400)
        let ends = [end, end.addingTimeInterval(-540), end.addingTimeInterval(-1_080)]  // 9 min apart
        let times = reversed ? [now.addingTimeInterval(-7200), now.addingTimeInterval(-3600), now]
                             : [now, now.addingTimeInterval(-3600), now.addingTimeInterval(-7200)]
        // Five-hour windows: 1 % is 3 min, so the 10-minute floor applies. Anchored at the latest end, 0 and −9 min are
        // one window and −18 min another, whichever sample is newest.
        try await store.record(zip(ends, times).map {
            sample(0.5, observed: $1, end: $0, backfilled: false, slot: $1, length: 5 * 3_600)
        })
        #expect(try await store.windowOutcomes(.personal, limit: 4, now: now).count == 2)
    }
}

extension HistoryStore {
    /// Test support: rows as an older build wrote them (a raw path as the model, and an all-zero synthetic request).
    func insertLegacyClaudeRows(hour: Int64) throws {
        try database.execute("""
            INSERT INTO claude_requests VALUES (x'01', x'11', 'claude-personal', 'personal', '/private/model', \(hour), \(hour), 10, 1, 0, 0);
            INSERT INTO claude_requests VALUES (x'02', x'12', 'claude-personal', 'personal', '/private/model', \(hour), \(hour), 0, 0, 0, 0);
            """)
    }
}

/// Fixes for Sol 6.2's cross-check of f02478e and a348df0.
struct CrossCheckFixTests {
    let now = T.date(2026, 11, 27, 18)

    // Work evidence: only real counters count; booleans, timings and limits don't; a counter late in the output does.
    @Test func workEvidenceIgnoresLimitsTimingsAndBooleans() {
        #expect(!AgyUsage.reportsWork(Data(#"{"num_turns":true,"usage":{"total_tokens":0}}"#.utf8)))
        #expect(!AgyUsage.reportsWork(Data(#"{"num_turns":0,"usage":{"duration_ms":1200,"total_tokens":0}}"#.utf8)))
        #expect(!AgyUsage.reportsWork(Data(#"error: request exceeds "max_output_tokens": 8192"#.utf8)))
        let late = String(repeating: "x", count: 2 << 20) + #" "output_tokens": 7"#
        #expect(AgyUsage.reportsWork(Data(late.utf8)))
    }

    // A group with use in its 5-hour window has started its week, even while the weekly figure rounds to 100 %.
    @Test func fiveHourUseMeansTheWeekHasStarted() throws {
        let reply = #"""
            {"status":"SUCCESS","num_turns":0,"usage":{"total_tokens":0},"command":{"name":"usage","data":{"groups":[
              {"name":"Gemini Models","buckets":[
                {"id":"gemini-weekly","window":"weekly","remaining_fraction":1,"reset_time":"2026-12-04T07:50:00Z"},
                {"id":"gemini-5h","window":"5h","remaining_fraction":0.9,"reset_time":"2026-11-27T12:50:00Z"}]}]}}}
            """#
        let at = try #require(ISOTime.parse("2026-11-27T08:00:00Z"))
        let r = try AgyUsage.reading(from: Data(reply.utf8), now: at, label: "agy")
        #expect(r.window != nil && r.plan == "Gemini Models")
        #expect(r.details.contains { $0.text.contains("5h 90% left") })
    }

    // Codex rows where only reasoning advanced are kept; legacy model names that sanitise alike merge into one bucket.
    @Test func codexReasoningRowsStayAndSanitisedNamesMerge() async throws {
        let home = try TempHome()
        let store = try HistoryStore(settings: HistorySettings(path: home.path("h.sqlite").path), home: home.url)
        let hour = Int64(floor(now.timeIntervalSince1970 / 3600) * 3600)
        try await store.insertCrossCheckRows(hour: hour)
        let buckets = try await store.tokens(.unified, from: now.addingTimeInterval(-7200), to: now.addingTimeInterval(3600),
                                             granularity: .hour)
        let codex = buckets.filter { $0.provider == "codex" }
        #expect(codex.count == 1 && codex.first?.reasoning == 5 && codex.first?.requests == 1)
        let claude = buckets.filter { $0.provider == "claude" }
        #expect(claude.count == 1 && claude.first?.model == "unknown-model" && claude.first?.requests == 2)
    }
}

extension HistoryStore {
    /// Test support: a Codex contribution where only reasoning advanced, and two Claude rows whose legacy model names
    /// both sanitise to unknown-model.
    func insertCrossCheckRows(hour: Int64) throws {
        try database.execute("""
            INSERT INTO codex_streams VALUES (x'aa', x'01', x'bb', x'');
            INSERT INTO codex_contributions VALUES (x'aa', x'01', \(hour), 'gpt-6.2-sol', 'codex-personal', 'personal', 0, 0, 0, 0, 5, 1);
            INSERT INTO claude_requests VALUES (x'03', x'13', 'claude-personal', 'personal', './old-model', \(hour), \(hour), 5, 1, 0, 0);
            INSERT INTO claude_requests VALUES (x'04', x'14', 'claude-personal', 'personal', '.old-model', \(hour), \(hour), 7, 1, 0, 0);
            """)
    }
}
