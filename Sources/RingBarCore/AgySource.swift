import Foundation

enum AgyUsage {
    static let week: TimeInterval = 7 * 86_400

    enum Failure: Error, Equatable, CustomStringConvertible {
        case unsafeReply, malformed, missingWeekly, invalidFraction, invalidReset

        var description: String {
            switch self {
            case .unsafeReply: "Antigravity did not confirm a successful zero-token /usage command"
            case .malformed: "unexpected Antigravity /usage data"
            case .missingWeekly: "Antigravity /usage has no weekly quota"
            case .invalidFraction: "Antigravity remaining fraction is outside 0–1"
            case .invalidReset: "Antigravity quota reset time is invalid"
            }
        }
    }

    private struct GuardFields: Decodable {
        struct Command: Decodable { let name: String }
        struct Usage: Decodable { let total_tokens: Int }

        let status: String
        let num_turns: Int
        let usage: Usage
        let command: Command
    }

    private struct Reply: Decodable {
        struct Command: Decodable {
            struct Payload: Decodable {
                let groups: [Group]
                let banked: Banked

                private enum CodingKeys: String, CodingKey { case groups, banked_resets }

                init(from decoder: Decoder) throws {
                    let fields = try decoder.container(keyedBy: CodingKeys.self)
                    groups = try fields.decode([Group].self, forKey: .groups)
                    // An extra: a list in another shape must not cost the usage reading.
                    if try !fields.contains(.banked_resets) || fields.decodeNil(forKey: .banked_resets) {
                        banked = .omitted
                    } else {
                        banked = (try? fields.decode([BankedReset].self, forKey: .banked_resets)).map(Banked.listed) ?? .unreadable
                    }
                }
            }
            let data: Payload
        }
        let command: Command
    }

    /// One kind of manual reset. The names are those in agy 1.6.3 (`QuotaSummaryBankedReset`), which leaves out what is empty.
    private struct BankedReset: Decodable {
        let count: Int
        let expires: Date?

