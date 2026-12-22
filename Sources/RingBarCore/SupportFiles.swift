import Darwin
import Foundation
import Synchronization

/// Writes RingBar's own small files below the home folder. Every folder on the way is opened without following links, so a
/// support folder that points elsewhere can't carry a cache or a script into another account.
enum FileWrite {
    enum Failure: Error, Equatable, CustomStringConvertible {
        case outside
        case failed(String, Int32)

        var description: String {
            switch self {
            case .outside: "the file is outside the personal home folder"
            case .failed(let name, let code): "\(name): \(String(cString: strerror(code)))"
            }
        }
    }

    /// Creates missing folders (private to the user), writes a draft next to the file and swaps it in.
    static func replace(_ url: URL, with data: Data, under home: URL, permissions: mode_t = 0o600) throws {
        let prefix = home.path + "/"
        guard url.path.hasPrefix(prefix), !PathGuard.hasForbiddenComponent(url.path) else { throw Failure.outside }
        let parts = url.path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let name = parts.last, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { throw Failure.outside }

        var folder = open(home.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard folder >= 0 else { throw Failure.failed(home.path, errno) }
        defer { close(folder) }
        for part in parts.dropLast() {
            let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            var next = openat(folder, part, flags)
            if next < 0, errno == ENOENT {
                guard mkdirat(folder, part, 0o700) == 0 || errno == EEXIST else { throw Failure.failed(part, errno) }
                next = openat(folder, part, flags)
            }
            guard next >= 0 else { throw Failure.failed(part, errno) }
            close(folder)
            folder = next
        }

        let draft = ".\(name).\(UUID().uuidString)"
        let file = openat(folder, draft, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, permissions)
        guard file >= 0 else { throw Failure.failed(name, errno) }
        do {
            defer { close(file) }
            var sent = 0
            while sent < data.count {
                let n = data.withUnsafeBytes { write(file, $0.baseAddress! + sent, data.count - sent) }
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { throw Failure.failed(name, errno) }
                sent += n
            }
            guard fchmod(file, permissions) == 0 else { throw Failure.failed(name, errno) }
        } catch {
            unlinkat(folder, draft, 0)
            throw error
        }
        guard renameat(folder, draft, folder, name) == 0 else {
            let code = errno
            unlinkat(folder, draft, 0)
            throw Failure.failed(name, code)
        }
    }
}

/// Sources that were seen spending quota, and until when each stays off. The providers share it and it is kept on disk, so
/// neither a changed setting nor a relaunch asks again before the day is over.
public final class PauseLedger: Sendable {
    struct Pause: Codable, Sendable, Equatable {
        var since: Date
        var until: Date
        var reason: String
    }

    private let home: URL?
    private let pauses = Mutex<[String: Pause]>([:])

    /// In memory only, for tests and fixtures.
    public init() { home = nil }

    /// Every build shares one file, because they all spend the same quota.
    public init(home: URL) { self.home = home }

    static func file(home: URL) -> URL { home.appendingPathComponent("Library/Application Support/RingBar/paused-sources.json") }

    func pause(of source: String, at now: Date) -> Pause? {
        let saved = load()[source]
        return pauses.withLock { all in
            guard let pause = [all[source], saved].compactMap({ $0 }).max(by: { $0.until < $1.until }) else { return nil }
            // One that began while the clock was wrong must not last for years.
            let length = pause.until.timeIntervalSince(pause.since)
            guard now < pause.until, pause.until.timeIntervalSince(now) <= 2 * length else { all[source] = nil; return nil }
            all[source] = pause
            return pause
        }
    }

    func begin(_ pause: Pause, for source: String) {
        pauses.withLock { $0[source] = pause }
        guard let home else { return }
        var all = load().filter { $0.value.until > pause.since }
        all[source] = pause
        guard let data = try? JSONEncoder().encode(all) else { return }
        try? FileWrite.replace(Self.file(home: home), with: data, under: home)
    }

    private func load() -> [String: Pause] {
        guard let home, let data = FileRead.whole(Self.file(home: home).path, maxBytes: 64 << 10, under: home) else { return [:] }
        return (try? JSONDecoder().decode([String: Pause].self, from: data)) ?? [:]
    }
}
