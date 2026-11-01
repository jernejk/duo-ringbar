import Foundation

public struct FileStamp: Sendable, Equatable {
    public var size: Int64
    public var mtime: Double

    init(_ stat: FileStat) {
        size = stat.size
        mtime = stat.mtime
    }
}

public struct LoadedConfig: Sendable {
    public var config: RingBarConfig
    public var issues: [ConfigIssue]
    public var usingFallback: Bool
    public var stamp: FileStamp?

    public init(config: RingBarConfig, issues: [ConfigIssue], usingFallback: Bool, stamp: FileStamp?) {
        self.config = config
        self.issues = issues
        self.usingFallback = usingFallback
        self.stamp = stamp
    }

    public var errors: [ConfigIssue] { issues.filter(\.isError) }
}

public enum ConfigWriteError: Error, Sendable, Equatable, CustomStringConvertible {
    case symlink
    case changedOnDisk
    case unreadable
    case writeFailed(String)

    public var description: String {
        switch self {
        case .symlink: "the config file is a symlink; RingBar does not write through symlinks"
        case .changedOnDisk: "the config file changed on disk; reloaded instead of overwriting it"
        case .unreadable: "the config file is not valid JSON; not overwritten"
        case .writeFailed(let m): "could not write the config file: \(m)"
        }
    }
}

public struct ConfigStore: Sendable {
    public let url: URL
    public let home: URL

    public init(url: URL, home: URL) {
        self.url = url
        self.home = home
    }

    public static func defaultURL(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/RingBar/config.json")
    }

    public func load(createIfMissing: Bool, lastGood: RingBarConfig?) -> LoadedConfig {
        let fallback = lastGood ?? RingBarConfig.builtInDefault
        let fallbackNote = lastGood == nil ? "using built-in defaults" : "using the last good config"
        if FileStat.lstat(url.path) == nil {
            guard createIfMissing else {
                return LoadedConfig(config: RingBarConfig.builtInDefault,
                                    issues: [.warning("no config file at \(url.path); using built-in defaults")],
                                    usingFallback: true, stamp: nil)
            }
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(RingBarConfig.defaultJSON.utf8).write(to: url, options: .atomic)
            } catch {
                return LoadedConfig(config: fallback, issues: [.error("could not create \(url.path): \(error.localizedDescription)")],
                                    usingFallback: true, stamp: nil)
            }
        }
        guard let data = FileManager.default.contents(atPath: url.path), let stat = FileStat.lstat(url.path) else {
            return LoadedConfig(config: fallback, issues: [.error("config file is unreadable; \(fallbackNote)")],
                                usingFallback: true, stamp: nil)
        }
        let config: RingBarConfig
        do {
            config = try JSONDecoder().decode(RingBarConfig.self, from: data)
        } catch {
            return LoadedConfig(config: fallback, issues: [.error("config.json is not valid (\(Self.describe(error))); \(fallbackNote)")],
                                usingFallback: true, stamp: FileStamp(stat))
        }
        let issues = ConfigValidator.validate(config, home: home)
        if issues.contains(where: \.isError) {
            return LoadedConfig(config: fallback, issues: issues + [.warning(fallbackNote)], usingFallback: true,
                                stamp: FileStamp(stat))
        }
        return LoadedConfig(config: config, issues: issues, usingFallback: false, stamp: FileStamp(stat))
    }

    public func setMonochrome(_ on: Bool, expected: FileStamp?) -> Result<FileStamp, ConfigWriteError> {
        guard let stat = FileStat.lstat(url.path) else { return .failure(.unreadable) }
        if stat.isSymlink { return .failure(.symlink) }
        if let expected, expected != FileStamp(stat) { return .failure(.changedOnDisk) }
        guard let data = FileManager.default.contents(atPath: url.path), let text = String(data: data, encoding: .utf8),
              let before = try? JSONDecoder().decode(RingBarConfig.self, from: data) else { return .failure(.unreadable) }

        let value = on ? "true" : "false"
        let pattern = #""monochrome"\s*:\s*(true|false)"#
        let patched: String
        if let range = text.range(of: pattern, options: .regularExpression) {
            patched = text.replacingCharacters(in: range, with: "\"monochrome\": \(value)")
        } else if let brace = text.firstIndex(of: "{") {
            patched = text.replacingCharacters(in: brace...brace, with: "{\n  \"monochrome\": \(value),")
        } else {
            return .failure(.unreadable)
        }
        guard let after = try? JSONDecoder().decode(RingBarConfig.self, from: Data(patched.utf8)) else {
            return .failure(.unreadable)
        }
        var expectedAfter = before
        expectedAfter.monochrome = on
        guard after == expectedAfter else { return .failure(.unreadable) }
        do {
            try Data(patched.utf8).write(to: url, options: .atomic)
        } catch {
            return .failure(.writeFailed(error.localizedDescription))
        }
        guard let newStat = FileStat.lstat(url.path) else { return .failure(.writeFailed("file vanished")) }
        return .success(FileStamp(newStat))
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case DecodingError.keyNotFound(let key, let ctx):
            "missing \"\(key.stringValue)\"\(path(ctx))"
        case DecodingError.typeMismatch(_, let ctx), DecodingError.valueNotFound(_, let ctx):
            "wrong type\(path(ctx))"
        case DecodingError.dataCorrupted(let ctx):
            ctx.codingPath.isEmpty ? "not JSON" : "invalid value\(path(ctx))"
        default:
            "unreadable"
        }
    }

    private static func path(_ ctx: DecodingError.Context) -> String {
        let p = ctx.codingPath.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined()
        return p.isEmpty ? "" : " at \(p.hasPrefix(".") ? String(p.dropFirst()) : p)"
    }
}
