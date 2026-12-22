import Darwin
import Foundation
import Network
import SQLite3
import Testing
@testable import RingBarCore
@testable import RingBarDashboard

private struct SyncFixture {
    let home: URL
    var config: RingBarConfig
    static let now = Date(timeIntervalSince1970: 1_798_000_200)
    static let hour = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 / 3600) * 3600)
    static let key = Data(String(repeating: "a", count: 43).utf8)

    init() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        home = root.appendingPathComponent(".lane/sync-tests/" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let sub = SubscriptionConfig(id: "codex-personal", provider: .codex, label: "Codex", color: "#10A37F", sources: [])
        config = RingBarConfig(rings: [RingConfig(id: "personal", subscriptions: [sub])], history: HistorySettings(path: home.appendingPathComponent("history.sqlite").path))
    }

    func store() throws -> HistoryStore { try HistoryStore(settings: config.history, home: home) }

    func bundle(id: String = "win-test", count: Int64 = 7, at: Date = now) -> UsageBundle {
        let token = UsageToken(TokenBucket(start: Self.hour, provider: "codex", account: "default", scope: .personal,
                                          model: "gpt-5", input: count, output: 2, cacheRead: 3, requests: 1))
        let limit = UsageLimit(provider: "codex", account: "default", at: Self.now, used: 0.4,
                               start: Self.now.addingTimeInterval(-86400), end: Self.now.addingTimeInterval(86400))
        return UsageBundle(machine: UsageMachine(id: id, name: "Windows laptop", os: "Windows", app: "AvaCodeStats"),
                           sentAt: at, limits: [limit], tokens: [token])
    }
}

private extension HistoryStore {
    func seedSyncTestToken(_ count: Int64, hour: Date = SyncFixture.hour) throws {
        try database.prepare("INSERT OR REPLACE INTO metered_calls VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)")
            .run([.text("codex"), .blob(Data("test-call".utf8)), .text("codex-personal"), .text("personal"),
                  .real(hour.timeIntervalSince1970), .text("gpt-5"), .int(count), .int(0), .int(0), .int(0), .int(1), .null])
    }
}

struct UsageBundleTests {
    @Test func malformedRowsDoNotDiscardTheirNeighbours() throws {
        let f = try SyncFixture()
        let good = f.bundle()
        let bytes = try UsageBundle.encoder().encode(good)
        var json = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let token = try #require((json["tokens"] as? [[String: Any]])?.first)
        var negative = token, unknown = token, email = token, path = token, badType = token, future = token
        negative["input"] = -1; unknown["provider"] = "unrecognised"; email["account"] = "person@example.com"
        path["model"] = "/private/project"; badType["requests"] = "a lot"; future["hour"] = "2038-01-01T00:00:00Z"
        json["tokens"] = [token, negative, unknown, email, path, badType, future]
        let bundle = try UsageBundle.decode(JSONSerialization.data(withJSONObject: json), now: SyncFixture.now)
        #expect(bundle.tokens.count == 1)
        #expect(bundle.rejected == 6)
        #expect(bundle.limits.count == 1)
        json["version"] = 99
        #expect(throws: UsageSyncError.self) { try UsageBundle.decode(JSONSerialization.data(withJSONObject: json), now: SyncFixture.now) }
    }

    @Test func impossibleLimitsAndCountsAreRejected() throws {
        let f = try SyncFixture()
        var bundle = f.bundle()
        var high = bundle.limits[0], nan = high, old = high, work = high, unknown = high
        high.used = 2.1; nan.used = .nan; old.at = Date(timeIntervalSince1970: 0); work.scope = "unknown"
        unknown.quota = "../../secret"
        bundle.limits += [high, nan, old, work, unknown]
        var overflow = bundle.tokens[0], reasoning = overflow
        overflow.input = Int64.max; reasoning.reasoning = 3
        bundle.tokens += [overflow, reasoning]
        let validated = try bundle.validated(now: SyncFixture.now)
        #expect(validated.rejected == 7)
        #expect(validated.limits.count == 1 && validated.tokens.count == 1)
        bundle.machine.name = "person@example.com"
        #expect(throws: UsageSyncError.self) { try bundle.validated(now: SyncFixture.now) }
    }

