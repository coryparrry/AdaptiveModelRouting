import Foundation

/// Constrains model quality independently of learned speed and provider health.
public nonisolated enum RoutingPolicy: Equatable, Sendable {
    /// Allows local calibration, selection and fallback when the app accepts local quality.
    case automatic
    /// Uses only cloud inference, including when offline, unavailable or failing.
    case cloudRequired
    /// Runs only local inference, without inspecting or invoking a cloud provider.
    case localOnly
}

/// Describes expected generation work without storing prompts or generated content.
public nonisolated struct RoutingWorkload: Codable, Equatable, Sendable {
    /// Distinguishes new sessions from sessions whose existing context can affect latency.
    public enum SessionState: String, Codable, Sendable { case fresh, reused }

    /// Expected response length; nil compares only against other unspecified lengths.
    public let expectedOutputTokens: Int?
    /// Generation cap reserved for local capacity even when a shorter response is expected.
    /// Custom providers must enforce their own generation limit.
    public let maximumResponseTokens: Int?
    /// The local provider's session state for this request.
    public let localSession: SessionState
    /// The cloud provider's session state for this request.
    public let cloudSession: SessionState

    /// Supplies an expected response length, an optional generation cap and each provider's session state.
    public init(
        expectedOutputTokens: Int? = nil, maximumResponseTokens: Int? = nil,
        localSession: SessionState = .fresh, cloudSession: SessionState = .fresh
    ) {
        if let expectedOutputTokens { precondition(expectedOutputTokens >= 0) }
        if let maximumResponseTokens { precondition(maximumResponseTokens >= 0) }
        self.expectedOutputTokens = expectedOutputTokens.map { min($0, maximumResponseTokens ?? $0) }
        self.maximumResponseTokens = maximumResponseTokens
        self.localSession = localSession
        self.cloudSession = cloudSession
    }

    /// Restores the same capped estimate as a new workload and rejects negative token counts.
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        /// Report the offending key before the initializer checks its preconditions.
        func tokenCount(_ key: CodingKeys) throws -> Int? {
            let count = try fields.decodeIfPresent(Int.self, forKey: key)
            if let count, count < 0 {
                throw DecodingError.dataCorruptedError(forKey: key, in: fields,
                    debugDescription: "Token counts must be nonnegative.")
            }
            return count
        }
        try self.init(expectedOutputTokens: tokenCount(.expectedOutputTokens),
            maximumResponseTokens: tokenCount(.maximumResponseTokens),
            localSession: fields.decode(SessionState.self, forKey: .localSession),
            cloudSession: fields.decode(SessionState.self, forKey: .cloudSession))
    }

    /// A likely response length never reduces the space needed for the full answer.
    func responseReserve(minimum: Int) -> Int {
        max(minimum, expectedOutputTokens ?? 0, maximumResponseTokens ?? 0)
    }

    /// Keeps explicit estimates separate from legacy cap-only observations and other generation limits.
    func isComparable(to other: Self, model: InferenceRoute, tolerance: Double = 0.25) -> Bool {
        let session = model == .cloud ? cloudSession : localSession
        let otherSession = model == .cloud ? other.cloudSession : other.localSession
        guard session == otherSession, maximumResponseTokens == other.maximumResponseTokens else { return false }
        switch (expectedOutputTokens, other.expectedOutputTokens) {
        case (nil, nil): return true
        case let (expected?, observed?):
            if expected == 0 { return observed == 0 }
            return ((1 - tolerance)...(1 + tolerance)).contains(Double(observed) / Double(expected))
        default: return false
        }
    }
}
