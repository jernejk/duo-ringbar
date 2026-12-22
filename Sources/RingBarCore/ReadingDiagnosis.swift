import Foundation

/// Why one configured source gave no usable reading. Reasons are RingBar's own words, never copied CLI output.
public struct SourceIssue: Sendable, Equatable {
    public enum Kind: String, Sendable { case unavailable, signedOut, revoked, rejected }
    public var sourceID: String
    public var label: String
    public var kind: Kind
    public var reason: String

    public init(sourceID: String, label: String, kind: Kind, reason: String) {
        self.sourceID = sourceID
        self.label = label
        self.kind = kind
        self.reason = reason
    }

    public var line: String { "\(label): \(reason)" }
}

/// One configured source after its last turn: whether it works, how old its reading is, and what is wrong if not.
public struct SourceHealth: Sendable, Equatable, Identifiable {
    public var id: String
    public var label: String
    /// When the source's own reading was taken. A failing source can still have an older one.
    public var readAt: Date?
    /// Nil while the source works.
    public var problem: SourceIssue?
    /// The reading the subscription currently shows came from this source.
    public var inUse: Bool

    public init(id: String, label: String, readAt: Date? = nil, problem: SourceIssue? = nil, inUse: Bool = false) {
        self.id = id
        self.label = label
        self.readAt = readAt
        self.problem = problem
        self.inUse = inUse
    }

    public var signedOut: Bool { problem?.kind == .signedOut }
}

/// The vendor's own sign-in command for each provider. RingBar only opens it in Terminal; it never sees a credential.
public struct SignIn: Sendable, Equatable {
    public let name: String
    public let tool: String
    public let arguments: [String]

    public var command: String { ([tool] + arguments).joined(separator: " ") }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case notInstalled(String)
        case notPersonal(String)

        public var description: String {
            switch self {
            case .notInstalled(let tool): "\(tool) isn't installed where RingBar looks for it"
            case .notPersonal(let folder): "\(folder) isn't the personal account's folder"
            }
        }
    }

    /// A Terminal script that signs in the account RingBar reads. It runs the same executable, in the same folder and with
    /// the same few variables as a poll does. A shell's own PATH, `CLAUDE_CONFIG_DIR` or `CODEX_HOME` could lead to another
    /// account, so none of that gets through.
    func script(for sub: SubscriptionConfig, home: URL) throws -> String {
        guard let binary = Self.binary(for: sub, home: home) else { throw Failure.notInstalled(tool) }
        var directory = home.path, extra: [String: String] = [:]
        switch sub.provider {
        case .claude:
            guard case .success(let account) = PathGuard.validate(sub.configDir ?? "~/.claude", as: .claude, home: home) else { throw Failure.notPersonal("~/.claude") }
            if FileStat.lstat(account.path) != nil { directory = account.path }
        case .codex:
            guard case .success(let account) = PathGuard.validate(sub.codexHome ?? "~/.codex", as: .codex, home: home) else { throw Failure.notPersonal("~/.codex") }
            if FileStat.lstat(account.path) != nil {
                directory = account.path
                extra["CODEX_HOME"] = account.path
            }
        case .antigravity: directory = try CLIRunner.workingDirectory(home: home, subdirectory: ".gemini")
        case .grok: directory = try CLIRunner.workingDirectory(home: home, subdirectory: ".grok")
        case .copilot, .muse, .fixture: break
        }
        guard CLIRunner.directory(at: directory) != nil else { throw Failure.notPersonal(directory) }
        var variables = CLIRunner.environment(binary: binary, home: home).merging(extra) { $1 }
        variables["TERM"] = nil
        variables["NO_COLOR"] = nil
        func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let clean = variables.sorted { $0.key < $1.key }.map { "\($0.key)=\(quoted($0.value))" }.joined(separator: " ")
        let run = ([binary.path] + arguments).map(quoted).joined(separator: " ")
        return """
        #!/bin/sh
        # Written by RingBar. Runs \(name)'s own sign-in for the account RingBar reads; RingBar never sees what you type.
        /usr/bin/clear
        cd \(quoted(directory)) || exit 1
        if /usr/bin/env -i \(clean) TERM="${TERM:-xterm-256color}" \(run); then
          echo
          echo "Done. Choose Refresh Now in RingBar's menu, then close this window."
        else
          echo
          echo "\(name) did not finish signing in. Choose Sign In in RingBar's menu to try again."
        fi

        """
    }

    /// The executable a poll would run for this subscription.
    static func binary(for sub: SubscriptionConfig, home: URL) -> URL? {
        switch sub.provider {
        case .claude: ClaudeCLIProbe.defaultBinary(home: home)
        case .codex: CodexAppServerClient.defaultBinary(home: home, configured: sub.bankedResets?.codexBinary)
        case .copilot: CopilotAPISource.defaultBinary(home: home)
        case .antigravity: AgySource.defaultBinary(home: home, configured: sub.antigravity?.binary)
        case .grok: GrokBillingSource.defaultBinary(home: home)
        case .muse, .fixture: nil
        }
    }

    /// Writes the script for one subscription, ready for Terminal to open.
    public func prepare(for sub: SubscriptionConfig, home: URL) throws -> URL {
        let file = home.appendingPathComponent("Library/Application Support/RingBar/sign-in/\(sub.provider.rawValue).command")
        try FileWrite.replace(file, with: Data(try script(for: sub, home: home).utf8), under: home, permissions: 0o700)
        return file
    }

    public static func command(for provider: ProviderKind) -> SignIn? {
        switch provider {
        case .claude: SignIn(name: "Claude Code", tool: "claude", arguments: ["auth", "login"])
        case .codex: SignIn(name: "Codex", tool: "codex", arguments: ["login"])
        case .copilot: SignIn(name: "GitHub CLI", tool: "gh", arguments: ["auth", "login"])
        case .antigravity: SignIn(name: "Antigravity", tool: "agy", arguments: ["login"])
        case .grok: SignIn(name: "Grok", tool: "grok", arguments: ["login"])
        case .muse, .fixture: nil
        }
    }
}

