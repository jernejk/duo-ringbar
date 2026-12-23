import Foundation

/// Text for the menu-bar tooltip and VoiceOver, including time-limited manual resets.
public enum StatusSummary {
    private static func allowance(_ remaining: Double) -> String {
        switch remaining {
        case ...0: "none left"
        case ..<0.25: "less than a quarter left"
        case ..<0.5: "less than half left"
        case 0.5: "half left"
        case ..<0.75: "more than half left"
        case ..<1: "at least three quarters left"
        default: "full allowance left"
        }
    }

    public static func lines(_ states: [SubscriptionState], now: Date = Date()) -> [String] {
        states.map { state in
            let deadline = state.manualResets(at: now)?.next.map {
                ". Manual reset expires \(DisplayFormatter().dayDateTime($0))"
            } ?? ""
            if state.isCopilotOrgPool { return "\(state.label): organization pool, no personal cap shown" }
            guard state.freshness != .unknown, let remaining = state.remaining else {
                let why = state.unknownReason.map { " (\($0))" } ?? ""
                return "\(state.label): no reading\(why)" + deadline
            }
            let stale = state.freshness == .stale ? ", stale" : ""
            if state.isUnlimited { return "\(state.label): unlimited\(stale)" + deadline }
            let pace = state.pace?.status.rawValue.lowercased() ?? "pace unknown"
            return "\(state.label): \(allowance(remaining)), \(pace)\(stale)" + deadline
        }
    }

    public static func tooltip(_ states: [SubscriptionState]) -> String {
        let body = lines(states)
        guard !body.isEmpty else { return "RingBar\nNo subscriptions configured.\nOpen the menu for details." }
        return (["RingBar"] + body + ["Open the menu for percentages and reset times."]).joined(separator: "\n")
    }

    public static func voiceOver(_ states: [SubscriptionState]) -> String {
        let spoken = lines(states)
        guard !spoken.isEmpty else { return "RingBar. No subscriptions configured." }
        return "RingBar. " + spoken.joined(separator: ". ") + "."
    }
}
