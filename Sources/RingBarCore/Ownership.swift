import Foundation

/// RingBar reads personal accounts only. A plan that a team, a company or a school pays for is somebody else's allowance:
/// its figures aren't shown as the user's own, and nothing of it is ever spent.
enum SharedPlan {
    static let refusal = "signed in to a shared plan (team, business or school). RingBar reads personal plans only"
    private static let parts = ["team", "business", "enterprise", "workspace", "organi", "company", "education"]
    private static let words: Set<String> = ["org", "edu", "school", "k12"]

    static func named(_ plan: String?) -> Bool {
        guard let plan = plan?.lowercased() else { return false }
        return parts.contains(where: plan.contains) || plan.hasSuffix("edu") || plan.contains("school") || plan.contains("k12")
            || plan.split { !$0.isLetter && !$0.isNumber }.contains { words.contains(String($0)) }
    }

    static func personalCodex(_ plan: String?) -> Bool {
        guard let plan else { return false }
        var name = plan.lowercased().filter { $0.isLetter || $0.isNumber }
        if name.hasPrefix("chatgpt") { name.removeFirst(7) }
        return ["free", "go", "plus", "pro", "prolite", "max"].contains(name)
    }
}

/// Whose usage a file or a reply of Grok's describes. Its formats are undocumented, so this goes by what the fields say,
/// wherever they sit.
enum GrokOwner {
    struct Findings {
        /// The objects that can be about this account, outermost first. A team's parts are left out.
        var personal: [[String: Any]] = []
        /// One of the parts that were left out holds a limit.
        var teamLimit = false
        /// It says that everything in it is a team's.
        var team = false
        /// Why it can't hold a personal plan's limit.
        var refusal: String?
        var excludedReason: String?
    }

    static let teamRefusal = "Grok usage is managed by a team, so there is no personal limit"
    private static let refusals = [("apikey", "Grok CLI uses an API key, which has no plan limit"),
                                   ("modelendpoint", "Grok CLI uses a custom model endpoint, which has no plan limit"),
                                   ("nobillingdata", "Grok has no billing data for this account")]
    private static let owners = ["scope", "owner", "ownerType", "owner_type", "kind", "type"]

    static func examine(_ root: Any) -> Findings {
        var result = Findings()
        var queue: [(value: Any, depth: Int, refusal: String?)] = [(root, 0, nil)]
        while !queue.isEmpty {
            let (value, depth, inherited) = queue.removeFirst()
            if let list = value as? [Any], depth < 6 { queue += list.map { ($0, depth + 1, inherited) } }
            guard let object = value as? [String: Any] else { continue }
            let reason = inherited ?? refusal(in: [object])
            if let reason {
                if reason != teamRefusal { result.excludedReason = result.excludedReason ?? reason }
                if reason == teamRefusal {
                    result.teamLimit = result.teamLimit || holdsLimit(object)
                    if depth == 0 { result.team = true }
                }
                if depth == 0 { result.refusal = reason }
            } else {
                result.personal.append(object)
            }
            guard depth < 6 else { continue }
            for key in object.keys.sorted() {
                guard !offer(key), let part = object[key], part is [Any] || part is [String: Any] else { continue }
                queue.append((part, depth + 1, reason ?? (isShared(key) ? teamRefusal : nil)))
            }
        }
        return result
    }

    /// Only the figure's object and its ancestors speak for its ownership. Offers don't name the active plan.
    static func refusal(in objects: [[String: Any]]) -> String? {
        for object in objects {
            if let billing = object["billing"] as? [String: Any], let reason = refusal(in: [billing]) { return reason }
            if let owner = object["owner"] as? [String: Any], let reason = refusal(in: [owner]) { return reason }
            if owners.contains(where: { isShared(object[$0] as? String) }) { return teamRefusal }
            for (key, value) in object where !offer(key) {
                let off = value is NSNull || (value as? NSNumber) == false || (value as? String)?.isEmpty == true
                if plain(key) == "managedbyteam", !off { return teamRefusal }
                if isPlan(key) {
                    let plan = value as? String ?? (value as? [String: Any]).flatMap {
                        ($0["name"] ?? $0["planName"] ?? $0["type"]) as? String
                    }
                    if isShared(plan) { return teamRefusal }
                }
                if !off, let reason = refusals.first(where: { $0.0 == plain(key) || $0.0 == plain(value as? String ?? "") }) {
                    return reason.1
                }
            }
        }
        return nil
    }

    private static func offer(_ key: String) -> Bool {
        let key = plain(key)
        return ["available", "eligible", "upgrade", "offered"].contains(where: key.hasPrefix)
    }

    /// "planName", "subscription_tier" and "unifiedPlan" name one. "explanation" doesn't.
    private static func isPlan(_ key: String) -> Bool {
        if plain(key).hasSuffix("description") { return false }
        let words = key.replacing(/([a-z0-9])([A-Z])/) { "\($0.1) \($0.2)" }.lowercased().split { !$0.isLetter && !$0.isNumber }
        return words.contains { $0.hasPrefix("plan") || $0.hasPrefix("tier") || $0.hasPrefix("subscription") }
    }

    /// "usedPercent", "percentUsed", "creditUsagePercent".
    private static func holdsLimit(_ value: Any) -> Bool {
        if let list = value as? [Any] { return list.contains(where: holdsLimit) }
        guard let object = value as? [String: Any] else { return false }
        return object.contains { plain($0.key).contains("percent") || holdsLimit($0.value) }
    }

    /// "managed_by_team" and "managedByTeam" are the same word.
    private static func plain(_ word: String) -> String { word.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// "team", "teamUsage", "Grok Business": more people than this account. A whole sentence isn't a name.
    private static func isShared(_ text: String?) -> Bool {
        guard let words = text?.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }), words.count <= 4 else { return false }
        return words.contains { word in SharedPlan.named(String(word)) }
    }
}
