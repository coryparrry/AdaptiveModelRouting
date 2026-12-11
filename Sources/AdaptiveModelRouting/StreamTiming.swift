import Foundation

extension RoutingAssessment {
    /// Median latencies, in seconds, from the same set of successful streams.
    public struct StreamTiming: Equatable, Sendable {
        public let firstUpdateSeconds: TimeInterval
        public let completionSeconds: TimeInterval
        public let sampleCount: Int

        /// Ignore older cache entries, complete responses and malformed timing pairs.
        init?(_ samples: ArraySlice<PerformanceProfile.Sample>, minimum: Int) {
            let streams = samples.compactMap { sample -> (first: Double, total: Double)? in
                guard let first = sample.firstUpdateSeconds, sample.seconds.isFinite, sample.seconds > 0,
                      first >= 0, first <= sample.seconds else { return nil }
                return (first, sample.seconds)
            }
            guard streams.count >= minimum else { return nil }
            firstUpdateSeconds = Self.median(streams.map(\.first))
            completionSeconds = Self.median(streams.map(\.total))
            sampleCount = streams.count
        }

        /// A single fast or stalled first update should not decide a provider switch.
        private static func median(_ values: [Double]) -> Double {
            let sorted = values.sorted()
            let middle = sorted.count / 2
            guard sorted.count.isMultiple(of: 2) else { return sorted[middle] }
            return sorted[middle - 1] / 2 + sorted[middle] / 2
        }
    }

    /// A better start must pay for a later finish. Preserve learning, refresh and deadline choices.
    func streamPreference(configuration: RoutingConfiguration, baseline: RoutingDecision) -> (InferenceRoute, RoutingReason)? {
        guard let localStream, let cloudStream,
              baseline.reason == .localFaster || baseline.reason == .cloudPreferred,
              localFit?.majority != false, cloudFit?.majority != false else { return nil }
        let preferLocal = baseline.route == .cloud
        let (current, alternative) = preferLocal ? (cloudStream, localStream) : (localStream, cloudStream)
        let headStart = current.firstUpdateSeconds - alternative.firstUpdateSeconds
        let extraWait = max(0, alternative.completionSeconds - current.completionSeconds)
        let netSaving = headStart - extraWait
        guard netSaving > 0, netSaving >= configuration.minimumFirstUpdateSavingSeconds else { return nil }
        if preferLocal {
            let margin = max(configuration.minimumLocalSavingSeconds,
                cloudStream.completionSeconds * configuration.minimumLocalSavingFraction)
            let spread = (baseline.localEstimate?.deviation ?? 0) + (baseline.cloudEstimate?.deviation ?? 0)
            guard netSaving >= margin + configuration.variabilityAllowance * spread else { return nil }
        }
        return (preferLocal ? .onDevice : .cloud, .firstUpdate)
    }
}
