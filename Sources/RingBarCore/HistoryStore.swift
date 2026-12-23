import Darwin
import Foundation
import SQLite3

public enum HistoryStoreError: Error, Equatable, CustomStringConvertible {
    case unsafePath(String)
    case missing
    case unrelatedDatabase
    case unsupportedVersion(Int64)
    case sqlite(Int32)

    public var description: String {
        switch self {
        case .unsafePath(let reason): "unsafe history path (\(reason))"
        case .missing: "no history database"
        case .unrelatedDatabase: "the file is a different SQLite database"
        case .unsupportedVersion(let version): "unsupported history schema version \(version)"
        case .sqlite(let code): "history SQLite error \(code) (\(String(cString: sqlite3_errstr(code))))"
        }
    }
}

// SQLite handles stay inside the actor after initialization. Statements are finalized before each operation returns.
final class HistoryDatabase {
    private let handle: OpaquePointer
    private static let applicationID: Int64 = 0x52474248

    init(url: URL, readOnly: Bool, immutable: Bool) throws {
        let mode = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE
        let filename = immutable ? url.absoluteString + "?immutable=1" : url.path
        let flags = mode | SQLITE_OPEN_NOFOLLOW | SQLITE_OPEN_PRIVATECACHE | (immutable ? SQLITE_OPEN_URI : 0)
        var db: OpaquePointer?
        let code = sqlite3_open_v2(filename, &db, flags, nil)
        guard code == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            throw HistoryStoreError.sqlite(code)
        }
        handle = db
        sqlite3_busy_timeout(db, 5_000)
    }

    deinit { sqlite3_close(handle) }

    func configure(readOnly: Bool, allowEmpty: Bool) throws {
        try execute("PRAGMA trusted_schema = OFF")
        if readOnly {
            try execute("PRAGMA query_only = ON")
            try checkIdentity(allowEmpty: false)
        } else {
            // Check the file before making persistent changes, and hold a write lock across identity and migration.
            try transaction {
                try checkIdentity(allowEmpty: allowEmpty)
                if try scalar("PRAGMA user_version") == 0 {
                    try execute(Self.schema)
                    try execute("PRAGMA application_id = \(Self.applicationID)")
                    try execute("PRAGMA user_version = 1")
                }
                try execute("""
                    CREATE TABLE IF NOT EXISTS metered_calls (
                      provider TEXT NOT NULL, identity BLOB NOT NULL, account TEXT NOT NULL, scope TEXT NOT NULL,
                      hour INTEGER NOT NULL, model TEXT NOT NULL, input INTEGER NOT NULL, output INTEGER NOT NULL,
                      cache_read INTEGER NOT NULL, cache_write INTEGER NOT NULL, requests INTEGER NOT NULL, usd REAL,
                      PRIMARY KEY(provider, identity)
                    ) WITHOUT ROWID;
                    CREATE INDEX IF NOT EXISTS metered_by_hour ON metered_calls(hour);
                    CREATE TABLE IF NOT EXISTS report_health (
                      account TEXT PRIMARY KEY, attempted REAL NOT NULL, succeeded REAL, message TEXT
                    ) WITHOUT ROWID;
                    CREATE TABLE IF NOT EXISTS local_stamps (
                      file BLOB PRIMARY KEY, stamp TEXT NOT NULL
                    ) WITHOUT ROWID;
                    CREATE TABLE IF NOT EXISTS claude_request_aliases (
                      alias BLOB NOT NULL, content_key BLOB NOT NULL, is_message INTEGER NOT NULL,
                      PRIMARY KEY (alias, content_key)
                    ) WITHOUT ROWID;
                    CREATE INDEX IF NOT EXISTS claude_alias_by_content ON claude_request_aliases(content_key);
                    """)
                try execute(Self.syncSchema)
            }
            guard try query("PRAGMA journal_mode = WAL", row: { $0.text(0) }).first == "wal" else {
                throw HistoryStoreError.sqlite(SQLITE_ERROR)
            }
            try execute("PRAGMA synchronous = NORMAL")
        }
    }

    private func checkIdentity(allowEmpty: Bool) throws {
        let id = try scalar("PRAGMA application_id")
        let version = try scalar("PRAGMA user_version")
        if allowEmpty, id == 0, version == 0,
           try scalar("SELECT count(*) FROM sqlite_schema") == 0 { return }
        guard id == Self.applicationID else { throw HistoryStoreError.unrelatedDatabase }
        guard version == 1 else { throw HistoryStoreError.unsupportedVersion(version) }
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func execute(_ sql: String) throws {
        let code = sqlite3_exec(handle, sql, nil, nil, nil)
        guard code == SQLITE_OK else { throw HistoryStoreError.sqlite(code) }
    }

    enum Value {
        case int(Int64), real(Double), text(String), blob(Data), null

        static func optional(_ value: Double?) -> Self { value.map(Value.real) ?? .null }
        static func optional(_ value: String?) -> Self { value.map(Value.text) ?? .null }
    }

    struct Row {
        fileprivate let statement: OpaquePointer

        func int(_ index: Int32) -> Int64 { sqlite3_column_int64(statement, index) }
        func real(_ index: Int32) -> Double { sqlite3_column_double(statement, index) }
        func text(_ index: Int32) -> String {
            sqlite3_column_text(statement, index).map { String(cString: $0) } ?? ""
        }
        func optionalText(_ index: Int32) -> String? {
            sqlite3_column_type(statement, index) == SQLITE_NULL ? nil : text(index)
        }
        func optionalReal(_ index: Int32) -> Double? {
            sqlite3_column_type(statement, index) == SQLITE_NULL ? nil : real(index)
        }
        func blob(_ index: Int32) -> Data {
            guard let bytes = sqlite3_column_blob(statement, index) else { return Data() }
            return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, index)))
        }
        func date(_ index: Int32) -> Date { Date(timeIntervalSince1970: real(index)) }
        func optionalDate(_ index: Int32) -> Date? { optionalReal(index).map(Date.init(timeIntervalSince1970:)) }
    }

    func prepare(_ sql: String) throws -> Statement {
        var statement: OpaquePointer?
        let code = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard code == SQLITE_OK, let statement else { throw HistoryStoreError.sqlite(code) }
        return Statement(statement)
    }

    final class Statement {
        private let handle: OpaquePointer
        private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        fileprivate init(_ handle: OpaquePointer) { self.handle = handle }
        deinit { sqlite3_finalize(handle) }

        func run(_ values: [Value]) throws {
            try each(values) { _ in }
        }

        func each(_ values: [Value], row: (Row) throws -> Void) throws {
            defer {
                sqlite3_reset(handle)
                sqlite3_clear_bindings(handle)
            }
            precondition(sqlite3_bind_parameter_count(handle) == values.count)
            for (offset, value) in values.enumerated() {
                let index = Int32(offset + 1)
                let code: Int32 = switch value {
                case .int(let n): sqlite3_bind_int64(handle, index, n)
                case .real(let n): sqlite3_bind_double(handle, index, n)
                case .text(let s): sqlite3_bind_text(handle, index, s, -1, Self.transient)
                case .blob(let data):
                    data.withUnsafeBytes {
                        sqlite3_bind_blob(handle, index, $0.baseAddress, Int32($0.count), Self.transient)
                    }
                case .null: sqlite3_bind_null(handle, index)
                }
                guard code == SQLITE_OK else { throw HistoryStoreError.sqlite(code) }
            }
            while true {
                let code = sqlite3_step(handle)
                if code == SQLITE_DONE { return }
                guard code == SQLITE_ROW else { throw HistoryStoreError.sqlite(code) }
                try row(Row(statement: handle))
            }
        }
    }

    func query<T>(_ sql: String, _ values: [Value] = [], row: (Row) throws -> T) throws -> [T] {
        var results: [T] = []
        try prepare(sql).each(values) { results.append(try row($0)) }
        return results
    }

    func scalar(_ sql: String) throws -> Int64 { try query(sql) { $0.int(0) }.first ?? 0 }

    private static let schema = """
        CREATE TABLE usage_samples (
          subscription_id TEXT NOT NULL, slot INTEGER NOT NULL, observed_at REAL NOT NULL,
          recorded_at REAL NOT NULL, provider TEXT NOT NULL, scope TEXT NOT NULL,
          used REAL NOT NULL, window_start REAL, window_end REAL, source TEXT NOT NULL, plan TEXT,
          status TEXT, catch_up REAL, attention REAL, backfilled INTEGER NOT NULL, stale INTEGER NOT NULL,
          PRIMARY KEY (subscription_id, slot)
        ) WITHOUT ROWID;
        CREATE INDEX usage_by_slot ON usage_samples(slot, subscription_id);
        CREATE INDEX usage_by_window ON usage_samples(subscription_id, window_end, window_start, slot);

        CREATE TABLE claude_requests (
          request BLOB PRIMARY KEY, content_key BLOB NOT NULL UNIQUE,
          account TEXT NOT NULL, scope TEXT NOT NULL, model TEXT NOT NULL,
          observed_at REAL NOT NULL, hour INTEGER NOT NULL, input INTEGER NOT NULL, output INTEGER NOT NULL,
          cache_read INTEGER NOT NULL, cache_write INTEGER NOT NULL
        ) WITHOUT ROWID;
        CREATE INDEX claude_by_hour ON claude_requests(hour);

        CREATE TABLE codex_streams (
          stream BLOB PRIMARY KEY, revision BLOB NOT NULL, path_hash BLOB NOT NULL, state BLOB NOT NULL
        ) WITHOUT ROWID;
        CREATE TABLE codex_contributions (
          stream BLOB NOT NULL, revision BLOB NOT NULL, hour INTEGER NOT NULL, model TEXT NOT NULL,
          account TEXT NOT NULL, scope TEXT NOT NULL, input INTEGER NOT NULL, output INTEGER NOT NULL,
          cache_read INTEGER NOT NULL, cache_write INTEGER NOT NULL, reasoning INTEGER NOT NULL,
          requests INTEGER NOT NULL,
          PRIMARY KEY (stream, revision, hour, model, account, scope)
        ) WITHOUT ROWID;
        CREATE INDEX codex_by_hour ON codex_contributions(hour);
        CREATE TABLE codex_checkpoints (
          stream BLOB NOT NULL, revision BLOB NOT NULL, event INTEGER NOT NULL, chain BLOB NOT NULL,
          PRIMARY KEY (stream, revision, event)
        ) WITHOUT ROWID;

        CREATE TABLE scan_files (
          path_hash BLOB PRIMARY KEY, source TEXT NOT NULL, device INTEGER NOT NULL, inode INTEGER NOT NULL,
          size INTEGER NOT NULL, offset INTEGER NOT NULL, mtime REAL NOT NULL, state BLOB NOT NULL
        ) WITHOUT ROWID;
        CREATE VIEW token_buckets AS
          SELECT hour, 'claude' AS provider, account, scope, model, input, output, cache_read, cache_write,
                 0 AS reasoning, 1 AS requests
          FROM claude_requests
          UNION ALL
          SELECT c.hour, 'codex', c.account, c.scope, c.model, c.input, c.output, c.cache_read, c.cache_write,
                 c.reasoning, c.requests
          FROM codex_contributions AS c
          JOIN codex_streams AS s ON s.stream = c.stream AND s.revision = c.revision;
        """
}

