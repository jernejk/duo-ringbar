import CryptoKit
import Darwin
import Foundation
import os

public struct HistoryScanStats: Sendable {
    public fileprivate(set) var files = 0
    public fileprivate(set) var steps = 0
    public fileprivate(set) var bytesRead: Int64 = 0
    public fileprivate(set) var oversizedLines = 0
    public fileprivate(set) var codexTotals = 0
    public fileprivate(set) var codexExplicitSeparateReasoning = 0
    public fileprivate(set) var codexTotalsIncludeReasoning = 0
    public fileprivate(set) var codexTotalsExcludeReasoning = 0
    public fileprivate(set) var codexTotalsWithReasoning = 0
}

public actor TokenScanner {
    private let store: HistoryStore
    private let home: URL
    private let stepBytes: Int64
    private let stepLimit: Int?
    private let afterRead: (@Sendable () -> Void)?
    private let log = Logger(subsystem: "me.jkdev.RingBar", category: "history-scan")
    private var pending: (RingBarConfig, Date)?
    private var worker: Task<HistoryScanStats, Error>?
    private var reportedError = false

    public init(store: HistoryStore, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.init(store: store, home: home, stepBytes: 64 << 20)
    }

    init(store: HistoryStore, home: URL, stepBytes: Int64, stepLimit: Int? = nil,
         afterRead: (@Sendable () -> Void)? = nil) {
        self.store = store
        self.home = home
        self.stepBytes = max(1, stepBytes)
        self.stepLimit = stepLimit
        self.afterRead = afterRead
    }

    public func signal(config: RingBarConfig, now: Date) {
        guard config.history.enabled else { return }
        pending = (config, now)
        if worker == nil {
            worker = Task(priority: .utility) { try await drain() }
        }
    }

    public func scanOnce(config: RingBarConfig, now: Date = Date()) async throws -> HistoryScanStats {
        signal(config: config, now: now)
        guard let worker else { return HistoryScanStats() }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    public func cancel() async {
        pending = nil
        worker?.cancel()
        _ = await worker?.result
    }

    public static func mappingWarnings(config: RingBarConfig, home: URL) -> [String] {
        [ProviderKind.claude, .codex].compactMap { provider in
            let mapping = LogAccount.mapping(provider, config: config, home: home)
            return mapping.count > 1
                ? "Multiple \(provider.rawValue) subscriptions match the personal account. History uses \(mapping.account.id)."
                : nil
        }
    }

    private func drain() async throws -> HistoryScanStats {
        defer { worker = nil }
        var stats = HistoryScanStats()
        do {
            while let (config, now) = pending {
                pending = nil
                try Task.checkCancellation()
                try await scan(config: config, now: now, stats: &stats)
            }
            return stats
        } catch {
            if !(error is CancellationError), !reportedError {
                reportedError = true
                log.notice("History scan stopped: \(String(describing: error), privacy: .public)")
            }
            throw error
        }
    }

    private func scan(config: RingBarConfig, now: Date, stats: inout HistoryScanStats) async throws {
        let decoder = JSONDecoder()
        for provider in [ProviderKind.claude, .codex] {
            let mapping = LogAccount.mapping(provider, config: config, home: home)
            let account = mapping.account
            for path in try LogPath.files(for: provider, home: home) {
                stats.files += 1
                let hash = path.hash
                // Keep one descriptor and its high-water mark for this pass. Rotation is picked up on the next pass.
                guard let log = OpenLog(path: path), let highWater = log.initial else { continue }
                var cursor = try await store.scanCursor(hash)
                var streamHint: Data?
                while true {
                    try Task.checkCancellation()
                    if let cursor, cursor.unchanged(highWater) { break }
                    let persisted = cursor
                    var next = cursor ?? ScanCursor(file: highWater)
                    let reset: Bool
                    do {
                        reset = try cursor.map { try !log.matches($0, highWater: highWater, stats: &stats) } ?? false
                        if reset { next = ScanCursor(file: highWater) }
                        if provider == .codex, next.codex == nil {
                            let id = try streamHint ?? log.sessionIdentity(decoder: decoder, stats: &stats)
                            next.codex = CodexPosition(stream: id)
                        } else if next.codex?.stream == nil, let streamHint {
                            next.codex?.stream = streamHint
                        }
                    } catch LogChanged.changed {
                        break
                    }
                    let canonical: CanonicalStream?
                    if let stream = next.codex?.stream {
                        canonical = try await store.canonicalStream(stream)
                    } else {
                        canonical = nil
                    }
                    if let codex = next.codex, codex.published,
                       canonical?.revision != codex.revision || canonical?.chain != codex.chain {
                        // A copy overtook this path. Its old cursor describes a prefix of a different revision.
                        next = ScanCursor(file: highWater)
                        next.codex = CodexPosition(stream: codex.stream)
                    }
                    let previousDraft = persisted?.codex.flatMap { $0.published ? nil : $0 }
                    var step = ScanStep(cursor: next, canonical: canonical, account: account, config: config,
                                        isRewriting: reset || next.rewriting)
                    do {
                        try log.readStep(&step, stepBytes: stepBytes, decoder: decoder, now: now, stats: &stats)
                    } catch LogChanged.changed {
                        break
                    }
                    afterRead?()
                    try Task.checkCancellation()
                    guard log.stillReadingSameFile else { break }
                    if canonical == nil, next.codex?.stream == nil, let discovered = step.cursor.codex?.stream,
                       try await store.canonicalStream(discovered) != nil {
                        // An unusually late session_meta record identified an existing stream. Compare its prefix on retry.
                        streamHint = discovered
                        continue
                    }
                    let stored = try await store.commitScan(hash: hash, provider: provider, expected: persisted,
                                                            previousDraft: reset ? previousDraft : nil, step: step)
                    guard let stored else { break } // another process committed this cursor or stream first
                    cursor = stored
                    stats.steps += 1
                    if let stepLimit, stats.steps >= stepLimit { return }
                    if stored.reachedEOF { break }
                    await Task.yield()
                }
                await Task.yield()
            }
        }
    }
}

struct LogAccount: Sendable {
    let id: String
    let scope: Scope
    let sourceHome: String
    let subscription: SubscriptionConfig?

    static func mapping(_ provider: ProviderKind, config: RingBarConfig, home: URL) -> (account: Self, count: Int) {
        let kind: PathGuard.Root = provider == .claude ? .claude : .codex
        let raw = "~/\(kind.relative)"
        let sourceHome = PathGuard.allowedRoot(kind, home: home.standardizedFileURL).path
        let fallback = LogAccount(id: provider.rawValue, scope: .personal, sourceHome: sourceHome, subscription: nil)
        guard !PathGuard.hasForbiddenComponent(home.path),
              FileStat.lstat(PathGuard.allowedRoot(kind, home: home).path)?.isSymlink != true else {
            return (fallback, 0)
        }
        var matches: [LogAccount] = []
        for ring in config.enabledRings {
            for sub in ring.orderedSubscriptions where sub.provider == provider {
                let configured = (provider == .claude ? sub.configDir : sub.codexHome) ?? raw
                guard !PathGuard.hasForbiddenComponent(configured),
                      case .success = PathGuard.validate(configured, as: kind, home: home) else { continue }
                matches.append(LogAccount(id: sub.id, scope: ring.scope, sourceHome: sourceHome, subscription: sub))
            }
        }
        return (matches.first ?? fallback, matches.count)
    }
}

private struct LogPath {
    let home: URL
    let provider: ProviderKind
    let components: [String]

    var hash: Data {
        Data(SHA256.hash(data: Data(([home.path] + components).joined(separator: "/").utf8)))
    }

    var filename: String { components.last ?? "" }

    static func files(for provider: ProviderKind, home: URL) throws -> [Self] {
        guard !PathGuard.hasForbiddenComponent(home.path) else { return [] }
        let home = home.standardizedFileURL.resolvingSymlinksInPath()
        guard !PathGuard.hasForbiddenComponent(home.path) else { return [] }
        let root: PathGuard.Root = provider == .claude ? .claude : .codex
        // Check the root before asking PathGuard to resolve it. Never descend through a symlink, even to another
        // directory inside the allowed root. All traversal and later opens are relative to directory descriptors.
        let rootURL = PathGuard.allowedRoot(root, home: home)
        guard FileStat.lstat(rootURL.path)?.isDirectory == true,
              case .success = PathGuard.validate("~/" + root.relative, as: root, home: home)
        else { return [] }
        let homeFD = Darwin.open(home.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard homeFD >= 0 else { return [] }
        defer { close(homeFD) }
        let rootFD = openDirectory(root.relative, in: homeFD)
        guard rootFD >= 0 else { return [] }
        defer { close(rootFD) }

        var files: [Self] = []
        let folders = provider == .claude ? ["projects"] : ["sessions", "archived_sessions"]
        for folder in folders {
            let fd = openDirectory(folder, in: rootFD)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            try walk(fd: fd, prefix: [root.relative, folder])
        }
        return files

        func walk(fd: Int32, prefix: [String]) throws {
            try Task.checkCancellation()
            for name in names(fd).sorted() {
                guard !PathGuard.isForbiddenComponent(name) else { continue }
                var info = Darwin.stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
                switch info.st_mode & S_IFMT {
                case S_IFDIR:
                    let child = openDirectory(name, in: fd)
                    guard child >= 0 else { continue }
                    defer { close(child) }
                    try walk(fd: child, prefix: prefix + [name])
                case S_IFREG where name.hasSuffix(".jsonl"):
                    guard provider == .claude || name.hasPrefix("rollout-") || prefix[1] == "archived_sessions" else { continue }
                    files.append(Self(home: home, provider: provider, components: prefix + [name]))
                default:
                    break
                }
            }
        }
    }

    static func openDirectory(_ name: String, in parent: Int32) -> Int32 {
        openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    }

    private static func names(_ fd: Int32) -> [String] {
        let duplicate = dup(fd)
        guard duplicate >= 0 else { return [] }
        guard let directory = fdopendir(duplicate) else { close(duplicate); return [] }
        defer { closedir(directory) }
        var result: [String] = []
        while let entry = readdir(directory) {
            let size = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                String(validating: $0.prefix(size), as: UTF8.self)
            }
            if let name, name != ".", name != ".." { result.append(name) }
        }
        return result
    }
}

private struct LogVersion {
    let device: Int32
    let inode: Int64
    let size: Int64
    let mtime: Double
    let ctime: Double

    init(_ info: Darwin.stat) {
        device = info.st_dev
        inode = Int64(bitPattern: info.st_ino)
        size = info.st_size
        mtime = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
        ctime = Double(info.st_ctimespec.tv_sec) + Double(info.st_ctimespec.tv_nsec) / 1e9
    }
}

private enum LogChanged: Error { case changed }

private final class OpenLog {
    let path: LogPath
    let fd: Int32
    let parent: Int32
    let initial: LogVersion?

    init?(path: LogPath) {
        var parent = Darwin.open(path.home.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { return nil }
        for name in path.components.dropLast() {
            let next = LogPath.openDirectory(name, in: parent)
            close(parent)
            guard next >= 0 else { return nil }
            parent = next
        }
        let fd = openat(parent, path.filename, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { close(parent); return nil }
        var info = Darwin.stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(fd)
            close(parent)
            return nil
        }
        self.path = path
        self.fd = fd
        self.parent = parent
        initial = LogVersion(info)
    }

    deinit { close(fd); close(parent) }

    var stillReadingSameFile: Bool {
        guard let initial else { return false }
        var current = Darwin.stat()
        guard fstatat(parent, path.filename, &current, AT_SYMLINK_NOFOLLOW) == 0,
              current.st_mode & S_IFMT == S_IFREG else { return false }
        let version = LogVersion(current)
        // Growing files are safe to read up to their original high-water mark.
        return version.device == initial.device && version.inode == initial.inode &&
            (version.size > initial.size || (version.size == initial.size && version.ctime == initial.ctime))
    }

    func bytes(at offset: Int64, count: Int, stats: inout HistoryScanStats) throws -> Data {
        var data = Data(count: count)
        let read = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress, count, offset) }
        guard read == count else { throw LogChanged.changed }
        stats.bytesRead += Int64(read)
        return data
    }

    func checkpoint(_ offset: Int64, stats: inout HistoryScanStats) throws -> Data {
        let length = Int(min(offset, 4 << 10))
        guard length > 0 else { return Data() }
        return Data(SHA256.hash(data: try bytes(at: offset - Int64(length), count: length, stats: &stats)))
    }

    func matches(_ cursor: ScanCursor, highWater: LogVersion, stats: inout HistoryScanStats) throws -> Bool {
        guard cursor.device == highWater.device, cursor.inode == highWater.inode,
              cursor.offset <= highWater.size else { return false }
        return try cursor.checkpoint == checkpoint(cursor.offset, stats: &stats)
    }

    func sessionIdentity(decoder: JSONDecoder, stats: inout HistoryScanStats) throws -> Data? {
        let data = try bytes(at: 0, count: Int(min(initial?.size ?? 0, 64 << 10)), stats: &stats)
        if let end = data.lastIndex(of: 0x0a) {
            for line in data[..<end].split(separator: 0x0a) {
                if let identity = CodexRecord.sessionIdentity(line, decoder: decoder) { return identity }
            }
        }
        let filename = path.filename
        guard filename.hasPrefix("rollout-"), filename.hasSuffix(".jsonl"),
              let uuid = UUID(uuidString: String(filename.dropLast(6).suffix(36))) else { return nil }
        return ScanDigest.identity([uuid.uuidString.lowercased()])
    }

    func readStep(_ step: inout ScanStep, stepBytes: Int64, decoder: JSONDecoder, now: Date,
                  stats: inout HistoryScanStats) throws {
        guard let highWater = initial else { return }
        let start = step.cursor.offset
        let target = min(highWater.size, start + stepBytes)
        var position = start
        var buffer = Data()
        let maxLine = 16 << 20
        while position < highWater.size {
            try Task.checkCancellation()
            // Finish a line across reads, but yield once a normal checkpoint or a discard checkpoint is available.
            if position >= target, step.cursor.offset > start { break }
            let size = Int(min(256 << 10, highWater.size - position,
                               position < target ? target - position : highWater.size - position))
            let data = try bytes(at: position, count: size, stats: &stats)
            var begin = data.startIndex
            while let newline = data[begin...].firstIndex(of: 0x0a) {
                let part = data[begin..<newline]
                if step.cursor.discarding {
                    step.cursor.discarding = false
                } else if buffer.count + part.count > maxLine {
                    stats.oversizedLines += 1
                } else if buffer.isEmpty {
                    step.consume(part, provider: path.provider, decoder: decoder, now: now, stats: &stats)
                } else {
                    buffer.append(part)
                    step.consume(buffer, provider: path.provider, decoder: decoder, now: now, stats: &stats)
                }
                buffer.removeAll(keepingCapacity: false)
                begin = newline + 1
                step.cursor.offset = position + Int64(begin - data.startIndex)
            }
            let tail = data[begin...]
            position += Int64(size)
            if !step.cursor.discarding, buffer.count + tail.count > maxLine {
                stats.oversizedLines += 1
                step.cursor.discarding = true
                buffer.removeAll(keepingCapacity: false)
            }
            if step.cursor.discarding {
                // Inside an oversized line, this is the only cursor allowed between newline boundaries.
                step.cursor.offset = position
            } else {
                buffer.append(tail)
            }
        }
        step.cursor.reachedEOF = position == highWater.size
        step.cursor.device = highWater.device
        step.cursor.inode = highWater.inode
        step.cursor.size = highWater.size
        step.cursor.mtime = highWater.mtime
        step.cursor.ctime = highWater.ctime
        step.cursor.checkpoint = try checkpoint(step.cursor.offset, stats: &stats)
    }
}

