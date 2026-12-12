import Foundation

// Opt-in sources that ask a vendor's own CLI for live usage. RingBar never opens a token or credential
// file here: the CLI signs in, refreshes and stores its own credentials exactly as it does when JK runs it.
// Each source calls its CLI at most once per `minInterval` and serves the last good reading in between.

enum CLIRunner {
    enum Failure: Error, Equatable, CustomStringConvertible {
        case invalidBinary, invalidDirectory, outputTooLarge, requestRefused
        case exit(Int32)

        var description: String {
            switch self {
            case .invalidBinary: "CLI binary must be a regular executable outside client account folders"
            case .invalidDirectory: "CLI working directory is missing or outside the allowed account"
            case .outputTooLarge: "CLI reply is too large"
            case .requestRefused: "CLI refused the usage request"
            case .exit(let status): "CLI exited with status \(status)"
            }
        }
    }

    private static let allowedKeys = ["HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE", "TMPDIR"]
    private static let systemPath = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]

    static func environment(binary: URL, home: URL) -> [String: String] {
        let parent = ProcessInfo.processInfo.environment
        let binaryDirectory = binary.deletingLastPathComponent().path
        var env = Dictionary(uniqueKeysWithValues: allowedKeys.compactMap { key in parent[key].map { (key, $0) } })
        env["HOME"] = home.path
        env["PATH"] = ([binaryDirectory] + systemPath.filter { $0 != binaryDirectory }).joined(separator: ":")
        env["NO_COLOR"] = "1"
        env["TERM"] = "dumb"
        return env
    }

    static func executable(at path: String) -> URL? {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        let url = URL(fileURLWithPath: path)
        guard !PathGuard.touchesClientAccount(url) else { return nil }
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        guard FileStat.lstat(resolved.path)?.isRegular == true,
              FileManager.default.isExecutableFile(atPath: resolved.path) else { return nil }
        return resolved
    }

    static func firstExecutable(_ candidates: [String]) -> URL? {
        candidates.lazy.compactMap(executable(at:)).first
    }

    static func directory(at path: String) -> URL? {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        guard !PathGuard.touchesClientAccount(url) else { return nil }
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        return FileStat.lstat(resolved.path)?.isDirectory == true ? resolved : nil
    }

    static func workingDirectory(home: URL, subdirectory: String) throws -> String {
        let path = home.appendingPathComponent(subdirectory, isDirectory: true)
        guard !PathGuard.touchesClientAccount(path) else { throw Failure.invalidDirectory }
        return FileStat.lstat(path.path) == nil ? home.path : path.path
    }

    static func spawn(_ binary: URL, arguments: [String], home: URL, directory path: String,
                      codexHome: URL? = nil) throws -> ChildProcess {
        guard binary.baseURL == nil, binary.isFileURL, let executable = executable(at: binary.path) else {
            throw Failure.invalidBinary
        }
        guard self.directory(at: home.path) != nil, let directory = self.directory(at: path) else {
            throw Failure.invalidDirectory
        }
        var env = environment(binary: executable, home: home)
        if let codexHome {
            guard case .success(let personal) = PathGuard.validate(codexHome.path, as: .codex, home: home),
                  personal.path == directory.path else { throw Failure.invalidDirectory }
            env["CODEX_HOME"] = personal.path
        }
        return try ChildProcess.spawn(executable.path, arguments: arguments, environment: env, directory: directory.path)
    }

    /// Runs `body` on a utility queue so a blocking pipe exchange never holds an actor or the main thread.
    static func offload<T: Sendable>(_ body: @escaping @Sendable (CancelFlag) throws -> T) async throws -> T {
        let cancel = CancelFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result {
                        guard !cancel.isSet else { throw AppServerError.cancelled }
                        return try body(cancel)
                    })
                }
            }
        } onCancel: {
            cancel.set()
        }
    }

    /// A non-zero exit, with whatever the command printed before it, so a caller can still inspect the reply.
    struct Exit: Error, CustomStringConvertible {
        let status: Int32
        let output: Data

        var description: String { "exited with status \(status)" }
    }

    /// Like `output`, but a non-zero exit throws `Exit` carrying what was printed.
    static func outputKeepingFailures(binary: URL, arguments: [String], home: URL, directory: String,
                                      timeout: TimeInterval) async throws -> Data {
        return try await offload { cancel in
            let child = try spawn(binary, arguments: arguments, home: home, directory: directory)
            defer { child.finish() }
            var session = LineSession(child: child, timeout: timeout, cancel: cancel)
            let data = try session.readToEnd()
            do {
                try session.requireSuccessfulExit()
            } catch Failure.exit(let status) {
                throw Exit(status: status, output: data)
            }
            return data
        }
    }

    /// Spawns a one-shot command and returns everything it prints on stdout.
    static func output(binary: URL, arguments: [String], home: URL, directory: String,
                       timeout: TimeInterval) async throws -> Data {
        return try await offload { cancel in
            let child = try spawn(binary, arguments: arguments, home: home, directory: directory)
            defer { child.finish() }
            var session = LineSession(child: child, timeout: timeout, cancel: cancel)
            let data = try session.readToEnd()
            try session.requireSuccessfulExit()
            return data
        }
    }
}

