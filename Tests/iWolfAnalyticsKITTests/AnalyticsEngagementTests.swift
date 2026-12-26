import Foundation
import Testing
@testable import iWolfAnalyticsKIT

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Deterministic clock: no real-time sleeps or HTTP requests in these tests.
private final class EngagementTestClock: @unchecked Sendable {

    private let lock = NSLock()
    private var milliseconds: Int64 = 0

    func advance(milliseconds: Int64) {
        lock.withLock {
            self.milliseconds += milliseconds
        }
    }

    private func now() -> Int64 {
        lock.withLock { milliseconds }
    }

    func makeTracker() -> AnalyticsEngagementTracker {
        AnalyticsEngagementTracker(startMeasurement: { [self] in
            let start = now()
            return { [self] in (now() - start) / 1000 }
        })
    }
}

/// Safety net: no integration test can send an HTTP request to a real server.
private final class EngagementOfflineURLProtocol: URLProtocol {

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }

    override func stopLoading() {}
}

@Suite("Analytics Engagement", .serialized)
struct AnalyticsEngagementTests {

    @Test("Engagement defaults match the platform policy")
    func defaultConfiguration() {
        #if os(macOS)
        #expect(!AnalyticsConfiguration().isEngagementTrackingEnabled)
        #expect(!AnalyticsConfiguration(isEngagementTrackingEnabled: true).isEngagementTrackingEnabled)
        #else
        #expect(AnalyticsConfiguration().isEngagementTrackingEnabled)
        #expect(AnalyticsConfiguration(isEngagementTrackingEnabled: true).isEngagementTrackingEnabled)
        #endif
        #expect(!AnalyticsConfiguration(isEngagementTrackingEnabled: false).isEngagementTrackingEnabled)
    }

    @Test("Stopping without activation does not produce a duration")
    func inactiveTracker() {
        let clock = EngagementTestClock()
        var tracker = clock.makeTracker()

        #expect(tracker.stop() == nil)
    }

    @Test("Repeated activation keeps the original start")
    func repeatedActivation() {
        let clock = EngagementTestClock()
        var tracker = clock.makeTracker()

        tracker.start()
        clock.advance(milliseconds: 2000)
        tracker.start()
        clock.advance(milliseconds: 1750)

        #expect(tracker.stop() == 3)
        #expect(tracker.stop() == nil)
    }

    @Test("Subsecond and zero-length intervals are discarded and reset")
    func shortIntervals() {
        let clock = EngagementTestClock()
        var tracker = clock.makeTracker()

        tracker.start()
        #expect(tracker.stop() == nil)

        tracker.start()
        clock.advance(milliseconds: 999)
        #expect(tracker.stop() == nil)
        #expect(tracker.stop() == nil)

        tracker.start()
        clock.advance(milliseconds: 1000)
        #expect(tracker.stop() == 1)
    }

    @Test("Inactive time is excluded from subsequent intervals")
    func separateIntervals() {
        let clock = EngagementTestClock()
        var tracker = clock.makeTracker()

        tracker.start()
        clock.advance(milliseconds: 2500)
        #expect(tracker.stop() == 2)

        clock.advance(milliseconds: 60_000)
        tracker.start()
        clock.advance(milliseconds: 4000)
        #expect(tracker.stop() == 4)
    }

    @Test("The real monotonic tracker can start and stop")
    func realClock() {
        var tracker = AnalyticsEngagementTracker()
        tracker.start()
        _ = tracker.stop()
        #expect(tracker.stop() == nil)
    }

    // MARK: - SDK integration

    private struct Context {
        let directory: URL
        let queue: AnalyticsEventQueue
        let clock: EngagementTestClock
        let sdk: iWolfAnalyticsKIT
        let session: URLSession

        func cleanup() {
            session.invalidateAndCancel()
            try? FileManager.default.removeItem(at: directory)
        }

        func engagementEvents() async -> [AnalyticsEvent] {
            await queue.peek(limit: 100)
                .map(\.event)
                .filter { $0.eventName == "app_engagement" }
        }
    }

