
//
//  Untitled.swift
//  iWolfAnalyticsKIT
//
//  Created by silenGSR on 06/12/2026.
//

/// Describes the changes between two remote
/// configuration snapshots.
public struct IWRemoteConfigChanges: Sendable, Equatable {

    public let previousVersion: Int
    public let version: Int

    public let added: Set<String>
    public let updated: Set<String>
    public let deleted: Set<String>

    /// Returns all affected configuration keys.
    public var affectedKeys: Set<String> {
        added
            .union(updated)
            .union(deleted)
    }

    /// Indicates whether there are no parameter changes.
    public var isEmpty: Bool {
        affectedKeys.isEmpty
    }
    
    public func contains<T: RawRepresentable>(
        _ key: T
    ) -> Bool where T.RawValue == String {
        affectedKeys.contains(key.rawValue)
    }
}
