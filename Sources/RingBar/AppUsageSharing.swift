import Foundation
import os
import RingBarCore

@MainActor final class AppUsageSharing {
    private var config: RingBarConfig?
    private var generation = 0
    private var startup: Task<Void, Never>?
    private var client: UsageSync?
    private var hub: UsageHubKeeper?
    private let log = Logger(subsystem: "me.jkdev.RingBar", category: "usage-sync")
    /// Nil while sharing is off.
    private(set) var status: SyncStatus? {
        didSet {
            guard status != oldValue else { return }
            if let status { log.notice("\(status.text, privacy: .public)") }
            onStatus?(status)
        }
    }
    var onStatus: ((SyncStatus?) -> Void)?

    /// Starring a limit or changing a colour must not restart the connection.
    private static func relevant(_ config: RingBarConfig?) -> RingBarConfig? {
        config.map { config in
            var kept = RingBarConfig(rings: config.rings, history: config.history, sync: config.sync)
            kept.insights.scopes = config.insights.scopes
            return kept
        }
    }

    func configure(config: RingBarConfig, home: URL, enabled: Bool) {
        let next = enabled && config.sync != nil ? config : nil
        guard Self.relevant(self.config) != Self.relevant(next) else { return }
        self.config = next
        generation += 1
        let mine = generation
        let previous = startup, oldClient = client, oldHub = hub
        startup?.cancel()
        client = nil; hub = nil; status = nil
        startup = Task { [weak self] in
            await previous?.value
            await oldClient?.stop(); await oldHub?.stop()
            guard !Task.isCancelled, let self, mine == self.generation, let config = next, let settings = config.sync else { return }
            let report: @Sendable (SyncStatus) -> Void = { [weak self] status in
                Task { @MainActor in
                    guard let self, mine == self.generation else { return }
                    self.status = status
                }
            }
            do {
                let store = try HistoryStore(settings: config.history, home: home)
                let key = try UsageFiles.key(at: UsageFiles.keyURL(settings: settings, home: home), create: settings.role == .hub)
                if settings.role == .hub {
                    let hub = UsageHubKeeper(store: store, config: config, key: key, port: UInt16(settings.port))
                    self.hub = hub
                    await hub.start(report: report)
                } else {
                    let client = try UsageSync(store: store, config: config, key: key)
                    self.client = client
                    await client.start(report: report)
                }
            } catch {
                self.status = SyncStatus(.blocked, "Sync can't start. Check the sync section of the config and the sync-key file.")
            }
        }
    }

    func refresh() async {
        await startup?.value
        _ = try? await client?.syncOnce()
    }

    func stop() {
        generation += 1
        startup?.cancel()
        let previous = startup, client = client, hub = hub
        self.client = nil; self.hub = nil
        Task { await previous?.value; await client?.stop(); await hub?.stop() }
    }
}
