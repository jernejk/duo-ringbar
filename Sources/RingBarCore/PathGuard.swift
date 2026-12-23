import Foundation

public enum PathGuardError: Error, Sendable, Equatable, CustomStringConvertible {
    case notAbsolute(String)
    case forbidden(String)
    case notAllowed(String, allowed: String)

    public var description: String {
        switch self {
        case .notAbsolute(let p): "\(p) is not an absolute path"
        case .forbidden(let p): "\(p) belongs to a client account and is never used"
        case .notAllowed(let p, let allowed): "\(p) is not allowed; only \(allowed) (personal) is supported"
        }
    }
}

public enum PathGuard {
    public enum Root: Sendable {
        case claude
        case codex
        case t3

        var relative: String {
            switch self {
            case .claude: ".claude"
            case .codex: ".codex"
            case .t3: ".t3"
            }
        }
    }

    /// As the file system compares names. APFS is case-insensitive by default, so ".Claude-Desk" is the same folder as
    /// ".claude-desk", and so is ".claude-deſk" with the old long s, which `lowercased()` leaves alone.
    static func folded(_ name: String) -> String { name.folding(options: .caseInsensitive, locale: nil) }

    /// Any ".claude-…" folder counts as another account's, whatever it is called. ".claude-plugin" is the one exception:
    /// every Claude Code plugin has a folder of that name, and it holds no account.
    public static func isForbiddenComponent(_ component: String) -> Bool {
        let name = folded(component)
        return (name.hasPrefix(".claude-") && name != ".claude-plugin") || name.hasPrefix(".codex-client")
    }

    public static func hasForbiddenComponent(_ path: String) -> Bool {
        path.split(separator: "/").contains { isForbiddenComponent(String($0)) }
    }

    /// True when a path lies in a client account folder, as written or once the symlinks of its existing part
    /// are resolved. Works for paths that don't exist yet, such as a config file about to be created.
    public static func touchesClientAccount(_ url: URL) -> Bool {
        let standardized = url.standardizedFileURL
        // The written spelling counts too: ".codex-client/../x" names a client folder even though it leaves it.
        // A relative URL's path is already normalized, so its relativePath carries the spelling.
        if [url.relativePath, url.path, standardized.path].contains(where: hasForbiddenComponent) { return true }
        var existing = standardized
        var missing: [String] = []
        while FileStat.lstat(existing.path) == nil && existing.path != "/" {
            missing.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        let resolved = missing.reduce(existing.resolvingSymlinksInPath()) { $0.appendingPathComponent($1) }
        return hasForbiddenComponent(resolved.path)
    }

    /// A file URL for a path the user typed (`--config`, `RINGBAR_CONFIG`): `~` expanded and made absolute as a string,
    /// so the written spelling survives for `touchesClientAccount` (Foundation normalizes relative paths).
    public static func userFileURL(_ raw: String, home: URL, cwd: String = FileManager.default.currentDirectoryPath) -> URL {
        let expanded = expand(raw, home: home)
        return URL(fileURLWithPath: expanded.hasPrefix("/") ? expanded : (cwd.hasSuffix("/") ? cwd : cwd + "/") + expanded)
    }

    public static func expand(_ path: String, home: URL) -> String {
        if path == "~" { return home.path }
        if path.hasPrefix("~/") { return home.path + "/" + path.dropFirst(2) }
        return path
    }

    public static func allowedRoot(_ root: Root, home: URL) -> URL {
        home.appendingPathComponent(root.relative, isDirectory: true)
    }

    public static func validate(_ raw: String, as root: Root, home: URL) -> Result<URL, PathGuardError> {
        let expanded = expand(raw, home: home)
        guard expanded.hasPrefix("/") else { return .failure(.notAbsolute(raw)) }
        // A linked root is never allowed. That is settled here, before anything follows the link: if it leads to a protected
        // folder, looking there would make macOS ask.
        let own = allowedRoot(root, home: home).path
        if FileStat.lstat(own)?.isSymlink == true {
            let target = FileRead.link(own) ?? ""
            return .failure(hasForbiddenComponent(expanded) || hasForbiddenComponent(target)
                ? .forbidden(raw) : .notAllowed(raw, allowed: "~/\(root.relative)"))
        }
        let standardized = URL(fileURLWithPath: expanded).standardizedFileURL
        let resolved = standardized.resolvingSymlinksInPath()
        for candidate in [expanded, standardized.path, resolved.path] where hasForbiddenComponent(candidate) {
            return .failure(.forbidden(raw))
        }
        guard let allowed = canonicalRoot(allowedRoot(root, home: home)), resolved.path == allowed.path else {
            return .failure(.notAllowed(raw, allowed: "~/\(root.relative)"))
        }
        return .success(allowed)
    }

    public static func isCanonical(_ path: URL, root: URL, relative: String) -> Bool {
        guard !hasForbiddenComponent(path.path), let root = canonicalRoot(root) else { return false }
        let resolved = path.standardizedFileURL.resolvingSymlinksInPath().path
        return resolved == root.appendingPathComponent(relative, isDirectory: false).path && !hasForbiddenComponent(resolved)
    }

    public static func isInside(_ file: URL, root: URL) -> Bool {
        guard !hasForbiddenComponent(file.path), let root = canonicalRoot(root) else { return false }
        let f = file.standardizedFileURL.resolvingSymlinksInPath().path
        let r = root.path
        return f.hasPrefix(r.hasSuffix("/") ? r : r + "/") && !hasForbiddenComponent(f)
    }

    private static func canonicalRoot(_ root: URL) -> URL? {
        let root = root.standardizedFileURL
        let home = root.deletingLastPathComponent().resolvingSymlinksInPath()
        let expected = home.appendingPathComponent(root.lastPathComponent, isDirectory: true)
        guard !hasForbiddenComponent(root.path), !hasForbiddenComponent(expected.path),
              FileStat.lstat(root.path)?.isSymlink != true,
              root.resolvingSymlinksInPath().path == expected.path else { return nil }
        return expected
    }
}
