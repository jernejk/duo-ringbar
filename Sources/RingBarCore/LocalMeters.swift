import Foundation
import Darwin

enum LocalMeters {
    struct Account {
        var id: String
        var scope: Scope
    }

    /// These formats don't identify the signed-in account. Never guess across profiles.
    static func account(_ kind: ProviderKind, config: RingBarConfig) -> Account? {
        let matches = config.enabledRings.flatMap { ring in
            ring.subscriptions.filter { $0.provider == kind }.map { Account(id: $0.id, scope: config.scope(of: $0, in: ring)) }
        }
        return matches.count == 1 ? matches[0] : nil
    }

    static func scan(config: RingBarConfig, home: URL, store: HistoryStore) async throws {
        func safe(_ path: URL) -> Bool {
            FileStat.lstat(path.path, under: home)?.isSymlink != true
                && path.standardizedFileURL.path == path.resolvingSymlinksInPath().path && !PathGuard.hasForbiddenComponent(path.path)
        }
        func children(_ path: URL) -> [URL] {
            guard safe(path), FileStat.lstat(path.path)?.isDirectory == true else { return [] }
            return (try? FileManager.default.contentsOfDirectory(at: path, includingPropertiesForKeys: nil,
                                                                 options: .skipsHiddenFiles)) ?? []
        }
        func fingerprint(_ path: URL) -> String? {
            guard safe(path), let st = FileStat.lstat(path.path), st.isRegular else { return nil }
            var stamp = "\(st.inode):\(st.mtime):\(st.size)"
            for suffix in ["-wal", "-shm", "-journal"] {
                if let part = FileStat.lstat(path.path + suffix) {
                    guard part.isRegular else { return nil }
                    if suffix != "-shm" { stamp += ":\(part.mtime):\(part.size)" }
                }
            }
            return stamp
        }
        func scan(_ file: URL, account: Account, read: (URL, Account) throws -> [MeterEvent]) async throws {
            try Task.checkCancellation()
            let hash = MeterEvent.hash(file.path)
            guard let stamp = fingerprint(file), try await store.stamp(for: hash) != stamp else { return }
            guard let events = try? read(file, account), stamp == fingerprint(file) else { return }
            try Task.checkCancellation()
            try await store.importEvents(events, file: hash, stamp: stamp)
        }
        if let account = account(.copilot, config: config) {
            for folder in children(home.appendingPathComponent(".copilot/session-state", isDirectory: true)) where safe(folder) {
                try await scan(folder.appendingPathComponent("events.jsonl", isDirectory: false), account: account, read: copilotFile)
            }
        }
        if let account = account(.antigravity, config: config) {
            var roots = [".gemini/antigravity-cli", ".gemini/antigravity"].map { home.appendingPathComponent($0, isDirectory: true) }
            let t3 = home.appendingPathComponent(".t3/userdata/providers/antigravity", isDirectory: true)
            let profiles = children(t3).filter { $0.lastPathComponent.wholeMatch(of: /[0-9a-f]{64}/) != nil }
            // With multiple T3 identities there is no safe way to assign a conversation to a subscription.
            if profiles.count == 1 { roots.append(profiles[0].appendingPathComponent("antigravity-acp", isDirectory: true)) }
            for root in roots {
                for file in children(root.appendingPathComponent("conversations", isDirectory: true)) where file.pathExtension == "db" {
                    try await scan(file, account: account) { try ConversationUsage.read($0, account: $1) }
                }
            }
        }
        if let account = account(.grok, config: config) {
            // The Grok CLI keeps a folder per working directory, with a folder per session inside.
            for project in children(home.appendingPathComponent(".grok/sessions", isDirectory: true)) {
                for session in children(project) {
                    try await scan(session.appendingPathComponent("usage.json", isDirectory: false), account: account, read: grokFile)
                }
            }
        }
    }

    private struct GrokSession: Decodable {
        struct Turn: Decodable {
            let turnNumber: Int64?, endedAt: String?, modelUsage: [String: Counts]?
        }
        struct Counts: Decodable {
            let inputTokens: Int64?, outputTokens: Int64?, cachedReadTokens: Int64?, cacheCreationTokens: Int64?, modelCalls: Int64?
        }
        let sessionId: String
        let turns: [Turn]
    }

