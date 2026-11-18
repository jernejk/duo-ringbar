import Foundation

/// Text for the menu-bar tooltip and for VoiceOver. Percentages stay in the dropdown;
/// this only says what is left and whether the pace is fine.
public enum StatusSummary {
    public static func lines(_ states: [SubscriptionState]) -> [String] {
        states.map { state in
            guard state.freshness != .unknown, let remaining = state.remaining else {
                let why = state.unknownReason.map { " (\($0))" } ?? ""
                return "\(state.label): no reading\(why)"
            }
            let pace = state.pace?.status.rawValue.lowercased() ?? "pace unknown"
            let stale = state.freshness == .stale ? ", stale" : ""
            return "\(state.label): \(DisplayFormatter.percent(remaining)) left, \(pace)\(stale)"
        }
    }

    public static func tooltip(_ states: [SubscriptionState]) -> String {
        let body = lines(states)
        guard !body.isEmpty else { return "RingBar\nNo subscriptions configured.\nOpen the menu for details." }
        return (["RingBar"] + body + ["Open the menu for percentages and reset times."]).joined(separator: "\n")
    }

    public static func voiceOver(_ states: [SubscriptionState]) -> String {
        let spoken = lines(states).map { $0.replacingOccurrences(of: "%", with: " percent") }
        guard !spoken.isEmpty else { return "RingBar. No subscriptions configured." }
        return "RingBar. " + spoken.joined(separator: ". ") + "."
    }
}
