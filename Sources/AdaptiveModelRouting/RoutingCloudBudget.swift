/// A shared, in-memory ceiling on cloud inference calls across any number of routers.
///
/// Keep one instance for the lifetime of the allowance. A call consumes one slot even
/// when it fails, returns nil or is cancelled after dispatch. SDK retries and tokens
/// are outside this count. Optional cloud calibration is disabled unless enabled here.
@MainActor
public final class RoutingCloudBudget {
    /// Standalone cloud measurement cannot return an unavailable result, so it throws this error.
    public struct Exhausted: Error, Sendable {}

    /// Maximum number of cloud dispatches, including secondary calls.
    public let maximumCalls: Int
    /// Maximum subset of those calls that can be spent on optional cloud calibration.
    public let maximumCalibrationCalls: Int
    /// All cloud dispatches since creation or the most recent reset.
    public private(set) var usedCalls = 0
    /// Dispatches originally started as optional cloud calibration, including promoted probes.
    public private(set) var calibrationCalls = 0
    /// Calls still available for foreground work.
    public var remainingCalls: Int { maximumCalls - usedCalls }

    /// Creates a fixed allowance. Zero blocks cloud generation, even with cloudRequired.
    public init(maximumCalls: Int, maximumCalibrationCalls: Int = 0) {
        precondition(maximumCalls >= 0 && maximumCalibrationCalls >= 0)
        self.maximumCalls = maximumCalls
        self.maximumCalibrationCalls = maximumCalibrationCalls
    }

    /// Opens a new allowance for all sharing routers. In-flight calls belong to the old allowance.
    public func reset() {
        usedCalls = 0
        calibrationCalls = 0
    }

    /// Optional work must fit both the total and its own sublimit.
    var permitsCalibration: Bool { remainingCalls > 0 && calibrationCalls < maximumCalibrationCalls }

    /// Serializes admission on the same actor as provider invocation, without a suspension point.
    func consume(calibration: Bool) throws {
        guard remainingCalls > 0, !calibration || permitsCalibration else { throw Exhausted() }
        usedCalls += 1
        if calibration { calibrationCalls += 1 }
    }
}
