import Foundation

extension HistoryDatabase {
    static let syncSchema = """
        CREATE TABLE IF NOT EXISTS sync_state (key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS sync_clock (id INTEGER PRIMARY KEY CHECK(id=1), revision INTEGER NOT NULL);
        INSERT OR IGNORE INTO sync_clock VALUES (1, 0);
        CREATE TABLE IF NOT EXISTS sync_machines (
          id TEXT PRIMARY KEY, name TEXT NOT NULL, os TEXT NOT NULL, app TEXT NOT NULL,
          seen REAL NOT NULL, revision INTEGER NOT NULL
        ) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS sync_tokens (
          machine TEXT NOT NULL, hour INTEGER NOT NULL, provider TEXT NOT NULL, account TEXT NOT NULL,
          scope TEXT NOT NULL, model TEXT NOT NULL, input INTEGER NOT NULL, output INTEGER NOT NULL,
          cache_read INTEGER NOT NULL, cache_write INTEGER NOT NULL, reasoning INTEGER NOT NULL, requests INTEGER NOT NULL,
          updated REAL NOT NULL, revision INTEGER NOT NULL,
          PRIMARY KEY(machine, hour, provider, account, scope, model)
        ) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS sync_tokens_revision ON sync_tokens(revision);
        CREATE TABLE IF NOT EXISTS sync_limits (
          machine TEXT NOT NULL, provider TEXT NOT NULL, account TEXT NOT NULL, quota TEXT NOT NULL,
          slot INTEGER NOT NULL, scope TEXT NOT NULL, observed REAL NOT NULL, used REAL NOT NULL,
          start REAL, end REAL, updated REAL NOT NULL, revision INTEGER NOT NULL,
          PRIMARY KEY(machine, provider, account, quota, slot)
        ) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS sync_limits_revision ON sync_limits(revision);
        CREATE TABLE IF NOT EXISTS sync_backfills (
          subscription TEXT NOT NULL, slot INTEGER NOT NULL, machine TEXT NOT NULL,
          PRIMARY KEY(subscription, slot)
        ) WITHOUT ROWID;
        """
}

public struct HistoryMachine: Sendable, Identifiable, Hashable {
    /// This selector also works on old read-only databases that have no persisted identity yet.
    public static let thisMac = "this-mac"
    public var id: String
    public var name: String
    public var local: Bool
    public var lastSeen: Date?
    public var rows: Int64
    public var tokens: Int64
}

extension HistoryReading {
    public func tokens(_ filter: ScopeFilter, from: Date, to: Date, granularity: TokenGranularity,
                       machine: String?) async throws -> [TokenBucket] {
        try await tokens(filter, from: from, to: to, granularity: granularity)
    }
    public func coverage(_ filter: ScopeFilter, machine: String?) async throws -> HistoryCoverage {
        try await coverage(filter)
    }
    public func machines(_ filter: ScopeFilter, from: Date, to: Date) async throws -> [HistoryMachine] { [] }
}

extension HistoryStore {
    func hasSyncTables() throws -> Bool {
        try database.scalar("SELECT count(*) FROM sqlite_schema WHERE name='sync_state'") > 0
    }

    public func syncState(_ key: String) throws -> String? {
        guard try hasSyncTables() else { return nil }
        return try database.query("SELECT value FROM sync_state WHERE key=?", [.text(key)]) { $0.text(0) }.first
    }

    public func setSyncState(_ key: String, value: String) throws {
        try database.prepare("INSERT OR REPLACE INTO sync_state VALUES (?, ?)").run([.text(key), .text(value)])
    }

    public func localMachine(name: String = "This Mac", now: Date = Date()) throws -> UsageMachine {
        guard UsageMachine(id: "check", name: name).valid else { throw UsageSyncError.invalid("invalid machine name") }
        return try database.transaction { try ensureLocalMachine(name: name, now: now) }
    }

    private func ensureLocalMachine(name: String, now: Date) throws -> UsageMachine {
        let id: String
        if let existing = try syncState("machine") { id = existing }
        else {
            id = "mac-" + UUID().uuidString.lowercased()
            try setSyncState("machine", value: id)
        }
        let machine = UsageMachine(id: id, name: name)
        try remember(machine, now: now)
        return machine
    }

    private func nextSyncRevision() throws -> Int64 {
        try database.execute("UPDATE sync_clock SET revision=revision+1 WHERE id=1")
        return try database.scalar("SELECT revision FROM sync_clock WHERE id=1")
    }

