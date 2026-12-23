import Foundation

/// Finds keys the config doesn't use, so a misspelt setting ("monochorme") is reported instead of silently ignored.
/// Keys starting with "_" or "$" are treated as comments or schema links and left alone.
public enum ConfigKeys {
    struct Schema: Sendable {
        var keys: Set<String>
        var children: [String: Child] = [:]
    }

    indirect enum Child: Sendable {
        case object(Schema)
        case list(Schema)
    }

    static let pace = Schema(keys: ["graceFraction", "onPaceFrom", "yellowAt", "orangeAt", "redAt", "burnFrom", "burnStrongAt"])
    static let icon = Schema(keys: ["gapDegrees", "fillAnchor", "maxSegments", "selection", "style"])
    static let history = Schema(keys: ["enabled", "path"])
    static let celebrations = Schema(keys: Set(CelebrationKind.allCases.map(\.rawValue) + ["enabled", "intensity", "reduceMotion", "waitForFullScreen"]))
    static let bankedResets = Schema(keys: ["mode", "whenRemainingBelow", "cooldownHours", "minHoursToReset", "checkEveryHours",
                                            "codexBinary"])
    static let fixture = Schema(keys: ["used", "elapsed", "windowDays", "ageMinutes", "unknownReason", "plan", "unlimited", "source"])
    static let subscription = Schema(
        keys: ["id", "provider", "label", "color", "position", "configDir", "codexHome", "resetFallback", "sources", "t3Instance",
               "fixture", "bankedResets", "monthlyPrice", "currency", "pinned", "antigravity", "copilotOrgPool"],
        children: ["fixture": .object(fixture), "bankedResets": .object(bankedResets), "antigravity": .object(Schema(keys: ["binary"]))])
    static let ring = Schema(keys: ["id", "label", "enabled", "scope", "subscriptions"], children: ["subscriptions": .list(subscription)])
    static let root = Schema(
        keys: ["version", "rings", "pace", "refreshSeconds", "staleAfterMinutes", "maxAgeMinutes", "monochrome", "layout", "icon",
               "celebrations", "history", "pricing", "reports", "insights", "sync"],
        // "pricing" maps model ids to prices, so its keys are free-form and not checked.
        children: ["rings": .list(ring), "pace": .object(pace), "icon": .object(icon), "celebrations": .object(celebrations),
                   "history": .object(history), "sync": .object(Schema(keys: ["role", "url", "port", "name", "keyFile", "accounts"]))])

    /// Paths of unknown keys, such as `monochorme` or `rings[0].subscriptions[1].colour`, in file order where possible.
    public static func unknown(in data: Data) -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.allowFragments]) else { return [] }
        var found: [String] = []
        walk(object, schema: root, path: "", into: &found)
        return found
    }

    static func walk(_ value: Any, schema: Schema, path: String, into found: inout [String]) {
        guard let object = value as? [String: Any] else { return }
        for key in object.keys.sorted() {
            let here = path.isEmpty ? key : "\(path).\(key)"
            if key.hasPrefix("_") || key.hasPrefix("$") { continue }
            guard schema.keys.contains(key) else {
                found.append(here)
                continue
            }
            switch schema.children[key] {
            case .object(let child)?:
                walk(object[key]!, schema: child, path: here, into: &found)
            case .list(let child)?:
                for (i, element) in ((object[key] as? [Any]) ?? []).enumerated() {
                    walk(element, schema: child, path: "\(here)[\(i)]", into: &found)
                }
            case nil:
                break
            }
        }
    }
}
