//
//  IWRemoteConfigSnapshot.swift
//  iWolfAnalyticsKIT
//
//  Created by silenGSR on 07/12/2026.
//

import Foundation

/// An immutable view of the current remote configuration.
public struct IWRemoteConfigSnapshot: Sendable {

    public let version: Int

    private let values: [String: RemoteConfigValue]

    init(
        version: Int,
        values: [String: RemoteConfigValue]
    ) {
        self.version = version
        self.values = values
    }

    // MARK: - Values

    public func value<T: Sendable>(
        for key: IWRemoteConfigKey<T>
    ) -> T {
        values[key.name]?.getValue()
            ?? key.defaultValue
    }

    // MARK: - JSON Values

    public func decodeJSON<T: Decodable & Sendable>(
        for key: IWRemoteConfigKey<T>
    ) -> T {
        values[key.name]?.decodeJSON()
            ?? key.defaultValue
    }
}
