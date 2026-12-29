import Foundation
import SQLite3
import Testing
@testable import RingBarCore
@testable import RingBarDashboard

struct LabNewsTests {
    static let now = ISOTime.parse("2026-12-29T04:00:00Z")!
    static let forecast = #"{"updated_at":"2026-12-29T03:59:00Z","mode":"announced","official_signal":{"tweet_id":"123456","url":"https://x.com/thsottiaux/status/123456","at":"2026-12-29T00:58:00Z","signal_type":"dated_commitment","window":{"target_kind":"deadline","end_at":"2026-12-30T08:00:00Z"},"summary":"Reset tomorrow","score":{"value":93}}}"#
    static let status = #"{"meta":{"generated_at":"2026-12-29T03:57:00Z"},"data":{"scheduled_reset":{"id":"123456","status":"scheduled","reset_type":"regular","source":{"author":"thsottiaux","url":"https://x.com/thsottiaux/status/123456"},"announced_at":"2026-12-29T00:58:00Z","scheduled_for":"2026-12-30T08:00:00Z"}}}"#

    @Test func sameSourceAndDeadline() throws {
        let a = Data(Self.forecast.utf8), b = Data(Self.status.utf8)
        let plan = try #require(ResetSignal.resolve(forecast: a, status: b, now: Self.now))
        #expect(plan.source == .both && !plan.conflict && plan.score == 93)
        #expect(plan.deadline.timeIntervalSince(Self.now) == 28 * 3600)
        #expect(!plan.active(at: Self.now.addingTimeInterval(2701)))
        #expect(ResetSignal.resolve(forecast: nil, status: b, now: Self.now)?.source == .status)
        let later = Self.status.replacingOccurrences(of: "08:00", with: "09:00")
        let negative = Data(#"{"data":{"scheduled_reset":null},"meta":{"generated_at":"2026-12-29T03:57:00Z"}}"#.utf8)
        #expect(ResetSignal.resolve(forecast: a, status: negative, now: Self.now)?.conflict == true)
        #expect(ResetSignal.resolve(forecast: a, status: Data(later.utf8), now: Self.now)?.conflict == true)
        for (key, change) in [("x.com", "x.com.invalid"), ("announced","prediction"), ("Reset tomorrow","Manual reset"), ("dated_commitment","hint"), ("2026-12-30","2027-12-30")] {
            let altered = Self.forecast.replacingOccurrences(of: key, with: change)
            #expect(ResetSignal.resolve(forecast: Data(altered.utf8), status: nil, now: Self.now) == nil)
        }
        let completed = Self.status.replacingOccurrences(of: #""scheduled_reset":"#, with: #""latest_reset":{"announced_at":"2026-12-29T03:55:00Z"},"scheduled_reset":"#)
        #expect(ResetSignal.resolve(forecast: a, status: Data(completed.utf8), now: Self.now) == nil)
    }

    @Test func twoBudgetsOneAllowance() throws {
        let f = FixtureHistory()
        let quotas = QuotaInsight.expand(f.states, config: FixtureHistory.config, now: f.end)
        let q = try #require(quotas.first { $0.id == "codex" })
        let baseline = PaceOutlook(q)
        let plan = try #require(ResetScenario(baseline, signal: f.signal))
        #expect(abs(plan.normalRate * plan.normalHours - baseline.left) < 1e-10)
        #expect(abs(plan.earlyRate * plan.earlyHours - baseline.left) < 1e-10)
        #expect(abs(plan.multiplier - 2.46) < 1e-9)
        #expect(abs(plan.remainingDailyBudget(spending: plan.normalSpend) - plan.normalRate * 24) < 1e-9)
        #expect(plan.remainingDailyBudget(spending: plan.left) == 0)
        #expect(baseline.reset == q.window?.end && baseline.left == 0.76)
        #expect(quotas.compactMap { ResetScenario(PaceOutlook($0), signal: f.signal) }.count == 1)
        var state = q.state
        state.provisional = true
        #expect(ResetScenario(PaceOutlook(QuotaInsight(state, config: FixtureHistory.config, now: f.end)), signal: f.signal) == nil)
        let conflict = ResetSignal(source: .both, post: f.signal.post, posted: f.signal.posted, deadline: f.signal.deadline,
                                   checked: f.end, score: nil, conflict: true)
        #expect(ResetScenario(baseline, signal: conflict) == nil)
    }

    static func rss(_ title: String, url: String = "https://openai.com/index/launch/") -> Data {
        Data("<rss><channel><item><title><![CDATA[\(title)]]></title><link>\(url)</link><pubDate>Tue, 29 Dec 2026 01:00:00 GMT</pubDate></item></channel></rss>".utf8)
    }

    @Test func releaseHeadingsOnly() throws {
        let title = "Introducing GPT‑6.3 Luna, Terra, Sol and Astra"
        let batch = try #require(ReleaseFeed.parse(Self.rss(title), provider: .codex, now: Self.now)?.first)
        #expect(batch.models.map(\.family) == [.luna,.terra,.sol,.astra])
        #expect(ReleaseFeed.parse(Self.rss("Benchmarking " + title), provider: .codex, now: Self.now)?.isEmpty == true)
        #expect(ReleaseFeed.parse(Self.rss(title, url: "https://openai.com.invalid/index/launch"), provider: .codex, now: Self.now)?.isEmpty == true)
        #expect(ReleaseFeed.parse(Self.rss(title), provider: .codex, now: Self.now.addingTimeInterval(15 * 86400))?.isEmpty == true)
        let lines = "### December 29, 2026\n* We’ve launched **[Claude Opus 5.6](/opus)**\n* Changes to Claude Haiku 5.6\n* We've launched Claude Opus 5.6, an update to Claude Opus 5.5\n* We launched Claude Code support for Claude Sonnet 5.6"
        let claude = ReleaseFeed.parse(Data(lines.utf8), provider: .claude, now: Self.now)
        #expect(claude?.flatMap(\.models).map(\.name) == ["Opus 5.6"])
        let linked = "### December 29, 2026\n* We’ve launched **[Claude Sonnet 5.6](https://platform.claude.com/sonnet)** and **[Claude Haiku 5.6](/haiku)**"
        let pair = ReleaseFeed.parse(Data(linked.utf8), provider: .claude, now: Self.now)
        #expect(pair?.flatMap(\.models).map(\.name) == ["Sonnet 5.6", "Haiku 5.6"])
        #expect(ReleaseFeed.parse(Data("<html>".utf8), provider: .claude, now: Self.now) == nil)
        #expect(!CelebrationEvent(update: batch, at: Self.now).kind.isReset)
        #expect(LabUpdate.offers.allSatisfy { $0.visible(at: Self.now) && !$0.visible(at: $0.expires) })
    }

    @Test func firstSyncSilentAndRestartDoesNotReplay() async throws {
        let temp = try TempHome()
        let one = LabNews(home: temp.url) { _ in Self.rss("Introducing GPT-6.3 Luna") }
        #expect(await one.refresh([.codex], now: Self.now, releases: true).isEmpty)
        let two = LabNews(home: temp.url) { _ in Self.rss("Introducing GPT-6.3 Sol and Astra") }
        let later = Self.now.addingTimeInterval(22000)
        let launches = await two.refresh([.codex], now: later, releases: true)
        #expect(launches.map(\.models).first?.map(\.family) == [.sol,.astra])
        let three = LabNews(home: temp.url) { _ in Self.rss("Introducing GPT-6.3 Sol and Astra") }
        #expect(await three.refresh([.codex], now: later.addingTimeInterval(22000), releases: true).isEmpty)
        let old = try #require(launches.first)
        var queue = CelebrationQueue()
        queue.add([.init(update: old, at: old.expires)], now: old.expires)
        #expect(queue.next(now: old.expires) == nil)
    }

    @Test @MainActor func ringsReconcile() async throws {
        let model = NavigationTests().model()
        await model.load()
        let total = UsageTotal("Total", rows: model.analysisBuckets, model: model)
        let tokens = UsageMix(total), cost = UsageMix(costIn: model)
        #expect(tokens.sum > 0 && tokens.sum == Double(total.tokens))
        #expect(tokens.fresh + tokens.output == Double(total.uncached))
        #expect(total.read + total.uncached == total.tokens)
        #expect(cost.sum > 0 && abs(cost.sum - total.cost) < 0.00001)
        let leverage = model.leverage
        let fees = try #require(leverage.fees)
        let value = try #require(leverage.value)
        #expect(leverage.multiple == value / fees)
    }

    @Test func fastStartWaitsForEnoughHistory() {
        let window = UsageWindow.fixed(end: Self.now.addingTimeInterval(164*3600), length: 168*3600)
        let pace = Pace.evaluate(used: 0.09, window: window, observedAt: Self.now, settings: .init())
        #expect(pace.status == .onPace && pace.shadeOpacity == 0 && pace.projection == .tooEarly)
        let out = Pace.evaluate(used: 1, window: window, observedAt: Self.now, settings: .init())
        #expect(out.status == .farOver && out.shadeOpacity == 1)
    }

    @Test func readingClosedWALDoesNotMakeSidecars() throws {
        let temp = try TempHome()
        // Foundation keeps /var even after resolving symlinks. SQLite NOFOLLOW needs /private/var.
        let path = try #require(realpath(temp.url.path, nil))
        defer { free(path) }
        let url = URL(fileURLWithPath: String(cString: path)).appendingPathComponent("closed.db")
        var db: OpaquePointer?
        try #require(sqlite3_open(url.path, &db) == SQLITE_OK)
        let code = sqlite3_exec(db, "PRAGMA journal_mode=WAL; CREATE TABLE steps(idx INTEGER, metadata BLOB)", nil, nil, nil)
        var persist: Int32 = 0
        sqlite3_file_control(db, nil, SQLITE_FCNTL_PERSIST_WAL, &persist)
        sqlite3_close(db)
        try #require(code == SQLITE_OK)
        let account = LocalMeters.Account(id: "a", scope: .personal)
        #expect(try ConversationUsage.read(url, account: account).isEmpty)
        #expect(FileStat.lstat(url.path + "-wal") == nil)
        #expect(FileStat.lstat(url.path + "-shm") == nil)
        try Data([1]).write(to: temp.path("closed.db-wal"))
        #expect(throws: (any Error).self) { try ConversationUsage.read(url, account: account) }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RINGBAR_LIVE_NEWS"] == "1"))
    func publicFeeds() async throws {
        let now = Date()
        async let a = ResetNews.download(ResetSignal.forecastURL)
        async let b = ResetNews.download(ResetSignal.statusURL)
        let signal = try await ResetSignal.resolve(forecast: a, status: b, now: now)
        print("Live dated commitment:", signal?.source.rawValue ?? "none", signal?.deadline.description ?? "—")
        for (url, provider) in [(ReleaseFeed.openAI, ProviderKind.codex), (ReleaseFeed.anthropic, ProviderKind.claude)] {
            let releases = try await ResetNews.download(url)
            let parsed = try #require(ReleaseFeed.parse(releases, provider: provider, now: now))
            print(provider.rawValue, parsed.map(\.title))
        }
    }
}
