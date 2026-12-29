import Foundation

public enum ModelFamily: String, CaseIterable, Codable, Sendable {
    case luna = "Luna", terra = "Terra", sol = "Sol", astra = "Astra"
    case haiku = "Haiku", sonnet = "Sonnet", opus = "Opus", fable = "Fable"

    var provider: ProviderKind {
        switch self {
        case .luna, .terra, .sol, .astra: .codex
        default: .claude
        }
    }
}

public struct ModelLaunch: Hashable, Codable, Sendable {
    public let family: ModelFamily
    public let version: String
    public var name: String { family.rawValue + " " + version }
}

public struct LabUpdate: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case launch, boost, feature }
    public let provider: ProviderKind
    public let kind: Kind
    public let date, expires: Date
    public let url: URL
    public let models: [ModelLaunch]
    public let title, detail: String
    public var id: String { provider.rawValue + "/" + (models.isEmpty ? url.absoluteString : models.map(\.name).sorted().joined(separator: "/")) }

    public func visible(at now: Date) -> Bool {
        guard date <= now && now < expires && url.scheme == "https" else { return false }
        switch provider {
        case .codex: return url.host == "openai.com"
        case .claude: return ["platform.claude.com", "support.claude.com"].contains(url.host)
        case .grok: return url.host == "x.com" && url.path.hasPrefix("/bot/status/")
        default: return false
        }
    }

    static func launch(_ models: [ModelLaunch], date: Date, url: URL) -> Self? {
        guard let provider = models.first?.family.provider else { return nil }
        let names = models.map(\.name).joined(separator: " · ")
        let title = models.count == 1 ? provider.lab + " · " + names : "New \(provider.lab) models"
        return .init(provider: provider, kind: .launch, date: date, expires: date.addingTimeInterval(14 * 86_400),
                     url: url, models: models, title: title, detail: models.count == 1 ? "New model announced" : names)
    }

    // Time-limited offers require human-checked scope and end dates. Never multiply a provider reading.
    static let offers: [Self] = [
        .init(provider: .claude, kind: .boost, date: ISOTime.parse("2026-12-21T19:00:00Z")!,
              expires: ISOTime.parse("2027-01-04T00:00:00Z")!,
              url: URL(string: "https://support.claude.com/en/articles/19096155-holiday-2026-usage-promotion")!,
              models: [], title: "Claude · 2× usage", detail: "Eligible paid plans · 5-hour and weekly limits"),
        // The post gives a date with no cutoff time. This is a display sunset only.
        .init(provider: .grok, kind: .boost, date: ISOTime.parse("2026-12-22T00:00:00Z")!,
              expires: ISOTime.parse("2027-01-05T00:00:00Z")!,
              url: URL(string: "https://x.com/bot/status/2135511441415491678")!,
              models: [], title: "Grok Bot · 2× weekly limits", detail: "Individual plans · through 4 Jan, cutoff unspecified")
    ]

    public var subtitle: String {
        if kind == .boost && provider == .claude { return detail + " · until " + DisplayFormatter().dayDateTime(expires) }
        return detail
    }

    public static func samples(now: Date) -> [Self] {
        let families = ModelFamily.allCases
        let groups = families.map { [$0] } + [Array(families.prefix(4)), Array(families.suffix(4))]
        let launches = groups.compactMap { group -> Self? in
            let codex = group.first?.provider == .codex
            return launch(group.map { ModelLaunch(family: $0, version: codex ? "6.3" : "5.6") },
                          date: now, url: codex ? URL(string: "https://openai.com/news/")! : ReleaseFeed.claudeNotes)
        }
        let finish = now.addingTimeInterval(7 * 86_400)
        let boosts = offers.map {
            Self(provider: $0.provider, kind: .boost, date: now, expires: finish, url: $0.url, models: [],
                 title: $0.title, detail: $0.provider == .grok ? "Individual plans · one week" : "Eligible paid plans")
        }
        return launches + boosts + [.init(provider: .codex, kind: .feature, date: now, expires: finish,
            url: URL(string: "https://openai.com/index/meet-skydive/")!, models: [], title: "Meet Skydive", detail: "Control your Mac with ChatGPT")]
    }
}

