import Darwin
import Foundation
import SQLite3
import Testing
@testable import RingBarCore

struct HistoryStoreTests {
    @Test func initializesEmptyDatabaseAndRefusesOtherFiles() async throws {
        let fixture = try HistoryFixture()
        try Data().write(to: fixture.databaseURL)
        #expect(throws: HistoryStoreError.self) {
            try HistoryStore(settings: fixture.config.history, home: fixture.home, readOnly: true)
        }
        #expect(FileStat.lstat(fixture.databaseURL.path)?.size == 0)
        do {
            let store = try fixture.store()
            #expect(try await store.coverage(.unified) == HistoryCoverage())
            let activeReader = try fixture.store(readOnly: true)
            #expect(try await activeReader.coverage(.unified) == HistoryCoverage())
        }
        let before = try FileManager.default.contentsOfDirectory(atPath: fixture.databaseURL.deletingLastPathComponent().path)
        let readonly = try fixture.store(readOnly: true)
        #expect(try await readonly.coverage(.unified) == HistoryCoverage())
        let after = try FileManager.default.contentsOfDirectory(atPath: fixture.databaseURL.deletingLastPathComponent().path)
        #expect(before.sorted() == after.sorted())

        for claim in ["CREATE TABLE owned_by_someone_else(a);", "PRAGMA application_id=1234;", "VACUUM;"] {
            let url = fixture.home.appendingPathComponent(UUID().uuidString)
            let settings = HistorySettings(path: url.path)
            var db: OpaquePointer?
            try #require(sqlite3_open(url.path, &db) == SQLITE_OK)
            try #require(sqlite3_exec(db, claim, nil, nil, nil) == SQLITE_OK)
            sqlite3_close(db)
            let original = try Data(contentsOf: url)
            #expect(throws: HistoryStoreError.unrelatedDatabase) { try HistoryStore(settings: settings, home: fixture.home) }
            #expect(try Data(contentsOf: url) == original)
        }
    }

    @Test func refusesClientAndSymlinkedHistoryPaths() throws {
        let fixture = try HistoryFixture()
        let target = fixture.home.appendingPathComponent("target")
        try Data("untouched".utf8).write(to: target)
        let link = fixture.home.appendingPathComponent("link.sqlite")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        for path in [link.path, fixture.home.appendingPathComponent(".claude-client/history.sqlite").path] {
            #expect(throws: HistoryStoreError.self) {
                try HistoryStore(settings: HistorySettings(path: path), home: fixture.home)
            }
        }
        let sidecar = fixture.databaseURL.path + "-wal"
        try FileManager.default.createSymbolicLink(atPath: sidecar, withDestinationPath: target.path)
        #expect(throws: HistoryStoreError.self) { try fixture.store() }
        #expect(try String(contentsOf: target, encoding: .utf8) == "untouched")
        #expect(!FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent(".claude-client").path))
    }

    @Test func heartbeatIsIdempotentAndLiveWinsWithinEachSlot() async throws {
        let fixture = try HistoryFixture()
        let recorder = HistoryRecorder(home: fixture.home)
        let store = try fixture.store()
        let now = HistoryFixture.time
        let stamp = now.addingTimeInterval(-3600)
        let subscription = fixture.config.rings[0].subscriptions[0]
        let window = UsageWindow.fixed(end: now.addingTimeInterval(86_400), length: 7 * 86_400)
        func state(_ used: Double, observed: Date) -> SubscriptionState {
            StateBuilder.build(subscription, snapshot: UsageSnapshot(usedFraction: used, window: window, source: "test",
                                                                     observedAt: observed, fetchedAt: now),
                               config: fixture.config, now: now)
        }
        let point = UsagePoint(subscriptionID: subscription.id, at: now, observedAt: now.addingTimeInterval(20),
                               used: 0.9, backfilled: true)
        let backfill = HistorySample(point: point, recordedAt: now, provider: .codex, scope: .work,
                                     source: "rollouts", plan: nil, catchUp: nil)
        try await store.record([backfill])
        let old = state(0.1, observed: stamp)
        await recorder.record(states: [old], config: fixture.config, now: now)
        await recorder.record(states: [old], config: fixture.config, now: now)
        let latest = state(0.2, observed: stamp.addingTimeInterval(60))
        await recorder.record(states: [latest], config: fixture.config, now: now.addingTimeInterval(44))
        await recorder.record(states: [old], config: fixture.config, now: now.addingTimeInterval(45))
        try await store.record([backfill])
        await recorder.record(states: [latest], config: fixture.config, now: now.addingTimeInterval(300))
        await recorder.record(states: [StateBuilder.build(subscription, snapshot: nil, config: fixture.config, now: now)],
                              config: fixture.config, now: now.addingTimeInterval(600))
        let points = try await store.usage(.work, from: now, to: now.addingTimeInterval(601))
        #expect(points.map(\.at) == [now, now.addingTimeInterval(300)])
        #expect(points.map(\.used) == [0.2, 0.2])
        #expect(points.allSatisfy { $0.stale && !$0.backfilled && $0.attention == Attention.score(latest) })
        #expect(points.first?.observedAt == stamp.addingTimeInterval(60))
        #expect(try await store.usage(.work, from: now, to: now.addingTimeInterval(300)).count == 1)
        #expect(try await store.usage(.work, from: now, to: now.addingTimeInterval(601), resolution: 3600) == Array(points.suffix(1)))
        #expect(try await store.usage(.personal, from: now, to: now.addingTimeInterval(601)).isEmpty)
        #expect(try await store.coverage(.work).usageSince == [subscription.id: now])
        // A wall-clock adjustment can deliver an earlier heartbeat. Slots and the observed time govern writes.
        await recorder.record(states: [latest], config: fixture.config, now: now.addingTimeInterval(-300))
        await recorder.cancel()
        #expect(try await store.coverage(.work).usageSince == [subscription.id: now.addingTimeInterval(-300)])
    }

    @Test func historyPreservesSharedParentPermissions() throws {
        let fixture = try HistoryFixture()
        let parent = fixture.databaseURL.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o775], ofItemAtPath: parent.path)
        for _ in 0..<2 {
            _ = try fixture.store()
            let attributes = try FileManager.default.attributesOfItem(atPath: parent.path)
            #expect(attributes[.posixPermissions] as? Int == 0o775)
        }
        let created = parent.appendingPathComponent("new")
        _ = try HistoryStore(settings: HistorySettings(path: created.appendingPathComponent("history.sqlite").path))
        let attributes = try FileManager.default.attributesOfItem(atPath: created.path)
        #expect(attributes[.posixPermissions] as? Int == 0o700)

        let link = parent.appendingPathComponent("linked-folder")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: created)
        for invalid in [link, fixture.databaseURL] {
            #expect(throws: HistoryStoreError.self) {
                try HistoryStore(settings: HistorySettings(path: invalid.appendingPathComponent("nested.sqlite").path))
            }
        }
    }

    @Test func windowOutcomeUsesObservationTimeBeforeHeartbeatSlot() async throws {
        let fixture = try HistoryFixture()
        let store = try fixture.store()
        let end = HistoryFixture.time
        let last = end.addingTimeInterval(-600)
        func sample(slot: Date, observed: Date, used: Double, jitter: Double = 0, backfilled: Bool = false) -> HistorySample {
            let reset = end.addingTimeInterval(jitter)
            return HistorySample(point: UsagePoint(subscriptionID: "codex-one", at: slot, observedAt: observed,
                                                   used: used, windowStart: reset.addingTimeInterval(-604_800),
                                                   windowEnd: reset, backfilled: backfilled),
                                 recordedAt: slot, provider: .codex, scope: .work, source: "rollouts",
                                 plan: nil, catchUp: nil)
        }
        try await store.record([
            sample(slot: last, observed: last, used: 0.9, backfilled: true),
            sample(slot: last.addingTimeInterval(300), observed: end.addingTimeInterval(-86_400), used: 0.2),
            sample(slot: end, observed: end.addingTimeInterval(-900), used: 0.8, jitter: 2),
        ])
        let outcomes = try await store.windowOutcomes(.work, limit: 3, now: end.addingTimeInterval(5))
        #expect(outcomes.count == 1)
        #expect(outcomes.first?.finalUsed == 0.9)
        #expect(outcomes.first?.lastObservedAt == last)
        #expect(outcomes.first?.ending == .final)
    }

    @Test func storesStableIDsForLiveAdapterLabels() async throws {
        let fixture = try HistoryFixture()
        let store = try fixture.store()
        let now = HistoryFixture.time
        let labels = ["Antigravity /usage", "GitHub Copilot API", "Grok billing"]
        try await store.record(labels.enumerated().map { offset, label in
            HistorySample(point: UsagePoint(subscriptionID: String(offset), at: now, observedAt: now, used: 0.5),
                          recordedAt: now, provider: [.antigravity, .copilot, .grok][offset], scope: .work,
                          source: label, plan: nil, catchUp: nil)
        })
        let database = try HistoryDatabase(url: store.url, readOnly: true, immutable: false)
        #expect(try database.query("SELECT source FROM usage_samples ORDER BY subscription_id") { $0.text(0) }
                == ["agy", "copilot-api", "grok-billing"])
    }

    @Test func determinesWindowEndingAndLimitsEachSubscription() async throws {
        let fixture = try HistoryFixture()
        let store = try fixture.store()
        let now = HistoryFixture.time
        func sample(_ id: String, end: Double, remaining: Double, used: Double, scope: Scope = .work) -> HistorySample {
            let end = now.addingTimeInterval(end)
            let observed = end.addingTimeInterval(-remaining)
            let start = end.addingTimeInterval(-7 * 86_400)
            return HistorySample(point: UsagePoint(subscriptionID: id, at: HistorySample.slot(observed),
                                                   observedAt: observed, used: used, windowStart: start, windowEnd: end),
                                 recordedAt: observed, provider: .codex, scope: scope, source: "test", plan: nil, catchUp: nil)
        }
        let samples = [
            sample("a", end: 86_400, remaining: 2 * 86_400, used: 0.2),
            sample("a", end: 86_400, remaining: 86_400, used: 0.5),
            sample("a", end: -6 * 86_400, remaining: 600, used: 0.9),
            sample("b", end: -100, remaining: 43_201, used: 0.3),
            sample("c", end: 0, remaining: 43_200, used: 0.7),
            sample("d", end: 0, remaining: 10, used: 1, scope: .personal),
        ]
        try await store.record(samples)
        let outcomes = try await store.windowOutcomes(.work, limit: 1, now: now)
        #expect(outcomes.map(\.subscriptionID) == ["a", "c", "b"])
        #expect(outcomes.map(\.ending) == [.running, .final, .unknownFinal])
        #expect(outcomes.map(\.finalUsed) == [0.5, 0.7, 0.3])
        #expect(try await store.windowOutcomes(.unified, limit: 2, now: now).last?.ending == .final)
        #expect(try await store.windowOutcomes(.unified, limit: 0, now: now).isEmpty)
    }

    @Test func rollsUpLocalCalendarDaysAcrossDST() async throws {
        let fixture = try HistoryFixture()
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let store = try fixture.store(timeZone: zone)
        let dates = ["2026-03-08T04:00:00Z", "2026-03-08T05:00:00Z", "2026-03-09T03:00:00Z",
                     "2026-03-09T04:00:00Z"].compactMap(ISOTime.parse)
        try fixture.write("days.jsonl", lines: dates.enumerated().map {
            HistoryFixture.claude(id: "d\($0.offset)", stamp: $0.element)
        })
        _ = try await fixture.scan(store)
        let hours = try await store.tokens(.personal, from: dates[0], to: dates[3], granularity: .hour)
        #expect(hours.map(\.start) == Array(dates.prefix(3)))
        let days = try await store.tokens(.unified, from: .distantPast, to: .distantFuture, granularity: .day)
        #expect(days.map(\.start) == ["2026-03-07T05:00:00Z", "2026-03-08T05:00:00Z", "2026-03-09T04:00:00Z"].compactMap(ISOTime.parse))
        #expect(days.map(\.requests) == [1, 2, 1])
        #expect(days.last!.start.timeIntervalSince(days[1].start) == 23 * 3_600)
    }

    @Test func pricingPrecedenceAndDisjointCategories() throws {
        let fixture = try HistoryFixture()
        let cache = fixture.home.appendingPathComponent(".t3/userdata/usage-model-rates.json")
        try fixture.write(to: cache, data: Data("""
            {"document":{
              "gpt-6.2-sol":{"input_cost_per_token":1,"output_cost_per_token":2},
              "cached":{"input_cost_per_token":0.1,"output_cost_per_token":0.2},
              "original/cached":{"input_cost_per_token":0.3,"output_cost_per_token":0.4},
              "openai/qualified":{"input_cost_per_token":0.5,"output_cost_per_token":0.6,"cache_read_input_token_cost":0.05,"cache_creation_input_token_cost":0.7},
              "anthropic/qualified":{"input_cost_per_token":0.9,"output_cost_per_token":0.9},
              "anthropic/claude-only":{"input_cost_per_token":0.1,"output_cost_per_token":0.2},
              "azure/ambiguous":{"input_cost_per_token":0.1,"output_cost_per_token":0.2},
              "openai/ambiguous":{"input_cost_per_token":0.3,"output_cost_per_token":0.4},
              "invalid":{"input_cost_per_token":-1,"output_cost_per_token":1}
            }}
            """.utf8))
        let pricing = Pricing(overrides: ["claude-opus-5-5": ModelPrice(input: 10, output: 20)], cacheHome: fixture.home)
        func bucket(_ model: String, provider: String = "codex") -> TokenBucket {
            TokenBucket(start: .distantPast, provider: provider, account: provider, scope: .personal,
                        model: model, input: 10, output: 10, cacheRead: 10, cacheWrite: 10, reasoning: 9)
        }
        #expect(abs((pricing.cost(of: bucket("claude-opus-5-5", provider: "claude")) ?? 0) - 0.00041) < 1e-9)
        #expect(abs((pricing.cost(of: bucket("gpt-6.2-sol")) ?? 0) - 0.000146) < 1e-9)
        #expect(abs((pricing.cost(of: bucket("cached")) ?? 0) - 4.1) < 1e-9)
        #expect(abs((pricing.cost(of: bucket("qualified")) ?? 0) - 18.5) < 1e-9)
        #expect(pricing.cost(of: bucket("claude-only")) == nil)
        #expect(pricing.cost(of: bucket("claude-only", provider: "claude")) != nil)
        #expect(pricing.cost(of: bucket("ambiguous")) == nil)
        #expect(pricing.cost(of: bucket("unlisted")) == nil)
        #expect(pricing.cost(of: bucket("invalid")) == nil)
        try Data("changed".utf8).write(to: cache)
        #expect(pricing.cost(of: bucket("cached")) != nil)
        #expect(Pricing(cacheHome: fixture.home).cost(of: bucket("cached")) == nil)
    }

    @Test func historyModesAreExclusive() throws {
        #expect(try LaunchArguments.parse(["RingBar", "--history-stats", "--config", "/scratch/config.json"]).get().historyStats)
        #expect(try LaunchArguments.parse(["RingBar", "--scan-history-once"]).get().scanHistoryOnce)
        for mode in ["--demo", "--dump", "--banked-check", "--scan-history-once"] {
            #expect(throws: LaunchArgumentError.self) {
                try LaunchArguments.parse(["RingBar", "--history-stats", mode]).get()
            }
        }
    }
}

