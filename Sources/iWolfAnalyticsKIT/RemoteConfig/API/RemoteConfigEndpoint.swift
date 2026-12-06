//
//  RemoteConfigEndpoint.swift
//  iWolfAnalyticsKIT
//
//  Created by silenGSR on 06/12/2026.
//

import Foundation

enum RemoteConfigEndpoint: String, Sendable {

    case remoteConfig = "/api/v1/remote-config"

    func url(baseURL: URL) -> URL {
        baseURL.appendingPathComponent(rawValue)
    }
}