    @Test func sizeAndRowBounds() throws {
        #expect(throws: UsageSyncError.self) { try UsageBundle.decode(Data(repeating: 32, count: UsageBundle.maxBytes + 1)) }
        let f = try SyncFixture()
        var bundle = f.bundle()
        bundle.tokens = Array(repeating: bundle.tokens[0], count: UsageBundle.maxRows)
        #expect(throws: UsageSyncError.self) { try bundle.validated(now: SyncFixture.now) }
    }

    @Test func keyFilePermissionsAndConstantTimeComparison() throws {
        let f = try SyncFixture()
        let path = f.home.appendingPathComponent("sync-key")
        let key = try UsageFiles.key(at: path, create: true)
        #expect(key.count == 43)
        #expect(try UsageFiles.key(at: path, create: true) == key)
        #expect(UsageFiles.keyMatches(key, expected: key))
        #expect(!UsageFiles.keyMatches(Data(key.dropLast()), expected: key))
        #expect(!UsageFiles.keyMatches(Data(repeating: 0, count: 43), expected: key))
        #expect(!UsageFiles.keyMatches(Data(), expected: key))
        #expect(FileStat.lstat(path.path)?.isRegular == true)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path.path)
        #expect(throws: UsageSyncError.self) { try UsageFiles.key(at: path, create: false) }
        let alias = f.home.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: path)
        #expect(throws: UsageSyncError.self) { try UsageFiles.key(at: alias, create: false) }
    }

    @Test func configRoundTripsThroughTheExistingSavePath() throws {
        let f = try SyncFixture()
        let url = f.home.appendingPathComponent("config.json")
        var config = f.config
        config.sync = SyncSettings(role: .client, url: "https://mini.example", name: "MacBook Pro", accounts: ["codex:default": "codex-personal"])
        try JSONEncoder().encode(config).write(to: url)
        let store = ConfigStore(url: url, home: f.home)
        let loaded = store.load(createIfMissing: false, lastGood: nil)
        #expect(!loaded.usingFallback)
        #expect(loaded.config.sync == config.sync)
        #expect(ConfigKeys.unknown(in: try JSONEncoder().encode(config)).isEmpty)
        config.monochrome = true
        if case .failure(let error) = store.saveSettings(config, expected: loaded.stamp) { Issue.record("\(error)") }
        let next = store.load(createIfMissing: false, lastGood: nil)
        #expect(next.config.sync == config.sync)
        config.sync = nil
        if case .failure(let error) = store.saveSettings(config, expected: next.stamp) { Issue.record("\(error)") }
        #expect(store.load(createIfMissing: false, lastGood: nil).config.sync == nil)
    }

    @Test func configRejectsUnsafeTransportAndPaths() throws {
        let f = try SyncFixture()
        for text in ["http://example.com", "https://user:pass@example.com", "file:///tmp/sync", "https://example.com/base", "https://example.com?key=bad"] {
            #expect(!SyncSettings.validURL(text))
        }
        #expect(SyncSettings.validURL("http://127.0.0.1:8474"))
        #expect(SyncSettings.validURL("https://mini.example:8474"))
        var config = f.config
        config.sync = SyncSettings(role: .hub, keyFile: f.home.appendingPathComponent(".codex-client/sync-key").path)
        #expect(ConfigValidator.validate(config, home: f.home).contains { $0.isError })
        config.sync = SyncSettings(role: .hub, port: 0)
        #expect(ConfigValidator.validate(config, home: f.home).contains { $0.isError })
        #expect(f.config.sync == nil)
    }

    @Test func strictCommandArguments() throws {
        func parse(_ values: [String]) throws -> LaunchArguments { try LaunchArguments.parse(["RingBar"] + values).get() }
        let value = try parse(["--export-usage", "usage.json", "--days", "7", "--force"])
        #expect(value.usageSync.exportFile == "usage.json" && value.usageSync.days == 7 && value.usageSync.force)
        for args in [["--days", "0"], ["--days", "7"], ["--force"], ["--hub", "--sync-once"],
                     ["--demo", "--import-usage", "x"], ["--dump", "--sync-status"], ["--export-usage"],
                     ["--export-usage", "x", "--days", "-1"]] {
            #expect(throws: LaunchArgumentError.self) { try parse(args) }
        }
        for flag in ["--hub", "--sync-once", "--sync-status"] { #expect(try parse([flag]).usageSync.isCommand) }
    }
}

