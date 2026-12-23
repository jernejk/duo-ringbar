import Foundation

struct RolloutLine: Decodable {
    struct Payload: Decodable {
        let type: String?
        let rate_limits: RateLimits?
    }

    struct RateLimits: Decodable {
        let limit_id: String?
        let primary: Window?
        let secondary: Window?
        let plan_type: String?
    }

    struct Window: Decodable {
        let used_percent: Double?
        let window_minutes: Double?
        let resets_at: Double?
    }

    let timestamp: String?
    let type: String?
    let payload: Payload?

    static let weeklyMinutes = 10_080.0

    static func reading(line: Data, label: String, now: Date) -> SourceReading? {
        guard let decoded = try? JSONDecoder().decode(RolloutLine.self, from: line),
              decoded.type == "event_msg", decoded.payload?.type == "token_count",
              let limits = decoded.payload?.rate_limits, limits.limit_id == nil || limits.limit_id == "codex",
              !SharedPlan.named(limits.plan_type),
              let stamp = decoded.timestamp, let observedAt = ISOTime.parse(stamp),
              let week = [limits.primary, limits.secondary].compactMap({ $0 })
                  .first(where: { $0.window_minutes == weeklyMinutes }),
              let used = week.used_percent
        else { return nil }
        let reading = SourceReading(usedFraction: used / 100,
                                    window: week.resets_at.map { .fixed(end: Date(timeIntervalSince1970: $0), length: weeklyMinutes * 60) },
                                    observedAt: observedAt, source: label, plan: limits.plan_type,
                                    quotas: [limits.primary, limits.secondary].compactMap {
                                        QuotaReading.shortWindow(minutes: $0?.window_minutes, percent: $0?.used_percent, reset: $0?.resets_at)
                                    })
        return ReadingValidator.problem(reading, now: now) == nil ? reading : nil
    }
}

public actor RolloutSource: UsageSource {
    public nonisolated let id = "rollouts"
    public nonisolated let label = "Codex rollouts"
    let codexHome: URL
    let sessions: URL
    let maxAge: TimeInterval
    private var reader: IncrementalLogReader
    private var retained: SourceReading?

    /// A resumed or long-running session keeps appending to the folder of the day it started, so files are chosen by
    /// modification time across about two months of day folders, not just the newest few. That is a supported-history
    /// limit: a session resumed from further back isn't read, though any newer session reports the same account-wide usage.
    static let dayFolderLimit = 62

    public init(codexHome: URL, maxAge: TimeInterval) {
        self.init(codexHome: codexHome, maxAge: maxAge, reader: IncrementalLogReader(initialTail: 512 << 10, maxTail: 4 << 20))
    }

    init(codexHome: URL, maxAge: TimeInterval, reader: IncrementalLogReader) {
        self.codexHome = codexHome
        sessions = codexHome.appendingPathComponent("sessions", isDirectory: true)
        self.maxAge = maxAge
        self.reader = reader
        self.reader.home = codexHome.deletingLastPathComponent()
    }

    static func newestDayFolders(in sessions: URL, home: URL, limit: Int) -> [URL] {
        func children(_ url: URL, digits: Int) -> [URL] {
            FileRead.directoryNames(url.path, under: home)
                .filter { $0.count == digits && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
                .sorted(by: >)
                .map { url.appendingPathComponent($0, isDirectory: true) }
                .filter { FileStat.lstat($0.path)?.isDirectory == true }
        }
        var days: [URL] = []
        for year in children(sessions, digits: 4) {
            for month in children(year, digits: 2) {
                for day in children(month, digits: 2) {
                    days.append(day)
                    if days.count >= limit { return days }
                }
            }
        }
        return days
    }

    public func read(now: Date) -> SourceOutcome {
        let home = codexHome.deletingLastPathComponent()
        guard let st = FileStat.lstat(sessions.path, under: home) else { return .unavailable("no ~/.codex/sessions folder") }
        guard st.isDirectory, PathGuard.isCanonical(sessions, root: codexHome, relative: "sessions") else {
            return .unavailable("refusing a sessions folder that is not ~/.codex/sessions itself")
        }
        let floor = max(now.addingTimeInterval(-maxAge), (retained?.observedAt ?? .distantPast).addingTimeInterval(-60))
        let files = Self.newestDayFolders(in: sessions, home: home, limit: Self.dayFolderLimit)
            .flatMap { day in
                FileRead.directoryNames(day.path, under: home)
                    .filter { $0.hasPrefix("rollout-") && $0.hasSuffix(".jsonl") }
                    .map { day.appendingPathComponent($0, isDirectory: false).path }
            }
            .compactMap { path -> (String, FileStat)? in
                guard let st = FileStat.lstat(path), st.isRegular, st.mtimeDate >= floor else { return nil }
                return (path, st)
            }
            .sorted { $0.1.mtime > $1.1.mtime }

        let matcher = LineMatcher(markers: ["\"rate_limits\"", "\"token_count\""], maxLineBytes: 64 << 10)
        var budget = ScanBudget(bytes: 8 << 20, files: 16)
        let label = label
        for (path, stat) in files {
            if !reader.isUnchanged(path, stat: stat) && !budget.takeFile() { break }
            let found = reader.scan(path: path, stat: stat, matcher: matcher, budget: &budget) {
                RolloutLine.reading(line: $0, label: label, now: now)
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
                                             : "no recent weekly rate-limit events")
    }
}