private enum ScanDigest {
    static func identity(_ parts: [String]) -> Data {
        var hash = SHA256()
        for part in parts {
            let bytes = Data(part.utf8)
            var count = UInt64(bytes.count).bigEndian
            withUnsafeBytes(of: &count) { hash.update(bufferPointer: $0) }
            hash.update(data: bytes)
        }
        return Data(hash.finalize().prefix(16))
    }
}

private struct ScanCursor: Codable, Equatable {
    var device: Int32
    var inode: Int64
    var size: Int64
    var offset: Int64 = 0
    var mtime: Double
    var ctime: Double
    var reachedEOF = false
    var discarding = false
    var rewriting = false
    var checkpoint = Data()
    var codex: CodexPosition?

    init(file: LogVersion) {
        device = file.device
        inode = file.inode
        size = file.size
        mtime = file.mtime
        ctime = file.ctime
    }

    func unchanged(_ file: LogVersion) -> Bool {
        reachedEOF && device == file.device && inode == file.inode && size == file.size &&
            mtime == file.mtime && ctime == file.ctime
    }
}

private struct CodexPosition: Codable, Equatable {
    var stream: Data?
    var revision = ScanDigest.identity([UUID().uuidString])
    var model = "codex-unknown"
    var totals: RawTokens?
    var chain = Data()
    var events: Int64 = 0
    var published = false