struct UsageHistoryTests {
    @Test func changedLocalTotalsAndMetadataAreRevisioned() async throws {
        let f = try SyncFixture(), store = try f.store()
        try await store.seedSyncTestToken(10)
        let revision = try await store.refreshSyncHistory(name: "First name", now: SyncFixture.now)
        #expect(try await store.usageChanges(since: 0).bundles.reduce(0) { $0 + $1.tokens.count } == 1)
        _ = try await store.refreshSyncHistory(name: "First name", now: SyncFixture.now.addingTimeInterval(30))
        #expect(try await store.usageChanges(since: revision).bundles.isEmpty)
        try await store.seedSyncTestToken(15)
        let changed = try await store.refreshSyncHistory(name: "New name", now: SyncFixture.now.addingTimeInterval(60))
        let page = try await store.usageChanges(since: revision)
        #expect(changed > revision)
        #expect(page.bundles.allSatisfy { $0.machine.name == "New name" })
        #expect(page.bundles.flatMap(\.tokens).first?.input == 15)
    }

    @Test func aCorrectedTurnCountsOnceOnTheHub() async throws {
        let f = try SyncFixture(), store = try f.store()
        let hub = try HistoryStore(settings: HistorySettings(path: f.home.appendingPathComponent("hub.sqlite").path), home: f.home)
        for (step, model) in ["grok-a", "grok-b"].enumerated() {
            let now = SyncFixture.now.addingTimeInterval(Double(step) * 60)
            try await store.importEvents([MeterEvent(group: "grok:s:1", TokenBucket(
                start: SyncFixture.hour, provider: "grok", account: "g", scope: .personal, model: model, input: 100, requests: 1))])
            _ = try await hub.importUsage(try await store.exportUsage(now: now), config: f.config, now: now)
        }
        let all = try await hub.tokens(.unified, from: .distantPast, to: .distantFuture, granularity: .hour)
        #expect(all.map(\.total).reduce(0, +) == 100)
    }

    @Test func onlyFreshReadingsAreSharedAndOnlyOnce() async throws {
        let f = try SyncFixture(), store = try f.store()
        let start = SyncFixture.now.addingTimeInterval(-86400), end = SyncFixture.now.addingTimeInterval(86400)
        func sample(_ slot: Double, observed: Double, used: Double, stale: Bool) -> HistorySample {
            HistorySample(point: UsagePoint(subscriptionID: "codex-personal", at: HistorySample.slot(SyncFixture.now.addingTimeInterval(slot)),
                                            observedAt: SyncFixture.now.addingTimeInterval(observed), used: used, windowStart: start, windowEnd: end, stale: stale),
                          recordedAt: SyncFixture.now.addingTimeInterval(slot), provider: .codex, scope: .personal, source: "app-server", plan: nil, catchUp: nil)
        }
        // A signed-out machine keeps repeating its last reading. Shared as a new one, it would look like a reset elsewhere.
        try await store.record([sample(-7200, observed: -7200, used: 0.5, stale: false), sample(-3600, observed: -7200, used: 0.5, stale: true),
                                sample(-600, observed: -7200, used: 0.5, stale: true)])
        let revision = try await store.refreshSyncHistory(now: SyncFixture.now)
        let limits = try await store.usageChanges(since: 0).bundles.flatMap(\.limits)
        #expect(limits.map(\.at) == [SyncFixture.now.addingTimeInterval(-7200)])
        try await store.record([sample(0, observed: 0, used: 0.6, stale: false)])
        _ = try await store.refreshSyncHistory(now: SyncFixture.now.addingTimeInterval(300))
        #expect(try await store.usageChanges(since: revision).bundles.flatMap(\.limits).map(\.used) == [0.6])
        // A full export still has everything.
        #expect(try await store.exportUsage(now: SyncFixture.now.addingTimeInterval(300)).limits.count == 2)
    }

