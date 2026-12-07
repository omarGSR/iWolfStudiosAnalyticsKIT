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
    private let jitterEnabled: Bool

    private var operation: FetchOperation?
    private var task: Task<Void, Never>?
    private var generation: UInt64 = 0

    init(fetchInterval: TimeInterval, jitterEnabled: Bool = false) {
        self.fetchInterval = fetchInterval
        self.jitterEnabled = jitterEnabled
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
        let jitter = jitterEnabled

        let initialDelay = Self.resolveDelay(
            interval: interval,
            retryAfter: retryAfter,
            jitterEnabled: jitter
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
                    retryAfter: retryAfter,
                    jitterEnabled: jitter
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

    static func resolveDelay(
        interval: TimeInterval,
        retryAfter: TimeInterval?,
        jitterEnabled: Bool = false,
        randomFactor: Double = Double.random(in: -0.05...0.05)
    ) -> TimeInterval {

        let base = interval.isFinite && interval > 0
            ? interval : IWRemoteConfigLimits.defaultFetchInterval
        let factor = randomFactor.isFinite ? min(0.05, max(-0.05, randomFactor)) : 0
        let periodic = jitterEnabled
            ? min(IWRemoteConfigLimits.maxFetchInterval,
                  max(IWRemoteConfigLimits.minFetchInterval, base * (1 + factor)))
            : base
        let retry = retryAfter.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? 0
        let delay = max(periodic, retry)

        guard delay.isFinite, delay > 0 else {
            return IWRemoteConfigLimits.defaultFetchInterval
        }

        return min(delay, 9_000_000_000)
    }
}
