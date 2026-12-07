//
//  IWRemoteConfigKey.swift
//  iWolfAnalyticsKIT
//
//  Created by silenGSR on 06/12/2026.
//

import Foundation

/// A strongly typed remote configuration key
/// with a local fallback value.
public struct IWRemoteConfigKey<T: Sendable>: Sendable {

    public let name: String
    public let defaultValue: T

    public init(name: String, defaultValue: T) {
        self.name = name
        self.defaultValue = defaultValue
    }

    public init<K: RawRepresentable>(
        name: K,
        defaultValue: T
    ) where K.RawValue == String {
        self.init(
            name: name.rawValue,
            defaultValue: defaultValue
        )
    }
}
