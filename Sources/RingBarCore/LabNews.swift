import Foundation

/// Public signals share the heartbeat. They never participate in account reset detection.
public actor LabNews {
    struct Cache: Codable {
        var acknowledged: Set<String> = []
        var seeded: Set<String> = []
        var updates: [LabUpdate] = []
        var checked: [String: Date] = [:]
        var played: [String: Date] = [:]
    }
    private let file, home: URL
    private let fetch: @Sendable (URL) async throws -> Data
    private var cache: Cache
    private var lastSignalCheck: Date?
    private var attempted: [String: Date] = [:]
    private var busy = false
    public private(set) var signal: ResetSignal?
    public var updates: [LabUpdate] { cache.updates + LabUpdate.offers }

    public init(home: URL, fetch: @escaping @Sendable (URL) async throws -> Data = ResetNews.download) {
        self.home = home
        self.fetch = fetch
        let folder = Bundle.main.bundleIdentifier == "me.jkdev.RingBar.dev" ? "RingBar-dev" : "RingBar"
        file = home.appendingPathComponent("Library/Application Support/\(folder)/lab-news.json")
        if let bytes = FileRead.whole(file.path, maxBytes: 256 * 1024, under: home),
           let saved = try? JSONDecoder().decode(Cache.self, from: bytes) { cache = saved }
        else { cache = Cache() }
    }

    public func refresh(_ providers: Set<ProviderKind>, now: Date, releases: Bool) async -> [LabUpdate] {
        guard !busy else { return [] }
        busy = true
        defer { busy = false }
        func due(_ previous: Date?, _ seconds: Double) -> Bool {
            guard let previous else { return true }
            return previous > now || now.timeIntervalSince(previous) >= seconds
        }
        if providers.contains(.codex), due(lastSignalCheck, 900) {
            lastSignalCheck = now
            async let forecast = try? fetch(ResetSignal.forecastURL)
            async let status = try? fetch(ResetSignal.statusURL)
            let replies = await (forecast, status)
            if replies.0 != nil || replies.1 != nil || signal?.active(at: now) != true {
                signal = ResetSignal.resolve(forecast: replies.0, status: replies.1, now: now)
            }
        }
        guard releases else { return [] }
        var changed = false, fresh: [LabUpdate] = []
        for provider in [ProviderKind.codex, .claude, .grok] where providers.contains(provider) {
            let key = provider.rawValue
            guard due(cache.checked[key], 6 * 3600), due(attempted[key], 900) else { continue }
            attempted[key] = now
            let entries: [LabUpdate]
            if provider == .grok { entries = [] }
            else {
                guard let bytes = try? await fetch(provider == .codex ? ReleaseFeed.openAI : ReleaseFeed.anthropic),
                      let parsed = ReleaseFeed.parse(bytes, provider: provider, now: now) else { continue }
                entries = parsed
            }
            cache.checked[key] = now
            changed = true
            cache.updates.removeAll { $0.provider == provider || !$0.visible(at: now) }
            cache.updates += entries
            let active = (entries + LabUpdate.offers).filter { $0.provider == provider && $0.visible(at: now) }
            let unseen = active.filter { !cache.acknowledged.contains($0.id) && now.timeIntervalSince($0.date) < 48 * 3600 }
            let seeded = !cache.seeded.insert(key).inserted
            cache.acknowledged.formUnion(active.map(\.id))
            let slot = unseen.contains { $0.kind == .launch } ? key : key + "-minor"
            guard seeded, due(cache.played[slot], 24 * 3600), let first = unseen.first else { continue }
            let models = unseen.flatMap(\.models)
            let grouped = ModelFamily.allCases.compactMap { family in models.first { $0.family == family } }
            let lead = unseen.first(where: { !$0.models.isEmpty }) ?? first
            fresh.append(LabUpdate.launch(grouped, date: lead.date, url: lead.url) ?? first)
            cache.played[slot] = now
            cache.played[key + "-minor"] = now
        }
        guard changed else { return [] }
        if cache.acknowledged.count > 512 { cache.acknowledged = Set(updates.map(\.id)) }
        guard let bytes = try? JSONEncoder().encode(cache), bytes.count <= 256 * 1024,
              (try? FileWrite.replace(file, with: bytes, under: home)) != nil else { return [] }
        return Array(fresh.prefix(2))
    }
}
