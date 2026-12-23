import Foundation
import Testing
@testable import RingBarCore

/// T3 log edge cases from the 15 Nov bug hunt: a moved binding cutoff, a long last line, an empty log.
extension T3LogSourceTests {
    @Test func aMovedBindingCutoffAlsoDropsCachedReadings() async throws {
        let home = try TempHome()
        try home.writeT3Settings(personalSettings, modified: ISOTime.parse("2026-11-01T11:00:00.000Z")!)
        let log = ".t3/userdata/logs/provider/events.a.log"
        try home.write(log, event(at: "2026-11-01T12:00:00.000Z", utilization: 0.08) + "\n")
        let source = T3LogSource(instance: "claudeAgent", home: home.url, maxAge: 86_400 * 30)
        guard case .reading(let first) = await source.read(now: now) else {
            Issue.record("expected the 12:00 reading")
            return
        }
        #expect(first.usedFraction == 0.08)

        try home.writeT3Settings(personalSettings, modified: ISOTime.parse("2026-11-01T12:30:00.000Z")!)
        try home.append(log, event(at: "2026-11-01T12:45:00.000Z", utilization: 0.5, type: "assistant") + "\n")
        if case .reading(let cached) = await source.read(now: now) {
            Issue.record("a reading from before the binding changed came back from the cache (\(cached.usedFraction))")
        }
        try home.append(log, event(at: "2026-11-01T12:50:00.000Z", utilization: 0.09) + "\n")
        guard case .reading(let after) = await source.read(now: now) else {
            Issue.record("expected the 12:50 reading")
            return
        }
        #expect(after.usedFraction == 0.09)
    }

    @Test func aLongLastLineDoesNotHideAPersonalLog() async throws {
        let home = try TempHome()
        try home.writeT3Settings(personalSettings)
        let long = #"[2026-11-01T12:10:00.000Z] NTIVE: {"provider":"claudeAgent","kind":"protocol","providerSessionId":"provider-session:provider-instance:claudeAgent:thread:abc","event":{"payload":{"type":"assistant","text":"\#(String(repeating: "x", count: 100_000))"}}}"#
        try home.write(".t3/userdata/logs/provider/events.long.log",
                       event(at: "2026-11-01T12:00:00.000Z", utilization: 0.08) + "\n" + long + "\n")
        let source = T3LogSource(instance: "claudeAgent", home: home.url, maxAge: 86_400 * 30)
        for poll in 1...2 {
            guard case .reading(let r) = await source.read(now: now) else {
                Issue.record("poll \(poll): the event before a 100 KB line must be found")
                return
            }
            #expect(r.usedFraction == 0.08)
        }
    }

