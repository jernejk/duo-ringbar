import Foundation
import Testing
@testable import RingBarCore

/// PathGuard's rules in one place: personal roots only, client account folders never, in any spelling.
struct PathGuardTests {
    @Test(arguments: [".claude-client", ".claude-client-2", ".Claude-Client", ".CLAUDE-CLIENT", ".codex-client", ".Codex-Client",
                      ".CODEX-CLIENT-old", ".claude-work", ".claude-de\u{17F}\u{212A}"])
    func clientAccountFoldersAreForbiddenInAnyCase(_ name: String) {
        #expect(PathGuard.isForbiddenComponent(name))
        #expect(PathGuard.hasForbiddenComponent("/Users/someone/\(name)/usage-guard/state.json"))
    }

    @Test(arguments: [".claude", ".codex", ".t3", "claude-client", "codex-client", "notes.claude-client", ".claude_client", ".claude-plugin"])
    func personalAndLookalikeNamesAreNotForbidden(_ name: String) {
        #expect(!PathGuard.isForbiddenComponent(name))
    }

    @Test(arguments: ["", ".claude", "claude", "Users/someone/.claude", "~someone/.claude"])
    func relativeOrUnexpandablePathsAreRejected(_ raw: String) throws {
        let home = try TempHome()
        #expect(PathGuard.validate(raw, as: .claude, home: home.url) == .failure(.notAbsolute(raw)))
    }

    @Test(arguments: ["~/.claude/usage-guard", "~/.claude/..", "~", "/"])
    func onlyThePersonalRootItselfIsAllowed(_ raw: String) throws {
        let home = try TempHome()
        guard case .failure(.notAllowed) = PathGuard.validate(raw, as: .claude, home: home.url) else {
            Issue.record("\(raw) must not count as ~/.claude")
            return
        }
    }

    @Test func caseVariantsOfAClientFolderAreReportedAsForbidden() throws {
        let home = try TempHome()
        #expect(PathGuard.validate("~/.CLAUDE-CLIENT", as: .claude, home: home.url) == .failure(.forbidden("~/.CLAUDE-CLIENT")))
        #expect(PathGuard.validate("~/.Codex-Client", as: .codex, home: home.url) == .failure(.forbidden("~/.Codex-Client")))
        try FileManager.default.createDirectory(at: home.path(".CLAUDE-CLIENT"), withIntermediateDirectories: true)
        try home.symlink(".claude-work", to: home.path(".CLAUDE-CLIENT").path)
        #expect(PathGuard.validate("~/.claude-work", as: .claude, home: home.url) == .failure(.forbidden("~/.claude-work")))
    }

