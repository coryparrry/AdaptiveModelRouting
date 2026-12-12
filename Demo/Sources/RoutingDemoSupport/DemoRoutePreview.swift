import AdaptiveModelRouting

/// Shares a single description of the stream between planning and generation.
@MainActor
struct DemoRequest {
    let owner: DemoRoutingOwner
    let prompt: String
    let policy: RoutingPolicy
    let deadline: RoutingDeadline
    var fixtureTokens: Int { max(1, (prompt.utf8.count + 3) / 4) }
    let fixtureCapacity = 8_192
    let fixtureWorkload = RoutingWorkload(expectedOutputTokens: 256)

    /// Asks the selected router to plan the same streaming workload without invoking a provider.
    func preview() async throws -> RoutingPreview {
        switch owner {
        case .apple(let apple):
            try await apple.preview(for: prompt, policy: policy, deadline: deadline, responseMode: .streaming)
        case .simulated(let core):
            core.preview(inputTokens: fixtureTokens, localContextCapacity: fixtureCapacity, policy: policy,
                workload: fixtureWorkload, deadline: deadline, responseMode: .streaming)
        }
    }
}

/// A point-in-time plan, separate from the last response and its actual attempts.
public struct DemoRoutePreview: Equatable, Sendable {
    public let first: String?
    public let fallback: String?
    public let calibration: String?
    public let reason: String
    public let context: String?

    /// A policy preference can still be blocked by readiness or capacity.
    init(_ plan: RoutingPreview, mode: DemoMode) {
        first = plan.firstRoute.map(mode.routeName)
        fallback = plan.fallbackRoute.map(mode.routeName)
        calibration = plan.calibrationRoute.map(mode.routeName)
        switch plan.blockedStatus {
        case .requiresChunking: reason = "Split the input into smaller parts"
        case .unavailable: reason = "No permitted model is available"
        default: reason = mode.reasonName(plan.decision.reason)
        }
        if let tokens = plan.localInputTokens, let limit = plan.localInputLimit {
            context = "\(tokens) of \(limit) local input tokens"
        } else {
            context = nil
        }
    }
}

extension DemoMode {
    var cloudName: String { self == .apple ? "PCC" : "Cloud" }
    var cloudCompletion: String { self == .apple ? "Completed with PCC" : "Completed in cloud" }

    /// Formats provider identity for the sample UI.
    func routeName(_ route: InferenceRoute) -> String { route == .onDevice ? "On device" : cloudName }

    /// Turns selection metadata into a concise explanation without exposing implementation state in the basic flow.
    func reasonName(_ reason: RoutingReason) -> String {
        switch reason {
        case .cloudRequired: "\(cloudName) required by policy"
        case .localOnly: "Local-only policy"
        case .cloudPreferred: "\(cloudName) preferred for this workload"
        case .localCalibration: "Measuring local speed"
        case .localFaster: "Local is meaningfully faster"
        case .offline: "Using the device while offline"
        case .cloudBackoff: "Recent failure on \(cloudName)"
        case .localBackoff: "Recent local failure"
        case .insufficientEvidence: "Collecting timings"
        case .cloudRefresh: "Checking \(cloudName) speed again"
        case .localUnavailable: "Local model not ready"
        case .cloudUnavailable: "\(cloudName) model not ready"
        case .localFirst: "Checking the local answer first"
        case .validationHistory: "Recent answers from \(cloudName) passed checks"
        case .deadlineFit: "More responses finished within the time left"
        case .recentTimeouts: "Other model repeatedly timed out"
        case .networkPressure: "Connection is weak or costly"
        case .thermalPressure: "Device is running hot"
        case .providerBusy: "This router is already using the other model"
        case .firstUpdate: "Earlier first update"
        case .cloudNetworkRestricted: "\(cloudName) requires unrestricted Wi-Fi or Ethernet"
        case .cloudBudgetExhausted: "\(cloudName) call budget spent"
        case .cloudQuotaConserved: "Conserving quota for \(cloudName)"
        case .localContextExceeded: "Input exceeds local context"
        case .noAvailableProvider: "No model is ready"
        }
    }
}