/// Strings from logs or source adapters pass through this ASCII identifier whitelist before storage.
enum HistoryIdentifier {
    static func validate(_ value: String) -> String? {
        let bytes = value.utf8
        guard (1...80).contains(bytes.count), bytes.allSatisfy({
            switch $0 {
            case 48...57, 65...90, 97...122, 45, 46, 47, 58, 64, 95: true
            default: false
            }
        }) else { return nil }
        return value
    }

    static func model(_ value: String) -> String {
        guard let value = validate(value), !value.hasPrefix("/"), !value.hasPrefix("."), !value.contains(".."),
              !value.split(separator: "/").contains("."),
              value.utf8.filter({ $0 == 47 }).count <= 1 else { return "unknown-model" }
        return value
    }

    static func source(_ value: String) -> String {
        switch value.lowercased() {
        case "codex rollouts", "rollouts": "rollouts"
        case "codex app-server", "app-server": "app-server"
        case "t3 logs", "t3-logs": "t3-logs"
        case "claude code /usage", "claude-cli": "claude-cli"
        case "claude statusline", "statusline tee", "statusline": "statusline"
        case "usage-guard cache", "usage-guard": "usage-guard"
        case "antigravity /usage", "agy": "agy"
        case "github copilot api", "copilot-api": "copilot-api"
        case "grok billing", "grok-billing": "grok-billing"
        case "grok bot cache", "grok-cache": "grok-cache"
        case "fixture": "fixture"
        case "peer": "peer"
        default: "unknown-source"
        }
    }