    /// The Grok CLI adds up each session by turn and model. Its input includes the cached part and its output the reasoning.
    static func grokFile(_ file: URL, account: Account) throws -> [MeterEvent] {
        guard let data = FileRead.whole(file.path, maxBytes: 16 << 20) else { throw CocoaError(.fileReadUnknown) }
        // A team's session isn't this account's use. One paid through an API key is: nobody else could have run it.
        let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        if GrokOwner.refusal(in: [root]) == GrokOwner.teamRefusal { return [] }
        let rawTurns = root["turns"] as? [[String: Any]] ?? []
        let session = try JSONDecoder().decode(GrokSession.self, from: data)
        func n(_ value: Int64?) -> Int64 { min(1_000_000_000_000, max(0, value ?? 0)) }
        return session.turns.enumerated().flatMap { index, turn -> [MeterEvent] in
            // A turn that still runs has no end. It counts once it has one.
            guard let number = turn.turnNumber, let at = turn.endedAt.flatMap(ISOTime.parse) else { return [] }
            let rawTurn = rawTurns.indices.contains(index) ? rawTurns[index] : [:]
            if GrokOwner.refusal(in: [root, rawTurn]) == GrokOwner.teamRefusal { return [] }
            let rawUsage = rawTurn["modelUsage"] as? [String: Any] ?? [:]
            var models: [String: TokenBucket] = [:]
            for (name, counts) in turn.modelUsage ?? [:] {
                let rawCounts = rawUsage[name] as? [String: Any] ?? [:]
                if GrokOwner.refusal(in: [root, rawTurn, rawUsage, rawCounts]) == GrokOwner.teamRefusal { continue }
                let input = n(counts.inputTokens), output = n(counts.outputTokens)
                guard input + output > 0 else { continue }
                let read = min(input, n(counts.cachedReadTokens)), write = min(input - read, n(counts.cacheCreationTokens))
                // Two names that RingBar can't tell apart share one entry.
                let model = HistoryIdentifier.model(name)
                var bucket = models[model] ?? TokenBucket(start: at, provider: "grok", account: account.id, scope: account.scope, model: model)
                bucket.input += input - read - write
                bucket.output += output
                bucket.cacheRead += read
                bucket.cacheWrite += write
                bucket.requests += max(1, n(counts.modelCalls))
                models[model] = bucket
            }
            let group = "grok:\(session.sessionId):\(number)"
            if models.isEmpty {
                let model = (turn.modelUsage ?? [:]).keys.sorted().first ?? "unknown"
                return [MeterEvent(group: group, TokenBucket(start: at, provider: "grok", account: account.id,
                                                            scope: account.scope, model: HistoryIdentifier.model(model)))]
            }
            return models.values.map { MeterEvent(group: group, $0) }
        }
    }

    static func copilotFile(_ file: URL, account: Account) throws -> [MeterEvent] {
        var events: [MeterEvent] = []
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var tail = Data()
        var oversized = false
        while let data = try handle.read(upToCount: 256 << 10), !data.isEmpty {
            try Task.checkCancellation()
            tail.append(data)
            while let end = tail.firstIndex(of: 10) {
                if !oversized, let e = copilot(tail[..<end], account: account) { events.append(e) }
                tail = tail[tail.index(after: end)...]
                oversized = false
            }
            if tail.count > 4 << 20 { oversized = true; tail.removeAll() }
        }
        if !oversized, let event = copilot(tail, account: account) { events.append(event) }
        return events
    }

