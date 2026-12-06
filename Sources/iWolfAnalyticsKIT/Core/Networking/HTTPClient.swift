//
//  HTTPClient.swift.swift
//  iWolfAnalyticsKIT
//
//  Created by silenGSR on 06/12/2026.
//

import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct HTTPClient: Sendable {

    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func execute(
        _ request: URLRequest
    ) async throws -> (Data, HTTPURLResponse) {

        let (data, response) = try await session.data(
            for: request
        )

        guard let httpResponse = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }

        return (data, httpResponse)
    }
}
