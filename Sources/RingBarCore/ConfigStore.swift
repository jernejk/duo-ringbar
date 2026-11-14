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

    /// The Codex subscriptions a live account check (`--banked-check`) may contact: only those named by a config that
    /// actually loaded. A fallback (missing file, errors) never stands in, because its account isn't one the user chose.
    public var liveCheckSubscriptions: Result<[SubscriptionConfig], LiveCheckRefusal> {
        if usingFallback || !errors.isEmpty { return .failure(.fallback) }
        let subs = config.enabledRings.flatMap(\.orderedSubscriptions).filter { $0.provider == .codex }
        return subs.isEmpty ? .failure(.noCodexSubscription) : .success(subs)
    }
}

public enum LiveCheckRefusal: Error, Sendable, Equatable, CustomStringConvertible {
    case fallback
    case noCodexSubscription

    public var description: String {
        switch self {
        case .fallback: "not checking: the config didn't load (see above), so no account is contacted; fix or create it first"
        case .noCodexSubscription: "no enabled codex subscriptions"
        }
    }
}

public enum ConfigWriteError: Error, Sendable, Equatable, CustomStringConvertible {
    case symlink
    case changedOnDisk
    case unreadable
    case invalid
    case clientAccount
    case missing
    case writeFailed(String)

    public var description: String {
        switch self {
        case .symlink: "the config file is a symlink; RingBar does not write through symlinks"
        case .changedOnDisk: "the config file changed on disk; reloaded instead of overwriting it"
        case .unreadable: "the config file is not valid JSON; not overwritten"
        case .invalid: "the config file has errors, so RingBar is using a fallback; fix them first"
        case .clientAccount: "the config path names a client account folder; RingBar never writes there"
        case .missing: "the config file no longer exists; RingBar didn't recreate it"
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
        func refuse(_ message: String, stamp: FileStamp? = nil) -> LoadedConfig {
            LoadedConfig(config: fallback, issues: [.error("\(message); \(fallbackNote)")], usingFallback: true, stamp: stamp)
        }
        if PathGuard.touchesClientAccount(url) {
            return refuse("not reading \(url.path): its path names a client account folder")
        }
        if FileStat.lstat(url.path) == nil {
            // Defaults are written only on a first run; a file that vanishes later never replaces the settings in use.
            if lastGood != nil {
                return refuse("no config file at \(url.path) (reopen RingBar to start again from the defaults)")
            }
            guard createIfMissing else {
                return LoadedConfig(config: RingBarConfig.builtInDefault,
                                    issues: [.warning("no config file at \(url.path); using built-in defaults")],
                                    usingFallback: true, stamp: nil)
            }
            guard Self.ancestorsAreReal(url.deletingLastPathComponent()) else {
                return refuse("not creating \(url.path): a parent folder is a symlink")
            }
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(RingBarConfig.defaultJSON.utf8).write(to: url, options: .atomic)
            } catch {
                return refuse("could not create \(url.path): \(error.localizedDescription)")
            }
        }
        guard let stat = FileStat.lstat(url.path) else { return refuse("\(url.path) disappeared while loading") }
        if stat.isSymlink { return refuse("\(url.path) is a symlink; RingBar reads only a real file") }
        if !stat.isRegular { return refuse("\(url.path) is not a regular file") }
        if stat.size > Self.maxBytes { return refuse("\(url.path) is over 1 MB") }
        guard let data = FileRead.whole(url.path, maxBytes: Self.maxBytes) else {
            return refuse("\(url.path) could not be read (check its permissions)")
        }
        let config: RingBarConfig
        do {
            config = try JSONDecoder().decode(RingBarConfig.self, from: data)
        } catch {
            return refuse("\(url.lastPathComponent): \(Self.describe(error))", stamp: FileStamp(stat))
        }
        let issues = ConfigValidator.validate(config, home: home)
            + ConfigKeys.unknown(in: data).map { .warning("unknown key \"\($0)\" is ignored; check its spelling") }
        if issues.contains(where: \.isError) {
            return LoadedConfig(config: fallback, issues: issues + [.warning(fallbackNote)], usingFallback: true,
                                stamp: FileStamp(stat))
        }
        return LoadedConfig(config: config, issues: issues, usingFallback: false, stamp: FileStamp(stat))
    }

    public func setMonochrome(_ on: Bool, expected: FileStamp?) -> Result<FileStamp, ConfigWriteError> {
        if PathGuard.touchesClientAccount(url) { return .failure(.clientAccount) }
        guard let stat = FileStat.lstat(url.path) else { return .failure(.missing) }
        if stat.isSymlink || !Self.ancestorsAreReal(url.deletingLastPathComponent()) { return .failure(.symlink) }
        if let expected, expected != FileStamp(stat) { return .failure(.changedOnDisk) }
        guard stat.isRegular, let data = FileRead.whole(url.path, maxBytes: Self.maxBytes),
              let text = String(data: data, encoding: .utf8),
              let before = try? JSONDecoder().decode(RingBarConfig.self, from: data) else { return .failure(.unreadable) }
        // A file with errors isn't what RingBar is showing, so flipping its key would change nothing visible.
        if ConfigValidator.validate(before, home: home).contains(where: \.isError) { return .failure(.invalid) }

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

    /// Choices for the config's enumerated values, keyed by JSON key, so a typo's message lists what would work.
    static let choices: [String: [String]] = [
        "provider": ProviderKind.allCases.map(\.rawValue),
        "layout": ["combined", "separate"],
        "fillAnchor": ["outer", "clockwise"],
        "mode": ["off", "notify", "auto"],
    ]

    static func describe(_ error: Error) -> String {
        switch error {
        case DecodingError.keyNotFound(let key, let ctx):
            return "missing \"\(key.stringValue)\"\(path(ctx).map { " in \($0)" } ?? "")"
        case DecodingError.typeMismatch(let type, let ctx):
            return "\(path(ctx) ?? "the file") should be \(expected(type))"
        case DecodingError.valueNotFound(let type, let ctx):
            return "\(path(ctx) ?? "the file") should be \(expected(type)), not null"
        case DecodingError.dataCorrupted(let ctx):
            guard let location = path(ctx) else {
                let detail = ((ctx.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey] as? String)?
                    .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
                guard let detail, !detail.isEmpty else { return "not valid JSON" }
                if detail.hasPrefix("Unexpected end of file") { return "not valid JSON (the file is empty or ends early)" }
                return "not valid JSON (\(detail.prefix(1).lowercased() + detail.dropFirst()))"
            }
            if let key = ctx.codingPath.last?.stringValue, let allowed = choices[key] {
                return "\(location) must be one of \(allowed.joined(separator: ", "))"
            }
            return "\(location) has an invalid value"
        default:
            return "unreadable"
        }
    }

    static func expected(_ type: Any.Type) -> String {
        switch type {
        case is Double.Type, is Int.Type: return "a number"
        case is Bool.Type: return "true or false"
        case is String.Type: return "text in quotes"
        default:
            let name = String(describing: type)
            if name.hasPrefix("Array") { return "a list" }
            if name.hasPrefix("Dictionary") { return "an object" }
            return "a different type"
        }
    }

    private static func path(_ ctx: DecodingError.Context) -> String? {
        let p = ctx.codingPath.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined()
        return p.isEmpty ? nil : (p.hasPrefix(".") ? String(p.dropFirst()) : p)
    }
}
