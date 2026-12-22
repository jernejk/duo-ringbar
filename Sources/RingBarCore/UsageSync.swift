import Foundation

/// Push only this machine's snapshots; pull pages preserve each originating machine.
public actor UsageSync {
    private let store: HistoryStore
    private let config: RingBarConfig
    private let settings: SyncSettings
    private let key: Data
    private let base: URL
    private var worker: Task<Void, Never>?
    private var inFlight: Task<UsageImportResult, Error>?
    public private(set) var status: SyncStatus?
    private var report: (@Sendable (SyncStatus) -> Void)?
    public private(set) var retryDelay: TimeInterval = 300

    public init(store: HistoryStore, config: RingBarConfig, key: Data) throws {
        guard let settings = config.sync, settings.role == .client,
              let text = settings.url, SyncSettings.validURL(text), let url = URL(string: text),
              UsageFiles.validKey(key) else { throw UsageSyncError.invalid("client sync is not configured") }
        self.store = store; self.config = config; self.settings = settings; self.key = key; base = url
    }

    /// `report` hears about every attempt, whoever asked for it.
    public func start(report: (@Sendable (SyncStatus) -> Void)? = nil) {
        guard worker == nil else { return }
        self.report = report
        worker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                do { _ = try await self.syncOnce() } catch {}
                let delay = await self.retryDelay
                do { try await Task.sleep(for: .seconds(delay), tolerance: .seconds(15)) } catch { return }
            }
        }
    }

    public func stop() async {
        worker?.cancel(); inFlight?.cancel()
        await worker?.value
        _ = try? await inFlight?.value
        worker = nil; inFlight = nil
    }

    public func syncOnce() async throws -> UsageImportResult {
        if let inFlight { return try await inFlight.value }
        let task = Task { try await self.perform() }
        inFlight = task
        defer { inFlight = nil }
        do {
            let result = try await task.value
            retryDelay = 300
            update(.client)
            return result
        } catch {
            retryDelay = min(3600, retryDelay * 2)
            if !(error is CancellationError) { update(.client(error, retry: retryDelay)) }
            throw error
        }
    }

    private func update(_ next: SyncStatus) {
        status = next
        report?(next)
    }

    private func perform() async throws -> UsageImportResult {
        try Task.checkCancellation()
        let now = Date()
        let machine = try await store.localMachine(name: settings.name, now: now)
        let through = try await store.refreshSyncHistory(name: settings.name, now: now)
        let pushKey = "push:" + base.absoluteString
        let pullKey = "pull:" + base.absoluteString
        struct Health: Decodable { var id: String? }
        let hub = try JSONDecoder().decode(Health.self, from: try await request(path: "/v1/health", method: "GET")).id
        let hubKey = "hub:" + base.absoluteString
        if let hub, UsageBundle.identifier(hub), try await store.syncState(hubKey) != hub {
            // A hub with a new database has none of our rows, and its revisions start over.
            try await store.setSyncState(pushKey, value: "0")
            try await store.setSyncState(pullKey, value: "0")
            try await store.setSyncState(hubKey, value: hub)
        }
        var pushed = Int64(try await store.syncState(pushKey) ?? "0") ?? 0
        let limitsSince = pushed == 0 ? now.addingTimeInterval(-35 * 86400) : nil
        var total = UsageImportResult()
        repeat {
            let page = try await store.usageChanges(since: pushed, only: machine.id, through: through, limitsSince: limitsSince)
            for bundle in page.bundles {
                let data = try UsageBundle.encoder().encode(bundle)
                let reply = try await request(path: "/v1/usage", method: "POST", body: data)
                total.add(try UsageBundle.decoder().decode(UsageImportResult.self, from: reply))
            }
            pushed = page.revision
            if !page.more { break }
        } while true
        try await store.setSyncState(pushKey, value: String(through))

        var pulled = Int64(try await store.syncState(pullKey) ?? "0") ?? 0
        repeat {
            try Task.checkCancellation()
            let reply = try await request(path: "/v1/usage?since=\(pulled)&machine=\(machine.id)", method: "GET")
            let page = try UsageBundle.decoder().decode(UsageChanges.self, from: reply)
            guard page.revision >= pulled, !page.more || page.revision > pulled,
                  page.bundles.count <= UsageBundle.batchRows,
                  page.bundles.reduce(0, { $0 + $1.limits.count + $1.tokens.count + $1.rejected }) <= UsageBundle.batchRows else {
                throw UsageSyncError.invalid("invalid hub page")
            }
            for bundle in page.bundles { total.add(try await store.importUsage(bundle, config: config)) }
            pulled = page.revision
            try await store.setSyncState(pullKey, value: String(pulled))
            if !page.more { break }
        } while true
        try await store.setSyncState("lastContact", value: String(Date().timeIntervalSince1970))
        return total
    }

    private func request(path: String, method: String, body: Data? = nil) async throws -> Data {
        guard let url = URL(string: path, relativeTo: base)?.absoluteURL, (body?.count ?? 0) <= UsageBundle.maxBytes else {
            throw UsageSyncError.invalid("request is too large")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = 30
        request.setValue("Bearer " + String(decoding: key, as: UTF8.self), forHTTPHeaderField: "Authorization")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let transport = UsageRequest()
        return try await withTaskCancellationHandler {
            try await transport.run(request)
        } onCancel: { transport.cancel() }
    }
}

/// Bound received bytes before allocating the next chunk, and never forward the bearer key on a redirect.
private final class UsageRequest: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var cancelled = false
    private var continuation: CheckedContinuation<Data, Error>?
    private var bytes = Data()
    private var failure: Error?
    private var session: URLSession?

    func run(_ request: URLRequest) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if cancelled { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
            self.continuation = continuation
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForResource = 60
            config.urlCache = nil
            config.httpCookieStorage = nil
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
            self.session = session
            let task = session.dataTask(with: request)
            self.task = task
            task.resume()
            lock.unlock()
        }
    }

    func cancel() {
        lock.lock(); cancelled = true; let task = task; lock.unlock()
        task?.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse, http.statusCode == 200,
           response.expectedContentLength <= UsageBundle.maxBytes {
            completionHandler(.allow)
        } else {
            failure = UsageSyncError.http((response as? HTTPURLResponse)?.statusCode ?? 0)
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        guard bytes.count + data.count <= UsageBundle.maxBytes else {
            failure = UsageSyncError.invalid("hub response exceeds 8 MB"); dataTask.cancel(); return
        }
        bytes.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = failure ?? error { continuation?.resume(throwing: error) }
        else { continuation?.resume(returning: bytes) }
        continuation = nil
        session.finishTasksAndInvalidate()
        self.session = nil
    }
}
