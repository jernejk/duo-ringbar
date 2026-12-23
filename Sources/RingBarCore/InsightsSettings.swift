import Foundation

public enum RingStyle: String, Codable, CaseIterable, Sendable {
    case segments, nested, individual, highestPrice, mostUsed, focus
    public var title: String {
        switch self {
        case .segments: "Segments"
        case .nested: "Concentric rings"
        case .individual: "Side by side"
        case .highestPrice: "Highest monthly price"
        case .mostUsed: "Furthest over pace"
        case .focus: "One subscription"
        }
    }
}

public struct InsightsSettings: Codable, Sendable, Equatable {
    public enum Theme: String, Codable, CaseIterable, Sendable { case system, light, dark }
    public enum Accent: String, Codable, CaseIterable, Sendable { case system, ocean, ember }
    public var currency: String?
    public var tray: ScopeFilter?
    public var dashboard: ScopeFilter?
    public var scopes: [String: Scope]?
    public var focus: [String: String]?
    public var theme: Theme?
    public var accent: Accent?
    public var warning: Int?
    public var critical: Int?
    public var overPace: Bool?
    public var manualResetExpiry: Bool?
    /// Quota ids to follow, such as `claude-personal` or `antigravity-personal:gemini-week`. Unset means every weekly
    /// or longer headline limit.
    public var starred: [String]?
    /// Show every detail line in the menu instead of two short lines per subscription. ⌥ shows the other one.
    public var detailedMenu: Bool?
    /// Look up announced resets on tokenusage.dev. On unless switched off.
    public var resetNews: Bool?
    /// A notification when limits start over before their time. On unless switched off.
    public var earlyReset: Bool?
    public init() {}
}

public struct UsageReport: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case foundry, openai, anthropic }
    public var id: String
    public var label: String
    public var provider: Kind
    public var scope: Scope
    /// The ARM resource ID of a Cognitive Services account. Never an inference endpoint.
    public var resource: String?
    /// Optional public key identifier to filter the organization's usage. Never a secret key.
    public var keyID: String?
    public var enabled: Bool?
    public init(id: String, label: String, provider: Kind, scope: Scope, resource: String? = nil, keyID: String? = nil) {
        self.id = id
        self.label = label
        self.provider = provider
        self.scope = scope
        self.resource = resource
        self.keyID = keyID
    }

    public var valid: Bool {
        guard HistoryIdentifier.validate(id) != nil, !label.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        switch provider {
        case .foundry:
            guard let resource, keyID == nil else { return false }
            return resource.lowercased().wholeMatch(of: /\/subscriptions\/[a-f0-9-]{36}\/resourcegroups\/[a-z0-9_.()-]+\/providers\/microsoft\.cognitiveservices\/accounts\/[a-z0-9-]+/) != nil
        case .openai, .anthropic:
            guard resource == nil else { return false }
            guard let keyID else { return true }
            return keyID.wholeMatch(of: /[a-zA-Z0-9_-]{1,120}/) != nil && !keyID.lowercased().hasPrefix("sk-")
        }
    }
}

extension RingBarConfig {
    public func scope(of sub: SubscriptionConfig, in ring: RingConfig) -> Scope {
        insights.scopes?[sub.id] ?? ring.scope
    }

    public func visibleRings(_ filter: ScopeFilter) -> [RingConfig] {
        enabledRings.compactMap { ring in
            var result = ring
            result.subscriptions = ring.orderedSubscriptions.filter {
                filter.includes(scope(of: $0, in: ring)) && (filter != .starred || followsAccount($0.id))
            }
            if insights.scopes != nil {
                let members = Set(result.subscriptions.map { scope(of: $0, in: ring) })
                if members.count == 1, let profile = members.first {
                    if profile != ring.scope { result.label = profile.rawValue.capitalized }
                    result.scope = profile
                } else { result.label = "All" }
            }
            return result.subscriptions.isEmpty ? nil : result
        }
    }

    /// Single-ring styles rank across the whole tray profile, including accounts from separate config rings.
    public var trayRings: [RingConfig] {
        let visible = visibleRings(insights.tray ?? .starred)
        if icon.style == .segments || visible.isEmpty { return visible }
        var list = visible.flatMap(\.orderedSubscriptions)
        for i in list.indices { list[i].position = i }
        return [RingConfig(id: "tray", label: (insights.tray ?? .starred).title, subscriptions: list)]
    }

