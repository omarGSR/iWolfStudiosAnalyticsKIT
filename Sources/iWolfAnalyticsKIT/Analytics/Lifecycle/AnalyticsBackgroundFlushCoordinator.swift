import Foundation

/// Platform-specific background execution is injected behind this interface.
/// The returned closure releases the granted execution time exactly once.
@MainActor
protocol AnalyticsBackgroundExecution {
    func begin(
        expiration: @escaping @MainActor @Sendable () -> Void
    ) -> (@MainActor () -> Void)?
}

/// Owns a background flush and its execution lease, independently of the
/// ordered tracking queue. An expired or stale task cannot release a newer lease.
@MainActor
final class AnalyticsBackgroundFlushCoordinator {
    private var generation: UUID?
    private var flushTask: Task<Void, Never>?
    private var endExecution: (@MainActor () -> Void)?

    func start(
        using execution: any AnalyticsBackgroundExecution,
        operation: @escaping @MainActor () async -> Void
    ) {
        guard generation == nil else { return }

        let currentGeneration = UUID()
        generation = currentGeneration

        let end = execution.begin { [weak self] in
            self?.expire(currentGeneration)
        }

        // Also handle providers that expire synchronously inside begin().
        guard generation == currentGeneration else {
            end?()
            return
        }

        guard let end else {
            generation = nil
            return
        }

        endExecution = end

        flushTask = Task { [weak self] in
            defer { self?.finish(currentGeneration) }
            guard !Task.isCancelled else { return }
            await operation()
        }
    }

    private func expire(_ expiredGeneration: UUID) {
        guard generation == expiredGeneration else { return }
        flushTask?.cancel()
        finish(expiredGeneration)
    }

    private func finish(_ finishedGeneration: UUID) {
        guard generation == finishedGeneration else { return }

        let end = endExecution
        endExecution = nil
        flushTask = nil
        generation = nil
        end?()
    }
}
