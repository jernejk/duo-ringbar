import Foundation

/// The limits Claude Code prints for `/usage`. The command is answered by the CLI itself: no model turn, no tokens.
/// Every reply has to prove that before a number from it is used.
enum ClaudeUsage {
    enum Failure: Error, Equatable, CustomStringConvertible {
        case unsafeReply, noLimits, invalidReset

        var description: String {
            switch self {
            case .unsafeReply: "Claude Code did not confirm a zero-token /usage command"
            case .noLimits: "Claude Code reported no weekly subscription limit"
            case .invalidReset: "Claude Code's reset time could not be read"
            }
        }
    }

    private struct Reply: Decodable {
        struct Usage: Decodable {
            let input_tokens: Int
            let output_tokens: Int
            let cache_creation_input_tokens: Int?
            let cache_read_input_tokens: Int?

            var none: Bool { [input_tokens, output_tokens, cache_creation_input_tokens ?? 0, cache_read_input_tokens ?? 0].allSatisfy { $0 == 0 } }
        }
        let is_error: Bool
        let num_turns: Int
        let local_command: String
        let usage: Usage
        let result: String
    }

    /// Whether anything in the reply says a model ran, even if the rest of it is malformed. Asked of every reply, also of
    /// one that otherwise looks fine: any counter above zero means that asking costs something.
    static func reportsWork(_ data: Data) -> Bool {
        String(decoding: data, as: UTF8.self).contains(
            /"(num_turns|(total|input|output|cache_creation_input|cache_read_input|ephemeral_5m_input|ephemeral_1h_input|thinking|reasoning)_tokens|(input|output|cacheReadInput|cacheCreationInput)Tokens|total_cost_usd|cost_usd|costUSD)"\s*:\s*"?[0.]*[1-9]/)
    }

    static func reading(from data: Data, now: Date, label: String) throws -> SourceReading {
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data), !reply.is_error, reply.local_command == "usage",
              reply.num_turns == 0, reply.usage.none else { throw Failure.unsafeReply }
        var week: (used: Double, window: UsageWindow?)?
        var quotas: [QuotaReading] = []
        for line in reply.result.split(separator: "\n") {
            guard let limit = try limit(String(line), now: now) else { continue }
            if limit.key == ClaudeLimit.week {
                week = (limit.used, limit.window)
            } else if limit.window != nil {
                quotas.append(QuotaReading(key: limit.key, title: ClaudeLimit.title(limit.key), used: limit.used, window: limit.window))
            }
        }
        guard let week else { throw Failure.noLimits }
        let pending = week.window == nil
        // A week with use in it always has a reset. Without one the number can't be placed in time.
        guard !pending || week.used == 0 else { throw Failure.invalidReset }
        var reading = SourceReading(usedFraction: week.used, window: week.window, observedAt: now, source: label,
                             note: pending ? "week starts on first use" : nil, windowPending: pending, quotas: quotas)
        reading.note(heldResets(in: reply.result, now: now))
        return reading
    }

    /// What the reply says about resets that wait to be used. A line about them that isn't a count, also the offer of a 5-hour
    /// reset that anyone can take once a week, may stand in for one, so it doesn't mean that there are none.
    static func heldResets(in text: String, now: Date) -> ManualResetReport {
        let lines = text.split(separator: "\n").map(String.init)
        if let balance = lines.lazy.compactMap({ heldResets($0, now: now) }).first { return .counted(balance) }
        let mentioned = lines.contains { line in
            // A line about a limit itself also says when it resets.
            let line = line.lowercased()
            return line.contains("limit-reset") || !line.contains("current ") && line.contains(/\bresets?\b/)
                && line.contains(/\b(?:[0-9]+\s+(?:[a-z0-9\-]+\s+){0,2}resets?|remaining|left|available|held|banked|saved|kept|unused|use by|expires?)\b/)
        }
        return mentioned ? .unreadable : .omitted
    }

