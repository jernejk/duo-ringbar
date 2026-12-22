import Foundation

public struct SyncSettings: Codable, Sendable, Equatable {
    public enum Role: String, Codable, Sendable { case hub, client }
    public var role: Role
    public var url: String?
    public var port: Int
    public var name: String
    public var keyFile: String?
    public var accounts: [String: String]

    public init(role: Role, url: String? = nil, port: Int = 8474, name: String = "This Mac",
                keyFile: String? = nil, accounts: [String: String] = [:]) {
        self.role = role; self.url = url; self.port = port; self.name = name; self.keyFile = keyFile; self.accounts = accounts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        role = try c.decode(Role.self, forKey: .role)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 8474
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "This Mac"
        keyFile = try c.decodeIfPresent(String.self, forKey: .keyFile)
        accounts = try c.decodeIfPresent([String: String].self, forKey: .accounts) ?? [:]
    }

    public static func validURL(_ text: String) -> Bool {
        guard let c = URLComponents(string: text), let host = c.host, !host.isEmpty,
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              c.path.isEmpty || c.path == "/", c.port.map({ (1...65535).contains($0) }) ?? true else { return false }
        return c.scheme == "https" || c.scheme == "http" && ["127.0.0.1", "localhost"].contains(host.lowercased())
    }
}

extension RingBarConfig {
    func syncIssues(home: URL) -> [ConfigIssue] {
        guard let sync else { return [] }
        var issues: [ConfigIssue] = []
        if !history.enabled { issues.append(.error("sync requires history.enabled")) }
        if !(1...65535).contains(sync.port) { issues.append(.error("sync.port must be 1–65535")) }
        if !UsageMachine(id: "check", name: sync.name).valid { issues.append(.error("sync.name must be short plain words or identifiers")) }
        if sync.role == .client && !SyncSettings.validURL(sync.url ?? "") {
            issues.append(.error("sync.url requires HTTPS (HTTP is allowed only on localhost or 127.0.0.1)"))
        }
        if let url = sync.url, !SyncSettings.validURL(url) { issues.append(.error("sync.url is invalid")) }
        if let path = sync.keyFile {
            let expanded = PathGuard.expand(path, home: home)
            if !expanded.hasPrefix("/") || expanded.utf8.contains(0) || PathGuard.touchesClientAccount(URL(fileURLWithPath: expanded)) {
                issues.append(.error("sync.keyFile must be an absolute path outside client account folders"))
            }
        }
        for (key, value) in sync.accounts {
            let pair = key.split(separator: ":", maxSplits: 1).map(String.init)
            if pair.count != 2 || ProviderKind(rawValue: pair[0]) == nil || !UsageBundle.identifier(pair[1]) || !UsageBundle.identifier(value) {
                issues.append(.error("sync.accounts must map provider:account identifiers to subscription ids"))
            }
        }
        return issues
    }
}
