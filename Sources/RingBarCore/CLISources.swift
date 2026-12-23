import Foundation

// Opt-in sources that ask a vendor's own CLI for live usage. RingBar never opens a token or credential
// file here: the CLI signs in, refreshes and stores its own credentials exactly as it does when JK runs it.
// Each source calls its CLI at most once per `minInterval` and serves the last good reading in between.

enum CLIRunner {
    enum Failure: Error, Equatable, CustomStringConvertible {
        case invalidBinary, invalidDirectory, outputTooLarge, requestRefused, sharedPlan
        case exit(Int32)

        var description: String {
            switch self {
            case .invalidBinary: "CLI binary must be a regular executable outside client account folders"
            case .invalidDirectory: "CLI working directory is missing or outside the allowed account"
            case .outputTooLarge: "CLI reply is too large"
            case .requestRefused: "CLI refused the usage request"
            case .sharedPlan: SharedPlan.refusal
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

    /// `oneShot` commands get no stdin, so a CLI that waits for piped input doesn't.
    static func spawn(_ binary: URL, arguments: [String], home: URL, directory path: String, codexHome: URL? = nil,
                      mergingErrors: Bool = false, oneShot: Bool = false, capturingErrors: Bool = false) throws -> ChildProcess {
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
        return try ChildProcess.spawn(executable.path, arguments: arguments, environment: env, directory: directory.path,
                                      mergingErrors: mergingErrors, takesInput: !oneShot, capturingErrors: capturingErrors)
    }

    static func saysSignedOut(_ data: Data) -> Bool {
        String(decoding: data.prefix(64 << 10), as: UTF8.self).lowercased()
            .contains(/not (logged|signed) in|signed out|please (log|sign) in|login required|invalid authentication/)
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

    struct WorkReported: Error {}

    /// Like `output`, but a non-zero exit throws `Exit` carrying what was printed.
    static func outputKeepingFailures(binary: URL, arguments: [String], home: URL, directory: String,
                                      timeout: TimeInterval) async throws -> Data {
        return try await offload { cancel in
            let child = try spawn(binary, arguments: arguments, home: home, directory: directory, oneShot: true, capturingErrors: true)
            defer { child.finish() }
            var session = LineSession(child: child, timeout: timeout, cancel: cancel)
            let data = try session.readToEnd()
            do {
                try session.requireSuccessfulExit()
            } catch Failure.exit(let status) {
                throw Exit(status: status, output: data + session.errorBuffer)
            }
            // Keep diagnostics out of the JSON while still checking them before accepting the reply.
            if ClaudeUsage.reportsWork(session.errorBuffer) || AgyUsage.reportsWork(session.errorBuffer) { throw WorkReported() }
            return data
        }
    }

    /// Spawns a one-shot command and returns everything it prints on stdout.
    static func output(binary: URL, arguments: [String], home: URL, directory: String,
                       timeout: TimeInterval) async throws -> Data {
        return try await offload { cancel in
            let child = try spawn(binary, arguments: arguments, home: home, directory: directory, oneShot: true)
            defer { child.finish() }
            var session = LineSession(child: child, timeout: timeout, cancel: cancel)
            let data = try session.readToEnd()
            try session.requireSuccessfulExit()
            return data
        }
    }
}

/// One per command and account (`PauseLedger.throttle`): one CLI call per `minInterval`, the last good reading kept in between and after failures.
/// Consecutive failures back off exponentially (2×, 4× the interval), so a CLI that keeps failing (offline, mid-update,
/// signed out) is asked about once an hour; a success resets it. Nothing here stops for good: a source that gave up
/// until the next config reload once lost five days of Antigravity history to a single bad reply.
actor ThrottledReading {
    /// The reply showed that asking costs something, so the reading is withdrawn and nothing is asked for `pause`, not
    /// even after a config reload or a relaunch.
    struct Revocation: Error {
        let reason: String
        var pause: TimeInterval = 86_400
    }

    /// The CLI works but nobody is signed in to it.
    struct SignedOut: Error, CustomStringConvertible {
        let description: String
    }

    /// The command isn't there: never installed, or being replaced by its own updater. Looking again costs nothing, so
    /// the next poll does.
    struct NotInstalled: Error, CustomStringConvertible {
        let description: String
    }

    static let maxBackoff = 4.0
    /// A manual refresh skips the wait, but not more often than this.
    static let manualSpacing: TimeInterval = 60

    nonisolated let minInterval: TimeInterval
    private let source: String
    private let pauses: PauseLedger.Store
    private var lastAttempt: Date?
    /// The manual resets of the account this command answers for, kept with its last reading.
    private(set) var manualResets: ManualResetBalance?
    private var lastProblem: String?
    private var ownershipProblem: String?
    private var signedOut = false
    private var retained: SourceReading?
    /// The account has shown a count of manual resets before, so a reply without one means none. Kept here because this
    /// outlives the source, which is made anew after a setting changed.
    private var hasCountedResets = false
    /// Someone asked for a new reading, so an answer from memory won't do.
    private(set) var skipsWait = false
    private var fetching = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var consecutiveFailures = 0

    init(minInterval: TimeInterval, source: String = "", pauses: PauseLedger = PauseLedger()) {
        self.minInterval = minInterval
        self.source = source
        self.pauses = pauses.store
    }

    init(minInterval: TimeInterval, source: String, store: PauseLedger.Store) {
        self.minInterval = minInterval
        self.source = source
        pauses = store
    }

    /// The wait before the next call: `minInterval`, doubled for each consecutive failure up to `maxBackoff`×.
    var interval: TimeInterval { minInterval * min(pow(2, Double(consecutiveFailures)), Self.maxBackoff) }

    /// Lets the next read ask again soon: always after a manual refresh, and after a wake if the last call failed.
    /// A pause is never skipped, because it means that asking spends quota.
    func retry(manual: Bool) {
        if manual || consecutiveFailures > 0 { skipsWait = true }
    }

    func read(now: Date, fetch: @Sendable () async throws -> SourceReading) async -> SourceOutcome {
        // Another poll is asking right now. Its answer is this one's too, unless it was cancelled: then ask below.
        while fetching { await withCheckedContinuation { waiting.append($0) } }
        if let pause = pauses.pause(of: source, at: now) {
            retained = nil
            manualResets = nil
            return .revoked(pause.reason)
        }
        let wait = skipsWait ? min(interval, Self.manualSpacing) : interval
        if let lastAttempt, now.timeIntervalSince(lastAttempt) < wait {
            return cached
        }
        // The lock covers the pause check, the call and its pause write in every process.
        let lease: PauseLedger.Store.Lease?
        do {
            guard let admitted = try pauses.acquire(source) else { return cached }
            lease = admitted
        } catch {
            lastProblem = "could not lock the usage source: \(error)"
            return cached
        }
        defer { lease?.release() }
        if let pause = pauses.pause(of: source, at: now) {
            retained = nil
            manualResets = nil
            return .revoked(pause.reason)
        }
        skipsWait = false
        lastAttempt = max(now, lastAttempt ?? now)
        fetching = true
        defer {
            fetching = false
            for one in waiting { one.resume() }
            waiting = []
        }
        do {
            var reading = try await fetch()
            if let problem = ReadingValidator.problem(reading, now: now) {
                fail("reading rejected: \(problem)")
            } else {
                if reading.manualResets != nil {
                    hasCountedResets = true
                } else if !reading.omitsManualResets {
                    reading.manualResets = retained?.manualResets
                } else if hasCountedResets {
                    reading.manualResets = ManualResetBalance(count: 0, checkedAt: reading.observedAt)
                }
                retained = reading
                lastProblem = nil
                signedOut = false
                ownershipProblem = nil
                consecutiveFailures = 0
            }
        } catch let refusal as Revocation {
            retained = nil
            manualResets = nil
            lastProblem = nil
            signedOut = false
            let until = now.addingTimeInterval(refusal.pause)
            let reason = refusal.reason + " · paused until \(DisplayFormatter().dayTime(until))"
            let problem = pauses.begin(.init(since: now, until: until, reason: reason), for: source, locked: true)
            return .revoked(reason + (problem.map { " · this pause ends with RingBar, because it couldn't be saved (\($0))" } ?? ""))
        } catch CLIRunner.Failure.sharedPlan {
            retained = nil
            manualResets = nil
            ownershipProblem = SharedPlan.refusal
            lastProblem = SharedPlan.refusal
        } catch GrokUsage.Failure.noPersonalLimit(let reason) where reason == GrokOwner.teamRefusal {
            retained = nil
            manualResets = nil
            ownershipProblem = reason
            lastProblem = reason
        } catch let problem as SignedOut {
            fail(problem.description)
            signedOut = true
        } catch AppServerError.cancelled {
            // Cancelled by a wake or a reload, not a fault of the CLI: ask again on the next poll.
            lastAttempt = nil
        } catch where error is NotInstalled || error is ProtectedLink {
            lastProblem = "\(error)"
            signedOut = false
            lastAttempt = nil
        } catch {
            fail("\(error)")
        }
        return cached
    }

    private func fail(_ problem: String) {
        lastProblem = problem
        signedOut = false
        consecutiveFailures += 1
    }

    /// The history has a count of this account's manual resets from before the launch.
    func recallResets() { hasCountedResets = true }

    func note(_ balance: ManualResetBalance) {
        var balance = balance
        if let prior = manualResets, prior.mark.count == balance.mark.count, balance.mark.expiries.isEmpty {
            let credits = (prior.active(at: balance.checkedAt)?.expiries ?? []).map {
                ResetCredit(id: "", status: "available", expiresAt: $0)
            }
            let carried = CodexAccountSnapshot(weekly: nil, availableResets: balance.mark.count, credits: credits, plan: nil)
            balance = ManualResetBalance(carried, checkedAt: balance.checkedAt) ?? balance
        }
        manualResets = balance
    }

    func remember(_ snapshot: UsageSnapshot) {
        guard let used = snapshot.usedFraction, let at = snapshot.observedAt,
              at >= retained?.observedAt ?? .distantPast else { return }
        retained = SourceReading(usedFraction: used, window: snapshot.window, observedAt: at, source: snapshot.source,
                                 plan: snapshot.plan, quotas: snapshot.quotas)
        if let balance = snapshot.manualResets, balance.checkedAt >= manualResets?.checkedAt ?? .distantPast { note(balance) }
        lastProblem = nil
        ownershipProblem = nil
    }

    /// What the last calls gave, without asking again and unless the source was paused since.
    func remembered(at now: Date) -> SourceOutcome {
        pauses.pause(of: source, at: now).map { .revoked($0.reason) } ?? cached
    }

    /// What the last calls gave, without asking again.
    var cached: SourceOutcome {
        if let ownershipProblem { return .unavailable(ownershipProblem) }
        if var retained {
            if let lastProblem {
                retained.note = "last call failed: \(lastProblem)"
                retained.signedOut = signedOut
            }
            return .reading(retained)
        }
        let problem = lastProblem ?? "no reading yet"
        return signedOut ? .signedOut(problem) : .unavailable(problem)
    }
}

// Each source looks its command up again for every call. CLIs update themselves by pointing a link at a new folder and
// deleting the old one, and one that is installed later should start working without a restart.

// MARK: - Codex: `codex app-server` → account/rateLimits/read

public actor CodexAppServerSource: UsageSource {
    public nonisolated let id = "app-server"
    public nonisolated let label = "Codex app-server"
    public nonisolated let launchesCommand = true
    private let client: any BankedResetClient
    let throttle: ThrottledReading
    var manualResets: ManualResetBalance? { get async { await throttle.manualResets } }

    /// `account`: the Codex folder the client asks for.
    public init(client: any BankedResetClient, account: URL? = nil, minInterval: TimeInterval = 900, pauses: PauseLedger = PauseLedger()) {
        self.client = client
        throttle = pauses.throttle("app-server", account: account?.path ?? "", minInterval: minInterval)
    }

    public func read(now: Date) async -> SourceOutcome {
        let client = client, throttle = throttle
        return await throttle.read(now: now) {
            let snapshot: CodexAccountSnapshot
            do {
                snapshot = try await client.read()
            } catch AppServerError.rpc {
                throw CLIRunner.Failure.requestRefused
            }
            if SharedPlan.named(snapshot.plan) || SharedPlan.named(snapshot.weekly?.plan) { throw CLIRunner.Failure.sharedPlan }
            // Credits are account-level. The same response can omit the weekly window.
            // A reply that leaves the credits out says nothing about them: the last count stands.
            if let balance = ManualResetBalance(snapshot, checkedAt: now) { await throttle.note(balance) }
            guard let weekly = snapshot.weekly else {
                throw AppServerError.malformed(snapshot.weeklyProblem ?? "no weekly Codex limit in the reply")
            }
            return weekly
        }
    }

    public func retry(manual: Bool) async { await throttle.retry(manual: manual) }

    func remember(_ snapshot: UsageSnapshot) async {
        guard snapshot.source == label else { return }
        await throttle.remember(snapshot)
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
    public let launchesCommand = true
    let locate: @Sendable () -> URL?
    let home: URL
    let timeout: TimeInterval
    let throttle: ThrottledReading

    public init(gh: URL, home: URL, timeout: TimeInterval = 30, minInterval: TimeInterval = 900) {
        self.init(locate: { gh }, home: home, timeout: timeout, minInterval: minInterval)
    }

    init(locate: @escaping @Sendable () -> URL?, home: URL, timeout: TimeInterval = 30, minInterval: TimeInterval = 900,
         pauses: PauseLedger = PauseLedger()) {
        self.locate = locate
        self.home = home
        self.timeout = timeout
        throttle = pauses.throttle("copilot-api", account: home.path, minInterval: minInterval)
    }

    public static func defaultBinary(home: URL) -> URL? {
        CLIRunner.firstExecutable(["/opt/homebrew/bin/gh", "/usr/local/bin/gh", home.path + "/.local/bin/gh"])
    }

    public func read(now: Date) async -> SourceOutcome {
        let locate = locate, home = home, timeout = timeout, label = label
        return await throttle.read(now: now) {
            guard let gh = locate() else { throw ThrottledReading.NotInstalled(description: "no gh binary found") }
            do {
                let data = try await CLIRunner.output(binary: gh, arguments: ["api", "/copilot_internal/user"],
                                                      home: home, directory: home.path, timeout: timeout)
                return try CopilotQuota.reading(from: data, now: now, label: label)
            } catch CLIRunner.Failure.exit(4) {
                // gh's documented status for "authentication required".
                throw ThrottledReading.SignedOut(description: "GitHub CLI is signed out")
            }
        }
    }

    public func retry(manual: Bool) async { await throttle.retry(manual: manual) }
}

// MARK: - Grok: `grok usage --json`, or `grok agent stdio` → _x.ai/billing on older CLIs

/// The plan's limit as `grok usage --json` prints it. The CLI does not document the envelope, so the limit is found by
/// its own fields wherever it sits, and anything without a percentage and a reset is refused. So is every reply that says
/// the usage belongs to a team or to an API key: whatever number it carries is not this account's.
enum GrokUsage {
    enum Failure: Error, Equatable, CustomStringConvertible {
        case malformed, noPersonalLimit(String)

        var description: String {
            switch self {
            case .malformed: "unexpected Grok usage data"
            case .noPersonalLimit(let why): why
            }
        }
    }

    static func reading(from data: Data, now: Date, label: String) throws -> SourceReading {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { throw Failure.malformed }
        let owned = GrokOwner.examine(root)
        if let reason = owned.refusal { throw Failure.noPersonalLimit(reason) }
        var plan: String?
        for object in owned.personal {
            plan = plan ?? (object["planName"] ?? object["plan_name"] ?? object["subscriptionTier"] ?? object["subscription_tier"]) as? String
            if let percent = number(object, "usedPercent", "used_percent") {
                return try limit(object, percent: percent, now: now, label: label, plan: plan)
            }
        }
        // Every limit in it is a team's. Asking another way must not bring the same number back.
        if owned.teamLimit { throw Failure.noPersonalLimit(GrokOwner.teamRefusal) }
        if let reason = owned.excludedReason { throw Failure.noPersonalLimit(reason) }
        throw Failure.malformed
    }

    private static func number(_ object: [String: Any], _ keys: String...) -> Double? {
        for key in keys {
            guard let value = object[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { continue }
            return value.doubleValue
        }
        return nil
    }

    private static func limit(_ object: [String: Any], percent: Double, now: Date, label: String, plan: String?) throws -> SourceReading {
        let end = number(object, "resetsAtMs", "resets_at_ms").map { Date(timeIntervalSince1970: $0 / 1000) }
            ?? ((object["resetsAt"] ?? object["resets_at"]) as? String).flatMap(ISOTime.parse)
        guard let end else { throw Failure.malformed }
        let monthly = (object["period"] as? String)?.lowercased().contains("month") == true
        let window = monthly ? UsageWindow.calendarMonthUTC(endingAt: end) : .fixed(end: end, length: 7 * 86_400)
        return SourceReading(usedFraction: percent / 100, window: window, observedAt: now, source: label, plan: plan)
    }
}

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
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let reason = GrokOwner.refusal(in: [root, root["config"] as? [String: Any] ?? [:]]) {
            throw GrokUsage.Failure.noPersonalLimit(reason)
        }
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
    public let launchesCommand = true
    let locate: @Sendable () -> URL?
    let home: URL
    let timeout: TimeInterval
    let throttle: ThrottledReading

    public init(grok: URL, home: URL, timeout: TimeInterval = 30, minInterval: TimeInterval = 900) {
        self.init(locate: { grok }, home: home, timeout: timeout, minInterval: minInterval)
    }

    init(locate: @escaping @Sendable () -> URL?, home: URL, timeout: TimeInterval = 30, minInterval: TimeInterval = 900,
         pauses: PauseLedger = PauseLedger()) {
        self.locate = locate
        self.home = home
        self.timeout = timeout
        throttle = pauses.throttle("grok-billing", account: home.path, minInterval: minInterval)
    }

    private static let reads = [".grok", ".agents", ".claude/skills"]

    public static func defaultBinary(home: URL) -> URL? {
        CLIRunner.firstExecutable([home.path + "/.grok/bin/grok", "/opt/homebrew/bin/grok", "/usr/local/bin/grok"])
    }

    public func retry(manual: Bool) async { await throttle.retry(manual: manual) }

    public func read(now: Date) async -> SourceOutcome {
        let label = label, locate = locate
        return await throttle.read(now: now) {
            try ProtectedLink.refuse(in: Self.reads, home: home)
            guard let grok = locate() else { throw ThrottledReading.NotInstalled(description: "no grok binary found") }
            // ~/.grok as the working directory keeps project files and AGENTS.md out of the session.
            let directory = try CLIRunner.workingDirectory(home: home, subdirectory: ".grok")
            do {
                let reply = try await CLIRunner.output(binary: grok, arguments: ["usage", "--json"], home: home,
                                                       directory: directory, timeout: timeout)
                return try GrokUsage.reading(from: reply, now: now, label: label)
            } catch CLIRunner.Failure.exit {
                // `grok usage` explains itself on stderr only; `grok whoami` answers on stdout.
                try ProtectedLink.refuse(in: Self.reads, home: home)
                let account = try? await CLIRunner.outputKeepingFailures(binary: grok, arguments: ["whoami"], home: home,
                                                                         directory: directory, timeout: timeout)
                if let account, CLIRunner.saysSignedOut(account) {
                    throw ThrottledReading.SignedOut(description: "Grok CLI is signed out")
                }
                return try await billing(grok, directory: directory, now: now)
            } catch GrokUsage.Failure.malformed {
                return try await billing(grok, directory: directory, now: now)
            }
        }
    }

    /// The agent protocol's billing call, for CLIs without `grok usage --json`.
    private func billing(_ grok: URL, directory: String, now: Date) async throws -> SourceReading {
        let home = home, timeout = timeout
        try ProtectedLink.refuse(in: Self.reads, home: home)
        let initialize = AppServerWire.line(["jsonrpc": "2.0", "id": 0, "method": "initialize",
                                             "params": ["protocolVersion": 1, "clientCapabilities": [String: Any]()]])
        let billing = AppServerWire.line(["jsonrpc": "2.0", "id": 1, "method": "_x.ai/billing", "params": [String: Any]()])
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
