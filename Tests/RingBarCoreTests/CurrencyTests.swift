import Foundation
import Testing
@testable import RingBarCore
@testable import RingBarDashboard

struct CurrencyTests {
    static func feed(_ day: String = "2026-12-16") -> String {
        ExchangeRates.supported.map { code in
            let rate = code == "USD" ? 0.6425 : 2.0
            return "<title xml:lang=\"en\">AU: \(rate) \(code) = 1 AUD \(day) RBA 4.00 pm Eastern Australian time</title>"
        }.joined(separator: "\n")
    }

    @Test func searchesAndConvertsCrossRates() throws {
        let rates = try ExchangeRates.parse(Self.feed())
        #expect(ExchangeRates.matching(" australian ", main: "USD") == ["AUD"])
        #expect(ExchangeRates.matching("", main: "EUR").first == "EUR")
        #expect(ExchangeRates.matching("jpy", main: "AUD") == ["JPY"])
        #expect(rates.convert(2, from: "GBP", to: "USD") == 0.6425)
        #expect(DisplayMoney(InsightsSettings(), rates: rates).money(100, precise: true) == "A$155.64")
        #expect(throws: URLError.self) { try ExchangeRates.parse(Self.feed().replacingOccurrences(of: "0.6425", with: "0")) }
        #expect(throws: URLError.self) { try ExchangeRates.parse("incomplete") }
    }

    @MainActor @Test func failedFirstSyncRetryAndPersistedLastGood() async throws {
        let suite = "RingBarRateTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RateStore(defaults: defaults)
        let now = Date()
        let settings = InsightsSettings()
        await store.sync(now: now) { throw URLError(.notConnectedToInternet) }
        #expect(store.failed && DisplayMoney(settings, rates: store.rates).money(69.42) == "$69.42*")
        await store.sync(now: now.addingTimeInterval(60)) { try ExchangeRates.parse(Self.feed()) }
        #expect(store.rates == nil)
        await store.sync(now: now.addingTimeInterval(901)) { try ExchangeRates.parse(Self.feed()) }
        #expect(!store.failed && DisplayMoney(settings, rates: store.rates).money(69.42, precise: true) == "A$108.05")
        let reloaded = RateStore(defaults: defaults)
        #expect(reloaded.rates == store.rates)
        await reloaded.sync { throw URLError(.badServerResponse) }
        #expect(!reloaded.failed)
        await reloaded.sync(force: true) { try ExchangeRates.parse(Self.feed("2026-12-15")) }
        #expect(reloaded.failed && reloaded.rates == store.rates)
    }

    @Test func legacyPricesRemainUSDAndNativeBillsRoundTrip() throws {
        let home = try TempHome()
        let url = try home.write("config.json", RingBarConfig.defaultJSON
            .replacingOccurrences(of: "Claude Ultra", with: "Claude Max 20x")
            .replacingOccurrences(of: "Codex · ChatGPT Pro 100", with: "Codex $100"))
        let store = ConfigStore(url: url, home: home.url)
        let loaded = store.load(createIfMissing: false, lastGood: nil)
        var config = loaded.config
        #expect(config.rings[0].subscriptions.map(\.label) == ["Claude Ultra", "Codex · ChatGPT Pro 100"])
        config.insights.currency = "EUR"
        config.rings[0].subscriptions[0].monthlyPrice = 120
        config.rings[0].subscriptions[0].currency = "AUD"
        config.rings[0].subscriptions[1].monthlyPrice = 100
        config.icon.style = .highestPrice
        try store.saveSettings(config, expected: loaded.stamp).get()
        #expect(store.load(createIfMissing: false, lastGood: nil).config == config)
        let rates = try ExchangeRates.parse(Self.feed())
        #expect(config.rings[0].subscriptions[1].monthlyUSD(rates) == 100)
        #expect(Attention.iconSelection(for: config.rings[0], states: [], config: config, now: Date(), rates: rates).first?.id == "codex-personal")
    }

    @MainActor @Test func leverageIncludesUnobservedFeesAndExcludesCloudAndFreeUsage() async throws {
        let fixture = FixtureHistory()
        var config = FixtureHistory.config
        config.rings[0].subscriptions[0].currency = "AUD"
        let model = DashboardModel(history: fixture, states: [], config: config, now: fixture.end, price: { _ in 1 })
        model.page = .cost
        model.rateStore = RateStore()
        model.from = fixture.end.addingTimeInterval(-30.44 * 86400)
        func row(_ provider: String) -> TokenBucket {
            TokenBucket(start: model.from, provider: provider, account: provider, scope: .personal, model: "test", input: 1)
        }
        model.buckets = [row("claude"), row("anthropic"), row("copilot")]
        model.values = Dictionary(uniqueKeysWithValues: model.buckets.map { ($0, 457.0) })
        #expect(model.leverage.multiple == nil)
        await model.rateStore.sync { try ExchangeRates.parse(Self.feed()) }
        let estimate = model.leverage
        #expect(estimate.monthly == 228.5 && estimate.value == 457 && estimate.multiple == 2)
        #expect(estimate.plans.first?.fullWeek == 1779...2098)
        #expect(estimate.plans.last?.fullWeek == 175...380)
        #expect(estimate.plans.last?.value == nil)
        model.providerFilter = "anthropic"
        #expect(model.leverage.plans.isEmpty)
    }
}