extension SubscriptionState {
    /// Set when a source reports that nobody is signed in to the vendor's CLI.
    public var needsSignIn: SignIn? {
        guard snapshot?.sourceHealth.contains(where: \.signedOut) == true else { return nil }
        return SignIn.command(for: provider)
    }
}

/// What `claude auth status --json` and `claude --version` say, reduced to fields that identify no one.
/// Email, organisation and every other field are dropped while parsing and never stored.
public struct ClaudeCLIFacts: Sendable, Equatable {
    public var version: String?
    public var loggedIn: Bool?
    public var authMethod: String?
    public var subscriptionType: String?
    public var loginExpiresAt: Date?
    public var homebrew = false
    /// Set when the CLI could not be asked (missing, timed out, unreadable reply).
    public var problem: String?

    public init(version: String? = nil, loggedIn: Bool? = nil, authMethod: String? = nil, subscriptionType: String? = nil,
                loginExpiresAt: Date? = nil, homebrew: Bool = false, problem: String? = nil) {
        self.version = version
        self.loggedIn = loggedIn
        self.authMethod = authMethod
        self.subscriptionType = subscriptionType
        self.loginExpiresAt = loginExpiresAt
        self.homebrew = homebrew
        self.problem = problem
    }

    /// Parses the status reply. Only allow-listed keys are read.
    public static func parse(status: Data, version: Data?, homebrew: Bool) -> ClaudeCLIFacts {
        var facts = ClaudeCLIFacts(homebrew: homebrew)
        if let version, let text = String(data: version.prefix(256), encoding: .utf8),
           let range = text.range(of: #"^[0-9]{1,4}\.[0-9]{1,4}(\.[0-9]{1,6})?(?=\s|$)"#, options: .regularExpression) {
            facts.version = String(text[range])
        }
        guard let object = try? JSONSerialization.jsonObject(with: status) as? [String: Any] else {
            facts.problem = "sign-in status was unreadable"
            return facts
        }
        facts.loggedIn = object["loggedIn"] as? Bool
        if let method = object["authMethod"] as? String,
           ["claude.ai", "api-key", "api_key", "console", "bedrock", "vertex", "foundry", "oauth_token"].contains(method) {
            facts.authMethod = method
        }
        if let plan = object["subscriptionType"] as? String, ["free", "pro", "max", "ultra", "team", "enterprise"].contains(plan) {
            facts.subscriptionType = plan
        }
        if let expiry = object["loginExpiresAt"] as? String { facts.loginExpiresAt = ISOTime.parse(expiry) }
        else if let n = object["loginExpiresAt"] as? Double, n > 0 { facts.loginExpiresAt = Date(timeIntervalSince1970: n > 1e12 ? n / 1000 : n) }
        return facts
    }

