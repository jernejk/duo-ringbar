import AppKit
import MacReactions
import RingBarCelebrations
import RingBarCore
import UserNotifications

/// Plays celebrations one at a time, and only while somebody can see them.
@MainActor
enum Celebrator {
    private static var gate = CelebrationGate()
    private static var playing: ReactionToken?
    private static var queue = CelebrationQueue()
    private static var recheck: Task<Void, Never>?
    /// The menu bar icon's frame on its screen, for the scenes that start there.
    static var icon: () -> (frame: NSRect, screen: NSRect)? = { nil }

    private static var clock: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Shows what happened as soon as the screen is free and awake.
    static func celebrate(_ events: [CelebrationEvent], settings: @escaping @MainActor () -> CelebrationSettings) {
        let current = settings()
        guard current.enabled else { return }
        queue.add(events.filter { current[$0.kind] != "none" }, now: Date())
        pump(settings)
    }

    private static func pump(_ settings: @escaping @MainActor () -> CelebrationSettings) {
        // The end of a running scene calls back here.
        guard !queue.isEmpty, !gate.isBusy(at: clock) else { return }
        let current = settings()
        guard isWatched(current) else {
            recheck?.cancel()
            recheck = Task {
                do { try await Task.sleep(for: .seconds(15), tolerance: .seconds(5)) } catch { return }
                pump(settings)
            }
            return
        }
        guard let event = queue.next(now: Date()) else { return }
        // Turned off while it waited.
        guard current.enabled, current[event.kind] != "none" else { return pump(settings) }
        play(event, as: current[event.kind], settings: current) {
            Task {
                try? await Task.sleep(for: .seconds(0.7))
                pump(settings)
            }
        }
    }

    /// Nobody sees a scene on a locked or sleeping screen, and nobody wants one over their slides.
    private static func isWatched(_ settings: CelebrationSettings) -> Bool {
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return false }
        if let session = CGSessionCopyCurrentDictionary() as? [String: Any],
           session["CGSSessionScreenIsLocked"] as? Bool == true || session["kCGSSessionOnConsoleKey"] as? Bool == false { return false }
        return !(settings.waitForFullScreen && NSApp.currentSystemPresentationOptions.contains(.fullScreen))
    }

    static func play(_ event: CelebrationEvent, as effect: String = CelebrationSettings.lab, settings: CelebrationSettings,
                     then: @escaping @MainActor () -> Void = {}) {
        var scene = LabEffect.Play(event: event, caption: CelebrationCaption(event, now: Date()))
        if let icon = icon() {
            scene.fromRight = icon.screen.maxX - icon.frame.midX
            scene.fromTop = icon.screen.maxY - icon.frame.minY
        }
        LabEffect.next = scene
        play(effect, settings: settings, then: then)
    }

    static func play(_ effect: String, settings: CelebrationSettings, then: @escaping @MainActor () -> Void = {}) {
        guard effect != "none", CelebrationSettings.effects.contains(effect) else { return }
        let id: Int
        switch gate.begin(at: clock) {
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
                                             on: .screen) {
            LabEffect.clear()
            gate.end(id)
            then()
        }
    }

    /// "out:copilot" names a sample; anything else is an effect.
    static func exercise(_ name: String, settings: CelebrationSettings) {
        if let sample = CelebrationEvent.samples(now: Date()).first(where: { "\($0.kind.rawValue):\($0.provider.rawValue)" == name }) {
            play(sample, settings: settings)
        } else { play(name, settings: settings) }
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