final class HistoryFixture {
    static let time = ISOTime.parse("2026-11-23T14:00:00Z")!
    static let session = "d4992ef2-95e3-4fb5-b719-9f7be7171ebc"
    let home: URL
    var config: RingBarConfig

    var databaseURL: URL { URL(fileURLWithPath: config.history.path!) }

    init() throws {
        home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("history-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        config = RingBarConfig(rings: [
            RingConfig(id: "work", scope: .work,
                       subscriptions: [SubscriptionConfig(id: "codex-one", provider: .codex, label: "Codex", color: "#334455")]),
            RingConfig(id: "personal", subscriptions: [
                SubscriptionConfig(id: "claude-one", provider: .claude, label: "Claude", color: "#112233"),
            ]),
        ], history: HistorySettings(path: home.appendingPathComponent("db/history.sqlite").path))
        try FileManager.default.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    deinit { try? FileManager.default.removeItem(at: home) }

    func store(readOnly: Bool = false, timeZone: TimeZone = .current) throws -> HistoryStore {
        try HistoryStore(settings: config.history, home: home, readOnly: readOnly, timeZone: timeZone)
    }

    func scan(_ store: HistoryStore, stepBytes: Int64 = 64 << 20, stepLimit: Int? = nil,
              afterRead: (@Sendable () -> Void)? = nil) async throws -> HistoryScanStats {
        try await TokenScanner(store: store, home: home, stepBytes: stepBytes, stepLimit: stepLimit, afterRead: afterRead)
            .scanOnce(config: config, now: Self.time.addingTimeInterval(2 * 86_400))
    }

