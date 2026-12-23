import Darwin
import Foundation
import os
import Testing
@testable import RingBarCore

struct HistoryScannerTests {
    @Test func privateModelPathsAreRedactedAndUnpriced() async throws {
        let fixture = try HistoryFixture()
        let store = try fixture.store()
        let privateNames = ["/private/model", "~/model", "vendor//model", "vendor/../model",
                            "file://model", "vendor/folder/model", "vendor..name"]
        let accepted = "openai/model@v1:preview"
        try fixture.write("models.jsonl", lines: (privateNames + [accepted]).enumerated().map {
            HistoryFixture.claude(id: "m\($0.offset)", model: $0.element)
        })
        let codex = (privateNames + [accepted]).enumerated().flatMap {
            [HistoryFixture.context($0.element),
             HistoryFixture.codex(input: $0.offset + 1, cached: 0, output: 0, seconds: Double($0.offset))]
        }
        try fixture.write("rollout-models.jsonl", in: ".codex/sessions", lines: [HistoryFixture.meta()] + codex)
        _ = try await fixture.scan(store)
        let buckets = try await fixture.allTokens(store)
        let hidden = buckets.filter { $0.model == "unknown-model" }
        #expect(hidden.map(\.requests) == [Int64(privateNames.count), Int64(privateNames.count)])
        #expect(buckets.filter { $0.model == accepted }.map(\.requests) == [1, 1])
        let pricing = Pricing(overrides: ["unknown-model": ModelPrice(input: 1, output: 1)], cacheHome: fixture.home)
        #expect(hidden.allSatisfy { pricing.cost(of: $0) == nil })
        for suffix in ["", "-wal"] {
            let bytes = try Data(contentsOf: URL(fileURLWithPath: fixture.databaseURL.path + suffix))
            for name in privateNames {
                #expect(bytes.range(of: Data(name.utf8)) == nil)
            }
        }
    }

    @Test func codexMissingAndResetCountersDoNotRebillOtherCounters() async throws {
        let fixture = try HistoryFixture()
        let store = try fixture.store()
        let folder = ".codex/sessions"
        let name = "rollout-counters.jsonl"
        try fixture.write(name, in: folder, lines: [
            HistoryFixture.meta(), HistoryFixture.codex(input: 100, cached: 10, output: 20, write: 5),
            HistoryFixture.codex(input: 120, cached: 12, output: 24, write: nil),
        ])
        _ = try await fixture.scan(store, stepBytes: 300)
        var bucket = try #require(try await fixture.allTokens(store).first)
        #expect(bucket.input == 108 && bucket.cacheRead == 12 && bucket.cacheWrite == 5 && bucket.output == 24)
        let more = [
            HistoryFixture.codex(input: 140, cached: 14, output: 28, write: 8),
            HistoryFixture.codex(input: 160, cached: 16, output: 32, write: 2),
            HistoryFixture.codex(input: 12, cached: 1, output: 3, write: nil),
            HistoryFixture.codex(input: 20, cached: 2, output: 5, write: 4),
        ]
        try fixture.append(Data((more.joined(separator: "\n") + "\n").utf8), to: fixture.file(name, in: folder))
        _ = try await fixture.scan(try fixture.store(), stepBytes: 300)
        bucket = try #require(try await fixture.allTokens(store).first)
        #expect(bucket.input == 162 && bucket.cacheRead == 18 && bucket.cacheWrite == 14 && bucket.output == 37)
        #expect(bucket.requests == 6)
    }

    @Test func claudeReconcilesPartialIDsWithTheFullPairAcrossScans() async throws {
        let fixture = try HistoryFixture()
        let store = try fixture.store()
        try fixture.write("a.jsonl", lines: [
            HistoryFixture.claude(id: "message", request: nil, input: 10),
            HistoryFixture.claude(id: "message", request: nil, input: 15),
            HistoryFixture.claude(id: nil, request: "request", input: 12),
        ])
        _ = try await fixture.scan(store, stepBytes: 200)
        #expect(try await fixture.allTokens(store).first?.input == 27)
        try fixture.write("b.jsonl", lines: [
            HistoryFixture.claude(id: "message", request: "request", input: 13),
            HistoryFixture.claude(id: nil, request: "request", input: 14),
        ])
        _ = try await fixture.scan(try fixture.store())
        let bucket = try #require(try await fixture.allTokens(store).first)
        #expect(bucket.requests == 1)
        #expect(bucket.input == 15)
    }

