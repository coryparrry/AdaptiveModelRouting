import Foundation

/// Short-lived evidence from actual foreground expirations. No elapsed time is treated as a successful latency.
nonisolated struct DeadlineHistory: Sendable {
    /// A successful comparable call releases the preference even after recovery.
    enum Outcome { case succeeded, expired(Duration) }

    /// Counts are scoped to the current request size, response style, provider session and time budget.
    struct Counts {
        var local = 0
        var cloud = 0
    }

    /// Keeps the original time available to generation, excluding any preflight delay.
    private struct Miss: Sendable {
        let tokens: Int
        let workload: RoutingWorkload
        let mode: RoutingResponseMode
        let budget: Duration
        let date: Date

        /// Match the same input and output neighborhood as successful latency estimates.
        func matches(model: InferenceRoute, tokens: Int, workload: RoutingWorkload, mode: RoutingResponseMode,
            tolerance: Double) -> Bool {
            guard tokens > 0, self.mode == mode else { return false }
            let ratio = Double(self.tokens) / Double(tokens)
            return ((1 - tolerance)...(1 + tolerance)).contains(ratio) &&
                workload.isComparable(to: self.workload, model: model, tolerance: tolerance)
        }
    }

    private var misses: [InferenceRoute: [Miss]] = [:]
    private var cloudConnection: PerformanceProfile.Connection?

    /// Cloud timeouts on a previous connection cannot affect a new path.
    mutating func clearCloud() {
        misses[.cloud] = nil
        cloudConnection = nil
    }

    /// Records only the admitted foreground provider. Probes have their own independent deadlines.
    mutating func record(_ outcome: Outcome, model: InferenceRoute, tokens: Int, workload: RoutingWorkload,
        mode: RoutingResponseMode, connection: PerformanceProfile.Connection, now: Date, tolerance: Double) {
        guard tokens > 0 else { return }
        if case .succeeded = outcome, misses[model] == nil { return }
        if model == .cloud, cloudConnection != connection {
            clearCloud()
            cloudConnection = connection
        }
        switch outcome {
        case .succeeded:
            misses[model]?.removeAll {
                $0.matches(model: model, tokens: tokens, workload: workload, mode: mode, tolerance: tolerance)
            }
        case .expired(let budget):
            guard budget > .zero else { return }
            let miss = Miss(tokens: tokens, workload: workload, mode: mode, budget: budget, date: now)
            misses[model, default: []].append(miss)
            if misses[model, default: []].count > 128 { misses[model]?.removeFirst() }
        }
    }

    /// Use a small allowance for jitter between planning and dispatch, capped at 50 ms or 5% of the budget.
    func counts(tokens: Int, workload: RoutingWorkload, mode: RoutingResponseMode, deadline: RoutingDeadline,
        connection: PerformanceProfile.Connection, now: Date, configuration: RoutingConfiguration) -> Counts {
        guard configuration.factors.contains(.deadline), case .after(let remaining) = deadline,
              remaining > .zero, !misses.isEmpty else { return .init() }
        let minimum = remaining - min(remaining / 20, .milliseconds(50))
        let lifetime = min(300, configuration.sampleLifetime)
        /// Recent timeouts under a much shorter deadline say nothing about the current allowance.
        func count(_ model: InferenceRoute) -> Int {
            misses[model, default: []].count { miss in
                let age = now.timeIntervalSince(miss.date)
                return age >= 0 && age < lifetime && miss.budget >= minimum &&
                    miss.matches(model: model, tokens: tokens, workload: workload, mode: mode,
                        tolerance: configuration.sizeTolerance)
            }
        }
        return .init(local: count(.onDevice), cloud: connection == cloudConnection ? count(.cloud) : 0)
    }
}