        private enum CodingKeys: String, CodingKey { case reset_id, display_label, remaining_count, expire_time }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            if fields.contains(.remaining_count) {
                count = try fields.decode(Int.self, forKey: .remaining_count)
            } else {
                // One without a count is one reset, but only if it is a reset at all.
                let names = try [CodingKeys.reset_id, .display_label].compactMap { try fields.decodeIfPresent(String.self, forKey: $0) }
                guard names.contains(where: { !$0.isEmpty }) else {
                    throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not a banked reset"))
                }
                count = 1
            }
            expires = try fields.decodeIfPresent(String.self, forKey: .expire_time).flatMap(ISOTime.parse)
        }
    }

    private enum Banked {
        case listed([BankedReset]), omitted, unreadable

        func report(now: Date) -> ManualResetReport {
            guard case .listed(let resets) = self else {
                if case .omitted = self { return .omitted }
                return .unreadable
            }
            // A number this high is not a count of resets.
            guard resets.allSatisfy({ (0...100).contains($0.count) }) else { return .unreadable }
            let live = resets.filter { $0.expires.map { $0 > now } ?? true }
            return .counted(ManualResetBalance(count: live.reduce(0) { $0 + $1.count }, expiries: live.flatMap { reset in
                reset.expires.map { Array(repeating: $0, count: reset.count) } ?? []
            }, checkedAt: now))
        }
    }

    private struct Group: Decodable {
        let name: String
        let buckets: [Bucket]
    }

    private struct Quota: Decodable {
        let remaining_fraction: Double
        let reset_time: String?

        func checked() throws -> (left: Double, reset: Date) {
            guard (0...1).contains(remaining_fraction) else { throw Failure.invalidFraction }
            if reset_time == nil && remaining_fraction == 1 { return (1, Date(timeIntervalSince1970: 0)) }
            guard let reset = reset_time.flatMap(ISOTime.parse) else { throw Failure.invalidReset }
            return (remaining_fraction, reset)
        }
    }

    private enum Bucket: Decodable {
        case weekly(Quota), fiveHour(Quota), unknown

        private enum CodingKeys: String, CodingKey { case window }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            switch try fields.decode(String.self, forKey: .window) {
            case "weekly": self = .weekly(try Quota(from: decoder))
            case "5h": self = .fiveHour(try Quota(from: decoder))
            default: self = .unknown
            }
        }
    }

    private struct GroupUsage {
        let name: String
        var weekly: (left: Double, reset: Date)?
        var fiveHour: (left: Double, reset: Date)?

        /// A week that hasn't started: nothing used and either a rolling reset about seven days out, or no reset at all.
        /// agy 1.5.18 reports an unused group's reset as 1970-01-01 (any reset at or before now counts the same).
        func isPending(at now: Date) -> Bool {
            guard let weekly else { return false }
            // Use in the 5-hour window means the week has started, even while the weekly figure still rounds to 100 %.
            guard weekly.left == 1, (fiveHour?.left ?? 1) == 1 else { return false }
            return weekly.reset <= now || abs(weekly.reset.timeIntervalSince(now) - AgyUsage.week) <= 30 * 60
        }

        /// A weekly bucket that can be the headline: started, with its reset still ahead.
        func hasActiveWeek(at now: Date) -> Bool {
            guard let weekly else { return false }
            return weekly.reset > now && !isPending(at: now)
        }

        func detail(headline: Bool, formatter: DisplayFormatter) -> ReadingDetail? {
            var parts: [String] = []
            var warning = false
            if let weekly {
                if weekly.left == 0 {
                    parts.append("week used up · resets \(formatter.dayTime(weekly.reset))")
                    warning = true
                } else {
                    parts.append("\(DisplayFormatter.percent(weekly.left)) left this week")
                }
            }
            if let fiveHour {
                if fiveHour.left == 0 {
                    parts.append("5h used up · resets \(formatter.dayTime(fiveHour.reset))")
                    warning = true
                } else if headline {
                    parts.append("5h \(DisplayFormatter.percent(fiveHour.left)) left")
                }
            }
            guard !parts.isEmpty else { return nil }
            return ReadingDetail("\(name): " + parts.joined(separator: " · "), warning: warning)
        }
    }

    /// Whether a reply (even one from a failed run, or one that isn't valid JSON) says a model turn ran or any tokens
    /// were used. Each field counts on its own, so one malformed field can't hide another.
    static func reportsWork(_ data: Data) -> Bool {
        func positive(_ value: Any?) -> Bool {
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return false }
            return number.doubleValue > 0
        }
        if let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if positive(reply["num_turns"]) { return true }
            if let usage = reply["usage"] as? [String: Any], workCounters.contains(where: { positive(usage[$0]) }) { return true }
        }
        // A malformed or truncated reply: look for the same counters anywhere in what was printed.
        let text = String(decoding: data, as: UTF8.self)
        return text.contains(/"(num_turns|input_tokens|output_tokens|thinking_tokens|reasoning_tokens|cache_read_tokens|cache_write_tokens|total_tokens|total_cost_usd|cost_usd)"\s*:\s*"?[0.]*[1-9]/)
    }

    /// The usage counters that mean a model ran (not limits such as `max_output_tokens`, nor timings).
    static let workCounters = ["input_tokens", "output_tokens", "thinking_tokens", "reasoning_tokens", "cache_read_tokens",
                               "cache_write_tokens", "total_tokens"]

    static func reading(from data: Data, now: Date, label: String) throws -> SourceReading {
        let decoder = JSONDecoder()
        guard let guardFields = try? decoder.decode(GuardFields.self, from: data),
              guardFields.status == "SUCCESS", guardFields.command.name == "usage",
              guardFields.num_turns == 0, guardFields.usage.total_tokens == 0 else { throw Failure.unsafeReply }
        guard let reply = try? decoder.decode(Reply.self, from: data) else { throw Failure.malformed }
        let groups = try reply.command.data.groups.map { group in
            var usage = GroupUsage(name: group.name)
            for bucket in group.buckets {
                switch bucket {
                case .weekly(let quota):
                    let value = try quota.checked()
                    if usage.weekly.map({ value.left < $0.left }) ?? true { usage.weekly = value }
                case .fiveHour(let quota):
                    let value = try quota.checked()
                    if usage.fiveHour.map({ value.left < $0.left }) ?? true { usage.fiveHour = value }
                case .unknown:
                    continue
                }
            }
            return usage
        }
        guard groups.contains(where: { $0.weekly != nil }) else { throw Failure.missingWeekly }
        let headline = groups.indices
            .filter { groups[$0].hasActiveWeek(at: now) }
            .min { (groups[$0].weekly?.left ?? 1) < (groups[$1].weekly?.left ?? 1) }
        let formatter = DisplayFormatter()
        let details = groups.indices.compactMap { groups[$0].detail(headline: $0 == headline, formatter: formatter) }
        var quotas: [QuotaReading] = []
        for group in groups {
            let slug = group.name.lowercased().split { !$0.isASCII || !$0.isLetter && !$0.isNumber }.joined(separator: "-")
            if let w = group.weekly {
                quotas.append(QuotaReading(key: slug + "-week", title: group.name + " · weekly", used: 1 - w.left,
                                window: group.hasActiveWeek(at: now) ? .fixed(end: w.reset, length: week) : nil))
            }
            if let w = group.fiveHour {
                quotas.append(QuotaReading(key: slug + "-5h", title: group.name + " · 5h", used: 1 - w.left,
                                window: w.reset > now ? .fixed(end: w.reset, length: 18000) : nil))
            }
        }
        let banked = reply.command.data.banked.report(now: now)
        if let headline, let weekly = groups[headline].weekly {
            var reading = SourceReading(usedFraction: 1 - weekly.left, window: .fixed(end: weekly.reset, length: week),
                                 observedAt: now, source: label, plan: groups[headline].name, details: details, quotas: quotas)
            reading.note(banked)
            return reading
        }
        var reading = SourceReading(usedFraction: 0, window: nil, observedAt: now, source: label,
                             note: "week starts on first use", details: details, windowPending: true, quotas: quotas)
        reading.note(banked)
        return reading
    }
}

