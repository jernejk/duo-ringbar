import Darwin
import Foundation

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

    public init(weekly: SourceReading?, availableResets: Int, credits: [ResetCredit], plan: String?) {
        self.weekly = weekly
        self.availableResets = availableResets
        self.credits = credits
        self.plan = plan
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
    func consume(idempotencyKey: String, creditID: String?) async throws -> ResetOutcome
}

public enum AppServerError: Error, Sendable, Equatable, CustomStringConvertible {
    case launchFailed(String)
    case timedOut
    case closed
    case rpc(String)
    case malformed(String)

    public var description: String {
        switch self {
        case .launchFailed(let m): "could not start codex app-server: \(m)"
        case .timedOut: "codex app-server did not answer in time"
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
        let weekly = week.flatMap { w -> SourceReading? in
            guard let used = w.usedPercent else { return nil }
            return SourceReading(usedFraction: used / 100,
                                 window: w.resetsAt.map { .fixed(end: Date(timeIntervalSince1970: $0), length: RolloutLine.weeklyMinutes * 60) },
                                 observedAt: observedAt, source: "Codex app-server", plan: bucket?.planType)
        }
        let credits = (decoded.rateLimitResetCredits?.credits ?? []).map {
            ResetCredit(id: $0.id, status: $0.status ?? "unknown",
                        expiresAt: $0.expiresAt.map { Date(timeIntervalSince1970: $0) }, title: $0.title)
        }
        return CodexAccountSnapshot(weekly: weekly, availableResets: max(decoded.rateLimitResetCredits?.availableCount ?? 0, 0),
                                    credits: credits, plan: bucket?.planType)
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
    public let codexHome: URL
    public let timeout: TimeInterval
    let clock: @Sendable () -> Date

    public init(binary: URL, codexHome: URL, timeout: TimeInterval = 20, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.binary = binary
        self.codexHome = codexHome
        self.timeout = timeout
        self.clock = clock
    }

    public static func defaultBinary(home: URL, configured: String?) -> URL? {
        let candidates = [configured.map { PathGuard.expand($0, home: home) }, home.path + "/.local/bin/codex", "/opt/homebrew/bin/codex"]
        return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0) }.map(URL.init(fileURLWithPath:))
    }

    public func read() async throws -> CodexAccountSnapshot {
        let result = try await call("account/rateLimits/read", params: [:])
        return try AppServerWire.snapshot(from: result, observedAt: clock())
    }

    public func consume(idempotencyKey: String, creditID: String?) async throws -> ResetOutcome {
        var params: [String: Any] = ["idempotencyKey": idempotencyKey]
        if let creditID { params["creditId"] = creditID }
        return try AppServerWire.outcome(from: try await call("account/rateLimitResetCredit/consume", params: params))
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

    func call(_ method: String, params: [String: Any]) async throws -> Data {
        let request = AppServerWire.line(["method": method, "id": 1, "params": params])
        let handshake = AppServerWire.line(["method": "initialize", "id": 0,
                                            "params": ["clientInfo": ["name": "ringbar", "title": "RingBar", "version": "0.2.0"]]])
        let initialized = AppServerWire.line(["method": "initialized", "params": [String: Any]()])
        let binary = binary, environment = environment, timeout = timeout
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result {
                    try Self.exchange(binary: binary, environment: environment, timeout: timeout,
                                      handshake: handshake, initialized: initialized, request: request)
                })
            }
        }
    }

    static func exchange(binary: URL, environment: [String: String], timeout: TimeInterval,
                         handshake: Data, initialized: Data, request: Data) throws -> Data {
        signal(SIGPIPE, SIG_IGN)
        let process = Process()
        process.executableURL = binary
        process.arguments = ["app-server", "--stdio"]
        process.environment = environment
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw AppServerError.launchFailed(error.localizedDescription)
        }
        let deadline = DispatchTime.now() + timeout
        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: deadline, execute: watchdog)
        defer {
            watchdog.cancel()
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            for _ in 0..<30 where process.isRunning { usleep(100_000) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }

        var buffer = Data()
        func next(id: Int) throws -> Data {
            while true {
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = Data(buffer[buffer.startIndex..<newline])
                    buffer.removeSubrange(buffer.startIndex...newline)
                    if let result = try AppServerWire.response(id: id, in: line) { return result }
                }
                let chunk = output.fileHandleForReading.availableData
                if chunk.isEmpty { throw DispatchTime.now() < deadline ? AppServerError.closed : AppServerError.timedOut }
                buffer.append(chunk)
                if buffer.count > 8 << 20 { throw AppServerError.malformed("reply too large") }
            }
        }

        do {
            try input.fileHandleForWriting.write(contentsOf: handshake)
            _ = try next(id: 0)
            try input.fileHandleForWriting.write(contentsOf: initialized)
            try input.fileHandleForWriting.write(contentsOf: request)
        } catch let error as AppServerError {
            throw error
        } catch {
            throw AppServerError.closed
        }
        return try next(id: 1)
    }
}
