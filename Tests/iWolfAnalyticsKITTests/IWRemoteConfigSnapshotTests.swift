import Foundation
import Testing
@testable import iWolfAnalyticsKIT

@Suite("Remote Config Snapshot")
struct IWRemoteConfigSnapshotTests {
    private struct Settings: Codable, Sendable, Equatable {
        let limit: Int
    }

    @Test func emptySnapshot() {
        let snapshot = IWRemoteConfigSnapshot(version: 0, values: [:])
        #expect(snapshot.version == 0)
        #expect(snapshot.value(for: IWRemoteConfigKey(name: "FLAG", defaultValue: true)))
        #expect(snapshot.decodeJSON(for: IWRemoteConfigKey(name: "SETTINGS", defaultValue: Settings(limit: 3))) == Settings(limit: 3))
    }

    @Test func typedValues() {
        let snapshot = IWRemoteConfigSnapshot(version: 4, values: [
            "FLAG": .boolean(true), "COUNT": .integer(8),
            "RATIO": .double(2.5), "TITLE": .string("Remote")
        ])
        #expect(snapshot.version == 4)
        #expect(snapshot.value(for: IWRemoteConfigKey(name: "FLAG", defaultValue: false)))
        #expect(snapshot.value(for: IWRemoteConfigKey(name: "COUNT", defaultValue: 0)) == 8)
        #expect(snapshot.value(for: IWRemoteConfigKey<Double>(
            name: "RATIO",
            defaultValue: 0.0
        )) == 2.5)
        #expect(snapshot.value(for: IWRemoteConfigKey(name: "TITLE", defaultValue: "Local")) == "Remote")
    }

    @Test func missingKey() {
        let snapshot = IWRemoteConfigSnapshot(version: 1, values: ["OTHER": .integer(2)])
        #expect(snapshot.value(for: IWRemoteConfigKey(name: "COUNT", defaultValue: 7)) == 7)
    }

    @Test func typeMismatch() {
        let snapshot = IWRemoteConfigSnapshot(version: 1, values: ["COUNT": .string("8")])
        #expect(snapshot.value(for: IWRemoteConfigKey(name: "COUNT", defaultValue: 7)) == 7)
    }

    @Test func jsonDecoding() {
        let snapshot = IWRemoteConfigSnapshot(version: 1, values: ["SETTINGS": .json(Data(#"{"limit":8}"#.utf8))])
        #expect(snapshot.decodeJSON(for: IWRemoteConfigKey(name: "SETTINGS", defaultValue: Settings(limit: 3))) == Settings(limit: 8))
    }

    @Test func jsonFallback() {
        let key = IWRemoteConfigKey(name: "SETTINGS", defaultValue: Settings(limit: 3))
        for value in [RemoteConfigValue.json(Data(#"{"limit":"wrong"}"#.utf8)), .json(Data("invalid".utf8)), .string("not JSON")] {
            let snapshot = IWRemoteConfigSnapshot(version: 1, values: [key.name: value])
            #expect(snapshot.decodeJSON(for: key) == key.defaultValue)
        }
    }

    @Test func rawRepresentableKey() {
        enum Key: String { case count = "COUNT" }
        let key = IWRemoteConfigKey(name: Key.count, defaultValue: 3)
        let snapshot = IWRemoteConfigSnapshot(version: 1, values: ["COUNT": .integer(8)])
        #expect(key.name == "COUNT")
        #expect(key.defaultValue == 3)
        #expect(snapshot.value(for: key) == 8)
    }
}
