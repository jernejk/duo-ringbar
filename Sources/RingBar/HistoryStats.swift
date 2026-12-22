import Foundation
import RingBarCore

enum HistoryStats {
    static func run(_ options: LaunchOptions) async -> Int32 {
        let loaded = ConfigStore(url: options.configURL, home: options.home).load(createIfMissing: false, lastGood: nil)
        guard !loaded.usingFallback else {
            report("Could not load the history configuration.")
            return 1
        }
        let config = loaded.config
        if options.scanHistoryOnce && !config.history.enabled {
            report("History is disabled.")
            return 1
        }
        for warning in TokenScanner.mappingWarnings(config: config, home: options.home) { report(warning) }
        do {
            let store = try HistoryStore(settings: config.history, home: options.home, readOnly: !options.scanHistoryOnce)
            let now = Date()
            if options.scanHistoryOnce {
                let clock = SuspendingClock()
                let started = clock.now
                let stats = try await TokenScanner(store: store, home: options.home).scanOnce(config: config, now: now)
                print("Scan: \(stats.files) files, \(stats.steps) steps, \(stats.bytesRead) bytes read, " +
                      "\(stats.oversizedLines) oversized lines, \(Dump.format(clock.now - started))")
                print("Codex: \(stats.codexTotals) token totals, \(stats.codexTotalsWithReasoning) with reasoning, " +
                      "\(stats.codexExplicitSeparateReasoning) explicitly separate, " +
                      "\(stats.codexTotalsIncludeReasoning) consistent with reasoning included, " +
                      "\(stats.codexTotalsExcludeReasoning) consistent with reasoning outside output")
            }
            try await printResults(store: store, config: config, now: now, home: options.home)
            return 0
        } catch HistoryStoreError.missing where !options.scanHistoryOnce {
            print("No history database.")
            return 0
        } catch {
            report(String(describing: error))
            return 1
        }
    }

    private static func printResults(store: HistoryStore, config: RingBarConfig, now: Date, home: URL) async throws {
        let pricing = Pricing(overrides: config.pricing, cacheHome: home)
        let counts = try await store.sampleCounts()
        let countsByID = Dictionary(uniqueKeysWithValues: counts.map { ($0.subscriptionID, $0) })
        let configured = config.enabledRings.flatMap(\.subscriptions).map(\.id)
        for id in Set(configured + counts.map(\.subscriptionID)).sorted() {
            let row = countsByID[id]
            print("\(id): \(row?.live ?? 0) live, \(row?.backfilled ?? 0) backfilled samples")
        }
        print("Samples total: \(counts.reduce(0) { $0 + $1.live }) live, " +
              "\(counts.reduce(0) { $0 + $1.backfilled }) backfilled")

        let currency = await DisplayMoney(config.insights, rates: RateStore.shared.rates)
        print("Currency: \(currency.mainCurrency) · RBA \(currency.rates?.date ?? "unavailable")")
        func dollars(_ amount: Double) -> String {
            currency.symbol + String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), currency.displayAmount(amount)) + currency.marker
        }
        var unpriced: Set<Model> = []
        for days in [7, 30] {
            let buckets = try await store.tokens(.unified, from: now.addingTimeInterval(-Double(days) * 86_400),
                                                 to: now, granularity: .hour)
            var totals: [Model: Total] = [:]
            for bucket in buckets {
                let model = Model(provider: bucket.provider, model: bucket.model)
                let cost = pricing.cost(of: bucket)
                if cost == nil { unpriced.insert(model) }
                totals[model, default: Total()].add(bucket, cost: cost)
            }
            var summary = Total()
            for key in totals.keys.sorted() {
                guard let value = totals[key] else { continue }
                print("  \(key.provider) \(key.model): \(value.tokens) tokens (\(value.requests) requests), " +
                      (unpriced.contains(key) ? "unpriced" : dollars(value.cost)))
                summary.tokens += value.tokens
                summary.requests += value.requests
                summary.cost += value.cost
                summary.unpriced += value.unpriced
            }
            print("\(days)d total: \(summary.tokens) tokens, \(summary.requests) requests, " +
                  "\(dollars(summary.cost)) priced, \(summary.unpriced) unpriced tokens")
        }
        print("Unpriced models: " + (unpriced.isEmpty ? "none" : unpriced.sorted().map { "\($0.provider)/\($0.model)" }.joined(separator: ", ")))
        print("Database: \(await store.sizeInBytes()) bytes")
    }

    private static func report(_ message: String) {
        FileHandle.standardError.write(Data("RingBar history: \(message)\n".utf8))
    }

    private struct Model: Hashable, Comparable {
        let provider: String
        let model: String

        static func < (lhs: Model, rhs: Model) -> Bool {
            (lhs.provider, lhs.model) < (rhs.provider, rhs.model)
        }
    }

    private struct Total {
        var tokens: Int64 = 0
        var requests: Int64 = 0
        var cost: Double = 0
        var unpriced: Int64 = 0

        mutating func add(_ bucket: TokenBucket, cost: Double?) {
            tokens += bucket.total
            requests += bucket.requests
            if let cost { self.cost += cost } else { unpriced += bucket.total }
        }
    }
}
