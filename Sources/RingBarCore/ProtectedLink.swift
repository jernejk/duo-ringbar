import Foundation

/// A link in a vendor's own folder that leads to another drive or into a folder macOS protects.
///
/// Claude Code, Antigravity's CLI and Grok's read their folders when they start, even for a plain `/usage`, and follow
/// the links in them. macOS then asks for access in the name of the app that started the command. Until somebody
/// answers, every other app that needs the same permission waits too: on a Mac nobody was looking at, that stopped
/// Docker for hours. So RingBar reads the links first, without going where they lead, and leaves such a command alone.
struct ProtectedLink: Error, Equatable, CustomStringConvertible {
    /// As a person would write it: `~/.claude/skills/arcade`.
    let link: String
    let place: String

    static let opening = "not started, because "
    var description: String { Self.opening + "\(link) leads to \(place) and macOS would ask for access in RingBar’s name" }

    /// How far down the commands follow links when they start: `skills/<name>/<folder>/<file>`. Measured on 23 Dec 2026 with
    /// Claude Code 2.1.345.
    private static let levels = 4

    /// Throws the first link in these folders of the home folder that a command shouldn't follow.
    static func refuse(in folders: [String], home: URL) throws {
        if let found = first(in: folders, home: home) { throw found }
    }

    /// The one nearest to the top, if there are several. Only names and links are read, never what a file says.
    static func first(in folders: [String], home: URL) -> ProtectedLink? {
        // Resolved like the links are, so that both spell the home folder the same way.
        guard case .end(let home) = follow(names(home.path), from: [], home: names(home.path)) else { return nil }
        let homeURL = URL(fileURLWithPath: path(home), isDirectory: true)
        var level: [(shown: String, at: [String])] = [("~", home)]
        var seen: Set<String> = []
        for depth in 0...levels {
            var deeper: [(shown: String, at: [String])] = []
            for folder in level {
                for name in depth == 0 ? folders : FileRead.directoryNames(path(folder.at), under: homeURL, skippingFiles: true) {
                    let shown = folder.shown + "/" + name
                    switch follow(names(name), from: folder.at, home: home) {
                    case .protected(let place): return ProtectedLink(link: shown, place: place)
                    case .nowhere: continue
                    case .end(let end):
                        guard depth < levels, FileStat.lstat(path(end))?.isDirectory == true, seen.insert(path(end)).inserted else { continue }
                        deeper.append((shown, end))
                    }
                }
            }
            level = deeper
        }
        return nil
    }

    private enum Ending {
        case end([String]), protected(String), nowhere
    }

    /// Follows names from a folder without links, one link at a time, and stops before it looks at a protected place.
    private static func follow(_ path: [String], from folder: [String], home: [String]) -> Ending {
        var at = folder, rest = Array(path.reversed()), links = 0
        while let name = rest.popLast() {
            if name == "." { continue }
            if name == ".." {
                at = Array(at.dropLast())
                continue
            }
            at.append(name)
            if let place = place(at, home: home) { return .protected(place) }
            if PathGuard.isForbiddenComponent(name) { return .nowhere }
            let link = Self.path(at)
            guard FileStat.lstat(link)?.isSymlink == true else { continue }
            links += 1
            guard links <= 32, let target = try? FileManager.default.destinationOfSymbolicLink(atPath: link) else { return .nowhere }
            at = target.hasPrefix("/") ? [] : Array(at.dropLast())
            rest += names(target).reversed()
        }
        return .end(at)
    }

    private static func names(_ path: String) -> [String] { path.split(separator: "/").map(String.init) }
    private static func path(_ names: [String]) -> String { "/" + names.joined(separator: "/") }

    private static let folders: [(path: [String], name: String)] = [
        (["desktop"], "the Desktop"), (["documents"], "Documents"), (["downloads"], "Downloads"),
        (["library", "mobile documents"], "iCloud Drive"), (["library", "cloudstorage"], "a cloud drive"),
        (["library", "containers"], "another app’s files"), (["library", "group containers"], "another app’s files"),
    ]

    /// What macOS would ask about. Compared as text, because looking at the place is what makes it ask.
    private static func place(_ path: [String], home: [String]) -> String? {
        let folded = path.map { $0.lowercased() }, home = home.map { $0.lowercased() }
        if path.count >= 2, folded[0] == "volumes", home.prefix(2) != folded.prefix(2) { return "the drive “\(path[1])”" }
        guard folded.starts(with: home) else { return nil }
        return folders.first { folded.dropFirst(home.count).starts(with: $0.path) }?.name
    }
}