    @Test func removingAPeerPreservesOtherPeersAndLiveSamples() async throws {
        let f = try SyncFixture(), store = try f.store()
        let first = f.bundle(id: "first")
        var second = f.bundle(id: "second")
        second.limits[0].at = SyncFixture.now.addingTimeInterval(-1800)
        _ = try await store.importUsage(first, config: f.config, now: SyncFixture.now)
        _ = try await store.importUsage(second, config: f.config, now: SyncFixture.now)
        try await store.removePeer("first")
        let rows = try await store.tokens(.unified, from: SyncFixture.hour, to: SyncFixture.now, granularity: .hour)
        #expect(rows.first?.input == 7)
        let points = try await store.usage(.unified, from: SyncFixture.now.addingTimeInterval(-3600), to: SyncFixture.now.addingTimeInterval(300))
        #expect(points.count == 1 && points[0].at == HistorySample.slot(second.limits[0].at))
        let local = try await store.localMachine()
        await #expect(throws: UsageSyncError.self) { try await store.removePeer(local.id) }
    }

    @MainActor @Test func dashboardLoadsTheSelectedMachineThroughTheProtocol() async throws {
        let f = try SyncFixture(), store = try f.store()
        try await store.seedSyncTestToken(5)
        _ = try await store.importUsage(f.bundle(), config: f.config, now: SyncFixture.now)
        let reader = ReadOnlyHistory(settings: f.config.history, home: f.home)
        let model = DashboardModel(history: reader, states: [], config: f.config, now: SyncFixture.now) { _ in 1 }
        model.page = .tokens
        await model.load()
        #expect(model.buckets.reduce(0) { $0 + $1.input } == 12)
        model.machineFilter = HistoryMachine.thisMac
        await model.load()
        #expect(model.buckets.reduce(0) { $0 + $1.input } == 5)
        #expect(model.machines.count == 2)
        model.machineFilter = "win-test"
        await model.load()
        #expect(model.buckets.reduce(0) { $0 + $1.input } == 7)
    }

    @Test func importsAreIdempotentReplaceTotalsAndRejectOwnEcho() async throws {
        let f = try SyncFixture(), store = try f.store()
        let first = f.bundle()
        let counts = try await store.importUsage(first, config: f.config, now: SyncFixture.now)
        #expect(counts.accepted.tokens == 1 && counts.accepted.limits == 1)
        _ = try await store.importUsage(first, config: f.config, now: SyncFixture.now)
        var rows = try await store.tokens(.unified, from: SyncFixture.hour, to: SyncFixture.now, granularity: .hour)
        #expect(rows.count == 1 && rows[0].input == 7)
        let newer = f.bundle(count: 15, at: SyncFixture.now.addingTimeInterval(60))
        _ = try await store.importUsage(newer, config: f.config, now: SyncFixture.now)
        _ = try await store.importUsage(first, config: f.config, now: SyncFixture.now)
        rows = try await store.tokens(.unified, from: SyncFixture.hour, to: SyncFixture.now, granularity: .hour)
        #expect(rows[0].input == 15)
        let local = try await store.localMachine()
        var echo = first
        echo.machine = local
        #expect(try await store.importUsage(echo, config: f.config, now: SyncFixture.now).accepted.tokens == 0)
        #expect(try await store.tokens(.unified, from: SyncFixture.hour, to: SyncFixture.now, granularity: .hour, machine: HistoryMachine.thisMac).isEmpty)
        let coverage = try await store.coverage(.unified)
        #expect(coverage.tokensSince["codex"] == SyncFixture.hour)
    }

