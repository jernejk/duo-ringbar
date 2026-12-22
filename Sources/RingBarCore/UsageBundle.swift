import Foundation

public enum UsageSyncError: Error, Sendable, CustomStringConvertible {
    case invalid(String)
    case http(Int)

    public var description: String {
        switch self {
        case .invalid(let reason): "Usage sync: \(reason)"
        case .http(let status): "Usage sync: HTTP \(status)"
        }
    }
}

public struct UsageMachine: Codable, Sendable, Hashable {
    public var id: String
    public var name: String
    public var os: String
    public var app: String

    public init(id: String, name: String, os: String = "macOS", app: String = "RingBar") {
        self.id = id; self.name = name; self.os = os; self.app = app
    }

    var valid: Bool {
        UsageBundle.identifier(id) && [name, os, app].allSatisfy { value in
            !value.isEmpty && value.utf8.count <= 80 && value.split(separator: " ", omittingEmptySubsequences: false)
                .allSatisfy { UsageBundle.identifier(String($0)) }
        }
    }
}

public struct UsageLimit: Codable, Sendable, Equatable {
    public var provider: String
    public var account: String
    public var quota: String
    public var scope: String
    public var at: Date
    public var used: Double
    public var start: Date?
    public var end: Date?

    public init(provider: String, account: String, quota: String = "main", scope: String = "personal", at: Date,
                used: Double, start: Date? = nil, end: Date? = nil) {
        self.provider = provider; self.account = account; self.quota = quota; self.scope = scope
        self.at = at; self.used = used; self.start = start; self.end = end
    }

    func valid(now: Date) -> Bool {
        guard UsageBundle.fields(provider, account, scope), UsageBundle.identifier(quota),
              UsageBundle.time(at, now: now), used.isFinite, (0...2).contains(used) else { return false }
        // A window end may be a month ahead of its reading. Bound it relative to that reading,
        // rather than rejecting an otherwise valid current monthly quota as a future observation.
        switch (start, end) {
        case (nil, nil): return true
        case (.some(let start), .some(let end)):
            return UsageBundle.time(start, now: now) && end.timeIntervalSince1970.isFinite &&
                end > start && end.timeIntervalSince(start) <= 45 * 86400 && at >= start && at <= end &&
                end <= now.addingTimeInterval(45 * 86400)
        default: return false
        }
    }
}

public struct UsageToken: Codable, Sendable, Equatable {
    public var hour: Date
    public var provider: String
    public var account: String
    public var scope: String
    public var model: String
    public var input: Int64
    public var output: Int64
    public var cacheRead: Int64
    public var cacheWrite: Int64
    public var reasoning: Int64
    public var requests: Int64

    public init(_ bucket: TokenBucket) {
        hour = bucket.start; provider = bucket.provider; account = bucket.account; scope = bucket.scope.rawValue
        model = bucket.model; input = bucket.input; output = bucket.output; cacheRead = bucket.cacheRead
        cacheWrite = bucket.cacheWrite; reasoning = bucket.reasoning; requests = bucket.requests
    }

    func valid(now: Date) -> Bool {
        UsageBundle.fields(provider, account, scope) && UsageBundle.time(hour, now: now) &&
            hour.timeIntervalSince1970.truncatingRemainder(dividingBy: 3600) == 0 &&
            HistoryIdentifier.validate(model) != nil && HistoryIdentifier.model(model) == model && !model.contains("@") &&
            [input, output, cacheRead, cacheWrite, reasoning, requests].allSatisfy { (0...1_000_000_000_000).contains($0) } &&
            reasoning <= output
    }

    var bucket: TokenBucket {
        TokenBucket(start: hour, provider: provider, account: account, scope: Scope(rawValue: scope)!, model: model,
                    input: input, output: output, cacheRead: cacheRead, cacheWrite: cacheWrite,
                    reasoning: reasoning, requests: requests)
    }
}

