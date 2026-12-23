import Darwin
import Foundation
import Testing
@testable import RingBarCore

/// Loading and writing the config file: what a user sees for each way the file can be missing or wrong.
struct ConfigIOTests {
    static let minimal = ##"{ "rings": [ { "id": "p", "subscriptions": [ { "id": "c", "provider": "fixture", "label": "C", "color": "#D97757" } ] } ] }"##

    func load(_ text: String, lastGood: RingBarConfig? = nil) throws -> (LoadedConfig, TempHome) {
        let home = try TempHome()
        let file = try home.write("cfg.json", text)
        return (ConfigStore(url: file, home: home.url).load(createIfMissing: false, lastGood: lastGood), home)
    }

    func firstError(_ text: String) throws -> String {
        try #require(try load(text).0.errors.first?.message)
    }

    @Test func aMissingFileWithoutCreationUsesDefaultsAndWritesNothing() throws {
        let home = try TempHome()
        let url = home.path("Library/Application Support/RingBar/config.json")
        let loaded = ConfigStore(url: url, home: home.url).load(createIfMissing: false, lastGood: nil)
        #expect(loaded.usingFallback && loaded.errors.isEmpty && loaded.stamp == nil)
        #expect(loaded.issues.first?.message.hasPrefix("no config file at") == true)
        #expect(loaded.config == RingBarConfig.builtInDefault)
        #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
    }

    @Test func aFileThatDisappearsKeepsTheLastGoodConfig() throws {
        let home = try TempHome()
        let store = ConfigStore(url: home.path("RingBar/config.json"), home: home.url)
        var custom = RingBarConfig.builtInDefault
        custom.rings[0].label = "Mine"
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(custom).write(to: store.url)
        let first = store.load(createIfMissing: true, lastGood: nil)
        #expect(!first.usingFallback && first.config == custom)

        try FileManager.default.removeItem(at: store.url)
        for create in [true, false] {
            let reloaded = store.load(createIfMissing: create, lastGood: first.config)
            #expect(reloaded.usingFallback && reloaded.config == custom && reloaded.stamp == nil)
            #expect(reloaded.errors.first?.message.hasPrefix("no config file at ") == true)
            #expect(reloaded.errors.first?.message.hasSuffix("using the last good config") == true)
        }
        #expect(!FileManager.default.fileExists(atPath: store.url.path))
        #expect(store.setMonochrome(true, expected: first.stamp) == .failure(.missing))

        let firstRun = store.load(createIfMissing: true, lastGood: nil)
        #expect(!firstRun.usingFallback && firstRun.config == RingBarConfig.builtInDefault)
        #expect(try String(contentsOf: store.url, encoding: .utf8) == RingBarConfig.defaultJSON)
    }

    @Test func anEmptyFileSaysSo() throws {
        let (loaded, _) = try load("")
        #expect(loaded.usingFallback && loaded.config == RingBarConfig.builtInDefault)
        #expect(loaded.errors.first?.message == "cfg.json: not valid JSON (the file is empty or ends early); using built-in defaults")
    }

    @Test func aSyntaxErrorPointsAtTheLine() throws {
        let message = try firstError("{\n  \"rings\": [\n    { \"id\": \"p\" \"subscriptions\": [] }\n  ]\n}\n")
        #expect(message.hasPrefix("cfg.json: not valid JSON (unexpected character"))
        #expect(message.contains("line 3"))
    }

    @Test func anUnknownChoiceListsTheValidOnes() throws {
        let provider = try firstError(Self.minimal.replacingOccurrences(of: "\"fixture\"", with: "\"gemini\""))
        #expect(provider.contains("rings[0].subscriptions[0].provider must be one of claude, codex, copilot"))
        let layout = try firstError(Self.minimal.replacingOccurrences(of: "{ \"rings\"", with: "{ \"layout\": \"stacked\", \"rings\""))
        #expect(layout.contains("layout must be one of combined, separate"))
    }

