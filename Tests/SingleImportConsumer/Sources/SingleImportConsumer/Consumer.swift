import AdaptiveModelRouting

/// Compiles owned custom streaming through the same product/import without requiring another SDK adapter.
@MainActor
public func streamOwnedProviderExample() -> AsyncThrowingStream<RoutingStreamEvent<String>, any Error> {
    let router = AdaptiveRouter(monitorConnection: false, persistence: .memoryOnly)
    return router.streamOwned(inputTokens: 100, localContextCapacity: 8_192,
        cloud: { RoutingProviderStream { $0.yield("cloud") } },
        onDevice: { RoutingProviderStream { $0.yield("local") } })
}

/// Compiles the adapter, explicit configuration and detailed result through one package product and import.
@MainActor
public func generateSummary(_ prompt: String) async throws -> RoutingResult<String> {
    let configuration = RoutingConfiguration(customizing: .qualityFirst, failureBackoff: 120,
        calibration: .paired(refreshEvery: 8, timeout: .seconds(20)),
        conserveCloudQuota: true, predictionHalfLife: 300)
    let router = FoundationModelsRouter(workload: "single-import-summary", instructions: "Summarize clearly.",
        configuration: configuration, options: .init(maximumResponseTokens: 512))
    let quota: CloudQuotaStatus = .approachingLimit
    _ = RoutingAvailability(cloudQuota: quota)
    let result = try await router.respondDetailed(to: prompt)
    await router.waitForCalibration()
    _ = router.lastCalibrationAttempt
    router.cancelCalibration()
    return result
}

/// Compiles hard local privacy, deadline customization, memory-only storage and streaming with the same single import.
@MainActor
public func streamPrivateSummary(_ prompt: String) -> AsyncThrowingStream<RoutingStreamEvent<String>, any Error> {
    let router = FoundationModelsRouter(workload: "private-summary", persistence: .memoryOnly)
    return router.stream(to: prompt, policy: .localOnly, deadline: .after(.seconds(10)))
}

/// Uses the same app validator in the core preview and Apple generation through one import.
@MainActor
public func classify(_ prompt: String, budget: RoutingCloudBudget) async throws -> RoutingResult<String> {
    let validator = RoutingValidator<String>(id: "inbox-labels-v1") { ["personal", "work", "other"].contains($0) }
    let router = FoundationModelsRouter(workload: "inbox-labels",
        instructions: "Return just one label: personal, work, or other.", cloudBudget: budget)
    let preview = try await router.preview(for: prompt, validator: validator)
    _ = preview.firstRoute
    let result = try await router.respondDetailed(to: prompt, validator: validator)
    _ = result.decision.validationEvidence?.consecutiveLocalRejections
    return result
}

/// Uses the same no-inference policy preview on a custom router and the native Apple adapter.
@MainActor
public func adaptivePreview(for prompt: String) async throws -> RoutingAssessment? {
    let settings = RoutingConfiguration(customizing: .adaptive, calibration: .singleProvider,
        cloudNetwork: .unrestrictedWiFiOrWired, minimumFirstUpdateSavingSeconds: 0.15)
    let core = AdaptiveRouter(configuration: settings, persistence: .memoryOnly)
    let deadline = RoutingDeadline.after(.seconds(2))
    let plan = core.preview(inputTokens: 100, localContextCapacity: 4096,
        workload: .init(expectedOutputTokens: 64, maximumResponseTokens: 512),
        deadline: deadline, responseMode: .streaming)
    _ = plan.decision.assessment?.cloudFit?.withinDeadline
    _ = plan.decision.assessment?.localStream?.firstUpdateSeconds
    core.applySelectionPreset(.init(factors: [.network, .deadline, .device, .providerLoad, .firstUpdate]))
    let apple = FoundationModelsRouter(workload: "chat", configuration: settings, persistence: .memoryOnly)
    return try await apple.expectingResponseTokens(64)
        .preview(for: prompt, deadline: deadline, responseMode: .streaming).decision.assessment
}