/// Match release headings only. Ignore benchmarks, customer stories and CLI updates.
enum ReleaseFeed {
    static let openAI = URL(string: "https://openai.com/news/rss.xml")!
    static let anthropic = URL(string: "https://platform.claude.com/docs/en/release-notes/overview.md")!
    static let claudeNotes = URL(string: "https://platform.claude.com/docs/en/release-notes/overview")!

    static func parse(_ data: Data, provider: ProviderKind, now: Date) -> [LabUpdate]? {
        guard data.count <= 2_097_152, let text = String(data: data, encoding: .utf8) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        var result: [LabUpdate] = []
        switch provider {
        case .codex:
            guard text.contains("<rss"), text.contains("</channel>") else { return nil }
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
            for item in text.components(separatedBy: "<item>").dropFirst().prefix(100) {
                func field(_ tag: String) -> String? {
                    guard let start = item.range(of: "<\(tag)>")?.upperBound,
                          let end = item[start...].range(of: "</\(tag)>")?.lowerBound else { return nil }
                    return String(item[start..<end]).replacingOccurrences(of: "<![CDATA[", with: "").replacingOccurrences(of: "]]>", with: "")
                }
                guard let stamp = field("pubDate"), let date = formatter.date(from: stamp),
                      date <= now, now.timeIntervalSince(date) < 14 * 86_400,
                      let link = field("link"), link.wholeMatch(of: /https:\/\/openai\.com\/index\/[a-z0-9-]+\/?/) != nil,
                      let url = URL(string: link), let title = field("title")?.replacingOccurrences(of: "‑", with: "-") else { continue }
                if title == "Meet Skydive" && url.lastPathComponent == "meet-skydive" {
                    result.append(.init(provider: .codex, kind: .feature, date: date, expires: date.addingTimeInterval(7 * 86400),
                                        url: url, models: [], title: "Meet Skydive", detail: "Control your Mac with ChatGPT"))
                }
                guard let match = title.wholeMatch(of: /(?:Introducing |Meet )?GPT-([0-9]{1,2}(?:\.[0-9]{1,2})?) ((?:Luna|Terra|Sol|Astra)(?:(?:, | and |, and | &amp; )(?:Luna|Terra|Sol|Astra))*)/) else { continue }
                let models = ModelFamily.allCases.filter { $0.provider == .codex && match.2.contains($0.rawValue) }
                    .map { ModelLaunch(family: $0, version: String(match.1)) }
                if let update = LabUpdate.launch(models, date: date, url: url) { result.append(update) }
            }
        case .claude:
            guard text.contains("### ") && text.contains("Claude") else { return nil }
            formatter.dateFormat = "MMMM d, yyyy"
            var stamp: Date?
            for line in text.split(separator: "\n") {
                if line.hasPrefix("### ") { stamp = formatter.date(from: String(line.dropFirst(4))); continue }
                guard let date = stamp, date <= now, now.timeIntervalSince(date) < 14 * 86_400,
                      line.prefixMatch(of: #/[*-] (?:We’ve launched|We've launched|We launched|Introducing) [*\[]*Claude /#) != nil else { continue }
                let clean = line.prefix(600).replacing(#/\[([^\]]+)\]\([^)]+\)/#) { $0.1 }
                    .replacingOccurrences(of: "**", with: "")
                guard let start = clean.firstRange(of: "Claude ") else { continue }
                var list = clean[start.lowerBound...], models: [ModelLaunch] = []
                while let name = list.prefixMatch(of: /Claude (Haiku|Sonnet|Opus|Fable) ([0-9]{1,2}(?:\.[0-9]{1,2})?)\b/),
                      let family = ModelFamily(rawValue: String(name.1)) {
                    models.append(.init(family: family, version: String(name.2)))
                    list = list[name.range.upperBound...]
                    guard let separator = list.prefixMatch(of: /(?:, and |, | and )/) else { break }
                    list = list[separator.range.upperBound...]
                }
                if let update = LabUpdate.launch(models, date: date, url: claudeNotes) { result.append(update) }
            }
        default: return nil
        }
        var ids = Set<String>()
        return result.filter { $0.visible(at: now) && ids.insert($0.id).inserted }
    }
}