    func allTokens(_ store: HistoryStore) async throws -> [TokenBucket] {
        try await store.tokens(.unified, from: .distantPast, to: .distantFuture, granularity: .hour)
    }

    func file(_ name: String, in folder: String = ".claude/projects") -> URL {
        home.appendingPathComponent(folder).appendingPathComponent(name)
    }

    func write(_ name: String, in folder: String = ".claude/projects", lines: [String]) throws {
        try write(to: file(name, in: folder), data: Data((lines.joined(separator: "\n") + "\n").utf8))
    }

    func write(to url: URL, data: Data) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    func append(_ data: Data, to url: URL) throws {
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.seekToEnd()
        try file.write(contentsOf: data)
    }

    static func claude(id: String? = "message-test", request: String? = "request-test", stamp: Date = time,
                       model: String = "claude-opus-5-5", text: String = "ignored text",
                       input: Int = 10, output: Int = 5, read: Int = 3, write: Int = 2) -> String {
        let msg = id.map { "\"id\":\"\($0)\"," } ?? ""
        let req = request.map { "\"requestId\":\"\($0)\"," } ?? ""
        return """
        {"type":"assistant",\(req)"timestamp":"\(stamp.ISO8601Format())","message":{\(msg)"model":"\(model)","content":"\(text)","usage":{"input_tokens":\(input),"output_tokens":\(output),"cache_read_input_tokens":\(read),"cache_creation_input_tokens":\(write)}}}
        """
    }