    @Test func typeErrorsNameTheExpectedType() throws {
        let number = try firstError(Self.minimal.replacingOccurrences(of: "{ \"rings\"", with: "{ \"refreshSeconds\": \"300\", \"rings\""))
        #expect(number.contains("refreshSeconds should be a number"))
        let flag = try firstError(Self.minimal.replacingOccurrences(of: "{ \"rings\"", with: "{ \"monochrome\": \"yes\", \"rings\""))
        #expect(flag.contains("monochrome should be true or false"))
        let list = try firstError(#"{ "rings": { "id": "p" } }"#)
        #expect(list.contains("rings should be a list"))
        let null = try firstError(#"{ "rings": null }"#)
        #expect(null.contains("rings should be a list, not null"))
        let object = try firstError("[]")
        #expect(object.contains("the file should be an object"))
    }

    @Test func missingKeysNameTheirPlace() throws {
        #expect(try firstError("{}").contains("missing \"rings\""))
        let noLabel = try firstError(##"{ "rings": [ { "id": "p", "subscriptions": [ { "id": "c", "provider": "fixture", "color": "#D97757" } ] } ] }"##)
        #expect(noLabel.contains("missing \"label\" in rings[0].subscriptions[0]"))
    }

    @Test func aByteOrderMarkAndTrailingCommasAreTolerated() throws {
        let (bom, _) = try load("\u{FEFF}" + Self.minimal)
        #expect(!bom.usingFallback)
        let (commas, _) = try load(##"{ "rings": [ { "id": "p", "subscriptions": [ { "id": "c", "provider": "fixture", "label": "C", "color": "#D97757", }, ], }, ], }"##)
        #expect(!commas.usingFallback)
    }

    @Test func aDirectoryOrAnUnreadableFileFallsBackWithAReason() throws {
        let home = try TempHome()
        try FileManager.default.createDirectory(at: home.path("dir.json"), withIntermediateDirectories: true)
        let dir = ConfigStore(url: home.path("dir.json"), home: home.url).load(createIfMissing: true, lastGood: nil)
        #expect(dir.usingFallback && dir.errors.first?.message.contains("is not a regular file") == true)

        let locked = try home.write("locked.json", RingBarConfig.defaultJSON)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: locked.path) }
        let unreadable = ConfigStore(url: locked, home: home.url).load(createIfMissing: true, lastGood: nil)
        #expect(unreadable.usingFallback && unreadable.errors.first?.message.contains("could not be read") == true)
    }

    @Test func validationErrorsKeepTheLastGoodConfig() throws {
        var good = RingBarConfig.builtInDefault
        good.rings[0].label = "Last good"
        let broken = RingBarConfig.defaultJSON.replacingOccurrences(of: "\"refreshSeconds\": 300", with: "\"refreshSeconds\": 5")
        let (loaded, _) = try load(broken, lastGood: good)
        #expect(loaded.usingFallback && loaded.config == good && loaded.stamp != nil)
        #expect(loaded.errors.contains { $0.message.contains("refreshSeconds") })
        #expect(loaded.issues.last == .warning("using the last good config"))
    }

    @Test func aConfigFromAnotherBuildKeepsItsRingsAndSkipsUnknownSources() async throws {
        let json = """
        { "version": 1, "rings": [ { "id": "personal", "label": "Personal", "subscriptions": [
          { "id": "claude", "provider": "claude", "label": "Claude", "color": "#D97757", "sources": ["usage-guard", "t3-logs"] },
          { "id": "codex", "provider": "codex", "label": "Codex", "color": "#10A37F", "sources": ["rollouts", "usage-guard", "app-server", "future-source"] },
          { "id": "copilot", "provider": "copilot", "label": "Copilot", "color": "#8957E5", "sources": ["usage-guard", "copilot-api"] },
          { "id": "grok", "provider": "grok", "label": "Grok", "color": "#B4B4B8", "sources": ["grok-billing"] } ] } ] }
        """
        let (loaded, home) = try load(json)
        #expect(!loaded.usingFallback && loaded.errors.isEmpty)
        #expect(loaded.config.rings[0].orderedSubscriptions.map(\.id) == ["claude", "codex", "copilot", "grok"])
        let skipped = loaded.issues.filter { $0.message.contains("so it is skipped") }.map(\.message)
        #expect(skipped.count == 1 && skipped[0].contains("future-source"))

        let rollout = #"{"timestamp":"2026-11-01T12:00:00.000Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":44,"window_minutes":10080,"resets_at":1793892648},"plan_type":"prolite"}}}"#
        try home.write(".codex/sessions/2026/11/01/rollout-a.jsonl", rollout + "\n")
        let env = RingBarEnvironment(home: home.url, clock: { Date(timeIntervalSince1970: 1793538000) })
        var codex = loaded.config.rings[0].orderedSubscriptions[1]
        codex.sources = ["rollouts"]
        let snapshot = await ProviderFactory.make(codex, config: loaded.config, env: env).fetch()
        #expect(snapshot.usedFraction == 0.44 && snapshot.source == "Codex rollouts")
    }

    @Test func misspeltKeysAreReportedAndTheRestIsUsed() throws {
        let text = RingBarConfig.defaultJSON
            .replacingOccurrences(of: "\"monochrome\": false", with: "\"monochorme\": true")
            .replacingOccurrences(of: "\"label\": \"Codex · ChatGPT Pro 100\"", with: "\"label\": \"Codex · ChatGPT Pro 100\", \"colour\": \"#000000\"")
            .replacingOccurrences(of: "\"yellowAt\": 1.0", with: "\"yelowAt\": 1.0")
        let (loaded, _) = try load(text)
        #expect(!loaded.usingFallback && loaded.errors.isEmpty && loaded.config.monochrome == false)
        let warnings = loaded.issues.filter { !$0.isError }.map(\.message)
        #expect(warnings == [
            "unknown key \"monochorme\" is ignored; check its spelling",
            "unknown key \"pace.yelowAt\" is ignored; check its spelling",
            "unknown key \"rings[0].subscriptions[1].colour\" is ignored; check its spelling",
        ])
    }

