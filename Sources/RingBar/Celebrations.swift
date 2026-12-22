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
    /// Prints every scene that starts, for `--exercise-celebration`.
    private static var narrates = false
    private static var settings: @MainActor () -> CelebrationSettings = { CelebrationSettings() }
    /// The menu bar icon's frame on its screen, for the scenes that start there.
    static var icon: () -> (frame: NSRect, screen: NSRect)? = { nil }

    private static var clock: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Shows what happened as soon as the screen is free and awake.
    static func celebrate(_ events: [CelebrationEvent], settings: @escaping @MainActor () -> CelebrationSettings) {
        self.settings = settings
        let current = settings()
        guard current.enabled else { return }
        queue.add(events.filter { current[$0.kind] != "none" }, now: Date())
        pump()
    }

    /// Plays the next one that waits. Runs when one arrives and after every scene, a preview included.
    private static func pump() {
        recheck?.cancel()
        recheck = nil
        // What is no longer news must not keep a timer going behind a locked screen.
        queue.prune(now: Date())
        while !queue.isEmpty {
            // The end of a running scene comes back here. Look again anyway, in case it never says that it ended.
            guard !gate.isBusy(at: clock) else { return pump(in: CelebrationGate.maxPlay) }
            let current = settings()
            guard isWatched(current) else { return pump(in: 15) }
            guard let event = queue.next(now: Date()) else { return }
            // It may have been turned off while it waited.
            if current.enabled, play(event, as: current[event.kind], settings: current) { return }
        }
    }

    private static func pump(in delay: TimeInterval) {
        recheck = Task {
            do { try await Task.sleep(for: .seconds(delay), tolerance: .seconds(delay / 3)) } catch { return }
            pump()
        }
    }

    /// Nobody sees a scene on a locked or sleeping screen, and nobody wants one over their slides.
    private static func isWatched(_ settings: CelebrationSettings) -> Bool {
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return false }
        if let session = CGSessionCopyCurrentDictionary() as? [String: Any],
           session["CGSSessionScreenIsLocked"] as? Bool == true || session["kCGSSessionOnConsoleKey"] as? Bool == false { return false }
        return !(settings.waitForFullScreen && NSApp.currentSystemPresentationOptions.contains(.fullScreen))
    }

    /// Whether it plays: not while another one does, and not without an effect.
    @discardableResult
    static func play(_ event: CelebrationEvent, as effect: String = CelebrationSettings.lab, settings: CelebrationSettings) -> Bool {
        var scene = LabEffect.Play(event: event, caption: CelebrationCaption(event, now: Date()))
        if let icon = icon() {
            scene.fromRight = icon.screen.maxX - icon.frame.midX
            scene.fromTop = icon.screen.maxY - icon.frame.minY
        }
        let plays = play(effect, settings: settings) { LabEffect.next = scene }
        if narrates {
            print("exercise-celebration: \(name(of: event)) \(plays ? "started" : "did not start") at \(Date().formatted(date: .omitted, time: .standard))")
            fflush(stdout)
        }
        return plays
    }

    @discardableResult
    static func play(_ effect: String, settings: CelebrationSettings, prepare: () -> Void = {}) -> Bool {
        guard effect != "none", CelebrationSettings.effects.contains(effect) else { return false }
        let id: Int
        switch gate.begin(at: clock) {
        case .skip:
            return false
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
        prepare()
        playing = ReactionCenter.shared.play(Reaction(id: effect), configuration: .init(intensity: settings.intensity, reduceMotion: policy),
                                             on: .screen) {
            LabEffect.clear()
            gate.end(id)
            // A breath, then whatever came in meanwhile, also when this one was only a preview.
            Task {
                try? await Task.sleep(for: .seconds(0.7))
                pump()
            }
        }
        return true
    }

    private static func name(of event: CelebrationEvent) -> String { "\(event.kind.rawValue):\(event.provider.rawValue)" }

    /// "out:copilot" names a sample; anything else is an effect. The first of a list plays like a preview from the menu.
    /// The others arrive as real events while it still runs, so they have to wait for their turn.
    static func exercise(_ list: String, settings: CelebrationSettings) {
        narrates = true
        let names = list.components(separatedBy: ","), samples = CelebrationEvent.samples(now: Date())
        if let sample = samples.first(where: { name(of: $0) == names[0] }) { play(sample, settings: settings) } else { play(names[0], settings: settings) }
        let real = names.dropFirst().compactMap { wanted in samples.first { name(of: $0) == wanted } }
        if !real.isEmpty { celebrate(real) { CelebrationSettings() } }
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