    static func copilot(_ line: Data, account: Account) -> MeterEvent? {
        typealias Object = [String: Any]
        guard line.range(of: Data("\"session.usage_record\"".utf8)) != nil ||
              line.range(of: Data("\"session.compaction_complete\"".utf8)) != nil,
              let root = try? JSONSerialization.jsonObject(with: line) as? Object,
              let stamp = root["timestamp"] as? String, let at = ISOTime.parse(stamp),
              let data = root["data"] as? Object, let type = root["type"] as? String else { return nil }
        let usage: Object
        switch type {
        case "session.usage_record": guard let u = data["usage"] as? Object else { return nil }; usage = u
        case "session.compaction_complete": guard let u = data["compactionTokensUsed"] as? Object else { return nil }; usage = u
        default: return nil
        }
        guard let id = (usage["accounting"] as? Object)?["usageId"] as? String ?? root["id"] as? String, !id.isEmpty else { return nil }
        func n(_ key: String) -> Int64 { min(1_000_000_000_000, max(0, usage[key] as? Int64 ?? 0)) }
        let input = n("inputTokens"), output = n("outputTokens")
        guard input + output > 0 else { return nil }
        let read = min(input, n("cacheReadTokens")), write = min(input - read, n("cacheWriteTokens"))
        return MeterEvent(id, TokenBucket(start: at, provider: "copilot", account: account.id, scope: account.scope,
                          model: usage["model"] as? String ?? "unknown-model", input: input - read - write, output: output,
                          cacheRead: read, cacheWrite: write, requests: max(1, min(100, n("requestCount")))))
    }
}

/// A bounded reader for the numeric and length-delimited fields in Antigravity step metadata.
/// Unknown or malformed records are skipped. No conversation bodies or tool results are queried.
struct MetadataFields {
    var numbers: [Int: Int64] = [:]
    var fields: [Int: [Data]] = [:]

    init?(_ bytes: Data) {
        var index = bytes.startIndex
        func integer() -> UInt64? {
            var n: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                guard index < bytes.endIndex else { return nil }
                let byte = bytes[index]
                index += 1
                if shift == 63 && byte > 1 { return nil }
                n |= UInt64(byte & 127) << shift
                if byte < 128 { return n }
            }
            return nil
        }
        while index < bytes.endIndex {
            guard let tag = integer(), tag >= 8, tag <= UInt32.max else { return nil }
            let field = Int(tag >> 3)
            switch tag & 7 {
            case 0:
                guard let value = integer() else { return nil }
                numbers[field] = Int64(clamping: value)
            case 1: index += 8
            case 2:
                guard let length = integer(), length <= bytes.endIndex - index else { return nil }
                let end = index + Int(length)
                fields[field, default: []].append(bytes[index..<end])
                index = end
            case 5: index += 4
            default: return nil
            }
        }
        if index != bytes.endIndex { return nil }
    }
    func nested(_ field: Int) -> MetadataFields? { fields[field]?.first.flatMap(MetadataFields.init) }
    func string(_ field: Int) -> String? {
        guard let data = fields[field]?.first, !data.isEmpty, data.count <= 256 else { return nil }
        return String(data: data, encoding: .utf8)
    }
    func date(_ field: Int) -> Date? {
        guard let time = nested(field)?.numbers[1], (1_577_836_800...4_102_444_800).contains(time) else { return nil }
        return Date(timeIntervalSince1970: Double(time))
    }
}

enum ConversationUsage {
    struct Record {
        var responses: [String]
        var message: String?
        var slot: String
        var model: String?
        var code: Int64
        var time: Date?
        var rank: Int
        var counts: [Int64]
    }

