//
//  StorageDirectory.swift
//  iWolfAnalyticsKIT
//
//  Created by silenGSR on 06/12/2026.
//

import Foundation

/// Manages the SDK's persistent storage directories.
enum StorageDirectory: String, Sendable {

    case analytics = "Analytics"
    case remoteConfig = "RemoteConfig"

    /// Resolves and creates the storage directory.
    func resolve(directoryURL: URL? = nil) throws -> URL {

        let directory: URL

        if let directoryURL {
            directory = directoryURL
        } else {
            let applicationSupport = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )

            let bundleIdentifier = Bundle.main.bundleIdentifier
                ?? "iWolfAnalytics"

            directory = applicationSupport
                .appendingPathComponent(
                    bundleIdentifier,
                    isDirectory: true
                )
                .appendingPathComponent(
                    rawValue,
                    isDirectory: true
                )
        }
        
        print(directory)

        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )

        return directory
    }
}
