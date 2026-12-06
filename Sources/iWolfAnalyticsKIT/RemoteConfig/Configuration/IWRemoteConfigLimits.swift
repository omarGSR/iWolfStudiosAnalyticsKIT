//
//  IWRemoteConfigLimits.swift
//  iWolfAnalyticsKIT
//
//  Created by silenGSR on 06/12/2026.
//

import Foundation

/// Supported limits for remote configuration.
public enum IWRemoteConfigLimits {
    
#if DEBUG
    public static let minFetchInterval: TimeInterval = 60 * 1 // 1 min
#else
    public static let minFetchInterval: TimeInterval = 60 * 5 // 5 min
#endif
    
    public static let defaultFetchInterval: TimeInterval = 60 * 40  // 40 min
    
    public static let maxFetchInterval: TimeInterval = 3600 * 3 // 3h
}
