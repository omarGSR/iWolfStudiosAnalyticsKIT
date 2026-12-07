import Foundation
import Testing
@testable import iWolfAnalyticsKIT
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite("Remote Config Concurrency", .serialized)
struct RemoteConfigConcurrencyTests {
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private let semaphore = DispatchSemaphore(value: 0)
        private var count = 0
        private var opened = false
        let status: Int
        init(status: Int = 200) { self.status = status }
        var requests: Int { lock.withLock { count } }
        func wait() -> Bool {
            let shouldWait = lock.withLock {
                count += 1
                return !opened
            }
            return !shouldWait || semaphore.wait(timeout: .now() + 10) == .success
        }
        func release() {
            let waiting = lock.withLock {
                opened = true
                return count
            }
            for _ in 0..<waiting { semaphore.signal() }
        }
    }

    private final class Mock: URLProtocol {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var gates: [String: Gate] = [:]
        static func register(_ gate: Gate, host: String) {
            lock.withLock { gates[host] = gate }
        }
        static func remove(_ host: String) {
            _ = lock.withLock { gates.removeValue(forKey: host) }
        }
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            guard let url = request.url, let host = url.host,
                  let gate = Self.lock.withLock({ Self.gates[host] }), gate.wait() else {
                client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
                return
            }
            let response = HTTPURLResponse(url: url, statusCode: gate.status, httpVersion: nil,
                                           headerFields: ["ETag": "one", "Retry-After": "120"])!
            let body = gate.status == 200 ? #"{"data":{"version":1,"config":[{"key":"FLAG","type":"boolean","value":true}]}}"# : "{}"
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private final class Fixture: Sendable {
        let host = "rc-concurrency-\(UUID().uuidString.lowercased()).example.com"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let session: URLSession
        let gate: Gate
        var url: URL { URL(string: "https://\(host)")! }
        init(status: Int = 200) {
            gate = Gate(status: status)
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [Mock.self]
            session = URLSession(configuration: config)
            Mock.register(gate, host: host)
        }
        deinit {
            gate.release()
            session.invalidateAndCancel()
            Mock.remove(host)
            try? FileManager.default.removeItem(at: directory)
        }
        func actor() -> iWolfRemoteConfig {
            let session = self.session
            return iWolfRemoteConfig(cacheDirectory: directory, makeClient: { RemoteConfigAPIClient(baseURL: $0, session: session) })
        }
        func configure(_ rc: iWolfRemoteConfig) async throws {
            try await rc.configure(IWRemoteConfigConfiguration(baseURL: url, appKey: "test"))
        }
    }

    private func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
        for _ in 0..<300 {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return false
    }

    @Test(arguments: [200, 500, 429])
    func concurrentFetchesShareResult(status: Int) async throws {
        let f = Fixture(status: status)
        let rc = f.actor()
        try await f.configure(rc)
        // The initial automatic fetch is held until all manual callers join it.
        let started = await eventually { f.gate.requests == 1 }
        #expect(started)
        let callers = (0..<20).map { _ in
            Task { () -> IWRemoteConfigError? in
                do { try await rc.fetch(); return nil }
                catch let error as IWRemoteConfigError { return error }
                catch { Issue.record("Unexpected error: \(error)"); return .invalidResponse }
            }
        }
        let joined = await eventually { await rc.joinedFetchCount == 20 }
        #expect(joined)
        #expect(!(await rc.value(for: IWRemoteConfigKey(name: "FLAG", defaultValue: false))))
        f.gate.release()
        for caller in callers {
            let result = await caller.value
            switch status {
            case 200: #expect(result == nil)
            case 500: #expect(result == .serverError(statusCode: 500))
            default: #expect(result == .rateLimited(retryAfter: 120))
            }
        }
        #expect(f.gate.requests == 1)
        if status == 200 {
            #expect(await rc.value(for: IWRemoteConfigKey(name: "FLAG", defaultValue: false)))
        }
        if status == 429 {
            do { try await rc.fetch(); Issue.record("Expected rate limit") }
            catch let error as IWRemoteConfigError {
                guard case .rateLimited(let remaining) = error else { Issue.record("Unexpected error: \(error)"); await rc.stop(); return }
                #expect((remaining ?? 0) > 0)
            }
            #expect(f.gate.requests == 1)
        }
        await rc.stop()
    }

    @Test func stopDuringInitialFetchAndRestart() async throws {
        let f = Fixture()
        let rc = f.actor()
        try await f.configure(rc)
        #expect(await eventually { f.gate.requests == 1 })
        await rc.start() // Must not start a second request.
        await rc.stop()
        let manual = Task { try await rc.fetch() }
        #expect(await eventually { await rc.joinedFetchCount == 1 })
        f.gate.release()
        try await manual.value
        #expect(!(await rc.isAutomaticSyncRunning))
        #expect(f.gate.requests == 1)
        await rc.start()
        #expect(await rc.isAutomaticSyncRunning)
        #expect(f.gate.requests == 2)
        await rc.start()
        #expect(f.gate.requests == 2)
        await rc.stop()
        #expect(!(await rc.isAutomaticSyncRunning))
    }

    @Test func multipleObserversAndCancellation() async throws {
        let f = Fixture()
        let rc = f.actor()
        let first = await rc.observeChanges()
        let second = await rc.observeChanges()
        let cancelled = await rc.observeChanges()
        let consumer = Task { for await _ in cancelled {} }
        consumer.cancel()
        await consumer.value
        #expect(await eventually { await rc.observerCount == 2 })
        try await f.configure(rc)
        #expect(await eventually { f.gate.requests == 1 })
        let manual = Task { try await rc.fetch() }
        #expect(await eventually { await rc.joinedFetchCount == 1 })
        f.gate.release()
        try await manual.value
        // Cancel bounded readers if a notification is missing.
        let a = Task { var iterator = first.makeAsyncIterator(); return await iterator.next() }
        let b = Task { var iterator = second.makeAsyncIterator(); return await iterator.next() }
        let timeout = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled { a.cancel(); b.cancel() }
        }
        let firstChange = await a.value
        let secondChange = await b.value
        timeout.cancel()
        #expect(firstChange?.updated == Set(["FLAG"]))
        #expect(secondChange == firstChange)
        await rc.stop()
    }
}