/// Shared throttle: one CLI call per `minInterval`, the last good reading kept in between and after failures.
/// Consecutive failures back off exponentially (2×, 4×, … up to `maxBackoff`× the interval), so a CLI that keeps failing
/// (offline, mid-update, signed out) is asked at most a few times a day; a success resets it. A `Revocation` stops all
/// further calls until the source is rebuilt by a config reload.
actor ThrottledReading {
    struct Revocation: Error {
        let reason: String
    }

    static let maxBackoff = 16.0

    let minInterval: TimeInterval
    private var lastAttempt: Date?
    private var lastProblem: String?
    private var retained: SourceReading?
    private var revocation: String?
    private var fetching = false
    private(set) var consecutiveFailures = 0

    init(minInterval: TimeInterval) { self.minInterval = minInterval }

    /// The wait before the next call: `minInterval`, doubled for each consecutive failure up to `maxBackoff`×.
    var interval: TimeInterval { minInterval * min(pow(2, Double(consecutiveFailures)), Self.maxBackoff) }

    func read(now: Date, fetch: @Sendable () async throws -> SourceReading) async -> SourceOutcome {
        if let revocation { return .revoked(revocation) }
        if fetching { return cached }
        if let lastAttempt, now.timeIntervalSince(lastAttempt) < interval, lastAttempt <= now {
            return cached
        }
        lastAttempt = now
        fetching = true
        defer { fetching = false }
        do {
            let reading = try await fetch()
            if let problem = ReadingValidator.problem(reading, now: now) {
                lastProblem = "reading rejected: \(problem)"
                consecutiveFailures += 1
            } else {
                retained = reading
                lastProblem = nil
                consecutiveFailures = 0
            }
        } catch let refusal as Revocation {
            retained = nil
            let reason = refusal.reason + " · reload config to retry"
            revocation = reason
            return .revoked(reason)
        } catch {
            lastProblem = "\(error)"
            consecutiveFailures += 1
        }
        return cached
    }

    private var cached: SourceOutcome {
        if var retained {
            if let lastProblem { retained.note = "last call failed: \(lastProblem)" }
            return .reading(retained)
        }
        return .unavailable(lastProblem ?? "no reading yet")
    }
}

/// Stands in for a CLI source whose binary is not installed, so the dropdown says why.
struct MissingCLISource: UsageSource {
    let id: String
    let label: String
    let reason: String

    func read(now: Date) async -> SourceOutcome { .unavailable(reason) }
}

// MARK: - Codex: `codex app-server` → account/rateLimits/read

