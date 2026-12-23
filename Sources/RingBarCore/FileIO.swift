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

    /// The same for a place below the home folder, except that the first link on the way there is the answer. What lies
    /// behind it isn't looked at: if that is a protected folder, macOS might ask. The URLs of such places are made with
    /// `isDirectory:`, because `appendingPathComponent` goes and looks if it isn't told.
    static func lstat(_ path: String, under home: URL) -> FileStat? {
        let prefix = home.path + "/"
        guard path.hasPrefix(prefix) else { return nil }
        var at = home.path, found: FileStat?
        for name in path.dropFirst(prefix.count).split(separator: "/") {
            at += "/" + name
            found = lstat(at)
            if found?.isSymlink != false { break }
        }
        return found
    }

    public var mtimeDate: Date { Date(timeIntervalSince1970: mtime) }
}

enum FileRead {
    // Resolve the trusted home once per open. The kernel rejects symlinks anywhere
    // below it, even if a directory changes after the caller's stat checks.
    private static func descriptor(_ path: String, under home: URL?, flags: Int32) -> Int32 {
        let flags = flags | O_CLOEXEC | O_RDONLY
        guard let home else { return open(path, flags | O_NOFOLLOW) }
        let prefix = home.path + "/"
        guard path.hasPrefix(prefix), !PathGuard.hasForbiddenComponent(path) else { return -1 }
        let relative = String(path.dropFirst(prefix.count))
        guard !relative.hasPrefix("/"), !relative.split(separator: "/").contains("..") else { return -1 }
        let directory = open(home.path, O_DIRECTORY | O_RDONLY | O_CLOEXEC)
        guard directory >= 0 else { return -1 }
        defer { close(directory) }
        return openat(directory, relative, flags | O_NOFOLLOW_ANY)
    }

