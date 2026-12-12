import Foundation

/// A point-in-time plan for a request. It neither reserves calls nor guarantees availability at dispatch.
public nonisolated struct RoutingPreview: Sendable, Equatable {
    /// Selection rationale, including estimates or app validation evidence when available.
    public let decision: RoutingDecision
    /// Provider readiness after hard policy, quota, retry deadlines and shared budget checks.
    public let availability: RoutingAvailability
    /// Local input count when local preflight was available and permitted.
    public let localInputTokens: Int?
    /// Largest local input after reserving generation space. Nil if unavailable or the reserve alone exceeds capacity.
    public let localInputLimit: Int?
    /// Provider expected to start in the foreground. Nil when no whole-request dispatch is possible.
    public let firstRoute: InferenceRoute?
    /// Other permitted provider for recovery before any output is published.
    public let fallbackRoute: InferenceRoute?
    /// Secondary operation due on this request, if any. Recovery can reuse the same call.
    public let calibrationRoute: InferenceRoute?
    /// Shared cloud calls still available, or nil for an owner without a budget.
    public let remainingCloudCalls: Int?
    /// Error that prevents admission, such as a nonpositive request deadline in a synchronous preview.
    public let requestError: RoutingRequestError?
    /// Explains why no provider can start. Nil for a dispatchable request.
    public var blockedStatus: RoutingResultStatus? {
        if requestError != nil { return .unavailable }
        guard firstRoute == nil else { return nil }
        return availability.onDevice && !fitsLocal ? .requiresChunking : .unavailable
    }

    let fitsLocal: Bool

    /// Applies the executor's capacity guard even when a hard policy still names an unavailable route.
    init(decision: RoutingDecision, availability: RoutingAvailability, inputTokens: Int,
        localCapacity: Int, reserve: Int, calibrationRoute: InferenceRoute?, remainingCloudCalls: Int?,
        requestError: RoutingRequestError?) {
        self.decision = decision
        self.availability = availability
        self.requestError = requestError
        self.remainingCloudCalls = remainingCloudCalls
        self.calibrationRoute = calibrationRoute
        localInputTokens = availability.onDevice ? inputTokens : nil
        localInputLimit = availability.onDevice && localCapacity >= reserve ? localCapacity - reserve : nil
        fitsLocal = InferenceExecutor.fitsLocal(inputTokens: inputTokens, localCapacity: localCapacity, responseReserve: reserve)
        let local = requestError == nil && availability.onDevice && fitsLocal
        let cloud = requestError == nil && availability.cloud
        firstRoute = (decision.route == .cloud ? cloud : local) ? decision.route : nil
        fallbackRoute = local && cloud ? (decision.route == .cloud ? .onDevice : .cloud) : nil
    }
}

extension AdaptiveRouter {
    /// Inspects provider eligibility, recovery and calibration without spending a call or advancing cadence.
    public func preview(inputTokens: Int, localContextCapacity: Int, policy: RoutingPolicy = .automatic,
        workload: RoutingWorkload = .init(), availability: RoutingAvailability = .init(),
        deadline: RoutingDeadline? = nil, responseMode: RoutingResponseMode = .complete) -> RoutingPreview {
        preview(inputTokens: inputTokens, localContextCapacity: localContextCapacity, policy: policy,
            workload: workload, availability: availability, validationRule: nil,
            calibrationIdentifier: nil, deadline: deadline, responseMode: responseMode)
    }

    /// Inspects a complete-response request without executing its validator or either provider.
    public func preview<Value>(inputTokens: Int, localContextCapacity: Int, policy: RoutingPolicy = .automatic,
        workload: RoutingWorkload = .init(), availability: RoutingAvailability = .init(),
        validator: RoutingValidator<Value>) -> RoutingPreview {
        preview(inputTokens: inputTokens, localContextCapacity: localContextCapacity, policy: policy,
            workload: workload, availability: availability, deadline: nil, validator: validator)
    }

    /// Checks a validated request's deadline without invoking the validator or either provider.
    public func preview<Value>(inputTokens: Int, localContextCapacity: Int, policy: RoutingPolicy = .automatic,
        workload: RoutingWorkload = .init(), availability: RoutingAvailability = .init(),
        deadline: RoutingDeadline?, validator: RoutingValidator<Value>) -> RoutingPreview {
        preview(inputTokens: inputTokens, localContextCapacity: localContextCapacity, policy: policy,
            workload: workload, availability: availability, validationRule: validator.rule, calibrationIdentifier: nil,
            deadline: deadline)
    }
}