    private func remember(_ machine: UsageMachine, now: Date) throws {
        let old = try database.query("SELECT name, os, app FROM sync_machines WHERE id=?", [.text(machine.id)]) {
            UsageMachine(id: machine.id, name: $0.text(0), os: $0.text(1), app: $0.text(2))
        }.first
        if old == machine {
            try database.prepare("UPDATE sync_machines SET seen=max(seen, ?) WHERE id=?")
                .run([.real(now.timeIntervalSince1970), .text(machine.id)])
        } else {
            try database.prepare("INSERT OR REPLACE INTO sync_machines VALUES (?, ?, ?, ?, ?, ?)")
                .run([.text(machine.id), .text(machine.name), .text(machine.os), .text(machine.app),
                      .real(now.timeIntervalSince1970), .int(try nextSyncRevision())])
        }
    }

    /// Snapshot the authoritative local ledger. No transcript identities or file hashes cross this boundary.
    @discardableResult public func refreshSyncHistory(name: String = "This Mac", now: Date = Date(), limitDays: Int? = 35) throws -> Int64 {
        let local = try localMachine(name: name, now: now)
        let all = try machineTokens(.unified, from: Date(timeIntervalSince1970: 1_704_067_200), to: now.addingTimeInterval(86400),
                             granularity: .hour, machine: HistoryMachine.thisMac).map(UsageToken.init)
        // Only readings that were fresh when they were stored, at the time they were taken: a repeated old reading would
        // look like usage falling on another machine. Unless everything is wanted, start from the last refresh.
        let done = limitDays == nil ? 0 : try syncState("limitsRecorded").flatMap(Double.init) ?? 0
        var latest = done
        let limits = try database.query("""
            SELECT provider, subscription_id, scope, observed_at, used, window_start, window_end, recorded_at
            FROM usage_samples WHERE source != 'peer' AND stale = 0 AND slot >= ? AND recorded_at > ?
            """, [.real(limitDays.map { now.addingTimeInterval(-Double($0) * 86400).timeIntervalSince1970 } ?? 1_704_067_200), .real(done)]) { row -> UsageLimit in
            latest = max(latest, row.real(7))
            let parts = row.text(1).split(separator: ":", maxSplits: 1).map(String.init)
            return UsageLimit(provider: row.text(0), account: parts[0], quota: parts.count == 2 ? parts[1] : "main",
                              scope: row.text(2), at: row.date(3), used: row.real(4), start: row.optionalDate(5), end: row.optionalDate(6))
        }
        let valid = try UsageBundle(machine: local, sentAt: now, limits: limits, tokens: all).validated(now: now)
        return try database.transaction {
            // If a rescan removes or reattributes a local bucket, publish its zero replacement too.
            let keys = Set(valid.tokens.map(tokenKey))
            let old = try database.query("""
                SELECT hour, provider, account, scope, model, input, output, cache_read, cache_write, reasoning, requests
                FROM sync_tokens WHERE machine=?
                """, [.text(local.id)], row: readSyncToken)
            for var row in old where !keys.contains(tokenKey(row)) && row.bucket.total + row.requests > 0 {
                row.input = 0; row.output = 0; row.cacheRead = 0; row.cacheWrite = 0; row.reasoning = 0; row.requests = 0
                try putToken(row, machine: local.id, updated: now)
            }
            // Most hours never change again, and this runs every five minutes.
            let known = Dictionary(old.map { (tokenKey($0), $0) }, uniquingKeysWith: { a, _ in a })
            for row in valid.tokens where known[tokenKey(row)] != row { try putToken(row, machine: local.id, updated: now) }
            for row in valid.limits { try putLimit(row, machine: local.id, updated: now) }
            if latest > done, limitDays != nil { try setSyncState("limitsRecorded", value: String(latest)) }
            return try database.scalar("SELECT revision FROM sync_clock WHERE id=1")
        }
    }

    public func exportUsage(name: String = "This Mac", days: Int? = nil, now: Date = Date()) throws -> UsageBundle {
        try refreshSyncHistory(name: name, now: now, limitDays: days)
        let machine = try localMachine(name: name, now: now)
        let from = days.map { now.addingTimeInterval(-Double($0) * 86400).timeIntervalSince1970 } ?? 1_704_067_200
        let tokens = try database.query("""
            SELECT hour, provider, account, scope, model, input, output, cache_read, cache_write, reasoning, requests
            FROM sync_tokens WHERE machine=? AND hour>=? ORDER BY hour, provider, account, scope, model
            """, [.text(machine.id), .real(from)], row: readSyncToken)
        let limits = try database.query("""
            SELECT provider, account, quota, scope, observed, used, start, end
            FROM sync_limits WHERE machine=? AND slot>=? ORDER BY slot, provider, account, quota
            """, [.text(machine.id), .real(from)], row: readSyncLimit)
        return try UsageBundle(machine: machine, sentAt: now, limits: limits, tokens: tokens).validated(now: now)
    }

