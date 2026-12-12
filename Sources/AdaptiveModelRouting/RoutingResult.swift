import Foundation

/// A provider's quota signal; unknown means no quota information was supplied by a custom provider.
public nonisolated enum CloudQuotaStatus: String, Sendable, Equatable {
    case unknown, available, approachingLimit, exhausted

    /// Identifies quota signals that rule out a foreground cloud call under the chosen policy.
    func blocksCloud(for policy: RoutingPolicy, conserveQuota: Bool) -> Bool {
        self == .exhausted || (self == .approachingLimit && policy == .automatic && conserveQuota)
    }
}

/// Provider readiness supplied by an adapter or app without recording identity or model content.
public nonisolated struct RoutingAvailability: Equatable, Sendable {
    public let onDevice: Bool
    public let cloud: Bool
    public let cloudQuota: CloudQuotaStatus

    /// Defaults to callable providers for compatibility with the closure-based API.
    public init(onDevice: Bool = true, cloud: Bool = true, cloudQuota: CloudQuotaStatus = .unknown) {
        self.onDevice = onDevice
        self.cloud = cloud
        self.cloudQuota = cloudQuota
    }

    /// Treats quota conservation as provider eligibility, without adding a hidden latency preference.
    func restricted(to policy: RoutingPolicy, conserveQuota: Bool) -> Self {
        .init(onDevice: onDevice && policy != .cloudRequired,
            cloud: cloud && policy != .localOnly && !cloudQuota.blocksCloud(for: policy, conserveQuota: conserveQuota),
            cloudQuota: cloudQuota)
    }

    /// Indicates provider-wide quota pressure, including signals supplied with a local-only request.
    var hasCloudQuotaPressure: Bool { cloudQuota == .approachingLimit || cloudQuota == .exhausted }

    /// Optional calibration never consumes a provider's remaining near-limit quota.
    var permitsCloudCalibration: Bool { cloud && !hasCloudQuotaPressure }
}

/// A weighted latency prediction and its recent variability, expressed in seconds.
public nonisolated struct RoutingEstimate: Equatable, Sendable {
    public let seconds: Double
    public let deviation: Double
    public let sampleCount: Int
}

/// Explains why a provider was preferred before execution or fallback.
public nonisolated enum RoutingReason: String, Sendable {
    case cloudRequired, localOnly, cloudPreferred, localCalibration, localFaster, offline
    case cloudBackoff, localBackoff, insufficientEvidence, cloudRefresh
    case localUnavailable, cloudUnavailable, localContextExceeded, noAvailableProvider
    case cloudQuotaConserved
    /// The shared application allowance has no cloud dispatches left.
    case cloudBudgetExhausted
    /// Check a complete local answer before spending a cloud call.
    case localFirst
    /// Repeated local rejections and recent cloud acceptance favor cloud for this request.
    case validationHistory
    /// Only one provider has a majority of recent successes inside the remaining time.
    case deadlineFit
    /// Repeated comparable foreground calls on the other provider exhausted their generation deadlines.
    case recentTimeouts
    /// A constrained, expensive or weak path favors local generation.
    case networkPressure
    /// Serious or critical device heat favors cloud generation.
    case thermalPressure
    /// The other provider has work in flight on this router.
    case providerBusy
    /// A faster start saved more time than the extra wait for the complete stream.
    case firstUpdate
    /// The current connection does not meet the configured cloud dispatch requirement.
    case cloudNetworkRestricted
}

/// Describes the original selection; the result's actual route may differ after recovery.
public nonisolated struct RoutingDecision: Equatable, Sendable {
    public let route: InferenceRoute
    public let reason: RoutingReason
    public let localEstimate: RoutingEstimate?
    public let cloudEstimate: RoutingEstimate?
    /// Present when app-defined checks determine the provider preference.
    public let validationEvidence: RoutingValidationEvidence?
    /// Transient signals considered during automatic selection when both providers were eligible.
    public let assessment: RoutingAssessment?

    /// Creates a content-free explanation with optional predictions when enough evidence exists.
    public init(route: InferenceRoute, reason: RoutingReason,
        localEstimate: RoutingEstimate? = nil, cloudEstimate: RoutingEstimate? = nil,
        validationEvidence: RoutingValidationEvidence? = nil, assessment: RoutingAssessment? = nil) {
        self.route = route
        self.reason = reason
        self.localEstimate = localEstimate
        self.cloudEstimate = cloudEstimate
        self.validationEvidence = validationEvidence
        self.assessment = assessment
    }
}

/// Timing and disposition for one attempted operation, without prompts, outputs or raw errors.
public nonisolated struct RoutingAttempt: Equatable, Sendable {
    /// A nil cloud response is unavailable rather than a successful inference.
    public enum Outcome: String, Sendable { case succeeded, unavailable, failed, cancelled, timedOut, rejected }
    public let route: InferenceRoute
    public let seconds: Double
    public let outcome: Outcome
    /// Time to the first snapshot when measurement is enabled. For a promoted probe, this is
    /// the wait from foreground recovery to publication of the probe's final snapshot.
    public let firstUpdateSeconds: Double?
}

/// Distinguishes a usable result from a caller-owned recovery or availability decision.
public nonisolated enum RoutingResultStatus: Equatable, Sendable {
    case completed
    case requiresChunking
    case unavailable
}

/// Returns the selected policy, actual provider and attempt history alongside generic model output.
public nonisolated struct RoutingResult<Value> {
    public let value: Value?
    public let status: RoutingResultStatus
    public let decision: RoutingDecision
    public let route: InferenceRoute?
    public let attempts: [RoutingAttempt]
    public let availability: RoutingAvailability
    /// Indicates execution reached a provider other than the original preference.
    public var didFallback: Bool { attempts.contains { $0.route != decision.route } }
}

extension RoutingResult: Sendable where Value: Sendable {}