enum AgySourceError: Error, CustomStringConvertible {
    case versionCheckFailed, unsupportedVersion, timedOut

    var description: String {
        switch self {
        case .versionCheckFailed: "could not run agy --version"
        case .unsupportedVersion: "unsupported agy version (needs major 1, minor 5 or later)"
        case .timedOut: "Antigravity /usage timed out"
        }
    }
}

actor AgySource: UsageSource {
    typealias Runner = @Sendable (URL, [String], URL, String, TimeInterval) async throws -> Data

    nonisolated let id = "agy"
    nonisolated let label = "Antigravity /usage"
    nonisolated let launchesCommand = true
    private let locate: @Sendable () -> URL?
    private let home: URL
    private let runner: Runner
    private let throttle: ThrottledReading

    init(locate: @escaping @Sendable () -> URL?, home: URL, pauses: PauseLedger = PauseLedger(),
         runner: @escaping Runner = CLIRunner.outputKeepingFailures) {
        self.locate = locate
        self.home = home
        self.runner = runner
        throttle = pauses.throttle("agy", account: home.path, minInterval: 900)
    }

    init(binary: URL, home: URL, pauses: PauseLedger = PauseLedger(),
         runner: @escaping Runner = CLIRunner.outputKeepingFailures) {
        self.init(locate: { binary }, home: home, pauses: pauses, runner: runner)
    }

    static func defaultBinary(home: URL, configured: String?) -> URL? {
        if let configured { return CLIRunner.executable(at: PathGuard.expand(configured, home: home)) }
        return CLIRunner.firstExecutable(["/opt/homebrew/bin/agy", "/usr/local/bin/agy", home.path + "/.local/bin/agy"])
    }

    /// How to ask this version for its quota without a model turn, or nil when no way is known to be safe.
    /// From 1.6.2 `agy usage` is a command of its own, which can never be read as a prompt.
    static func usageArguments(version data: Data) -> [String]? {
        let version = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = version.wholeMatch(of: /(?:[Aa]gy(?: version)?\s+|Antigravity(?: CLI)?(?: version)?\s+)?v?([0-9]+)\.([0-9]+)\.([0-9]+)/),
              Int(match.1) == 1, let minor = Int(match.2), let patch = Int(match.3), minor >= 5 else { return nil }
        return (minor, patch) >= (6, 2) ? ["usage", "--output-format", "json"]
            : ["-p", "/usage", "--output-format", "json", "--print-timeout", "30s"]
    }

    static func supportsVersion(_ data: Data) -> Bool { usageArguments(version: data) != nil }

    func read(now: Date) async -> SourceOutcome {
        await throttle.read(now: now) { try await self.fetch(now: now) }
    }

    func retry(manual: Bool) async { await throttle.retry(manual: manual) }

    func recallResets() async { await throttle.recallResets() }

    /// Each call (at most every 15 min, backing off after failures) first checks `agy --version`, because agy updates
    /// itself: the usage command only runs on a version verified to answer it without a model turn. Anything that can
    /// pass by itself (offline, mid-update, a timeout, an odd reply) is retried with back-off and keeps the last
    /// reading. Only a reply that says a model turn ran withdraws the reading and pauses the source for a day.
    private static let reads = [".gemini", ".agents"]

    private func fetch(now: Date) async throws -> SourceReading {
        try ProtectedLink.refuse(in: Self.reads, home: home)
        guard let binary = locate() else { throw ThrottledReading.NotInstalled(description: "no usable agy binary found") }
        let directory = try CLIRunner.workingDirectory(home: home, subdirectory: ".gemini")
        let version: Data
        do {
            version = try await runner(binary, ["--version"], home, directory, 30)
        } catch AppServerError.cancelled {
            throw AppServerError.cancelled
        } catch {
            throw AgySourceError.versionCheckFailed
        }
        guard let arguments = Self.usageArguments(version: version) else { throw AgySourceError.unsupportedVersion }

        let worked = ThrottledReading.Revocation(reason: "Antigravity /usage reported a model turn")
        let signedOut = ThrottledReading.SignedOut(description: "Antigravity CLI is signed out")
        // Before every start, so also after the version check.
        try ProtectedLink.refuse(in: Self.reads, home: home)
        let reply: Data
        do {
            reply = try await runner(binary, arguments, home, directory, 30)
        } catch is CLIRunner.WorkReported {
            throw worked
        } catch AppServerError.timedOut {
            throw AgySourceError.timedOut
        } catch let exit as CLIRunner.Exit {
            if AgyUsage.reportsWork(exit.output) { throw worked }
            if CLIRunner.saysSignedOut(exit.output) { throw signedOut }
            throw exit
        }
        // A total of zero doesn't clear a reply whose other counters say that a model answered.
        if AgyUsage.reportsWork(reply) { throw worked }
        do {
            return try AgyUsage.reading(from: reply, now: now, label: label)
        } catch AgyUsage.Failure.unsafeReply {
            if CLIRunner.saysSignedOut(reply) { throw signedOut }
            throw AgyUsage.Failure.unsafeReply
        }
    }
}