public struct UsageBundle: Codable, Sendable {
    public static let maxBytes = 8 * 1024 * 1024
    public static let maxRows = 50_000
    public static let batchRows = 5_000
    public var format = "ringbar-usage"
    public var version = 1
    public var machine: UsageMachine
    public var sentAt: Date
    public var limits: [UsageLimit]
    public var tokens: [UsageToken]
    public private(set) var rejected = 0

    public init(machine: UsageMachine, sentAt: Date = Date(), limits: [UsageLimit] = [], tokens: [UsageToken] = []) {
        self.machine = machine; self.sentAt = sentAt; self.limits = limits; self.tokens = tokens
    }

    enum CodingKeys: String, CodingKey { case format, version, machine, sentAt, limits, tokens }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(String.self, forKey: .format)
        version = try c.decode(Int.self, forKey: .version)
        machine = try c.decode(UsageMachine.self, forKey: .machine)
        sentAt = try c.decode(Date.self, forKey: .sentAt)
        // Consume each row through its own decoder: a bad count or scope must not discard its neighbours.
        var l = try c.nestedUnkeyedContainer(forKey: .limits)
        var t = try c.nestedUnkeyedContainer(forKey: .tokens)
        guard (l.count ?? Self.maxRows + 1) + (t.count ?? Self.maxRows + 1) <= Self.maxRows else {
            throw UsageSyncError.invalid("too many rows")
        }
        limits = []; tokens = []
        while !l.isAtEnd {
            let row = try l.superDecoder()
            if let value = try? UsageLimit(from: row) { limits.append(value) } else { rejected += 1 }
        }
        while !t.isAtEnd {
            let row = try t.superDecoder()
            if let value = try? UsageToken(from: row) { tokens.append(value) } else { rejected += 1 }
        }
    }

    public func validated(now: Date = Date()) throws -> UsageBundle {
        guard format == "ringbar-usage", version == 1 else { throw UsageSyncError.invalid("unsupported bundle format or version") }
        guard machine.valid, Self.time(sentAt, now: now) else { throw UsageSyncError.invalid("invalid machine or send time") }
        guard limits.count + tokens.count + rejected <= Self.maxRows else { throw UsageSyncError.invalid("too many rows") }
        var result = self
        result.limits = limits.filter { $0.valid(now: now) }
        result.tokens = tokens.filter { $0.valid(now: now) }
        result.rejected += limits.count + tokens.count - result.limits.count - result.tokens.count
        return result
    }

    public static func decode(_ data: Data, now: Date = Date()) throws -> UsageBundle {
        guard data.count <= maxBytes else { throw UsageSyncError.invalid("bundle exceeds 8 MB") }
        return try decoder().decode(Self.self, from: data).validated(now: now)
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer().decode(String.self)
            guard let date = ISOTime.parse(value) else { throw UsageSyncError.invalid("invalid timestamp") }
            return date
        }
        return decoder
    }

    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var value = encoder.singleValueContainer()
            try value.encode(date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        }
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    static func identifier(_ value: String) -> Bool {
        HistoryIdentifier.validate(value) != nil && !value.contains("@") && !value.contains("/") &&
            !value.contains("..") && !value.hasPrefix(".")
    }

    static func fields(_ provider: String, _ account: String, _ scope: String) -> Bool {
        ProviderKind(rawValue: provider) != nil && Scope(rawValue: scope) != nil && identifier(account)
    }

    static func time(_ date: Date, now: Date) -> Bool {
        date.timeIntervalSince1970.isFinite && date.timeIntervalSince1970 >= 1_704_067_200 &&
            date <= now.addingTimeInterval(86400)
    }
}

public struct UsageImportResult: Codable, Sendable, Equatable {
    public struct Accepted: Codable, Sendable, Equatable {
        public var limits = 0
        public var tokens = 0
    }
    public var accepted = Accepted()
    public var rejected = 0
    public init() {}
    public mutating func add(_ other: Self) {
        accepted.limits += other.accepted.limits; accepted.tokens += other.accepted.tokens; rejected += other.rejected
    }
}

public struct UsageChanges: Codable, Sendable {
    public var bundles: [UsageBundle]
    public var revision: Int64
    public var more: Bool
}