    public var summary: String {
        var parts: [String] = []
        if let version { parts.append("Claude Code \(version)") }
        switch loggedIn {
        case true?: parts.append("signed in" + (authMethod.map { " via \($0)" } ?? "") + (subscriptionType.map { " (\($0))" } ?? ""))
        case false?: parts.append("signed out")
        case nil: if let problem { parts.append(problem) }
        }
        return parts.joined(separator: " · ")
    }

    var updateCommand: String { homebrew ? "brew upgrade --cask claude-code@latest" : "claude update" }
}

/// Asks the Claude Code CLI whether it is signed in. Read-only: `--version` and `auth status --json`, nothing else.
/// Runs only while Claude has no reading, automatically at most once per `minInterval`, so a healthy setup never spawns it.
public actor ClaudeCLIProbe {
    public static let minInterval: TimeInterval = 600
    let resolveBinary: @Sendable () -> URL?
    let home: URL
    let timeout: TimeInterval
    private var last: (at: Date, facts: ClaudeCLIFacts)?

    public init(binary: URL?, home: URL, timeout: TimeInterval = 15) {
        resolveBinary = { binary }
        self.home = home
        self.timeout = timeout
    }

    init(home: URL) {
        self.home = home
        resolveBinary = { Self.defaultBinary(home: home) }
        timeout = 5
    }

    public static func defaultBinary(home: URL) -> URL? {
        CLIRunner.firstExecutable(["/opt/homebrew/bin/claude", "/usr/local/bin/claude",
                                   home.path + "/.local/bin/claude", home.path + "/.claude/local/claude"])
    }

    public func facts(now: Date, force: Bool = false) async -> ClaudeCLIFacts {
        if !force, let last, now.timeIntervalSince(last.at) < Self.minInterval, last.at <= now { return last.facts }
        let facts = await ask()
        if !Task.isCancelled { last = (now, facts) }
        return facts
    }

    private func ask() async -> ClaudeCLIFacts {
        let unsafe = ClaudeCLIFacts(problem: "Cannot verify the personal ~/.claude directory")
        guard case .success = PathGuard.validate("~/.claude", as: .claude, home: home) else { return unsafe }
        guard let binary = resolveBinary() else { return ClaudeCLIFacts(problem: "Claude Code CLI not found") }
        let homebrew = binary.path.contains("/Caskroom/") || binary.path.hasPrefix("/opt/homebrew/")
        let version = try? await CLIRunner.output(binary: binary, arguments: ["--version"], home: home,
                                                  directory: home.path, timeout: timeout)
        guard case .success = PathGuard.validate("~/.claude", as: .claude, home: home) else { return unsafe }
        do {
            let status = try await CLIRunner.outputKeepingFailures(binary: binary, arguments: ["auth", "status", "--json"],
                                                                   home: home, directory: home.path, timeout: timeout)
            return ClaudeCLIFacts.parse(status: status, version: version, homebrew: homebrew)
        } catch let exit as CLIRunner.Exit {
            // A signed-out CLI may exit non-zero and still print its status.
            var facts = ClaudeCLIFacts.parse(status: exit.output, version: version, homebrew: homebrew)
            if facts.loggedIn == nil { facts.problem = "sign-in check exited with status \(exit.status)" }
            return facts
        } catch {
            var facts = ClaudeCLIFacts.parse(status: Data(), version: version, homebrew: homebrew)
            facts.problem = (error as? AppServerError) == .timedOut ? "Claude sign-in check timed out" : "Claude sign-in check failed"
            return facts
        }
    }
}