    public func importUsage(_ bundle: UsageBundle, config: RingBarConfig, now: Date = Date()) throws -> UsageImportResult {
        let bundle = try bundle.validated(now: now)
        let local = try localMachine(name: config.sync?.name ?? "This Mac", now: now)
        var result = UsageImportResult()
        result.rejected = bundle.rejected
        guard bundle.machine.id != local.id else { return result }
        return try database.transaction {
            try remember(bundle.machine, now: now)
            for row in bundle.tokens {
                try putToken(row, machine: bundle.machine.id, updated: bundle.sentAt)
                result.accepted.tokens += 1
            }
            for row in bundle.limits {
                try putLimit(row, machine: bundle.machine.id, updated: bundle.sentAt)
                // Only the retained value can fill a gap: an out-of-order upload cannot revive an obsolete reading.
                if let retained = try database.query("""
                    SELECT provider, account, quota, scope, observed, used, start, end FROM sync_limits
                    WHERE machine=? AND provider=? AND account=? AND quota=? AND slot=?
                    """, [.text(bundle.machine.id), .text(row.provider), .text(row.account), .text(row.quota),
                          .real(HistorySample.slot(row.at).timeIntervalSince1970)], row: readSyncLimit).first {
                    try fillGap(retained, machine: bundle.machine.id, config: config, now: now)
                }
                result.accepted.limits += 1
            }
            return result
        }
    }

    public func usageChanges(since: Int64, excluding: String? = nil, only: String? = nil,
                             through: Int64 = Int64.max, limit: Int = UsageBundle.batchRows,
                             limitsSince: Date? = nil) throws -> UsageChanges {
        guard since >= 0, through >= since, (1...UsageBundle.batchRows).contains(limit) else {
            throw UsageSyncError.invalid("invalid revision or page size")
        }
        let predicate = "revision>? AND revision<=?" + (excluding == nil ? "" : " AND machine!=?") + (only == nil ? "" : " AND machine=?")
        var args: [HistoryDatabase.Value] = [.int(since), .int(through)]
        if let excluding { args.append(.text(excluding)) }
        if let only { args.append(.text(only)) }
        let rows = try database.query("""
            SELECT machine, updated, revision, kind, payload FROM (
              SELECT machine, updated, revision, 'token' AS kind,
                json_object('hour', hour, 'provider', provider, 'account', account, 'scope', scope, 'model', model,
                  'input', input, 'output', output, 'cacheRead', cache_read, 'cacheWrite', cache_write,
                  'reasoning', reasoning, 'requests', requests) AS payload
              FROM sync_tokens WHERE \(predicate)
              UNION ALL
              SELECT machine, updated, revision, 'limit',
                json_object('provider', provider, 'account', account, 'quota', quota, 'scope', scope,
                  'at', observed, 'used', used, 'start', start, 'end', end)
              FROM sync_limits WHERE \(predicate) AND slot>=?
              UNION ALL
              SELECT machine, updated, revision, 'machine', '{}' FROM (
                SELECT id AS machine, seen AS updated, revision FROM sync_machines
              ) WHERE \(predicate)
            ) ORDER BY revision LIMIT ?
            """, args + args + [.real(limitsSince?.timeIntervalSince1970 ?? 0)] + args + [.int(Int64(limit + 1))]) {
                ($0.text(0), $0.date(1), $0.int(2), $0.text(3), $0.text(4))
            }
        let machines = try database.query("SELECT id, name, os, app FROM sync_machines") {
            UsageMachine(id: $0.text(0), name: $0.text(1), os: $0.text(2), app: $0.text(3))
        }
        let byID = Dictionary(uniqueKeysWithValues: machines.map { ($0.id, $0) })
        var bundles: [UsageBundle] = []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        for (id, updated, _, kind, payload) in rows.prefix(limit) {
            guard let machine = byID[id] else { throw UsageSyncError.invalid("missing machine") }
            if bundles.last?.machine.id != id || bundles.last?.sentAt != updated {
                bundles.append(UsageBundle(machine: machine, sentAt: updated))
            }
            let index = bundles.count - 1
            if kind == "token" { bundles[index].tokens.append(try decoder.decode(UsageToken.self, from: Data(payload.utf8))) }
            else if kind == "limit" { bundles[index].limits.append(try decoder.decode(UsageLimit.self, from: Data(payload.utf8))) }
        }
        let revision = try rows.prefix(limit).last?.2 ?? min(through, database.scalar("SELECT revision FROM sync_clock WHERE id=1"))
        return UsageChanges(bundles: bundles, revision: max(since, revision), more: rows.count > limit)
    }

