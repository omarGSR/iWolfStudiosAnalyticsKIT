import Foundation
import Testing
@testable import iWolfAnalyticsKIT

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Explicit gates control suspension points instead of relying on task order.
private actor OperationGate {
    private var entered = false
    private var isOpen = false
    private var waiter: CheckedContinuation<Void, Never>?

    func pause() async {
        entered = true
        guard !isOpen else { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func waitUntilEntered() async -> Bool {
        for _ in 0..<400 {
            if entered { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return entered
    }

    func release() {
        isOpen = true
        waiter?.resume()
        waiter = nil
    }
}

private enum OperationTestError: Error {
    case configuration, persistence
}

private actor RecordingAnalyticsTarget: AnalyticsOperationTarget {
    private let configurationGate: OperationGate?
    private let trackingGate: OperationGate?
    private let firstFlushGate: OperationGate?
    private let failFirstConfiguration: Bool
    private let failingEvent: String?

    private var attempts = 0
    private var flushCount = 0
    private var log: [String] = []
    private var recordedEvents: [AnalyticsEvent] = []

    init(
        configurationGate: OperationGate? = nil,
        trackingGate: OperationGate? = nil,
        firstFlushGate: OperationGate? = nil,
        failFirstConfiguration: Bool = false,
        failingEvent: String? = nil
    ) {
        self.configurationGate = configurationGate
        self.trackingGate = trackingGate
        self.firstFlushGate = firstFlushGate
        self.failFirstConfiguration = failFirstConfiguration
        self.failingEvent = failingEvent
    }

    func configure(_ configuration: AnalyticsConfiguration) async throws {
        attempts += 1
        let first = attempts == 1
        log.append("configure")

        if first {
            await configurationGate?.pause()
            if failFirstConfiguration { throw OperationTestError.configuration }
        }
    }

    func persist(_ event: AnalyticsEvent) async throws {
        if event.eventName == "held" {
            await trackingGate?.pause()
        }
        log.append("event:\(event.eventName)")
        if event.eventName == failingEvent {
            throw OperationTestError.persistence
        }
        recordedEvents.append(event)
    }

    func applicationDidBecomeActive() async {
        log.append("active")
    }

    func applicationWillResignActive() async throws {
        log.append("resign")
    }

    func flush() async throws {
        flushCount += 1
        let first = flushCount == 1
        log.append("flush")
        if first { await firstFlushGate?.pause() }
    }

    func operations() -> [String] { log }
    func events() -> [AnalyticsEvent] { recordedEvents }

    func waitForEvent(_ name: String) async -> Bool {
        for _ in 0..<400 {
            if recordedEvents.contains(where: { $0.eventName == name }) { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return recordedEvents.contains(where: { $0.eventName == name })
    }
}

/// All integration tests use an offline transport, never production.
private final class OrderedClientOfflineURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}

@Suite("Ordered Analytics Client", .serialized)
@MainActor
struct AnalyticsOperationCoordinatorTests {
    private var configuration: AnalyticsConfiguration {
        AnalyticsConfiguration(
            baseURL: URL(string: "https://example.invalid")!,
            appKey: "test.ordered",
            batchSize: 40
        )
    }

    @Test("Unconfigured submits and lifecycle callbacks are harmless")
    func unconfigured() async {
        let target = RecordingAnalyticsTarget()
        let client = IWAnalyticsClient(target: target)

        client.sendEvent("ignored")
        client.applicationDidBecomeActive()
        client.applicationWillResignActive()
        await client.flush()

        #expect(await client.waitForConfiguration() == false)
        #expect(await target.operations().isEmpty)
    }

    @Test("Configuration, lifecycle and events preserve submission order")
    func orderAndMetadata() async throws {
        let gate = OperationGate()
        let target = RecordingAnalyticsTarget(configurationGate: gate)
        let client = IWAnalyticsClient(target: target)
        let session = UUID()

        client.applicationDidBecomeActive(configuration)
        client.configure(configuration)
        let earliest = Date()
        client.sendEvent("session_started", sessionUUID: session, metadata: ["source": "menu_bar"])
        let latest = Date()
        client.sendEvent("session_ended", sessionUUID: session)
        client.applicationWillResignActive()
        client.applicationDidBecomeActive(configuration)

        #expect(await gate.waitUntilEntered())
        #expect(await target.operations() == ["configure"])
        await gate.release()
        await client.flush()

        #expect(await client.waitForConfiguration())
        #expect(await target.operations() == [
            "configure", "active", "event:session_started", "event:session_ended",
            "resign", "active", "flush"
        ])
        let events = await target.events()
        let event = try #require(events.first)
        #expect(event.sessionUUID == session)
        #expect(event.metadata == ["source": "menu_bar"])
        #expect(event.occurredAt >= earliest)
        #expect(event.occurredAt <= latest)
        #expect(Set(events.map(\.id)).count == 2)
    }

    @Test("A failed configuration can retry without resurrecting stale operations")
    func configurationRetry() async {
        let gate = OperationGate()
        let target = RecordingAnalyticsTarget(
            configurationGate: gate,
            failFirstConfiguration: true
        )
        let client = IWAnalyticsClient(target: target)

        client.applicationDidBecomeActive(configuration)
        client.sendEvent("stale")
        #expect(await gate.waitUntilEntered())
        await gate.release()
        #expect(await client.waitForConfiguration() == false)

        client.applicationDidBecomeActive(configuration)
        client.sendEvent("fresh")
        await client.flush()

        #expect(await client.waitForConfiguration())
        #expect(await target.operations() == [
            "configure", "configure", "active", "event:fresh", "flush"
        ])
    }

    @Test("A persistence error does not prevent subsequent operations or flush")
    func persistenceFailure() async {
        let target = RecordingAnalyticsTarget(failingEvent: "failed")
        let client = IWAnalyticsClient(target: target)
        client.configure(configuration)
        client.sendEvent("failed")
        client.sendEvent("next")
        await client.flush()

        #expect(await target.operations() == ["configure", "event:failed", "event:next", "flush"])
        #expect(await target.events().map(\.eventName) == ["next"])
    }

    @Test("Flush waits for pending tracking and the engagement transition")
    func flushWaitsForWrites() async throws {
        let gate = OperationGate()
        let target = RecordingAnalyticsTarget(trackingGate: gate)
        let coordinator = AnalyticsOperationCoordinator(target: target)
        coordinator.configure(configuration)
        coordinator.sendEvent("held")
        coordinator.sendEvent("next")
        coordinator.applicationWillResignActive()

        let operation = try #require(coordinator.makeFlushOperation())
        let flushing = Task { await operation() }
        #expect(await gate.waitUntilEntered())
        #expect(await target.operations() == ["configure"])
        await gate.release()
        await flushing.value

        #expect(await target.operations() == [
            "configure", "event:held", "event:next", "resign", "flush"
        ])
    }

    @Test("Tracking continues while a flush is waiting for HTTP")
    func writesDuringFlush() async throws {
        let gate = OperationGate()
        let target = RecordingAnalyticsTarget(firstFlushGate: gate)
        let client = IWAnalyticsClient(target: target)
        client.configure(configuration)
        client.sendEvent("before")
        let flushing = Task { await client.flush() }
        #expect(await gate.waitUntilEntered())

        client.sendEvent("during")
        #expect(await target.waitForEvent("during"))
        #expect(await target.operations() == [
            "configure", "event:before", "flush", "event:during"
        ])

        await gate.release()
        await flushing.value
    }

    @Test("Cancelling a flush does not cancel already submitted tracking")
    func cancelledFlush() async throws {
        let gate = OperationGate()
        let target = RecordingAnalyticsTarget(trackingGate: gate)
        let coordinator = AnalyticsOperationCoordinator(target: target)
        coordinator.configure(configuration)
        coordinator.sendEvent("held")

        let operation = try #require(coordinator.makeFlushOperation())
        let flushing = Task { await operation() }
        #expect(await gate.waitUntilEntered())
        flushing.cancel()
        await gate.release()
        await flushing.value

        #expect(await target.operations() == ["configure", "event:held"])
        #expect(await target.events().map(\.eventName) == ["held"])
    }

    @Test("Client retains the real core's persisted queue and async API")
    func realCorePersistence() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let queue = try AnalyticsEventQueue(directoryURL: directory)

        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [OrderedClientOfflineURLProtocol.self]
        let session = URLSession(configuration: sessionConfiguration)
        defer {
            session.invalidateAndCancel()
            try? FileManager.default.removeItem(at: directory)
        }

        let sdk = iWolfAnalyticsKIT(
            queue: queue,
            apiClient: AnalyticsAPIClient(baseURL: configuration.baseURL, session: session)
        )
        let client = IWAnalyticsClient(target: sdk)
        client.configure(configuration)
        #expect(await client.waitForConfiguration())
        await sdk.stopAutomaticSync()

        let sessionID = UUID()
        client.sendEvent("ordered", sessionUUID: sessionID, metadata: ["source": "test"])

        // Offline flush must retain the events on disk.
        await client.flush()
        // The original awaited API is still available.
        try await sdk.track("legacy")

        let restored = try AnalyticsEventQueue(directoryURL: directory)
        let events = await restored.peek(limit: 100).map(\.event)
        #expect(events.filter { $0.eventName == "app_open" }.count == 1)
        #expect(events.filter { $0.eventName == "ordered" }.count == 1)
        #expect(events.suffix(2).map(\.eventName) == ["ordered", "legacy"])
        let event = try #require(events.first { $0.eventName == "ordered" })
        #expect(event.sessionUUID == sessionID)
        #expect(event.metadata == ["source": "test"])
    }
}