    // Decode the persisted revision instead of assigning a fresh one on restart.
    enum CodingKeys: String, CodingKey { case stream, revision, model, totals, chain, events, published }

    init(stream: Data?) { self.stream = stream }
}

private struct CanonicalStream: Codable, Equatable {
    let revision: Data
    let path: Data
    let chain: Data
    let events: Int64
}

private struct RawTokens: Codable, Equatable {
    var input: Int64 = 0
    var cached: Int64 = 0
    var written: Int64 = 0
    var output: Int64 = 0
    var reasoning: Int64 = 0
    var reportedTotal: Int64?

    enum CodingKeys: String, CodingKey {
        case input = "input_tokens"
        case cached = "cached_input_tokens"
        case written = "cache_write_input_tokens"
        case output = "output_tokens"
        case reasoning = "reasoning_output_tokens"
        case reportedTotal = "total_tokens"
    }

    var isPositive: Bool { input > 0 || cached > 0 || written > 0 || output > 0 || reasoning > 0 }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value(_ key: CodingKeys) throws -> Int64 {
            let n = try c.decodeIfPresent(Int64.self, forKey: key) ?? 0
            guard (0...Int64.max / 4).contains(n) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "invalid token count")
            }
            return n
        }
        input = try value(.input)
        cached = try value(.cached)
        written = try value(.written)
        output = try value(.output)
        reasoning = try value(.reasoning)
        reportedTotal = try c.decodeIfPresent(Int64.self, forKey: .reportedTotal)
    }

    /// A decrease in any cumulative counter starts a new counter segment.
    func delta(after previous: Self?) -> Self? {
        guard let previous, input >= previous.input, cached >= previous.cached, written >= previous.written,
              output >= previous.output, reasoning >= previous.reasoning else { return nil }
        var delta = Self()
        delta.input = input - previous.input
        delta.cached = cached - previous.cached
        delta.written = written - previous.written
        delta.output = output - previous.output
        delta.reasoning = reasoning - previous.reasoning
        return delta
    }
}

