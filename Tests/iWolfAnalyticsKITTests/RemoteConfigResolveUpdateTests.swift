import Foundation
import Testing
@testable import iWolfAnalyticsKIT
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite("Remote Config Resolve Update", .serialized)
struct RemoteConfigResolveUpdateTests {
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

    private enum Key: String, CaseIterable, Sendable {
        case flag = "FLAG"
        case count = "COUNT"
    }

    private let flag = IWRemoteConfigKey(name: "FLAG", defaultValue: false)
    private let count = IWRemoteConfigKey(name: "COUNT", defaultValue: 0)

    private func configured(_ f: Fixture) async throws -> iWolfRemoteConfig {
        let storage = try RemoteConfigStorage(baseURL: f.url, appKey: "test", directoryURL: f.directory)
        try storage.save(RemoteConfigSnapshot(version: 3, eTag: "three", values: ["FLAG": .boolean(true), "COUNT": .integer(10)], fetchedAt: Date()))
        f.respond(304)
        let rc = f.actor()
        try await f.configure(rc)
        try await rc.fetch()
        return rc
    }

    private func changes(previous: Int = 2, version: Int = 3, updated: Set<String> = [], deleted: Set<String> = []) -> IWRemoteConfigChanges {
        IWRemoteConfigChanges(previousVersion: previous, version: version, updated: updated, deleted: deleted)
    }

    @Test func initialResolution() async throws {
        let f = Fixture()
        let rc = try await configured(f)
        let result = try #require(await rc.resolveUpdate(keys: Key.allCases, changes: changes(updated: ["FLAG"]), lastAppliedVersion: nil))
        #expect(result.keys == Key.allCases)
        #expect(result.snapshot.version == 3)
    }

    @Test func sameVersionReturnsNil() async throws {
        let f = Fixture()
        let rc = try await configured(f)
        let result = await rc.resolveUpdate(keys: Key.allCases, changes: changes(updated: ["FLAG"]), lastAppliedVersion: 3)
        #expect(result == nil)
    }

    @Test func missingChangesReturnsAllKeys() async throws {
        let f = Fixture()
        let rc = try await configured(f)
        let result = try #require(await rc.resolveUpdate(keys: Key.allCases, changes: nil, lastAppliedVersion: 2))
        #expect(result.keys == Key.allCases)
    }

    @Test func matchingVersionsReturnAffectedKeys() async throws {
        let f = Fixture()
        let rc = try await configured(f)
        let result = try #require(await rc.resolveUpdate(keys: Key.allCases, changes: changes(updated: ["COUNT", "UNKNOWN"]), lastAppliedVersion: 2))
        #expect(result.keys == [.count])
        #expect(result.snapshot.value(for: count) == 10)
    }

    @Test func unknownKeysReturnNil() async throws {
        let f = Fixture()
        let rc = try await configured(f)
        let result = await rc.resolveUpdate(keys: Key.allCases, changes: changes(updated: ["UNKNOWN"]), lastAppliedVersion: 2)
        #expect(result == nil)
    }

    @Test func missedUpdateReturnsAllKeys() async throws {
        let f = Fixture()
        let rc = try await configured(f)
        let result = try #require(await rc.resolveUpdate(keys: Key.allCases, changes: changes(updated: ["FLAG"]), lastAppliedVersion: 1))
        #expect(result.keys == Key.allCases)
    }

    @Test func staleChangesReturnAllKeys() async throws {
        let f = Fixture()
        let rc = try await configured(f)
        let result = try #require(await rc.resolveUpdate(keys: Key.allCases, changes: changes(previous: 1, version: 2, updated: ["FLAG"]), lastAppliedVersion: 1))
        #expect(result.keys == Key.allCases)
        #expect(result.snapshot.version == 3)
    }

    @Test func deletedParameterReturnsDefault() async throws {
        let f = Fixture()
        let rc = try await configured(f)
        f.respond(200, json: #"{"data":{"version":4,"config":[{"key":"FLAG","type":"boolean","value":true}]}}"#)
        try await rc.fetch()
        let result = try #require(await rc.resolveUpdate(keys: Key.allCases, changes: changes(previous: 3, version: 4, deleted: ["COUNT"]), lastAppliedVersion: 3))
        #expect(result.keys == [.count])
        #expect(result.snapshot.version == 4)
        #expect(result.snapshot.value(for: count) == 0)
    }

    @Test func resolvedSnapshotIsConsistent() async throws {
        let f = Fixture()
        let rc = try await configured(f)
        let result = try #require(await rc.resolveUpdate(keys: Key.allCases, changes: nil, lastAppliedVersion: nil))
        #expect(result.snapshot.version == 3)
        #expect(result.snapshot.value(for: flag))
        #expect(result.snapshot.value(for: count) == 10)
    }

    @Test func resolvedSnapshotRemainsImmutable() async throws {
        let f = Fixture()
        let rc = try await configured(f)
        let first = try #require(await rc.resolveUpdate(keys: Key.allCases, changes: nil, lastAppliedVersion: nil))
        f.respond(200, json: #"{"data":{"version":4,"config":[{"key":"FLAG","type":"boolean","value":false},{"key":"COUNT","type":"integer","value":20}]}}"#)
        try await rc.fetch()
        let second = try #require(await rc.resolveUpdate(keys: Key.allCases, changes: nil, lastAppliedVersion: first.snapshot.version))
        #expect(first.snapshot.version == 3)
        #expect(first.snapshot.value(for: flag))
        #expect(first.snapshot.value(for: count) == 10)
        #expect(second.snapshot.version == 4)
        #expect(!second.snapshot.value(for: flag))
        #expect(second.snapshot.value(for: count) == 20)
    }

    @Test func beforeConfigurationReturnsDefaults() async throws {
        let rc = iWolfRemoteConfig()
        let result = try #require(await rc.resolveUpdate(keys: Key.allCases, changes: nil, lastAppliedVersion: nil))
        #expect(result.keys == Key.allCases)
        #expect(result.snapshot.version == 0)
        #expect(!result.snapshot.value(for: flag))
        #expect(result.snapshot.value(for: count) == 0)
    }
}
