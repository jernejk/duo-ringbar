import Darwin
import Foundation

public struct FileStat: Sendable, Equatable {
    public var device: Int32
    public var inode: UInt64
    public var size: Int64
    public var mtime: Double
    public var isRegular: Bool
    public var isDirectory: Bool
    public var isSymlink: Bool

    public static func lstat(_ path: String) -> FileStat? {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return nil }
        let type = st.st_mode & S_IFMT
        return FileStat(device: st.st_dev, inode: UInt64(st.st_ino), size: Int64(st.st_size),
                        mtime: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9,
                        isRegular: type == S_IFREG, isDirectory: type == S_IFDIR, isSymlink: type == S_IFLNK)
    }

    public var mtimeDate: Date { Date(timeIntervalSince1970: mtime) }
}

enum FileRead {
    static func bytes(_ path: String, offset: Int64, length: Int) -> Data? {
        guard length >= 0 else { return nil }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = Darwin.stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return nil }
        var data = Data(count: length)
        let n = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress, length, off_t(max(offset, 0))) }
        guard n >= 0 else { return nil }
        data.count = n
        return data
    }

    static func whole(_ path: String, maxBytes: Int) -> Data? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = Darwin.stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size <= maxBytes else { return nil }
        let length = Int(st.st_size)
        var data = Data(count: length)
        let n = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress, length, 0) }
        guard n == length else { return nil }
        return data
    }

    static func directoryNames(_ path: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
    }
}

public struct ScanBudget: Sendable {
    public var bytes: Int
    public var files: Int
    public private(set) var exhausted = false

    public init(bytes: Int, files: Int) {
        self.bytes = bytes
        self.files = files
    }

    mutating func take(exactly n: Int) -> Bool {
        guard n <= bytes else {
            exhausted = true
            return false
        }
        bytes -= n
        return true
    }

    mutating func takeFile() -> Bool {
        guard files > 0 else {
            exhausted = true
            return false
        }
        files -= 1
        return true
    }
}

struct LineMatcher: Sendable {
    var markers: [Data]
    var maxLineBytes: Int

    init(markers: [String], maxLineBytes: Int) {
        self.markers = markers.map { Data($0.utf8) }
        self.maxLineBytes = maxLineBytes
    }

    func latest(in data: Data, firstLineComplete: Bool, extract: (Data) -> SourceReading?) -> SourceReading? {
        guard let primary = markers.first, let completeEnd = data.lastIndex(of: 0x0A) else { return nil }
        var searchEnd = completeEnd
        while searchEnd > data.startIndex,
              let hit = data.range(of: primary, options: .backwards, in: data.startIndex..<searchEnd) {
            let lineStart = data[data.startIndex..<hit.lowerBound].lastIndex(of: 0x0A).map { $0 + 1 } ?? data.startIndex
            let lineEnd = data[hit.upperBound..<completeEnd].firstIndex(of: 0x0A) ?? completeEnd
            searchEnd = lineStart
            if lineStart == data.startIndex && !firstLineComplete { break }
            let line = data[lineStart..<lineEnd]
            guard line.count <= maxLineBytes,
                  markers.dropFirst().allSatisfy({ line.range(of: $0) != nil }),
                  let reading = extract(Data(line)) else { continue }
            return reading
        }
        return nil
    }
}

struct FileCursor: Sendable {
    var device: Int32
    var inode: UInt64
    var size: Int64
    var mtime: Double
    var offset: Int64
    var offsetIsLineStart: Bool
    var best: SourceReading?
}

struct IncrementalLogReader: Sendable {
    var initialTail: Int
    var maxTail: Int
    var cursors: [String: FileCursor] = [:]

    init(initialTail: Int, maxTail: Int) {
        self.initialTail = initialTail
        self.maxTail = maxTail
    }

    func cursor(for path: String, matching stat: FileStat) -> FileCursor? {
        guard let c = cursors[path], c.device == stat.device, c.inode == stat.inode, stat.size >= c.size,
              !(stat.size == c.size && stat.mtime != c.mtime) else { return nil }
        return c
    }

    func isUnchanged(_ path: String, stat: FileStat) -> Bool {
        guard let c = cursor(for: path, matching: stat) else { return false }
        return c.size == stat.size && c.mtime == stat.mtime
    }

    /// Reads the file's tail to see whether `marker` (this instance's id) is in it. Only a whole line holding `evidence`
    /// (another instance's envelope field) without the marker proves the file belongs to someone else; blank lines,
    /// footers and conversation text prove nothing. The tail is extended backwards up to `chunks` reads; if it is still
    /// inconclusive, the file is scanned. A log whose newest whole lines belong to another instance (a thread moved
    /// away from this one) is left to its appends, so its older readings for this instance aren't searched.
    mutating func probe(path: String, stat: FileStat, marker: Data, evidence: Data, confirm: (Data) -> Bool = { _ in true },
                        bytes: Int, chunks: Int = 4, budget: inout ScanBudget) -> Bool {
        guard stat.size > 0 else {
            cursors[path] = FileCursor(device: stat.device, inode: stat.inode, size: 0, mtime: stat.mtime,
                                       offset: 0, offsetIsLineStart: true, best: nil)
            return false
        }
        var start = stat.size
        var seen = Data()
        for _ in 0..<max(chunks, 1) {
            let length = Int(min(start, Int64(bytes)))
            guard length > 0 else { break }
            guard budget.take(exactly: length), let chunk = FileRead.bytes(path, offset: start - Int64(length), length: length),
                  chunk.count == length else { return true }
            start -= Int64(length)
            seen = chunk + seen
            if seen.range(of: marker) != nil { return true }
            if Self.hasWholeLine(seen, containing: evidence, fromFileStart: start == 0, where: confirm) {
                let offset = seen.lastIndex(of: 0x0A).map { (start + Int64($0 - seen.startIndex) + 1, true) } ?? (stat.size, false)
                cursors[path] = FileCursor(device: stat.device, inode: stat.inode, size: stat.size, mtime: stat.mtime,
                                           offset: offset.0, offsetIsLineStart: offset.1, best: nil)
                return false
            }
        }
        return true
    }

