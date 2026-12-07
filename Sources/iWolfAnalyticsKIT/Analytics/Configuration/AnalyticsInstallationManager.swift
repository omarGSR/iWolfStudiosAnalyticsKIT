//
//  Untitled.swift
//  iWolfAnalyticsKIT
//
//  Created by silenGSR on 20/11/2026.
//

import Foundation

/// Manages installation identity and application version tracking.
public actor AnalyticsInstallationManager {

    private let defaults: UserDefaults
    private let installationManager: InstallationManager

    private let appVersion = "iWolfAnalytics.appVersion"

    public init(suiteName: String? = nil) {

        self.defaults = UserDefaults.resolve(suiteName: suiteName)

        self.installationManager = if let suiteName {
            InstallationManager(suiteName: suiteName)
        } else {
            .shared
        }
    }

    // MARK: - Installation

    /// Returns the persistent UUID for this installation.
    public func installationUUID() async -> UUID {
        await installationManager.installationUUID()
    }

    // MARK: - App Version

    public func needsAppUpdate() -> AnalyticsEvent? {

        guard let currentVersion = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String, !currentVersion.isEmpty else {
            return nil
        }

        guard let previousVersion = defaults.string(forKey: appVersion) else {
            // First launch: save version without generating an event.
            defaults.set(currentVersion, forKey: appVersion)
            return nil
        }

        guard previousVersion != currentVersion else {
            return nil
        }

        return AnalyticsEvent(
            eventName: "app_update",
            metadata: [
                "old_version": previousVersion,
                "new_version": currentVersion
            ]
        )
    }

    public func confirmAppVersion() {

        guard let currentVersion = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String, !currentVersion.isEmpty else {
            return
        }

        defaults.set(currentVersion, forKey: appVersion)
    }
}
