import Foundation

/// A public post that announced a reset: Tibo Sottiaux for Codex, the Antigravity team for Antigravity.
/// Found by tokenusage.dev, which watches those accounts. A post is news, not proof that this account's limit was reset.
public struct ResetPost: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable, Hashable {
        /// Everyone's limits started over.
        case automatic
        /// Everyone received a manual reset to spend later.
        case banked
        case both
    }

    public var id: String
    public var provider: ProviderKind
    public var url: URL
    public var postedAt: Date
    public var kind: Kind?

    public init(id: String, provider: ProviderKind, url: URL, postedAt: Date, kind: Kind?) {
        self.id = id
        self.provider = provider
        self.url = url
        self.postedAt = postedAt
        self.kind = kind
    }

    public var title: String {
        switch kind {
        case .automatic: "Limits reset for everyone"
        case .banked: "A manual reset for everyone"
        case .both: "Limits reset, plus a manual reset"
        case nil: "Reset announced"
        }
    }

    /// Who usually presses the button.
    public var author: String { provider == .codex ? "Tibo, OpenAI" : "Google Antigravity" }
    public var reportsAutomaticReset: Bool { kind == .automatic || kind == .both }
}

/// Reset announcements, kept on disk and refreshed at most every quarter of an hour with one anonymous request per feed.
public actor ResetNews {
    public static let site = URL(string: "https://tokenusage.dev/resets")!
    public static let credit = "Data: tokenusage.dev"
    static let interval: TimeInterval = 900
    static let feeds: [(ProviderKind, URL)] = [
        (.codex, URL(string: "https://tokenusage.dev/api/resets")!),
        (.antigravity, URL(string: "https://tokenusage.dev/api/antigravity-resets")!),
    ]

    struct Cache: Codable {
        var posts: [ResetPost] = []
        var checked: [String: Date] = [:]
        var seeded: Set<String>?
    }

    private let home: URL
    private let file: URL
    private let fetch: @Sendable (URL) async throws -> Data
    private var cache: Cache
    private var busy = false

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                fetch: @escaping @Sendable (URL) async throws -> Data = ResetNews.download) {
        let folder = Bundle.main.bundleIdentifier == "me.jkdev.RingBar.dev" ? "RingBar-dev" : "RingBar"
        file = home.appendingPathComponent("Library/Application Support/\(folder)/reset-news.json")
        self.home = home
        self.fetch = fetch
        cache = Self.load(file, under: home)
    }

    /// Reads the cache without a request, for a dashboard that opens before the first refresh.
    public static func cached(home: URL) -> [ResetPost] {
        load(home.appendingPathComponent("Library/Application Support/RingBar/reset-news.json"), under: home).posts
    }

    private static func load(_ file: URL, under home: URL) -> Cache {
        guard let data = FileRead.whole(file.path, maxBytes: 512 * 1024, under: home),
              let cache = try? JSONDecoder().decode(Cache.self, from: data) else { return Cache() }
        return cache
    }

    public var posts: [ResetPost] { cache.posts }

    /// Asks the feeds of the given providers and returns the posts that weren't known before.
    /// The first answer ever only fills the cache: old news is not news.
    @discardableResult
    public func refresh(_ providers: Set<ProviderKind>, now: Date = Date(), urgent: Bool = false) async -> [ResetPost] {
        guard !busy else { return [] }
        busy = true
        defer { busy = false }
        var fresh: [ResetPost] = []
        for (provider, url) in Self.feeds where providers.contains(provider) {
            let last = cache.checked[provider.rawValue]
            let wait = urgent ? 60 : Self.interval
            if let last, last <= now, now.timeIntervalSince(last) < wait { continue }
            guard let data = try? await fetch(url), let found = try? Self.parse(data, provider: provider, now: now) else {
                // Try again after the usual wait rather than on every heartbeat.
                cache.checked[provider.rawValue] = now
                continue
            }
            let known = Set(cache.posts.map(\.id))
            let explained = Set(cache.posts.filter(\.reportsAutomaticReset).map(\.id))
            if cache.seeded?.contains(provider.rawValue) == true || cache.posts.contains(where: { $0.provider == provider }) {
                fresh += found.filter { !known.contains($0.id) || ($0.reportsAutomaticReset && !explained.contains($0.id)) }
            }
            if cache.seeded == nil { cache.seeded = [] }
            cache.seeded?.insert(provider.rawValue)
            // Edited classifications replace older ones; posts that left the feed stay.
            let updated = Set(found.map(\.id))
            cache.posts = (found + cache.posts.filter { !updated.contains($0.id) }).sorted { $0.postedAt > $1.postedAt }
            if cache.posts.count > 400 { cache.posts.removeLast(cache.posts.count - 400) }
            cache.checked[provider.rawValue] = now
        }
        if let data = try? JSONEncoder().encode(cache) { try? FileWrite.replace(file, with: data, under: home) }
        return fresh.sorted { $0.postedAt < $1.postedAt }
    }

    static func parse(_ data: Data, provider: ProviderKind, now: Date) throws -> [ResetPost] {
        struct Feed: Decodable {
            struct Row: Decodable { var postId: String; var url: String; var postedAt: String; var resetType: String? }
            var resets: [Row]
        }
        return try JSONDecoder().decode(Feed.self, from: data).resets.prefix(100).compactMap { row in
            guard row.postId.wholeMatch(of: /[0-9]{5,25}/) != nil, let posted = ISOTime.parse(row.postedAt),
                  posted < now.addingTimeInterval(3_600), let url = URL(string: row.url), url.scheme == "https",
                  ["x.com", "www.x.com", "twitter.com"].contains(url.host()?.lowercased() ?? "") else { return nil }
            return ResetPost(id: row.postId, provider: provider, url: url, postedAt: posted, kind: row.resetType.flatMap(ResetPost.Kind.init))
        }
    }

    public static func download(_ url: URL) async throws -> Data {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("usage-monitor/1.0", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https",
              response.url?.host == url.host else { throw URLError(.badServerResponse) }
        let limit = url == ReleaseFeed.openAI || url == ReleaseFeed.anthropic ? 2_097_152 : 256 * 1024
        guard response.expectedContentLength <= limit else { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }
}
