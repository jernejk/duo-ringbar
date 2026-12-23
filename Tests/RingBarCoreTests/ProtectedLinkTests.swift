import Foundation
import Synchronization
import Testing
@testable import RingBarCore

/// None of these drives exists, and neither do the protected folders in the temporary home. That the links are still found
/// shows that RingBar reads them without going where they lead.
struct ProtectedLinkTests {
    let now = T.date(2026, 12, 23, 9, 30)
    let drive = "/Volumes/ringbar-tests-no-such-drive"

    private func first(_ home: TempHome, _ folders: [String] = [".claude"]) -> ProtectedLink? {
        ProtectedLink.first(in: folders, home: home.url)
    }

    // MARK: The commands

    @Test func aSkillOnAnotherDriveKeepsClaudeCodeFromStarting() async throws {
        let home = try TempHome()
        try home.write(".claude/skills/notes/SKILL.md", "here")
        try home.symlink(".claude/skills/arcade", to: drive + "/arcade")
        let calls = Mutex(0)
        let source = ClaudeUsageSource(binary: home.path("claude"), home: home.url) { _, _, _, _, _ in
            calls.withLock { $0 += 1 }
            return ClaudeUsageTests.reply()
        }
        #expect(await source.read(now: now) == .unavailable(
            "not started, because ~/.claude/skills/arcade leads to the drive “ringbar-tests-no-such-drive” and macOS would ask for access in RingBar’s name"))
        #expect(calls.withLock { $0 } == 0)

        // Looking again costs nothing, so no back-off keeps the command away once a copy has taken the link's place.
        try FileManager.default.removeItem(at: home.path(".claude/skills/arcade"))
        try home.write(".claude/skills/arcade/SKILL.md", "a copy")
        guard case .reading = await source.read(now: now.addingTimeInterval(300)) else {
            Issue.record("the command should have been started")
            return
        }
        #expect(calls.withLock { $0 } == 1)
    }

    @Test func aReadingFromBeforeTheLinkIsKept() async throws {
        let home = try TempHome()
        let source = ClaudeUsageSource(binary: home.path("claude"), home: home.url) { _, _, _, _, _ in ClaudeUsageTests.reply() }
        guard case .reading(let before) = await source.read(now: now) else { Issue.record("no first reading"); return }
        try home.write(".claude/skills/notes/SKILL.md", "here")
        try home.symlink(".claude/skills/arcade", to: drive)
        guard case .reading(let after) = await source.read(now: now.addingTimeInterval(1_000)) else { Issue.record("the reading was lost"); return }
        #expect(after.observedAt == before.observedAt && after.note?.contains("not started") == true)
    }

    @Test func theOtherCommandsThatReadSkillsHoldBackToo() async throws {
        let home = try TempHome()
        try home.symlink(".agents", to: drive)
        let calls = Mutex(0)
        let agy = AgySource(binary: home.path("agy"), home: home.url) { _, _, _, _, _ in
            calls.withLock { $0 += 1 }
            return Data()
        }
        let grok = try script(home, "echo \"$1\" >> \"$HOME/ran\"")
        for outcome in [await agy.read(now: now), await GrokBillingSource(grok: grok, home: home.url).read(now: now)] {
            guard case .unavailable(let reason) = outcome else { Issue.record("\(outcome)"); continue }
            #expect(reason.hasPrefix("not started, because ~/.agents leads to the drive"))
        }
        #expect(calls.withLock { $0 } == 0 && FileStat.lstat(home.path("ran").path) == nil)
    }

    @Test func aLinkThatAppearsBetweenTwoCallsStopsTheSecond() async throws {
        let agyHome = try TempHome()
        let calls = Mutex<[[String]]>([])
        let link = agyHome.path(".agents").path
        let agy = AgySource(binary: agyHome.path("agy"), home: agyHome.url) { [drive] _, arguments, _, _, _ in
            calls.withLock { $0.append(arguments) }
            try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: drive)
            return Data("1.6.2".utf8)
        }
        guard case .unavailable(let reason) = await agy.read(now: now) else { Issue.record("agy went on"); return }
        #expect(reason.hasPrefix(ProtectedLink.opening) && calls.withLock { $0 } == [["--version"]])

        // Grok's fallbacks, after a failure and after a reply that can't be read.
        for ending in ["exit 1", "echo '{}'"] {
            let home = try TempHome()
            let grok = try script(home, "echo \"$1\" >> \"$HOME/ran\"\nln -s \(drive) \"$HOME/.agents\"\n\(ending)")
            guard case .unavailable(let reason) = await GrokBillingSource(grok: grok, home: home.url).read(now: now) else {
                Issue.record("grok went on after \(ending)")
                continue
            }
            #expect(reason.hasPrefix(ProtectedLink.opening), "\(ending)")
            #expect(try String(contentsOf: home.path("ran"), encoding: .utf8) == "usage\n", "\(ending)")
        }
    }

    private func script(_ home: TempHome, _ body: String) throws -> URL {
        let file = try home.write("grok", "#!/bin/sh\n\(body)\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file
    }

    @Test(arguments: [(ProviderKind.antigravity, "agy"), (.claude, "claude-cli")])
    func theDiagnosisSaysWhatToDo(_ provider: ProviderKind, _ source: String) throws {
        let reason = ProtectedLink(link: "~/.agents", reason: ProtectedLink.asks("Documents")).description
        var snapshot = UsageSnapshot(usedFraction: nil, window: nil, source: source, observedAt: nil, fetchedAt: now, plan: nil)
        snapshot.sourceIssues = [SourceIssue(sourceID: source, label: "The command", kind: .unavailable, reason: reason)]
        let diagnosis = try #require(Diagnoser.diagnose(provider: provider, sources: [source], snapshot: snapshot, unknownReason: reason,
                                                        maxAgeMinutes: 60, now: now))
        #expect(diagnosis.cause == "The command was \(reason)")
        #expect(diagnosis.steps.first?.hasPrefix("Put a copy in place of the link.") == true)
    }

    // MARK: The way there

    @Test func linksAreFollowedThroughOtherFolders() throws {
        let home = try TempHome()
        // The skill folder is a link to a folder in the home folder, and the file in there is the link that leads away.
        try home.write("library/skills/images/notes.txt", "here")
        try home.symlink("library/skills/images/SKILL.md", to: "../../../elsewhere/SKILL.md")
        try home.symlink("elsewhere", to: drive)
        try home.symlink(".claude/skills", to: "../library/skills")
        #expect(first(home)?.link == "~/.claude/skills/images/SKILL.md")
    }

    @Test func foldersOutsideTheHomeFolderAreLookedThrough() throws {
        let home = try TempHome(), shared = try TempHome()
        try shared.write("skills/notes/notes.txt", "here")
        try home.symlink(".claude/skills", to: shared.path("skills").path)
        #expect(first(home) == nil)
        try shared.symlink("skills/notes/SKILL.md", to: drive)
        #expect(first(home)?.link == "~/.claude/skills/notes/SKILL.md")
    }

    @Test func linksCountAsDeepAsTheCommandsLook() throws {
        let home = try TempHome()
        try home.write(".claude/skills/images/examples/more/notes.txt", "here")
        try home.symlink(".claude/skills/images/examples/more/far", to: drive)
        #expect(first(home) == nil)
        try home.symlink(".claude/skills/images/examples/near", to: drive)
        #expect(first(home)?.link == "~/.claude/skills/images/examples/near")
        // A way round through a deeper folder must not hide the direct one.
        try home.symlink(".claude/agents", to: "skills/images")
        #expect(first(home)?.link == "~/.claude/agents/examples/near")
    }

    @Test func dataFoldersAreNotLookedThrough() throws {
        let home = try TempHome()
        try home.write(".claude/projects/p/session.jsonl", "{}")
        try home.symlink(".claude/projects/p/old", to: drive)
        #expect(first(home) == nil)
        // The command does open the folder itself.
        try home.symlink(".claude/sessions", to: drive)
        #expect(first(home)?.link == "~/.claude/sessions")
    }

    @Test func aLinkBackToTheAccountFolderMakesItsDataFoldersCount() throws {
        let home = try TempHome()
        try home.write(".claude/projects/notes.txt", "here")
        try home.symlink(".claude/projects/SKILL.md", to: drive)
        #expect(first(home) == nil)
        // Now `projects` is a skill as well.
        try home.symlink(".claude/skills", to: ".")
        #expect(first(home)?.link == "~/.claude/skills/projects/SKILL.md")
    }

    // MARK: Where it leads

    @Test(arguments: [("Desktop", "the Desktop"), ("Documents", "Documents"), ("Downloads", "Downloads"), ("documents", "Documents"),
                      ("Library/Mobile Documents/com~apple~CloudDocs", "iCloud Drive"), ("Library/CloudStorage/Box", "a cloud drive"),
                      ("Library/Containers/com.example.app", "another app’s files"),
                      ("Library/Group Containers/group.example", "another app’s files")])
    func foldersMacOSProtectsCount(_ folder: String, _ name: String) throws {
        let expected = ProtectedLink(link: "~/.claude/commands", reason: ProtectedLink.asks(name))
        let real = { (home: TempHome) in "/private" + home.url.path }   // the temporary folder is behind the link /var
        // The spellings of one place: as it is, by the data volume's own path, in other letters, and from a neighbour.
        let spellings: [(TempHome) -> String] = [
            { $0.path(folder + "/commands").path },
            { "/System/Volumes/Data" + real($0) + "/\(folder)/commands" },
            { "/system/volumes/data" + real($0).uppercased() + "/\(folder)" },
            { _ in "../.claude/.././\(folder)//commands" },
            // An accent right after the slash, which makes the two one character.
            { _ in "../\(folder)/\u{0301}commands" },
            // Letters the file system takes for others: the ligature st, the old long s and the Kelvin sign.
            { _ in "../" + folder.replacing("St", with: "\u{FB06}").replacing("s", with: "\u{17F}").replacing("k", with: "\u{212A}") },
        ]
        for (index, spelling) in spellings.enumerated() {
            let home = try TempHome()
            try home.symlink(".claude/commands", to: spelling(home))
            #expect(first(home) == expected, "spelling \(index)")
        }
    }

    @Test func aLinkIntoAClientFolderIsRefusedWithoutLooking() throws {
        let home = try TempHome()
        try home.symlink(".codex-client/skills", to: drive)
        for folder in [home.path(".codex-client").path, "../.claude-de\u{17F}k"] {
            try home.symlink(".claude/client", to: folder)
            #expect(first(home) == ProtectedLink(link: "~/.claude/client", reason: ProtectedLink.client))
            try FileManager.default.removeItem(at: home.path(".claude/client"))
        }
    }

    /// `/.vol/<drive>/<number>` opens a folder without naming it.
    @Test func aFolderGivenByItsNumberIsRefused() throws {
        let home = try TempHome()
        try home.write("Documents/notes.txt", "here")
        let documents = try #require(FileStat.lstat(home.path("Documents").path))
        let numbered = "/.vol/\(documents.device)/\(documents.inode)"
        #expect(FileStat.lstat(numbered) == documents)
        try home.symlink(".claude/skills", to: numbered)
        #expect(first(home) == ProtectedLink(link: "~/.claude/skills", reason: ProtectedLink.number))
    }

    @Test func aTargetThatIsNotTextIsStillCompared() throws {
        let home = try TempHome()
        let target = "../Documents/x".utf8CString.dropLast() + [-1, 0]
        try #require(Darwin.symlink(Array(target), home.path(".claude/commands").path) == 0)
        #expect(first(home) == ProtectedLink(link: "~/.claude/commands", reason: ProtectedLink.asks("Documents")))
    }

    @Test func ordinaryLinksAreNoReasonToStop() throws {
        let home = try TempHome()
        try home.write("tools/skills/cell/SKILL.md", "here")
        try home.write("Documentation/style.md", "here")
        try home.symlink("tools/skills/cell/round", to: "..")
        try home.symlink(".claude/skills", to: home.path("tools/skills").path)
        try home.symlink(".claude/CLAUDE.md", to: "../Documentation/style.md")   // not Documents
        try home.symlink(".claude/gone", to: home.path("nothing/here").path)
        try home.symlink(".claude/loop", to: "loop")
        try home.symlink(".claude/system", to: "/usr/share")
        #expect(first(home) == nil)
        #expect(first(home, [".gemini", ".agents", ".claude/skills"]) == nil)
    }

    @Test func aHomeFolderOnAnotherDriveIsNoReasonToStop() throws {
        let home = try TempHome()
        try home.symlink("moved", to: drive + "/home")
        #expect(ProtectedLink.first(in: [".claude"], home: home.path("moved")) == nil)
        #expect(ProtectedLink.first(in: [".claude"], home: URL(fileURLWithPath: drive + "/home", isDirectory: true)) == nil)
    }

    @Test func aLinkedAccountFolderIsRefusedBeforeAnythingFollowsIt() async throws {
        let home = try TempHome()
        try FileManager.default.removeItem(at: home.path(".claude"))
        try home.symlink(".claude", to: "Documents/claude")
        #expect(PathGuard.validate("~/.claude", as: .claude, home: home.url) == .failure(.notAllowed("~/.claude", allowed: "~/.claude")))
        let source = ClaudeUsageSource(binary: home.path("claude"), home: home.url) { _, _, _, _, _ in
            Issue.record("the command was started")
            return Data()
        }
        guard case .unavailable = await source.read(now: now) else { Issue.record("a reading without a folder"); return }
    }

    // MARK: RingBar's own readers

    /// They never read through a link. They don't look behind it either: the answer is the same whether something is there or not.
    @Test(arguments: [".claude", ".claude/usage-guard", ".codex", ".t3", ".t3/userdata"])
    func readersStopAtTheFirstLink(_ folder: String) async throws {
        let home = try TempHome()
        try home.write(".claude/usage-guard/state.json", "{}")
        try home.write(".claude/ringbar-statusline.json", "{}")
        try home.writeT3Settings("{}")
        try home.write("Documents/notes.txt", "here")
        try FileManager.default.moveItem(at: home.path(folder), to: home.path("Documents/moved"))
        try home.symlink(folder, to: "/" + home.path("Documents/moved").path)
        func answers() async -> [SourceOutcome] {
            [await UsageGuardSource(lane: .claude, home: home.url).read(now: now), await StatuslineSource(home: home.url).read(now: now),
             await RolloutSource(codexHome: home.path(".codex"), maxAge: 3_600).read(now: now),
             await T3LogSource(instance: "claudeAgent", home: home.url, maxAge: 3_600).read(now: now)]
        }
        let there = await answers()
        try FileManager.default.removeItem(at: home.path("Documents/moved"))
        let gone = await answers()
        #expect(there == gone)
    }
}
