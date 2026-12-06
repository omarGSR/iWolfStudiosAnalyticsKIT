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