    @Test func claudeDeduplicatesAcrossStepsFilesAndRewrites() async throws {
        let fixture = try HistoryFixture()
        let store = try fixture.store()
        let first = HistoryFixture.claude(stamp: HistoryFixture.time.addingTimeInterval(3600), input: 11, output: 1)
        let fuller = HistoryFixture.claude(input: 10, output: 9)
        let fallback = HistoryFixture.claude(id: nil, request: nil, input: 4, output: 3)
        try fixture.write("a.jsonl", lines: [first, String(repeating: "x", count: 2000), fuller])
        let partial = try await fixture.scan(store, stepBytes: 500, stepLimit: 1)
        #expect(partial.steps == 1)
        #expect(try await fixture.allTokens(store).first?.output == 1)
        try fixture.write("b.jsonl", lines: [first, fallback, fallback])
        _ = try await fixture.scan(store, stepBytes: 500)
        let original = try await fixture.allTokens(store)
        #expect(original.count == 1)
        #expect(original.first?.start == HistoryFixture.time)
        #expect(original.first?.requests == 2)
        #expect(original.first?.input == 15)
        #expect(original.first?.output == 12)
        try fixture.write("a.jsonl", lines: [fuller])
        _ = try await fixture.scan(store, stepBytes: 500)
        #expect(try await fixture.allTokens(store) == original)
    }

    @Test func codexSameSizeRewriteBeforeCheckpointReplacesPublishedTotals() async throws {
        let fixture = try HistoryFixture()
        let store = try fixture.store()
        let folder = ".codex/sessions"
        let name = "rollout-early-edit.jsonl"
        let padding = String(repeating: "x", count: 8 << 10)
        let original = HistoryFixture.codex(input: 10, cached: 0, output: 0)
        try fixture.write(name, in: folder, lines: [HistoryFixture.meta(), original, padding])
        _ = try await fixture.scan(store)
        let url = fixture.file(name, in: folder)
        let replacement = HistoryFixture.codex(input: 70, cached: 0, output: 0)
        try #require(original.utf8.count == replacement.utf8.count)
        let file = try FileHandle(forWritingTo: url)
        try file.seek(toOffset: UInt64(HistoryFixture.meta().utf8.count + 1))
        try file.write(contentsOf: Data(replacement.utf8))
        try file.close()
        _ = try await fixture.scan(store, stepBytes: 300)
        let revised = try await fixture.allTokens(store)
        #expect(revised.first?.input == 70)
        #expect(revised.first?.requests == 1)
        #expect(try await fixture.scan(store).bytesRead == 0)
        #expect(try await fixture.allTokens(store) == revised)
    }