    /// Claude Code 2.1.345 words it in two ways: "/limit-reset · 2 weekly resets · first expires Dec 27 at 10am (Australia/Brisbane)"
    /// and "/limit-reset to use your weekly reset · 1 left · use by Dec 27 at 10am (Australia/Brisbane)".
    static func heldResets(_ line: String, now: Date) -> ManualResetBalance? {
        let count: Int?, rest: String
        if let match = line.firstMatch(of: /^\s*\/limit-reset\s+·\s+([0-9]{1,2})\s+(?:[A-Za-z0-9\-]+\s+){0,2}resets?\b([^\n]*)$/) {
            (count, rest) = (Int(match.1), String(match.2))
        } else if let match = line.firstMatch(of: /^\s*\/limit-reset\s+to\s+use\s+your\s+[^·]{1,40}·\s+([0-9]{1,2})\s+(?:[A-Za-z0-9\-]+\s+){0,3}left\b([^\n]*)$/) {
            (count, rest) = (Int(match.1), String(match.2))
        } else { return nil }
        guard let count else { return nil }
        var expiries: [Date] = []
        if let date = rest.firstMatch(of: /(?:expires|use by)\s+([^(·]+?)\s*(?:\(([A-Za-z_\/+\-0-9]{1,48})\))?\s*$/),
           let zone = date.2.map({ TimeZone(identifier: String($0)) }) ?? .current, let end = resetDate(String(date.1), zone: zone, now: now) {
            expiries = [end]
        }
        return ManualResetBalance(count: count, expiries: expiries, checkedAt: now)
    }

    /// One line such as "Current week (all models): 40% used · day 3 of 7 · resets Dec 27 at 10am (Australia/Brisbane)".
    static func limit(_ line: String, now: Date) throws -> (key: String, used: Double, window: UsageWindow?)? {
        guard let match = line.firstMatch(of: /^\s*Current (session|week)(?: \(([^)]{1,40})\))?:\s*([0-9]{1,3}(?:\.[0-9]+)?)% used(.*)$/),
              let percent = Double(match.3) else { return nil }
        let session = match.1 == "session"
        let key = session ? ClaudeLimit.fiveHours : ClaudeLimit.weekKey(model: match.2.map(String.init))
        guard let key else { return nil }
        var window: UsageWindow?
        if let reset = String(match.4).firstMatch(of: /resets\s+([^(·]+?)\s*\(([A-Za-z_\/+\-0-9]{1,48})\)/) {
            guard let zone = TimeZone(identifier: String(reset.2)), let end = resetDate(String(reset.1), zone: zone, now: now) else {
                throw Failure.invalidReset
            }
            window = .fixed(end: end, length: session ? 5 * 3_600 : 7 * 86_400)
        }
        return (key, percent / 100, window)
    }

    /// "Dec 27 at 10am", "Jan 2, 2027 at 9:59am" or, for a reset within a day, just "4:30pm".
    static func resetDate(_ text: String, zone: TimeZone, now: Date) -> Date? {
        guard let m = text.wholeMatch(of: /(?:([A-Z][a-z]{2})[a-z]*\.? ([0-9]{1,2})(?:,? ([0-9]{4}))?,?(?: at)? )?([0-9]{1,2})(?::([0-9]{2}))?\s?([ap]m)/),
              let hour12 = Int(m.4), (1...12).contains(hour12) else { return nil }
        let minute = m.5.flatMap { Int($0) } ?? 0
        guard (0...59).contains(minute) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var parts = calendar.dateComponents([.year, .month, .day], from: now)
        parts.hour = hour12 % 12 + (m.6 == "pm" ? 12 : 0)
        parts.minute = minute
        // The CLI rounds to the minute, so a reset due right now can read as just past.
        let earliest = now.addingTimeInterval(-120)
        guard let month = m.1, let day = m.2.flatMap({ Int($0) }) else {
            guard let today = calendar.date(from: parts) else { return nil }
            return today >= earliest ? today : calendar.date(byAdding: .day, value: 1, to: today)
        }
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        guard let index = months.firstIndex(of: String(month)), (1...31).contains(day) else { return nil }
        parts.month = index + 1
        parts.day = day
        if let year = m.3.flatMap({ Int($0) }) {
            parts.year = year
            return calendar.date(from: parts)
        }
        guard let date = calendar.date(from: parts) else { return nil }
        if date >= earliest { return date }
        parts.year = (parts.year ?? 0) + 1
        return calendar.date(from: parts)
    }
}

/// Names for Claude's limits, shared by every source that reports them so their history joins up.
enum ClaudeLimit {
    static let week = "seven_day"
    static let fiveHours = "five_hour"

    static func weekKey(model: String?) -> String? {
        guard let model, model.lowercased() != "all models" else { return week }
        let words = model.lowercased().split { !$0.isASCII || !$0.isLetter && !$0.isNumber }.filter { $0 != "only" }
        return words.isEmpty ? nil : ([week] + words.map(String.init)).joined(separator: "_")
    }

