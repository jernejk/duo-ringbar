import Foundation

struct T3Binding: Decodable {
    struct Instance: Decodable {
        let driver: String?
        let config: Config?
    }

    struct Config: Decodable {
        let homePath: String?
        let env: [String: String]?
        let environment: [String: String]?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            homePath = try? c.decodeIfPresent(String.self, forKey: .homePath)
            env = try? c.decodeIfPresent([String: String].self, forKey: .env)
            environment = try? c.decodeIfPresent([String: String].self, forKey: .environment)
        }

        enum CodingKeys: String, CodingKey { case homePath, env, environment }
    }

    struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    static let instanceKey = CodingUserInfoKey(rawValue: "ringbar.t3.instance")!

    let instance: Instance?

    init(from decoder: Decoder) throws {
        guard let name = decoder.userInfo[Self.instanceKey] as? String else {
            instance = nil
            return
        }
        let root = try decoder.container(keyedBy: Key.self)
        let instances = try? root.nestedContainer(keyedBy: Key.self, forKey: Key(stringValue: "providerInstances"))
        instance = try instances?.decodeIfPresent(Instance.self, forKey: Key(stringValue: name))
    }

    static func check(settingsData: Data, instance: String, home: URL) -> String? {
        let decoder = JSONDecoder()
        decoder.userInfo[instanceKey] = instance
        guard let binding = try? decoder.decode(T3Binding.self, from: settingsData) else {
            return "T3 settings are unreadable"
        }
        guard let found = binding.instance else { return "T3 has no provider instance \"\(instance)\"" }
        guard found.driver == "claudeAgent" else { return "T3 instance \"\(instance)\" is not a Claude instance" }
        let homePath = found.config?.homePath ?? ""
        if !homePath.isEmpty, case .failure = PathGuard.validate(homePath, as: .claude, home: home) {
            return "T3 instance \"\(instance)\" is not bound to ~/.claude"
        }
        for env in [found.config?.env, found.config?.environment].compactMap({ $0 }) {
            if let dir = env["CLAUDE_CONFIG_DIR"], case .failure = PathGuard.validate(dir, as: .claude, home: home) {
                return "T3 instance \"\(instance)\" overrides CLAUDE_CONFIG_DIR away from ~/.claude"
            }
        }
        return nil
    }
}

struct T3Envelope: Decodable {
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

    static func reading(line: Data, instance: String, label: String) -> SourceReading? {
        guard line.first == UInt8(ascii: "["), let close = line.firstIndex(of: UInt8(ascii: "]")),
              let brace = line[close...].firstIndex(of: UInt8(ascii: "{")),
              let stamp = String(data: line[line.index(after: line.startIndex)..<close], encoding: .utf8),
              let observedAt = ISOTime.parse(stamp),
              let envelope = try? JSONDecoder().decode(T3Envelope.self, from: Data(line[brace...])),
              envelope.provider == "claudeAgent", envelope.kind == "protocol",
              envelope.providerSessionId?.hasPrefix("provider-session:provider-instance:\(instance):thread:") == true,
              let payload = envelope.event?.payload, payload.type == "rate_limit_event",
              let week = payload.rate_limit_info?.unifiedWindows?["seven_day"],
              let utilization = week.utilization, let reset = week.resetsAt
        else { return nil }
        return SourceReading(usedFraction: utilization,
                             window: .fixed(end: Date(timeIntervalSince1970: reset), length: 7 * 86_400),
                             observedAt: observedAt, source: label)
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
    private var binding: (stat: FileStat, problem: String?)?
    private var retained: SourceReading?

    public init(instance: String, home: URL, maxAge: TimeInterval) {
        self.instance = instance
        self.home = home
        self.maxAge = maxAge
        userData = PathGuard.allowedRoot(.t3, home: home).appendingPathComponent("userdata", isDirectory: true)
    }

    func bindingProblem() -> String? {
        let settings = userData.appendingPathComponent("settings.json")
        guard let stat = FileStat.lstat(settings.path), stat.isRegular else { return "T3 settings not found" }
        if let binding, binding.stat == stat { return binding.problem }
        guard stat.size < 8 << 20, let data = FileManager.default.contents(atPath: settings.path) else {
            return "T3 settings are unreadable"
        }
        let problem = T3Binding.check(settingsData: data, instance: instance, home: home)
        binding = (stat, problem)
        return problem
    }

    public func read(now: Date) -> SourceOutcome {
        if let problem = bindingProblem() {
            retained = nil
            return .unavailable(problem)
        }
        let dir = userData.appendingPathComponent("logs/provider", isDirectory: true)
        guard let dirStat = FileStat.lstat(dir.path), dirStat.isDirectory else { return .unavailable("no T3 provider logs") }

        let floor = max(now.addingTimeInterval(-maxAge), (retained?.observedAt ?? .distantPast).addingTimeInterval(-60))
        let files = FileRead.directoryNames(dir.path)
            .filter { $0.hasPrefix("events.") && $0.hasSuffix(".log") }
            .compactMap { name -> (String, FileStat)? in
                let path = dir.appendingPathComponent(name).path
                guard let st = FileStat.lstat(path), st.isRegular, st.mtimeDate >= floor else { return nil }
                return (path, st)
            }
            .sorted { $0.1.mtime > $1.1.mtime }

        let matcher = LineMatcher(markers: ["\"rate_limit_event\"", "provider-instance:\(instance):thread:"],
                                  maxLineBytes: 16 << 10)
        var budget = ScanBudget(bytes: 8 << 20, files: 12)
        let instance = instance, label = label
        for (path, stat) in files {
            if !reader.isUnchanged(path, stat: stat) && !budget.takeFile() { break }
            let found = reader.scan(path: path, stat: stat, matcher: matcher, budget: &budget) {
                T3Envelope.reading(line: $0, instance: instance, label: label)
            }
            if let found, found.observedAt > retained?.observedAt ?? .distantPast { retained = found }
            if budget.exhausted { break }
        }
        reader.prune(keeping: Set(files.map(\.0)))

        if let retained {
            var r = retained
            if budget.exhausted { r.note = "search budget reached" }
            return .reading(r)
        }
        return .unavailable(budget.exhausted ? "search budget reached before a reading was found"
                                             : "no recent personal Claude rate-limit events")
    }
}
