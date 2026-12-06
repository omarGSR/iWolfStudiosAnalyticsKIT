//
//  iWolfRemoteConfig.swift
//  iWolfAnalyticsKIT
//
//  Created by silenGSR on 06/12/2026.
//

import Foundation

/// Manages remote configuration values and synchronization.
public actor iWolfRemoteConfig {

    public static let shared = iWolfRemoteConfig()

    private var configuration: IWRemoteConfigConfiguration?
    private var apiClient: RemoteConfigAPIClient?
    private var storage: RemoteConfigStorage?
    private var scheduler: RemoteConfigScheduler?
    private var snapshot: RemoteConfigSnapshot?

    private init() {}

    // MARK: - Configuration

    public func configure(
        _ configuration: IWRemoteConfigConfiguration
    ) throws {

        guard self.configuration == nil else {
            return
        }

        guard !configuration.appKey.isEmpty else {
            throw IWRemoteConfigError.invalidConfiguration
        }

        let storage = try RemoteConfigStorage(
            baseURL: configuration.baseURL,
            appKey: configuration.appKey
        )

        self.snapshot = try? storage.load()
        self.storage = storage

        self.apiClient = RemoteConfigAPIClient(
            baseURL: configuration.baseURL
        )

        self.scheduler = RemoteConfigScheduler(
            fetchInterval: configuration.fetchInterval
        )

        self.configuration = configuration
    }

    public var isConfigured: Bool {
        configuration != nil
    }

    // MARK: - Values

    public func value<T: Sendable>(
        for key: IWRemoteConfigKey<T>
    ) -> T {

        snapshot?.values[key.name]?.getValue()
            ?? key.defaultValue
    }

    // MARK: - JSON Values

    public func decodeJSON<T: Decodable & Sendable>(
        for key: IWRemoteConfigKey<T>
    ) -> T {

        snapshot?.values[key.name]?.decodeJSON()
            ?? key.defaultValue
    }
}