private struct ClaudeRecord: Decodable {
    struct Message: Decodable {
        struct Usage: Decodable {
            let input_tokens: Int64?
            let output_tokens: Int64?
            let cache_read_input_tokens: Int64?
            let cache_creation_input_tokens: Int64?
        }
        let id: String?
        let model: String
        let usage: Usage
    }
    let type: String
    let timestamp: String
    let requestId: String?
    let message: Message

    func contribution(account: LogAccount) -> ClaudeContribution? {
        guard let stamp = ISOTime.parse(timestamp) else { return nil }
        let usage = message.usage
        let values = [usage.input_tokens, usage.output_tokens, usage.cache_read_input_tokens,
                      usage.cache_creation_input_tokens].map { max($0 ?? 0, 0) }
        // Claude Code writes synthetic assistant messages (API errors, interruptions) with no model and zero usage:
        // they cost nothing and aren't requests.
        guard values.contains(where: { $0 > 0 }) else { return nil }
        let model = HistoryIdentifier.model(message.model)
        let identity: [String]
        if let messageID = message.id, !messageID.isEmpty, let requestId, !requestId.isEmpty {
            identity = ["ids", messageID, requestId]
        } else {
            identity = ["usage", String(stamp.timeIntervalSince1970), message.model] + values.map { String($0) }
        }
        let digest = ScanDigest.identity([account.id, account.scope.rawValue] + identity)
        // A config edit can remap the same physical account. Keep the original scope when a copied file
        // encounters an already collected request. The home, like the upstream ids, contributes only to a digest.
        let contentKey = ScanDigest.identity([account.sourceHome] + identity)
        return ClaudeContribution(digest: digest, contentKey: contentKey, account: account.id, scope: account.scope, observed: stamp,
                                  model: model, input: values[0], output: values[1], read: values[2], write: values[3])
    }
}