    @Test func commentKeysAreLeftAlone() throws {
        let (loaded, _) = try load(Self.minimal.replacingOccurrences(of: "{ \"rings\"", with: "{ \"_note\": \"mine\", \"$schema\": \"x\", \"rings\""))
        #expect(loaded.issues.isEmpty)
    }

    @Test func theKnownKeysMatchWhatTheConfigTypesWrite() throws {
        var banked = BankedResetSettings(mode: .notify)
        banked.codexBinary = "/opt/homebrew/bin/codex"
        let fixture = FixtureSettings(used: 0.1, elapsed: 0.1, windowDays: 7, ageMinutes: 1, unknownReason: "r", plan: "p",
                                      unlimited: false, source: "s")
        let sub = SubscriptionConfig(id: "a", provider: .codex, label: "A", color: "#000000", position: 0, configDir: "~/.claude",
                                     codexHome: "~/.codex", resetFallback: "SUN 10:00 UTC", sources: ["rollouts"], t3Instance: "x",
                                     fixture: fixture, bankedResets: banked, monthlyPrice: 100, currency: "USD", pinned: true,
                                     antigravity: AntigravitySettings(binary: "/opt/homebrew/bin/agy"), copilotOrgPool: false)
        let data = try JSONEncoder().encode(RingBarConfig(rings: [RingConfig(id: "r", label: "R", subscriptions: [sub])],
                                                          history: HistorySettings(path: "/tmp/h.sqlite"), sync: SyncSettings(role: .hub)))
        #expect(ConfigKeys.unknown(in: data).isEmpty)

        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let ring = try #require((root["rings"] as? [[String: Any]])?.first)
        let subscription = try #require((ring["subscriptions"] as? [[String: Any]])?.first)
        func keys(_ value: Any?) -> Set<String> { Set((value as? [String: Any])?.keys.map { $0 } ?? []) }
        #expect(Set(root.keys) == ConfigKeys.root.keys)
        #expect(Set(ring.keys) == ConfigKeys.ring.keys)
        #expect(Set(subscription.keys) == ConfigKeys.subscription.keys)
        #expect(keys(root["pace"]) == ConfigKeys.pace.keys && keys(root["icon"]) == ConfigKeys.icon.keys)
        #expect(keys(root["celebrations"]) == ConfigKeys.celebrations.keys && keys(root["history"]) == ConfigKeys.history.keys)
        #expect(keys(subscription["bankedResets"]) == ConfigKeys.bankedResets.keys)
        #expect(keys(subscription["fixture"]) == ConfigKeys.fixture.keys)
    }

