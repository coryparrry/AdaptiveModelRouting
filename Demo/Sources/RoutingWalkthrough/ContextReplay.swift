import AdaptiveModelRouting
import Foundation

/// Compares two presets on the same synthetic traffic without invoking a model or reading system state.
func replayRoutingConditions() {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let wifi = PerformanceProfile.Connection(kind: .wifi)
    let hotspot = PerformanceProfile.Connection(kind: .wifi, expensive: true)

    /// The local provider starts quickly but has an uneven history of completion times.
    func history(_ local: [Double], on path: PerformanceProfile.Connection) -> PerformanceProfile {
        var profile = PerformanceProfile()
        for (index, seconds) in local.enumerated() {
            let date = now.addingTimeInterval(Double(index - local.count))
            profile.record(model: .onDevice, tokens: 100, seconds: seconds, connection: path,
                now: date, firstUpdateSeconds: 0.08)
            profile.record(model: .cloud, tokens: 100, seconds: 0.8, connection: path,
                now: date, firstUpdateSeconds: 0.65)
        }
        return profile
    }

    let uneven = history([1.2, 1.2, 1.2, 1.2, 0.1, 0.1], on: wifi)
    let chat = history([1, 1, 1], on: wifi)
    let metered = history([1, 1, 1], on: hotspot)

    /// Each line exercises the public policy and checks the expected reason for a change.
    func compare(_ label: String, _ profile: PerformanceProfile, path: PerformanceProfile.Connection,
        conditions: RoutingConditions = .init(), deadline: RoutingDeadline = .unlimited,
        mode: RoutingResponseMode = .complete, reason: RoutingReason) {
        /// Reuse all caller inputs when switching presets.
        func decision(_ preset: RoutingConfiguration) -> RoutingDecision {
            profile.decision(inputTokens: 100, localCapacity: 4096, connection: path, now: now,
                configuration: preset, conditions: conditions, deadline: deadline, responseMode: mode)
        }
        let fastest = decision(.fastest)
        let adaptive = decision(.adaptive)
        precondition(fastest.route != adaptive.route && adaptive.reason == reason)
        print("\(label) | \(fastest.route.rawValue) → \(adaptive.route.rawValue) | \(adaptive.reason.rawValue)")
        if let local = adaptive.assessment?.localFit, let cloud = adaptive.assessment?.cloudFit {
            print("  Within budget · local \(local.withinDeadline)/\(local.sampleCount) · cloud \(cloud.withinDeadline)/\(cloud.sampleCount)")
        }
        if let local = adaptive.assessment?.localStream, let cloud = adaptive.assessment?.cloudStream {
            print("  Median first update · local \(local.firstUpdateSeconds)s · cloud \(cloud.firstUpdateSeconds)s")
        }
    }

    print("\nSynthetic replay • Fastest → Adaptive • no provider calls")
    compare("One second left", uneven, path: wifi, deadline: .after(.seconds(1)), reason: .deadlineFit)
    compare("Streaming chat", chat, path: wifi, mode: .streaming, reason: .firstUpdate)
    compare("Personal hotspot", metered, path: hotspot, reason: .networkPressure)
    compare("Serious thermal pressure", uneven, path: wifi, conditions: .init(thermalPressure: true), reason: .thermalPressure)
    compare("Cloud already busy", chat, path: wifi, conditions: .init(cloudBusy: true), reason: .providerBusy)
}

/// Demonstrates why a reply estimate and a generation limit have different jobs.
func replayAnswerLength() {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let wifi = PerformanceProfile.Connection(kind: .wifi)
    let label = RoutingWorkload(expectedOutputTokens: 16, maximumResponseTokens: 256)
    let summary = RoutingWorkload(expectedOutputTokens: 192, maximumResponseTokens: 256)
    var profile = PerformanceProfile()
    // Record oldest first. An earlier clock reading would invalidate later observations.
    for step in 1...3 {
        let date = now.addingTimeInterval(Double(step - 4))
        for (work, local, cloud) in [(label, 0.4, 0.7), (summary, 3.5, 2.8)] {
            profile.record(model: .onDevice, tokens: 313, seconds: local, connection: wifi, now: date, workload: work)
            profile.record(model: .cloud, tokens: 313, seconds: cloud, connection: wifi, now: date, workload: work)
        }
        precondition(profile.samples.count == step * 4, "Each round must retain all previous timing pairs.")
    }
    print("\nSynthetic replies • same 313 input tokens and 256-token limit")
    for (name, work, expected) in [("Label", label, InferenceRoute.onDevice), ("Summary", summary, .cloud)] {
        let decision = profile.decision(inputTokens: 313, localCapacity: 4096, connection: wifi, now: now,
            configuration: .adaptive, workload: work)
        precondition(decision.route == expected)
        print("\(name) | \(work.expectedOutputTokens ?? 0) tokens expected | \(decision.route.rawValue)")
    }
}
