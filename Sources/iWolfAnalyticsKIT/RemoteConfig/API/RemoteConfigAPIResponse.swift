//
//  RemoteConfigAPIResponse.swift
//  iWolfAnalyticsKIT
//
//  Created by silenGSR on 06/12/2026.
//

/// Represents the result of a remote configuration fetch.
enum RemoteConfigFetchResult: Sendable {

    case updated(RemoteConfigSnapshot)
    case notModified
}

/// Represents the remote configuration API response.
struct RemoteConfigAPIResponse: Decodable, Sendable {

    let data: Payload

    struct Payload: Decodable, Sendable {

        let version: Int
        let config: [RemoteConfigParameter]
    }
}