    @Test func theShippedConfigsHaveNoUnknownKeys() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        #expect(ConfigKeys.unknown(in: try Data(contentsOf: repo.appendingPathComponent("config.example.json"))).isEmpty)
        #expect(ConfigKeys.unknown(in: Data(RingBarConfig.defaultJSON.utf8)).isEmpty)
    }

    @Test func theFiveSubscriptionPersonalConfigLoadsWithoutIssues() throws {
        let home = try TempHome()
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let loaded = ConfigStore(url: repo.appendingPathComponent("docs/config.jk-5.json"), home: home.url)
            .load(createIfMissing: false, lastGood: nil)
        #expect(!loaded.usingFallback && loaded.issues.isEmpty)
        let ring = try #require(loaded.config.enabledRings.first)
        #expect(loaded.config.enabledRings.count == 1 && ring.scope == .personal)
        #expect(ring.orderedSubscriptions.map(\.provider) == [.claude, .codex, .copilot, .grok, .antigravity])
        #expect(ring.orderedSubscriptions.map(\.monthlyPrice) == [200, 100, nil, nil, nil])
        #expect(ring.orderedSubscriptions[1].bankedResets?.mode == .off)
        #expect(ring.orderedSubscriptions[4].effectiveSources == ["agy"])
    }

    @Test func theMonochromeToggleRefusesAFileWithErrors() throws {
        let home = try TempHome()
        let broken = RingBarConfig.defaultJSON.replacingOccurrences(of: "\"refreshSeconds\": 300", with: "\"refreshSeconds\": 5")
        let file = try home.write("cfg.json", broken)
        let store = ConfigStore(url: file, home: home.url)
        let loaded = store.load(createIfMissing: false, lastGood: nil)
        #expect(loaded.usingFallback)
        #expect(store.setMonochrome(true, expected: loaded.stamp) == .failure(.invalid))
        #expect(try String(contentsOf: file, encoding: .utf8) == broken)
    }

    @Test func theMonochromeToggleAddsTheKeyWhenItIsMissing() throws {
        let home = try TempHome()
        let file = try home.write("cfg.json", Self.minimal)
        let store = ConfigStore(url: file, home: home.url)
        let loaded = store.load(createIfMissing: false, lastGood: nil)
        guard case .success(let stamp) = store.setMonochrome(true, expected: loaded.stamp) else {
            Issue.record("expected the toggle to add the key")
            return
        }
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text == "{\n  \"monochrome\": true," + Self.minimal.dropFirst())
        let reloaded = store.load(createIfMissing: false, lastGood: nil)
        #expect(reloaded.config.monochrome && reloaded.stamp == stamp)
        #expect(store.setMonochrome(false, expected: stamp) != .failure(.changedOnDisk))
        #expect(store.load(createIfMissing: false, lastGood: nil).config.monochrome == false)
    }

    @Test func theMonochromeToggleNeedsAFile() throws {
        let home = try TempHome()
        #expect(ConfigStore(url: home.path("none.json"), home: home.url).setMonochrome(true, expected: nil) == .failure(.missing))
    }
}
