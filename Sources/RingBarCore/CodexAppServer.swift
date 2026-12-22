import Darwin
import Foundation
import Synchronization

public struct ResetCredit: Sendable, Equatable, Codable {
    public var id: String
    public var status: String
    public var expiresAt: Date?
    public var title: String?

    public init(id: String, status: String, expiresAt: Date?, title: String? = nil) {
        self.id = id
        self.status = status
        self.expiresAt = expiresAt
        self.title = title
    }
}

public struct CodexAccountSnapshot: Sendable, Equatable {
    public var weekly: SourceReading?
    public var availableResets: Int
    public var credits: [ResetCredit]
    public var plan: String?
    public var weeklyProblem: String?
    /// The reply gave a count of manual resets. Without one, `availableResets` is 0 so that nothing is ever spent on a guess.
    public var resetsCounted: Bool

    public init(weekly: SourceReading?, availableResets: Int, credits: [ResetCredit], plan: String?, weeklyProblem: String? = nil,
                resetsCounted: Bool = true) {
        self.weekly = weekly
        self.availableResets = availableResets
        self.credits = credits
        self.plan = plan
        self.weeklyProblem = weeklyProblem
        self.resetsCounted = resetsCounted
    }

    public var soonestAvailableCredit: ResetCredit? {
        credits.filter { $0.status == "available" }
            .min { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
    }
}

public enum ResetOutcome: String, Sendable, Codable, Equatable {
    case reset, nothingToReset, noCredit, alreadyRedeemed
}

public protocol BankedResetClient: Sendable {
    func read() async throws -> CodexAccountSnapshot
    func consume(idempotencyKey: String, creditID: String?, permit: SendPermit) async throws -> ResetOutcome
}

public final class SendPermit: Sendable {
    private let revoked = Mutex(false)
    private let window = Mutex<Date?>(nil)

    public init() {}

    public func revoke() { revoked.withLock { $0 = true } }

    public var isRevoked: Bool { revoked.withLock { $0 } }

    func expect(windowEnd: Date?) { window.withLock { $0 = windowEnd } }
    var windowEnd: Date? { window.withLock { $0 } }

    // Revoking waits for a running body, so a send is either fully authorized or never happens.
    func whileAllowed(_ body: () -> Void) throws {
        try revoked.withLock { (isRevoked: inout Bool) throws(AppServerError) in
            guard !isRevoked else { throw AppServerError.revoked }
            body()
        }
    }
}

public enum AppServerError: Error, Sendable, Equatable, CustomStringConvertible {
    case launchFailed(String)
    case timedOut
    case cancelled
    case revoked
    case closed
    case rpc(String)
    case malformed(String)
    case spendRefused(CodexAccountSnapshot, String)

    public var description: String {
        switch self {
        case .launchFailed(let m): "could not start codex app-server: \(m)"
        case .timedOut: "codex app-server did not answer in time"
        case .cancelled: "the codex app-server request was cancelled"
        case .revoked: "not sent, because the banked reset settings changed"
        case .closed: "codex app-server exited before answering"
        case .rpc(let m): "codex app-server refused the request: \(m)"
        case .malformed(let m): "unexpected codex app-server reply: \(m)"
        case .spendRefused(_, let reason): "banked reset not sent: \(reason)"
        }
    }
}

enum AppServerWire {
    struct ReadResult: Decodable {
        struct Window: Decodable {
            let usedPercent: Double?
            let windowDurationMins: Double?
            let resetsAt: Double?
        }

        struct Bucket: Decodable {
            let limitId: String?
            let planType: String?
            let primary: Window?
            let secondary: Window?
        }

        struct Credit: Decodable {
            let id: String
            let status: String?
            let expiresAt: Double?
            let title: String?
        }

        struct Credits: Decodable {
            let availableCount: Int?
            let credits: [Credit]?
        }

        let rateLimits: Bucket?
        let planType: String?
        let rateLimitsByLimitId: [String: Bucket]?
        let rateLimitResetCredits: Credits?
    }

    struct ConsumeResult: Decodable {
        let outcome: String
    }