    static func read(_ url: URL, account: LocalMeters.Account) throws -> [MeterEvent] {
        // Closed Antigravity databases retain WAL mode. Opening one normally tries to create
        // a missing -wal even in read-only mode. Never touch those files in the provider's folder.
        // The scanner checks the database and sidecar fingerprints again before importing.
        let wal = FileStat.lstat(url.path + "-wal")
        let shm = FileStat.lstat(url.path + "-shm")
        guard wal?.isRegular != false, shm?.isRegular != false,
              (wal?.size ?? 0) == 0 || shm != nil,
              FileStat.lstat(url.path + "-journal") == nil else { throw CocoaError(.fileReadUnknown) }
        let db = try HistoryDatabase(url: url, readOnly: true, immutable: wal == nil || shm == nil)
        try db.execute("PRAGMA query_only=ON; PRAGMA trusted_schema=OFF; BEGIN")
        defer { try? db.execute("ROLLBACK") }
        let tables = try db.query("SELECT name FROM sqlite_schema WHERE type='table'") { $0.text(0) }
        var rows: [Record] = []
        for step in [true,false] {
            let table = step ? "steps" : "gen_metadata"
            guard tables.contains(table) else { continue }
            let column = step ? "metadata" : "data"
            let query = try db.prepare("SELECT idx, \(column) FROM \(table) WHERE length(\(column)) <= 4194304 ORDER BY idx")
            try query.each([]) { row in
                try Task.checkCancellation()
                guard let raw = MetadataFields(row.blob(1)), let item = step ? raw : raw.nested(1) else { return }
                let model = step ? item.nested(24) : item
                let name = model?.string(step ? 12 : 19).flatMap { value in
                    value.lowercased().hasPrefix("model_") || value.lowercased().hasPrefix("model-") ||
                        HistoryIdentifier.model(value) == "unknown-model" ? nil : value
                }
                let time = step ? item.date(8) ?? item.date(1) : item.nested(9)?.date(4)
                let calls = [item.nested(step ? 9 : 4)] + (item.fields[step ? 28 : 17] ?? []).map { MetadataFields($0)?.nested(2) }
                for (i, call) in calls.enumerated() {
                    guard let call else { continue }
                    let n = [2,5,4,3,9,10].map { call.numbers[$0] ?? 0 }
                    guard n.allSatisfy({ $0 <= 1_000_000_000_000 }), n.contains(where: { $0 > 0 }) else { continue }
                    rows.append(Record(responses: [call.string(11),call.string(12)].compactMap { $0 },
                         message: call.string(7), slot: "\(url.lastPathComponent):\(table):\(row.int(0)):\(i)",
                         model: name, code: call.numbers[1] ?? model?.numbers[step ? 1 : 3] ?? 0, time: time,
                         rank: step ? (item.date(8) == nil ? 2 : 3) : 1, counts: [n[0],n[1],n[2],max(n[3], n[4]+n[5])]))
                }
            }
        }
        return events(rows, account: account, fallback: FileStat.lstat(url.path)?.mtimeDate ?? .distantPast)
    }

    static func events(_ rows: [Record], account: LocalMeters.Account, fallback: Date) -> [MeterEvent] {
        var names: [Int64: String] = [:], aliases: [String: Int] = [:], messages: [String: [Int]] = [:]
        var parents = Array(rows.indices)
        func root(_ i: Int) -> Int {
            var j = i
            while parents[j] != j { parents[j] = parents[parents[j]]; j = parents[j] }
            return j
        }
        for (i, row) in rows.enumerated() {
            if row.code > 0, let model = row.model { names[row.code] = model }
            for key in row.responses {
                if let other = aliases[key] { parents[root(i)] = root(other) }
                aliases[key] = i
            }
            if let m = row.message, !row.responses.isEmpty { messages[m, default: []].append(i) }
        }
        for (i, row) in rows.enumerated() where row.responses.isEmpty {
            guard let m = row.message else { continue }
            if let others = messages[m], let j = others.first(where: { rows[$0].counts == row.counts }) ?? others.first {
                parents[i] = root(j)
            } else { messages[m] = [i] }
        }
        return Dictionary(grouping: rows.indices, by: root).values.map { indices in
            let group = indices.map { rows[$0] }
            let id = group.flatMap(\.responses).first ?? group.compactMap(\.message).first ?? group[0].slot
            let time = group.filter { $0.time != nil }.max { $0.rank < $1.rank }?.time ?? fallback
            let model = group.compactMap { $0.model ?? names[$0.code] }.first ?? "unknown-model"
            let n = (0...3).map { i in group.map { $0.counts[i] }.max() ?? 0 }
            return MeterEvent(id, TokenBucket(start: time, provider: "antigravity", account: account.id, scope: account.scope,
                                model: model, input: n[0], output: n[3], cacheRead: n[1], cacheWrite: n[2], requests: 1))
        }
    }
}