    static func meta(_ id: String = session) -> String { #"{"type":"session_meta","payload":{"id":"\#(id)"}}"# }

    static func context(_ model: String) -> String { #"{"type":"turn_context","payload":{"model":"\#(model)"}}"# }

    static func codex(input: Int, cached: Int, output: Int, reasoning: Int = 0, write: Int? = 0, seconds: Double = 0,
                      last: (Int, Int, Int, Int)? = nil, separate: Bool = false, limits: String = "") -> String {
        let stamp = time.addingTimeInterval(seconds).ISO8601Format()
        let writeField = write.map { ",\"cache_write_input_tokens\":\($0)" } ?? ""
        let raw = """
        "input_tokens":\(input),"cached_input_tokens":\(cached),"output_tokens":\(output)\(writeField),"reasoning_output_tokens":\(reasoning),"total_tokens":\(input + output)
        """
        let last = last.map {
            """
            ,"last_token_usage":{"input_tokens":\($0.0),"cached_input_tokens":\($0.1),"output_tokens":\($0.2),"reasoning_output_tokens":\($0.3)}
            """
        } ?? ""
        let flag = separate ? #","last_usage_includes_reasoning":false"# : ""
        return """
        {"type":"event_msg","timestamp":"\(stamp)","payload":{"type":"token_count","info":{"total_token_usage":{\(raw)}\(last)\(flag)}\(limits)}}
        """
    }
}
