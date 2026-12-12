import Foundation

/// An app-defined acceptance check for a complete provider response.
///
/// Validation starts with the device when both providers are eligible. Returning false
/// discards the answer and permits a single sequential retry under automatic policy.
/// Use a short, deterministic check and change the identifier when its meaning changes.
public nonisolated struct RoutingValidator<Value>: Sendable {
    let rule: ValidationRule
    let accepts: @MainActor @Sendable (Value) -> Bool

    /// Prefer cloud after consecutive comparable local rejections and a recent accepted
    /// cloud answer. Once evidence ages out, a new request tries local again.
    /// The history is bounded to 128 observations per provider.
    public init(id: String, rejectionThreshold: Int = 2, evidenceLifetime: TimeInterval = 300,
        accepts: @escaping @MainActor @Sendable (Value) -> Bool) {
        precondition(!id.isEmpty)
        precondition((1...128).contains(rejectionThreshold))
        precondition(evidenceLifetime.isFinite && evidenceLifetime > 0)
        rule = ValidationRule(key: RoutingFingerprint.make([id]), threshold: rejectionThreshold, lifetime: evidenceLifetime)
        self.accepts = accepts
    }
}

/// Comparable validation outcomes behind a local-first or learned cloud preference.
public nonisolated struct RoutingValidationEvidence: Equatable, Sendable {
    /// Consecutive recent local rejections among comparable requests. A comparable local acceptance ends the streak.
    public let consecutiveLocalRejections: Int
    /// The latest comparable cloud verdict, or nil when there is no recent evidence.
    public let lastCloudAccepted: Bool?
}

/// No acceptable answer was recovered after the indicated provider returned rejected content.
public nonisolated struct RoutingValidationError: LocalizedError, Equatable, Sendable {
    /// Last provider whose answer failed the app's check. The answer is discarded.
    public let route: InferenceRoute
    public var errorDescription: String? { "The generated answer did not pass validation." }
}

/// Keeps router-produced rejection distinct from any error a nested provider might throw.
struct RejectedOutput: Error {
    let route: InferenceRoute
}

/// Only the digest and thresholds are needed to preview a decision.
nonisolated struct ValidationRule: Sendable {
    let key: String
    let threshold: Int
    let lifetime: TimeInterval
}

/// Stores content-free validation evidence separately from latency and transport health.
nonisolated struct ValidationHistory: Codable, Sendable {
    /// A verdict is scoped to the validator, request size and provider session state.
    private struct Observation: Codable, Sendable {
        let key: String
        let tokens: Int
        let workload: RoutingWorkload
        let date: Date
        let accepted: Bool
    }

    private var local: [Observation] = []
    private var cloud: [Observation] = []

    /// Bounds each lane independently so frequent cloud successes cannot evict local evidence.
    mutating func record(_ accepted: Bool, model: InferenceRoute, rule: ValidationRule,
        tokens: Int, workload: RoutingWorkload, now: Date) {
        let entry = Observation(key: rule.key, tokens: tokens, workload: workload, date: now, accepted: accepted)
        if model == .cloud {
            cloud.append(entry)
            if cloud.count > 128 { cloud.removeFirst(cloud.count - 128) }
        } else {
            local.append(entry)
            if local.count > 128 { local.removeFirst(local.count - 128) }
        }
    }

    /// Restores prior observations underneath any newer checks performed while storage was inaccessible.
    mutating func append(_ newer: Self) {
        local = Array((local + newer.local).suffix(128))
        cloud = Array((cloud + newer.cloud).suffix(128))
    }

    /// Uses completion order for ties and excludes future, stale and unrelated observations.
    func decision(rule: ValidationRule, tokens: Int, workload: RoutingWorkload, now: Date,
        configuration: RoutingConfiguration) -> RoutingDecision {
        let tolerance = configuration.sizeTolerance
        let lifetime = min(configuration.sampleLifetime, rule.lifetime)
        /// Selects the same neighborhood of inputs and expected responses as the latency predictor.
        func matches(_ observation: Observation, model: InferenceRoute) -> Bool {
            guard tokens > 0, observation.key == rule.key else { return false }
            let age = now.timeIntervalSince(observation.date)
            let ratio = Double(observation.tokens) / Double(tokens)
            return age >= 0 && age < lifetime && ((1 - tolerance)...(1 + tolerance)).contains(ratio)
                && workload.isComparable(to: observation.workload, model: model, tolerance: tolerance)
        }
        var rejections = 0
        for observation in local.reversed() where matches(observation, model: .onDevice) {
            if observation.accepted { break }
            rejections += 1
        }
        let accepted = cloud.last { matches($0, model: .cloud) }?.accepted
        let useCloud = rejections >= rule.threshold && accepted == true
        return .init(route: useCloud ? .cloud : .onDevice, reason: useCloud ? .validationHistory : .localFirst,
            validationEvidence: .init(consecutiveLocalRejections: rejections, lastCloudAccepted: accepted))
    }
}