    public func machines(_ filter: ScopeFilter, from: Date, to: Date) async throws -> [HistoryMachine] {
        let localID = try syncState("machine")
        let localTokens = try machineTokens(filter, from: from, to: to, granularity: .hour, machine: HistoryMachine.thisMac)
        var result = [HistoryMachine(id: localID ?? HistoryMachine.thisMac, name: "This Mac", local: true,
                                     lastSeen: nil, rows: Int64(localTokens.count), tokens: localTokens.reduce(0) { $0 + $1.total })]
        let localLimits = try database.query("SELECT count(*) FROM usage_samples WHERE source!='peer' AND slot>=? AND slot<?\(Self.scopeClause(filter))",
                                             Self.bounds(from, to)) { $0.int(0) }.first ?? 0
        result[0].rows += localLimits
        guard try hasSyncTables() else { return result }
        let peers = try database.query("SELECT id, name, seen FROM sync_machines ORDER BY name, id") { ($0.text(0), $0.text(1), $0.date(2)) }
        for (id, name, seen) in peers {
            if id == localID { result[0].name = name; result[0].lastSeen = seen; continue }
            let values = try database.query("""
                SELECT count(*), coalesce(sum(input+output+cache_read+cache_write), 0) FROM sync_tokens
                WHERE machine=? AND hour>=? AND hour<?\(Self.scopeClause(filter))
                """, [.text(id)] + Self.bounds(from, to)) { ($0.int(0), $0.int(1)) }.first!
            let limits = try database.query("""
                SELECT count(*) FROM sync_limits WHERE machine=? AND slot>=? AND slot<?\(Self.scopeClause(filter))
                """, [.text(id)] + Self.bounds(from, to)) { $0.int(0) }.first ?? 0
            result.append(HistoryMachine(id: id, name: name, local: false, lastSeen: seen, rows: values.0 + limits, tokens: values.1))
        }
        return result
    }

    public func removePeer(_ id: String) throws {
        guard id != (try syncState("machine")) else { throw UsageSyncError.invalid("cannot remove this machine") }
        try database.transaction {
            try database.prepare("""
                DELETE FROM usage_samples WHERE source='peer' AND (subscription_id, slot) IN
                  (SELECT subscription, slot FROM sync_backfills WHERE machine=?)
                """).run([.text(id)])
            try database.prepare("DELETE FROM sync_backfills WHERE machine=?").run([.text(id)])
            for table in ["sync_tokens", "sync_limits"] {
                try database.prepare("DELETE FROM \(table) WHERE machine=?").run([.text(id)])
            }
            try database.prepare("DELETE FROM sync_machines WHERE id=?").run([.text(id)])
        }
    }

    private func fillGap(_ row: UsageLimit, machine: String, config: RingBarConfig, now: Date) throws {
        let candidates = config.enabledRings.flatMap { ring in
            ring.subscriptions.filter { $0.provider.rawValue == row.provider && config.scope(of: $0, in: ring).rawValue == row.scope }
        }
        let mapped = config.sync?.accounts[row.provider + ":" + row.account]
        let sub = candidates.first { $0.id == row.account } ?? candidates.first { $0.id == mapped } ?? (candidates.count == 1 ? candidates[0] : nil)
        guard let sub, let provider = ProviderKind(rawValue: row.provider), let scope = Scope(rawValue: row.scope) else { return }
        let id = row.quota == "main" ? sub.id : sub.id + ":" + row.quota
        guard HistoryIdentifier.validate(id) != nil else { return }
        let slot = HistorySample.slot(row.at)
        let near = try database.query("""
            SELECT count(*) FROM usage_samples WHERE subscription_id=? AND backfilled=0 AND abs(slot-?)<=600
              AND ((window_start IS NULL AND ? IS NULL AND window_end IS NULL AND ? IS NULL)
                OR (abs(window_start-?)<=600 AND abs(window_end-?)<=600))
            """, [.text(id), .real(slot.timeIntervalSince1970), .optional(row.start?.timeIntervalSince1970),
                  .optional(row.end?.timeIntervalSince1970), .optional(row.start?.timeIntervalSince1970),
                  .optional(row.end?.timeIntervalSince1970)]) { $0.int(0) }.first ?? 0
        guard near == 0 else { return }
        let point = UsagePoint(subscriptionID: id, at: slot, observedAt: row.at, used: row.used,
                               windowStart: row.start, windowEnd: row.end, backfilled: true)
        let sample = HistorySample(point: point, recordedAt: now, provider: provider, scope: scope, source: "peer", plan: nil, catchUp: nil)
        try database.prepare(HistorySample.insert).run(sample.values)
        let selected = try database.query("SELECT source, observed_at, used FROM usage_samples WHERE subscription_id=? AND slot=?",
                                          [.text(id), .real(slot.timeIntervalSince1970)]) { ($0.text(0), $0.date(1), $0.real(2)) }.first
        if let selected, selected.0 == "peer", selected.1 == row.at, selected.2 == row.used {
            try database.prepare("INSERT OR REPLACE INTO sync_backfills VALUES (?, ?, ?)")
                .run([.text(id), .real(slot.timeIntervalSince1970), .text(machine)])
        }
    }