    func insightIssues() -> [ConfigIssue] {
        var issues: [ConfigIssue] = []
        if !ExchangeRates.codes.contains(insights.mainCurrency) {
            issues.append(.error("Check the display currency and RBA exchange rates."))
        }
        let w = insights.warning ?? 0, c = insights.critical ?? 0
        if !(0...100).contains(w) || !(0...100).contains(c) || (w > 0 && c > 0 && w >= c) {
            issues.append(.error("Use alert percentages from 1 to 100, warning below critical, or 0 for off."))
        }
        var ids = Set(rings.flatMap(\.subscriptions).map(\.id))
        for report in reports {
            if !report.valid || !ids.insert(report.id).inserted {
                issues.append(.error("Check usage reports for duplicate IDs, invalid resource IDs or invalid public key IDs."))
            }
        }
        let active = reports.filter { $0.enabled != false }
        for kind in UsageReport.Kind.allCases {
            let rows = active.filter { $0.provider == kind }
            let keys = rows.map { $0.resource?.lowercased() ?? $0.keyID ?? "" }
            if Set(keys).count != rows.count || (keys.count > 1 && keys.contains("")) {
                issues.append(.error("Overlapping \(kind.rawValue) reports would double count usage."))
            }
        }
        return issues
    }
}

extension ConfigStore {
    /// Update only dashboard-managed fields. Keep future fields, comments and subscription definitions intact.
    public func saveSettings(_ edited: RingBarConfig, expected: FileStamp?) -> Result<Void, ConfigWriteError> {
        guard !PathGuard.touchesClientAccount(url) else { return .failure(.clientAccount) }
        guard let stat = FileStat.lstat(url.path) else { return .failure(.missing) }
        guard stat.isRegular, Self.ancestorsAreReal(url.deletingLastPathComponent()) else { return .failure(.symlink) }
        guard expected == FileStamp(stat) else { return .failure(.changedOnDisk) }
        guard let data = FileRead.whole(url.path, maxBytes: Self.maxBytes),
              var doc = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let before = try? JSONDecoder().decode(RingBarConfig.self, from: data),
              !ConfigValidator.validate(before, home: home).contains(where: \.isError) else { return .failure(.invalid) }
        do {
            if before.sync != edited.sync {
                doc["sync"] = try edited.sync.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) }
            }
            func fields<T: Encodable>(_ value: T) throws -> [String: Any] {
                try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any] ?? [:]
            }
            var groups = [("icon", try fields(before.icon), try fields(edited.icon)),
                          ("insights", try fields(before.insights), try fields(edited.insights))]
            if before.celebrations != edited.celebrations {
                groups.append(("celebrations", try fields(before.celebrations), try fields(edited.celebrations)))
            }
            for (key, old, values) in groups {
                var group = doc[key] as? [String: Any] ?? [:]
                // A setting put back to its default leaves the file; keys RingBar doesn't know stay.
                for name in old.keys where values[name] == nil { group.removeValue(forKey: name) }
                group.merge(values) { _, new in new }
                doc[key] = group
            }
            doc["refreshSeconds"] = edited.refreshSeconds
            doc["monochrome"] = edited.monochrome
            if var rings = doc["rings"] as? [[String: Any]] {
                for r in rings.indices {
                    guard var subs = rings[r]["subscriptions"] as? [[String: Any]], edited.rings.indices.contains(r),
                          subs.count == edited.rings[r].subscriptions.count else { return .failure(.invalid) }
                    for i in subs.indices {
                        subs[i]["currency"] = edited.rings[r].subscriptions[i].currency
                        subs[i]["monthlyPrice"] = edited.rings[r].subscriptions[i].monthlyPrice
                        subs[i]["copilotOrgPool"] = edited.rings[r].subscriptions[i].copilotOrgPool
                    }
                    rings[r]["subscriptions"] = subs
                }
                doc["rings"] = rings
            }
            var reports = doc["reports"] as? [[String: Any]] ?? []
            for i in reports.indices {
                if let report = edited.reports.first(where: { $0.id == reports[i]["id"] as? String }) {
                    reports[i]["scope"] = report.scope.rawValue
                    reports[i]["enabled"] = report.enabled
                }
            }
            let knownIDs = Set(before.reports.map(\.id))
            for report in edited.reports where !knownIDs.contains(report.id) {
                let bytes = try JSONEncoder().encode(report)
                guard let row = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { return .failure(.invalid) }
                reports.append(row)
            }
            if !reports.isEmpty { doc["reports"] = reports }
            let bytes = try JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            let after = try JSONDecoder().decode(RingBarConfig.self, from: bytes)
            guard bytes.count <= Self.maxBytes, after == edited,
                  !ConfigValidator.validate(after, home: home).contains(where: \.isError) else { return .failure(.invalid) }
            guard FileStat.lstat(url.path) == stat else { return .failure(.changedOnDisk) }
            try bytes.write(to: url, options: .atomic)
            return .success(())
        } catch { return .failure(.writeFailed("Could not save settings.")) }
    }
}
