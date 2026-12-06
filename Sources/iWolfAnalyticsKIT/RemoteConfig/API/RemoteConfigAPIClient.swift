//
//  RemoteConfigAPIClient.swift
//  iWolfAnalyticsKIT
//
//  Created by silenGSR on 06/12/2026.
//

import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Fetches published remote configuration from the backend.
struct RemoteConfigAPIClient: Sendable {

    private let baseURL: URL
    private let httpClient: HTTPClient

    init(
        baseURL: URL,
        session: URLSession = .shared
    ) {
        self.baseURL = baseURL
        self.httpClient = HTTPClient(session: session)
    }

    /// Fetches the latest published remote configuration.
    func fetch(
        appKey: String,
        installationUUID: String,
        eTag: String?
    ) async throws -> RemoteConfigFetchResult {

        let url = RemoteConfigEndpoint.remoteConfig.url(
            baseURL: baseURL
        )

        var request = URLRequest(url: url)

        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData

        request.setValue(
            "application/json",
            forHTTPHeaderField: "Accept"
        )

        request.setValue(
            appKey,
            forHTTPHeaderField: "X-App-Key"
        )

        request.setValue(
            installationUUID,
            forHTTPHeaderField: "X-Installation-UUID"
        )

        if let eTag {
            request.setValue(
                eTag,
                forHTTPHeaderField: "If-None-Match"
            )
        }

        let (data, httpResponse) = try await httpClient.execute(request)

        switch httpResponse.statusCode {

        case 200:
            let snapshot = try makeSnapshot(
                from: data,
                response: httpResponse
            )

            return .updated(snapshot)

        case 304:
            guard eTag != nil else {
                throw IWRemoteConfigError.invalidResponse
            }

            return .notModified

        default:
            throw makeError(
                from: data,
                response: httpResponse
            )
        }
    }
}

// MARK: - Snapshot

private extension RemoteConfigAPIClient {

    func makeSnapshot(
        from data: Data,
        response: HTTPURLResponse
    ) throws -> RemoteConfigSnapshot {

        let decodedResponse: RemoteConfigAPIResponse

        do {
            decodedResponse = try JSONDecoder().decode(
                RemoteConfigAPIResponse.self,
                from: data
            )
        } catch {
            throw IWRemoteConfigError.invalidSnapshot
        }

        let payload = decodedResponse.data

        guard payload.version >= 0 else {
            throw IWRemoteConfigError.invalidSnapshot
        }

        guard payload.version != 0 || payload.config.isEmpty else {
            throw IWRemoteConfigError.invalidSnapshot
        }

        var values: [String: RemoteConfigValue] = [:]

        values.reserveCapacity(payload.config.count)

        for parameter in payload.config {

            guard values[parameter.key] == nil else {
                throw IWRemoteConfigError.duplicateKey(
                    parameter.key
                )
            }

            values[parameter.key] = parameter.value
        }

        return RemoteConfigSnapshot(
            version: payload.version,
            eTag: response.value(
                forHTTPHeaderField: "ETag"
            ),
            values: values,
            fetchedAt: Date()
        )
    }
}

// MARK: - Error handling

private extension RemoteConfigAPIClient {

    func makeError(
        from data: Data,
        response: HTTPURLResponse
    ) -> IWRemoteConfigError {

        let statusCode = response.statusCode

        if statusCode == 429 {
            return .rateLimited(
                retryAfter: parseRetryAfter(
                    response.value(
                        forHTTPHeaderField: "Retry-After"
                    )
                )
            )
        }

        if (500...599).contains(statusCode) {
            return .serverError(
                statusCode: statusCode
            )
        }

        let errorResponse = try? JSONDecoder().decode(
            APIErrorResponse.self,
            from: data
        )

        switch errorResponse?.error.code {

        case "invalid_app_key":
            return .invalidAppKey

        case "invalid_field_value":
            return .invalidInstallationUUID

        case "application_not_found":
            return .applicationNotFound

        default:
            return .unexpectedStatusCode(statusCode)
        }
    }

    func parseRetryAfter(
        _ value: String?
    ) -> TimeInterval? {

        guard let value else {
            return nil
        }

        if let seconds = TimeInterval(value),
           seconds.isFinite,
           seconds >= 0 {
            return seconds
        }

        let formatter = DateFormatter()

        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"

        guard let date = formatter.date(from: value) else {
            return nil
        }

        return max(0, date.timeIntervalSinceNow)
    }
}
