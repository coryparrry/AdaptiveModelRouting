import Foundation
import FoundationModels
import CryptoKit

/// App-facing failures when no permitted result exists or the output budget is invalid.
@available(iOS 27.0, macOS 27.0, *)
public enum FoundationModelsAdapterError: LocalizedError {
    case noResult(RoutingResultStatus)
    case invalidResponseLimit

    public var errorDescription: String? {
        switch self {
        case .noResult(.requiresChunking): "Split the input into smaller parts before trying again."
        case .noResult: "No permitted model is available for this request."
        case .invalidResponseLimit: "The maximum response length must be positive."
        }
    }
}

/// Ready-to-use Apple local/PCC routing with fresh sessions, native tokenization and typed output.
@available(iOS 27.0, macOS 27.0, *)
@MainActor
public final class FoundationModelsRouter {
    public let router: AdaptiveRouter
    let backend: any FoundationModelsBackend
    let instructions: String?
    private let options: GenerationOptions
    private let modelIdentifier: String
    private let expectedResponseTokens: Int?
    let shouldFallback: (InferenceRoute, any Error) -> Bool

    /// Exposes current learned timings without requiring the caller to navigate the core router.
    public var profile: PerformanceProfile { router.profile }
    /// Reports whether optional calibration is in memory, saved, unavailable or preserved for recovery.
    public var storageStatus: RoutingStorageStatus { router.storageStatus }
    /// Reports whether a secondary model is currently measuring a selected real request.
    public var isCalibrating: Bool { router.isCalibrating }
    /// Exposes the most recent secondary timing without retaining its answer.
    public var lastCalibrationAttempt: RoutingAttempt? { router.lastCalibrationAttempt }
    /// Waits for current paired calibration without starting another generation.
    public func waitForCalibration() async { await router.waitForCalibration() }
    /// Stops background inference when the consuming app suspends or leaves the workload.
    public func cancelCalibration() { router.cancelCalibration() }

    /// Clears this workload's timings and its owned metadata file when disk storage is enabled.
    public func resetProfile() throws { try router.resetProfile() }

    /// Changes calibration storage and removes the owned file by default when disabling disk persistence.
    public func setPersistence(_ value: RoutingPersistence, clearExistingCache: Bool = true) throws {
        try router.setPersistence(value, clearExistingCache: clearExistingCache)
    }

    /// Creates one named workload; PCC access still requires the consuming app's managed entitlement.
    /// Names are encoded as a single cache component so slashes and dot segments cannot escape the root.
    public convenience init(
        workload: String = "default", instructions: String? = nil,
        configuration: RoutingConfiguration = .fastest,
        options: GenerationOptions = .init(maximumResponseTokens: 512),
        cacheRoot: URL = AdaptiveRouter.defaultCacheDirectory.appendingPathComponent("AppleWorkloads", isDirectory: true),
        localModel: SystemLanguageModel? = nil,
        cloudModel: PrivateCloudComputeLanguageModel? = nil,
        modelIdentifier: String? = nil, persistence: RoutingPersistence = .disk,
        cloudBudget: RoutingCloudBudget? = nil,
        shouldFallback: @escaping (InferenceRoute, any Error) -> Bool = { _, error in isRetryable(error) }
    ) {
        let component = "workload-" + SHA256.hash(data: Data(workload.utf8)).map { String(format: "%02x", $0) }.joined()
        let router = AdaptiveRouter(directory: cacheRoot.appendingPathComponent(component), configuration: configuration,
            persistence: persistence, cloudBudget: cloudBudget)
        let identity = modelIdentifier ?? (localModel == nil && cloudModel == nil ? "apple-default-models" : UUID().uuidString)
        self.init(router: router, instructions: instructions, options: options,
            backend: AppleFoundationModelsBackend(local: localModel ?? .default, cloud: cloudModel), modelIdentifier: identity, shouldFallback: shouldFallback)
    }

    /// Injects SDK operations for deterministic tests without exposing a second public provider abstraction.
    init(router: AdaptiveRouter, instructions: String? = nil, options: GenerationOptions,
        backend: any FoundationModelsBackend, modelIdentifier: String = "apple-default-models",
        expectedResponseTokens: Int? = nil,
        shouldFallback: @escaping (InferenceRoute, any Error) -> Bool = { _, error in isRetryable(error) }) {
        self.router = router
        self.instructions = instructions
        self.options = options
        self.backend = backend
        self.modelIdentifier = modelIdentifier
        self.expectedResponseTokens = expectedResponseTokens
        self.shouldFallback = shouldFallback
    }

