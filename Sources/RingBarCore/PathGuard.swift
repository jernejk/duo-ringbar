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

    public static func isForbiddenComponent(_ component: String) -> Bool {
        component.lowercased().hasPrefix(".claude-asf") || component.lowercased().hasPrefix(".codex-client")
    }

    public static func hasForbiddenComponent(_ path: String) -> Bool {
        path.split(separator: "/").contains { isForbiddenComponent(String($0)) }
    }

    public static func isPersonalPath(_ url: URL) -> Bool {
        !hasForbiddenComponent(url.path) && !hasForbiddenComponent(url.resolvingSymlinksInPath().path)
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
        return resolved == root.appendingPathComponent(relative).path && !hasForbiddenComponent(resolved)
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
