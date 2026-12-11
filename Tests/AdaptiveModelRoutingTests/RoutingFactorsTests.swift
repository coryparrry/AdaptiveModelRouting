import Foundation
import XCTest
import AdaptiveModelRouting

/// Replays content-free histories through the public selection API.
final class RoutingFactorsTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let wifi = PerformanceProfile.Connection(kind: .wifi)

    /// Supplies ordered observations without reference to a wall clock or real network.
    private func profile(_ local: [Double], _ cloud: [Double],
        connection: PerformanceProfile.Connection? = nil) -> PerformanceProfile {
        var history = PerformanceProfile()
        XCTAssertEqual(local.count, cloud.count)
        for (index, pair) in zip(local, cloud).enumerated() {
            let date = now.addingTimeInterval(Double(index - local.count))
            history.record(model: .onDevice, tokens: 100, seconds: pair.0, connection: connection ?? wifi, now: date)
            history.record(model: .cloud, tokens: 100, seconds: pair.1, connection: connection ?? wifi, now: date)
        }
        return history
    }

    /// Two recent fast outliers make the weighted prediction look good even after four misses.
    func testDeadlineSeparatesTypicalFinishFromWeightedLatencyInEitherDirection() throws {
        let bursty = [1.2, 1.2, 1.2, 1.2, 0.1, 0.1]
        let stable = Array(repeating: 0.8, count: 6)
        for localStable in [false, true] {
            let history = localStable ? profile(stable, bursty) : profile(bursty, stable)
            let steady: InferenceRoute = localStable ? .onDevice : .cloud
            let baseline = history.decision(inputTokens: 100, localCapacity: 500, connection: wifi, now: now)
            XCTAssertNotEqual(baseline.route, steady)
            XCTAssertNil(baseline.assessment)
            let selected = history.decision(inputTokens: 100, localCapacity: 500, connection: wifi, now: now,
                configuration: .adaptive, deadline: .after(.seconds(1)))
            XCTAssertEqual(selected.route, steady)
            XCTAssertEqual(selected.reason, .deadlineFit)
            XCTAssertEqual(selected.localEstimate, baseline.localEstimate)
            XCTAssertEqual(selected.cloudEstimate, baseline.cloudEstimate)
            let signals = try XCTUnwrap(selected.assessment)
            XCTAssertEqual(signals.localFit?.withinDeadline, localStable ? 6 : 2)
            XCTAssertEqual(signals.cloudFit?.withinDeadline, localStable ? 2 : 6)
            XCTAssertTrue(signals.defersCalibration)
            for deadline in [RoutingDeadline.unlimited, .after(.seconds(2))] {
                XCTAssertEqual(history.choose(inputTokens: 100, localCapacity: 500, connection: wifi, now: now,
                    configuration: .adaptive, deadline: deadline), baseline.route)
            }
        }
    }

    /// Exercise every combination of hit counts, including ties, exact cutoffs and small windows.
    func testDeadlineFitProperty() {
        var cases = 0
        for count in 1...9 {
            for localHits in 0...count {
                for cloudHits in 0...count {
                    cases += 1
                    /// Exact deadline equality is a miss, matching the request runtime.
                    func samples(_ hits: Int) -> [Double] {
                        (0..<count).map { $0 < hits ? 0.499 : 0.5 }
                    }
                    let history = profile(samples(localHits), samples(cloudHits))
                    let settings = RoutingConfiguration(predictionSampleLimit: 9,
                        requestDeadline: .after(.milliseconds(500)), factors: [.deadline])
                    let decision = history.decision(inputTokens: 100, localCapacity: 500, connection: wifi,
                        now: now, configuration: settings)
                    let separates = count >= 3 && (localHits > count / 2) != (cloudHits > count / 2)
                    XCTAssertEqual(decision.reason == .deadlineFit, separates)
                    if separates { XCTAssertEqual(decision.route, localHits > cloudHits ? .onDevice : .cloud) }
                    XCTAssertEqual(decision.assessment?.localFit?.withinDeadline, count >= 3 ? localHits : nil)
                    XCTAssertEqual(decision.assessment?.cloudFit?.withinDeadline, count >= 3 ? cloudHits : nil)
                }
            }
        }
        XCTAssertEqual(cases, 384)
    }

    /// Only recent comparable successes qualify, including output size, session, path and age.
    func testDeadlineUsesOnlyTheBoundedPredictionWindow() {
        var history = profile([0.2, 0.2, 0.2, 1, 1, 1], [1, 1, 1, 0.2, 0.2, 0.2])
        for model in [InferenceRoute.cloud, .onDevice] {
            let noise: Double = model == .cloud ? 1 : 0.2
            for _ in 0..<4 {
                history.record(model: model, tokens: 200, seconds: noise, connection: wifi, now: now)
                history.record(model: model, tokens: 100, seconds: noise, connection: wifi, now: now,
                    workload: .init(expectedOutputTokens: 100))
                history.record(model: model, tokens: 100, seconds: noise, connection: wifi, now: now,
                    workload: .init(localSession: .reused, cloudSession: .reused))
                history.record(model: .cloud, tokens: 100, seconds: 1, connection: .init(kind: .wired), now: now)
            }
        }
        let config = RoutingConfiguration(predictionSampleLimit: 3, sampleLifetime: 10, factors: [.deadline])
        let decision = history.decision(inputTokens: 100, localCapacity: 500, connection: wifi, now: now,
            configuration: config, deadline: .after(.milliseconds(500)))
        XCTAssertEqual(decision.reason, .deadlineFit)
        XCTAssertEqual(decision.assessment?.localFit?.withinDeadline, 0)
        XCTAssertEqual(decision.assessment?.cloudFit?.withinDeadline, 3)
        let expired = history.decision(inputTokens: 100, localCapacity: 500, connection: wifi,
            now: now.addingTimeInterval(11), configuration: config, deadline: .after(.milliseconds(500)))
        XCTAssertNil(expired.assessment?.localFit)
        XCTAssertNil(expired.assessment?.cloudFit)
    }

    /// A preset can be narrowed to any subset, including no automatic preference at all.
    func testFactorPrioritiesAndOptOutProperty() {
        let path = PerformanceProfile.Connection(kind: .wifi, expensive: true)
        let history = profile([2, 2, 2], [0.5, 0.5, 0.5], connection: path)
        let conditions = RoutingConditions(thermalPressure: true, cloudBusy: true)
        for mask in UInt8(0)...15 {
            let flags = RoutingFactors(rawValue: mask)
            let config = RoutingConfiguration(customizing: .adaptive, factors: flags)
            let decision = history.decision(inputTokens: 100, localCapacity: 500, connection: path, now: now,
                configuration: config, conditions: conditions, deadline: .after(.seconds(1)))
            let expected: RoutingReason
            if flags.contains(.deadline) { expected = .deadlineFit }
            else if flags.contains(.network) { expected = .networkPressure }
            else if flags.contains(.device) { expected = .thermalPressure }
            else if flags.contains(.providerLoad) { expected = .providerBusy }
            else { expected = .cloudPreferred }
            XCTAssertEqual(decision.reason, expected)
            XCTAssertEqual(decision.assessment == nil, flags.isEmpty)
            XCTAssertEqual(decision.route, [.networkPressure, .providerBusy].contains(expected) ? .onDevice : .cloud)
        }
        XCTAssertEqual(RoutingConfiguration.adaptive.factors, .all)
        XCTAssertEqual(RoutingConfiguration.adaptive.calibration, .paired(refreshEvery: 10))
        for preset in [RoutingConfiguration.fastest, .balanced, .latencyFirst, .qualityFirst, .init()] {
            XCTAssertTrue(preset.factors.isEmpty)
            XCTAssertEqual(preset.cloudNetwork, .any)
        }
    }

    /// Hard constraints and recent health failures win over every combination of soft preferences.
    func testEligibilityProperty() {
        for mask in 0..<32 {
            let state = RoutingConditions(lowPowerMode: mask & 1 != 0, thermalPressure: mask & 2 != 0,
                weakLink: mask & 4 != 0, localBusy: mask & 8 != 0, cloudBusy: mask & 16 != 0)
            var history = PerformanceProfile()
            /// Reuse the exact same conditions across health and policy changes.
            func decide(_ policy: RoutingPolicy = .automatic, _ capacity: Int = 500,
                availability: RoutingAvailability = .init()) -> RoutingDecision {
                history.decision(inputTokens: 100, localCapacity: capacity, connection: wifi,
                    now: now, configuration: .adaptive, policy: policy, availability: availability, conditions: state)
            }
            XCTAssertEqual(decide(.localOnly).reason, .localOnly)
            XCTAssertEqual(decide(.cloudRequired).reason, .cloudRequired)
            XCTAssertEqual(decide(.automatic, 499).reason, .localContextExceeded)
            XCTAssertEqual(decide(availability: .init(onDevice: false)).reason, .localUnavailable)
            XCTAssertEqual(decide(availability: .init(cloud: false)).reason, .cloudUnavailable)
            XCTAssertEqual(decide(availability: .init(cloudQuota: .approachingLimit)).reason, .cloudQuotaConserved)
            history.recordFailure(model: .onDevice, connection: wifi, now: now)
            XCTAssertEqual(decide().reason, .localBackoff)
            history.recordFailure(model: .cloud, connection: wifi, now: now)
            XCTAssertEqual(decide().reason, .cloudBackoff)
            XCTAssertNil(decide().assessment)
        }
    }
}
