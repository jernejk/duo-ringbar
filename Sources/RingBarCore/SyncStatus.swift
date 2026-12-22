import Foundation
import Network

/// How sharing is going, in one line for the Machines panel.
public struct SyncStatus: Equatable, Sendable {
    public enum Kind: Sendable {
        case working
        /// Nobody answers right now; RingBar tries again on its own.
        case waiting
        /// Only the owner can fix this, so the menu shows it too.
        case blocked
    }

    public var kind: Kind
    public var text: String

    public init(_ kind: Kind, _ text: String) {
        self.kind = kind
        self.text = text
    }

    public static let hub = SyncStatus(.working, "This Mac is the hub. Other machines send their usage here.")
    public static let client = SyncStatus(.working, "In sync with the hub.")

    static func hub(_ error: Error, port: UInt16) -> SyncStatus {
        if case NWError.posix(.EADDRINUSE) = error {
            return .init(.blocked, "Port \(port) is taken, so other machines can't reach this Mac. If Tailscale Serve uses the same number, give it another one.")
        }
        return .init(.waiting, "The hub couldn't start listening. RingBar tries again.")
    }

    static func client(_ error: Error, retry: TimeInterval) -> SyncStatus {
        let again = " Next try in \(Int((retry / 60).rounded())) minutes."
        return switch error as? UsageSyncError {
        case .http(401)?: .init(.blocked, "The hub doesn't accept this Mac's key. Copy its sync-key here again.")
        case .http(let status)? where status > 0: .init(.waiting, "The hub answered with an error (HTTP \(status))." + again)
        case .invalid(let reason)?: .init(.waiting, "Sync stopped: \(reason)." + again)
        default: .init(.waiting, "The hub doesn't answer." + again)
        }
    }
}

/// Keeps the hub listening. A port that is taken at launch, or a listener that fails later, is tried again instead of
/// leaving the other machines without a hub until the next restart.
public actor UsageHubKeeper {
    private let make: @Sendable () throws -> UsageHub
    private let port: UInt16
    private let firstDelay: TimeInterval
    private var hub: UsageHub?
    private var worker: Task<Void, Never>?

    public init(store: HistoryStore, config: RingBarConfig, key: Data, port: UInt16, firstDelay: TimeInterval = 5) {
        make = { try UsageHub(store: store, config: config, key: key, port: port) }
        self.port = port
        self.firstDelay = firstDelay
    }

    public func start(report: @escaping @Sendable (SyncStatus) -> Void) {
        guard worker == nil else { return }
        worker = Task { await run(report) }
    }

    public func stop() async {
        worker?.cancel()
        await hub?.stop()
        await worker?.value
        worker = nil
    }

    private func run(_ report: @Sendable (SyncStatus) -> Void) async {
        var delay = firstDelay
        while !Task.isCancelled {
            do {
                let next = try make()
                hub = next
                _ = try await next.start()
                if Task.isCancelled { break }
                report(.hub)
                delay = firstDelay
                await next.finished()
                if !Task.isCancelled { report(.init(.waiting, "The hub stopped listening. RingBar starts it again.")) }
            } catch {
                if Task.isCancelled { break }
                report(.hub(error, port: port))
            }
            hub = nil
            do { try await Task.sleep(for: .seconds(delay)) } catch { break }
            delay = min(300, delay * 2)
        }
        await hub?.stop()
        hub = nil
    }
}
