import Dispatch
import Foundation

/// Measures contiguous foreground-active intervals. Owned by the SDK actor.
/// No timers, periodic work, or persisted clock values.
struct AnalyticsEngagementTracker: Sendable {

    typealias Measurement = @Sendable () -> Int64
    typealias StartMeasurement = @Sendable () -> Measurement

    private let startMeasurement: StartMeasurement
    private var measurement: Measurement?

    init() {
        self.startMeasurement = {
            AnalyticsEngagementTracker.makeMonotonicMeasurement()
        }
    }

    /// Allows deterministic measurements in tests, without sleeping.
    init(startMeasurement: @escaping StartMeasurement) {
        self.startMeasurement = startMeasurement
    }

    /// Repeated activation must not reset an interval already in progress.
    mutating func start() {
        guard measurement == nil else {
            return
        }

        measurement = startMeasurement()
    }

    /// Ends the current interval once, returning only positive whole seconds.
    mutating func stop() -> Int64? {
        guard let measurement else {
            return nil
        }

        self.measurement = nil

        let seconds = measurement()
        return seconds > 0 ? seconds : nil
    }

    private static func makeMonotonicMeasurement() -> Measurement {
        if #available(iOS 16.0, macOS 13.0, *) {
            let start = ContinuousClock.now

            return {
                start.duration(to: ContinuousClock.now).components.seconds
            }
        }

        // ContinuousClock is not available on iOS 15.
        // DispatchTime is also monotonic; only elapsed seconds leave the device.
        let start = DispatchTime.now().uptimeNanoseconds

        return {
            let end = DispatchTime.now().uptimeNanoseconds
            guard end >= start else {
                return 0
            }

            return Int64((end - start) / 1_000_000_000)
        }
    }
}
