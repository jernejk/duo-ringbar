import Foundation
import Testing
@testable import RingBarCore

struct ConfigTests {
    @Test func builtInDefaultIsValidAndMatchesTheBrief() throws {
        let home = try TempHome()
        let config = RingBarConfig.builtInDefault
        #expect(ConfigValidator.validate(config, home: home.url).filter(\.isError).isEmpty)
        let ring = try #require(config.rings.first)
        #expect(ring.id == "personal")
        #expect(ring.orderedSubscriptions.map(\.provider) == [.claude, .codex])
        #expect(ring.orderedSubscriptions.map(\.color) == ["#D97757", "#10A37F"])
        #expect(config.refreshSeconds == 300 && config.monochrome == false)
    }

    @Test func exampleConfigInRepoIsValid() throws {
        let home = try TempHome()
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: repo.appendingPathComponent("config.example.json"))
        let config = try JSONDecoder().decode(RingBarConfig.self, from: data)
        #expect(ConfigValidator.validate(config, home: home.url).filter(\.isError).isEmpty)
    }

    @Test func missingKeysTakeDefaults() throws {
        let json = ##"{"rings":[{"id":"a","subscriptions":[{"id":"x","provider":"fixture","label":"X","color":"#112233"}]}]}"##
        let config = try JSONDecoder().decode(RingBarConfig.self, from: Data(json.utf8))
        #expect(config.pace == PaceSettings() && config.layout == .combined && config.rings[0].enabled)
    }

    @Test func aRingHoldsUpToTwelveSubscriptionsAndTheIconDrawsAtMostFour() throws {
        let home = try TempHome()
        let subs = (0..<13).map { T.sub("s\($0)") }
        let issues = ConfigValidator.validate(T.config(subs), home: home.url)
        #expect(issues.contains { $0.isError && $0.message.contains("1–12") })
        #expect(ConfigValidator.validate(T.config(Array(subs.prefix(5))), home: home.url).filter(\.isError).isEmpty)
        #expect(ConfigValidator.validate(T.config(Array(subs.prefix(12))), home: home.url).filter(\.isError).isEmpty)
        for bad in [0, 5] {
            var config = T.config(Array(subs.prefix(5)))
            config.icon.maxSegments = bad
            #expect(ConfigValidator.validate(config, home: home.url).contains { $0.isError && $0.message.contains("icon.maxSegments") })
        }
    }

    @Test func duplicateIdsAndPositions() throws {
        let home = try TempHome()
        var a = T.sub("a"), b = T.sub("a")
        a.position = 0
        b.position = 0
        let messages = ConfigValidator.validate(T.config([a, b]), home: home.url).map(\.message)
        #expect(messages.contains { $0.contains("duplicate subscription id") })
        #expect(messages.contains { $0.contains("duplicate subscription positions") })
    }

    @Test func numericRanges() throws {
        let home = try TempHome()
        var c = T.config([T.sub()])
        c.pace.orangeAt = 0.9
        c.refreshSeconds = 5
        c.staleAfterMinutes = 800
        c.icon.gapDegrees = .nan
        let messages = ConfigValidator.validate(c, home: home.url).map(\.message)
        #expect(messages.contains { $0.contains("pace thresholds") })
        #expect(messages.contains { $0.contains("refreshSeconds") })
        #expect(messages.contains { $0.contains("freshness") })
        #expect(messages.contains { $0.contains("finite") })
    }

    @Test func deferredAndInvalidSourcesAreSkippedWithAWarning() throws {
        let home = try TempHome()
        var claude = T.sub("c", provider: .claude)
        claude.sources = ["oauth", "usage-guard"]
        var codex = T.sub("x", provider: .codex)
        codex.sources = ["t3-logs"]
        let issues = ConfigValidator.validate(T.config([claude, codex]), home: home.url)
        #expect(!issues.contains { $0.isError })
        let messages = issues.map(\.message)
        #expect(messages.contains { $0.contains("\"oauth\" is not available in this build") && $0.contains("skipped") })
        #expect(messages.contains { $0.contains("not valid for provider codex") })
        #expect(messages.contains { $0.contains("\"x\": no usable sources") })
        #expect(!messages.contains { $0.contains("\"c\": no usable sources") })
    }

    @Test func badStrings() throws {
        let home = try TempHome()
        var s = T.sub()
        s.color = "orange"
        s.resetFallback = "sometime"
        s.t3Instance = "claude Agent"
        let messages = ConfigValidator.validate(T.config([s]), home: home.url).map(\.message)
        #expect(messages.count >= 3)
    }

    @Test(arguments: ["~/.claude-client", "~/.claude-client/", "~/.claude-client-2", "~/.claude/../.claude-client", "/Volumes/Work"])
    func claudeDirsOutsideThePersonalRootAreRejected(_ dir: String) throws {
        let home = try TempHome()
        var s = T.sub("c", provider: .claude)
        s.configDir = dir
        #expect(ConfigValidator.validate(T.config([s]), home: home.url).contains { $0.isError })
    }

    @Test(arguments: ["~/.codex-client", "~/.codex-client/", "~/.codex-client/../.codex", "/tmp/codex"])
    func codexHomesOutsideThePersonalRootAreRejected(_ dir: String) throws {
        let home = try TempHome()
        var s = T.sub("x", provider: .codex)
        s.codexHome = dir
        #expect(ConfigValidator.validate(T.config([s]), home: home.url).contains { $0.isError })
    }

    @Test(arguments: ["~/.claude", "~/.claude/", "~/./.claude"])
    func personalClaudeDirIsAccepted(_ dir: String) throws {
        let home = try TempHome()
        var s = T.sub("c", provider: .claude)
        s.configDir = dir
        #expect(!ConfigValidator.validate(T.config([s]), home: home.url).contains { $0.isError })
    }

    @Test func symlinksAreCheckedOnBothSides() throws {
        let home = try TempHome()
        try home.symlink(".claude-work", to: home.path(".claude-client").path)
        try home.symlink(".codex-client-alias", to: home.path(".codex").path)
        #expect(PathGuard.validate("~/.claude-work", as: .claude, home: home.url) ==
                .failure(.forbidden("~/.claude-work")))
        #expect(PathGuard.validate("~/.codex-client-alias", as: .codex, home: home.url) ==
                .failure(.forbidden("~/.codex-client-alias")))
        try home.symlink(".codex-personal", to: home.path(".codex").path)
        if case .failure = PathGuard.validate("~/.codex-personal", as: .codex, home: home.url) {
            Issue.record("a neutral alias that resolves to ~/.codex is the personal home")
        }
        try FileManager.default.removeItem(at: home.path(".codex-client"))
        try home.symlink(".codex-client", to: home.path(".codex").path)
        #expect(PathGuard.validate("~/.codex-client", as: .codex, home: home.url) == .failure(.forbidden("~/.codex-client")))
    }

    @Test func leafFilesMustStayInsideTheirRoot() throws {
        let home = try TempHome()
        try home.write(".claude-client/usage-guard/state.json", "{}")
        try home.symlink(".claude/usage-guard/escape.json", to: home.path(".claude-client/usage-guard/state.json").path)
        #expect(!PathGuard.isInside(home.path(".claude/usage-guard/escape.json"), root: home.path(".claude")))
        try home.write(".claude/usage-guard/state.json", "{}")
        #expect(PathGuard.isInside(home.path(".claude/usage-guard/state.json"), root: home.path(".claude")))
    }

    @Test func aRedirectedClaudeRootIsRejectedByTheConfigAndLocalReaders() async throws {
        let home = try TempHome()
        let target = try TempHome()
        let root = home.path(".claude")
        let now = Date(timeIntervalSince1970: 1793538000)
        let cache = try target.write(".claude/usage-guard/state.json",
                                     #"{"claude":{"seven_day":{"pct":73},"observed_at":1793537900}}"#)
        try target.write(".claude/ringbar-statusline.json", #"{"used_percent":73,"observed_at":1793537900}"#)
        try home.writeT3Settings(#"{"providerInstances":{"claudeAgent":{"driver":"claudeAgent"}}}"#)
        let usageGuard = UsageGuardSource(lane: .claude, home: home.url)
        let statusline = StatuslineSource(home: home.url)
        let t3 = T3LogSource(instance: "claudeAgent", home: home.url, maxAge: 3600)
        _ = await t3.read(now: now)

        try FileManager.default.removeItem(at: root)
        try home.symlink(".claude", to: target.path(".claude").path)

        #expect(PathGuard.validate("~/.claude", as: .claude, home: home.url) ==
                .failure(.notAllowed("~/.claude", allowed: "~/.claude")))
        #expect(!PathGuard.isInside(cache, root: root))
        guard case .unavailable = await usageGuard.read(now: now),
              case .unavailable = await statusline.read(now: now),
              case .revoked = await t3.read(now: now) else {
            Issue.record("readers must reject a redirected personal root")
            return
        }
    }
}

struct ConfigStoreTests {
    @Test func refusesClientConfigAndBinaryPathsIncludingAliases() throws {
        let home = try TempHome()
        let client = try home.write(".codex-client/cfg.json", RingBarConfig.defaultJSON)
        try home.symlink("alias", to: client.deletingLastPathComponent().path)
        for url in [client, home.path("alias/cfg.json")] {
            let store = ConfigStore(url: url, home: home.url)
            let loaded = store.load(createIfMissing: true, lastGood: nil)
            #expect(loaded.usingFallback && !loaded.errors.isEmpty && loaded.stamp == nil)
            #expect(store.setMonochrome(true, expected: nil) == .failure(.clientAccount))
            #expect(CodexAppServerClient.defaultBinary(home: home.url, configured: url.path) == nil)
        }
        let missing = home.path(".claude-client/new.json")
        _ = ConfigStore(url: missing, home: home.url).load(createIfMissing: true, lastGood: nil)
        #expect(!FileManager.default.fileExists(atPath: missing.path))
    }

    @Test(arguments: ["claudeAgent_client", "codex_client"])
    func refusesClientT3InstancesEvenWithAPersonalBinding(_ instance: String) async throws {
        let home = try TempHome()
        var sub = T.sub(provider: .claude)
        sub.t3Instance = instance
        #expect(ConfigValidator.validate(T.config([sub]), home: home.url).contains { $0.isError })
        let source = T3LogSource(instance: instance, home: home.url, maxAge: T.week)
        guard case .revoked(let reason) = await source.read(now: Date()) else {
            Issue.record("client instance should be revoked")
            return
        }
        #expect(reason.contains("client provider instance"))
    }

    @Test func createsTheDefaultOnFirstRun() throws {
        let home = try TempHome()
        let store = ConfigStore(url: home.path("Library/Application Support/RingBar/config.json"), home: home.url)
        let loaded = store.load(createIfMissing: true, lastGood: nil)
        #expect(!loaded.usingFallback && loaded.errors.isEmpty)
        #expect(FileManager.default.fileExists(atPath: store.url.path))
        #expect(loaded.config == RingBarConfig.builtInDefault)
    }

    @Test func invalidFileFallsBackWithoutOverwriting() throws {
        let home = try TempHome()
        let file = try home.write("cfg.json", "{ not json")
        let store = ConfigStore(url: file, home: home.url)
        let loaded = store.load(createIfMissing: true, lastGood: nil)
        #expect(loaded.usingFallback && !loaded.errors.isEmpty)
        #expect(try String(contentsOf: file, encoding: .utf8) == "{ not json")
        #expect(loaded.config == RingBarConfig.builtInDefault)
    }

    @Test func monochromePatchPreservesFormatting() throws {
        let home = try TempHome()
        let file = try home.write("cfg.json", RingBarConfig.defaultJSON)
        let store = ConfigStore(url: file, home: home.url)
        let loaded = store.load(createIfMissing: false, lastGood: nil)
        let result = store.setMonochrome(true, expected: loaded.stamp)
        guard case .success = result else {
            Issue.record("expected success, got \(result)")
            return
        }
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text == RingBarConfig.defaultJSON.replacingOccurrences(of: "\"monochrome\": false", with: "\"monochrome\": true"))
    }

    @Test func monochromePatchRefusesStaleStampsAndSymlinks() throws {
        let home = try TempHome()
        let file = try home.write("cfg.json", RingBarConfig.defaultJSON)
        let store = ConfigStore(url: file, home: home.url)
        let stamp = store.load(createIfMissing: false, lastGood: nil).stamp
        try home.write("cfg.json", RingBarConfig.defaultJSON + " ")
        #expect(store.setMonochrome(true, expected: stamp) == .failure(.changedOnDisk))

        try home.symlink("link.json", to: file.path)
        let linked = ConfigStore(url: home.path("link.json"), home: home.url)
        #expect(linked.setMonochrome(true, expected: nil) == .failure(.symlink))
    }
}