    private func tokenKey(_ row: UsageToken) -> [String] {
        [String(row.hour.timeIntervalSince1970), row.provider, row.account, row.scope, row.model]
    }

    private func putToken(_ row: UsageToken, machine: String, updated: Date) throws {
        let key: [HistoryDatabase.Value] = [.text(machine), .real(row.hour.timeIntervalSince1970), .text(row.provider),
                                          .text(row.account), .text(row.scope), .text(row.model)]
        let old = try database.query("""
            SELECT hour, provider, account, scope, model, input, output, cache_read, cache_write, reasoning, requests, updated
            FROM sync_tokens WHERE machine=? AND hour=? AND provider=? AND account=? AND scope=? AND model=?
            """, key) { (readSyncToken($0), $0.date(11)) }.first
        if old?.0 == row {
            try database.prepare("UPDATE sync_tokens SET updated=max(updated, ?) WHERE machine=? AND hour=? AND provider=? AND account=? AND scope=? AND model=?")
                .run([.real(updated.timeIntervalSince1970)] + key)
            return
        }
        guard old == nil || old!.1 <= updated else { return }
        try database.prepare("INSERT OR REPLACE INTO sync_tokens VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)")
            .run(key + [.int(row.input), .int(row.output), .int(row.cacheRead), .int(row.cacheWrite), .int(row.reasoning),
                        .int(row.requests), .real(updated.timeIntervalSince1970), .int(try nextSyncRevision())])
    }

    private func putLimit(_ row: UsageLimit, machine: String, updated: Date) throws {
        let key: [HistoryDatabase.Value] = [.text(machine), .text(row.provider), .text(row.account), .text(row.quota),
                                          .real(HistorySample.slot(row.at).timeIntervalSince1970)]
        let old = try database.query("""
            SELECT provider, account, quota, scope, observed, used, start, end, updated FROM sync_limits
            WHERE machine=? AND provider=? AND account=? AND quota=? AND slot=?
            """, key) { (readSyncLimit($0), $0.date(8)) }.first
        if old?.0 == row {
            try database.prepare("UPDATE sync_limits SET updated=max(updated, ?) WHERE machine=? AND provider=? AND account=? AND quota=? AND slot=?")
                .run([.real(updated.timeIntervalSince1970)] + key)
            return
        }
        guard old == nil || old!.1 <= updated else { return }
        try database.prepare("INSERT OR REPLACE INTO sync_limits VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)")
            .run(key + [.text(row.scope), .real(row.at.timeIntervalSince1970), .real(row.used),
                        .optional(row.start?.timeIntervalSince1970), .optional(row.end?.timeIntervalSince1970),
                        .real(updated.timeIntervalSince1970), .int(try nextSyncRevision())])
    }
}

private func readSyncToken(_ r: HistoryDatabase.Row) -> UsageToken {
    UsageToken(TokenBucket(start: r.date(0), provider: r.text(1), account: r.text(2), scope: Scope(rawValue: r.text(3))!,
                           model: r.text(4), input: r.int(5), output: r.int(6), cacheRead: r.int(7), cacheWrite: r.int(8),
                           reasoning: r.int(9), requests: r.int(10)))
}

private func readSyncLimit(_ r: HistoryDatabase.Row) -> UsageLimit {
    UsageLimit(provider: r.text(0), account: r.text(1), quota: r.text(2), scope: r.text(3), at: r.date(4), used: r.real(5),
               start: r.optionalDate(6), end: r.optionalDate(7))
}
