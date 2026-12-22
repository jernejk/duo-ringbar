import Foundation

/// RingBar reads personal accounts only. A plan that a team, a company or a school pays for is somebody else's allowance:
/// its figures aren't shown as the user's own, and nothing of it is ever spent.
enum SharedPlan {
    static let refusal = "signed in to a shared plan (team, business or school). RingBar reads personal plans only"
    private static let parts = ["team", "business", "enterprise", "workspace", "organi", "company", "education"]
    private static let words: Set<String> = ["org", "edu", "school", "k12"]

    static func named(_ plan: String?) -> Bool {
        guard let plan = plan?.lowercased() else { return false }
        return parts.contains(where: plan.contains) || plan.split { !$0.isLetter && !$0.isNumber }.contains { words.contains(String($0)) }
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
    }

    static let teamRefusal = "Grok usage is managed by a team, so there is no personal limit"
    private static let refusals = [("apikey", "Grok CLI uses an API key, which has no plan limit"),
                                   ("modelendpoint", "Grok CLI uses a custom model endpoint, which has no plan limit"),
                                   ("nobillingdata", "Grok has no billing data for this account")]
    private static let owners = ["scope", "owner", "ownerType", "owner_type", "kind", "type"]

    static func examine(_ root: Any) -> Findings {
        var result = Findings()
        let said = words(in: root)
        var queue: [(value: Any, depth: Int)] = [(root, 0)]
        while !queue.isEmpty {
            let (value, depth) = queue.removeFirst()
            if let list = value as? [Any], depth < 6 { queue += list.map { ($0, depth + 1) } }
            guard let object = value as? [String: Any] else { continue }
            // An object can say whose it is: {"scope": "team", "usedPercent": 42}.
            if owners.contains(where: { isShared(object[$0] as? String) }) {
                result.teamLimit = result.teamLimit || holdsLimit(object)
                if depth == 0 { result.team = true }
                continue
            }
            // A plan or a tier with a shared name speaks for everything around it.
            if object.contains(where: { isPlan($0.key) && isShared($0.value as? String) }) { result.team = true }
            result.personal.append(object)
            guard depth < 6 else { continue }
            for key in object.keys.sorted() {
                guard let part = object[key], part is [Any] || part is [String: Any] else { continue }
                if isShared(key) { result.teamLimit = result.teamLimit || holdsLimit(part) } else { queue.append((part, depth + 1)) }
            }
        }
        if said.contains("managedbyteam") { result.team = true }
        result.refusal = result.team ? teamRefusal : refusals.first { said.contains($0.0) }?.1
        return result
    }

    /// Every text, and every field that isn't false or empty.
    private static func words(in root: Any) -> Set<String> {
        var said: Set<String> = [], queue: [Any] = [root]
        while !queue.isEmpty {
            let value = queue.removeFirst()
            if let text = value as? String { said.insert(plain(text)) }
            if let list = value as? [Any] { queue += list }
            guard let object = value as? [String: Any] else { continue }
            for (key, value) in object {
                queue.append(value)
                let off = value is NSNull || (value as? NSNumber) == false || (value as? String)?.isEmpty == true
                if !off { said.insert(plain(key)) }
            }
        }
        return said
    }

    /// "planName", "subscription_tier" and "unifiedPlan" name one. "explanation" doesn't.
    private static func isPlan(_ key: String) -> Bool {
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
        return words.contains { word in ["team", "org", "workspace", "enterprise", "business", "company"].contains { word.hasPrefix($0) } }
    }
}
