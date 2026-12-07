import Foundation
import Testing
@testable import iWolfAnalyticsKIT

@Suite("Remote Config")
struct RemoteConfigTests {
    @Test(arguments: [-0.05, 0.0, 0.05])
    func jitter(factor: Double) {
        let delay = RemoteConfigScheduler.resolveDelay(interval: 2400, retryAfter: nil, jitterEnabled: true, randomFactor: factor)
        #expect(abs(delay - 2400 * (1 + factor)) < 0.001)
    }

    @Test func retryAfterTakesPriority() {
        #expect(RemoteConfigScheduler.resolveDelay(interval: 2400, retryAfter: 3000, jitterEnabled: true, randomFactor: -0.05) == 3000)
    }

    @Test func intervalBounds() {
        let minimum = IWRemoteConfigLimits.minFetchInterval
        let maximum = IWRemoteConfigLimits.maxFetchInterval
        #expect(RemoteConfigScheduler.resolveDelay(interval: minimum, retryAfter: nil, jitterEnabled: true, randomFactor: -0.05) == minimum)
        #expect(RemoteConfigScheduler.resolveDelay(interval: maximum, retryAfter: nil, jitterEnabled: true, randomFactor: 0.05) == maximum)
    }

    @Test func changesAndDeletion() {
        let old = RemoteConfigSnapshot(version: 1, eTag: nil, values: ["A": .boolean(true), "B": .integer(2)], fetchedAt: Date())
        let new = RemoteConfigSnapshot(version: 2, eTag: nil, values: ["A": .boolean(false), "C": .string("new")], fetchedAt: Date())
        let changes = new.changes(from: old)
        #expect(changes.updated == Set(["A", "C"]))
        #expect(changes.deleted == Set(["B"]))
        #expect(new.changes(from: new).isEmpty)
    }

    @Test func storageRoundTripAndIsolation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = URL(string: "https://example.com")!
        let storage = try RemoteConfigStorage(baseURL: url, appKey: "a", directoryURL: directory)
        let other = try RemoteConfigStorage(baseURL: url, appKey: "b", directoryURL: directory)
        let snapshot = RemoteConfigSnapshot(version: 1, eTag: "etag", values: ["A": .boolean(true)], fetchedAt: Date())
        try storage.save(snapshot)
        #expect(try storage.load() == snapshot)
        #expect(try other.load() == nil)
        try storage.clear()
        #expect(try storage.load() == nil)
    }

    @Test func schedulerLifecycle() async {
        let scheduler = RemoteConfigScheduler(fetchInterval: 3600)
        await scheduler.start { nil }
        #expect(await scheduler.isRunning)
        await scheduler.reset()
        #expect(await scheduler.isRunning)
        await scheduler.stop()
        await scheduler.reset()
        #expect(!(await scheduler.isRunning))
    }

    @Test func defaultBeforeConfiguration() async {
        let rc = iWolfRemoteConfig()
        let value = await rc.value(for: IWRemoteConfigKey(name: "A", defaultValue: true))
        #expect(value)
        #expect(!(await rc.isConfigured))
    }

    @Test func invalidInteger() {
        let data = Data(#"{"key":"A","type":"integer","value":9007199254740992}"#.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(RemoteConfigParameter.self, from: data) }
    }
}
