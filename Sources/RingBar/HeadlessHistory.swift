import Foundation
import RingBarCore

/// Keep collecting on an always-on hub even when no menu bar session is wanted.
@MainActor final class HeadlessHistory {
    private let recorder: HistoryRecorder
    private let coordinator: RefreshCoordinator
    private let config: RingBarConfig
    private var heartbeat: Task<Void, Never>?

    init(config: RingBarConfig, home: URL) {
        self.config = config
        let recorder = HistoryRecorder(home: home)
        self.recorder = recorder
        coordinator = RefreshCoordinator(config: config, env: RingBarEnvironment(home: home)) { output in
            Task { await recorder.record(states: output.states, config: config, now: Date()) }
        }
    }

    func start() async {
        await coordinator.start()
        heartbeat = Task { [coordinator, recorder, config] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(300), tolerance: .seconds(20)) } catch { return }
                let now = Date()
                let states = await coordinator.states(now: now)
                await recorder.record(states: states, config: config, now: now)
            }
        }
    }

    func stop() async {
        heartbeat?.cancel()
        await heartbeat?.value
        await coordinator.stop()
        await recorder.cancel()
    }
}