    @Test func relayPreservesOriginsAndPagesChanges() async throws {
        let a = try SyncFixture(), b = try SyncFixture(), c = try SyncFixture()
        let hub = try b.store(), client = try c.store()
        var bundle = a.bundle()
        bundle.tokens.append(UsageToken(TokenBucket(start: SyncFixture.hour.addingTimeInterval(-3600), provider: "claude", account: "claude", scope: .work, model: "opus", input: 10)))
        _ = try await hub.importUsage(bundle, config: b.config, now: SyncFixture.now)
        let myID = try await client.localMachine().id
        var revision: Int64 = 0, received = 0
        while true {
            let page = try await hub.usageChanges(since: revision, excluding: myID, limit: 1)
            #expect(page.bundles.allSatisfy { $0.machine.id == bundle.machine.id || $0.tokens.isEmpty && $0.limits.isEmpty })
            for value in page.bundles { received += value.tokens.count; _ = try await client.importUsage(value, config: c.config, now: SyncFixture.now) }
            if !page.more { break }
            #expect(page.revision > revision)
            revision = page.revision
        }
        #expect(received == 2)
        #expect(try await client.tokens(.work, from: SyncFixture.hour.addingTimeInterval(-3600), to: SyncFixture.now, granularity: .hour).first?.input == 10)
        let noEcho = try await hub.usageChanges(since: 0, excluding: bundle.machine.id)
        #expect(noEcho.bundles.allSatisfy { $0.machine.id != bundle.machine.id })
    }

    @Test func liveReadingsAlwaysBeatPeerBackfill() async throws {
        let f = try SyncFixture(), store = try f.store()
        let at = HistorySample.slot(SyncFixture.now)
        let start = SyncFixture.now.addingTimeInterval(-86400), end = SyncFixture.now.addingTimeInterval(86400)
        let live = HistorySample(point: UsagePoint(subscriptionID: "codex-personal", at: at, used: 0.7,
                                                   windowStart: start, windowEnd: end), recordedAt: at, provider: .codex,
                                 scope: .personal, source: "rollouts", plan: nil, catchUp: nil)
        try await store.record([live])
        var bundle = f.bundle()
        var nearby = bundle.limits[0], gap = nearby
        nearby.at = at.addingTimeInterval(600); gap.at = at.addingTimeInterval(900)
        bundle.limits += [nearby, gap]
        _ = try await store.importUsage(bundle, config: f.config, now: SyncFixture.now)
        let rows = try await store.usage(.unified, from: at, to: at.addingTimeInterval(1200))
        #expect(rows.count == 2)
        #expect(rows[0].used == 0.7 && !rows[0].backfilled)
        #expect(rows[1].at == gap.at && rows[1].backfilled)
        let replacement = HistorySample(point: UsagePoint(subscriptionID: "codex-personal", at: gap.at, used: 0.8,
                                                           windowStart: start, windowEnd: end), recordedAt: gap.at,
                                        provider: .codex, scope: .personal, source: "rollouts", plan: nil, catchUp: nil)
        try await store.record([replacement])
        #expect(try await store.usage(.unified, from: gap.at, to: gap.at.addingTimeInterval(300)).first?.used == 0.8)
    }

    @Test func explicitAccountMappingResolvesAmbiguityAndKeepsScopes() async throws {
        var f = try SyncFixture()
        f.config.rings[0].subscriptions.append(SubscriptionConfig(id: "other", provider: .codex, label: "Other", color: "#000000", sources: []))
        let store = try f.store()
        _ = try await store.importUsage(f.bundle(), config: f.config, now: SyncFixture.now)
        #expect(try await store.usage(.unified, from: SyncFixture.now.addingTimeInterval(-300), to: SyncFixture.now.addingTimeInterval(300)).isEmpty)
        f.config.sync = SyncSettings(role: .hub, accounts: ["codex:default": "other"])
        _ = try await store.importUsage(f.bundle(), config: f.config, now: SyncFixture.now)
        #expect(try await store.usage(.personal, from: SyncFixture.now.addingTimeInterval(-300), to: SyncFixture.now.addingTimeInterval(300)).first?.subscriptionID == "other")
    }

