import Foundation
import Testing
@testable import iWolfAnalyticsKIT

@MainActor
private final class TestBackgroundExecution: AnalyticsBackgroundExecution {
    private(set) var beginCount = 0
    private(set) var endCount = 0
    var grantsTime = true
    var expiresImmediately = false
    private var handlers: [@MainActor @Sendable () -> Void] = []

    func begin(
        expiration: @escaping @MainActor @Sendable () -> Void
    ) -> (@MainActor () -> Void)? {
        beginCount += 1
        handlers.append(expiration)
        if expiresImmediately { expiration() }
        guard grantsTime else { return nil }

        return { [self] in
            endCount += 1
        }
    }

    func expire(_ index: Int) {
        handlers[index]()
    }
}

/// Holds a flush in flight even if cancelled, to test stale completions.
@MainActor
private final class BackgroundFlushGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var entered = false
    private(set) var completed = false
    private(set) var cancelled = false
    private var released = false

    func run() async {
        entered = true
        if !released {
            await withCheckedContinuation { continuation = $0 }
        }
        cancelled = Task.isCancelled
        completed = true
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

@Suite("Analytics Background Flush")
@MainActor
struct AnalyticsBackgroundFlushCoordinatorTests {
    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<400 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    @Test("Normal completion releases granted background time once")
    func normalCompletion() async {
        let coordinator = AnalyticsBackgroundFlushCoordinator()
        let execution = TestBackgroundExecution()
        let gate = BackgroundFlushGate()

        coordinator.start(using: execution) { await gate.run() }
        #expect(await waitUntil { gate.entered })

        coordinator.start(using: execution) { Issue.record("Duplicate flush") }
        #expect(execution.beginCount == 1)

        gate.release()
        #expect(await waitUntil { execution.endCount == 1 })
        execution.expire(0)
        #expect(execution.endCount == 1)
        #expect(!gate.cancelled)
    }

    @Test("A denied lease skips HTTP and allows a later attempt")
    func deniedExecution() async {
        let coordinator = AnalyticsBackgroundFlushCoordinator()
        let execution = TestBackgroundExecution()
        execution.grantsTime = false

        coordinator.start(using: execution) { Issue.record("Denied execution must not flush") }
        #expect(execution.beginCount == 1)
        #expect(execution.endCount == 0)

        execution.grantsTime = true
        coordinator.start(using: execution) {}
        #expect(await waitUntil { execution.endCount == 1 })
        #expect(execution.beginCount == 2)
    }

    @Test("Expiration ends the lease immediately; old completion cannot end a newer lease")
    func expirationAndGeneration() async {
        let coordinator = AnalyticsBackgroundFlushCoordinator()
        let execution = TestBackgroundExecution()
        let old = BackgroundFlushGate()
        let new = BackgroundFlushGate()

        coordinator.start(using: execution) { await old.run() }
        #expect(await waitUntil { old.entered })
        execution.expire(0)
        #expect(execution.endCount == 1)

        coordinator.start(using: execution) { await new.run() }
        #expect(await waitUntil { new.entered })
        execution.expire(0) // Late callback from the previous lease.
        old.release()
        #expect(await waitUntil { old.completed })
        #expect(old.cancelled)
        #expect(execution.endCount == 1)

        new.release()
        #expect(await waitUntil { execution.endCount == 2 })
        #expect(!new.cancelled)
    }

    @Test("Synchronous expiration during acquisition still releases the returned lease")
    func immediateExpiry() async {
        let coordinator = AnalyticsBackgroundFlushCoordinator()
        let execution = TestBackgroundExecution()
        execution.expiresImmediately = true

        coordinator.start(using: execution) { Issue.record("Expired execution must not flush") }
        #expect(execution.beginCount == 1)
        #expect(execution.endCount == 1)

        execution.expiresImmediately = false
        coordinator.start(using: execution) {}
        #expect(await waitUntil { execution.endCount == 2 })
    }
}