    static let footers: [String] = ["\n", "[2026-11-01T12:11:00.000Z] INFO: provider log rotated\n", "\n\n\n",
                      "INFO: example provider-instance: in conversation\n",
                      #"{"text":"a quoted \"providerSessionId\":\"provider-session:provider-instance:other:thread:x\""}"# + "\r\n",
                      #"INFO: example {"providerSessionId":"provider-session:provider-instance:other:thread:x"}"# + "\n",
                      #"[not a time] X: {"providerSessionId":"provider-session:provider-instance:other:thread:x"}"# + "\n",
                      #"[2026-11-01T12:11:00.000Z] X: {"event":{"providerSessionId":"provider-session:provider-instance:other:thread:x"}}"# + "\n",
                      #"[2026-11-01T12:11:00.000Z] example {"providerSessionId":"provider-session:provider-instance:other:thread:x"}"# + "\n"]

    @Test(arguments: footers)
    func aBlankOrMetadataFooterAfterALongLineProvesNothing(footer: String) async throws {
        let home = try TempHome()
        try home.writeT3Settings(personalSettings)
        let long = #"[2026-11-01T12:10:00.000Z] NTIVE: {"provider":"claudeAgent","kind":"protocol","providerSessionId":"provider-session:provider-instance:claudeAgent:thread:abc","event":{"payload":{"type":"assistant","text":"\#(String(repeating: "x", count: 100_000))"}}}"#
        try home.write(".t3/userdata/logs/provider/events.footer.log",
                       event(at: "2026-11-01T12:00:00.000Z", utilization: 0.08) + "\n" + long + "\n" + footer)
        let source = T3LogSource(instance: "claudeAgent", home: home.url, maxAge: 86_400 * 30)
        for poll in 1...2 {
            guard case .reading(let r) = await source.read(now: now) else {
                Issue.record("poll \(poll): a footer line without an instance must not hide the personal event")
                return
            }
            #expect(r.usedFraction == 0.08)
        }
    }

    @Test func aLogWhoseNewestLinesAreAnotherInstancesIsLeftToItsAppends() async throws {
        let home = try TempHome()
        try home.writeT3Settings(personalSettings)
        let log = ".t3/userdata/logs/provider/events.moved.log"
        let movedAway = String(repeating: event(at: "2026-11-01T12:05:00.000Z", instance: "claudeAgent_client", utilization: 0.5,
                                                type: "assistant") + "\r\n", count: 150)
        try home.write(log, event(at: "2026-11-01T12:00:00.000Z", utilization: 0.08) + "\n" + movedAway)
        let source = T3LogSource(instance: "claudeAgent", home: home.url, maxAge: 86_400 * 30)
        // By design: the last 64 KB are another instance's, so the cheap probe rules the file out and older lines aren't searched.
        #expect(await source.read(now: now) == .unavailable("no recent personal Claude rate-limit events"))
        try home.append(log, event(at: "2026-11-01T12:30:00.000Z", utilization: 0.12) + "\n")
        guard case .reading(let r) = await source.read(now: now) else {
            Issue.record("a personal event appended after the move must be read")
            return
        }
        #expect(r.usedFraction == 0.12)
    }

    @Test func otherInstancesEndingInALongLineAreStillSkippedOnceAWholeLineIsSeen() throws {
        let home = try TempHome()
        let other = #"[2026-11-01T12:10:00.000Z] NTIVE: {"provider":"claudeAgent","providerSessionId":"provider-session:provider-instance:claudeAgent_client:thread:abc","event":{"payload":{"type":"assistant","text":"\#(String(repeating: "y", count: 100_000))"}}}"#
        let file = try home.write("events.other.log", other + "\n" + other + "\n")
        var reader = IncrementalLogReader(initialTail: 1 << 20, maxTail: 4 << 20)
        var budget = ScanBudget(bytes: 4 << 20, files: 64)
        let stat = try #require(FileStat.lstat(file.path))
        let marker = Data("provider-instance:claudeAgent:thread:".utf8)
        let evidence = T3LogSource.envelopeEvidence
        let confirm: (Data) -> Bool = { T3Envelope.isOtherInstance(line: $0, instance: "claudeAgent") }
        #expect(!reader.probe(path: file.path, stat: stat, marker: marker, evidence: evidence, confirm: confirm, bytes: 64 << 10,
                              budget: &budget))
        #expect(reader.cursors[file.path]?.offset == stat.size)
        let single = try home.write("events.single.log", String(repeating: "z", count: 400_000) + "\n")
        let singleStat = try #require(FileStat.lstat(single.path))
        #expect(reader.probe(path: single.path, stat: singleStat, marker: marker, evidence: evidence, bytes: 64 << 10, budget: &budget),
                "a tail inside one long line can't prove whose file it is")
        let empty = try home.write("events.empty.log", "")
        let emptyStat = try #require(FileStat.lstat(empty.path))
        #expect(!reader.probe(path: empty.path, stat: emptyStat, marker: marker, evidence: evidence, bytes: 64 << 10, budget: &budget))
        #expect(reader.cursors[empty.path]?.offset == 0, "an empty log gets a cursor, so it isn't probed again every poll")
        let blankTail = try home.write("events.blank.log", String(repeating: "q", count: 100_000) + "\n\n\n")
        let blankStat = try #require(FileStat.lstat(blankTail.path))
        #expect(reader.probe(path: blankTail.path, stat: blankStat, marker: marker, evidence: evidence, bytes: 64 << 10, budget: &budget),
                "blank lines name no instance, so they can't rule a file out")
    }

    @Test func anEmptyLogIsWatchedForAppends() async throws {
        let home = try TempHome()
        try home.writeT3Settings(personalSettings)
        try home.write(".t3/userdata/logs/provider/events.new.log", "")
        let source = T3LogSource(instance: "claudeAgent", home: home.url, maxAge: 86_400 * 30)
        #expect(await source.read(now: now) == .unavailable("no recent personal Claude rate-limit events"))
        try home.append(".t3/userdata/logs/provider/events.new.log", event(at: "2026-11-01T12:20:00.000Z", utilization: 0.11) + "\n")
        guard case .reading(let r) = await source.read(now: now) else {
            Issue.record("an event appended to an empty log must be read")
            return
        }
        #expect(r.usedFraction == 0.11)
    }

    static let envelopeCases: [(String, Bool)] = [
        (#"[2026-11-01T12:00:00.000Z] NTIVE: {"providerSessionId":"provider-session:provider-instance:claudeAgent_client:thread:a"}"#, true),
        (#"[2026-11-01T12:00:00.000Z] NTIVE: {"providerSessionId":"provider-session:provider-instance:claudeAgent_client:thread:a"}"# + "\r", true),
        (#"[2026-11-01T12:00:00.000Z] NTIVE: {"providerSessionId":"provider-session:provider-instance:claudeAgent:thread:a"}"#, false),
        (#"INFO: example {"providerSessionId":"provider-session:provider-instance:other:thread:x"}"#, false),
        (#"[soon] NTIVE: {"providerSessionId":"provider-session:provider-instance:other:thread:x"}"#, false),
        (#"[2026-11-01T12:00:00.000Z] NTIVE: {"event":{"providerSessionId":"provider-session:provider-instance:other:thread:x"}}"#, false),
        (#"[2026-11-01T12:00:00.000Z] NTIVE: {"providerSessionId":"something-else"}"#, false),
        (#"[2026-11-01T12:00:00.000Z] NTIVE: {"providerSessionId":"provider-session:provider-instance:other:thread:x""#, false),
        (#"[2026-11-01T12:11:00.000Z] example {"providerSessionId":"provider-session:provider-instance:other:thread:x"}"#, false),
        (#"[2026-11-01T12:11:00.000Z] NTIVE:{"providerSessionId":"provider-session:provider-instance:other:thread:x"}"#, false),
        (#"[2026-11-01T12:11:00.000Z] NTIVE: x {"providerSessionId":"provider-session:provider-instance:other:thread:x"}"#, false),
        (#"[2026-11-01T12:11:00.000Z]  NTIVE: {"providerSessionId":"provider-session:provider-instance:other:thread:x"}"#, false),
        (#"[2026-11-01T12:11:00.000Z] ABCDEFGHIJKLMNOPQ: {"providerSessionId":"provider-session:provider-instance:other:thread:x"}"#, false),
        (#"[2026-11-01T12:11:00.000Z] NTIVE: "#, false),
        (#"[2026-11-01T12:11:00.000Z] NTIVE"#, false),
    ]

    @Test(arguments: envelopeCases)
    func onlyARealEnvelopeFromAnotherInstanceCountsAsEvidence(line: String, other: Bool) {
        #expect(T3Envelope.isOtherInstance(line: Data(line.utf8), instance: "claudeAgent") == other)
    }
}
