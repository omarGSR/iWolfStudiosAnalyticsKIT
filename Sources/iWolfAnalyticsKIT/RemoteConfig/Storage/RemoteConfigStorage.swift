
//
//  Untitled.swift
//  iWolfAnalyticsKIT
//
//  Created by silenGSR on 06/12/2026.
//

import Foundation
import CryptoKit

/// Manages the persistent remote configuration cache.
struct RemoteConfigStorage: Sendable {

    private let fileURL: URL

    init(
        baseURL: URL,
        appKey: String,
        directoryURL: URL? = nil
    ) throws {

        let directory = try StorageDirectory.remoteConfig.resolve(
            directoryURL: directoryURL
        )

        let cacheIdentifier = Self.makeCacheIdentifier(
            baseURL: baseURL,
            appKey: appKey
        )

        self.fileURL = directory.appendingPathComponent(
            "snapshot_\(cacheIdentifier).json"
        )
    }

    /// Loads the last persisted configuration snapshot.
    func load() throws -> RemoteConfigSnapshot? {

        guard FileManager.default.fileExists(
            atPath: fileURL.path
        ) else {
            return nil
        }

        let data = try Data(contentsOf: fileURL)

        return try JSONDecoder().decode(
            RemoteConfigSnapshot.self,
            from: data
        )
    }

    /// Persists a configuration snapshot atomically.
    func save(_ snapshot: RemoteConfigSnapshot) throws {

        let data = try JSONEncoder().encode(snapshot)

        try data.write(
            to: fileURL,
            options: .atomic
        )
    }

    /// Removes the persisted configuration snapshot.
    func clear() throws {

        guard FileManager.default.fileExists(
            atPath: fileURL.path
        ) else {
            return
        }

        try FileManager.default.removeItem(
            at: fileURL
        )
    }
}

// MARK: - Cache identifier

private extension RemoteConfigStorage {

    static func makeCacheIdentifier(
        baseURL: URL,
        appKey: String
    ) -> String {

        let normalizedURL = baseURL.absoluteString
            .trimmingCharacters(
                in: CharacterSet(charactersIn: "/")
            )

        let identifier = "\(normalizedURL)\n\(appKey)"

        let digest = SHA256.hash(
            data: Data(identifier.utf8)
        )

        return digest.map {
            String(format: "%02x", $0)
        }.joined()
    }
}
