import Foundation
import Testing
@testable import RingBarCore
@testable import RingBarDashboard

struct MeterTests {
    let foundry = UsageReport(id: "spark", label: "Spark", provider: .foundry, scope: .personal,
                              resource: "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/demo/providers/Microsoft.CognitiveServices/accounts/spark")
    let api = UsageReport(id: "oa", label: "API", provider: .openai, scope: .work, keyID: "key_demo")
    let now = HistoryFixture.time
    let azure = Data("""
      [{"metric":"InputTokens","series":[{"model":"example","points":[{"at":"2026-11-23T12:00:00Z","value":42}]}]},
       {"metric":"OutputTokens","series":[{"model":"example","points":[{"at":"2026-11-23T12:00:00Z","value":4}]}]},
       {"metric":"ModelRequests","series":[{"model":"example","points":[{"at":"2026-11-23T12:00:00Z","value":2}]}]},
       {"metric":"FoundryModelEstimatedCost","series":[{"model":"example","points":[{"at":"2026-11-23T12:00:00Z","value":0.12}]}]}]
      """.utf8)

    @Test func azureReadsAndReplaysWithoutChangingScopeOrDoubleCounting() async throws {
        let fixture = try HistoryFixture()
        let store = try fixture.store()
        var events = try CloudMeters.azure(azure, report: foundry)
        #expect(events.count == 1)
        try await store.importEvents(events, report: foundry.id, now: now)
        events[0].bucket.scope = .work
        events[0].bucket.input = 51
        try await store.importEvents(events, report: foundry.id, now: now)
        let copy = try fixture.store(readOnly: true)
        let all = try await fixture.allTokens(copy)
        #expect(all.count == 1)
        #expect(all.first?.total == 55)
        #expect(all.first?.estimatedUSD == 0.12)
        #expect(all.first?.scope == .personal)
        #expect(all.first?.requests == 2)
        #expect(try await copy.coverage(.work).tokensSince.isEmpty)
        try await store.importEvents([], report: foundry.id, now: now.addingTimeInterval(1900), failure: "offline")
        let coverage = try await copy.coverage(.personal)
        #expect(coverage.reports[foundry.id]?.succeeded == now)
        #expect(coverage.reports[foundry.id]?.message == "offline")
        #expect(try await fixture.allTokens(copy) == all)
    }

    @Test func emptyAzureCostNeverBecomesAZeroPrice() throws {
        let value = String(decoding: azure, as: UTF8.self).replacingOccurrences(of: "\"value\":0.12", with: "\"value\":-1")
        #expect(throws: CloudMeters.Failure.self) { try CloudMeters.azure(Data(value.utf8), report: foundry) }
        let metrics = try #require(JSONSerialization.jsonObject(with: azure) as? [[String: Any]])
        let withoutCost = try JSONSerialization.data(withJSONObject: Array(metrics.prefix(3)))
        let events = try CloudMeters.azure(withoutCost, report: foundry)
        #expect(events.first?.bucket.estimatedUSD == nil)
    }

    @Test func overlappingReportsAndKeyMaterialAreRejected() {
        var c = T.config([T.sub()])
        c.reports = [foundry,api]
        #expect(c.insightIssues().isEmpty)
        var duplicate = api
        duplicate.id = "other"
        c.reports.append(duplicate)
        #expect(!c.insightIssues().isEmpty)
        c.reports[2].keyID = nil
        #expect(!c.insightIssues().isEmpty)
        c.reports[2].keyID = "sk-invalid"
        #expect(!c.insightIssues().isEmpty)
        c.reports[2].keyID = "key_second"
        #expect(c.insightIssues().isEmpty)
        c.reports[0].resource = "--other-argument"
        #expect(!c.insightIssues().isEmpty)
    }

