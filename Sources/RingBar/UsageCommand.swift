import Foundation
import RingBarCore

enum UsageCommand {
    @MainActor static func run(_ options: LaunchOptions) async -> Int32 {
        let loaded = ConfigStore(url: options.configURL, home: options.home).load(createIfMissing: false, lastGood: nil)
        guard !loaded.usingFallback, loaded.errors.isEmpty, loaded.config.history.enabled else {
            BankedCheck.complain("Usage sync needs a valid config with history enabled.")
            return 1
        }
        let config = loaded.config, command = options.usageSync
        do {
            if command.status {
                let reader = ReadOnlyHistory(settings: config.history, home: options.home)
                if config.sync?.role == .client {
                    let contact = try await reader.lastUsageContact().map { $0.formatted(.iso8601) } ?? "never"
                    print("Hub last contact: \(contact)")
                }
                for machine in try await reader.machines(.unified, from: Date(timeIntervalSince1970: 1_704_067_200), to: Date()) {
                    let contact = machine.lastSeen.map { $0.formatted(.iso8601) } ?? "never"
                    print("\(machine.id) · \(machine.name) · \(machine.rows) rows · \(machine.tokens) tokens · last contact \(contact)")
                }
                return 0
            }
            let store = try HistoryStore(settings: config.history, home: options.home)
            if let file = command.exportFile {
                let bundle = try await store.exportUsage(name: config.sync?.name ?? "This Mac", days: command.days)
                try UsageFiles.export(bundle, to: PathGuard.userFileURL(file, home: options.home), force: command.force)
                print("Exported \(bundle.limits.count) limits and \(bundle.tokens.count) token hours.")
            } else if let file = command.importFile {
                let bundle = try UsageFiles.readBundle(at: PathGuard.userFileURL(file, home: options.home))
                show(try await store.importUsage(bundle, config: config))
            } else if let id = command.forgetMachine {
                try await store.removePeer(id)
                print("Removed peer \(id). Stop its uploads on the hub to keep it removed.")
            } else {
                guard let sync = config.sync else { throw UsageSyncError.invalid("no sync section in config") }
                let key = try UsageFiles.key(at: UsageFiles.keyURL(settings: sync, home: options.home), create: command.hub && sync.role == .hub)
                if command.once {
                    let client = try UsageSync(store: store, config: config, key: key)
                    show(try await client.syncOnce())
                } else if command.hub {
                    guard sync.role == .hub else { throw UsageSyncError.invalid("--hub requires sync.role hub") }
                    let hub = try UsageHub(store: store, config: config, key: key, port: UInt16(sync.port))
                    let port = try await hub.start()
                    let collection = HeadlessHistory(config: config, home: options.home)
                    await collection.start()
                    print("Usage hub listening on 127.0.0.1:\(port). Stop with Control-C.")
                    fflush(stdout)
                    let signals = HubSignals()
                    for await _ in signals.stream { break }
                    await collection.stop()
                    await hub.stop()
                }
            }
            return 0
        } catch {
            BankedCheck.complain("\(error)")
            return 1
        }
    }

    private static func show(_ result: UsageImportResult) {
        print("Accepted \(result.accepted.limits) limits and \(result.accepted.tokens) token hours; rejected \(result.rejected) rows.")
    }
}

private final class HubSignals {
    let stream: AsyncStream<Void>
    private let sources: [DispatchSourceSignal]

    init() {
        let pair = AsyncStream<Void>.makeStream()
        stream = pair.stream
        sources = [SIGINT, SIGTERM].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { pair.continuation.yield(()) }
            source.resume()
            return source
        }
    }
    deinit { for source in sources { source.cancel() } }
}
