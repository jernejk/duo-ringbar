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

    @Test func aDeletedFileIsRecreatedOnReloadWithTheDefaults() throws {
        let home = try TempHome()
        let store = ConfigStore(url: home.path("RingBar/config.json"), home: home.url)
        _ = store.load(createIfMissing: true, lastGood: nil)
        try FileManager.default.removeItem(at: store.url)
        let reloaded = store.load(createIfMissing: true, lastGood: nil)
        #expect(!reloaded.usingFallback && reloaded.config == RingBarConfig.builtInDefault)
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
          { "id": "codex", "provider": "codex", "label": "Codex", "color": "#10A37F", "sources": ["rollouts", "usage-guard", "app-server"] },
          { "id": "copilot", "provider": "copilot", "label": "Copilot", "color": "#8957E5", "sources": ["usage-guard", "copilot-api"] },
          { "id": "grok", "provider": "grok", "label": "Grok", "color": "#B4B4B8", "sources": ["grok-billing"] } ] } ] }
        """
        let (loaded, home) = try load(json)
        #expect(!loaded.usingFallback && loaded.errors.isEmpty)
        #expect(loaded.config.rings[0].orderedSubscriptions.map(\.id) == ["claude", "codex", "copilot", "grok"])
        let skipped = loaded.issues.filter { $0.message.contains("so it is skipped") }.map(\.message)
        #expect(skipped.count == 3)

        let rollout = #"{"timestamp":"2026-11-01T12:00:00.000Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":44,"window_minutes":10080,"resets_at":1793892648},"plan_type":"prolite"}}}"#
        try home.write(".codex/sessions/2026/11/01/rollout-a.jsonl", rollout + "\n")
        let env = RingBarEnvironment(home: home.url, clock: { Date(timeIntervalSince1970: 1793538000) })
        let codex = loaded.config.rings[0].orderedSubscriptions[1]
        let snapshot = await ProviderFactory.make(codex, config: loaded.config, env: env).fetch()
        #expect(snapshot.usedFraction == 0.44 && snapshot.source == "Codex rollouts")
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
        #expect(ConfigStore(url: home.path("none.json"), home: home.url).setMonochrome(true, expected: nil) == .failure(.unreadable))
    }
}