    @Test func verifiedCodexArchiveMoveRetainsCorrectionAuthority() async throws {
        let fixture = try HistoryFixture()
        let store = try fixture.store()
        let name = "rollout-moving.jsonl"
        let active = ".codex/sessions"
        let archive = ".codex/archived_sessions"
        let original = [HistoryFixture.meta(), HistoryFixture.codex(input: 10, cached: 0, output: 0)]
        let correction = [HistoryFixture.meta(), HistoryFixture.codex(input: 70, cached: 0, output: 0)]
        try fixture.write(name, in: active, lines: original)
        _ = try await fixture.scan(store)

        // A byte-for-byte copy on a different inode cannot claim authority.
        try fixture.write(name, in: archive, lines: original)
        _ = try await fixture.scan(store)
        try fixture.write(name, in: archive, lines: correction)
        _ = try await fixture.scan(store)
        #expect(try await fixture.allTokens(store).first?.input == 10)

        let destination = fixture.file(name, in: archive)
        try FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: fixture.file(name, in: active), to: destination)
        _ = try await fixture.scan(store, stepBytes: 200)
        try fixture.write(name, in: archive, lines: correction)
        _ = try await fixture.scan(store)
        let revised = try await fixture.allTokens(store)
        #expect(revised.first?.input == 70)
        #expect(revised.first?.requests == 1)
    }

    @Test func lateCodexSessionIdentityReplaysEarlierContextAndRequests() async throws {
        let fixture = try HistoryFixture()
        let store = try fixture.store()
        let folder = ".codex/sessions"
        let name = "rollout-non-uuid.jsonl"
        try fixture.write(name, in: folder, lines: [
            HistoryFixture.context("gpt-6.2-sol"),
            HistoryFixture.codex(input: 10, cached: 0, output: 1),
            String(repeating: "x", count: 70 << 10),
        ])
        _ = try await fixture.scan(store, stepBytes: 100)
        #expect(try await fixture.allTokens(store).isEmpty)
        let suffix = [HistoryFixture.meta(), HistoryFixture.codex(input: 20, cached: 0, output: 2)]
        try fixture.append(Data((suffix.joined(separator: "\n") + "\n").utf8), to: fixture.file(name, in: folder))
        _ = try await fixture.scan(store, stepBytes: 100)
        let original = try await fixture.allTokens(store)
        #expect(original.map(\.model) == ["gpt-6.2-sol"])
        #expect(original.map(\.input) == [20])
        #expect(original.map(\.requests) == [2])
        #expect(try await fixture.scan(store).bytesRead == 0)
    }

    @Test func cancelledScanWaiterDoesNotInterruptSharedWork() async throws {
        let fixture = try HistoryFixture()
        let store = try fixture.store()
        try fixture.write("scan-waiter.jsonl", lines: [HistoryFixture.claude()])
        let waiting = OSAllocatedUnfairLock(initialState: Optional<Task<HistoryScanStats, Error>>.none)
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let scanner = TokenScanner(store: store, home: fixture.home, stepBytes: 4096, afterRead: {
            reads.withLock { $0 += 1 }
            waiting.withLock { $0?.cancel() }
        })
        let (start, gate) = AsyncStream<Void>.makeStream()
        let config = fixture.config
        let first = Task {
            for await _ in start {
                return try await scanner.scanOnce(config: config, now: HistoryFixture.time)
            }
            throw CancellationError()
        }
        waiting.withLock { $0 = first }
        gate.yield()
        gate.finish()
        await #expect(throws: CancellationError.self) { try await first.value }
        _ = try await scanner.scanOnce(config: config, now: HistoryFixture.time)
        #expect(reads.withLock { $0 } == 1)
        #expect(try await fixture.allTokens(store).first?.requests == 1)
    }

    @Test func zeroUsageSyntheticMessagesAreNotRequests() async throws {
        // Found in the live run: Claude Code's synthetic messages (model "<synthetic>", all-zero usage) showed up as an
        // "unknown-model" with three requests and no tokens.
        let fixture = try HistoryFixture()
        let store = try fixture.store()
        try fixture.write("a.jsonl", lines: [
            HistoryFixture.claude(id: "real"),
            HistoryFixture.claude(id: "synthetic", request: "r2", model: "<synthetic>", input: 0, output: 0, read: 0, write: 0),
        ])
        _ = try await fixture.scan(store)
        let buckets = try await fixture.allTokens(store)
        #expect(buckets.map(\.model) == ["claude-opus-5-5"] && buckets.first?.requests == 1)
    }

    @Test func copiesKeepOriginalScopeWhileNewTokensUseCurrentScope() async throws {
        let fixture = try HistoryFixture()
        let store = try fixture.store()
        let old = HistoryFixture.claude(id: "old")
        try fixture.write("a.jsonl", lines: [old])
        let initial = [HistoryFixture.meta(), HistoryFixture.codex(input: 10, cached: 1, output: 2)]
        try fixture.write("rollout-active.jsonl", in: ".codex/sessions", lines: initial)
        _ = try await fixture.scan(store)
        fixture.config.rings[0].scope = .personal
        fixture.config.rings[1].scope = .work
        try fixture.write("b.jsonl", lines: [old, HistoryFixture.claude(id: "new")])
        try fixture.write("rollout-copy.jsonl", in: ".codex/archived_sessions",
                          lines: initial + [HistoryFixture.codex(input: 20, cached: 2, output: 4)])
        _ = try await fixture.scan(store)
        let buckets = try await fixture.allTokens(store)
        #expect(buckets.map(\.requests) == [1, 1, 1, 1])
        #expect(buckets.map(\.scope) == [.personal, .work, .personal, .work])
    }

    @Test func codexDeltasUseLastOnlyForFirstEventAndRespectModelSwitch() async throws {
        let fixture = try HistoryFixture()
        let store = try fixture.store()
        let first = HistoryFixture.codex(input: 100, cached: 30, output: 20, reasoning: 10, last: (20, 8, 5, 4))
        try fixture.write("rollout-first.jsonl", in: ".codex/sessions", lines: [
            HistoryFixture.meta(), HistoryFixture.context("gpt-6.2-sol"), first, first,
            HistoryFixture.context("gpt-6.2-astra"),
            HistoryFixture.codex(input: 155, cached: 45, output: 30, reasoning: 15, write: 3, seconds: 10, separate: true),
            HistoryFixture.codex(input: 12, cached: 5, output: 7, reasoning: 3, seconds: 20),
        ])
        _ = try await fixture.scan(store)
        let buckets = try await fixture.allTokens(store)
        #expect(buckets.map(\.model) == ["gpt-6.2-astra", "gpt-6.2-sol"])
        #expect(buckets.map(\.input) == [47, 12])
        #expect(buckets.map(\.cacheRead) == [20, 8])
        #expect(buckets.map(\.cacheWrite) == [3, 0])
        #expect(buckets.map(\.output) == [22, 5])
        #expect(buckets.map(\.reasoning) == [8, 4])
        #expect(buckets.map(\.requests) == [2, 1])
        #expect(buckets.allSatisfy { $0.scope == .work && $0.account == "codex-one" })
    }

    @Test func codexCopiesRenamesAndRestartsMatchOneCleanPass() async throws {
        let fixture = try HistoryFixture()
        let clean = try HistoryFixture()
        let name = "rollout-2026-11-23T14-00-00-\(HistoryFixture.session).jsonl"
        let active = ".codex/sessions"
        let archive = ".codex/archived_sessions"
        // No session_meta: the UUID in the rollout filename survives the move.
        let records = [HistoryFixture.context("gpt-6.2-sol")] + (1...8).map {
            HistoryFixture.codex(input: $0 * 100, cached: $0 * 20, output: $0 * 10, seconds: Double($0 * 1000))
        }
        try clean.write(name, in: active, lines: records)
        let cleanStore = try clean.store()
        _ = try await clean.scan(cleanStore)
        let expected = try await clean.allTokens(cleanStore)
        try fixture.write(name, in: active, lines: Array(records.prefix(5)))
        let input = fixture.file(name, in: active)
        let archived = fixture.file(name, in: archive)
        try fixture.write(name, in: archive, lines: records)
        let store = try fixture.store()
        var commits = 0
        for _ in 0..<40 {
            // Create a fresh actor and database connection after each step; replay the same path list.
            let connection = try fixture.store()
            let stats = try await fixture.scan(connection, stepBytes: 260, stepLimit: 1)
            commits += stats.steps
            if stats.steps == 0 { break }
        }
        #expect(commits > 5)
        #expect(try await fixture.allTokens(store) == expected)
        try FileManager.default.removeItem(at: input)
        try FileManager.default.moveItem(at: archived, to: input)
        try FileManager.default.copyItem(at: input, to: archived)
        _ = try await fixture.scan(store, stepBytes: 260)
        #expect(try await fixture.allTokens(store) == expected)
        #expect(try await fixture.scan(store).bytesRead == 0)

        // A divergent, shorter rewrite of the winning path replaces its old contributions together.
        // First make the active file extend the canonical stream so it owns the next rewrite.
        let extra = HistoryFixture.codex(input: 900, cached: 180, output: 90, seconds: 9000)
        try fixture.append(Data((extra + "\n").utf8), to: input)
        _ = try await fixture.scan(store)
        let replacement = [HistoryFixture.context("gpt-6.2-astra"), HistoryFixture.codex(input: 7, cached: 1, output: 9)]
        try fixture.write(name, in: active, lines: replacement)
        _ = try await fixture.scan(store, stepBytes: 30)
        let rewritten = try await fixture.allTokens(store)
        #expect(rewritten.count == 1)
        #expect(rewritten.first?.input == 6)
    }

    @Test func keepsSplitLineAndOversizedDiscardStateAcrossCommits() async throws {
        let fixture = try HistoryFixture()
        let store = try fixture.store()
        let path = fixture.file("partial.jsonl")
        let row = Data((HistoryFixture.claude(id: "split") + "\n").utf8)
        let split = row.count / 2
        try fixture.write(to: path, data: Data(row.prefix(split)))
        _ = try await fixture.scan(store)
        #expect(try await fixture.allTokens(store).isEmpty)
        try fixture.append(Data(row.suffix(from: split)), to: path)
        _ = try await fixture.scan(store)
        #expect(try await fixture.allTokens(store).first?.requests == 1)

        try fixture.append(Data(repeating: 0x61, count: 17 << 20), to: path)
        let part1 = try await fixture.scan(store, stepBytes: 1 << 20, stepLimit: 1)
        #expect(part1.oversizedLines == 1)
        let part2 = try await fixture.scan(store, stepBytes: 100, stepLimit: 1)
        #expect(part2.oversizedLines == 0)
        // This would look like a valid record if the resumed scan forgot it was inside an oversized line.
        let fake = HistoryFixture.claude(id: "skip-this")
        let valid = HistoryFixture.claude(id: "keep-this")
        let badEncoding = Data(HistoryFixture.claude(id: "bad-utf8", text: "BAD").utf8)
        var invalid = badEncoding
        invalid[try #require(badEncoding.range(of: Data("BAD".utf8))).lowerBound] = 0xff
        var appended = Data((fake + "\n" + valid + "\n").utf8)
        appended.append(invalid)
        appended.append(0x0a)
        try fixture.append(appended, to: path)
        let last = try await fixture.scan(store, stepBytes: 512 << 10)
        #expect(last.oversizedLines == 0)
        #expect(try await fixture.allTokens(store).first?.requests == 2)
    }

    @Test func reopensAfterRotationDuringReadAndUsesHighWaterOnAppend() async throws {
        let fixture = try HistoryFixture()
        let store = try fixture.store()
        let active = ".codex/sessions"
        let path = fixture.file("rollout-rotate.jsonl", in: active)
        let rotated = fixture.file("rollout-z-old.jsonl", in: active)
        let meta = HistoryFixture.meta()
        let first = HistoryFixture.codex(input: 10, cached: 1, output: 3)
        let second = HistoryFixture.codex(input: 20, cached: 2, output: 6)
        let appended = HistoryFixture.codex(input: 30, cached: 3, output: 8)
        try fixture.write("rollout-rotate.jsonl", in: active, lines: [meta, first])
        let once = OSAllocatedUnfairLock(initialState: false)
        let interrupted = try await fixture.scan(store, afterRead: {
            once.withLock {
                guard !$0 else { return }
                do {
                    try FileManager.default.moveItem(at: path, to: rotated)
                    try Data(([meta, first, second].joined(separator: "\n") + "\n").utf8).write(to: path)
                    $0 = true
                } catch { Issue.record(error) }
            }
        })
        #expect(interrupted.steps == 0)
        #expect(try await fixture.allTokens(store).isEmpty)
        let appendOnce = OSAllocatedUnfairLock(initialState: false)
        _ = try await fixture.scan(store, afterRead: {
            appendOnce.withLock {
                guard !$0 else { return }
                do {
                    let writer = try FileHandle(forWritingTo: path)
                    try writer.seekToEnd()
                    try writer.write(contentsOf: Data((appended + "\n").utf8))
                    try writer.close()
                    $0 = true
                } catch { Issue.record(error) }
            }
        })
        #expect(try await fixture.allTokens(store).first?.requests == 2)
        _ = try await fixture.scan(store)
        #expect(try await fixture.allTokens(store).first?.requests == 3)
    }

    @Test func historyFilesContainOnlyAllowedMetadata() async throws {
        let fixture = try HistoryFixture()
        let store = try fixture.store()
        let privateID = "private-session-identifier"
        let privateMessage = "private message body goes here"
        let badModel = "not a permitted model identifier!"
        let privatePlan = "private-plan-identifier"
        let reset = Int(HistoryFixture.time.timeIntervalSince1970 + 3 * 86_400)
        let limits = #","rate_limits":{"limit_id":"codex","plan_type":"\#(privatePlan)","primary":{"used_percent":25,"resets_at":\#(reset),"window_minutes":10080}}"#
        try fixture.write("\(privateID).jsonl", in: ".claude/projects/clients-contoso-secret",
                          lines: [HistoryFixture.claude(id: "private-message-id", request: "private-request-id",
                                                        model: badModel, text: privateMessage)])
        try fixture.write("rollout-private.jsonl", in: ".codex/archived_sessions", lines: [
            HistoryFixture.meta(privateID), HistoryFixture.context(badModel),
            HistoryFixture.codex(input: 17, cached: 2, output: 5, limits: limits),
        ])
        let disallowed = fixture.file("forbidden.jsonl", in: ".claude/projects/.claude-client-secret")
        try fixture.write(to: disallowed, data: Data((HistoryFixture.claude(id: "forbidden") + "\n").utf8))
        let outside = fixture.file("outside.jsonl", in: "shadow")
        try fixture.write(to: outside, data: Data((HistoryFixture.claude(id: "symlink") + "\n").utf8))
        try FileManager.default.createSymbolicLink(at: fixture.file("link.jsonl"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: fixture.file("link-folder"), withDestinationURL: outside.deletingLastPathComponent())
        _ = try await fixture.scan(store)
        let buckets = try await fixture.allTokens(store)
        #expect(buckets.map(\.requests) == [1, 1])
        #expect(buckets.allSatisfy { $0.model == "unknown-model" })
        #expect(try await store.sampleCounts().first?.backfilled == 1)
        let folder = try FileManager.default.attributesOfItem(atPath: fixture.databaseURL.deletingLastPathComponent().path)
        #expect(folder[.posixPermissions] as? Int == 0o700)
        for suffix in ["", "-wal", "-shm"] {
            let url = URL(fileURLWithPath: fixture.databaseURL.path + suffix)
            let bytes = try Data(contentsOf: url)
            #expect(!bytes.isEmpty)
            for secret in ["contoso", privateID, privateMessage, badModel, privatePlan, "private-message-id", "private-request-id"] {
                #expect(bytes.range(of: Data(secret.utf8)) == nil)
            }
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            #expect(attributes[.posixPermissions] as? Int == 0o600)
        }
    }

    @Test func backfillsOnlyCodexWeeklyLimitsAndWarnsOnAmbiguousMapping() async throws {
        let fixture = try HistoryFixture()
        fixture.config.rings.insert(RingConfig(id: "disabled", enabled: false, subscriptions: [
            SubscriptionConfig(id: "ignored", provider: .codex, label: "disabled", color: "#112233")
        ]), at: 0)
        fixture.config.rings.append(RingConfig(id: "extra", subscriptions: [
            SubscriptionConfig(id: "codex-two", provider: .codex, label: "second", color: "#112233", codexHome: fixture.home.appendingPathComponent(".codex").path)
        ]))
        let now = HistoryFixture.time
        let resets = Int(now.timeIntervalSince1970 + 3 * 86_400)
        func limits(_ id: String, weekly: Int, used: Int, primary: Bool) -> String {
            let week = #"{"used_percent":\#(used),"window_minutes":\#(weekly),"resets_at":\#(resets)}"#
            let fiveHour = #"{"used_percent":99,"window_minutes":300}"#
            return #","rate_limits":{"limit_id":"\#(id)","primary":\#(primary ? week : fiveHour),"secondary":\#(primary ? fiveHour : week)}"#
        }
        let lines = [HistoryFixture.meta()] + [
            ("codex", 10080, 20, true, 0), ("codex", 10080, 30, false, 100),
            ("other", 10080, 99, true, 110), ("codex", 10079, 99, false, 400), ("codex", 10080, 65, true, 700),
        ].map { id, weekly, used, primary, time in
            HistoryFixture.codex(input: 10, cached: 0, output: 3, seconds: Double(time),
                                 limits: limits(id, weekly: weekly, used: used, primary: primary))
        }
        try fixture.write("rollout-usage.jsonl", in: ".codex/sessions", lines: lines)
        let store = try fixture.store()
        _ = try await fixture.scan(store)
        let points = try await store.usage(.work, from: now, to: now.addingTimeInterval(1000))
        #expect(points.map(\.subscriptionID) == ["codex-one", "codex-one"])
        #expect(points.map(\.used) == [0.3, 0.65])
        #expect(points.allSatisfy { $0.backfilled && !$0.stale && $0.windowEnd?.timeIntervalSince1970 == Double(resets) })
        #expect(TokenScanner.mappingWarnings(config: fixture.config, home: fixture.home).count == 1)
        let coverage = try await store.coverage(.work)
        #expect(coverage == HistoryCoverage(usageSince: ["codex-one": now], tokensSince: ["codex": now]))
    }

    @Test func boundedSyntheticScan() async throws {
        let fixture = try HistoryFixture()
        let benchmark = ProcessInfo.processInfo.environment["RINGBAR_HISTORY_BENCHMARK_MIB"] == "670"
        // One relevant event per 32 KiB of transcript. Include both providers and more than one 64 MiB step.
        let files = benchmark ? [(ProviderKind.claude, 7, 69), (.codex, 2, 76)]
                             : [(ProviderKind.claude, 1, 50)]
        let padding = Data((String(repeating: "x", count: 32_767) + "\n").utf8)
        var generated: Int64 = 0
        var count = 0
        for (provider, fileCount, sizeMiB) in files {
            for file in 0..<fileCount {
                let codex = provider == .codex
                let name = codex ? "rollout-bench-\(sizeMiB)-\(file).jsonl" : "benchmark-\(file).jsonl"
                let url = fixture.file(name, in: codex ? ".codex/sessions" : ".claude/projects")
                let meta = codex ? Data((HistoryFixture.meta("benchmark-\(sizeMiB)-\(file)") + "\n").utf8) : Data()
                try fixture.write(to: url, data: meta)
                let handle = try FileHandle(forWritingTo: url)
                try handle.seekToEnd()
                var batch = Data()
                var local = 0
                for _ in 0..<(sizeMiB * 32) {
                    local += 1
                    count += 1
                    let row = codex ? HistoryFixture.codex(input: local * 100, cached: local * 40, output: local * 10)
                                    : HistoryFixture.claude(id: "benchmark-\(count)")
                    batch.append(padding)
                    batch.append(Data((row + "\n").utf8))
                    if local.isMultiple(of: 32) {
                        try handle.write(contentsOf: batch)
                        batch.removeAll(keepingCapacity: true)
                    }
                }
                generated += Int64(try handle.offset())
                try handle.close()
            }
        }

        let store = try fixture.store()
        let clock = SuspendingClock()
        var before = rusage(), after = rusage(), warmBefore = rusage(), warmAfter = rusage()
        getrusage(RUSAGE_SELF, &before)
        let start = clock.now
        let cold = try await fixture.scan(store)
        let elapsed = clock.now - start
        getrusage(RUSAGE_SELF, &after)
        #expect(elapsed < .seconds(30))
        #expect(cold.bytesRead >= generated)
        #expect(try await fixture.allTokens(store).reduce(0) { $0 + $1.requests } == Int64(count))
        getrusage(RUSAGE_SELF, &warmBefore)
        let warmStart = clock.now
        let warm = try await fixture.scan(store)
        let warmElapsed = clock.now - warmStart
        getrusage(RUSAGE_SELF, &warmAfter)
        #expect(warm.bytesRead == 0)
        #expect(warm.steps == 0)
        if benchmark {
            func cpu(_ usage: rusage) -> Double {
                Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) +
                    Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
            }
            print("Synthetic \(generated) bytes, \(count) requests, \(cold.files) files")
            print("Cold \(elapsed) wall, \(cpu(after) - cpu(before))s CPU, \(after.ru_maxrss) bytes peak RSS, \(cold.bytesRead) bytes read, \(cold.steps) steps")
            print("Warm \(warmElapsed) wall, \(cpu(warmAfter) - cpu(warmBefore))s CPU, \(warmAfter.ru_maxrss) bytes peak RSS, \(warm.bytesRead) bytes read")
        }
    }
}
