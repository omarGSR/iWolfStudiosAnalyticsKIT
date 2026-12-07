//
//  UserDefaults+ext.swift
//  iWolfAnalyticsKIT
//
//  Created by silenGSR on 07/12/2026.
//

import Foundation

extension UserDefaults {

    static func resolve(suiteName: String? = nil) -> UserDefaults {
        guard let suiteName,
              let defaults = UserDefaults(suiteName: suiteName) else {
            return .standard
        }

        return defaults
    }
}