    static func plan(_ value: String) -> String? {
        let id = value.lowercased()
        switch id {
        case "free", "go", "plus", "pro", "max", "max_5x", "max_20x", "ultra", "prolite", "pro_100", "pro_200", "pro_500", "team", "business",
             "enterprise", "edu", "super", "supergrok", "individual", "individual_pro", "individual_max", "individual_free":
            return id
        default:
            return nil
        }
    }
}

struct HistorySample: Sendable {
    let point: UsagePoint
    let recordedAt: Date
    let provider: ProviderKind
    let scope: Scope
    let source: String
    let plan: String?
    let catchUp: Double?

    static func slot(_ time: Date) -> Date {
        Date(timeIntervalSince1970: floor(time.timeIntervalSince1970 / 300) * 300)
    }

    static let insert = """
        INSERT INTO usage_samples VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(subscription_id, slot) DO UPDATE SET
          observed_at=excluded.observed_at, recorded_at=excluded.recorded_at, provider=excluded.provider,
          scope=CASE WHEN excluded.observed_at = usage_samples.observed_at THEN usage_samples.scope ELSE excluded.scope END,
          used=excluded.used, window_start=excluded.window_start, window_end=excluded.window_end,
          source=excluded.source, plan=excluded.plan, status=excluded.status, catch_up=excluded.catch_up,
          attention=excluded.attention, backfilled=excluded.backfilled, stale=excluded.stale
        WHERE excluded.backfilled < usage_samples.backfilled OR
          (excluded.backfilled = usage_samples.backfilled AND
            (excluded.observed_at > usage_samples.observed_at OR
              (excluded.backfilled = 0 AND excluded.observed_at = usage_samples.observed_at AND
                excluded.recorded_at > usage_samples.recorded_at)))
        """

