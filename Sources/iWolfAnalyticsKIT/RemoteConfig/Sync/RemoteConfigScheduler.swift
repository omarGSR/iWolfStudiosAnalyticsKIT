//
//  RemoteConfigScheduler.swift
//  iWolfAnalyticsKIT
//
//  Created by silenGSR on 06/12/2026.
//

import Foundation

/// Manages periodic remote configuration synchronization.
actor RemoteConfigScheduler {

    typealias FetchOperation = @Sendable () async -> TimeInterval?

    private let fetchInterval: TimeInterval

    private var operation: FetchOperation?
    private var task: Task<Void, Never>?
    private var generation: UInt64 = 0

    init(fetchInterval: TimeInterval) {
        self.fetchInterval = fetchInterval
    }

    var isRunning: Bool {
        task != nil
    }

    // MARK: - Lifecycle

    func start(
        retryAfter: TimeInterval? = nil,
        operation: @escaping FetchOperation
    ) {
        guard task == nil else {
            return
        }

        self.operation = operation

        schedule(retryAfter: retryAfter)
    }

    func stop() {
        generation &+= 1

        task?.cancel()
        task = nil
        operation = nil
    }

    func reset(retryAfter: TimeInterval? = nil) {

        guard isRunning else {
            return
        }

        schedule(retryAfter: retryAfter)
    }

    // MARK: - Private

    private func schedule(
        retryAfter: TimeInterval? = nil
    ) {
        guard let operation else {
            return
        }

        generation &+= 1

        task?.cancel()

        let currentGeneration = generation
        let interval = fetchInterval

        let initialDelay = Self.resolveDelay(
            interval: interval,
            retryAfter: retryAfter
        )

        task = Task { [weak self] in

            var nextInterval = initialDelay

            while !Task.isCancelled {

                do {
                    try await Task.sleep(
                        nanoseconds: UInt64(
                            nextInterval * 1_000_000_000
                        )
                    )
                } catch {
                    break
                }

                guard !Task.isCancelled else {
                    break
                }

                let retryAfter = await operation()

                guard !Task.isCancelled else {
                    break
                }

                nextInterval = Self.resolveDelay(
                    interval: interval,
                    retryAfter: retryAfter
                )
            }

            await self?.finish(
                generation: currentGeneration
            )
        }
    }

    private func finish(generation: UInt64) {

        guard self.generation == generation else {
            return
        }

        task = nil
        operation = nil
    }

    private static func resolveDelay(
        interval: TimeInterval,
        retryAfter: TimeInterval?
    ) -> TimeInterval {

        let delay = max(
            interval,
            retryAfter ?? interval
        )

        guard delay.isFinite, delay > 0 else {
            return IWRemoteConfigLimits.defaultFetchInterval
        }

        return min(delay, 9_000_000_000)
    }
}
