//
//  InstallationManager.swift
//  iWolfAnalyticsKIT
//
//  Created by silenGSR on 07/12/2026.
//

import Foundation

/// Manages the persistent installation identifier.
actor InstallationManager {

    static let shared = InstallationManager()

    private let defaults: UserDefaults
    private let key = "iWolfAnalytics.installationUUID"

    private var cachedUUID: UUID?

    init(suiteName: String? = nil) {
        self.defaults = UserDefaults.resolve(suiteName: suiteName)
    }

    /// Returns the persistent UUID for this installation.
    func installationUUID() -> UUID {

        if let cachedUUID {
            return cachedUUID
        }

        if let storedValue = defaults.string(forKey: key),
           let uuid = UUID(uuidString: storedValue) {

            cachedUUID = uuid
            return uuid
        }

        let uuid = UUID()

        defaults.set(uuid.uuidString, forKey: key)
        cachedUUID = uuid

        return uuid
    }
}
