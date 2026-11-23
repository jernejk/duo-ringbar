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

    public init(weekly: SourceReading?, availableResets: Int, credits: [ResetCredit], plan: String?, weeklyProblem: String? = nil) {
        self.weekly = weekly
        self.availableResets = availableResets
        self.credits = credits
        self.plan = plan
        self.weeklyProblem = weeklyProblem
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

    public init() {}

    public func revoke() { revoked.withLock { $0 = true } }

    public var isRevoked: Bool { revoked.withLock { $0 } }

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

    public var description: String {
        switch self {
        case .launchFailed(let m): "could not start codex app-server: \(m)"
        case .timedOut: "codex app-server did not answer in time"
        case .cancelled: "the codex app-server request was cancelled"
        case .revoked: "not sent, because the banked reset settings changed"
        case .closed: "codex app-server exited before answering"
        case .rpc(let m): "codex app-server refused the request: \(m)"
        case .malformed(let m): "unexpected codex app-server reply: \(m)"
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
        let bucket = decoded.rateLimitsByLimitId?["codex"]
            ?? decoded.rateLimits.flatMap { $0.limitId == nil || $0.limitId == "codex" ? $0 : nil }
        let week = [bucket?.primary, bucket?.secondary].compactMap { $0 }
            .first { $0.windowDurationMins == RolloutLine.weeklyMinutes }
        let reading = week.flatMap { w -> SourceReading? in
            guard let used = w.usedPercent else { return nil }
            return SourceReading(usedFraction: used / 100,
                                 window: w.resetsAt.map { .fixed(end: Date(timeIntervalSince1970: $0), length: RolloutLine.weeklyMinutes * 60) },
                                 observedAt: observedAt, source: "Codex app-server", plan: bucket?.planType)
        }
        let problem = reading.flatMap { ReadingValidator.problem($0, now: observedAt) }
        let credits = (decoded.rateLimitResetCredits?.credits ?? []).map {
            ResetCredit(id: $0.id, status: $0.status ?? "unknown",
                        expiresAt: $0.expiresAt.map { Date(timeIntervalSince1970: $0) }, title: $0.title)
        }
        return CodexAccountSnapshot(weekly: problem == nil ? reading : nil,
                                    availableResets: max(decoded.rateLimitResetCredits?.availableCount ?? 0, 0),
                                    credits: credits, plan: bucket?.planType, weeklyProblem: problem.map { "weekly reading rejected: \($0)" })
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
    public let binary: URL
    private let personalHome: URL
    public let codexHome: URL
    public let timeout: TimeInterval
    let clock: @Sendable () -> Date

    public init(binary: URL, codexHome: URL, personalHome: URL = FileManager.default.homeDirectoryForCurrentUser,
                timeout: TimeInterval = 20, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.binary = binary
        self.personalHome = personalHome
        self.codexHome = codexHome
        self.timeout = timeout
        self.clock = clock
    }

    public static func defaultBinary(home: URL, configured: String?) -> URL? {
        let candidates = [configured.map { PathGuard.expand($0, home: home) }, home.path + "/.local/bin/codex", "/opt/homebrew/bin/codex"]
        if let configured, !PathGuard.isPersonalPath(URL(fileURLWithPath: PathGuard.expand(configured, home: home))) { return nil }
        return candidates.compactMap { $0 }.map(URL.init(fileURLWithPath:)).first {
            PathGuard.isPersonalPath($0) && FileManager.default.isExecutableFile(atPath: $0.path)
        }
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

    var environment: [String: String] {
        let home = codexHome.deletingLastPathComponent().path
        var env = ProcessInfo.processInfo.environment.filter { !["CODEX_HOME", "CODEX_ACCOUNT"].contains($0.key) }
        env["CODEX_HOME"] = codexHome.path
        env["CODEX_QUIET"] = "1"
        env["PATH"] = [binary.deletingLastPathComponent().path, home + "/.local/share/fnm/aliases/default/bin",
                       "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"].joined(separator: ":")
        return env
    }

    func call(_ method: String, params: [String: Any], permit: SendPermit?) async throws -> Data {
        let request = AppServerWire.line(["method": method, "id": 1, "params": params])
        let handshake = AppServerWire.line(["method": "initialize", "id": 0,
                                            "params": ["clientInfo": ["name": "ringbar", "title": "RingBar", "version": "0.2.0"]]])
        let initialized = AppServerWire.line(["method": "initialized", "params": [String: Any]()])
        let binary = binary, environment = environment, timeout = timeout, directory = codexHome.path
        let cancel = CancelFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result {
                        try Self.exchange(binary: binary, environment: environment, directory: directory, home: personalHome,
                                          timeout: timeout, cancel: cancel, permit: permit, handshake: handshake, initialized: initialized,
                                          request: request)
                    })
                }
            }
        } onCancel: {
            cancel.set()
        }
    }

    // Runs inside CODEX_HOME: JK's codex wrapper routes some working directories to the client account before checking CODEX_HOME.
    static func exchange(binary: URL, environment: [String: String], directory: String, home: URL, timeout: TimeInterval,
                         cancel: CancelFlag, permit: SendPermit?, handshake: Data, initialized: Data,
                         request: Data) throws -> Data {
        guard case .success = PathGuard.validate(directory, as: .codex, home: home),
              PathGuard.isPersonalPath(binary) else {
            throw AppServerError.launchFailed("the Codex home or executable is outside the personal account boundary")
        }
        let child = try ChildProcess.spawn(binary.path, arguments: ["app-server", "--stdio"], environment: environment,
                                           directory: directory)
        defer { child.finish() }
        var session = LineSession(child: child, timeout: timeout, cancel: cancel)
        try session.write(handshake)
        _ = try session.response(id: 0)
        try session.write(initialized)
        try session.write(request, permit: permit)
        return try session.response(id: 1)
    }
}
