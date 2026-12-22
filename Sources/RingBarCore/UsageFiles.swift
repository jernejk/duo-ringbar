import Darwin
import Foundation
import Security

public enum UsageFiles {
    public static func keyURL(settings: SyncSettings, home: URL) -> URL {
        if let path = settings.keyFile { return PathGuard.userFileURL(path, home: home) }
        return HistoryStore.defaultURL(home: home).deletingLastPathComponent().appendingPathComponent("sync-key")
    }

    public static func key(at url: URL, create: Bool) throws -> Data {
        if create {
            let parent = url.deletingLastPathComponent()
            guard !PathGuard.touchesClientAccount(url), ConfigStore.ancestorsAreReal(parent) else {
                throw UsageSyncError.invalid("unsafe sync key folder")
            }
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try checkPath(url)
        if create, FileStat.lstat(url.path) == nil {
            var bytes = [UInt8](repeating: 0, count: 32)
            guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
                throw UsageSyncError.invalid("could not generate sync key")
            }
            let encoded = Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            // O_EXCL means two starting hubs cannot replace one another's key.
            do { try write(Data(encoded.utf8), to: url) }
            catch { if FileStat.lstat(url.path) == nil { throw error } }
        }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw UsageSyncError.invalid("sync key is missing or unreadable") }
        defer { close(fd) }
        var info = Darwin.stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_uid == geteuid(), info.st_mode & 0o777 == 0o600, info.st_size >= 43, info.st_size <= 44 else {
            throw UsageSyncError.invalid("sync key must be a regular, owned 0600 file")
        }
        var bytes = [UInt8](repeating: 0, count: 45)
        let count = read(fd, &bytes, bytes.count)
        guard count == info.st_size else { throw UsageSyncError.invalid("could not read sync key") }
        let data = Data(bytes.prefix(Int(count))).filter { $0 != 10 }
        guard validKey(data) else { throw UsageSyncError.invalid("sync key must be 32 random bytes encoded as base64url") }
        return data
    }

    public static func validKey(_ data: Data) -> Bool {
        data.count == 43 && data.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }

    public static func keyMatches(_ supplied: Data, expected: Data) -> Bool {
        // Always compare all 43 encoded bytes; a mismatching prefix never shortens the loop.
        let a = Array(supplied), b = Array(expected)
        var difference = UInt64(a.count ^ b.count)
        for index in 0..<43 {
            difference |= UInt64((index < a.count ? a[index] : 0) ^ (index < b.count ? b[index] : 0))
        }
        return difference == 0 && expected.count == 43
    }

    public static func readBundle(at url: URL, now: Date = Date()) throws -> UsageBundle {
        try checkPath(url)
        guard let data = FileRead.whole(url.path, maxBytes: UsageBundle.maxBytes) else {
            throw UsageSyncError.invalid("cannot read bundle (regular files up to 8 MB only)")
        }
        return try UsageBundle.decode(data, now: now)
    }

    public static func export(_ bundle: UsageBundle, to url: URL, force: Bool = false) throws {
        let valid = try bundle.validated()
        let data = try UsageBundle.encoder().encode(valid)
        guard data.count <= UsageBundle.maxBytes else { throw UsageSyncError.invalid("export exceeds 8 MB; choose fewer days") }
        try write(data, to: url, force: force)
    }

    private static func checkPath(_ url: URL) throws {
        let path = url.path
        guard url.isFileURL, path.hasPrefix("/"), !path.utf8.contains(0), !PathGuard.touchesClientAccount(url) else {
            throw UsageSyncError.invalid("unsafe usage file path")
        }
        let parent = url.deletingLastPathComponent().standardizedFileURL
        // /tmp and /var are system aliases on macOS; all user-controlled ancestors must be real.
        let normalized = parent.path.hasPrefix("/tmp/") || parent.path == "/tmp" || parent.path.hasPrefix("/var/")
            ? "/private" + parent.path : parent.path
        guard parent.resolvingSymlinksInPath().path == normalized else {
            throw UsageSyncError.invalid("usage file parent must not be a symlink")
        }
    }

    private static func write(_ data: Data, to url: URL, force: Bool = false) throws {
        try checkPath(url)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | (force ? 0 : O_EXCL), 0o600)
        guard fd >= 0 else { throw UsageSyncError.invalid("cannot create usage file (use --force to replace an export)") }
        defer { close(fd) }
        var info = Darwin.stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_uid == geteuid(), fchmod(fd, 0o600) == 0, ftruncate(fd, 0) == 0 else {
            throw UsageSyncError.invalid("usage file must be a regular owned file")
        }
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let count = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw UsageSyncError.invalid("usage file write failed") }
                offset += count
            }
        }
        guard fsync(fd) == 0 else { throw UsageSyncError.invalid("usage file could not be saved") }
    }
}
