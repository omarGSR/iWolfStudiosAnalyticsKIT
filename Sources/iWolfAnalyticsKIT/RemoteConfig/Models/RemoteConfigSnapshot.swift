//
//  RemoteConfigSnapshot.swift
//  iWolfAnalyticsKIT
//
//  Created by silenGSR on 06/12/2026.
//

import Foundation

/// Represents a complete published remote configuration snapshot.
struct RemoteConfigSnapshot: Codable, Sendable, Equatable {

    let version: Int
    let eTag: String?
    let values: [String: RemoteConfigValue]
    let fetchedAt: Date
}

// MARK: - Changes

extension RemoteConfigSnapshot {

    func changes(
        from previousSnapshot: RemoteConfigSnapshot?
    ) -> IWRemoteConfigChanges {

        let previousValues = previousSnapshot?.values ?? [:]

        let updated = Set(
            values.keys.filter { key in
                previousValues[key] != values[key]
            }
        )

        let deleted = Set(previousValues.keys)
            .subtracting(values.keys)

        return IWRemoteConfigChanges(
            previousVersion: previousSnapshot?.version ?? 0,
            version: version,
            updated: updated,
            deleted: deleted
        )
    }
}
