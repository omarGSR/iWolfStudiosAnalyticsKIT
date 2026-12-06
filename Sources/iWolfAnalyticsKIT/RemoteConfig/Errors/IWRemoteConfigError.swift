//
//  IWRemoteConfigError.swift
//  iWolfAnalyticsKIT
//
//  Created by silenGSR on 06/12/2026.
//

import Foundation

/// Errors produced by the remote configuration service.
public enum IWRemoteConfigError: Error, Sendable, Equatable {

    case notConfigured
    case invalidConfiguration
    case invalidURL
    case invalidAppKey
    case invalidInstallationUUID
    case applicationNotFound
    case invalidResponse
    case invalidSnapshot
    case duplicateKey(String)
    case rateLimited(retryAfter: TimeInterval?)
    case serverError(statusCode: Int)
    case unexpectedStatusCode(Int)
}