    static func title(_ key: String) -> String {
        switch key {
        case fiveHours: return "5h"
        case "one_day": return "Daily"
        case week: return "Week"
        default:
            guard key.hasPrefix(week + "_") else { return key.replacingOccurrences(of: "_", with: " ") }
            return key.dropFirst(week.count + 1).split(separator: "_").map(\.capitalized).joined(separator: " ") + " week"
        }
    }
}

/// `claude -p /usage`, in safe mode and without a saved session. T3's logs only mention the limit when a turn starts,
/// so between turns this is what keeps the Claude reading current, and it is the only source of the per-model weeks.
actor ClaudeUsageSource: UsageSource {
    typealias Runner = @Sendable (URL, [String], URL, String, TimeInterval) async throws -> Data

    static let arguments = ["-p", "/usage", "--output-format", "json", "--model", "haiku", "--safe-mode", "--strict-mcp-config",
                            "--tools", "", "--no-session-persistence"]
    /// Another source this recent makes a call unnecessary …
    static let yieldsWithin: TimeInterval = 600
    /// … until the per-model weeks are this old.
    static let relaxedInterval: TimeInterval = 3_600

    nonisolated let id = "claude-cli"
    nonisolated let label = "Claude Code /usage"
    nonisolated let launchesCommand = true
    private let locate: @Sendable () -> URL?
    private let home: URL
    private let runner: Runner
    private let throttle: ThrottledReading

    init(locate: @escaping @Sendable () -> URL?, home: URL, minInterval: TimeInterval = 900, pauses: PauseLedger = PauseLedger(),
         runner: @escaping Runner = CLIRunner.outputKeepingFailures) {
        self.locate = locate
        self.home = home
        self.runner = runner
        throttle = pauses.throttle("claude-cli", account: home.path, minInterval: minInterval)
    }

    init(binary: URL, home: URL, minInterval: TimeInterval = 900, pauses: PauseLedger = PauseLedger(),
         runner: @escaping Runner = CLIRunner.outputKeepingFailures) {
        self.init(locate: { binary }, home: home, minInterval: minInterval, pauses: pauses, runner: runner)
    }

    func read(now: Date) async -> SourceOutcome {
        await throttle.read(now: now) { try await self.fetch(now: now) }
    }

    func read(now: Date, freshest: Date?) async -> SourceOutcome {
        // Refresh Now means now: the other source may be recent and still not know the per-model weeks.
        if let freshest, now.timeIntervalSince(freshest) < Self.yieldsWithin, await !throttle.skipsWait,
           case .reading(let last) = await throttle.remembered(at: now), now.timeIntervalSince(last.observedAt) < Self.relaxedInterval {
            return .reading(last)
        }
        return await read(now: now)
    }

    func retry(manual: Bool) async { await throttle.retry(manual: manual) }

    func recallResets() async { await throttle.recallResets() }

    private func fetch(now: Date) async throws -> SourceReading {
        // The CLI uses ~/.claude, so the folder must still be the personal one on every call.
        guard case .success(let account) = PathGuard.validate("~/.claude", as: .claude, home: home) else {
            throw CLIRunner.Failure.invalidDirectory
        }
        try ProtectedLink.refuse(in: [".claude"], home: home)
        guard let binary = locate() else { throw ThrottledReading.NotInstalled(description: "no claude binary found") }
        let worked = ThrottledReading.Revocation(reason: "Claude Code /usage reported a model turn")
        let signedOut = ThrottledReading.SignedOut(description: "Claude Code is signed out")
        let reply: Data
        do {
            reply = try await runner(binary, Self.arguments, home, account.path, 45)
        } catch is CLIRunner.WorkReported {
            throw worked
        } catch let exit as CLIRunner.Exit {
            if ClaudeUsage.reportsWork(exit.output) { throw worked }
            if CLIRunner.saysSignedOut(exit.output) { throw signedOut }
            throw exit
        }
        if ClaudeUsage.reportsWork(reply) { throw worked }
        do {
            return try ClaudeUsage.reading(from: reply, now: now, label: label)
        } catch ClaudeUsage.Failure.unsafeReply {
            if CLIRunner.saysSignedOut(reply) { throw signedOut }
            throw ClaudeUsage.Failure.unsafeReply
        }
    }
}
