import Foundation
import CryptoKit

public struct ReportHealth: Hashable, Sendable {
    public var attempted: Date
    public var succeeded: Date?
    public var message: String?
}

struct MeterEvent: Sendable {
    let identity: Data
    var bucket: TokenBucket
    /// Set when one call has an entry per model. An import replaces all of them, also those of a model it no longer names.
    let group: String?

    static func hash(_ id: String) -> Data { Data(SHA256.hash(data: Data(id.utf8))) }

    init(_ id: String, _ bucket: TokenBucket) {
        identity = Self.hash(id)
        self.bucket = bucket
        group = nil
    }

    /// One model's part of a call.
    init(group: String, _ bucket: TokenBucket) {
        identity = Self.member(group, bucket.model)
        self.bucket = bucket
        self.group = group
    }

    static func member(_ group: String, _ model: String) -> Data { hash(group + ":" + HistoryIdentifier.model(model)) }
}

extension HistoryStore {
    func reportHealth() throws -> [String: ReportHealth] {
        let rows = try database.query("SELECT account, attempted, succeeded, message FROM report_health") {
            ($0.text(0), ReportHealth(attempted: $0.date(1), succeeded: $0.optionalDate(2), message: $0.optionalText(3)))
        }
        return Dictionary(uniqueKeysWithValues: rows)
    }

    func stamp(for file: Data) throws -> String? {
        try database.query("SELECT stamp FROM local_stamps WHERE file=?", [.blob(file)]) { $0.text(0) }.first
    }

    /// Corrections replace counts. Historical ownership stays with the profile that first recorded each call.
    func importEvents(_ events: [MeterEvent], file: Data? = nil, stamp: String? = nil,
                      report: String? = nil, now: Date = Date(), failure: String? = nil) throws {
        try database.transaction {
            let remove = try database.prepare("DELETE FROM metered_calls WHERE provider=? AND identity=?")
            for (provider, parts) in Dictionary(grouping: events.filter { $0.group != nil }, by: \.bucket.provider) {
                let models = try database.query("SELECT DISTINCT model FROM metered_calls WHERE provider=?", [.text(provider)]) { $0.text(0) }
                let current = Set(parts.map(\.identity))
                for group in Set(parts.compactMap(\.group)) {
                    for stale in models.map({ MeterEvent.member(group, $0) }) where !current.contains(stale) {
                        try remove.run([.text(provider), .blob(stale)])
                    }
                }
            }
            let insert = try database.prepare("""
                INSERT INTO metered_calls VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(provider,identity) DO UPDATE SET
                  model=excluded.model, hour=excluded.hour, input=excluded.input, output=excluded.output,
                  cache_read=excluded.cache_read, cache_write=excluded.cache_write,
                  requests=excluded.requests, usd=excluded.usd
                """)
            for event in events {
                let b = event.bucket
                guard b.start.timeIntervalSince1970 > 0, b.start.timeIntervalSince1970 < 4_102_444_800,
                      [b.input,b.output,b.cacheRead,b.cacheWrite,b.requests].allSatisfy({ (0...1_000_000_000_000_000).contains($0) }),
                      (b.estimatedUSD ?? 0).isFinite, (b.estimatedUSD ?? 0) >= 0 else { continue }
                try insert.run([.text(b.provider), .blob(event.identity), .text(b.account), .text(b.scope.rawValue),
                                .int(Int64(b.start.timeIntervalSince1970 / 3600) * 3600), .text(HistoryIdentifier.model(b.model)),
                                .int(b.input), .int(b.output), .int(b.cacheRead), .int(b.cacheWrite), .int(b.requests),
                                .optional(b.estimatedUSD)])
            }
            if let file, let stamp {
                try database.prepare("INSERT OR REPLACE INTO local_stamps VALUES (?,?)").run([.blob(file), .text(stamp)])
            }
            if let report {
                try database.prepare("""
                    INSERT INTO report_health VALUES (?, ?, ?, ?)
                    ON CONFLICT(account) DO UPDATE SET attempted=excluded.attempted,
                    succeeded=coalesce(excluded.succeeded,report_health.succeeded), message=excluded.message
                    """).run([.text(report), .real(now.timeIntervalSince1970),
                              .optional(failure == nil ? now.timeIntervalSince1970 : nil), .optional(failure)])
            }
        }
    }
}