private struct ClaudeContribution {
    let digest: Data
    let contentKey: Data
    let account: String
    let scope: Scope
    var observed: Date
    var model: String
    var input: Int64
    var output: Int64
    var read: Int64
    var write: Int64

    mutating func merge(_ other: Self) {
        if (other.observed, other.model) < (observed, model) { model = other.model }
        observed = min(observed, other.observed)
        input = max(input, other.input)
        output = max(output, other.output)
        read = max(read, other.read)
        write = max(write, other.write)
    }
}

private struct CodexRecord: Decodable {
    struct Payload: Decodable {
        struct Info: Decodable {
            let total_token_usage: RawTokens?
            let last_token_usage: RawTokens?
            let last_usage_includes_reasoning: Bool?
        }
        let id: String?
        let model: String?
        let type: String?
        let info: Info?
        let last_usage_includes_reasoning: Bool?
    }

    let type: String
    let timestamp: String?
    let payload: Payload
    let last_usage_includes_reasoning: Bool?

    static func sessionIdentity(_ line: Data, decoder: JSONDecoder) -> Data? {
        guard line.range(of: Markers.session) != nil,
              let record = try? decoder.decode(Self.self, from: line), record.type == "session_meta",
              let id = record.payload.id, !id.isEmpty else { return nil }
        let canonicalID = UUID(uuidString: id)?.uuidString.lowercased() ?? id
        return ScanDigest.identity([canonicalID])
    }
}

