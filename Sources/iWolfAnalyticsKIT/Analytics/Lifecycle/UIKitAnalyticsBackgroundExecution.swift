#if os(iOS)
import UIKit

/// Only available in an iOS application, not in an app extension.
@available(iOSApplicationExtension, unavailable)
@MainActor
final class UIKitAnalyticsBackgroundExecution: AnalyticsBackgroundExecution {
    func begin(
        expiration: @escaping @MainActor @Sendable () -> Void
    ) -> (@MainActor () -> Void)? {
        let identifier = UIApplication.shared.beginBackgroundTask(
            withName: "iWolfAnalyticsKIT.Flush"
        ) {
            Task { @MainActor in
                expiration()
            }
        }

        guard identifier != .invalid else { return nil }

        return {
            UIApplication.shared.endBackgroundTask(identifier)
        }
    }
}
#endif