/// A plain account of why a subscription has no reading, and what to do about it, in the order to try.
public struct ReadingDiagnosis: Sendable, Equatable {
    public var cause: String
    public var steps: [String]
    /// One line per source that gave nothing, plus the CLI summary when there is one.
    public var details: [String]

    public init(cause: String, steps: [String], details: [String]) {
        self.cause = cause
        self.steps = steps
        self.details = details
    }
}

public enum Diagnoser {
    public static func diagnose(provider: ProviderKind, sources: [String], snapshot: UsageSnapshot?, unknownReason: String?,
                                maxAgeMinutes: Double, now: Date) -> ReadingDiagnosis? {
        guard let snapshot else { return nil }
        let issues = snapshot.sourceIssues
        var details = issues.map(\.line)
        if let cli = snapshot.claudeCLI, !cli.summary.isEmpty { details.append(cli.summary) }
        let hours = maxAgeMinutes.truncatingRemainder(dividingBy: 60) == 0 ? String(format: "%g h", maxAgeMinutes / 60) : String(format: "%g min", maxAgeMinutes)
        let retry = "Then choose Refresh Now (⌘R) or Retry."

        if provider == .claude {
            return claude(sources: sources, snapshot: snapshot, issues: issues, unknownReason: unknownReason,
                          span: hours, retry: retry, details: details, now: now)
        }
        guard !details.isEmpty || unknownReason != nil else { return nil }
        if let signedOut = issues.first(where: { $0.kind == .signedOut }), let signIn = SignIn.command(for: provider) {
            var steps = ["Choose Sign In to \(signIn.name) in RingBar’s menu. It runs `\(signIn.command)` in Terminal, for the account RingBar reads. " + retry]
            if provider == .grok, sources.contains("grok-cache") { steps.append("Or open Grok Bot, which refreshes its own weekly limit.") }
            return ReadingDiagnosis(cause: signedOut.reason, steps: steps, details: details)
        }
        if let missing = issues.first(where: { $0.reason.hasPrefix("no ") && $0.reason.contains("binary found") }) {
            return ReadingDiagnosis(cause: "\(missing.label): \(missing.reason)",
                                    steps: ["Install the vendor’s CLI and sign in. " + retry], details: details)
        }
        if let held = issues.first(where: { $0.reason.hasPrefix(ProtectedLink.opening) }) {
            return ReadingDiagnosis(cause: "\(held.label) was \(held.reason)",
                                    steps: ["Put a copy in place of the link. " + retry], details: details)
        }
        if let reason = unknownReason, reason.hasPrefix("reset at") {
            let use = provider == .grok ? "Open Grok Bot or run a Grok turn. " : "The next scheduled check picks up the new window. "
            return ReadingDiagnosis(cause: "The limit has reset and no new reading has arrived yet", steps: [use + retry], details: details)
        }
        let cause = unknownReason.map { "No reading: \($0)" } ?? "No configured source has a reading"
        return ReadingDiagnosis(cause: cause, steps: ["Check the sources listed below. " + retry], details: details)
    }

