import AdaptiveModelRouting

/// Keeps the original callable signatures available to clients storing fully labelled references.
@MainActor
public func storeRouterReferences(_ core: AdaptiveRouter, _ apple: FoundationModelsRouter) {
    _ = AdaptiveRouter.init(directory:system:monitorConnection:configuration:persistence:calibrationIdentifier:)
    _ = RoutingWorkload.init(expectedOutputTokens:localSession:cloudSession:)
    _ = RoutingDecision.init(route:reason:localEstimate:cloudEstimate:)
    _ = core.choose(inputTokens:localCapacity:now:policy:workload:)
    _ = core.decision(inputTokens:localCapacity:now:policy:workload:availability:)
    _ = core.profile.choose(inputTokens:localCapacity:connection:now:configuration:policy:workload:lastCloudUse:)
    _ = core.profile.decision(inputTokens:localCapacity:connection:now:configuration:policy:workload:availability:lastCloudUse:)
    _ = FoundationModelsRouter.init(workload:instructions:configuration:options:cacheRoot:localModel:cloudModel:modelIdentifier:persistence:shouldFallback:)
    _ = apple.respond(to:policy:deadline:)
    _ = apple.respondDetailed(to:policy:deadline:onAttempt:)
    let _: @MainActor (String, String.Type, RoutingPolicy, RoutingDeadline?) async throws -> String =
        apple.respond(to:generating:policy:deadline:)
    let _: @MainActor (String, String.Type, RoutingPolicy, RoutingDeadline?, ((RoutingAttempt) -> Void)?) async throws -> RoutingResult<String> =
        apple.respondDetailed(to:generating:policy:deadline:onAttempt:)
}
