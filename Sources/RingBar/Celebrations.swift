import AppKit
import MacReactions
import RingBarCore
import UserNotifications

@MainActor
enum Celebrator {
    static var gate = CelebrationGate()

    static func play(_ effect: String, settings: CelebrationSettings) {
        guard effect != "none", CelebrationSettings.effects.contains(effect), gate.begin(now: Date()) else { return }
        let policy: ReduceMotionPolicy = switch settings.reduceMotion {
        case "always": .alwaysReduce
        case "ignore": .ignore
        default: .system
        }
        ReactionCenter.shared.play(Reaction(id: effect), configuration: .init(intensity: settings.intensity, reduceMotion: policy),
                                   on: .screen) { gate.end() }
    }

    static func effect(for kind: CelebrationKind, in settings: CelebrationSettings) -> String {
        switch kind {
        case .weeklyReset: settings.weeklyReset
        case .overPace: settings.overPace
        case .bankedReset: settings.bankedReset
        }
    }

    static func title(for kind: CelebrationKind) -> String {
        switch kind {
        case .weeklyReset: "Weekly reset"
        case .overPace: "Over pace"
        case .bankedReset: "Banked reset used"
        }
    }
}

@MainActor
enum Notifier {
    static var available: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    static func post(title: String, body: String) {
        guard available else {
            print("notification: \(title) — \(body)")
            return
        }
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}