    @Test func fileRoundTripAndStableLocalIdentity() async throws {
        let a = try SyncFixture(), b = try SyncFixture(), source = try a.store(), destination = try b.store()
        let point = UsagePoint(subscriptionID: "codex-personal", at: HistorySample.slot(SyncFixture.now), used: 0.25)
        try await source.record([HistorySample(point: point, recordedAt: SyncFixture.now, provider: .codex, scope: .personal,
                                               source: "rollouts", plan: nil, catchUp: nil)])
        let export = try await source.exportUsage(now: SyncFixture.now)
        let file = a.home.appendingPathComponent("usage.json")
        try UsageFiles.export(export, to: file)
        #expect(throws: UsageSyncError.self) { try UsageFiles.export(export, to: file) }
        try UsageFiles.export(export, to: file, force: true)
        let imported = try UsageFiles.readBundle(at: file, now: SyncFixture.now)
        #expect(imported.machine.id == export.machine.id)
        #expect(try await destination.importUsage(imported, config: b.config, now: SyncFixture.now).accepted.limits == 1)
        #expect(try await a.store().localMachine().id == export.machine.id)
        #expect(try await destination.exportUsage(now: SyncFixture.now).limits.isEmpty)
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(attrs[.posixPermissions] as? Int == 0o600)
    }

    @Test func readOnlyOlderDatabaseStillWorks() async throws {
        let f = try SyncFixture()
        let url = f.home.appendingPathComponent("old.sqlite")
        do {
            let store = try f.store()
            _ = try await store.coverage(.unified)
        }
        try FileManager.default.copyItem(at: URL(fileURLWithPath: f.config.history.path!), to: url)
        let db = try HistoryDatabase(url: url, readOnly: false, immutable: false)
        try db.execute("DROP TABLE sync_state; DROP TABLE sync_clock; DROP TABLE sync_machines; DROP TABLE sync_tokens; DROP TABLE sync_limits;")
        let reader = try HistoryStore(settings: HistorySettings(path: url.path), home: f.home, readOnly: true)
        #expect(try await reader.tokens(.unified, from: SyncFixture.hour, to: SyncFixture.now, granularity: .hour).isEmpty)
        #expect(try await reader.coverage(.unified).tokensSince.isEmpty)
        #expect(try await reader.machines(.unified, from: SyncFixture.hour, to: SyncFixture.now).count == 1)
        #expect(try db.scalar("PRAGMA user_version") == 1)
    }
}

struct UsageHTTPTests {
    @Test func failuresBackOffAndDoNotAdvanceCursors() async throws {
        var f = try SyncFixture()
        let store = try f.store()
        let hub = try UsageHub(store: store, config: f.config, key: SyncFixture.key, port: 0)
        let port = try await hub.start()
        await hub.stop()
        f.config.sync = SyncSettings(role: .client, url: "http://127.0.0.1:\(port)")
        let client = try UsageSync(store: store, config: f.config, key: SyncFixture.key)
        for _ in 0..<6 {
            do { _ = try await client.syncOnce(); Issue.record("closed hub unexpectedly answered") } catch {}
        }
        #expect(await client.retryDelay == 3600)
        #expect(await client.status == .init(.waiting, "The hub doesn't answer. Next try in 60 minutes."))
        #expect(try await store.syncState("lastContact") == nil)
        #expect(try await store.syncState("push:http://127.0.0.1:\(port)") == nil)
    }

