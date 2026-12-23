import Foundation

/// The desktop app's usage-only blob. Select by the encoded filename before opening anything.
struct GrokCache: UsageSource {
    let id = "grok-cache"
    let label = "Grok Bot cache"
    let home: URL

    static func usageFile(_ name: String) -> Bool {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567".utf8)
        var bytes: [UInt8] = [], bits = 0, buffer = 0
        for c in name.lowercased().utf8 {
            guard let digit = alphabet.firstIndex(of: c) else { return false }
            buffer = (buffer << 5) | digit
            bits += 5
            if bits >= 8 {
                bits -= 8
                bytes.append(UInt8(buffer >> bits))
                buffer &= (1 << bits) - 1
            }
        }
        return String(bytes: bytes, encoding: .utf8)?.hasSuffix(".weekly-usage.cache") == true
    }

    static func parse(_ data: Data) -> SourceReading? {
        typealias Object = [String: Any]
        guard let root = try? JSONSerialization.jsonObject(with: data) as? Object,
              let value = root["value"] as? Object, value["kind"] as? String == "present",
              let reading = value["reading"] as? Object, let millis = reading["readAtMs"] as? Double,
              let usage = reading["usage"] as? Object, let used = usage["percentUsed"] as? Double,
              let end = usage["nextResetMs"] as? Double, end > 0,
              GrokOwner.refusal(in: [root, value, reading, usage]) == nil else { return nil }
        return SourceReading(usedFraction: used / 100, window: .fixed(end: Date(timeIntervalSince1970: end / 1000), length: 604800),
                             observedAt: Date(timeIntervalSince1970: millis / 1000), source: "Grok Bot cache",
                             plan: usage["unifiedPlanName"] as? String ?? usage["grokPlanLabel"] as? String)
    }

    func read(now: Date) async -> SourceOutcome {
        let folder = home.appendingPathComponent("Library/Application Support/Grok Bot/sand-client-persistence", isDirectory: true)
        guard FileStat.lstat(folder.path, under: home)?.isDirectory == true,
              folder.resolvingSymlinksInPath().path == folder.path, !PathGuard.hasForbiddenComponent(folder.path),
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else {
            return .unavailable("Open Grok Bot to refresh its weekly limit")
        }
        var latest: SourceReading?, team = false
        for file in files where file.pathExtension == "blob" && Self.usageFile(file.deletingPathExtension().lastPathComponent) {
            guard let data = FileRead.whole(file.path, maxBytes: 64 << 10) else { continue }
            guard let reading = Self.parse(data) else {
                team = team || (try? JSONSerialization.jsonObject(with: data)).map {
                    let owner = GrokOwner.examine($0)
                    return owner.team || owner.teamLimit
                } == true
                continue
            }
            guard ReadingValidator.problem(reading, now: now) == nil else { continue }
            if reading.observedAt > latest?.observedAt ?? .distantPast { latest = reading }
        }
        return latest.map(SourceOutcome.reading) ?? .unavailable(team ? GrokOwner.teamRefusal : "Open Grok Bot to refresh its weekly limit")
    }
}
