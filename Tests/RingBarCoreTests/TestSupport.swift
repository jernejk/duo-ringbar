import Foundation
@testable import RingBarCore

enum T {
    static let brisbane = TimeZone(identifier: "Australia/Brisbane")!
    static let sydney = TimeZone(identifier: "Australia/Sydney")!

    static func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0, _ s: Double = 0,
                     zone: TimeZone = brisbane) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        let base = c.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
        return base.addingTimeInterval(s)
    }

    static let week: TimeInterval = 7 * 86_400

    static func snapshot(used: Double, elapsed: Double, at observedAt: Date, length: TimeInterval = week,
                         plan: String? = nil) -> UsageSnapshot {
        let start = observedAt.addingTimeInterval(-elapsed * length)
        return UsageSnapshot(usedFraction: used, window: UsageWindow(start: start, end: start.addingTimeInterval(length)),
                             source: "test", observedAt: observedAt, fetchedAt: observedAt, plan: plan)
    }

    static func sub(_ id: String = "s", provider: ProviderKind = .fixture, fixture: FixtureSettings? = nil) -> SubscriptionConfig {
        SubscriptionConfig(id: id, provider: provider, label: id, color: "#D97757", fixture: fixture)
    }

    static func config(_ subs: [SubscriptionConfig]) -> RingBarConfig {
        RingBarConfig(rings: [RingConfig(id: "r", subscriptions: subs)])
    }
}

final class TempHome {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ringbar-tests-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for dir in [".claude/usage-guard", ".codex/sessions", ".t3/userdata/logs/provider", ".claude-client", ".codex-client"] {
            try FileManager.default.createDirectory(at: url.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func path(_ relative: String) -> URL { url.appendingPathComponent(relative) }

    @discardableResult
    func write(_ relative: String, _ text: String) throws -> URL {
        let file = path(relative)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file
    }

    func append(_ relative: String, _ text: String) throws {
        let handle = try FileHandle(forWritingTo: path(relative))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    func writeT3Settings(_ json: String, modified: Date = Date(timeIntervalSince1970: 1_790_000_000)) throws {
        let file = try write(".t3/userdata/settings.json", json)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
    }

    func symlink(_ relative: String, to destination: String) throws {
        try FileManager.default.createSymbolicLink(atPath: path(relative).path, withDestinationPath: destination)
    }
}

enum ClaudeCacheFixture: String, CaseIterable {
    case usageGuard = "usage-guard"
    case statusline

    var other: Self { self == .usageGuard ? .statusline : .usageGuard }
    var label: String { self == .usageGuard ? "usage-guard cache" : "Claude statusline" }
    var path: String { self == .usageGuard ? ".claude/usage-guard/state.json" : ".claude/ringbar-statusline.json" }

    func reading(_ percent: Int, observedAt: Date, reset: Date) -> String {
        switch self {
        case .usageGuard:
            #"{"claude":{"observed_at":\#(observedAt.timeIntervalSince1970),"seven_day":{"pct":\#(percent),"resets_at":\#(reset.timeIntervalSince1970)}}}"#
        case .statusline:
            #"{"observed_at":\#(observedAt.timeIntervalSince1970),"used_percent":\#(percent),"resets_at":\#(reset.timeIntervalSince1970)}"#
        }
    }
}
