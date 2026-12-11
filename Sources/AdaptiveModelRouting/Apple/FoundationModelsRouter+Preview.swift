import Foundation
import FoundationModels

@available(iOS 27.0, macOS 27.0, *)
extension FoundationModelsRouter {
    /// Checks readiness and counts the local transcript when permitted, without generating an answer.
    public func preview(for prompt: String, policy: RoutingPolicy = .automatic, deadline: RoutingDeadline? = nil,
        validator: RoutingValidator<String>? = nil) async throws -> RoutingPreview {
        try await preview(prompt: prompt, schema: nil, policy: policy, deadline: deadline,
            responseMode: .complete, validationRule: validator?.rule)
    }

    /// Previews delivery-specific selection for an unvalidated text request.
    public func preview(for prompt: String, policy: RoutingPolicy = .automatic, deadline: RoutingDeadline? = nil,
        responseMode: RoutingResponseMode) async throws -> RoutingPreview {
        try await preview(prompt: prompt, schema: nil, policy: policy, deadline: deadline,
            responseMode: responseMode, validationRule: nil)
    }

    /// Includes the response schema in token accounting without replacing the active workload's history.
    public func preview<Content: Generable>(for prompt: String, generating: Content.Type,
        policy: RoutingPolicy = .automatic, deadline: RoutingDeadline? = nil,
        validator: RoutingValidator<Content>? = nil) async throws -> RoutingPreview {
        try await preview(prompt: prompt, schema: Content.generationSchema, policy: policy, deadline: deadline,
            responseMode: .complete, validationRule: validator?.rule)
    }

    /// Previews delivery-specific selection with the same schema as the structured request.
    public func preview<Content: Generable>(for prompt: String, generating: Content.Type,
        policy: RoutingPolicy = .automatic, deadline: RoutingDeadline? = nil,
        responseMode: RoutingResponseMode) async throws -> RoutingPreview {
        try await preview(prompt: prompt, schema: Content.generationSchema, policy: policy, deadline: deadline,
            responseMode: responseMode, validationRule: nil)
    }

    /// Reuses bounded generation preflight and preserves tokenizer errors when recovery is unavailable.
    private func preview(prompt: String, schema: GenerationSchema?, policy: RoutingPolicy,
        deadline: RoutingDeadline?, responseMode: RoutingResponseMode, validationRule: ValidationRule?) async throws -> RoutingPreview {
        try await router.withRequest(deadline: deadline, onAttempt: nil) { context in
            let request = try await self.prepare(prompt: prompt, schema: schema, policy: policy, context: context)
            let preview = self.router.preview(inputTokens: request.tokens, localContextCapacity: request.capacity,
                policy: policy, workload: .init(expectedOutputTokens: request.options.maximumResponseTokens),
                availability: request.availability, validationRule: validationRule,
                calibrationIdentifier: request.identity, deadline: context.remainingDeadline, responseMode: responseMode)
            if preview.firstRoute == nil, let error = request.tokenizationError { throw error }
            return preview
        }
    }
}