    /// Returns a view sharing this workload, budget and calibration, with an estimate for similar answers.
    /// The estimate is capped at the generation limit. A nonpositive value clears the estimate.
    /// This never changes generation options or the space reserved for the response.
    public func expectingResponseTokens(_ count: Int) -> FoundationModelsRouter {
        FoundationModelsRouter(router: router, instructions: instructions, options: options, backend: backend,
            modelIdentifier: modelIdentifier, expectedResponseTokens: count > 0 ? count : nil,
            shouldFallback: shouldFallback)
    }

    /// Maps explicit Apple transport, quota and service failures while preserving refusals and invalid requests.
    public static func isRetryable(_ error: any Error) -> Bool {
        if let error = error as? SystemLanguageModel.Error, case .assetsUnavailable = error { return true }
        if let error = error as? PrivateCloudComputeLanguageModel.Error {
            switch error {
            case .networkFailure, .quotaLimitReached, .serviceUnavailable: return true
            @unknown default: return false
            }
        }
        if let error = error as? LanguageModelError {
            switch error {
            case .timeout, .rateLimited: return true
            default: return false
            }
        }
        return InferenceExecutor.isRetryable(error)
    }

    /// Generates plain text or throws a typed no-result error; provider errors remain unchanged.
    public func respond(to prompt: String, policy: RoutingPolicy = .automatic, deadline: RoutingDeadline? = nil,
        validator: RoutingValidator<String>? = nil) async throws -> String {
        let result = try await respondDetailed(to: prompt, policy: policy, deadline: deadline, validator: validator)
        guard let value = result.value else { throw FoundationModelsAdapterError.noResult(result.status) }
        return value
    }

    /// Generates a concrete Generable type with schema-aware local context accounting.
    public func respond<Content: Generable>(to prompt: String, generating: Content.Type,
        policy: RoutingPolicy = .automatic, deadline: RoutingDeadline? = nil,
        validator: RoutingValidator<Content>? = nil) async throws -> Content {
        let result = try await respondDetailed(to: prompt, generating: generating, policy: policy, deadline: deadline, validator: validator)
        guard let value = result.value else { throw FoundationModelsAdapterError.noResult(result.status) }
        return value
    }

    /// Returns text with selection reason, actual route and content-free attempt timing.
    public func respondDetailed(to prompt: String, policy: RoutingPolicy = .automatic, deadline: RoutingDeadline? = nil,
        validator: RoutingValidator<String>? = nil, onAttempt: ((RoutingAttempt) -> Void)? = nil) async throws -> RoutingResult<String> {
        try await execute(prompt: prompt, schema: nil, policy: policy, deadline: deadline, validator: validator, onAttempt: onAttempt) { route, options in
            try await self.backend.text(route: route, prompt: prompt, instructions: self.instructions, options: options)
        }
    }

    /// Returns typed output with diagnostics, tokenizing the same schema supplied to generation.
    public func respondDetailed<Content: Generable>(to prompt: String, generating: Content.Type,
        policy: RoutingPolicy = .automatic, deadline: RoutingDeadline? = nil,
        validator: RoutingValidator<Content>? = nil, onAttempt: ((RoutingAttempt) -> Void)? = nil) async throws -> RoutingResult<Content> {
        try await execute(prompt: prompt, schema: Content.generationSchema, policy: policy, deadline: deadline, validator: validator, onAttempt: onAttempt) { route, options in
            try await self.backend.structured(route: route, prompt: prompt, instructions: self.instructions,
                options: options, generating: generating)
        }
    }

    /// Shares preflight and generation under the same request deadline and profile identity.
    private func execute<Value>(prompt: String, schema: GenerationSchema?, policy: RoutingPolicy,
        deadline: RoutingDeadline?, validator: RoutingValidator<Value>?, onAttempt: ((RoutingAttempt) -> Void)?,
        generate: @escaping @MainActor (InferenceRoute, GenerationOptions) async throws -> Value
    ) async throws -> RoutingResult<Value> {
        try await router.withRequest(deadline: deadline, onAttempt: onAttempt) { context in
            let prepared = try await self.prepare(prompt: prompt, schema: schema, policy: policy, context: context)
            let result = try await self.router.performDetailed(context: context, inputTokens: prepared.tokens,
                localContextCapacity: prepared.capacity, policy: policy,
                workload: prepared.workload, availability: prepared.availability, calibrationIdentifier: prepared.identity,
                cloudReadinessObserved: prepared.cloudReadinessObserved, validator: validator,
                shouldFallback: { self.shouldFallback($0, $1) },
                cloudPermission: { self.allowsCloud(policy: policy, calibration: $0) },
                localPermission: { self.backend.availability(for: .localOnly).onDevice },
                cloud: { _, _ in try await generate(.cloud, prepared.options) },
                onDevice: { _, _ in try await generate(.onDevice, prepared.options) })
            return try prepared.resolve(result)
        }
    }

