import Foundation
import os
import RingBarCore

@MainActor final class AppUsageSharing {
    private var config: RingBarConfig?
    private var generation = 0
    private var startup: Task<Void, Never>?
    private var client: UsageSync?
    private var hub: UsageHub?
    private let log = Logger(subsystem: "me.jkdev.RingBar", category: "usage-sync")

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
        client = nil; hub = nil
        startup = Task { [weak self] in
            await previous?.value
            await oldClient?.stop(); await oldHub?.stop()
            guard !Task.isCancelled, let self, mine == self.generation, let config = next, let settings = config.sync else { return }
            do {
                let store = try HistoryStore(settings: config.history, home: home)
                let key = try UsageFiles.key(at: UsageFiles.keyURL(settings: settings, home: home), create: settings.role == .hub)
                if settings.role == .hub {
                    let hub = try UsageHub(store: store, config: config, key: key, port: UInt16(settings.port))
                    _ = try await hub.start()
                    guard !Task.isCancelled, mine == self.generation else { await hub.stop(); return }
                    self.hub = hub
                } else {
                    let client = try UsageSync(store: store, config: config, key: key)
                    self.client = client
                    await client.start()
                }
            } catch {
                self.log.notice("Usage sync did not start; check the sync config, key file and loopback port.")
            }
        }
    }

    func refresh() async {
        await startup?.value
        guard let client else { return }
        do { _ = try await client.syncOnce() }
        catch { log.notice("Usage hub unavailable; the client will retry with backoff.") }
    }

    func stop() {
        generation += 1
        startup?.cancel()
        let previous = startup, client = client, hub = hub
        self.client = nil; self.hub = nil
        Task { await previous?.value; await client?.stop(); await hub?.stop() }
    }
}