public actor CodexAppServerSource: UsageSource {
    public nonisolated let id = "app-server"
    public nonisolated let label = "Codex app-server"
    private let client: any BankedResetClient
    private(set) var manualResets: ManualResetBalance?
    let throttle: ThrottledReading

    public init(client: any BankedResetClient, minInterval: TimeInterval = 900) {
        self.client = client
        throttle = ThrottledReading(minInterval: minInterval)
    }

    private func recordCredits(_ snapshot: CodexAccountSnapshot, at now: Date) {
        manualResets = ManualResetBalance(snapshot, checkedAt: now)
    }

    public func read(now: Date) async -> SourceOutcome {
        let client = client
        return await throttle.read(now: now) {
            let snapshot: CodexAccountSnapshot
            do {
                snapshot = try await client.read()
            } catch AppServerError.rpc {
                throw CLIRunner.Failure.requestRefused
            }
            // Credits are account-level. The same response can omit the weekly window.
            await self.recordCredits(snapshot, at: now)
            guard let weekly = snapshot.weekly else {
                throw AppServerError.malformed(snapshot.weeklyProblem ?? "no weekly Codex limit in the reply")
            }
            return weekly
        }
    }
}

// MARK: - GitHub Copilot: `gh api /copilot_internal/user`

enum CopilotQuota {
    struct Reply: Decodable {
        struct Snapshot: Decodable {
            let entitlement: Double?
            let remaining: Double?
            let percent_remaining: Double?
            let unlimited: Bool?
            let timestamp_utc: String?
        }
        let copilot_plan: String?
        let quota_reset_date_utc: String?
        let quota_reset_date: String?
        let quota_snapshots: [String: Snapshot]?
    }

    static func reading(from data: Data, now: Date, label: String) throws -> SourceReading {
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
            throw AppServerError.malformed("Copilot quota reply")
        }
        guard let premium = reply.quota_snapshots?["premium_interactions"] else {
            throw AppServerError.malformed("no premium_interactions quota")
        }
        let observedAt = premium.timestamp_utc.flatMap(ISOTime.parse) ?? now
        let resetText = reply.quota_reset_date_utc ?? reply.quota_reset_date.map { "\($0)T00:00:00Z" }
        let window = resetText.flatMap(ISOTime.parse).flatMap(UsageWindow.calendarMonthUTC(endingAt:))
        let quotas = (reply.quota_snapshots ?? [:]).sorted { $0.key < $1.key }.compactMap { name, quota -> QuotaReading? in
            guard name != "premium_interactions", quota.unlimited != true, ["chat", "completions"].contains(name) else { return nil }
            let used: Double
            if let total = quota.entitlement, total > 0, let left = quota.remaining { used = 1 - left / total }
            else if let pct = quota.percent_remaining { used = 1 - pct / 100 }
            else { return nil }
            return QuotaReading(key: name, title: name.capitalized, used: used, window: window,
                                observedAt: quota.timestamp_utc.flatMap(ISOTime.parse))
        }
        if premium.unlimited == true {
            return SourceReading(usedFraction: 0, window: window, observedAt: observedAt, source: label,
                                 plan: reply.copilot_plan, unlimited: true, note: "unlimited", quotas: quotas)
        }
        let used: Double
        if let entitlement = premium.entitlement, entitlement > 0, let remaining = premium.remaining {
            used = (entitlement - remaining) / entitlement
        } else if let left = premium.percent_remaining {
            used = 1 - left / 100
        } else {
            throw AppServerError.malformed("no Copilot usage value")
        }
        return SourceReading(usedFraction: used, window: window, observedAt: observedAt, source: label,
                             plan: reply.copilot_plan, quotas: quotas)
    }
}

public struct CopilotAPISource: UsageSource {
    public let id = "copilot-api"
    public let label = "GitHub Copilot API"
    let gh: URL
    let home: URL
    let timeout: TimeInterval
    let throttle: ThrottledReading

