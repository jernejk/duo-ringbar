import Foundation

/// A link in a vendor's own folder that a command RingBar starts shouldn't follow.
///
/// Claude Code, Antigravity's CLI and Grok's read their folders when they start, even for a plain `/usage`, and follow
/// the links in them. If one leads to another drive or into a folder macOS protects, macOS asks for access in the name
/// of the app that started the command. Until somebody answers, every other app that needs the same permission waits
/// too: on a Mac nobody was looking at, that stopped Docker for hours. So RingBar reads the links first, without going
/// where they lead, and leaves such a command alone. The same goes for a link into a client account's folder.
struct ProtectedLink: Error, Equatable, CustomStringConvertible {
    /// As a person would write it: `~/.claude/skills/arcade`.
    let link: String
    let reason: String

    static let opening = "not started, because "
    var description: String { Self.opening + link + " " + reason }

    static func asks(_ place: String) -> String { "leads to \(place) and macOS would ask for access in RingBar’s name" }
    static let client = "leads to a client account’s folder, which RingBar never uses"
    static let number = "leads to a folder by its number, and RingBar can’t tell which one that is"

    /// How far down the commands follow links when they start: `skills/<name>/<folder>/<file>`. Measured on 23 Dec 2026 with
    /// Claude Code 2.1.345, like the folders it keeps its data in and doesn't look through.
    private static let levels = 4
    private static let account = "~/.claude"
    private static let unread: Set<String> = ["projects", "sessions", "session-env", "file-history", "shell-snapshots", "todos"]

    /// Throws the first link in these folders of the home folder that a command shouldn't follow.
    static func refuse(in folders: [String], home: URL) throws {
        if let found = first(in: folders, home: home) { throw found }
    }

    /// The one nearest to the top, if there are several. Only names and links are read, never what a file says.
    static func first(in folders: [String], home: URL) -> ProtectedLink? {
        let written = home.path
        let home: [String]
        // Resolved like the links are, so that both spell it the same way. RingBar's own files are in the home folder, so
        // the drive that is on is no news to macOS.
        switch follow(names(written), from: [], home: nil) {
        case .end(let end): home = end
        case .refused(let reason): return ProtectedLink(link: written, reason: reason)
        case .dead: return nil
        }
        let own = plain(home)
        var level: [(shown: String, at: [String])] = [("~", home)]
        var seen: Set<String> = []
        for depth in 0...levels {
            var deeper: [(shown: String, at: [String])] = []
            for folder in level {
                for name in depth == 0 ? folders : FileRead.linksAndFolders(path(folder.at)) {
                    let shown = folder.shown + "/" + name
                    switch follow(names(name), from: folder.at, home: own) {
                    case .refused(let reason): return ProtectedLink(link: shown, reason: reason)
                    case .dead: continue
                    case .end(let end):
                        guard depth < levels, !(folder.shown == account && unread.contains(name)),
                              let stat = FileStat.lstat(path(end)), stat.isDirectory,
                              // The account folder can come twice: a link that leads back to it doesn't leave the data out.
                              seen.insert("\(stat.device) \(stat.inode) \(shown == account)").inserted else { continue }
                        deeper.append((shown, end))
                    }
                }
            }
            level = deeper
        }
        return nil
    }

    private enum Ending {
        /// Where the names lead, without a link in the path. Nothing has to be there.
        case end([String])
        case refused(String)
        /// A loop, or a link nobody can read: the command gets no further either.
        case dead
    }

    /// Follows names from a folder without links, one link at a time, and stops before it looks at a place it shouldn't.
    private static func follow(_ path: [String], from folder: [String], home: [String]?) -> Ending {
        var at = folder, rest = Array(path.reversed()), links = 0
        while let name = rest.popLast() {
            if name == "." { continue }
            if name == ".." {
                at = Array(at.dropLast())
                continue
            }
            at.append(name)
            if let home, let reason = refusal(at, home: home) { return .refused(reason) }
            if PathGuard.isForbiddenComponent(name) { return .refused(client) }
            let link = Self.path(at)
            guard FileStat.lstat(link)?.isSymlink == true else { continue }
            links += 1
            guard links <= 32, let target = FileRead.link(link) else { return .dead }
            at = target.utf8.first == UInt8(ascii: "/") ? [] : Array(at.dropLast())
            rest += names(target).reversed()
        }
        return .end(at)
    }

    /// Split by bytes, as the system does: an accent that follows a slash would hide it from a comparison of characters.
    private static func names(_ path: String) -> [String] {
        path.utf8.split(separator: UInt8(ascii: "/")).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func path(_ names: [String]) -> String { "/" + names.joined(separator: "/") }

    private static let folders: [(path: [String], name: String)] = [
        (["desktop"], "the Desktop"), (["documents"], "Documents"), (["downloads"], "Downloads"),
        (["library", "mobile documents"], "iCloud Drive"), (["library", "cloudstorage"], "a cloud drive"),
        (["library", "containers"], "another app’s files"), (["library", "group containers"], "another app’s files"),
    ]

    /// Compared as text, because looking at the place is what makes macOS ask.
    private static func refusal(_ path: [String], home: [String]) -> String? {
        let at = plain(path)
        // /.vol/<drive>/<number> is any folder at all.
        if at.first == ".vol" { return number }
        if at.count == 2, at[0] == "volumes", !home.starts(with: at) { return asks("the drive “\(path[path.count - 1])”") }
        guard at.starts(with: home) else { return nil }
        return folders.first { at.dropFirst(home.count).starts(with: $0.path) }.map { asks($0.name) }
    }

    /// One spelling for one place: the letters as the file system compares them, and without the data volume's own path,
    /// because /System/Volumes/Data/Users is /Users.
    private static func plain(_ path: [String]) -> [String] {
        let folded = path.map(PathGuard.folded)
        return folded.starts(with: ["system", "volumes", "data"]) ? Array(folded.dropFirst(3)) : folded
    }
}
