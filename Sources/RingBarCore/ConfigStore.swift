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
    case clientPath
    case symlink
    case changedOnDisk
    case unreadable
    case writeFailed(String)

    public var description: String {
        switch self {
        case .clientPath: "RingBar cannot use a config in a client account directory"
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

    public static let maxBytes = 1 << 20

    public static func defaultURL(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/RingBar/config.json")
    }

    static func ancestorsAreReal(_ directory: URL) -> Bool {
        var current = directory.standardizedFileURL
        while FileStat.lstat(current.path) == nil && current.path != "/" { current.deleteLastPathComponent() }
        return current.resolvingSymlinksInPath().path == current.path
    }

    public func load(createIfMissing: Bool, lastGood: RingBarConfig?) -> LoadedConfig {
        let fallback = lastGood ?? RingBarConfig.builtInDefault
        let fallbackNote = lastGood == nil ? "using built-in defaults" : "using the last good config"
        guard PathGuard.isPersonalPath(url) else {
            return LoadedConfig(config: fallback, issues: [.error(ConfigWriteError.clientPath.description)],
                                usingFallback: true, stamp: nil)
        }
        if FileStat.lstat(url.path) == nil {
            guard createIfMissing else {
                return LoadedConfig(config: RingBarConfig.builtInDefault,
                                    issues: [.warning("no config file at \(url.path); using built-in defaults")],
                                    usingFallback: true, stamp: nil)
            }
            guard Self.ancestorsAreReal(url.deletingLastPathComponent()) else {
                return LoadedConfig(config: fallback, issues: [.error("not creating \(url.path): a parent folder is a symlink")],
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
        guard let stat = FileStat.lstat(url.path), stat.isRegular,
              let data = FileRead.whole(url.path, maxBytes: Self.maxBytes) else {
            return LoadedConfig(config: fallback,
                                issues: [.error("config file is unreadable, a symlink, not a regular file, or over 1 MB; \(fallbackNote)")],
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
        guard PathGuard.isPersonalPath(url) else { return .failure(.clientPath) }
        guard let stat = FileStat.lstat(url.path) else { return .failure(.unreadable) }
        if stat.isSymlink || !Self.ancestorsAreReal(url.deletingLastPathComponent()) { return .failure(.symlink) }
        if let expected, expected != FileStamp(stat) { return .failure(.changedOnDisk) }
        guard stat.isRegular, let data = FileRead.whole(url.path, maxBytes: Self.maxBytes),
              let text = String(data: data, encoding: .utf8),
              let before = try? JSONDecoder().decode(RingBarConfig.self, from: data) else { return .failure(.unreadable) }

        let value = on ? "true" : "false"
        let patched: String
        if let range = Self.topLevelValueRange(of: "monochrome", in: text) {
            patched = text.replacingCharacters(in: range, with: value)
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

    static func topLevelValueRange(of key: String, in text: String) -> Range<String.Index>? {
        let bytes = Array(text.utf8)
        var depth = 0, i = 0
        func skipSpace(_ j: Int) -> Int {
            var j = j
            while j < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[j]) { j += 1 }
            return j
        }
        while i < bytes.count {
            switch bytes[i] {
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                depth += 1
                i += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth -= 1
                i += 1
            case UInt8(ascii: "\""):
                var j = i + 1
                while j < bytes.count, bytes[j] != UInt8(ascii: "\"") { j += bytes[j] == UInt8(ascii: "\\") ? 2 : 1 }
                let name = String(decoding: bytes[(i + 1)..<min(j, bytes.count)], as: UTF8.self)
                let afterKey = skipSpace(j + 1)
                if depth == 1, name == key, afterKey < bytes.count, bytes[afterKey] == UInt8(ascii: ":") {
                    let start = skipSpace(afterKey + 1)
                    for literal in ["true", "false"] where Array(bytes[start..<min(start + literal.utf8.count, bytes.count)]) == Array(literal.utf8) {
                        let utf8 = text.utf8
                        let lower = utf8.index(utf8.startIndex, offsetBy: start)
                        return lower..<utf8.index(lower, offsetBy: literal.utf8.count)
                    }
                    return nil
                }
                i = j + 1
            default:
                i += 1
            }
        }
        return nil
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
