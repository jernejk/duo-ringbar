import Foundation

struct T3Binding: Decodable {
    struct Instance: Decodable {
        let driver: String
        let config: Config?
    }

    struct Config: Decodable {
        let homePath: String?
        let env: EnvOverride?
        let environment: EnvOverride?
    }

    struct EnvOverride: Decodable {
        let CLAUDE_CONFIG_DIR: String?
    }

    private enum CodingKeys: String, CodingKey { case providerInstances }
    private let instances: [String: Instance]

    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: CodingKeys.self)
        instances = root.contains(.providerInstances)
            ? try root.decode([String: Instance].self, forKey: .providerInstances)
            : [:]
    }

    static func check(settingsData: Data, instance: String, home: URL) -> String? {
        guard let binding = try? JSONDecoder().decode(T3Binding.self, from: settingsData),
              binding.instances.values.allSatisfy({ !$0.driver.isEmpty }) else {
            return "T3 settings are unreadable"
        }
        guard case .success = PathGuard.validate("~/.claude", as: .claude, home: home) else {
            return "T3's personal Claude directory is unavailable"
        }
        guard let found = binding.instances[instance] else {
            // T3 omits its built-in instance until it is customized.
            if instance == "claudeAgent", !binding.instances.values.contains(where: { $0.driver == "claudeAgent" }) {
                return nil
            }
            return "T3's settings don't list the \"\(instance)\" instance, so its account can't be checked"
        }
        guard found.driver == "claudeAgent" else { return "T3 instance \"\(instance)\" is not a Claude instance" }
        let homePath = found.config?.homePath ?? ""
        if !homePath.isEmpty, case .failure = PathGuard.validate(homePath, as: .claude, home: home) {
            return "T3 instance \"\(instance)\" is not bound to ~/.claude"
        }
        for env in [found.config?.env, found.config?.environment].compactMap({ $0 }) {
            if let dir = env.CLAUDE_CONFIG_DIR, case .failure = PathGuard.validate(dir, as: .claude, home: home) {
                return "T3 instance \"\(instance)\" overrides CLAUDE_CONFIG_DIR away from ~/.claude"
            }
        }
        return nil
    }
}

struct T3Envelope: Decodable {
    struct Session: Decodable { let providerSessionId: String? }

    /// True only for a line shaped exactly like a T3 event, `[ISO8601] TAG: {json}`, whose top-level providerSessionId
    /// belongs to an instance other than `instance`. Footers, conversation text and look-alikes don't count. Only that
    /// one field of another instance's line is decoded; its usage and conversation are never read.
    static func isOtherInstance(line: Data, instance: String) -> Bool {
        guard let body = eventBody(line),
              let session = (try? JSONDecoder().decode(Session.self, from: body))?.providerSessionId,
              session.hasPrefix("provider-session:provider-instance:") else { return false }
        return !session.hasPrefix("provider-session:provider-instance:\(instance):thread:")
    }

