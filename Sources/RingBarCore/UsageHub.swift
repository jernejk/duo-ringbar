import Foundation
import Network

/// The queue owns listener and connection lifetimes. History work stays on its SQLite actor.
public final class UsageHub: @unchecked Sendable {
    private let queue = DispatchQueue(label: "me.jkdev.RingBar.usage-hub")
    private let listener: NWListener
    private let store: HistoryStore
    private let config: RingBarConfig
    private let key: Data
    private var connections: [UUID: UsageHubConnection] = [:]
    private var startWaiter: CheckedContinuation<UInt16, Error>?
    private var started = false
    private var stopped = false
    private var ended = false
    private var endWaiters: [CheckedContinuation<Void, Never>] = []
    private let timeout: TimeInterval

    public init(store: HistoryStore, config: RingBarConfig, key: Data, port: UInt16 = 8474,
                host: String = "127.0.0.1", timeout: TimeInterval = 15) throws {
        guard host == "127.0.0.1" else { throw UsageSyncError.invalid("hub may bind only 127.0.0.1") }
        guard UsageFiles.validKey(key) else { throw UsageSyncError.invalid("invalid hub key") }
        self.store = store; self.config = config; self.key = key; self.timeout = min(15, max(0.05, timeout))
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        listener = try NWListener(using: parameters)
    }

    public func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard !started, !stopped else { continuation.resume(throwing: UsageSyncError.invalid("hub already started or stopped")); return }
                started = true
                startWaiter = continuation
                listener.stateUpdateHandler = { [weak self] state in self?.listenerState(state) }
                listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
                listener.start(queue: queue)
            }
        }
    }

    public func stop() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                stopped = true
                listener.cancel()
                for connection in Array(connections.values) { connection.close() }
                connections.removeAll()
                startWaiter?.resume(throwing: CancellationError()); startWaiter = nil
                continuation.resume()
            }
        }
    }

    /// Returns once a started listener has ended, whether it failed or was stopped.
    public func finished() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                if ended { continuation.resume() } else { endWaiters.append(continuation) }
            }
        }
    }

    private func listenerState(_ state: NWListener.State) {
        switch state {
        case .ready:
            if let port = listener.port?.rawValue { startWaiter?.resume(returning: port); startWaiter = nil }
        case .failed(let error):
            startWaiter?.resume(throwing: error); startWaiter = nil
            listener.cancel()
        case .cancelled:
            startWaiter?.resume(throwing: CancellationError()); startWaiter = nil
            ended = true
            for waiter in endWaiters { waiter.resume() }
            endWaiters.removeAll()
        default: break
        }
    }

    private func accept(_ connection: NWConnection) {
        guard !stopped, connections.count < 16 else { connection.cancel(); return }
        let id = UUID()
        let client = UsageHubConnection(connection: connection, queue: queue, timeout: timeout,
            handler: { [weak self] request in
                guard let self else { return UsageHTTPResponse(status: 503) }
                return await self.respond(request)
            }, finished: { [weak self] in self?.connections.removeValue(forKey: id) })
        connections[id] = client
        client.start()
    }

    private func respond(_ request: UsageHTTPRequest) async -> UsageHTTPResponse {
        guard UsageFiles.keyMatches(request.key, expected: key) else {
            try? await Task.sleep(for: .seconds(1))
            return UsageHTTPResponse(status: 401)
        }
        do {
            if request.method == "GET", request.target == "/v1/health" {
                // The id tells a client when the hub started over with an empty database.
                let machine = try await store.localMachine(name: config.sync?.name ?? "This Mac")
                return UsageHTTPResponse(status: 200, body: Data("{\"ok\":true,\"id\":\"\(machine.id)\"}".utf8))
            }
            if request.method == "POST", request.target == "/v1/usage" {
                let bundle = try UsageBundle.decode(request.body)
                let result = try await store.importUsage(bundle, config: config)
                return UsageHTTPResponse(status: 200, body: try UsageBundle.encoder().encode(result))
            }
            if request.method == "GET", request.target.hasPrefix("/v1/usage?") {
                guard let components = URLComponents(string: request.target), components.path == "/v1/usage",
                      let items = components.queryItems, items.count == 2,
                      Set(items.map(\.name)) == Set(["since", "machine"]),
                      let raw = items.first(where: { $0.name == "since" })?.value,
                      !raw.isEmpty, raw.utf8.allSatisfy({ (48...57).contains($0) }), let since = Int64(raw),
                      let machine = items.first(where: { $0.name == "machine" })?.value,
                      UsageBundle.identifier(machine) else { return UsageHTTPResponse(status: 400) }
                try await store.refreshSyncHistory(name: config.sync?.name ?? "This Mac")
                let page = try await store.usageChanges(since: since, excluding: machine)
                return UsageHTTPResponse(status: 200, body: try UsageBundle.encoder().encode(page))
            }
            return UsageHTTPResponse(status: 404)
        } catch is DecodingError {
            return UsageHTTPResponse(status: 400)
        } catch is UsageSyncError {
            return UsageHTTPResponse(status: 400)
        } catch {
            return UsageHTTPResponse(status: 500)
        }
    }
}

private final class UsageHubConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let timeout: TimeInterval
    private let handler: @Sendable (UsageHTTPRequest) async -> UsageHTTPResponse
    private let finished: @Sendable () -> Void
    private var parser = UsageHTTPParser()
    private var timer: DispatchWorkItem?
    private var task: Task<Void, Never>?
    private var closed = false
    private var responding = false

    init(connection: NWConnection, queue: DispatchQueue, timeout: TimeInterval,
         handler: @escaping @Sendable (UsageHTTPRequest) async -> UsageHTTPResponse, finished: @escaping @Sendable () -> Void) {
        self.connection = connection; self.queue = queue; self.timeout = timeout; self.handler = handler; self.finished = finished
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.close() }
            if case .cancelled = state { self?.close() }
        }
        connection.start(queue: queue)
        let deadline = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.responding { self.close() } else { self.send(UsageHTTPResponse(status: 408)) }
        }
        timer = deadline
        // A total request deadline also bounds slow clients that send one byte per idle interval.
        queue.asyncAfter(deadline: .now() + timeout, execute: deadline)
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, complete, error in
            guard let self, !self.closed, !self.responding else { return }
            do {
                if let request = try self.parser.append(data ?? Data()) {
                    self.responding = true
                    self.task = Task { [weak self, handler = self.handler] in
                        let response = await handler(request)
                        guard !Task.isCancelled else { return }
                        self?.queue.async { [weak self] in self?.send(response) }
                    }
                } else if complete || error != nil { self.send(UsageHTTPResponse(status: 400)) }
                else { self.receive() }
            } catch UsageHTTPParse.status(let status) { self.send(UsageHTTPResponse(status: status)) }
            catch { self.send(UsageHTTPResponse(status: 400)) }
        }
    }

    private func send(_ response: UsageHTTPResponse) {
        guard !closed else { return }
        responding = true
        connection.send(content: response.data, completion: .contentProcessed { [weak self] _ in self?.close() })
    }

    func close() {
        guard !closed else { return }
        closed = true
        timer?.cancel(); task?.cancel(); connection.cancel(); finished()
    }
}