    @Test func openAIReportUsesFixedHostKeyFilterAndDisjointCounts() throws {
        let request = try CloudMeters.usageRequest(api, from: now, to: now.addingTimeInterval(3600), page: "a+b")
        let url = try #require(request.url)
        #expect(url.host == "api.openai.com")
        #expect(url.path == "/v1/organization/usage/completions")
        #expect(url.absoluteString.contains("api_key_ids=key_demo"))
        #expect(url.absoluteString.contains("page=a%2Bb"))
        let data = Data(#"{"data":[{"start_time":1795435200,"results":[{"model":"model-a","input_tokens":1000,"input_cached_tokens":750,"output_tokens":10,"num_model_requests":3}]}],"has_more":true,"next_page":"next"}"#.utf8)
        let result = try CloudMeters.usagePage(data, report: api)
        let b = try #require(result.events.first?.bucket)
        #expect(result.next == "next")
        #expect(b.total == 1010 && b.input == 250 && b.cacheRead == 750)
        #expect(b.requests == 3 && b.scope == .work)
        #expect(throws: CloudMeters.Failure.self) {
            try CloudMeters.usagePage(Data(#"{"data":[],"has_more":true}"#.utf8), report: api)
        }
    }

    @Test func claudeReportsSeparateCacheDurationsAndKeyFilters() throws {
        let claude = UsageReport(id: "ant", label: "Messages", provider: .anthropic, scope: .personal, keyID: "apikey_example")
        let request = try CloudMeters.usageRequest(claude, from: now, to: now.addingTimeInterval(3600), page: nil)
        let url = try #require(request.url)
        #expect(url.host == "api.anthropic.com" && url.path == "/v1/organizations/analytics/usage")
        #expect(url.absoluteString.removingPercentEncoding?.contains("api_key_ids[]=apikey_example") == true)
        let data = Data(#"{"data":[{"starting_at":"2026-11-23T12:00:00Z","group":{"model":"claude-opus-5-5"},"usage":{"uncached_input_tokens":14,"output_tokens":10,"cache_creation":{"ephemeral_5m_input_tokens":3,"ephemeral_1h_input_tokens":6},"cache_read_input_tokens":100,"requests":2}}],"has_more":false}"#.utf8)
        let result = try CloudMeters.usagePage(data, report: claude)
        let b = try #require(result.events.first?.bucket)
        #expect(b.cacheWrite == 9 && b.cacheRead == 100)
        #expect(b.total == 133 && b.requests == 2 && result.next == nil)
    }

    @Test func copilotSessionAndCompactionAreStoredOnlyOnce() async throws {
        let f = try HistoryFixture()
        f.config.rings[1].subscriptions.append(T.sub("co", provider: .copilot))
        f.config.insights.scopes = ["co":.work]
        let event = #"{"type":"session.usage_record","data":{"usage":{"model":"a","inputTokens":1200,"cacheReadTokens":1000,"cacheWriteTokens":100,"outputTokens":21,"accounting":{"usageId":"a"}}},"timestamp":"2026-11-23T12:34:57Z"}"#
        let compact = #"{"id":"b","type":"session.compaction_complete","data":{"compactionTokensUsed":{"model":"a","inputTokens":500,"outputTokens":5,"requestCount":3}},"timestamp":"2026-11-23T12:35:20Z"}"#
        try f.write("events.jsonl", in: ".copilot/session-state/one", lines: [event, event, compact])
        let store = try f.store()
        _ = try await f.scan(store)
        _ = try await f.scan(store)
        let buckets = try await f.allTokens(store)
        let b = try #require(buckets.first)
        #expect(buckets.count == 1 && b.input == 600 && b.output == 26)
        #expect(b.total == 1726 && b.requests == 4 && b.scope == .work)
        try FileManager.default.removeItem(at: f.file("events.jsonl", in: ".copilot/session-state/one"))
        _ = try await f.scan(store)
        #expect(try await f.allTokens(store) == buckets)
    }

    @Test func grokSessionsCountEachFinishedTurnOnce() async throws {
        func turn(_ number: Int, ended: String?, input: Int, cached: Int, output: Int) -> String {
            let counts = #"{"inputTokens":\#(input),"outputTokens":\#(output),"cachedReadTokens":\#(cached),"cacheCreationTokens":0,"reasoningTokens":4,"totalTokens":\#(input + output),"modelCalls":3,"costUsdTicks":5}"#
            let end = ended.map { #""endedAt":"\#($0)","# } ?? ""
            return #"{"turnNumber":\#(number),\#(end)"modelUsage":{"grok-4.7-build":\#(counts)}}"#
        }
        func session(_ turns: [String]) -> String { #"{"sessionId":"s-1","updatedAt":"x","session":{},"turns":[\#(turns.joined(separator: ","))]}"# }
        let f = try HistoryFixture(), folder = ".grok/sessions/%2FUsers%2Fme%2Fwork/s-1"
        f.config.rings[0].subscriptions.append(T.sub("supergrok", provider: .grok))
        let first = turn(1, ended: "2026-11-23T12:43:50.242743+00:00", input: 1_000, cached: 700, output: 50)
        // The second turn is still running.
        try f.write("usage.json", in: folder, lines: [session([first, turn(2, ended: nil, input: 90, cached: 0, output: 1)])])
        let store = try f.store()
        _ = try await f.scan(store)
        let one = try #require(try await f.allTokens(store).first)
        #expect(one.provider == "grok" && one.account == "supergrok" && one.model == "grok-4.7-build")
        #expect(one.input == 300 && one.cacheRead == 700 && one.output == 50 && one.requests == 3)
        // 300 new at $2, 700 cached at $0.50 and 50 out at $6 a million.
        let cost: Double = try #require(Pricing(cacheHome: f.home).cost(of: one))
        #expect(abs(cost - 0.00125) < 1e-9)
        try f.write("usage.json", in: folder, lines: [session([first, turn(2, ended: "2026-11-23T12:50:00.000000+00:00", input: 200, cached: 0, output: 10)])])
        _ = try await f.scan(store)
        _ = try await f.scan(store)
        #expect(try await f.allTokens(store).map(\.total).reduce(0, +) == 1_050 + 210)
    }

    @Test func ambiguousProfilesAndSymlinksAreSkipped() async throws {
        let f = try HistoryFixture()
        f.config.rings[1].subscriptions.append(T.sub("co", provider: .copilot))
        f.config.rings[0].subscriptions.append(T.sub("co2", provider: .copilot))
        #expect(LocalMeters.account(.copilot, config: f.config) == nil)
        f.config.rings[0].subscriptions.removeLast()
        try f.write("events.jsonl", in: "outside/one", lines: [
            #"{"type":"session.usage_record","id":"x","timestamp":"2026-11-23T01:00:00Z","data":{"usage":{"inputTokens":1200}}}"#
        ])
        try FileManager.default.createDirectory(at: f.home.appendingPathComponent(".copilot"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: f.home.appendingPathComponent(".copilot/session-state"), withDestinationURL: f.home.appendingPathComponent("outside"))
        let store = try f.store()
        _ = try await f.scan(store)
        #expect(try await f.allTokens(store).isEmpty)
    }

    @Test func conversationAttemptsStayDistinctWhileStepAndGenerationDeduplicate() throws {
        let a = ConversationUsage.Record(responses: ["a","alias"],message: "m",slot: "s",model: nil,code: 4,
                                         time: now,rank: 3,counts: [30,90,3,10])
        var b = a
        b.responses = ["alias"]
        b.model = "gemini-4-neon"
        b.time = nil
        var retry = b
        retry.responses = ["other"]
        retry.counts = [1,0,0,2]
        var loose = a
        loose.responses = []
        let result = ConversationUsage.events([a,b,retry,loose], account: .init(id: "agy",scope:.personal), fallback: now)
        #expect(result.count == 2)
        #expect(result.map(\.bucket.total).reduce(0,+) == 136)
        #expect(result.allSatisfy { $0.bucket.model == "gemini-4-neon" })
        #expect(MetadataFields(Data([0x12,0x80])) == nil)
        #expect(MetadataFields(Data([0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff,0xff])) == nil)
        let meta = try #require(MetadataFields(Data([0x10,0x96,0x01,0x22,2,0x08,5])))
        #expect(meta.numbers[2] == 150 && meta.nested(4)?.numbers[1] == 5)
    }
}
