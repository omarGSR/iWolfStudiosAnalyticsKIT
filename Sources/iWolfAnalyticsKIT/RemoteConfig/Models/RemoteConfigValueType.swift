//
//  Untitled.swift
//  iWolfAnalyticsKIT
//
//  Created by silenGSR on 06/12/2026.
//

/// Supported remote configuration parameter types.
enum RemoteConfigValueType: String, Codable, Sendable {

    case boolean
    case integer
    case double
    case string
    case json
}
