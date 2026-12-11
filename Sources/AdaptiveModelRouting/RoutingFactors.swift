import Foundation

/// Independent signals for automatic latency routing. Existing configurations enable none.
public nonisolated struct RoutingFactors: OptionSet, Sendable {
    public let rawValue: UInt8

    /// Combines individual flags without coupling them to a latency preset.
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    /// Compare successful completion times and avoid providers with repeated recent deadline misses.
    public static let deadline = Self(rawValue: 1 << 0)
    /// Prefer local inference on expensive, constrained or minimal-quality links.
    public static let network = Self(rawValue: 1 << 1)
    /// Avoid optional work in Low Power Mode and prefer cloud during serious or critical heat.
    public static let device = Self(rawValue: 1 << 2)
    /// Prefer an idle provider while this router is still running the other one.
    public static let providerLoad = Self(rawValue: 1 << 3)
    /// Reward a faster first streaming snapshot after accounting for any delay at completion.
    public static let firstUpdate = Self(rawValue: 1 << 4)
    /// All supported automatic signals.
    public static let all: Self = [.deadline, .network, .device, .providerLoad, .firstUpdate]
}

/// The delivery style being previewed or replayed. Live requests infer this from the API used.
public nonisolated enum RoutingResponseMode: Sendable {
    case complete, streaming
}

/// A hard cloud dispatch constraint, independent of automatic ranking and calibration.
public nonisolated enum RoutingCloudNetwork: Sendable {
    /// Keep the provider's normal network behavior, including recovery on an apparently offline path.
    case any
    /// Require observed Wi-Fi or wired connectivity without expensive or constrained flags.
    case unrestrictedWiFiOrWired

    /// Missing path information cannot satisfy a restrictive network policy.
    func permits(_ connection: PerformanceProfile.Connection, pathReady: Bool = true) -> Bool {
        self == .any || (pathReady && (connection.kind == .wifi || connection.kind == .wired)
            && !connection.expensive && !connection.constrained)
    }

    /// A standalone measurement cannot report an unavailable result, so it throws this error.
    public struct Restricted: Error, Sendable {}
}

/// A content-free snapshot of transient conditions, also useful for deterministic offline policy replay.
public nonisolated struct RoutingConditions: Equatable, Sendable {
    public let lowPowerMode: Bool
    public let thermalPressure: Bool
    public let weakLink: Bool
    public let localBusy: Bool
    public let cloudBusy: Bool

    /// Creates a synthetic snapshot. Live routers collect conditions automatically.
    public init(lowPowerMode: Bool = false, thermalPressure: Bool = false, weakLink: Bool = false,
        localBusy: Bool = false, cloudBusy: Bool = false) {
        self.lowPowerMode = lowPowerMode
        self.thermalPressure = thermalPressure
        self.weakLink = weakLink
        self.localBusy = localBusy
        self.cloudBusy = cloudBusy
    }
}

/// Evidence for adaptive selection. A timing count includes successful, comparable calls only.
public nonisolated struct RoutingAssessment: Equatable, Sendable {
    /// Number of recent successful calls that would have finished within the remaining time.
    public struct DeadlineFit: Equatable, Sendable {
        public let withinDeadline: Int
        public let sampleCount: Int
        var majority: Bool { withinDeadline * 2 > sampleCount }
    }

    public let conditions: RoutingConditions
    public let networkPressure: Bool
    public let localFit: DeadlineFit?
    public let cloudFit: DeadlineFit?
    /// Recent first-attempt expirations with comparable work and at least a similar time allowance.
    public let localTimeouts: Int
    public let cloudTimeouts: Int
    /// Typical first update and completion times from successful comparable streams.
    public let localStream: StreamTiming?
    public let cloudStream: StreamTiming?
    /// True when adaptive signals suppress otherwise optional calibration.
    public let defersCalibration: Bool
}

extension RoutingDeadline {
    /// Converts the live post-preflight budget into the units used by stored latency observations.
    var seconds: Double? {
        guard case .after(let duration) = self else { return nil }
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}

extension RoutingAssessment {
    /// Compares the bounded sample windows without fitting a distribution to small or skewed histories.
    static func evaluate(configuration: RoutingConfiguration, conditions: RoutingConditions, now: Date,
        connection: PerformanceProfile.Connection, deadline: RoutingDeadline, responseMode: RoutingResponseMode,
        preferred: InferenceRoute, timeouts: DeadlineHistory.Counts,
        local: [PerformanceProfile.Sample], cloud: [PerformanceProfile.Sample]) -> Self? {
        let factors = configuration.factors
        guard !factors.isEmpty else { return nil }
        let network = factors.contains(.network) && (connection.expensive || connection.constrained || conditions.weakLink)
        let device = factors.contains(.device) && (conditions.lowPowerMode || conditions.thermalPressure)
        let busy = factors.contains(.providerLoad) && (conditions.localBusy || conditions.cloudBusy)
        // Older timings still inform the weighted baseline. They must not suppress refresh indefinitely.
        let recentLocal = local.prefix { now.timeIntervalSince($0.date) < configuration.predictionHalfLife }
        let recentCloud = cloud.prefix { now.timeIntervalSince($0.date) < configuration.predictionHalfLife }
        /// Require a full minimum sample window independently for each lane.
        func fit(_ samples: ArraySlice<PerformanceProfile.Sample>) -> DeadlineFit? {
            guard factors.contains(.deadline), let limit = deadline.seconds,
                  samples.count >= configuration.minimumSamples else { return nil }
            return .init(withinDeadline: samples.count { $0.seconds < limit }, sampleCount: samples.count)
        }
        let localFit = fit(recentLocal)
        let cloudFit = fit(recentCloud)
        let otherFit = preferred == .cloud ? localFit : cloudFit
        let bothKnown = localFit != nil && cloudFit != nil
        let atRisk = otherFit?.majority == false || (bothKnown && localFit?.majority != cloudFit?.majority)
            || max(timeouts.local, timeouts.cloud) >= configuration.minimumSamples
        let streaming = factors.contains(.firstUpdate) && responseMode == .streaming
        return .init(conditions: conditions, networkPressure: network, localFit: localFit, cloudFit: cloudFit,
            localTimeouts: timeouts.local, cloudTimeouts: timeouts.cloud,
            localStream: streaming ? StreamTiming(recentLocal, minimum: configuration.minimumSamples) : nil,
            cloudStream: streaming ? StreamTiming(recentCloud, minimum: configuration.minimumSamples) : nil,
            defersCalibration: network || device || busy || atRisk)
    }

    /// Apply explicit priorities only after policy, readiness, capacity, backoff and validation.
    func preference(configuration: RoutingConfiguration, baseline: RoutingDecision) -> (InferenceRoute, RoutingReason)? {
        let factors = configuration.factors
        let localExpired = localTimeouts >= configuration.minimumSamples
        let cloudExpired = cloudTimeouts >= configuration.minimumSamples
        if localExpired != cloudExpired {
            return (localExpired ? .cloud : .onDevice, .recentTimeouts)
        }
        if let localFit, let cloudFit, localFit.majority != cloudFit.majority {
            return (localFit.majority ? .onDevice : .cloud, .deadlineFit)
        }
        if networkPressure { return (.onDevice, .networkPressure) }
        if factors.contains(.device), conditions.thermalPressure { return (.cloud, .thermalPressure) }
        if factors.contains(.providerLoad), conditions.localBusy != conditions.cloudBusy {
            return (conditions.localBusy ? .cloud : .onDevice, .providerBusy)
        }
        return streamPreference(configuration: configuration, baseline: baseline)
    }
}
