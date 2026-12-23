import Foundation
import os

public struct Pricing: Sendable {
    private let overrides: [String: ModelPrice]
    private let cache: Cache

    public init(config: RingBarConfig) {
        self.init(overrides: config.pricing)
    }

    public init(overrides: [String: ModelPrice] = [:]) {
        self.overrides = overrides
        cache = Self.sharedCache
    }

    /// Bind local model rates to the same account home used for usage collection.
    public init(overrides: [String: ModelPrice] = [:], cacheHome: URL) {
        self.overrides = overrides
        cache = Cache(home: cacheHome)
    }

    public func cost(of bucket: TokenBucket) -> Double? {
        guard HistoryIdentifier.model(bucket.model) != "unknown-model",
              let price = rates(for: bucket) else { return nil }
        // Missing write rates use uncached input pricing. Missing read rates use 10% of input.
        return Double(bucket.input) * price.input
            + Double(bucket.cacheRead) * (price.cacheRead ?? price.input * 0.1)
            + Double(bucket.cacheWrite) * (price.cacheWrite ?? price.input)
            + Double(bucket.output) * price.output
    }

    private func rates(for b: TokenBucket) -> Rates? {
        func match<T>(_ names: [String: T]) -> T? {
            if let exact = names[b.model] { return exact }
            let normalized = b.model.lowercased().replacingOccurrences(of: ".", with: "-")
            let key = names.keys.filter { key in
                let k = key.lowercased().replacingOccurrences(of: ".", with: "-")
                return !k.isEmpty && (normalized == k || normalized.hasPrefix(k + "-"))
            }.sorted { a,b in a.count == b.count ? a < b : a.count > b.count }.first
            return key.flatMap { names[$0] }
        }
        return match(overrides).map(Rates.init) ?? Self.builtIn[b.model]
            ?? cache.rates(model: b.model, provider: b.provider) ?? match(Self.builtIn)
    }

    private struct Rates: Decodable {
        let input: Double
        let output: Double
        let cacheRead: Double?
        let cacheWrite: Double?

        enum CodingKeys: String, CodingKey {
            case input = "input_cost_per_token"
            case output = "output_cost_per_token"
            case cacheRead = "cache_read_input_token_cost"
            case cacheWrite = "cache_creation_input_token_cost"
        }

        init(_ input: Double, _ output: Double, _ cacheRead: Double?, _ cacheWrite: Double?) {
            self.input = input
            self.output = output
            self.cacheRead = cacheRead
            self.cacheWrite = cacheWrite
        }

        init(_ override: ModelPrice) {
            self.init(override.input / 1e6, override.output / 1e6,
                      override.cacheRead.map { $0 / 1e6 }, override.cacheWrite.map { $0 / 1e6 })
        }

        var isValid: Bool { [input, output, cacheRead, cacheWrite].compactMap { $0 }.allSatisfy { $0 >= 0 && $0.isFinite } }
    }

    // LiteLLM via T3's cache, 23 Nov 2026. USD per token.
    private static let builtIn: [String: Rates] = [
        "claude-opus-5-5": Rates(4e-6, 2e-5, 2e-7, 5e-6),
        "claude-sonnet-5-5": Rates(2e-6, 1e-5, 1e-7, 2.5e-6),
        "claude-haiku-5-5": Rates(1e-7, 5e-7, 1e-8, 1.25e-7),
        "claude-fable-5-2": Rates(8e-6, 4e-5, 2e-7, 1e-5),
        "gpt-6.2-sol": Rates(2e-6, 1e-5, 1e-7, 2.5e-6),
        "gpt-6.1-sol": Rates(2e-6, 1e-5, 1e-7, 2.5e-6),
        "gpt-6.2-astra": Rates(8e-6, 4e-5, 4e-7, 1e-5),
        "gpt-6.1-terra": Rates(1e-6, 5e-6, 5e-8, 1.25e-6),
        "gpt-6-luna": Rates(1e-7, 5e-7, 1e-8, 1.25e-7),
        "gpt-6-astra": Rates(1e-5, 5e-5, 1e-6, 1.25e-5),
        "grok-4.7": Rates(2e-6, 6e-6, 5e-7, nil),
        "gemini-3.8-flash": Rates(7.5e-7, 3.75e-6, 7.5e-8, nil),
        "gemini-4-neon": Rates(3e-6, 1.5e-5, 1.5e-7, nil),
        "gemini-4-hydrogen": Rates(1.5e-6, 7.5e-6, 7.5e-8, nil),
        "gemini-4-argon": Rates(2e-6, 1e-5, 1e-7, nil),
    ]

    private static let sharedCache = Cache(home: FileManager.default.homeDirectoryForCurrentUser)

    private final class Cache: Sendable {
        private let home: URL
        private let lock = OSAllocatedUnfairLock(initialState: Optional<[String: Rates]>.none)

        init(home: URL) { self.home = home }

        func rates(model: String, provider: String) -> Rates? {
            lock.withLock { cache in
                if cache == nil { cache = load() }
                guard let cache else { return nil }
                if let exact = cache[model] { return exact }
                if let qualified = cache["\(provider)/\(model)"] { return qualified }
                let namespaces: [String] = switch provider {
                case "claude": ["anthropic"]   // claude/model was checked above.
                case "codex": ["openai", "azure"]
                default: []
                }
                let matches = namespaces.compactMap { cache["\($0)/\(model)"] }
                return matches.count == 1 ? matches.first : nil
            }
        }

        private func load() -> [String: Rates] {
            let raw = PathGuard.allowedRoot(.t3, home: home)
            let dataFolder = raw.appendingPathComponent("userdata", isDirectory: true)
            guard FileStat.lstat(raw.path)?.isDirectory == true,
                  FileStat.lstat(dataFolder.path)?.isDirectory == true,
                  case .success(let root) = PathGuard.validate("~/.t3", as: .t3, home: home),
                  PathGuard.isCanonical(dataFolder, root: root, relative: "userdata"),
                  let data = FileRead.whole(dataFolder.appendingPathComponent("usage-model-rates.json", isDirectory: false).path,
                                            maxBytes: 32 << 20, under: home),
                  let decoded = try? JSONDecoder().decode(Document.self, from: data) else { return [:] }
            return decoded.document.compactMapValues { $0.rates?.isValid == true ? $0.rates : nil }
        }
    }

    private struct Document: Decodable {
        let document: [String: Entry]
    }

    private struct Entry: Decodable {
        let rates: Rates?

        init(from decoder: Decoder) throws { rates = try? Rates(from: decoder) }
    }
}