    @Test(.timeLimit(.minutes(1))) func aTakenPortIsTriedAgainUntilItIsFree() async throws {
        let f = try SyncFixture()
        let store = try f.store()
        let other = try UsageHub(store: store, config: f.config, key: SyncFixture.key, port: 0)
        let port = try await other.start()
        let keeper = UsageHubKeeper(store: store, config: f.config, key: SyncFixture.key, port: port, firstDelay: 0.05)
        let (stream, continuation) = AsyncStream.makeStream(of: SyncStatus.self)
        await keeper.start { continuation.yield($0) }
        var statuses = stream.makeAsyncIterator()
        let first = await statuses.next()
        #expect(first?.kind == .blocked && first?.text.contains("Port \(port)") == true)
        await other.stop()
        var last = first
        while last?.kind != .working, let next = await statuses.next() { last = next }
        #expect(last == .hub)
        await keeper.stop()
        // Stopping gives the port back.
        let again = try UsageHub(store: store, config: f.config, key: SyncFixture.key, port: port)
        #expect(try await again.start() == port)
        await again.stop()
        await again.finished()
    }

    @Test func aStatusNamesWhatOnlyTheOwnerCanFix() {
        #expect(SyncStatus.client(UsageSyncError.http(401), retry: 600).kind == .blocked)
        #expect(SyncStatus.client(UsageSyncError.http(503), retry: 1200).text == "The hub answered with an error (HTTP 503). Next try in 20 minutes.")
        #expect(SyncStatus.client(URLError(.cannotConnectToHost), retry: 600) == .init(.waiting, "The hub doesn't answer. Next try in 10 minutes."))
        #expect(SyncStatus.hub(NWError.posix(.EADDRINUSE), port: 8474).kind == .blocked)
        #expect(SyncStatus.hub(NWError.posix(.ENETDOWN), port: 8474).kind == .waiting)
    }

    @Test func strictBoundedHTTPParser() throws {
        var parser = UsageHTTPParser()
        let first = Data("POST /v1/usage HTTP/1.1\r\nHost: localhost\r\nContent-Length: 2\r\nAuthorization: Bearer abc\r\n\r\n{".utf8)
        #expect(try parser.append(first) == nil)
        let request = try #require(try parser.append(Data("}".utf8)))
        #expect(request.method == "POST" && request.body == Data("{}".utf8))
        for header in ["GET / HTTP/1.0\r\nHost: x", "GET / HTTP/1.1\r\nHost: x\r\nHost: y",
                       "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: -1", "POST / HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked",
                       "POST / HTTP/1.1\r\nHost: x\r\nContent-Length: 8388609", "GET / HTTP/1.1\r\nHost : x"] {
            var candidate = UsageHTTPParser()
            #expect(throws: UsageHTTPParse.self) { try candidate.append(Data((header + "\r\n\r\n").utf8)) }
        }
        var oversized = UsageHTTPParser()
        #expect(throws: UsageHTTPParse.self) { try oversized.append(Data(repeating: 65, count: UsageHTTPParser.maxHeaders + 1)) }
    }