private enum Markers {
    static let usage = Data("\"usage\"".utf8)
    static let assistant = Data("\"assistant\"".utf8)
    static let session = Data("\"session_meta\"".utf8)
    static let context = Data("\"turn_context\"".utf8)
    static let tokens = Data("\"token_count\"".utf8)
    static let limits = Data("\"rate_limits\"".utf8)
}

private struct CodexKey: Hashable {
    let hour: Int64
    let model: String
}

private struct ScanStep {
    var cursor: ScanCursor
    let canonical: CanonicalStream?
    let account: LogAccount
    let config: RingBarConfig
    let isRewriting: Bool
    var adoptCanonical = false
    var claude: [Data: ClaudeContribution] = [:]
    var codex: [CodexKey: TokenBucket] = [:]
    var codexCheckpoints: [(Int64, Data)] = []
    var samples: [Date: HistorySample] = [:]

    mutating func consume(_ line: Data, provider: ProviderKind, decoder: JSONDecoder, now: Date,
                          stats: inout HistoryScanStats) {
        if provider == .claude {
            guard line.range(of: Markers.usage) != nil, line.range(of: Markers.assistant) != nil,
                  String(validating: line, as: UTF8.self) != nil,
                  let decoded = try? decoder.decode(ClaudeRecord.self, from: line), decoded.type == "assistant",
                  let contribution = decoded.contribution(account: account) else { return }
            if claude[contribution.digest] == nil {
                claude[contribution.digest] = contribution
            } else {
                claude[contribution.digest]?.merge(contribution)
            }
            return
        }
        if cursor.codex?.stream == nil, let id = CodexRecord.sessionIdentity(line, decoder: decoder) {
            cursor.codex?.stream = id
        }
        let tokenLine = line.range(of: Markers.tokens) != nil
        guard tokenLine || line.range(of: Markers.context) != nil,
              String(validating: line, as: UTF8.self) != nil else { return }
        if tokenLine, line.range(of: Markers.limits) != nil,
           let sample = UsageBackfill.sample(line: line, account: account, config: config, now: now),
           samples[sample.point.at]?.point.observedAt ?? .distantPast < sample.point.observedAt {
            samples[sample.point.at] = sample
        }
        guard var position = cursor.codex, position.stream != nil,
              let decoded = try? decoder.decode(CodexRecord.self, from: line) else { return }
        if !position.published, let canonical,
           position.events == canonical.events, position.chain == canonical.chain {
            // We have reached exactly the selected stream's prefix. All candidate rows so far duplicate it.
            // Keep the already collected account/scope and apply only the extension.
            codex.removeAll()
            codexCheckpoints.removeAll()
            adoptCanonical = true
        }
        if decoded.type == "turn_context" {
            if let model = decoded.payload.model { position.model = HistoryIdentifier.model(model) }
        } else if decoded.type == "event_msg", decoded.payload.type == "token_count",
                  let info = decoded.payload.info, let total = info.total_token_usage {
            process(total: total, info: info, decoded: decoded, position: &position, stats: &stats)
        } else {
            return
        }

        // A chain over complete relevant records distinguishes consistent extensions even when paths, file
        // inodes or irrelevant transcript lines differ. No event content is written to SQLite.
        var hash = SHA256()
        hash.update(data: position.chain)
        hash.update(data: line)
        position.chain = Data(hash.finalize())
        position.events += 1
        codexCheckpoints.append((position.events, position.chain))
        cursor.codex = position
    }

