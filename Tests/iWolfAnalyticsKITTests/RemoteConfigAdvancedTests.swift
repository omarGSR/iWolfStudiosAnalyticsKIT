import Foundation
import Testing
@testable import iWolfAnalyticsKIT
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite("Remote Config Advanced", .serialized)
struct RemoteConfigAdvancedTests {
    private final class Mock: URLProtocol {
        typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
        private static let lock = NSLock()
        nonisolated(unsafe) private static var handlers: [String: Handler] = [:]
        static func register(_ host: String, _ handler: @escaping Handler) {
            lock.withLock { handlers[host] = handler }
        }
        static func remove(_ host: String) {
            _ = lock.withLock { handlers.removeValue(forKey: host) }
        }
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            do {
                guard let host = request.url?.host,
                      let handler = Self.lock.withLock({ Self.handlers[host] }) else {
                    throw URLError(.badServerResponse)
                }
                let (response, data) = try handler(request)
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch { client?.urlProtocol(self, didFailWithError: error) }
        }
        override func stopLoading() {}
    }

    private final class Fixture: Sendable {
        let host = "rc-\(UUID().uuidString.lowercased()).example.com"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let session: URLSession
        var url: URL { URL(string: "https://\(host)")! }
        init() {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [Mock.self]
            session = URLSession(configuration: config)
        }
        deinit {
            session.invalidateAndCancel()
            Mock.remove(host)
            try? FileManager.default.removeItem(at: directory)
        }
        func respond(_ status: Int, json: String = "", headers: [String: String] = [:]) {
            Mock.register(host) { request in
                (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!, Data(json.utf8))
            }
        }
        func client() -> RemoteConfigAPIClient { RemoteConfigAPIClient(baseURL: url, session: session) }
        func actor() -> iWolfRemoteConfig {
            let session = self.session
            return iWolfRemoteConfig(cacheDirectory: directory, makeClient: { RemoteConfigAPIClient(baseURL: $0, session: session) })
        }
        func configure(_ rc: iWolfRemoteConfig) async throws {
            try await rc.configure(IWRemoteConfigConfiguration(baseURL: url, appKey: "test"))
            await rc.stop()
        }
        func fetch(_ etag: String? = nil) async throws -> RemoteConfigFetchResult {
            try await client().fetch(appKey: "test", installationUUID: "550e8400-e29b-41d4-a716-446655440000", eTag: etag)
        }
    }
    private static let payload = #"{"data":{"version":1,"config":[{"key":"FLAG","type":"boolean","value":true}]}}"#

