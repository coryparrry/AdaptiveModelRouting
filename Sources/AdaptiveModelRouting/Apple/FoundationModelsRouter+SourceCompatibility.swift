import Foundation
import FoundationModels

// Keep the original Apple method references usable alongside the validator overloads.
@available(iOS 27.0, macOS 27.0, *)
extension FoundationModelsRouter {
    /// Creates the original Apple workload without a shared cloud allowance.
    public convenience init(
        workload: String = "default", instructions: String? = nil,
        configuration: RoutingConfiguration = .fastest,
        options: GenerationOptions = .init(maximumResponseTokens: 512),
        cacheRoot: URL = AdaptiveRouter.defaultCacheDirectory.appendingPathComponent("AppleWorkloads", isDirectory: true),
        localModel: SystemLanguageModel? = nil,
        cloudModel: PrivateCloudComputeLanguageModel? = nil,
        modelIdentifier: String? = nil, persistence: RoutingPersistence = .disk,
        shouldFallback: @escaping (InferenceRoute, any Error) -> Bool = { _, error in isRetryable(error) }
    ) {
        self.init(workload: workload, instructions: instructions, configuration: configuration, options: options,
            cacheRoot: cacheRoot, localModel: localModel, cloudModel: cloudModel, modelIdentifier: modelIdentifier,
            persistence: persistence, cloudBudget: nil, shouldFallback: shouldFallback)
    }

    /// Generates text without an app-defined validator.
    public func respond(to prompt: String, policy: RoutingPolicy = .automatic, deadline: RoutingDeadline? = nil) async throws -> String {
        try await respond(to: prompt, policy: policy, deadline: deadline, validator: nil)
    }

    /// Generates typed content without an app-defined validator.
    public func respond<Content: Generable>(to prompt: String, generating: Content.Type,
        policy: RoutingPolicy = .automatic, deadline: RoutingDeadline? = nil) async throws -> Content {
        try await respond(to: prompt, generating: generating, policy: policy, deadline: deadline, validator: nil)
    }

    /// Generates text with the original attempt callback.
    public func respondDetailed(to prompt: String, policy: RoutingPolicy = .automatic, deadline: RoutingDeadline? = nil,
        onAttempt: ((RoutingAttempt) -> Void)? = nil) async throws -> RoutingResult<String> {
        try await respondDetailed(to: prompt, policy: policy, deadline: deadline, validator: nil, onAttempt: onAttempt)
    }

    /// Generates typed content with the original attempt callback.
    public func respondDetailed<Content: Generable>(to prompt: String, generating: Content.Type,
        policy: RoutingPolicy = .automatic, deadline: RoutingDeadline? = nil, onAttempt: ((RoutingAttempt) -> Void)? = nil) async throws -> RoutingResult<Content> {
        try await respondDetailed(to: prompt, generating: generating, policy: policy, deadline: deadline,
            validator: nil, onAttempt: onAttempt)
    }
}