    var values: [HistoryDatabase.Value] {
        [
            .text(point.subscriptionID), .int(Int64(point.at.timeIntervalSince1970)),
            .real(point.observedAt.timeIntervalSince1970), .real(recordedAt.timeIntervalSince1970),
            .text(provider.rawValue), .text(scope.rawValue), .real(point.used),
            .optional(point.windowStart?.timeIntervalSince1970), .optional(point.windowEnd?.timeIntervalSince1970),
            .text(HistoryIdentifier.source(source)), .optional(plan.flatMap(HistoryIdentifier.plan)), .optional(point.status),
            .optional(catchUp), .optional(point.attention), .int(point.backfilled ? 1 : 0), .int(point.stale ? 1 : 0),
        ]
    }
}

public actor HistoryStore: HistoryReading {
    public nonisolated let url: URL
    private let calendar: Calendar
    let database: HistoryDatabase

    public static func defaultURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        let folder = Bundle.main.bundleIdentifier == "me.jkdev.RingBar.dev" ? "RingBar-dev" : "RingBar"
        return home.appendingPathComponent("Library/Application Support/\(folder)/history.sqlite")
    }

    public init(settings: HistorySettings = HistorySettings(), home: URL = FileManager.default.homeDirectoryForCurrentUser,
                readOnly: Bool = false, timeZone: TimeZone = .current) throws {
        let path = settings.path.map { PathGuard.expand($0, home: home) } ?? Self.defaultURL(home: home).path
        guard path.hasPrefix("/"), !path.utf8.contains(0) else {
            throw HistoryStoreError.unsafePath("expected an absolute file path")
        }
        guard !PathGuard.hasForbiddenComponent(path) else { throw HistoryStoreError.unsafePath("client account folder") }
        let url = try Self.databaseURL(path, createParents: !readOnly)
        let existing = try Self.checkRegular(url.path)
        let allowEmpty = FileStat.lstat(url.path)?.size ?? 0 == 0
        if readOnly, !existing { throw HistoryStoreError.missing }
        let sidecars = [url.path + "-wal", url.path + "-shm", url.path + "-journal"]
        let existingSidecars = try sidecars.map(Self.checkRegular)
        if readOnly, existingSidecars[0], !existingSidecars[1],
           (FileStat.lstat(sidecars[0])?.size ?? 0) > 0 {
            throw HistoryStoreError.unsafePath("a pending WAL needs its shared memory file to be read safely")
        }
        // SQLite normally creates WAL sidecars even for read-only connections. A quiescent database
        // can be opened as an immutable snapshot. Use locking when a writer already has both sidecars open.
        let immutable = readOnly && !(existingSidecars[0] && existingSidecars[1])

        if !readOnly, !existing {
            try Self.secure(url.path, create: true)
        }

        let database = try HistoryDatabase(url: url, readOnly: readOnly, immutable: immutable)
        // Validate the identity before changing permissions on an existing file.
        if !readOnly {
            try database.validateForWriting(allowEmpty: allowEmpty)
            try Self.secure(url.path)
            for path in sidecars where try Self.checkRegular(path) { try Self.secure(path) }
        }
        try database.configure(readOnly: readOnly, allowEmpty: allowEmpty)
        self.database = database
        self.url = url
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.calendar = calendar
    }

    private static func databaseURL(_ path: String, createParents: Bool) throws -> URL {
        var standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        // Foundation uses the short spelling for these macOS directories. SQLite's NOFOLLOW also checks
        // parent components, so give it the underlying system path instead of /tmp or /var.
        if ["/tmp", "/var", "/etc"].contains(where: { standardized.hasPrefix($0 + "/") }) {
            standardized = "/private" + standardized
        }
        let url = URL(fileURLWithPath: standardized)
        let components = standardized.split(separator: "/").dropLast()
        var parent = ""
        for (index, component) in components.enumerated() {
            parent += "/" + component
            var info = Darwin.stat()
            if lstat(parent, &info) != 0 {
                guard errno == ENOENT else {
                    throw HistoryStoreError.unsafePath("could not inspect the database folder")
                }
                guard createParents else { return url }
                guard mkdir(parent, 0o700) == 0 || errno == EEXIST, lstat(parent, &info) == 0 else {
                    throw HistoryStoreError.unsafePath("could not create the database folder")
                }
            }
            guard info.st_mode & S_IFMT == S_IFDIR else {
                throw HistoryStoreError.unsafePath("parent is a symlink or not a directory")
            }
            // Only a writer needs to own the folder it creates files in; a read-only open neither creates files nor
            // changes permissions, so a copy in a shared folder such as /private/tmp can still be read.
            if createParents, index == components.count - 1, info.st_uid != geteuid() {
                throw HistoryStoreError.unsafePath("database folder is owned by another user")
            }
        }
        if createParents, components.isEmpty {
            var info = Darwin.stat()
            guard lstat("/", &info) == 0, info.st_uid == geteuid() else {
                throw HistoryStoreError.unsafePath("could not inspect the database folder")
            }
        }
        return url
    }

    private static func checkRegular(_ path: String) throws -> Bool {
        var stat = Darwin.stat()
        guard lstat(path, &stat) == 0 else {
            if errno == ENOENT { return false }
            throw HistoryStoreError.unsafePath("could not inspect file")
        }
        switch stat.st_mode & S_IFMT {
        case S_IFLNK: throw HistoryStoreError.unsafePath("symlink")
        case S_IFREG:
            guard stat.st_nlink == 1 else { throw HistoryStoreError.unsafePath("hard-linked file") }
            return true
        default: throw HistoryStoreError.unsafePath("expected a regular file")
        }
    }

    private static func secure(_ path: String, create: Bool = false) throws {
        let fd = open(path, O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | (create ? O_CREAT : 0), 0o600)
        guard fd >= 0 else { throw HistoryStoreError.unsafePath("could not secure permissions") }
        defer { close(fd) }
        var info = Darwin.stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, fchmod(fd, 0o600) == 0 else {
            throw HistoryStoreError.unsafePath("could not secure permissions")
        }
    }

    func record(_ samples: [HistorySample]) throws {
        guard !samples.isEmpty else { return }
        try database.transaction {
            let statement = try database.prepare(HistorySample.insert)
            for sample in samples { try statement.run(sample.values) }
        }
    }

    public func usage(_ filter: ScopeFilter, from: Date, to: Date, resolution: TimeInterval? = nil) throws -> [UsagePoint] {
        guard from < to else { return [] }
        let whereClause = "slot >= ? AND slot < ?" + Self.scopeClause(filter)
        let select = "subscription_id, slot, observed_at, used, window_start, window_end, status, attention, stale, backfilled"
        let sql: String
        var args: [HistoryDatabase.Value] = []
        if let resolution, resolution.isFinite, resolution > 300 {
            sql = """
                SELECT \(select) FROM (
                  SELECT \(select), row_number() OVER (
                    PARTITION BY subscription_id, floor(slot / ?) ORDER BY slot DESC
                  ) AS rank
                  FROM usage_samples WHERE \(whereClause)
                ) WHERE rank = 1 ORDER BY slot, subscription_id
                """
            args.append(.real(resolution))
        } else {
            sql = "SELECT \(select) FROM usage_samples WHERE \(whereClause) ORDER BY slot, subscription_id"
        }
        args += Self.bounds(from, to)
        return try database.query(sql, args) {
            UsagePoint(subscriptionID: $0.text(0), at: $0.date(1), observedAt: $0.date(2), used: $0.real(3),
                       windowStart: $0.optionalDate(4), windowEnd: $0.optionalDate(5), status: $0.optionalText(6),
                       attention: $0.optionalReal(7), stale: $0.int(8) != 0, backfilled: $0.int(9) != 0)
        }
    }

    /// Sources report the same reset a little differently (Codex rollouts jitter by a second, sources differ by
    /// minutes), so window ends within max(10 min, 1 % of the window) of each other are one window, represented by
    /// its latest-observed sample.
    public func windowOutcomes(_ filter: ScopeFilter, limit: Int, now: Date) throws -> [WindowOutcome] {
        guard limit > 0 else { return [] }
        let sql = """
            WITH samples AS (
              SELECT *, row_number() OVER (
                PARTITION BY subscription_id, window_start, window_end
                ORDER BY observed_at DESC, backfilled ASC, slot DESC
              ) AS sample_rank
              FROM usage_samples WHERE window_end > window_start\(Self.scopeClause(filter))
            )
            SELECT subscription_id, window_start, window_end, used, observed_at, backfilled, slot FROM samples
            WHERE sample_rank = 1 ORDER BY subscription_id, window_end DESC, window_start DESC
            """
        struct Last {
            var id: String, start: Date, end: Date, used: Double, observed: Date, backfilled: Bool, slot: Int64

            /// The better evidence of how a window ended: the later observation, then live over backfill, then the
            /// later slot.
            func beats(_ other: Last) -> Bool {
                if observed != other.observed { return observed > other.observed }
                if backfilled != other.backfilled { return !backfilled }
                return slot > other.slot
            }
        }
        let rows = try database.query(sql) {
            Last(id: $0.text(0), start: $0.date(1), end: $0.date(2), used: $0.real(3), observed: $0.date(4),
                 backfilled: $0.int(5) != 0, slot: $0.int(6))
        }
        // Rows come newest window end first. A cluster is anchored at its first (latest) end and takes every end within
        // the tolerance of that anchor, so membership doesn't depend on which sample represents the cluster.
        var windows: [Last] = []
        var anchor: (id: String, end: Date, kept: Bool)?
        var kept: [String: Int] = [:]
        for row in rows {
            let sameWindowWithin = max(600, row.end.timeIntervalSince(row.start) * 0.01)
            if let a = anchor, a.id == row.id, abs(a.end.timeIntervalSince(row.end)) <= sameWindowWithin {
                if a.kept, row.beats(windows[windows.count - 1]) { windows[windows.count - 1] = row }
                continue
            }
            let keep = kept[row.id, default: 0] < limit
            anchor = (row.id, row.end, keep)
            if keep {
                kept[row.id, default: 0] += 1
                windows.append(row)
            }
        }
        // The window that followed each one, to see which ended before its time. Windows are still grouped by id, newest first.
        var next: [String: Last] = [:]
        var successors: [Last?] = []
        for w in windows {
            successors.append(next[w.id])
            next[w.id] = w
        }
        return zip(windows, successors)
            .sorted { ($0.0.end, $1.0.id, $0.0.start) > ($1.0.end, $0.0.id, $1.0.start) }
            .map { w, next in
                let duration = w.end.timeIntervalSince(w.start)
                let tolerance = duration <= 86400 ? max(900, duration * 0.05) : max(12 * 3_600, duration * 0.05)
                let cut = next.flatMap { $0.start < w.end.addingTimeInterval(-max(600, duration * 0.01)) && $0.observed > w.observed ? $0.start : nil }
                let ending: WindowOutcome.Ending = if let cut {
                    cut.timeIntervalSince(w.observed) <= tolerance ? .early : .unknownFinal
                } else {
                    w.end > now ? .running : w.end.timeIntervalSince(w.observed) <= tolerance ? .final : .unknownFinal
                }
                return WindowOutcome(subscriptionID: w.id, windowStart: w.start, windowEnd: w.end, finalUsed: w.used,
                                     lastObservedAt: w.observed, ending: ending)
            }
    }

    /// Older read-only databases remain usable before their first write with this build.
    private func ledger(machine: String? = nil) throws -> String {
        let base = "SELECT *, NULL AS usd FROM token_buckets"
        let metered = try database.scalar("SELECT COUNT(*) FROM sqlite_schema WHERE name='metered_calls'") > 0
        let local = base + (metered ? " UNION ALL SELECT hour, provider, account, scope, model, input, output, cache_read, cache_write, 0, requests, usd FROM metered_calls" : "")
        guard try hasSyncTables() else {
            return "(\(local)\(machine == nil || machine == HistoryMachine.thisMac ? "" : " LIMIT 0"))"
        }
        let id = try syncState("machine") ?? ""
        if machine == HistoryMachine.thisMac || machine == id { return "(\(local))" }
        // Machine ids are validated before storage, and bound selectors are represented as SQL literals here.
        let escaped = (machine ?? id).replacingOccurrences(of: "'", with: "''")
        let peers = "SELECT hour, provider, account, scope, model, input, output, cache_read, cache_write, reasoning, requests, NULL AS usd FROM sync_tokens WHERE machine \(machine == nil ? "!=" : "=") '\(escaped)'"
        return "(\(machine == nil ? local + " UNION ALL " : "")\(peers))"
    }

    public func coverage(_ filter: ScopeFilter) throws -> HistoryCoverage {
        try machineCoverage(filter, machine: nil)
    }

    public func coverage(_ filter: ScopeFilter, machine: String?) async throws -> HistoryCoverage {
        try machineCoverage(filter, machine: machine)
    }

    func machineCoverage(_ filter: ScopeFilter, machine: String?) throws -> HistoryCoverage {
        let clause = Self.scopeClause(filter)
        let usage = try database.query("""
            SELECT subscription_id, min(slot) FROM usage_samples WHERE 1\(clause) GROUP BY subscription_id
            """) { ($0.text(0), $0.date(1)) }
        let tokens = try database.query("""
            SELECT provider, min(hour) FROM \(try ledger(machine: machine)) WHERE 1\(clause) GROUP BY provider
            """) { ($0.text(0), $0.date(1)) }
        var coverage = HistoryCoverage(usageSince: Dictionary(uniqueKeysWithValues: usage),
                               tokensSince: Dictionary(uniqueKeysWithValues: tokens))
        if try database.scalar("SELECT COUNT(*) FROM sqlite_schema WHERE name='report_health'") > 0 {
            coverage.reports = try reportHealth()
        }
        return coverage
    }

    public func tokens(_ filter: ScopeFilter, from: Date, to: Date, granularity: TokenGranularity) throws -> [TokenBucket] {
        try machineTokens(filter, from: from, to: to, granularity: granularity, machine: nil)
    }

    public func tokens(_ filter: ScopeFilter, from: Date, to: Date, granularity: TokenGranularity, machine: String?) async throws -> [TokenBucket] {
        try machineTokens(filter, from: from, to: to, granularity: granularity, machine: machine)
    }

    func machineTokens(_ filter: ScopeFilter, from: Date, to: Date, granularity: TokenGranularity, machine: String?) throws -> [TokenBucket] {
        guard from < to else { return [] }
        let sql = """
            SELECT hour, provider, account, scope, model, sum(input), sum(output), sum(cache_read), sum(cache_write),
                   sum(reasoning), sum(requests), sum(usd)
            FROM \(try ledger(machine: machine)) WHERE hour >= ? AND hour < ?
              AND (provider != 'claude' OR input + output + cache_read + cache_write > 0)\(Self.scopeClause(filter))
            GROUP BY hour, provider, account, scope, model
            ORDER BY hour, provider, account, model, scope
            """
        let hours: [TokenBucket] = try database.query(sql, Self.bounds(from, to)) {
            var bucket = TokenBucket(start: $0.date(0), provider: $0.text(1), account: $0.text(2), scope: Scope(rawValue: $0.text(3))!,
                        model: HistoryIdentifier.model($0.text(4)), input: $0.int(5), output: $0.int(6), cacheRead: $0.int(7),
                        cacheWrite: $0.int(8), reasoning: $0.int(9), requests: $0.int(10))
            bucket.estimatedUSD = $0.optionalReal(11)
            return bucket
        }
        struct Day: Hashable {
            let start: Date
            let provider: String
            let account: String
            let scope: Scope
            let model: String
        }
        // Merge on the sanitised key (two legacy names can both become unknown-model), per hour or per local day.
        var days: [Day: TokenBucket] = [:]
        for var bucket in hours {
            if granularity == .day { bucket.start = calendar.startOfDay(for: bucket.start) }
            let day = Day(start: bucket.start, provider: bucket.provider, account: bucket.account,
                          scope: bucket.scope, model: bucket.model)
            if days[day] == nil { days[day] = bucket } else { days[day]?.add(bucket) }
        }
        return days.values.sorted {
            ($0.start, $0.provider, $0.account, $0.model, $0.scope.rawValue) <
            ($1.start, $1.provider, $1.account, $1.model, $1.scope.rawValue)
        }
    }

    public struct SampleCount: Sendable {
        public let subscriptionID: String
        public let live: Int64
        public let backfilled: Int64
    }

    public func sampleCounts() throws -> [SampleCount] {
        try database.query("""
            SELECT subscription_id, sum(1 - backfilled), sum(backfilled)
            FROM usage_samples GROUP BY subscription_id ORDER BY subscription_id
            """) { SampleCount(subscriptionID: $0.text(0), live: $0.int(1), backfilled: $0.int(2)) }
    }

    public func sizeInBytes() -> Int64 {
        ["", "-wal", "-shm"].reduce(0) { $0 + (FileStat.lstat(url.path + $1)?.size ?? 0) }
    }

    static func scopeClause(_ filter: ScopeFilter) -> String {
        switch filter {
        case .personal: " AND scope = 'personal'"
        case .work: " AND scope = 'work'"
        case .starred, .unified: ""
        }
    }

    static func bounds(_ from: Date, _ to: Date) -> [HistoryDatabase.Value] {
        [.real(from.timeIntervalSince1970), .real(to.timeIntervalSince1970)]
    }
}

private extension HistoryDatabase {
    func validateForWriting(allowEmpty: Bool) throws { try checkIdentity(allowEmpty: allowEmpty) }
}

extension TokenBucket {
    mutating func add(_ other: TokenBucket) {
        input += other.input
        output += other.output
        cacheRead += other.cacheRead
        cacheWrite += other.cacheWrite
        reasoning += other.reasoning
        requests += other.requests
        if let value = other.estimatedUSD { estimatedUSD = (estimatedUSD ?? 0) + value }
    }
}
