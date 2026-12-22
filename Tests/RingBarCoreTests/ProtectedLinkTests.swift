import Foundation
import Synchronization
import Testing
@testable import RingBarCore

/// None of these drives exists. That the links are still found shows that RingBar reads them without following them.
struct ProtectedLinkTests {
    let now = T.date(2026, 12, 23, 9, 30)
    let drive = "/Volumes/ringbar-tests-no-such-drive"

    private func first(_ home: TempHome, _ folders: [String] = [".claude"]) -> ProtectedLink? {
        ProtectedLink.first(in: folders, home: home.url)
    }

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

        // Looking again costs nothing, so the next poll notices that a copy has taken the link's place.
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

    @Test func linksAreFollowedThroughOtherFolders() throws {
        let home = try TempHome()
        // The skill folder is a link to a folder in the home folder, and the file in there is the link that leads away.
        try home.write("library/skills/images/notes.txt", "here")
        try home.symlink("library/skills/images/SKILL.md", to: "../../../elsewhere/SKILL.md")
        try home.symlink("elsewhere", to: drive)
        try home.symlink(".claude/skills", to: "../library/skills")
        #expect(first(home)?.link == "~/.claude/skills/images/SKILL.md")
    }

    @Test func linksCountAsDeepAsTheCommandsLook() throws {
        let home = try TempHome()
        try home.write(".claude/skills/images/examples/more/notes.txt", "here")
        try home.symlink(".claude/skills/images/examples/more/far", to: drive)
        #expect(first(home) == nil)
        try home.symlink(".claude/skills/images/examples/near", to: drive)
        #expect(first(home)?.link == "~/.claude/skills/images/examples/near")
        // A way round through a deeper folder must not hide the direct one.
        try FileManager.default.removeItem(at: home.path(".claude/skills/images/examples/near"))
        try home.symlink(".claude/agents", to: "../.claude/skills/images")
        try home.symlink(".claude/skills/images/examples/near", to: drive)
        #expect(first(home) != nil)
    }

    @Test(arguments: [("Desktop", "the Desktop"), ("Documents", "Documents"), ("Downloads", "Downloads"), ("documents", "Documents"),
                      ("Library/Mobile Documents/com~apple~CloudDocs", "iCloud Drive"), ("Library/CloudStorage/Box", "a cloud drive"),
                      ("Library/Containers/com.example.app", "another app’s files"),
                      ("Library/Group Containers/group.example", "another app’s files")])
    func foldersMacOSProtectsCount(_ folder: String, _ name: String) throws {
        let home = try TempHome()
        try home.symlink(".claude/commands", to: home.path(folder + "/commands").path)
        #expect(first(home) == ProtectedLink(link: "~/.claude/commands", place: name))
    }

    @Test func ordinaryLinksAreNoReasonToStop() throws {
        let home = try TempHome()
        try home.write("tools/skills/cell/SKILL.md", "here")
        try home.write("Documentation/style.md", "here")
        try home.symlink(".claude/skills", to: home.path("tools/skills").path)
        try home.symlink(".claude/CLAUDE.md", to: "../Documentation/style.md")   // not Documents
        try home.symlink(".claude/gone", to: home.path("nothing/here").path)
        try home.symlink(".claude/loop", to: "loop")
        try home.symlink(".claude/round", to: "..")
        try home.symlink(".claude/system", to: "/usr/share")
        #expect(first(home) == nil)
        #expect(first(home, [".gemini", ".agents", ".claude/skills"]) == nil)
    }

    @Test func clientFoldersAreNeverLookedInto() throws {
        let home = try TempHome()
        try home.symlink(".codex-client/skills", to: drive)
        try home.symlink(".claude/client", to: home.path(".codex-client").path)
        #expect(first(home) == nil)
    }

    @Test func theOtherCommandsThatReadSkillsHoldBackToo() async throws {
        let home = try TempHome()
        try home.symlink(".agents", to: drive)
        let calls = Mutex(0)
        let agy = AgySource(binary: home.path("agy"), home: home.url) { _, _, _, _, _ in
            calls.withLock { $0 += 1 }
            return Data()
        }
        let ran = home.path("ran")
        let grok = try home.write("grok", "#!/bin/sh\ntouch '\(ran.path)'\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: grok.path)
        for outcome in [await agy.read(now: now), await GrokBillingSource(grok: grok, home: home.url).read(now: now)] {
            guard case .unavailable(let reason) = outcome else { Issue.record("\(outcome)"); continue }
            #expect(reason.hasPrefix("not started, because ~/.agents leads to the drive"))
        }
        #expect(calls.withLock { $0 } == 0 && FileStat.lstat(ran.path) == nil)
    }

    @Test func theDiagnosisSaysWhatToDo() throws {
        let reason = ProtectedLink(link: "~/.agents", place: "Documents").description
        var snapshot = UsageSnapshot(usedFraction: nil, window: nil, source: "none", observedAt: nil, fetchedAt: now, plan: nil)
        snapshot.sourceIssues = [SourceIssue(sourceID: "agy", label: "Antigravity /usage", kind: .unavailable, reason: reason)]
        let diagnosis = try #require(Diagnoser.diagnose(provider: .antigravity, sources: ["agy"], snapshot: snapshot, unknownReason: reason,
                                                        maxAgeMinutes: 60, now: now))
        #expect(diagnosis.cause == "Antigravity /usage was \(reason)")
        #expect(diagnosis.steps.first?.hasPrefix("Put a copy in place of the link.") == true)
    }
}