    static func claude(sources: [String], snapshot: UsageSnapshot, issues: [SourceIssue], unknownReason: String?,
                       span: String, retry: String, details: [String], now: Date) -> ReadingDiagnosis {
        let cli = snapshot.claudeCLI
        let turn = sources.contains("t3-logs") ? "Run a Claude turn in T3." : "Run a turn in Claude Code with your usage hooks enabled."
        let login = "Run `claude auth login` in Terminal with your personal subscription. " + turn + " " + retry
        if snapshot.source == "none" || unknownReason?.contains("clock is behind") == true {
            return ReadingDiagnosis(cause: unknownReason ?? "Claude source unavailable",
                                    steps: [snapshot.source == "none" ? "Check that configDir points to the personal ~/.claude directory." : "Check this Mac’s clock. " + retry], details: details)
        }
        if let cli {
            if cli.loggedIn == false {
                return ReadingDiagnosis(cause: "The personal Claude Code CLI reports it is signed out",
                                        steps: [login], details: details)
            }
            if let expiry = cli.loginExpiresAt, expiry <= now {
                return ReadingDiagnosis(cause: "Claude Code’s sign-in expired \(DisplayFormatter.age(now.timeIntervalSince(expiry)))",
                                        steps: [login], details: details)
            }
            if cli.loggedIn == true, let method = cli.authMethod, ["api-key", "api_key", "console", "bedrock", "vertex", "foundry"].contains(method) {
                return ReadingDiagnosis(cause: "Claude Code is signed in via \(method), which does not report Claude subscription limits",
                                        steps: [login], details: details)
            }
        }
        func issue(_ id: String) -> SourceIssue? { issues.first { $0.sourceID == id } }
        if issue("claude-cli")?.kind == .signedOut {
            return ReadingDiagnosis(cause: "The personal Claude Code CLI reports it is signed out", steps: [login], details: details)
        }
        var steps: [String] = []
        let cause: String
        if let t3 = issue("t3-logs"), t3.kind == .revoked {
            cause = "Cannot verify T3’s personal Claude account: \(t3.reason)"
            steps.append("Check T3 settings and set t3Instance in RingBar’s config to the personal Claude instance using ~/.claude. " + retry)
        } else if let reason = unknownReason, reason.hasPrefix("reset at") {
            cause = "The Claude week has reset and no new limit reading has arrived yet"
            steps.append("\(turn) " + retry)
        } else if let reason = unknownReason, reason.hasPrefix("last reading is") {
            cause = "The \(reason), past the \(span) limit"
            steps.append(turn + " " + retry)
        } else if let t3 = issue("t3-logs"), t3.reason.contains("search budget") {
            cause = t3.line
            steps.append("Retry to continue scanning T3 logs.")
        } else if sources.contains("t3-logs") {
            cause = issue("t3-logs").map { $0.reason == "no recent personal Claude rate-limit events"
                ? "No usable Claude limit event found in T3 in the last \(span)" : $0.line } ?? "No usable T3 limit event"
            steps.append("Run any Claude turn in T3 (a one-line prompt is enough). " + retry)
        } else {
            cause = unknownReason.map { "No Claude reading: \($0)" } ?? "No configured Claude source has a reading"
            steps.append("Add \"t3-logs\" to the Claude subscription’s sources so T3 sessions report the limit. " + retry)
        }
        if let usageGuard = issue("usage-guard"), usageGuard.reason.hasPrefix("not found") {
            steps.append("usage-guard’s cache is not on this Mac. Install its hooks if you use it.")
        }
        if let statusline = issue("statusline") {
            steps.append("Check the statusline tee (\(statusline.reason)) and run a Claude Code turn in Terminal.")
        } else if !sources.contains("statusline") {
            steps.append("To also count Claude Code in Terminal, add the statusline tee (scripts/statusline-tee.py) and \"statusline\" to sources.")
        }
        if cli?.loggedIn == true {
            let update = cli?.updateCommand ?? "claude update"
            steps.append("If turns run but nothing arrives, update Claude Code (`\(update)`)" +
                         (cli?.version.map { "; this Mac has \($0)" } ?? "") + ".")
        } else if cli == nil || cli?.loggedIn == nil {
            steps.append("If that fails, check the sign-in with `claude auth status`; sign in again with `claude auth login`.")
        }
        return ReadingDiagnosis(cause: cause, steps: steps, details: details)
    }
}