    @Test func successfulFetchAndHeaders() async throws {
        let f = Fixture()
        Mock.register(f.host) { request in
            #expect(request.httpMethod == "GET")
            #expect(request.url?.path == "/api/v1/remote-config")
            #expect(request.value(forHTTPHeaderField: "X-App-Key") == "test")
            #expect(request.value(forHTTPHeaderField: "X-Installation-UUID") == "550e8400-e29b-41d4-a716-446655440000")
            #expect(request.value(forHTTPHeaderField: "If-None-Match") == "old")
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["ETag": "new"])!, Data(Self.payload.utf8))
        }
        guard case .updated(let snapshot) = try await f.fetch("old") else { Issue.record("Expected snapshot"); return }
        #expect(snapshot.version == 1)
        #expect(snapshot.eTag == "new")
        #expect(snapshot.values["FLAG"] == .boolean(true))
    }

    @Test func notModified() async throws {
        let f = Fixture()
        f.respond(304)
        guard case .notModified = try await f.fetch("old") else { Issue.record("Expected 304"); return }
        await #expect(throws: IWRemoteConfigError.invalidResponse) { try await f.fetch() }
    }

    @Test func rateLimited() async {
        let f = Fixture()
        f.respond(429, headers: ["Retry-After": "120"])
        await #expect(throws: IWRemoteConfigError.rateLimited(retryAfter: 120)) { try await f.fetch() }
    }

    @Test func serverError() async {
        let f = Fixture()
        f.respond(500)
        await #expect(throws: IWRemoteConfigError.serverError(statusCode: 500)) { try await f.fetch() }
    }

    @Test func invalidSnapshot() async {
        let f = Fixture()
        f.respond(200, json: "{}")
        await #expect(throws: IWRemoteConfigError.invalidSnapshot) { try await f.fetch() }
    }

    @Test func cachedValueSurvivesServerError() async throws {
        let f = Fixture()
        let storage = try RemoteConfigStorage(baseURL: f.url, appKey: "test", directoryURL: f.directory)
        try storage.save(RemoteConfigSnapshot(version: 1, eTag: "old", values: ["FLAG": .boolean(true)], fetchedAt: Date()))
        f.respond(500)
        let rc = f.actor()
        try await f.configure(rc)
        await #expect(throws: IWRemoteConfigError.serverError(statusCode: 500)) { try await rc.fetch() }
        #expect(await rc.value(for: IWRemoteConfigKey(name: "FLAG", defaultValue: false)))
        await rc.stop()
    }

    @Test func observerReplayAndDeletion() async throws {
        let f = Fixture()
        f.respond(200, json: Self.payload, headers: ["ETag": "one"])
        let rc = f.actor()
        try await f.configure(rc)
        try await rc.fetch()
        let stream = await rc.observeChanges()
        var iterator = stream.makeAsyncIterator()
        let replay = await iterator.next()
        #expect(replay?.updated == Set(["FLAG"]))
        f.respond(200, json: #"{"data":{"version":2,"config":[]}}"#)
        try await rc.fetch()
        let deletion = await iterator.next()
        #expect(deletion?.deleted == Set(["FLAG"]))
        #expect(!(await rc.value(for: IWRemoteConfigKey(name: "FLAG", defaultValue: false))))
        await rc.stop()
    }

    @Test func persistenceRetriedAfter304() async throws {
        let f = Fixture()
        f.respond(200, json: Self.payload, headers: ["ETag": "one"])
        let rc = f.actor()
        try await f.configure(rc)
        try await rc.fetch()
        // Replace the cache directory with a file to force an atomic write failure.
        try FileManager.default.removeItem(at: f.directory)
        try Data().write(to: f.directory)
        f.respond(200, json: #"{"data":{"version":2,"config":[]}}"#, headers: ["ETag": "two"])
        await #expect(throws: (any Error).self) { try await rc.fetch() }
        try FileManager.default.removeItem(at: f.directory)
        let storage = try RemoteConfigStorage(baseURL: f.url, appKey: "test", directoryURL: f.directory)
        f.respond(304)
        try await rc.fetch()
        #expect(try storage.load()?.version == 2)
        await rc.stop()
    }
    @Test func snapshotBeforeConfiguration() async {
        let f = Fixture()
        let rc = f.actor()
        let snapshot = await rc.currentSnapshot()
        #expect(snapshot.version == 0)
        #expect(snapshot.value(for: IWRemoteConfigKey(name: "FLAG", defaultValue: true)))
    }

    @Test func snapshotFromCache() async throws {
        let f = Fixture()
        let storage = try RemoteConfigStorage(baseURL: f.url, appKey: "test", directoryURL: f.directory)
        try storage.save(RemoteConfigSnapshot(version: 3, eTag: "cached", values: ["FLAG": .boolean(true)], fetchedAt: Date()))
        f.respond(304)
        let rc = f.actor()
        try await f.configure(rc)
        try await rc.fetch()
        let snapshot = await rc.currentSnapshot()
        #expect(snapshot.version == 3)
        #expect(snapshot.value(for: IWRemoteConfigKey(name: "FLAG", defaultValue: false)))
    }

    @Test func snapshotsRemainImmutableAcrossVersions() async throws {
        let f = Fixture()
        let flag = IWRemoteConfigKey(name: "FLAG", defaultValue: false)
        let count = IWRemoteConfigKey(name: "COUNT", defaultValue: 0)
        f.respond(200, json: #"{"data":{"version":1,"config":[{"key":"FLAG","type":"boolean","value":true},{"key":"COUNT","type":"integer","value":10}]}}"#, headers: ["ETag": "one"])
        let rc = f.actor()
        try await f.configure(rc)
        try await rc.fetch()
        let first = await rc.currentSnapshot()
        f.respond(200, json: #"{"data":{"version":2,"config":[{"key":"FLAG","type":"boolean","value":false},{"key":"COUNT","type":"integer","value":20}]}}"#, headers: ["ETag": "two"])
        try await rc.fetch()
        let second = await rc.currentSnapshot()
        #expect(first.version == 1)
        #expect(first.value(for: flag))
        #expect(first.value(for: count) == 10)
        #expect(second.version == 2)
        #expect(!second.value(for: flag))
        #expect(second.value(for: count) == 20)
        f.respond(200, json: #"{"data":{"version":3,"config":[]}}"#)
        try await rc.fetch()
        let third = await rc.currentSnapshot()
        #expect(third.version == 3)
        #expect(third.value(for: count) == 0)
        #expect(first.value(for: count) == 10)
        #expect(second.value(for: count) == 20)
    }

    @Test func snapshotAndActorGettersAgree() async throws {
        let f = Fixture()
        f.respond(200, json: #"{"data":{"version":1,"config":[{"key":"FLAG","type":"boolean","value":true},{"key":"SETTINGS","type":"json","value":{"limit":8}}]}}"#)
        let rc = f.actor()
        try await f.configure(rc)
        try await rc.fetch()
        let snapshot = await rc.currentSnapshot()
        let flag = IWRemoteConfigKey(name: "FLAG", defaultValue: false)
        let missing = IWRemoteConfigKey(name: "MISSING", defaultValue: 3)
        let settings = IWRemoteConfigKey(name: "SETTINGS", defaultValue: ["limit": 0])
        #expect(snapshot.value(for: flag))
        #expect(snapshot.decodeJSON(for: settings) == ["limit": 8])
        #expect(await rc.value(for: flag) == snapshot.value(for: flag))
        #expect(await rc.value(for: missing) == snapshot.value(for: missing))
        #expect(await rc.decodeJSON(for: settings) == snapshot.decodeJSON(for: settings))
    }
}
