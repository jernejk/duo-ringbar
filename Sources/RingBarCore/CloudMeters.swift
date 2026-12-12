import Foundation

/// Usage-only endpoints. Never issue an inference call or send credentials to a configurable URL.
enum CloudMeters {
    enum Failure: Error {
        case malformed, missingCLI, unavailable, permission, truncated, missingKey(String)
        var message: String {
            switch self {
            case .malformed: "Unexpected usage response"
            case .missingCLI: "Azure CLI unavailable"
            case .permission: "Usage access denied. Check organization permissions."
            case .unavailable: "Usage service unavailable"
            case .truncated: "Incomplete page set. Previous totals kept."
            case .missingKey(let name): "Requires \(name) in RingBar’s environment"
            }
        }
    }

    static func scan(config: RingBarConfig, home: URL, store: HistoryStore, now: Date) async throws {
        guard !config.reports.isEmpty else { return }
        let health = try await store.reportHealth()
        for report in config.reports where report.enabled != false && report.valid {
            try Task.checkCancellation()
            let previous = health[report.id]
            if let last = previous?.attempted, (0..<1800).contains(now.timeIntervalSince(last)) { continue }
            // Re-read at least two days for late arrivals. Align the start so Azure returns stable UTC hours.
            let oldest = Date(timeIntervalSince1970: ceil(now.timeIntervalSince1970 / 3600) * 3600 - 90 * 86400)
            let start = max(oldest, (previous?.succeeded ?? oldest).addingTimeInterval(-2 * 86400))
            let from = Date(timeIntervalSince1970: floor(start.timeIntervalSince1970 / 3600) * 3600)
            do {
                var events: [MeterEvent] = []
                var cursor = from
                while cursor < now {
                    try Task.checkCancellation()
                    let end = min(now, cursor.addingTimeInterval(30 * 86400))
                    events += try await fetch(report, from: cursor, to: end, home: home)
                    cursor = end
                }
                try Task.checkCancellation()
                try await store.importEvents(events, report: report.id, now: now)
            } catch {
                try Task.checkCancellation()
                let problem = (error as? Failure)?.message ?? (report.provider == .foundry
                    ? "Azure Monitor unavailable. Check az login and metric permissions." : "Could not read the usage report")
                try await store.importEvents([], report: report.id, now: now, failure: problem)
            }
        }
    }

