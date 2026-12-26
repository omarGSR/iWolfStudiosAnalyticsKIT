import Foundation

/// Ordered, non-throwing API for application/UI callbacks on MainActor.
///
/// Use this client for synchronous submission of tracking and lifecycle
/// operations. The underlying iWolfAnalyticsKIT actor remains the async API
/// for callers that require confirmation of persistence or explicit errors.
@MainActor
public final class IWAnalyticsClient {
    public static let shared = IWAnalyticsClient(target: iWolfAnalyticsKIT.shared)

    private let operations: AnalyticsOperationCoordinator

    #if os(iOS)
    private let backgroundFlush = AnalyticsBackgroundFlushCoordinator()
    #endif

    internal init(target: any AnalyticsOperationTarget) {
        self.operations = AnalyticsOperationCoordinator(target: target)
    }

    // MARK: - Configuration

    /// Starts configuration without blocking the caller. Calls made while
    /// configuration is in progress are ordered behind that attempt.
    /// Repeated calls are harmless; an explicit call can retry after failure.
    public func configure(_ configuration: AnalyticsConfiguration) {
        operations.configure(configuration)
    }

    /// Waits for the currently registered configuration attempt.
    /// Returns false if none was registered or that attempt failed.
    @discardableResult
    public func waitForConfiguration() async -> Bool {
        await operations.waitForConfiguration()
    }

    // MARK: - Tracking

    /// Submits an event for ordered persistence. Does not wait for disk or HTTP.
    /// Ignored until configure() has been called. If that attempt fails,
    /// operations waiting for it are skipped, as in the original app managers.
    public func sendEvent(
        _ eventName: String,
        sessionUUID: UUID? = nil,
        metadata: [String: String]? = nil
    ) {
        operations.sendEvent(
            eventName,
            sessionUUID: sessionUUID,
            metadata: metadata
        )
    }

    // MARK: - Application lifecycle

    /// Configure on the first foreground activation and retry only on a
    /// subsequent explicit activation if configuration previously failed.
    public func applicationDidBecomeActive(_ configuration: AnalyticsConfiguration) {
        operations.configure(configuration)
        operations.applicationDidBecomeActive()
    }

    /// For consumers that already registered configuration separately.
    public func applicationDidBecomeActive() {
        operations.applicationDidBecomeActive()
    }

    /// Registers the end of the active interval in call order.
    /// Does not configure Analytics on a background-only launch.
    public func applicationWillResignActive() {
        operations.applicationWillResignActive()
    }

    #if os(iOS)
    /// Registers the final engagement interval and requests background time
    /// for a best-effort flush. No new configuration is started here.
    /// Use one application-level lifecycle stream (not one per scene).
    @available(iOSApplicationExtension, unavailable)
    public func applicationDidEnterBackground() {
        // The core tracker ignores duplicate resign notifications.
        operations.applicationWillResignActive()

        guard let operation = operations.makeFlushOperation() else { return }

        backgroundFlush.start(
            using: UIKitAnalyticsBackgroundExecution(),
            operation: operation
        )
    }
    #endif

    // MARK: - Synchronization

    /// Waits for the operations already submitted, then requests the existing
    /// best-effort core flush. It does not prevent subsequent event persistence
    /// or guarantee delivery. Unconfigured calls are harmless no-ops.
    public func flush() async {
        guard let operation = operations.makeFlushOperation() else { return }
        await operation()
    }
}