    /// Rechecks current provider/quota eligibility without treating quota protection as a latency score.
    func availability(for policy: RoutingPolicy) -> RoutingAvailability {
        if !router.allowsCloudOnCurrentNetwork || router.cloudBudget?.remainingCalls == 0 {
            let local = policy != .cloudRequired && backend.availability(for: .localOnly).onDevice
            return .init(onDevice: local, cloud: false)
        }
        return backend.availability(for: policy).restricted(to: policy, conserveQuota: router.configuration.conserveCloudQuota)
    }

    /// Checks quota again at the last adapter boundary before an inference operation is created.
    func allowsCloud(policy: RoutingPolicy, calibration: Bool) -> Bool {
        let current = availability(for: policy)
        return current.cloud && (!calibration || current.permitsCloudCalibration)
    }

    /// Carries preflight eligibility and any local failure forward to the final dispatch decision.
    struct PreparedRequest {
        let tokens: Int
        let capacity: Int
        let workload: RoutingWorkload
        let availability: RoutingAvailability
        /// A budget or network restriction carries no information about provider readiness.
        let cloudReadinessObserved: Bool
        let options: GenerationOptions
        let identity: String
        let tokenizationError: (any Error)?

        /// Restores the tokenizer failure if the cloud fallback lost permission before it could run.
        func resolve<Value>(_ result: RoutingResult<Value>) throws -> RoutingResult<Value> {
            if result.attempts.isEmpty, let tokenizationError { throw tokenizationError }
            return result
        }
    }

    /// Accounts for local context only when permitted; tokenization failures cannot outlive the request.
    func prepare(prompt: String, schema: GenerationSchema?, policy: RoutingPolicy, context: RoutingRequestContext)
        async throws -> PreparedRequest {
        try context.checkActive()
        var options = options
        let limit = options.maximumResponseTokens ?? router.configuration.localResponseReserve
        guard limit > 0 else { throw FoundationModelsAdapterError.invalidResponseLimit }
        options.maximumResponseTokens = limit
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let schemaData = try schema.map { try encoder.encode($0) }
        let schemaKey = schemaData.map { $0.base64EncodedString() } ?? "text"
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unversioned"
        let identity = RoutingFingerprint.make([
            modelIdentifier, instructions ?? "", String(reflecting: options), schemaKey, appVersion,
        ])
        var availability = self.availability(for: policy)
        var tokens = 0
        var tokenizationError: (any Error)?
        if availability.onDevice {
            do { tokens = try await backend.inputTokens(prompt: prompt, instructions: instructions, schema: schema) }
            catch is CancellationError { throw CancellationError() }
            catch {
                try context.checkActive()
                let current = self.availability(for: policy)
                let retry = current.cloud && shouldFallback(.onDevice, error)
                try context.checkActive()
                guard retry else { throw error }
                tokenizationError = error
                availability = .init(onDevice: false, cloud: current.cloud, cloudQuota: current.cloudQuota)
            }
            let current = self.availability(for: policy)
            availability = .init(onDevice: availability.onDevice && current.onDevice,
                cloud: current.cloud, cloudQuota: current.cloudQuota)
        }
        try context.checkActive()
        // The unhinted representation keeps old caches usable. Hints never change the model identity.
        let workload = expectedResponseTokens.map { RoutingWorkload(expectedOutputTokens: $0, maximumResponseTokens: limit) }
            ?? RoutingWorkload(expectedOutputTokens: limit)
        return PreparedRequest(tokens: tokens, capacity: availability.onDevice ? backend.localContextCapacity : 0,
            workload: workload, availability: availability, cloudReadinessObserved: policy != .localOnly &&
                router.allowsCloudOnCurrentNetwork && router.cloudBudget?.remainingCalls != 0,
            options: options, identity: identity, tokenizationError: tokenizationError)
    }
}
