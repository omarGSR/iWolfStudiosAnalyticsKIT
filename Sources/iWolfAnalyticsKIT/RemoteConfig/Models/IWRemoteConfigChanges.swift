//
//  IWRemoteConfigChanges.swift
//  iWolfAnalyticsKIT
//
//  Created by silenGSR on 06/12/2026.
//

/// Describes the changes between two remote
/// configuration snapshots.
public struct IWRemoteConfigChanges: Sendable, Equatable {

    public let previousVersion: Int
    public let version: Int

    public let updated: Set<String>
    public let deleted: Set<String>

    public var affectedKeys: Set<String> {
        updated.union(deleted)
    }

    public var isEmpty: Bool {
        affectedKeys.isEmpty
    }

    public func contains<T: RawRepresentable>(
        _ key: T
    ) -> Bool where T.RawValue == String {
        affectedKeys.contains(key.rawValue)
    }
}


