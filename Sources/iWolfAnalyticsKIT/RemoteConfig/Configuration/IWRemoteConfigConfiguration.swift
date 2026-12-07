//
//  IWRemoteConfigConfiguration.swift
//  iWolfAnalyticsKIT
//
//  Created by silenGSR on 06/12/2026.
//

import Foundation

/// Configuration used to initialize iWolfRemoteConfig.
public struct IWRemoteConfigConfiguration: Sendable {

    public let baseURL: URL
    public let appKey: String
    public let fetchInterval: TimeInterval
    
    /// Jitter is disabled in debug builds to ensure predictable fetch intervals.
    var jitterEnabled: Bool {
#if DEBUG
        return false
#else
        return true
#endif
    }

    /// Creates a remote configuration with customizable
    /// API settings and automatic fetch interval.
    ///
    /// The fetch interval is expressed in seconds and
    /// automatically clamped to its supported range.
    ///
    /// - Parameters:
    ///   - baseURL: Base URL of the remote configuration API.
    ///   - appKey: Unique application identifier.
    ///   - fetchInterval: Interval between automatic fetches.
    public init(
        baseURL: URL = URL(
            string: "https://api.iwolfstudios.io"
        )!,
        appKey: String = Bundle.main.bundleIdentifier ?? "",
        fetchInterval: TimeInterval = IWRemoteConfigLimits.defaultFetchInterval
    ) {
        self.baseURL = baseURL
        self.appKey = appKey

        self.fetchInterval = fetchInterval.isFinite
            ? min(
                max(
                    fetchInterval,
                    IWRemoteConfigLimits.minFetchInterval
                ),
                IWRemoteConfigLimits.maxFetchInterval
            )
            : IWRemoteConfigLimits.defaultFetchInterval
    }
}