    /// True when a line that is whole within `data` contains `evidence` and passes `confirm` (given the line's bytes,
    /// without its newline). `evidence` is a cheap prefilter; `confirm` decides.
    static func hasWholeLine(_ data: Data, containing evidence: Data, fromFileStart: Bool,
                             where confirm: (Data) -> Bool = { _ in true }) -> Bool {
        guard let first = data.firstIndex(of: 0x0A), let last = data.lastIndex(of: 0x0A), !evidence.isEmpty else { return false }
        var from = data.startIndex
        while from < data.endIndex, let hit = data.range(of: evidence, in: from..<data.endIndex) {
            guard (fromFileStart || first < hit.lowerBound) && hit.upperBound <= last else {
                from = hit.upperBound
                continue
            }
            let lineStart = data[data.startIndex..<hit.lowerBound].lastIndex(of: 0x0A).map { $0 + 1 } ?? data.startIndex
            let lineEnd = data[hit.upperBound...].firstIndex(of: 0x0A) ?? data.endIndex
            if confirm(Data(data[lineStart..<lineEnd])) { return true }
            from = lineEnd
        }
        return false
    }

    mutating func scan(path: String, stat: FileStat, matcher: LineMatcher, budget: inout ScanBudget,
                       extract: (Data) -> SourceReading?) -> SourceReading? {
        if let cursor = cursor(for: path, matching: stat) {
            if cursor.size == stat.size && cursor.mtime == stat.mtime { return cursor.best }
            return readAppended(path: path, stat: stat, cursor: cursor, matcher: matcher, budget: &budget, extract: extract)
        }
        return readTail(path: path, stat: stat, matcher: matcher, budget: &budget, extract: extract)
    }

    private mutating func readAppended(path: String, stat: FileStat, cursor: FileCursor, matcher: LineMatcher,
                                       budget: inout ScanBudget, extract: (Data) -> SourceReading?) -> SourceReading? {
        var cursor = cursor
        let skipsMiddle = stat.size - cursor.offset > Int64(maxTail)
        let start = skipsMiddle ? stat.size - Int64(maxTail) : cursor.offset
        let need = Int(stat.size - start)
        guard budget.take(exactly: need), let data = FileRead.bytes(path, offset: start, length: need),
              data.count == need else { return cursor.best }
        let firstLineComplete = !skipsMiddle && cursor.offsetIsLineStart
        if let fresh = matcher.latest(in: data, firstLineComplete: firstLineComplete, extract: extract),
           fresh.observedAt >= cursor.best?.observedAt ?? .distantPast {
            cursor.best = fresh
        }
        if let newline = data.lastIndex(of: 0x0A) {
            cursor.offset = start + Int64(newline - data.startIndex) + 1
            cursor.offsetIsLineStart = true
        }
        cursor.size = stat.size
        cursor.mtime = stat.mtime
        cursors[path] = cursor
        return cursor.best
    }

    private mutating func readTail(path: String, stat: FileStat, matcher: LineMatcher, budget: inout ScanBudget,
                                   extract: (Data) -> SourceReading?) -> SourceReading? {
        var end = stat.size
        var readTotal = 0
        var carried = Data()
        var carriedTerminated = false
        var offset: (Int64, Bool)?
        var best: SourceReading?
        var complete = false
        while true {
            if end == 0 || readTotal >= maxTail {
                complete = true
                break
            }
            let want = min(Int(end), initialTail, maxTail - readTotal)
            guard budget.take(exactly: want) else { break }
            let start = end - Int64(want)
            guard let chunk = FileRead.bytes(path, offset: start, length: want), chunk.count == want else { break }
            readTotal += want
            if offset == nil {
                offset = chunk.lastIndex(of: 0x0A).map { (start + Int64($0 - chunk.startIndex) + 1, true) }
                    ?? (start == 0 ? (0, true) : (stat.size, false))
            }
            var data = chunk
            data.append(carried)
            if carriedTerminated { data.append(0x0A) }
            if let found = matcher.latest(in: data, firstLineComplete: start == 0, extract: extract) {
                best = found
                complete = true
                break
            }
            if let newline = data.firstIndex(of: 0x0A) {
                carried = Data(data[data.startIndex..<newline])
                carriedTerminated = true
            } else {
                carried = data
            }
            if carried.count > matcher.maxLineBytes {
                carried = Data()
                carriedTerminated = false
            }
            end = start
        }
        if complete, let (position, isLineStart) = offset {
            cursors[path] = FileCursor(device: stat.device, inode: stat.inode, size: stat.size, mtime: stat.mtime,
                                       offset: position, offsetIsLineStart: isLineStart, best: best)
        }
        return best
    }

    mutating func prune(keeping paths: Set<String>, limit: Int = 256) {
        guard cursors.count > limit else { return }
        let kept = cursors.filter { paths.contains($0.key) }
            .sorted { $0.value.mtime > $1.value.mtime }
            .prefix(limit)
        cursors = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
    }
}

enum ISOTime {
    static func parse(_ text: String) -> Date? {
        if let d = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) { return d }
        return try? Date(text, strategy: Date.ISO8601FormatStyle())
    }
}