    static func snapshot(from result: Data, observedAt: Date) throws -> CodexAccountSnapshot {
        let decoded: ReadResult
        do {
            decoded = try JSONDecoder().decode(ReadResult.self, from: result)
        } catch {
            throw AppServerError.malformed("rate limits")
        }
        // Somebody else's allowance: neither its figures nor its credits are ours.
        let buckets = [decoded.rateLimits].compactMap { $0 } + (decoded.rateLimitsByLimitId ?? [:]).values
        if let plan = ([decoded.planType].compactMap { $0 } + buckets.compactMap(\.planType)).first(where: SharedPlan.named) {
            return CodexAccountSnapshot(weekly: nil, availableResets: 0, credits: [], plan: plan, weeklyProblem: SharedPlan.refusal,
                                        resetsCounted: false)
        }
        let bucket = decoded.rateLimitsByLimitId?["codex"]
            ?? decoded.rateLimits.flatMap { $0.limitId == nil || $0.limitId == "codex" ? $0 : nil }
        let plan = bucket?.planType ?? decoded.planType
        let week = [bucket?.primary, bucket?.secondary].compactMap { $0 }
            .first { $0.windowDurationMins == RolloutLine.weeklyMinutes }
        let reading = week.flatMap { w -> SourceReading? in
            guard let used = w.usedPercent else { return nil }
            return SourceReading(usedFraction: used / 100,
                                 window: w.resetsAt.map { .fixed(end: Date(timeIntervalSince1970: $0), length: RolloutLine.weeklyMinutes * 60) },
                                 observedAt: observedAt, source: "Codex app-server", plan: plan,
                                 quotas: [bucket?.primary, bucket?.secondary].compactMap {
                                     QuotaReading.shortWindow(minutes: $0?.windowDurationMins, percent: $0?.usedPercent, reset: $0?.resetsAt)
                                 })
        }
        let problem = reading.flatMap { ReadingValidator.problem($0, now: observedAt) }
        let credits = (decoded.rateLimitResetCredits?.credits ?? []).map {
            ResetCredit(id: $0.id, status: $0.status ?? "unknown",
                        expiresAt: $0.expiresAt.map { Date(timeIntervalSince1970: $0) }, title: $0.title)
        }
        return CodexAccountSnapshot(weekly: problem == nil ? reading : nil,
                                    availableResets: max(decoded.rateLimitResetCredits?.availableCount ?? 0, 0),
                                    credits: credits, plan: plan, weeklyProblem: problem.map { "weekly reading rejected: \($0)" },
                                    resetsCounted: decoded.rateLimitResetCredits?.availableCount != nil)
    }

    static func outcome(from result: Data) throws -> ResetOutcome {
        guard let decoded = try? JSONDecoder().decode(ConsumeResult.self, from: result),
              let outcome = ResetOutcome(rawValue: decoded.outcome) else { throw AppServerError.malformed("consume outcome") }
        return outcome
    }

    static func line(_ object: [String: Any]) -> Data {
        var data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        data.append(0x0A)
        return data
    }

    static func response(id: Int, in line: Data) throws -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let lineID = object["id"] as? Int, lineID == id else { return nil }
        if let error = object["error"] as? [String: Any] {
            throw AppServerError.rpc((error["message"] as? String) ?? "error")
        }
        guard let result = object["result"] else { throw AppServerError.malformed("response without result") }
        return try JSONSerialization.data(withJSONObject: result)
    }
}

public struct CodexAppServerClient: BankedResetClient {
    private let locate: @Sendable () -> URL?
    private let personalHome: URL
    public let codexHome: URL
    public let timeout: TimeInterval
    let clock: @Sendable () -> Date

    public init(binary: URL, codexHome: URL, personalHome: URL,
                timeout: TimeInterval = 20, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.init(locate: { binary }, codexHome: codexHome, personalHome: personalHome, timeout: timeout, clock: clock)
    }

    /// Codex updates itself while RingBar runs, so `locate` looks for it again before every call.
    public init(locate: @escaping @Sendable () -> URL?, codexHome: URL, personalHome: URL,
                timeout: TimeInterval = 20, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.locate = locate
        self.personalHome = personalHome
        self.codexHome = codexHome
        self.timeout = timeout
        self.clock = clock
    }

