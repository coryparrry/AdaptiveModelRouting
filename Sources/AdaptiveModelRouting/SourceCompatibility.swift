import Foundation

// A Swift default argument works at a call site, but it cannot be dropped from a stored
// function value. These overloads preserve fully labelled 0.3.0 references and forward
// to the same implementations as requests with explicit validators or adaptive inputs.
extension AdaptiveRouter {
    /// Creates an owner without a shared cloud allowance.
    public convenience init(
        directory: URL = AdaptiveRouter.defaultCacheDirectory,
        system: String = ProcessInfo.processInfo.operatingSystemVersionString,
        monitorConnection: Bool = true,
        configuration: RoutingConfiguration = .fastest,
        persistence: RoutingPersistence = .disk, calibrationIdentifier: String? = nil
    ) {
        self.init(directory: directory, system: system, monitorConnection: monitorConnection,
            configuration: configuration, persistence: persistence, calibrationIdentifier: calibrationIdentifier,
            cloudBudget: nil)
    }

    /// Chooses a provider for a complete response with the configured deadline.
    public func choose(
        inputTokens: Int, localCapacity: Int, now: Date = .now,
        policy: RoutingPolicy = .automatic, workload: RoutingWorkload = .init()
    ) -> InferenceRoute {
        choose(inputTokens: inputTokens, localCapacity: localCapacity, now: now, policy: policy,
            workload: workload, responseMode: .complete)
    }

    /// Explains a complete-response choice using the configured deadline.
    public func decision(
        inputTokens: Int, localCapacity: Int, now: Date = .now,
        policy: RoutingPolicy = .automatic, workload: RoutingWorkload = .init(),
        availability: RoutingAvailability = .init()
    ) -> RoutingDecision {
        decision(inputTokens: inputTokens, localCapacity: localCapacity, now: now, policy: policy,
            workload: workload, availability: availability, responseMode: .complete)
    }

    /// Runs the original provider operation without a response validator.
    public func respond<Value>(
        inputTokens: Int, localContextCapacity: Int,
        policy: RoutingPolicy = .automatic, workload: RoutingWorkload = .init(),
        deadline: RoutingDeadline? = nil,
        shouldFallback: @escaping @MainActor (InferenceRoute, any Error) -> Bool = { _, error in InferenceExecutor.isRetryable(error) },
        cloud: @escaping @MainActor () async throws -> Value?, onDevice: @escaping @MainActor () async throws -> Value
    ) async throws -> Value? {
        try await respond(inputTokens: inputTokens, localContextCapacity: localContextCapacity, policy: policy,
            workload: workload, deadline: deadline, validator: nil,
            shouldFallback: shouldFallback, cloud: cloud, onDevice: onDevice)
    }

    /// Forwards the original attempt observer and fallback policy without a response validator.
    public func respondDetailed<Value>(
        inputTokens: Int, localContextCapacity: Int,
        policy: RoutingPolicy = .automatic, workload: RoutingWorkload = .init(),
        availability: RoutingAvailability = .init(), deadline: RoutingDeadline? = nil,
        shouldFallback: @escaping @MainActor (InferenceRoute, any Error) -> Bool = { _, error in InferenceExecutor.isRetryable(error) },
        onAttempt: ((RoutingAttempt) -> Void)? = nil,
        cloud: @escaping @MainActor () async throws -> Value?, onDevice: @escaping @MainActor () async throws -> Value
    ) async throws -> RoutingResult<Value> {
        try await respondDetailed(inputTokens: inputTokens, localContextCapacity: localContextCapacity, policy: policy,
            workload: workload, availability: availability, deadline: deadline, validator: nil,
            shouldFallback: shouldFallback, onAttempt: onAttempt, cloud: cloud, onDevice: onDevice)
    }
}

extension PerformanceProfile {
    /// Replays a complete response without additional device conditions.
    public func choose(
        inputTokens: Int, localCapacity: Int, connection: Connection, now: Date,
        configuration: RoutingConfiguration = .fastest,
        policy: RoutingPolicy = .automatic, workload: RoutingWorkload = .init(), lastCloudUse: Date? = nil
    ) -> InferenceRoute {
        choose(inputTokens: inputTokens, localCapacity: localCapacity, connection: connection, now: now,
            configuration: configuration, policy: policy, workload: workload, lastCloudUse: lastCloudUse,
            responseMode: .complete)
    }

    /// Explains a replay without additional device conditions.
    public func decision(
        inputTokens: Int, localCapacity: Int, connection: Connection, now: Date,
        configuration: RoutingConfiguration = .fastest, policy: RoutingPolicy = .automatic,
        workload: RoutingWorkload = .init(), availability: RoutingAvailability = .init(), lastCloudUse: Date? = nil
    ) -> RoutingDecision {
        decision(inputTokens: inputTokens, localCapacity: localCapacity, connection: connection, now: now,
            configuration: configuration, policy: policy, workload: workload, availability: availability,
            lastCloudUse: lastCloudUse, responseMode: .complete)
    }