    public init(gh: URL, home: URL, timeout: TimeInterval = 30, minInterval: TimeInterval = 900) {
        self.gh = gh
        self.home = home
        self.timeout = timeout
        throttle = ThrottledReading(minInterval: minInterval)
    }

    public static func defaultBinary(home: URL) -> URL? {
        CLIRunner.firstExecutable(["/opt/homebrew/bin/gh", "/usr/local/bin/gh", home.path + "/.local/bin/gh"])
    }

    public func read(now: Date) async -> SourceOutcome {
        let gh = gh, home = home, timeout = timeout, label = label
        return await throttle.read(now: now) {
            let data = try await CLIRunner.output(binary: gh, arguments: ["api", "/copilot_internal/user"],
                                                  home: home, directory: home.path, timeout: timeout)
            return try CopilotQuota.reading(from: data, now: now, label: label)
        }
    }
}

// MARK: - Grok: `grok agent stdio` → _x.ai/billing

enum GrokBilling {
    struct Result: Decodable {
        struct Config: Decodable {
            struct Period: Decodable {
                let type: String?
                let start: String?
                let end: String?
            }
            let creditUsagePercent: Double?
            let currentPeriod: Period?
        }
        let config: Config?
        let subscription_tier: String?
    }

    static func reading(from data: Data, now: Date, label: String) throws -> SourceReading {
        guard let result = try? JSONDecoder().decode(Result.self, from: data), let config = result.config else {
            throw AppServerError.malformed("Grok billing reply")
        }
        guard let percent = config.creditUsagePercent else { throw AppServerError.malformed("no Grok usage value") }
        let window: UsageWindow? = {
            guard let s = config.currentPeriod?.start.flatMap(ISOTime.parse),
                  let e = config.currentPeriod?.end.flatMap(ISOTime.parse), e > s else { return nil }
            return UsageWindow(start: s, end: e)
        }()
        return SourceReading(usedFraction: percent / 100, window: window, observedAt: now, source: label,
                             plan: result.subscription_tier)
    }
}

public struct GrokBillingSource: UsageSource {
    public let id = "grok-billing"
    public let label = "Grok billing"
    let grok: URL
    let home: URL
    let timeout: TimeInterval
    let throttle: ThrottledReading

    public init(grok: URL, home: URL, timeout: TimeInterval = 30, minInterval: TimeInterval = 900) {
        self.grok = grok
        self.home = home
        self.timeout = timeout
        throttle = ThrottledReading(minInterval: minInterval)
    }

    public static func defaultBinary(home: URL) -> URL? {
        CLIRunner.firstExecutable([home.path + "/.grok/bin/grok", "/opt/homebrew/bin/grok", "/usr/local/bin/grok"])
    }

    public func read(now: Date) async -> SourceOutcome {
        let grok = grok, home = home, timeout = timeout, label = label
        return await throttle.read(now: now) {
            // ~/.grok as the working directory keeps project files and AGENTS.md out of the session.
            let directory = try CLIRunner.workingDirectory(home: home, subdirectory: ".grok")
            let initialize = AppServerWire.line(["jsonrpc": "2.0", "id": 0, "method": "initialize",
                                                 "params": ["protocolVersion": 1, "clientCapabilities": [String: Any]()]])
            let billing = AppServerWire.line(["jsonrpc": "2.0", "id": 1, "method": "_x.ai/billing",
                                              "params": [String: Any]()])
            let data = try await CLIRunner.offload { cancel in
                let child = try CLIRunner.spawn(grok, arguments: ["agent", "stdio"], home: home, directory: directory)
                defer { child.finish() }
                var session = LineSession(child: child, timeout: timeout, cancel: cancel)
                do {
                    try session.write(initialize)
                    _ = try session.response(id: 0)
                    try session.write(billing)
                    return try session.response(id: 1)
                } catch AppServerError.rpc {
                    throw CLIRunner.Failure.requestRefused
                }
            }
            return try GrokBilling.reading(from: data, now: now, label: label)
        }
    }
}
