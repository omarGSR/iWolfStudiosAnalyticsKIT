//
//  RemoteConfigParameter.swift
//  iWolfAnalyticsKIT
//
//  Created by silenGSR on 06/12/2026.
//

import Foundation

/// Represents a parameter received from the remote configuration API.
struct RemoteConfigParameter: Decodable, Sendable {

    let key: String
    let value: RemoteConfigValue

    var type: RemoteConfigValueType {
        value.type
    }

    private enum CodingKeys: String, CodingKey {
        case key
        case value
        case type
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(
            keyedBy: CodingKeys.self
        )

        key = try container.decode(
            String.self,
            forKey: .key
        )

        let type = try container.decode(
            RemoteConfigValueType.self,
            forKey: .type
        )

        switch type {
        case .boolean:
            value = .boolean(
                try container.decode(Bool.self, forKey: .value)
            )

        case .integer:
            let integer = try container.decode(Int.self, forKey: .value)
            guard (-9_007_199_254_740_991...9_007_199_254_740_991).contains(integer) else {
                throw DecodingError.dataCorruptedError(forKey: .value, in: container, debugDescription: "Integer exceeds the supported safe range.")
            }
            value = .integer(integer)

        case .double:
            value = .double(
                try container.decode(Double.self, forKey: .value)
            )

        case .string:
            value = .string(
                try container.decode(String.self, forKey: .value)
            )

        case .json:
            let json = try container.decode(
                RemoteConfigJSONValue.self,
                forKey: .value
            )

            guard json.isContainer else {
                throw DecodingError.dataCorruptedError(
                    forKey: .value,
                    in: container,
                    debugDescription: "Expected a JSON object or array."
                )
            }

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]

            value = .json(try encoder.encode(json))
        }
    }
}