    @Test func clientAccountChecksSeeWrittenResolvedAndNotYetCreatedPaths() throws {
        let home = try TempHome()
        #expect(PathGuard.touchesClientAccount(home.path(".claude-client/ringbar/config.json")))
        #expect(PathGuard.touchesClientAccount(home.path(".Codex-Client/bin/codex")))
        try home.symlink("work", to: home.path(".claude-client").path)
        #expect(PathGuard.touchesClientAccount(home.path("work/not-created-yet/config.json")))
        #expect(PathGuard.touchesClientAccount(home.path("work/../.codex-client")))
        #expect(PathGuard.touchesClientAccount(URL(fileURLWithPath: home.url.path + "/.codex-client/../cfg.json")),
                "a written client folder counts even when the path leaves it again")
        #expect(PathGuard.touchesClientAccount(URL(fileURLWithPath: home.url.path + "/.Claude-Client/../x/../cfg.json")))
        #expect(PathGuard.touchesClientAccount(URL(fileURLWithPath: ".codex-client/../cfg.json")),
                "a relative URL's path is normalized, so its written spelling has to be checked separately")
        #expect(!PathGuard.touchesClientAccount(home.path("Library/Application Support/RingBar/config.json")))
        #expect(!PathGuard.touchesClientAccount(home.path(".claude/usage-guard/state.json")))
    }

    @Test func typedPathsKeepTheirSpelling() throws {
        let home = try TempHome()
        #expect(PathGuard.userFileURL("~/cfg.json", home: home.url).path == home.url.path + "/cfg.json")
        #expect(PathGuard.userFileURL("/etc/x.json", home: home.url).path == "/etc/x.json")
        #expect(PathGuard.userFileURL("rel.json", home: home.url, cwd: "/tmp/").path == "/tmp/rel.json")
        let typed = PathGuard.userFileURL(".codex-client/../cfg.json", home: home.url, cwd: home.url.path)
        #expect(typed.path == home.url.path + "/.codex-client/../cfg.json")

        let outside = try home.write("cfg.json", RingBarConfig.defaultJSON)
        let store = ConfigStore(url: typed, home: home.url)
        #expect(store.load(createIfMissing: true, lastGood: nil).errors.first?.message.contains("client account folder") == true)
        #expect(store.setMonochrome(true, expected: nil) == .failure(.clientAccount))
        #expect(try String(contentsOf: outside, encoding: .utf8) == RingBarConfig.defaultJSON)
    }

    @Test func aRelativeCodexBinaryIsNeverLaunched() throws {
        let home = try TempHome()
        let rogue = try home.write("codex", "#!/bin/sh\nexit 0\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: rogue.path)
        // A relative path that really reaches the binary from this process's working directory.
        let depth = FileManager.default.currentDirectoryPath.split(separator: "/").count
        let relative = String(repeating: "../", count: depth) + rogue.path.dropFirst()
        #expect(URL(fileURLWithPath: relative).standardizedFileURL.path == rogue.path)
        let picked = CodexAppServerClient.defaultBinary(home: home.url, configured: relative)
        #expect(picked?.path != rogue.path, "a relative codexBinary must never be launched")
    }

    @Test func aConfigInsideAClientFolderIsNeverReadCreatedOrWritten() throws {
        let home = try TempHome()
        let file = try home.write(".claude-client/ringbar.json", RingBarConfig.defaultJSON)
        let inside = ConfigStore(url: file, home: home.url)
        let loaded = inside.load(createIfMissing: true, lastGood: nil)
        #expect(loaded.usingFallback && loaded.stamp == nil)
        #expect(loaded.errors.first?.message.contains("client account folder") == true)
        #expect(loaded.config == RingBarConfig.builtInDefault)
        #expect(inside.setMonochrome(true, expected: nil) == .failure(.clientAccount))
        #expect(try String(contentsOf: file, encoding: .utf8) == RingBarConfig.defaultJSON)

        let outside = try home.write("cfg.json", RingBarConfig.defaultJSON)
        let spelled = ConfigStore(url: URL(fileURLWithPath: home.url.path + "/.codex-client/../cfg.json"), home: home.url)
        #expect(spelled.load(createIfMissing: true, lastGood: nil).errors.first?.message.contains("client account folder") == true)
        #expect(spelled.setMonochrome(true, expected: nil) == .failure(.clientAccount))
        #expect(try String(contentsOf: outside, encoding: .utf8) == RingBarConfig.defaultJSON)

        try home.symlink("work", to: home.path(".codex-client").path)
        let viaLink = ConfigStore(url: home.path("work/RingBar/config.json"), home: home.url)
        #expect(viaLink.load(createIfMissing: true, lastGood: nil).usingFallback)
        #expect(!FileManager.default.fileExists(atPath: home.path(".codex-client/RingBar").path))
    }

    @Test func aCodexBinaryInsideAClientFolderIsRejectedAndNeverPicked() throws {
        let home = try TempHome()
        let binary = try home.write(".codex-client/bin/codex", "#!/bin/sh\nexit 0\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        try home.symlink("tools", to: home.path(".codex-client/bin").path)

        let personal = try home.write(".local/bin/codex", "#!/bin/sh\nexit 0\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: personal.path)
        for configured in ["~/.codex-client/bin/codex", home.path("tools/codex").path, "~/.codex-client/../.local/bin/codex"] {
            var banked = BankedResetSettings(mode: .notify)
            banked.codexBinary = configured
            var codex = T.sub("x", provider: .codex)
            codex.bankedResets = banked
            let errors = ConfigValidator.validate(T.config([codex]), home: home.url).filter(\.isError).map(\.message)
            #expect(errors.contains { $0.contains("codexBinary") && $0.contains("client account") }, "\(configured)")
            let picked = CodexAppServerClient.defaultBinary(home: home.url, configured: configured)
            #expect(picked.map { PathGuard.touchesClientAccount($0) } != true, "\(configured) must never be launched")
        }
    }

    @Test func aPersonalCodexBinaryIsStillAccepted() throws {
        let home = try TempHome()
        let binary = try home.write(".local/bin/codex", "#!/bin/sh\nexit 0\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        var banked = BankedResetSettings(mode: .notify)
        banked.codexBinary = "~/.local/bin/codex"
        var codex = T.sub("x", provider: .codex)
        codex.bankedResets = banked
        #expect(ConfigValidator.validate(T.config([codex]), home: home.url).filter(\.isError).isEmpty)
        #expect(CodexAppServerClient.defaultBinary(home: home.url, configured: "~/.local/bin/codex")?.path == binary.path)
    }

    @Test func sourcesRefuseAClaudeRootThatIsAnAliasOfAClientFolder() async throws {
        let home = try TempHome()
        try home.write(".claude-client/usage-guard/state.json",
                       #"{"claude":{"seven_day":{"pct":8.0,"resets_at":1794095999.9},"observed_at":1793536988.7}}"#)
        try FileManager.default.removeItem(at: home.path(".claude"))
        try home.symlink(".claude", to: home.path(".claude-client").path)
        let env = RingBarEnvironment(home: home.url, clock: { Date(timeIntervalSince1970: 1793537000) })
        let sub = SubscriptionConfig(id: "c", provider: .claude, label: "C", color: "#D97757", sources: ["usage-guard"])
        let snapshot = await ProviderFactory.make(sub, config: T.config([sub]), env: env).fetch()
        #expect(snapshot.usedFraction == nil && snapshot.error?.contains("not the personal ~/.claude") == true)
        if case .reading = await UsageGuardSource(lane: .claude, home: home.url).read(now: Date(timeIntervalSince1970: 1793537000)) {
            Issue.record("~/.claude pointing at a client folder must not be read")
        }
    }
}