    private mutating func process(total: RawTokens, info: CodexRecord.Payload.Info, decoded: CodexRecord,
                                  position: inout CodexPosition, stats: inout HistoryScanStats) {
        let includesReasoning = info.last_usage_includes_reasoning ?? decoded.payload.last_usage_includes_reasoning
            ?? decoded.last_usage_includes_reasoning
        let separate = includesReasoning == false
        stats.codexTotals += 1
        if separate { stats.codexExplicitSeparateReasoning += 1 }
        // Codex's total_tokens covers input and output. Comparing those counters verifies the observed schema
        // without retaining any record text or ids.
        if total.reasoning > 0 {
            stats.codexTotalsWithReasoning += 1
            if total.reportedTotal == total.input + total.output + total.reasoning {
                stats.codexTotalsExcludeReasoning += 1
            } else if total.reportedTotal == total.input + total.output, total.reasoning <= total.output {
                stats.codexTotalsIncludeReasoning += 1
            }
        }
        let delta: RawTokens
        if let previous = position.totals {
            delta = total.delta(after: previous) ?? total
        } else if let last = info.last_token_usage, total.delta(after: last) != nil {
            delta = last
        } else {
            delta = total
        }
        position.totals = total
        guard delta.isPositive, let timestamp = decoded.timestamp, let stamp = ISOTime.parse(timestamp) else { return }
        let hour = tokenHour(stamp)
        let key = CodexKey(hour: hour, model: position.model)
        let bucket = TokenBucket(start: Date(timeIntervalSince1970: Double(hour)), provider: "codex",
                                 account: account.id, scope: account.scope, model: position.model,
                                 input: max(delta.input - delta.cached, 0), output: delta.output + (separate ? delta.reasoning : 0),
                                 cacheRead: delta.cached, cacheWrite: delta.written, reasoning: delta.reasoning, requests: 1)
        if codex[key] == nil { codex[key] = bucket } else { codex[key]?.add(bucket) }
    }
}

private func tokenHour(_ date: Date) -> Int64 { Int64(floor(date.timeIntervalSince1970 / 3600) * 3600) }

private extension HistoryStore {
    func scanCursor(_ hash: Data) throws -> ScanCursor? {
        try database.query("SELECT state FROM scan_files WHERE path_hash = ?", [.blob(hash)]) {
            try JSONDecoder().decode(ScanCursor.self, from: $0.blob(0))
        }.first
    }

    func canonicalStream(_ stream: Data) throws -> CanonicalStream? {
        try database.query("SELECT state FROM codex_streams WHERE stream = ?", [.blob(stream)]) {
            try JSONDecoder().decode(CanonicalStream.self, from: $0.blob(0))
        }.first
    }

    func commitScan(hash: Data, provider: ProviderKind, expected: ScanCursor?, previousDraft: CodexPosition?,
                    step: ScanStep) throws -> ScanCursor? {
        try database.transaction {
            guard try scanCursor(hash) == expected else { return nil }
            var cursor = step.cursor
            if let stream = cursor.codex?.stream, try canonicalStream(stream) != step.canonical { return nil }
            if let previousDraft, let stream = previousDraft.stream {
                try removeRevision(stream: stream, revision: previousDraft.revision)
            }
            try writeClaude(step.claude.values)
            if let position = cursor.codex, let stream = position.stream {
                try writeCodex(step, stream: stream, position: position, path: hash, cursor: &cursor)
            }
            if !step.samples.isEmpty {
                let insert = try database.prepare(HistorySample.insert)
                for sample in step.samples.values { try insert.run(sample.values) }
            }
            try database.prepare("INSERT OR REPLACE INTO scan_files VALUES (?, ?, ?, ?, ?, ?, ?, ?)").run([
                .blob(hash), .text(provider.rawValue), .int(Int64(cursor.device)), .int(cursor.inode), .int(cursor.size),
                .int(cursor.offset), .real(cursor.mtime), .blob(try JSONEncoder().encode(cursor)),
            ])
            return cursor
        }
    }

