import Foundation

/// Async core used by the ordered, UI-facing API. Internal so storage and
/// synchronization remain the responsibility of the existing SDK actor.
protocol AnalyticsOperationTarget: Sendable {
    func configure(_ configuration: AnalyticsConfiguration) async throws
    func persist(_ event: AnalyticsEvent) async throws
    func applicationDidBecomeActive() async
    func applicationWillResignActive() async throws
    func flush() async throws
}

extension iWolfAnalyticsKIT: AnalyticsOperationTarget {}

/// Serializes *submission* of configuration, tracking and lifecycle work.
/// All submission methods are synchronous on MainActor, so consecutive
/// calls are registered in their actual call order, not Task scheduling order.
@MainActor
final class AnalyticsOperationCoordinator {
    typealias FlushOperation = @MainActor () async -> Void

    private let target: any AnalyticsOperationTarget
    private var configurationTask: Task<Bool, Never>?
    private var isConfigured = false

    private var pendingTask: Task<Void, Never>?
    private var pendingGeneration: UUID?

    init(target: any AnalyticsOperationTarget) {
        self.target = target
    }

    var hasConfiguration: Bool {
        isConfigured || configurationTask != nil
    }

    // MARK: - Configuration

    func configure(_ configuration: AnalyticsConfiguration) {
        guard !hasConfiguration else { return }

        configurationTask = Task { [self] in
            defer { configurationTask = nil }

            do {
                try await target.configure(configuration)
                isConfigured = true
                return true
            } catch {
                report("Configuration", error: error)
                return false
            }
        }
    }

    @discardableResult
    func waitForConfiguration() async -> Bool {
        if let configurationTask {
            return await configurationTask.value
        }
        return isConfigured
    }

    // MARK: - Ordered operations

    func sendEvent(
        _ eventName: String,
        sessionUUID: UUID? = nil,
        metadata: [String: String]? = nil
    ) {
        guard hasConfiguration else { return }

        // Capture the ID, metadata and occurrence date at submission, not
        // after configuration or an earlier disk operation finishes.
        let event = AnalyticsEvent(
            eventName: eventName,
            sessionUUID: sessionUUID,
            metadata: metadata
        )
        enqueue("Tracking \(eventName)") { target in
            try await target.persist(event)
        }
    }

    func applicationDidBecomeActive() {
        enqueue("Activation") { target in
            await target.applicationDidBecomeActive()
        }
    }

    func applicationWillResignActive() {
        enqueue("Engagement") { target in
            try await target.applicationWillResignActive()
        }
    }

    private func enqueue(
        _ context: String,
        operation: @escaping @Sendable (any AnalyticsOperationTarget) async throws -> Void
    ) {
        guard hasConfiguration else { return }

        let previous = pendingTask
        let configuration = configurationTask
        let target = target
        let generation = UUID()
        pendingGeneration = generation

        pendingTask = Task { [weak self] in
            defer { self?.finishPending(generation) }

            await previous?.value

            // Bind the operation to the configuration attempt that was
            // active on submission. A later successful retry must not
            // accidentally execute operations from a failed attempt.
            if let configuration, !(await configuration.value) { return }

            do {
                try await operation(target)
            } catch {
                // A failed write must not poison the subsequent operations.
                self?.report(context, error: error)
            }
        }
    }

    private func finishPending(_ generation: UUID) {
        guard pendingGeneration == generation else { return }
        pendingGeneration = nil
        pendingTask = nil
    }

    // MARK: - Flush

    /// Snapshot the configuration and operations submitted up to this call.
    /// The HTTP attempt deliberately does NOT become the tail of the operation
    /// queue. New events can persist while an earlier flush awaits the network.
    func makeFlushOperation() -> FlushOperation? {
        guard hasConfiguration else { return nil }

        let configuration = configurationTask
        let pending = pendingTask
        let target = target

        return { [weak self] in
            if let configuration, !(await configuration.value) { return }

            await pending?.value
            guard !Task.isCancelled else { return }

            do {
                try await target.flush()
            } catch {
                self?.report("Flush", error: error)
            }
        }
    }

    private func report(_ context: String, error: any Error) {
        #if DEBUG
        print("[iWolfAnalyticsKIT] \(context) failed: \(error)")
        #endif
    }
}
