import Foundation

/// RBA quotes are units of foreign currency per Australian dollar.
public struct ExchangeRates: Codable, Sendable, Equatable {
    public let date: String
    let quotes: [String: Double]

    // https://www.rba.gov.au/rss/rss-cb-exchange-rates.xml
    // SDR is the IMF accounting unit (ISO XDR). The trade-weighted index is not a currency.
    static let supported: Set<String> = [
        "USD", "CNY", "JPY", "EUR", "KRW",
        "INR", "SGD", "NZD", "GBP", "THB",
        "MYR", "IDR", "TWD", "VND", "HKD",
        "PHP", "CAD", "CHF", "PGK", "SDR"
    ]
    public static let codes = ["AUD", "USD"] + supported.filter { $0 != "USD" }.sorted()
    public static func name(_ code: String) -> String {
        code == "SDR" ? "Special Drawing Rights (XDR)" : Locale(identifier: "en_AU").localizedString(forCurrencyCode: code) ?? code
    }
    public static func matching(_ search: String, main: String) -> [String] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return ([main] + codes.filter { $0 != main }).filter {
            query.isEmpty || ($0 + " " + name($0)).localizedCaseInsensitiveContains(query)
        }
    }
    var valid: Bool {
        guard Set(quotes.keys) == Self.supported,
              quotes.values.allSatisfy({ $0.isFinite && (0.000001...1e9).contains($0) }),
              date.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil else { return false }
        return ISOTime.parse(date + "T00:00:00Z") != nil
    }
    public func convert(_ amount: Double, from: String, to: String) -> Double {
        func units(_ code: String) -> Double { code == "AUD" ? 1 : quotes[code] ?? .nan }
        return amount * (units(to) / units(from))
    }

    public static func parse(_ xml: String) throws -> ExchangeRates {
        var quotes = [String: Double]()
        var day: String?
        for match in xml.matches(of: #/<title[^>]*>AU: ([0-9.]+) ([A-Z]{3}) = 1 AUD ([0-9-]+) RBA /#) {
            let code = String(match.2)
            guard supported.contains(code) else { continue }
            guard quotes[code] == nil, let value = Double(match.1), day == nil || day == String(match.3)
            else { throw URLError(.cannotParseResponse) }
            quotes[code] = value
            day = String(match.3)
        }
        let result = ExchangeRates(date: day ?? "", quotes: quotes)
        guard result.valid else { throw URLError(.cannotParseResponse) }
        return result
    }

    public static func latest() async throws -> ExchangeRates {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let url = URL(string: "https://www.rba.gov.au/rss/rss-cb-exchange-rates.xml")!
        let (bytes, response) = try await session.bytes(for: URLRequest(url: url, timeoutInterval: 12))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 256 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return try parse(String(decoding: data, as: UTF8.self))
    }
}

extension InsightsSettings {
    public var mainCurrency: String { currency ?? "AUD" }
}

public struct DisplayMoney: Sendable {
    public let target: String
    public let rates: ExchangeRates?
    public init(_ settings: InsightsSettings, rates: ExchangeRates?) {
        target = settings.mainCurrency
        self.rates = rates
    }
    public var fallback: Bool { rates == nil && target != "USD" }
    public var mainCurrency: String { fallback ? "USD" : target }
    public var marker: String { fallback ? "*" : "" }
    public var symbol: String {
        switch mainCurrency {
        case "AUD": "A$"
        case "USD": fallback ? "$" : "US$"
        case "EUR": "€"
        case "GBP": "£"
        default: mainCurrency + " "
        }
    }
    public func displayAmount(_ usd: Double) -> Double { rates?.convert(usd, from: "USD", to: mainCurrency) ?? usd }
    public func money(_ usd: Double, precise: Bool = false) -> String {
        formatDisplayAmount(displayAmount(usd), precise: precise)
    }
    public func formatDisplayAmount(_ amount: Double, precise: Bool = false) -> String {
        guard amount.isFinite else { return "—" }
        if amount > 0 && amount < 0.01 { return "<" + symbol + "0.01" + marker }
        return symbol + amount.formatted(.number.locale(Locale(identifier: "en_AU"))
            .precision(.fractionLength(precise || fallback || amount < 10 ? 2 : 0))) + marker
    }
}

extension SubscriptionConfig {
    // Prices predating currency support were always USD. New entries persist their chosen currency.
    public func monthlyUSD(_ rates: ExchangeRates?) -> Double? {
        guard let price = monthlyPrice else { return nil }
        guard let currency, currency != "USD", price != 0 else { return price }
        return rates?.convert(price, from: currency, to: "USD")
    }
}

/// The entire table comes in one anonymous request. Only a complete, newer table can replace the cached one.
@MainActor @Observable public final class RateStore {
    public static let shared = RateStore(defaults: .standard)
    public private(set) var rates: ExchangeRates?
    public private(set) var fetching = false
    public private(set) var failed = false
    public var onUpdate: (() -> Void)?
    private let defaults: UserDefaults?
    private static let key = "RBAExchangeRates.v1"
    private struct Cache: Codable {
        let rates: ExchangeRates
        let checked: Date
    }
    private var nextCheck = Date.distantPast
    public init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        if let data = defaults?.data(forKey: Self.key),
           let cache = try? JSONDecoder().decode(Cache.self, from: data), cache.rates.valid {
            rates = cache.rates
            nextCheck = min(cache.checked, Date()).addingTimeInterval(24 * 3600)
        }
    }
    public func sync(force: Bool = false, now: Date = Date(),
                     fetch: @Sendable () async throws -> ExchangeRates = ExchangeRates.latest) async {
        guard !fetching, force || now >= nextCheck else { return }
        fetching = true
        defer { fetching = false }
        do {
            let table = try await fetch()
            guard table.valid, table.date >= (rates?.date ?? "") else { throw URLError(.badServerResponse) }
            let data = try JSONEncoder().encode(Cache(rates: table, checked: now))
            defaults?.set(data, forKey: Self.key)
            rates = table
            failed = false
            nextCheck = now.addingTimeInterval(24 * 3600)
            onUpdate?()
        } catch {
            failed = true
            nextCheck = now.addingTimeInterval(15 * 60)
        }
    }
}