    private func writeClaude(_ rows: Dictionary<Data, ClaudeContribution>.Values) throws {
        guard !rows.isEmpty else { return }
        let insert = try database.prepare("""
            INSERT INTO claude_requests VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(content_key) DO UPDATE SET
              model = CASE WHEN (excluded.observed_at, excluded.model) < (observed_at, model)
                           THEN excluded.model ELSE model END,
              observed_at = min(observed_at, excluded.observed_at), hour = min(hour, excluded.hour),
              input = max(input, excluded.input), output = max(output, excluded.output),
              cache_read = max(cache_read, excluded.cache_read), cache_write = max(cache_write, excluded.cache_write)
            """)
        for row in rows {
            try insert.run([.blob(row.digest), .blob(row.contentKey), .text(row.account), .text(row.scope.rawValue), .text(row.model),
                            .real(row.observed.timeIntervalSince1970), .int(tokenHour(row.observed)), .int(row.input),
                            .int(row.output), .int(row.read), .int(row.write)])
        }
    }

    private func writeCodex(_ step: ScanStep, stream: Data, position: CodexPosition, path: Data,
                            cursor: inout ScanCursor) throws {
        let canonical = step.canonical
        let revision: Data
        if step.adoptCanonical, let canonical {
            try removeRevision(stream: stream, revision: position.revision)
            revision = canonical.revision
        } else {
            revision = position.revision
        }
        if !step.codex.isEmpty {
            let insert = try database.prepare("""
                INSERT INTO codex_contributions VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(stream, revision, hour, model, account, scope) DO UPDATE SET
                  input = input + excluded.input, output = output + excluded.output,
                  cache_read = cache_read + excluded.cache_read, cache_write = cache_write + excluded.cache_write,
                  reasoning = reasoning + excluded.reasoning, requests = requests + excluded.requests
                """)
            for (key, bucket) in step.codex {
                try insert.run([.blob(stream), .blob(revision), .int(key.hour), .text(key.model), .text(bucket.account),
                                .text(bucket.scope.rawValue), .int(bucket.input), .int(bucket.output),
                                .int(bucket.cacheRead), .int(bucket.cacheWrite), .int(bucket.reasoning), .int(bucket.requests)])
            }
        }

        if !step.codexCheckpoints.isEmpty {
            let insert = try database.prepare("INSERT INTO codex_checkpoints VALUES (?, ?, ?, ?)")
            for (event, chain) in step.codexCheckpoints {
                try insert.run([.blob(stream), .blob(revision), .int(event), .blob(chain)])
            }
        }

        // An authoritative rewrite must become visible atomically. A shorter, consistent prefix will never replace a
        // longer stream. A divergent copy at a different path is kept out of the active ledger.
        var authoritativeRewrite = false
        if cursor.reachedEOF, let canonical, canonical.revision != revision {
            let prefix = try database.query("""
                SELECT chain FROM codex_checkpoints WHERE stream = ? AND revision = ? AND event = ?
                """, [.blob(stream), .blob(canonical.revision), .int(position.events)]) { $0.blob(0) }.first
            let consistentPrefix = position.events == 0 || prefix == position.chain
            authoritativeRewrite = step.isRewriting && canonical.path == path && !consistentPrefix
            if consistentPrefix && position.events == canonical.events {
                try removeRevision(stream: stream, revision: revision)
            }
        }
        let publish = canonical == nil || revision == canonical?.revision || authoritativeRewrite
        // Remember a truncated authoritative file as such while it appends again.
        cursor.rewriting = step.isRewriting && !publish
        guard publish else { return }
        if let canonical, canonical.revision != revision {
            try removeRevision(stream: stream, revision: canonical.revision)
        }
        let state = CanonicalStream(revision: revision, path: path, chain: position.chain, events: position.events)
        try database.prepare("INSERT OR REPLACE INTO codex_streams VALUES (?, ?, ?, ?)").run([
            .blob(stream), .blob(revision), .blob(path), .blob(try JSONEncoder().encode(state)),
        ])
        cursor.codex?.revision = revision
        cursor.codex?.published = true
    }

    private func removeRevision(stream: Data, revision: Data) throws {
        try database.prepare("DELETE FROM codex_contributions WHERE stream = ? AND revision = ?")
            .run([.blob(stream), .blob(revision)])
        try database.prepare("DELETE FROM codex_checkpoints WHERE stream = ? AND revision = ?")
            .run([.blob(stream), .blob(revision)])
    }
}