    private static func fetch(_ report: UsageReport, from: Date, to: Date, home: URL) async throws -> [MeterEvent] {
        if report.provider == .foundry {
            guard let binary = CLIRunner.firstExecutable(["/opt/homebrew/bin/az", "/usr/local/bin/az"]),
                  let resource = report.resource else { throw Failure.missingCLI }
            let query = "value[].{metric:name.value,series:timeseries[].{model:metadatavalues[0].value,points:data[?total > " +
                "\u{60}0\u{60}].{at:timeStamp,value:total}}}"
            let args = ["monitor", "metrics", "list", "--resource", resource, "--metrics", "InputTokens", "OutputTokens",
                        "ModelRequests", "FoundryModelEstimatedCost", "--aggregation", "Total", "--interval", "PT1H",
                        "--filter", "ModelName eq '*'", "--top", "100", "--start-time", from.ISO8601Format(),
                        "--end-time", to.ISO8601Format(), "--query", query, "--output", "json", "--only-show-errors"]
            let data = try await CLIRunner.output(binary: binary, arguments: args, home: home, directory: home.path, timeout: 55)
            return try azure(data, report: report)
        }
        let name = report.provider == .openai ? "OPENAI_ADMIN_KEY" : "ANTHROPIC_ADMIN_KEY"
        let env = ProcessInfo.processInfo.environment
        guard let key = env[name] ?? env[name.replacingOccurrences(of: "_KEY", with: "_API_KEY")],
              !key.isEmpty, !key.contains(where: { $0.isWhitespace }) else { throw Failure.missingKey(name) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var events: [MeterEvent] = []
        var page: String?
        var seen = Set<String>()
        repeat {
            try Task.checkCancellation()
            var request = try usageRequest(report, from: from, to: to, page: page)
            if report.provider == .openai {
                request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            } else {
                request.setValue(key, forHTTPHeaderField: "x-api-key")
                request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            }
            let (data, reply) = try await session.data(for: request)
            let status = (reply as? HTTPURLResponse)?.statusCode
            if status == 401 || status == 403 { throw Failure.permission }
            guard status == 200, data.count <= 16 << 20 else { throw Failure.unavailable }
            let result = try usagePage(data, report: report)
            events += result.events
            page = result.next
            if let page, !seen.insert(page).inserted || seen.count > 100 { throw Failure.truncated }
        } while page != nil
        return events
    }

    final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func usageRequest(_ report: UsageReport, from: Date, to: Date, page: String?) throws -> URLRequest {
        let openAI = report.provider == .openai
        var url = URLComponents()
        url.scheme = "https"
        url.host = openAI ? "api.openai.com" : "api.anthropic.com"
        url.path = openAI ? "/v1/organization/usage/completions" : "/v1/organizations/analytics/usage"
        var args: [(String, String)] = openAI
            ? [("start_time", String(Int(from.timeIntervalSince1970))), ("end_time", String(Int(to.timeIntervalSince1970))),
               ("bucket_width","1h"), ("limit","168"), ("group_by","model")]
            : [("starting_at",from.ISO8601Format()), ("ending_at",to.ISO8601Format()),
               ("time_bucket_width","1h"), ("limit","1000"), ("group_by[]","model")]
        if let id = report.keyID { args.append((openAI ? "api_key_ids" : "api_key_ids[]", id)) }
        if let page { args.append(("page", page)) }
        url.queryItems = args.map { URLQueryItem(name: $0.0, value: $0.1) }
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let address = url.url else { throw Failure.malformed }
        return URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
    }

    private struct Metric: Decodable {
        struct Series: Decodable {
            struct Point: Decodable { let at: String; let value: Double }
            let model: String?
            let points: [Point]
        }
        let metric: String
        let series: [Series]
    }

    static func azure(_ data: Data, report: UsageReport) throws -> [MeterEvent] {
        let metrics = try JSONDecoder().decode([Metric].self, from: data)
        guard Set(metrics.map(\.metric)).isSuperset(of: ["InputTokens", "OutputTokens", "ModelRequests"]) else {
            throw Failure.malformed
        }
        var values: [String: TokenBucket] = [:]
        for metric in metrics {
            for series in metric.series {
                let model = series.model ?? "unknown-model"
                for point in series.points {
                    guard let at = ISOTime.parse(point.at), point.value.isFinite, (0...1e15).contains(point.value) else {
                        throw Failure.malformed
                    }
                    let id = identity(report, at, model)
                    var b = values[id] ?? bucket(report, at, model)
                    switch metric.metric {
                    case "InputTokens": b.input = Int64(point.value)
                    case "OutputTokens": b.output = Int64(point.value)
                    case "ModelRequests": b.requests = Int64(point.value)
                    case "FoundryModelEstimatedCost": b.estimatedUSD = point.value
                    default: continue
                    }
                    values[id] = b
                }
            }
        }
        return values.map { MeterEvent($0.key, $0.value) }
    }

    private static func identity(_ report: UsageReport, _ at: Date, _ model: String) -> String {
        "\(report.id)|\(Int(at.timeIntervalSince1970 / 3600))|\(model)"
    }
    private static func bucket(_ report: UsageReport, _ at: Date, _ model: String) -> TokenBucket {
        TokenBucket(start: at, provider: report.provider.rawValue, account: report.id, scope: report.scope, model: model)
    }

    static func usagePage(_ data: Data, report: UsageReport) throws -> (events: [MeterEvent], next: String?) {
        typealias Object = [String: Any]
        guard let reply = try JSONSerialization.jsonObject(with: data) as? Object, let rows = reply["data"] as? [Object]
        else { throw Failure.malformed }
        let next = reply["next_page"] as? String
        if reply["has_more"] as? Bool == true && next?.isEmpty != false { throw Failure.truncated }
        func count(_ row: Object, _ key: String) throws -> Int64 {
            if row[key] == nil || row[key] is NSNull { return 0 }
            guard let n = row[key] as? Int64, (0...1_000_000_000_000_000).contains(n) else { throw Failure.malformed }
            return n
        }
        var result: [MeterEvent] = []
        for row in rows {
            if report.provider == .openai {
                guard let seconds = row["start_time"] as? Double, (0...4_102_444_800).contains(seconds),
                      let groups = row["results"] as? [Object] else { throw Failure.malformed }
                let at = Date(timeIntervalSince1970: seconds)
                for group in groups {
                    let model = group["model"] as? String ?? "unknown-model"
                    var b = bucket(report, at, model)
                    b.cacheRead = try count(group,"input_cached_tokens")
                    b.input = try max(0, count(group,"input_tokens") - b.cacheRead)
                    b.output = try count(group,"output_tokens")
                    b.requests = try count(group,"num_model_requests")
                    result.append(MeterEvent(identity(report, at, model), b))
                }
            } else {
                guard let stamp = row["starting_at"] as? String, let at = ISOTime.parse(stamp),
                      let group = row["group"] as? Object, let usage = row["usage"] as? Object else { throw Failure.malformed }
                let model = group["model"] as? String ?? "unknown-model"
                var b = bucket(report, at, model)
                b.input = try count(usage,"uncached_input_tokens")
                b.output = try count(usage,"output_tokens")
                b.cacheRead = try count(usage,"cache_read_input_tokens")
                let creation = usage["cache_creation"] as? Object ?? [:]
                b.cacheWrite = try count(creation,"ephemeral_5m_input_tokens") + count(creation,"ephemeral_1h_input_tokens")
                b.requests = try count(usage,"requests")
                result.append(MeterEvent(identity(report, at, model), b))
            }
        }
        return (result, next)
    }
}
