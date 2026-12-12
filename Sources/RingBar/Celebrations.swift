import AppKit
import MacReactions
import RingBarCore
import UserNotifications

@MainActor
enum Celebrator {
    static var gate = CelebrationGate()
    static var playing: ReactionToken?

    static func play(_ effect: String, settings: CelebrationSettings) {
        guard effect != "none", CelebrationSettings.effects.contains(effect) else { return }
        let id: Int
        switch gate.begin(at: ProcessInfo.processInfo.systemUptime) {
        case .skip:
            return
        case .play(let next):
            id = next
        case .replace(let next):
            id = next
            if let playing { ReactionCenter.shared.stop(playing) }
        }
        let policy: ReduceMotionPolicy = switch settings.reduceMotion {
        case "always": .alwaysReduce
        case "ignore": .ignore
        default: .system
        }
        playing = ReactionCenter.shared.play(Reaction(id: effect), configuration: .init(intensity: settings.intensity, reduceMotion: policy),
                                             on: .screen) { gate.end(id) }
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
    private static let presenter = ForegroundPresenter()

    static func post(title: String, body: String) {
        guard available else {
            print("notification: \(title) — \(body)")
            return
        }
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            if center.delegate == nil { center.delegate = presenter }
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}

/// Shows RingBar's notifications even while it is the active app, such as right after the banked-reset confirmation.
final class ForegroundPresenter: NSObject, UNUserNotificationCenterDelegate, Sendable {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