    static func bytes(_ path: String, under home: URL?, offset: Int64, length: Int) -> Data? {
        guard length >= 0 else { return nil }
        let fd = descriptor(path, under: home, flags: O_NONBLOCK)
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

    static func whole(_ path: String, maxBytes: Int, under home: URL? = nil) -> Data? {
        let fd = descriptor(path, under: home, flags: O_NONBLOCK)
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

    static func directoryNames(_ path: String, under home: URL) -> [String] {
        names(descriptor(path, under: home, flags: O_DIRECTORY), skippingFiles: false)
    }

    /// Where a link says it leads. Bytes that aren't text are replaced, so that the rest can still be compared.
    static func link(_ path: String) -> String? {
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: Int(PATH_MAX)) { target in
            guard let start = target.baseAddress else { return nil }
            let count = readlink(path, start, target.count)
            return count > 0 ? String(decoding: UnsafeRawBufferPointer(start: start, count: count), as: UTF8.self) : nil
        }
    }

    /// What is not a plain file in a folder, wherever it is. No part of the path may be a link.
    static func linksAndFolders(_ path: String) -> [String] {
        names(open(path, O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY), skippingFiles: true)
    }

    private static func names(_ fd: Int32, skippingFiles: Bool) -> [String] {
        guard fd >= 0 else { return [] }
        guard let dir = fdopendir(fd) else { close(fd); return [] }
        defer { closedir(dir) }
        var names: [String] = []
        while let entry = readdir(dir) {
            if skippingFiles, Int32(entry.pointee.d_type) == DT_REG { continue }
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { bytes in
                String(decoding: bytes.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            if name != "." && name != ".." { names.append(name) }
        }
        return names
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

    /// `atEOF` lets a file whose last record has not been newline-terminated yet count, once that
    /// record decodes. A torn prefix still fails `extract` and is ignored until the line is finished.
    func latest(in data: Data, firstLineComplete: Bool, atEOF: Bool = false, extract: (Data) -> SourceReading?) -> SourceReading? {
        guard let primary = markers.first, !data.isEmpty else { return nil }
        let endsWithNewline = data.last == 0x0A
        let completeEnd: Data.Index
        if atEOF && !endsWithNewline {
            completeEnd = data.endIndex
        } else if let newline = data.lastIndex(of: 0x0A) {
            completeEnd = newline
        } else {
            return nil
        }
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

enum JSONIntegrity {
    // A complete scalar (for example, null) also replaces the previous object.
    // Verify its JSON syntax without decoding account fields.
    private struct Scalar: Decodable {
        init(from decoder: Decoder) {}
    }

    /// A container is finished when its braces and brackets are balanced, including ones nested inside
    /// it, and nothing but whitespace follows. Quotes and escapes are skipped, so a `}` inside a
    /// string does not close the object. A nested close with the root still open is unfinished.
    static func looksComplete(_ data: Data) -> Bool {
        let whitespace: Set<UInt8> = [0x20, 0x09, 0x0A, 0x0D]
        guard let first = data.first(where: { !whitespace.contains($0) }) else { return false }
        if first != UInt8(ascii: "{") && first != UInt8(ascii: "[") {
            return (try? JSONDecoder().decode(Scalar.self, from: data)) != nil
        }
        let quote = UInt8(ascii: "\"")
        let backslash = UInt8(ascii: "\\")
        var expectedClose: [UInt8] = []
        var inString = false
        var escape = false
        var closed = false
        for byte in data {
            if escape {
                escape = false
                continue
            }
            if inString {
                if byte == backslash { escape = true }
                else if byte == quote { inString = false }
                continue
            }
            if closed {
                if whitespace.contains(byte) { continue }
                return false
            }
            switch byte {
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                expectedClose.append(byte == UInt8(ascii: "{") ? UInt8(ascii: "}") : UInt8(ascii: "]"))
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                guard expectedClose.popLast() == byte else { return false }
                if expectedClose.isEmpty { closed = true }
            case quote:
                guard !expectedClose.isEmpty else { return false }
                inString = true
            default:
                if expectedClose.isEmpty && !whitespace.contains(byte) { return false }
            }
        }
        return closed && !inString && !escape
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
    /// Bytes in `[unscannedStart, unscannedEnd)` still need a search. Set when a file grew by more
    /// than one tail and the newest record was not in that tail, so the middle is not skipped.
    var unscannedStart: Int64? = nil
    var unscannedEnd: Int64? = nil
    var unscannedStartIsLine: Bool = false
}

struct IncrementalLogReader: Sendable {
    var home: URL?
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
        guard let c = cursor(for: path, matching: stat), c.unscannedStart == nil else { return false }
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
            guard budget.take(exactly: length), let chunk = FileRead.bytes(path, under: home, offset: start - Int64(length), length: length),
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
            if cursor.size == stat.size && cursor.mtime == stat.mtime {
                if cursor.unscannedStart != nil {
                    return drainGap(path: path, stat: stat, matcher: matcher, budget: &budget, extract: extract)
                }
                return cursor.best
            }
            return readAppended(path: path, stat: stat, cursor: cursor, matcher: matcher, budget: &budget, extract: extract)
        }
        return readTail(path: path, stat: stat, matcher: matcher, budget: &budget, extract: extract)
    }

    private mutating func readAppended(path: String, stat: FileStat, cursor: FileCursor, matcher: LineMatcher,
                                       budget: inout ScanBudget, extract: (Data) -> SourceReading?) -> SourceReading? {
        var cursor = cursor
        let growth = stat.size - cursor.offset
        if growth > Int64(maxTail) {
            return readLargeAppend(path: path, stat: stat, cursor: cursor, matcher: matcher, budget: &budget, extract: extract)
        }
        let start = cursor.offset
        let need = Int(growth)
        let data: Data
        if need == 0 {
            data = Data()
        } else {
            guard budget.take(exactly: need), let read = FileRead.bytes(path, under: home, offset: start, length: need),
                  read.count == need else { return cursor.best }
            data = read
        }
        let firstLineComplete = cursor.offsetIsLineStart
        if let fresh = matcher.latest(in: data, firstLineComplete: firstLineComplete, atEOF: true, extract: extract),
           fresh.observedAt >= cursor.best?.observedAt ?? .distantPast {
            cursor.best = fresh
            // A newer record is in the bytes just appended, so anything still unscanned behind it is older.
            cursor.unscannedStart = nil
            cursor.unscannedEnd = nil
        }
        commitEnd(&cursor, data: data, start: start, stat: stat)
        cursors[path] = cursor
        if cursor.unscannedStart != nil {
            return drainGap(path: path, stat: stat, matcher: matcher, budget: &budget, extract: extract)
        }
        return cursor.best
    }

    /// A session can append more than `maxTail` between polls (a large tool result, then the rate-limit
    /// line, then more output). Reading only the new tail would permanently skip a record that sits in
    /// the middle. The tail is searched first; if it has no newer record, the gap is walked backwards
    /// across later polls instead of being marked done.
    private mutating func readLargeAppend(path: String, stat: FileStat, cursor: FileCursor, matcher: LineMatcher,
                                          budget: inout ScanBudget, extract: (Data) -> SourceReading?) -> SourceReading? {
        // A gap left from an earlier poll stays the floor. Starting at `offset` would skip it,
        // because `offset` has already moved to the end of the previous tail.
        let floor = cursor.unscannedStart ?? cursor.offset
        let floorIsLine = cursor.unscannedStart == nil ? cursor.offsetIsLineStart : cursor.unscannedStartIsLine
        let tailLen = maxTail
        let tailStart = stat.size - Int64(tailLen)
        guard budget.take(exactly: tailLen),
              let data = FileRead.bytes(path, under: home, offset: tailStart, length: tailLen),
              data.count == tailLen else { return cursor.best }
        var cursor = cursor
        if let fresh = matcher.latest(in: data, firstLineComplete: false, atEOF: true, extract: extract),
           fresh.observedAt >= cursor.best?.observedAt ?? .distantPast {
            cursor.best = fresh
            cursor.unscannedStart = nil
            cursor.unscannedEnd = nil
            commitEnd(&cursor, data: data, start: tailStart, stat: stat)
            cursors[path] = cursor
            return cursor.best
        }
        let boundary: Int64
        if let nl = data.firstIndex(of: 0x0A) {
            boundary = tailStart + Int64(nl - data.startIndex) + 1
        } else {
            boundary = stat.size
        }
        if boundary > floor {
            cursor.unscannedStart = floor
            cursor.unscannedEnd = boundary
            cursor.unscannedStartIsLine = floorIsLine
        } else {
            cursor.unscannedStart = nil
            cursor.unscannedEnd = nil
        }
        commitEnd(&cursor, data: data, start: tailStart, stat: stat)
        cursors[path] = cursor
        return drainGap(path: path, stat: stat, matcher: matcher, budget: &budget, extract: extract)
    }

    private mutating func drainGap(path: String, stat: FileStat, matcher: LineMatcher, budget: inout ScanBudget,
                                   extract: (Data) -> SourceReading?) -> SourceReading? {
        var steps = 0
        while steps < 64, !budget.exhausted {
            guard var cursor = cursors[path],
                  let gapStart = cursor.unscannedStart, let gapEnd = cursor.unscannedEnd, gapEnd > gapStart else { break }
            steps += 1
            let want = Int(min(Int64(maxTail), gapEnd - gapStart))
            guard want > 0, budget.take(exactly: want),
                  let data = FileRead.bytes(path, under: home, offset: gapEnd - Int64(want), length: want),
                  data.count == want else { break }
            let start = gapEnd - Int64(want)
            let firstLineComplete = start == gapStart && cursor.unscannedStartIsLine
            let atEOF = gapEnd == stat.size && data.last != 0x0A
            if let fresh = matcher.latest(in: data, firstLineComplete: firstLineComplete, atEOF: atEOF, extract: extract),
               fresh.observedAt >= cursor.best?.observedAt ?? .distantPast {
                cursor.best = fresh
                cursor.unscannedStart = nil
                cursor.unscannedEnd = nil
                cursors[path] = cursor
                return cursor.best
            }
            if start == gapStart {
                cursor.unscannedStart = nil
                cursor.unscannedEnd = nil
                cursors[path] = cursor
                break
            }
            if let nl = data.firstIndex(of: 0x0A) {
                let lineEnd = start + Int64(nl - data.startIndex) + 1
                cursor.unscannedEnd = lineEnd >= gapEnd ? start : lineEnd
            } else {
                cursor.unscannedEnd = start
            }
            if let end = cursor.unscannedEnd, end <= gapStart {
                cursor.unscannedStart = nil
                cursor.unscannedEnd = nil
            }
            cursors[path] = cursor
        }
        return cursors[path]?.best
    }

    private func commitEnd(_ cursor: inout FileCursor, data: Data, start: Int64, stat: FileStat) {
        if let newline = data.lastIndex(of: 0x0A) {
            cursor.offset = start + Int64(newline - data.startIndex) + 1
            cursor.offsetIsLineStart = true
        }
        cursor.size = stat.size
        cursor.mtime = stat.mtime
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
            guard let chunk = FileRead.bytes(path, under: home, offset: start, length: want), chunk.count == want else { break }
            readTotal += want
            let atEOF = offset == nil
            if offset == nil {
                offset = chunk.lastIndex(of: 0x0A).map { (start + Int64($0 - chunk.startIndex) + 1, true) }
                    ?? (start == 0 ? (0, true) : (stat.size, false))
            }
            var data = chunk
            data.append(carried)
            if carriedTerminated { data.append(0x0A) }
            if let found = matcher.latest(in: data, firstLineComplete: start == 0, atEOF: atEOF, extract: extract) {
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