    @Test func realHubPushPullNoEchoHealthAndAuthentication() async throws {
        var hubFixture = try SyncFixture(), clientFixture = try SyncFixture()
        hubFixture.config.sync = SyncSettings(role: .hub, name: "Mac mini")
        let hubStore = try hubFixture.store(), clientStore = try clientFixture.store()
        try await hubStore.seedSyncTestToken(5)
        try await clientStore.seedSyncTestToken(11)
        let old = SyncFixture.now.addingTimeInterval(-60 * 86400)
        try await clientStore.record([HistorySample(point: UsagePoint(subscriptionID: "codex-personal", at: HistorySample.slot(old), used: 0.1),
                                                    recordedAt: old, provider: .codex, scope: .personal, source: "rollouts", plan: nil, catchUp: nil)])
        // Exporting before enabling sync must not widen the first upload's 35-day limit range.
        #expect(try await clientStore.exportUsage(now: SyncFixture.now).limits.count == 1)
        let hub = try UsageHub(store: hubStore, config: hubFixture.config, key: SyncFixture.key, port: 0)
        let port = try await hub.start()
        do {
            let remote = hubFixture.bundle(id: "win-peer")
            _ = try await hubStore.importUsage(remote, config: hubFixture.config, now: SyncFixture.now)
            clientFixture.config.sync = SyncSettings(role: .client, url: "http://127.0.0.1:\(port)", name: "MacBook Pro")
            let client = try UsageSync(store: clientStore, config: clientFixture.config, key: SyncFixture.key)
            let first = try await client.syncOnce()
            #expect(first.accepted.tokens == 3)
            _ = try await client.syncOnce()
            let rows = try await clientStore.tokens(.unified, from: SyncFixture.hour, to: SyncFixture.now, granularity: .hour)
            #expect(rows.reduce(0) { $0 + $1.input } == 23)
            let machines = try await clientStore.machines(.unified, from: SyncFixture.hour, to: SyncFixture.now)
            #expect(machines.contains { $0.id == "win-peer" && $0.tokens == 12 })
            #expect(machines.contains { !$0.local && $0.name == "Mac mini" && $0.tokens == 5 })
            let clientID = try await clientStore.localMachine(name: "MacBook Pro").id
            #expect(try await hubStore.usageChanges(since: 0, only: clientID).bundles.flatMap(\.limits).isEmpty)
            #expect(try await hubStore.tokens(.unified, from: SyncFixture.hour, to: SyncFixture.now, granularity: .hour, machine: clientID).first?.input == 11)
            // A hub that starts over with an empty database gets everything again.
            try await hubStore.removePeer(clientID)
            _ = try await client.syncOnce()
            #expect(try await hubStore.tokens(.unified, from: SyncFixture.hour, to: SyncFixture.now, granularity: .hour, machine: clientID).isEmpty)
            try await hubStore.setSyncState("machine", value: "mac-replacement")
            _ = try await client.syncOnce()
            #expect(try await hubStore.tokens(.unified, from: SyncFixture.hour, to: SyncFixture.now, granularity: .hour, machine: clientID).first?.input == 11)
            var health = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/health")!)
            health.setValue("Bearer " + String(decoding: SyncFixture.key, as: UTF8.self), forHTTPHeaderField: "Authorization")
            let (_, response) = try await URLSession.shared.data(for: health)
            #expect((response as? HTTPURLResponse)?.statusCode == 200)
            health.url = URL(string: "http://127.0.0.1:\(port)/missing")!
            let (_, missing) = try await URLSession.shared.data(for: health)
            #expect((missing as? HTTPURLResponse)?.statusCode == 404)
            health.setValue("Bearer wrong", forHTTPHeaderField: "Authorization")
            let before = ContinuousClock.now
            let (_, unauthorized) = try await URLSession.shared.data(for: health)
            #expect((unauthorized as? HTTPURLResponse)?.statusCode == 401)
            #expect(ContinuousClock.now - before >= .milliseconds(900))
        } catch { await hub.stop(); throw error }
        await hub.stop()
        #expect(throws: UsageSyncError.self) { try UsageHub(store: hubStore, config: hubFixture.config, key: SyncFixture.key, host: "0.0.0.0") }
    }

    @Test func slowConnectionGetsClosed() async throws {
        let f = try SyncFixture(), store = try f.store()
        let hub = try UsageHub(store: store, config: f.config, key: SyncFixture.key, port: 0, timeout: 0.15)
        let port = try await hub.start()
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        connection.start(queue: DispatchQueue(label: "sync-test"))
        let response = await withCheckedContinuation { continuation in
            connection.send(content: Data("GET /v1/health HTTP/1.1\r\nHost:".utf8), completion: .contentProcessed { _ in })
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                continuation.resume(returning: data ?? Data())
            }
        }
        connection.cancel()
        await hub.stop()
        #expect(String(decoding: response, as: UTF8.self).contains("408 Request Timeout"))
    }
}