    /// Records a completion without a first-update measurement.
    public mutating func record(
        model: InferenceRoute, tokens: Int, seconds: Double,
        connection: Connection, now: Date, workload: RoutingWorkload = .init(),
        configuration: RoutingConfiguration = .fastest
    ) {
        record(model: model, tokens: tokens, seconds: seconds, connection: connection, now: now,
            workload: workload, configuration: configuration, firstUpdateSeconds: nil)
    }
}

extension RoutingWorkload {
    /// Describes the expected output with no separate generation cap.
    public init(
        expectedOutputTokens: Int? = nil,
        localSession: SessionState = .fresh, cloudSession: SessionState = .fresh
    ) {
        self.init(expectedOutputTokens: expectedOutputTokens, maximumResponseTokens: nil,
            localSession: localSession, cloudSession: cloudSession)
    }
}

extension RoutingDecision {
    /// Creates a selection with latency evidence only.
    public init(route: InferenceRoute, reason: RoutingReason,
        localEstimate: RoutingEstimate? = nil, cloudEstimate: RoutingEstimate? = nil) {
        self.init(route: route, reason: reason, localEstimate: localEstimate, cloudEstimate: cloudEstimate, assessment: nil)
    }
}

extension RoutingConfiguration {
    /// Preserves the original initializer for factories with fully specified latency settings.
    public init(
        localResponseReserve: Int = RoutingConfiguration.fastest.localResponseReserve,
        minimumLocalSavingSeconds: TimeInterval = RoutingConfiguration.fastest.minimumLocalSavingSeconds,
        minimumLocalSavingFraction: Double = RoutingConfiguration.fastest.minimumLocalSavingFraction,
        slowCloudAfter: Duration = RoutingConfiguration.fastest.slowCloudAfter,
        minimumSamples: Int = RoutingConfiguration.fastest.minimumSamples,
        predictionSampleLimit: Int = RoutingConfiguration.fastest.predictionSampleLimit,
        sizeTolerance: Double = RoutingConfiguration.fastest.sizeTolerance,
        failureBackoff: TimeInterval = RoutingConfiguration.fastest.failureBackoff,
        cloudRetryInterval: TimeInterval = RoutingConfiguration.fastest.cloudRetryInterval,
        localRefreshInterval: TimeInterval = RoutingConfiguration.fastest.localRefreshInterval,
        sampleLifetime: TimeInterval = RoutingConfiguration.fastest.sampleLifetime,
        variabilityAllowance: Double = RoutingConfiguration.fastest.variabilityAllowance,
        requestDeadline: RoutingDeadline = RoutingConfiguration.fastest.requestDeadline,
        calibration: RoutingCalibration = RoutingConfiguration.fastest.calibration,
        conserveCloudQuota: Bool = RoutingConfiguration.fastest.conserveCloudQuota,
        predictionHalfLife: TimeInterval = RoutingConfiguration.fastest.predictionHalfLife
    ) {
        self.init(localResponseReserve: localResponseReserve, minimumLocalSavingSeconds: minimumLocalSavingSeconds,
            minimumLocalSavingFraction: minimumLocalSavingFraction, slowCloudAfter: slowCloudAfter,
            minimumSamples: minimumSamples, predictionSampleLimit: predictionSampleLimit, sizeTolerance: sizeTolerance,
            failureBackoff: failureBackoff, cloudRetryInterval: cloudRetryInterval, localRefreshInterval: localRefreshInterval,
            sampleLifetime: sampleLifetime, variabilityAllowance: variabilityAllowance, requestDeadline: requestDeadline,
            calibration: calibration, conserveCloudQuota: conserveCloudQuota, predictionHalfLife: predictionHalfLife, factors: [])
    }

    /// Preserves all newer settings on the preset when only the original overrides are supplied.
    public init(customizing preset: Self, localResponseReserve: Int? = nil,
        minimumLocalSavingSeconds: TimeInterval? = nil, minimumLocalSavingFraction: Double? = nil,
        slowCloudAfter: Duration? = nil, minimumSamples: Int? = nil, predictionSampleLimit: Int? = nil,
        sizeTolerance: Double? = nil, failureBackoff: TimeInterval? = nil,
        cloudRetryInterval: TimeInterval? = nil, localRefreshInterval: TimeInterval? = nil,
        sampleLifetime: TimeInterval? = nil, variabilityAllowance: Double? = nil,
        requestDeadline: RoutingDeadline? = nil, calibration: RoutingCalibration? = nil,
        conserveCloudQuota: Bool? = nil, predictionHalfLife: TimeInterval? = nil
    ) {
        self.init(customizing: preset, localResponseReserve: localResponseReserve,
            minimumLocalSavingSeconds: minimumLocalSavingSeconds, minimumLocalSavingFraction: minimumLocalSavingFraction,
            slowCloudAfter: slowCloudAfter, minimumSamples: minimumSamples, predictionSampleLimit: predictionSampleLimit,
            sizeTolerance: sizeTolerance, failureBackoff: failureBackoff, cloudRetryInterval: cloudRetryInterval,
            localRefreshInterval: localRefreshInterval, sampleLifetime: sampleLifetime, variabilityAllowance: variabilityAllowance,
            requestDeadline: requestDeadline, calibration: calibration, conserveCloudQuota: conserveCloudQuota,
            predictionHalfLife: predictionHalfLife, factors: nil)
    }
}