    /// The JSON of a line in the one shape T3's provider logs use, `[ISO8601] TAG: {…}`, with TAG 1–16 word characters
    /// (every line in the logs seen on 15 Nov 2026 was `NTIVE`).
    static func eventBody(_ line: Data) -> Data? {
        guard line.first == UInt8(ascii: "["), let close = line.firstIndex(of: UInt8(ascii: "]")),
              let stamp = String(data: line[line.index(after: line.startIndex)..<close], encoding: .utf8),
              ISOTime.parse(stamp) != nil else { return nil }
        func isTag(_ byte: UInt8) -> Bool {
            (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || byte == 0x5F || byte == 0x2D
        }
        var i = line.index(after: close)
        guard i < line.endIndex, line[i] == UInt8(ascii: " ") else { return nil }
        i = line.index(after: i)
        let tagStart = i
        while i < line.endIndex, isTag(line[i]) { i = line.index(after: i) }
        guard (1...16).contains(line.distance(from: tagStart, to: i)),
              line[i...].starts(with: Data(": {".utf8)) else { return nil }
        return Data(line[line.index(i, offsetBy: 2)...])
    }

    struct Event: Decodable { let payload: Payload? }

    struct Payload: Decodable {
        let type: String?
        let rate_limit_info: Info?
    }

    struct Info: Decodable { let unifiedWindows: [String: Window]? }

    struct Window: Decodable {
        let utilization: Double?
        let resetsAt: Double?
    }

    let provider: String?
    let kind: String?
    let providerSessionId: String?
    let event: Event?

    static func reading(line: Data, instance: String, label: String, now: Date) -> SourceReading? {
        guard line.first == UInt8(ascii: "["), let close = line.firstIndex(of: UInt8(ascii: "]")),
              let brace = line[close...].firstIndex(of: UInt8(ascii: "{")),
              let stamp = String(data: line[line.index(after: line.startIndex)..<close], encoding: .utf8),
              let observedAt = ISOTime.parse(stamp),
              let envelope = try? JSONDecoder().decode(T3Envelope.self, from: Data(line[brace...])),
              envelope.provider == "claudeAgent", envelope.kind == "protocol",
              envelope.providerSessionId?.hasPrefix("provider-session:provider-instance:\(instance):thread:") == true,
              let payload = envelope.event?.payload, payload.type == "rate_limit_event",
              let week = payload.rate_limit_info?.unifiedWindows?["seven_day"],
              let utilization = week.utilization
        else { return nil }
        let reading = SourceReading(usedFraction: utilization,
                                    window: week.resetsAt.map { .fixed(end: Date(timeIntervalSince1970: $0), length: 7 * 86_400) },
                                    observedAt: observedAt, source: label,
                                    quotas: (payload.rate_limit_info?.unifiedWindows ?? [:]).sorted { $0.key < $1.key }.compactMap { key, entry in
                                        guard key != "seven_day", let used = entry.utilization, let end = entry.resetsAt else { return nil }
                                        let duration: Double
                                        switch key {
                                        case "five_hour": duration = 18000
                                        case "one_day": duration = 86400
                                        // One week per model: opus, sonnet, fable and whatever comes next.
                                        case _ where key.hasPrefix("seven_day_") && key.utf8.count <= 40: duration = 604800
                                        default: return nil
                                        }
                                        return QuotaReading(key: key, title: ClaudeLimit.title(key), used: used,
                                                            window: .fixed(end: Date(timeIntervalSince1970: end), length: duration))
                                    })
        return ReadingValidator.problem(reading, now: now) == nil ? reading : nil
    }
}

public actor T3LogSource: UsageSource {
    public nonisolated let id = "t3-logs"
    public nonisolated let label = "T3 logs"
    let instance: String
    let home: URL
    let userData: URL
    let maxAge: TimeInterval
    private var reader = IncrementalLogReader(initialTail: 1 << 20, maxTail: 4 << 20)
    private var boundSince = Date.distantPast
    private var retained: SourceReading?

    public init(instance: String, home: URL, maxAge: TimeInterval) {
        self.instance = instance
        self.home = home
        reader.home = home
        self.maxAge = maxAge
        userData = PathGuard.allowedRoot(.t3, home: home).appendingPathComponent("userdata", isDirectory: true)
    }

    var t3Root: URL { PathGuard.allowedRoot(.t3, home: home) }

    /// T3 names a further account of a provider "claudeAgent_…" or "codex_…". RingBar uses only the first one.
    static func isPersonalInstance(_ name: String) -> Bool {
        let name = name.lowercased()
        return !name.hasPrefix("claudeagent_") && !name.hasPrefix("codex_")
    }

    /// A cheap prefilter for another instance's event line; `T3Envelope.isOtherInstance` makes the decision.
    static let envelopeEvidence = Data(#""providerSessionId":"provider-session:provider-instance:"#.utf8)

    func bindingProblem() -> String? {
        guard Self.isPersonalInstance(instance) else { return "RingBar cannot use a client provider instance" }
        // Every accepted binding resolves to the personal ~/.claude (PathGuard allows no other Claude root), so check
        // that root on every read: a cached binding must not outlive ~/.claude being redirected to another account.
        if case .failure(let error) = PathGuard.validate("~/.claude", as: .claude, home: home) {
            return "~/.claude no longer passes the personal-account check: \(error)"
        }
        let settings = userData.appendingPathComponent("settings.json", isDirectory: false)
        guard let stat = FileStat.lstat(settings.path, under: home) else { return "T3 settings not found" }
        guard stat.isRegular, PathGuard.isCanonical(settings, root: t3Root, relative: "userdata/settings.json") else {
            return "T3 settings are not at ~/.t3/userdata/settings.json itself"
        }
        guard let data = FileRead.whole(settings.path, maxBytes: 8 << 20, under: home) else { return "T3 settings are unreadable" }
        let problem = T3Binding.check(settingsData: data, instance: instance, home: home)
        if boundSince != stat.mtimeDate {
            // The cutoff moved: candidates the reader cached under the old one must be found again under the new one.
            boundSince = stat.mtimeDate
            reader.cursors.removeAll()
        }
        if let retained, retained.observedAt < boundSince { self.retained = nil }
        return problem
    }

    public func read(now: Date) -> SourceOutcome {
        if let problem = bindingProblem() {
            retained = nil
            reader.cursors.removeAll()
            return .revoked(problem)
        }
        let dir = userData.appendingPathComponent("logs/provider", isDirectory: true)
        guard let dirStat = FileStat.lstat(dir.path, under: home) else { return .unavailable("no T3 provider logs") }
        guard dirStat.isDirectory, PathGuard.isCanonical(dir, root: t3Root, relative: "userdata/logs/provider") else {
            return .unavailable("T3 logs are not at ~/.t3/userdata/logs/provider itself")
        }

        let floor = max(now.addingTimeInterval(-maxAge), (retained?.observedAt ?? .distantPast).addingTimeInterval(-60), boundSince)
        let files = FileRead.directoryNames(dir.path, under: home)
            .filter { $0.hasPrefix("events.") && $0.hasSuffix(".log") }
            .compactMap { name -> (String, FileStat)? in
                let path = dir.appendingPathComponent(name, isDirectory: false).path
                guard let st = FileStat.lstat(path), st.isRegular, st.mtimeDate >= floor else { return nil }
                return (path, st)
            }
            .sorted { $0.1.mtime > $1.1.mtime }

        let instanceMarker = "provider-instance:\(instance):thread:"
        let matcher = LineMatcher(markers: ["\"rate_limit_event\"", instanceMarker], maxLineBytes: 16 << 10)
        // A small fleet writes to twenty logs at once. Twelve files a poll left the newest limit event unread.
        var budget = ScanBudget(bytes: 32 << 20, files: 64)
        var probeBudget = ScanBudget(bytes: 16 << 20, files: 256)
        let instance = instance, label = label
        for (path, stat) in files {
            if reader.cursor(for: path, matching: stat) == nil {
                guard probeBudget.takeFile() else { break }
                if !reader.probe(path: path, stat: stat, marker: Data(instanceMarker.utf8),
                                 evidence: Self.envelopeEvidence,
                                 confirm: { T3Envelope.isOtherInstance(line: $0, instance: instance) },
                                 bytes: 64 << 10, budget: &probeBudget) { continue }
            }
            if !reader.isUnchanged(path, stat: stat) && !budget.takeFile() { break }
            let boundSince = boundSince
            let found = reader.scan(path: path, stat: stat, matcher: matcher, budget: &budget) { line in
                T3Envelope.reading(line: line, instance: instance, label: label, now: now)
                    .flatMap { $0.observedAt >= boundSince ? $0 : nil }
            }
            // Cached candidates skip the extraction filter, so the cutoff is checked again here.
            if let found, found.observedAt >= boundSince, found.observedAt > retained?.observedAt ?? .distantPast { retained = found }
            if budget.exhausted { break }
        }
        reader.prune(keeping: Set(files.map(\.0)))

        let limited = budget.exhausted || probeBudget.exhausted
        if let retained {
            var r = retained
            // Worth a mention only when the reading is old enough that a newer one may be waiting in an unread log.
            if limited, now.timeIntervalSince(r.observedAt) > 1_800 { r.note = "search budget reached" }
            return .reading(r)
        }
        return .unavailable(limited ? "search budget reached before a reading was found"
                                    : "no recent personal Claude rate-limit events")
    }
}