    private func makeContext(enabled: Bool, configure: Bool = true) async throws -> Context {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let queue = try AnalyticsEventQueue(directoryURL: directory)
        let clock = EngagementTestClock()

        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [EngagementOfflineURLProtocol.self]
        let session = URLSession(configuration: sessionConfiguration)
        let baseURL = URL(string: "https://example.invalid")!
        let sdk = iWolfAnalyticsKIT(
            queue: queue,
            apiClient: AnalyticsAPIClient(baseURL: baseURL, session: session),
            engagementTracker: clock.makeTracker()
        )
        let context = Context(directory: directory, queue: queue, clock: clock, sdk: sdk, session: session)

        if configure {
            do {
                try await sdk.configure(AnalyticsConfiguration(
                    baseURL: baseURL,
                    appKey: "test.engagement",
                    isEngagementTrackingEnabled: enabled
                ))

                // Inspect persistence deterministically without automatic sync.
                await sdk.stopAutomaticSync()
            } catch {
                context.cleanup()
                throw error
            }
        }

        return context
    }

    @Test("Unconfigured lifecycle notifications are harmless")
    func unconfigured() async throws {
        let context = try await makeContext(enabled: true, configure: false)
        defer { context.cleanup() }

        await context.sdk.applicationDidBecomeActive()
        context.clock.advance(milliseconds: 5000)
        try await context.sdk.applicationWillResignActive()

        #expect(await context.queue.count() == 0)
    }

    @Test("Disabled engagement creates no tracking events")
    func disabled() async throws {
        let context = try await makeContext(enabled: false)
        defer { context.cleanup() }

        await context.sdk.applicationDidBecomeActive()
        context.clock.advance(milliseconds: 5000)
        try await context.sdk.applicationWillResignActive()

        #expect(await context.engagementEvents().isEmpty)
    }

    // The production SDK intentionally disables engagement on macOS, even
    // when the consumer requests it. Keep the positive integration tests on iOS.
    #if os(iOS)
    @Test("The first tracked interval persists an event without a session UUID")
    func firstIntervalPersistence() async throws {
        let context = try await makeContext(enabled: true)
        defer { context.cleanup() }

        await context.sdk.applicationDidBecomeActive()
        context.clock.advance(milliseconds: 125999)
        #expect(await context.engagementEvents().isEmpty)
        try await context.sdk.applicationWillResignActive()

        let events = await context.engagementEvents()
        #expect(events.count == 1)
        let event = try #require(events.first)
        #expect(event.metadata == ["duration_seconds": "125"])
        #expect(event.sessionUUID == nil)

        let restored = try AnalyticsEventQueue(directoryURL: context.directory)
        let restoredEvents = await restored.peek(limit: 100)
        let restoredEvent = try #require(restoredEvents.first { $0.event.eventName == "app_engagement" })
        #expect(restoredEvent.event.id == event.id)
        #expect(restoredEvent.event.metadata == event.metadata)
    }

    @Test("Duplicate or concurrent resign notifications persist only one event")
    func duplicateResign() async throws {
        let context = try await makeContext(enabled: true)
        defer { context.cleanup() }

        await context.sdk.applicationDidBecomeActive()
        context.clock.advance(milliseconds: 3000)
        await context.sdk.applicationDidBecomeActive()
        context.clock.advance(milliseconds: 2000)

        async let first: Void = context.sdk.applicationWillResignActive()
        async let second: Void = context.sdk.applicationWillResignActive()
        try await first
        try await second
        try await context.sdk.applicationWillResignActive()

        let events = await context.engagementEvents()
        #expect(events.count == 1)
        #expect(events.first?.metadata == ["duration_seconds": "5"])
    }

    @Test("Two active intervals produce unique events and exclude background time")
    func multipleIntervals() async throws {
        let context = try await makeContext(enabled: true)
        defer { context.cleanup() }

        try await context.sdk.applicationWillResignActive()

        await context.sdk.applicationDidBecomeActive()
        context.clock.advance(milliseconds: 2300)
        try await context.sdk.applicationWillResignActive()

        context.clock.advance(milliseconds: 45_000)

        await context.sdk.applicationDidBecomeActive()
        context.clock.advance(milliseconds: 500)
        try await context.sdk.applicationWillResignActive()

        await context.sdk.applicationDidBecomeActive()
        context.clock.advance(milliseconds: 9000)
        try await context.sdk.applicationWillResignActive()

        let events = await context.engagementEvents()
        #expect(events.compactMap { $0.metadata?["duration_seconds"] } == ["2", "9"])
        #expect(Set(events.map(\.id)).count == 2)
    }
    #elseif os(macOS)
    @Test("macOS does not emit engagement even when requested")
    func macOSEngagementDisabled() async throws {
        let context = try await makeContext(enabled: true)
        defer { context.cleanup() }

        await context.sdk.applicationDidBecomeActive()
        context.clock.advance(milliseconds: 5000)
        try await context.sdk.applicationWillResignActive()

        #expect(await context.engagementEvents().isEmpty)
    }
    #endif
}
