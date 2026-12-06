//
//  RemoteConfigValue.swift
//  iWolfAnalyticsKIT
//
//  Created by silenGSR on 06/12/2026.
//

import Foundation

/// Represents a strongly typed remote configuration value.
enum RemoteConfigValue: Sendable, Equatable, Codable {

    case boolean(Bool)
    case integer(Int)
    case double(Double)
    case string(String)
    case json(Data)

    /// Returns the remote configuration value type.
    var type: RemoteConfigValueType {
        switch self {
        case .boolean:
            return .boolean
        case .integer:
            return .integer
        case .double:
            return .double
        case .string:
            return .string
        case .json:
            return .json
        }
    }

    /// Returns the value if it matches the requested type.
    func getValue<T: Sendable>() -> T? {
        switch self {
        case .boolean(let value):
            return value as? T
        case .integer(let value):
            return value as? T
        case .double(let value):
            return value as? T
        case .string(let value):
            return value as? T
        case .json(let value):
            return value as? T
        }
    }

    /// Decodes a JSON value into the requested model.
    func decodeJSON<T: Decodable & Sendable>() -> T? {
        guard case .json(let data) = self else {
            return nil
        }

        return try? JSONDecoder().decode(T.self, from: data)
    }
}
