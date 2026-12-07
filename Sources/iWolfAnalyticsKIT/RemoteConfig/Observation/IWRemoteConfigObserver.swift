//
//  IWRemoteConfigObserver.swift
//  iWolfAnalyticsKIT
//
//  Created by silenGSR on 07/12/2026.
//

import Foundation
import Combine

@MainActor
public final class IWRemoteConfigObserver: ObservableObject {

    // MARK: - Published Properties

    @Published public private(set) var changes: IWRemoteConfigChanges?

    // MARK: - Private Properties

    private var observationTask: Task<Void, Never>?

    // MARK: - Initialization

    public init() {}

    deinit {
        observationTask?.cancel()
    }

    // MARK: - Observation

    public func start() {

        guard observationTask == nil else {
            return
        }

        observationTask = Task { [weak self] in

            let stream = await iWolfRemoteConfig.shared.observeChanges()

            for await changes in stream {

                guard !Task.isCancelled else {
                    break
                }

                self?.changes = changes
            }
        }
    }

    public func stop() {

        observationTask?.cancel()
        observationTask = nil
    }
}
