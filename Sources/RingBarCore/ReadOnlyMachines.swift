import Foundation

extension ReadOnlyHistory {
    public func lastUsageContact() async throws -> Date? {
        guard let store = try store(), let value = try await store.syncState("lastContact"), let seconds = Double(value), seconds.isFinite else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    public func tokens(_ filter: ScopeFilter, from: Date, to: Date, granularity: TokenGranularity,
                       machine: String?) async throws -> [TokenBucket] {
        guard let store = try store() else { return [] }
        return try await store.tokens(filter, from: from, to: to, granularity: granularity, machine: machine)
    }

    public func coverage(_ filter: ScopeFilter, machine: String?) async throws -> HistoryCoverage {
        guard let store = try store() else { return HistoryCoverage() }
        return try await store.coverage(filter, machine: machine)
    }

    public func machines(_ filter: ScopeFilter, from: Date, to: Date) async throws -> [HistoryMachine] {
        guard let store = try store() else { return [] }
        return try await store.machines(filter, from: from, to: to)
    }
}
