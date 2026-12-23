import Foundation

/// The dashboard's view of the history file: opened read-only for each query, so it never creates, migrates or scans,
/// and it works before the recorder has written the first sample (a missing file reads as empty history).
public struct ReadOnlyHistory: HistoryReading {
    public let settings: HistorySettings
    public let home: URL

    public init(settings: HistorySettings, home: URL) {
        self.settings = settings
        self.home = home
    }

    /// Nil when history is off or the file doesn't exist yet.
    func store() throws -> HistoryStore? {
        guard settings.enabled else { return nil }
        do {
            return try HistoryStore(settings: settings, home: home, readOnly: true)
        } catch HistoryStoreError.missing {
            return nil
        }
    }

    public func usage(_ filter: ScopeFilter, from: Date, to: Date, resolution: TimeInterval?) async throws -> [UsagePoint] {
        guard let store = try store() else { return [] }
        return try await store.usage(filter, from: from, to: to, resolution: resolution)
    }

    public func tokens(_ filter: ScopeFilter, from: Date, to: Date,
                       granularity: TokenGranularity) async throws -> [TokenBucket] {
        guard let store = try store() else { return [] }
        return try await store.tokens(filter, from: from, to: to, granularity: granularity)
    }

    public func windowOutcomes(_ filter: ScopeFilter, limit: Int, now: Date) async throws -> [WindowOutcome] {
        guard let store = try store() else { return [] }
        return try await store.windowOutcomes(filter, limit: limit, now: now)
    }

    public func resets(_ filter: ScopeFilter, from: Date, to: Date) async throws -> [ResetEvent] {
        guard let store = try store() else { return [] }
        return try await store.resets(filter, from: from, to: to)
    }

    /// The last reading of every limit, for the reset detector after a restart.
    public func latestMarks(since: Date) async throws -> [String: ResetLog.Mark] {
        guard let store = try store() else { return [:] }
        return try await store.latestMarks(since: since)
    }

    /// What has been told about the pace of every open window, for the same.
    public func paceArming(for marks: [String: ResetLog.Mark], now: Date) async throws -> [String: PaceArming] {
        guard let store = try store() else { return [:] }
        return try await store.paceArming(for: marks, now: now)
    }

    /// How many manual resets each account had, whenever that changed.
    public func creditMarks() async throws -> [String: [CreditMark]] {
        guard let store = try store() else { return [:] }
        return try await store.creditMarks()
    }

    public func coverage(_ filter: ScopeFilter) async throws -> HistoryCoverage {
        guard let store = try store() else { return HistoryCoverage() }
        return try await store.coverage(filter)
    }
}