    public static func defaultBinary(home: URL, configured: String?) -> URL? {
        let configuredPath = configured.map { PathGuard.expand($0, home: home) }
        if let configuredPath, PathGuard.touchesClientAccount(URL(fileURLWithPath: configuredPath)) { return nil }
        let candidates = [configuredPath, home.path + "/.local/bin/codex", "/opt/homebrew/bin/codex"]
        return CLIRunner.firstExecutable(candidates.compactMap { $0 })
    }

    public func read() async throws -> CodexAccountSnapshot {
        let result = try await call("account/rateLimits/read", params: [:], permit: nil)
        return try AppServerWire.snapshot(from: result, observedAt: clock())
    }

    public func consume(idempotencyKey: String, creditID: String?, permit: SendPermit) async throws -> ResetOutcome {
        var params: [String: Any] = ["idempotencyKey": idempotencyKey]
        if let creditID { params["creditId"] = creditID }
        return try AppServerWire.outcome(from: try await call("account/rateLimitResetCredit/consume", params: params,
                                                              permit: permit))
    }

    func call(_ method: String, params: [String: Any], permit: SendPermit?) async throws -> Data {
        guard let binary = locate() else { throw ThrottledReading.NotInstalled(description: "no codex binary found") }
        let request = AppServerWire.line(["method": method, "id": 1, "params": params])
        let handshake = AppServerWire.line(["method": "initialize", "id": 0,
                                            "params": ["clientInfo": ["name": "ringbar", "title": "RingBar", "version": "0.2.0"]]])
        let initialized = AppServerWire.line(["method": "initialized", "params": [String: Any]()])
        let creditID = params["creditId"] as? String
        return try await CLIRunner.offload { cancel in
            try Self.exchange(binary: binary, codexHome: codexHome, personalHome: personalHome, timeout: timeout, cancel: cancel,
                              permit: permit, handshake: handshake, initialized: initialized, request: request,
                              creditID: creditID, clock: clock)
        }
    }

    // The working directory and CODEX_HOME both select the personal account when a wrapper routes by directory.
    static func exchange(binary: URL, codexHome: URL, personalHome: URL, timeout: TimeInterval, cancel: CancelFlag,
                         permit: SendPermit?, handshake: Data, initialized: Data, request: Data,
                         creditID: String? = nil, clock: @Sendable () -> Date = { Date() }) throws -> Data {
        guard case .success = PathGuard.validate(codexHome.path, as: .codex, home: personalHome),
              !PathGuard.touchesClientAccount(binary) else {
            throw AppServerError.launchFailed("the Codex home or executable is outside the personal account boundary")
        }
        let child = try CLIRunner.spawn(binary, arguments: ["app-server", "--stdio"],
                                        home: personalHome, directory: codexHome.path,
                                        codexHome: codexHome)
        defer { child.finish() }
        var session = LineSession(child: child, timeout: timeout, cancel: cancel)
        try session.write(handshake)
        _ = try session.response(id: 0)
        try session.write(initialized)
        if let permit {
            try permit.whileAllowed {}
            // A wrapper can route each process to a different account. Check the process that will spend.
            try session.write(AppServerWire.line(["method": "account/rateLimits/read", "id": 1, "params": [String: Any]()]))
            let live = try AppServerWire.snapshot(from: session.response(id: 1), observedAt: clock())
            var problem = BankedResetPolicy.spendProblem(live, now: clock())
            if problem == nil, let expected = permit.windowEnd,
               live.weekly?.window.map({ abs($0.end.timeIntervalSince(expected)) <= 120 }) != true {
                problem = "the weekly window changed"
            }
            if problem == nil, live.availableResets < 1 { problem = "no banked resets available" }
            if problem == nil, let creditID,
               !live.credits.contains(where: { $0.id == creditID && $0.status == "available" && ($0.expiresAt ?? .distantFuture) > clock() }) {
                problem = "the chosen credit is no longer available"
            }
            if let problem { throw AppServerError.spendRefused(live, problem) }
        }
        try session.write(request, permit: permit)
        return try session.response(id: 1)
    }
}
