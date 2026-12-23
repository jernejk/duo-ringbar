import Foundation

/// One weekly reading written by the opt-in statusline tee. The file holds only allowance fields.
struct StatuslineFile: Decodable {
    let observedAt: Date?
    let usedPercent: Double?
    let resetsAt: Date?

    enum CodingKeys: String, CodingKey {
        case observed_at, used_percent, resets_at
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        usedPercent = try c.decodeIfPresent(Double.self, forKey: .used_percent)
        observedAt = Self.date(c, .observed_at)
        resetsAt = Self.date(c, .resets_at)
    }

    /// A keyed container can be asked twice, so a number and a string are both accepted.
    private static func date(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Date? {
        if let n = try? c.decode(Double.self, forKey: key), n.isFinite, n > 0 {
            let seconds = n > 1e12 ? n / 1000 : n
            return Date(timeIntervalSince1970: seconds)
        }
        if let s = try? c.decode(String.self, forKey: key) {
            return ISOTime.parse(s)
        }
        return nil
    }
}

/// Reads `~/.claude/ringbar-statusline.json`. Off unless the subscription lists `statusline`.
/// RingBar never writes this file and never sees the rest of Claude's statusline payload.
public actor StatuslineSource: UsageSource {
    public nonisolated let id = "statusline"
    public nonisolated let label = "Claude statusline"
    public static let relativePath = "ringbar-statusline.json"

    let fileURL: URL
    let claudeRoot: URL
    private var cache: (stat: FileStat, reading: SourceReading)?

    public init(home: URL) {
        claudeRoot = PathGuard.allowedRoot(.claude, home: home)
        fileURL = claudeRoot.appendingPathComponent(Self.relativePath, isDirectory: false)
    }

    public func read(now: Date) -> SourceOutcome {
        let path = fileURL.path, home = claudeRoot.deletingLastPathComponent()
        guard let stat = FileStat.lstat(path, under: home) else {
            return .unavailable("no ~/.claude/ringbar-statusline.json — opt in with the statusline tee")
        }
        guard stat.isRegular, PathGuard.isCanonical(fileURL, root: claudeRoot, relative: Self.relativePath) else {
            return .unavailable("refusing a path that is not ~/.claude/ringbar-statusline.json itself")
        }
        if let cache, cache.stat == stat {
            return validated(cache.reading, now: now)
        }
        guard let data = FileRead.whole(path, maxBytes: 64 << 10, under: home) else {
            return keptOrUnavailable("incomplete or unreadable")
        }
        if let reading = Self.reading(data: data, label: label), ReadingValidator.problem(reading, now: now) == nil {
            cache = (stat, reading)
            return .reading(reading)
        }
        if JSONIntegrity.looksComplete(data) {
            cache = nil
            return .revoked("statusline file has no usable weekly reading")
        }
        return keptOrUnavailable("incomplete or unreadable")
    }

    private func keptOrUnavailable(_ reason: String) -> SourceOutcome {
        guard var reading = cache?.reading else { return .unavailable(reason) }
        reading.note = "showing the last good copy of the incomplete statusline file"
        reading.refreshError = "\(label): \(reason)"
        return .reading(reading)
    }

    private func validated(_ reading: SourceReading, now: Date) -> SourceOutcome {
        if let problem = ReadingValidator.problem(reading, now: now) { return .unavailable(problem) }
        return .reading(reading)
    }

    static func reading(data: Data, label: String) -> SourceReading? {
        guard let file = try? JSONDecoder().decode(StatuslineFile.self, from: data),
              let observedAt = file.observedAt,
              let used = file.usedPercent, used.isFinite, (0...100).contains(used)
        else { return nil }
        return SourceReading(usedFraction: used / 100,
                             window: file.resetsAt.map { .fixed(end: $0, length: 7 * 86_400) },
                             observedAt: observedAt, source: label)
    }
}
