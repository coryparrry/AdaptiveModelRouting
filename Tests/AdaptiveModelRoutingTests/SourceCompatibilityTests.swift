import AdaptiveModelRouting
import Foundation
import XCTest

/// Verifies stored 0.3.0 references across the same module boundary used by package consumers.
final class SourceCompatibilityTests: XCTestCase {
    /// A fully supplied configuration still forwards every threshold without changing newer preset options.
    func testStoredConfigurationInitializers() {
        let build: (Int, Double, Double, Duration, Int, Int, Double, Double, Double, Double, Double,
            Double, RoutingDeadline, RoutingCalibration, Bool, Double) -> RoutingConfiguration = RoutingConfiguration.init
        let customize: (RoutingConfiguration, Int?, Double?, Double?, Duration?, Int?, Int?, Double?, Double?,
            Double?, Double?, Double?, Double?, RoutingDeadline?, RoutingCalibration?, Bool?, Double?) -> RoutingConfiguration =
            RoutingConfiguration.init
        for value in [1, 2, 4] {
            let v = Double(value)
            let created = build(42, v, 0.3, .seconds(4), value, 9, 0.4, 12, 14, 15, 27, 0.6,
                .after(.seconds(5)), .singleProvider, false, 19)
            let modified = customize(.fastest, 42, v, 0.3, .seconds(4), value, 9, 0.4, 12, 14, 15, 27, 0.6,
                .after(.seconds(5)), .singleProvider, false, 19)
            for config in [created, modified] {
                XCTAssertEqual(config.localResponseReserve, 42)
                XCTAssertEqual(config.minimumLocalSavingSeconds, v)
                XCTAssertEqual(config.minimumLocalSavingFraction, 0.3)
                XCTAssertEqual(config.slowCloudAfter, .seconds(4))
                XCTAssertEqual(config.minimumSamples, value)
                XCTAssertEqual(config.predictionSampleLimit, 9)
                XCTAssertEqual(config.sizeTolerance, 0.4)
                XCTAssertEqual(config.failureBackoff, 12)
                XCTAssertEqual(config.cloudRetryInterval, 14)
                XCTAssertEqual(config.localRefreshInterval, 15)
                XCTAssertEqual(config.sampleLifetime, 27)
                XCTAssertEqual(config.variabilityAllowance, 0.6)
                XCTAssertEqual(config.requestDeadline, .after(.seconds(5)))
                XCTAssertEqual(config.calibration, .singleProvider)
                XCTAssertFalse(config.conserveCloudQuota)
                XCTAssertEqual(config.predictionHalfLife, 19)
            }
        }
    }

    /// Stored selectors and initializers preserve the same eligibility and evidence as equivalent complete requests.
    @MainActor
    func testOriginalSelectionSignaturesProperty() {
        let config = RoutingConfiguration.fastest
        let router = AdaptiveRouter(monitorConnection: false, configuration: config, persistence: .memoryOnly)
        let choose = router.choose(inputTokens:localCapacity:now:policy:workload:)
        let decide = router.decision(inputTokens:localCapacity:now:policy:workload:availability:)
        let explain = RoutingDecision.init(route:reason:localEstimate:cloudEstimate:)
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let work = RoutingWorkload(expectedOutputTokens: 512)
        let wifi = PerformanceProfile.Connection(kind: .wifi)
        var profile = PerformanceProfile()
        for _ in 0..<3 {
            for lane in [InferenceRoute.onDevice, .cloud] {
                profile.record(model: lane, tokens: 100, seconds: lane == .cloud ? 1 : 0.5, connection: wifi,
                    now: now, workload: work, configuration: config)
            }
        }
        let replay = profile.choose(inputTokens:localCapacity:connection:now:configuration:policy:workload:lastCloudUse:)
        let evidence = profile.decision(inputTokens:localCapacity:connection:now:configuration:policy:workload:availability:lastCloudUse:)
        for policy in [RoutingPolicy.automatic, .localOnly, .cloudRequired] {
            for capacity in [611, 612, 613] {
                let live = decide(100, capacity, now, policy, work, .init())
                XCTAssertEqual(choose(100, capacity, now, policy, work), live.route)
                let stored = evidence(100, capacity, wifi, now, config, policy, work, .init(), nil)
                XCTAssertEqual(replay(100, capacity, wifi, now, config, policy, work, nil), stored.route)
                XCTAssertEqual(explain(stored.route, stored.reason, stored.localEstimate, stored.cloudEstimate), stored)
                let useLocal = policy == .localOnly || (policy == .automatic && capacity >= 612)
                XCTAssertEqual(stored.route, useLocal ? .onDevice : .cloud)
                XCTAssertEqual(live.route, policy == .localOnly ? .onDevice : .cloud)
            }
        }
    }

    /// A stored operation must still obey policy, local capacity, fallback permission and callback accounting.
    @MainActor
    func testStoredProviderReferencesProperty() async throws {
        typealias Retry = @MainActor (InferenceRoute, any Error) -> Bool
        typealias Cloud = @MainActor () async throws -> String?
        typealias Local = @MainActor () async throws -> String
        let make = AdaptiveRouter.init(directory:system:monitorConnection:configuration:persistence:calibrationIdentifier:)
        let workload = RoutingWorkload.init(expectedOutputTokens:localSession:cloudSession:)(512, .fresh, .fresh)
        let config = RoutingConfiguration(calibration: .singleProvider)
        for policy in [RoutingPolicy.automatic, .localOnly, .cloudRequired] {
            for capacity in [611, 612, 613] {
                for detailed in [true, false] {
                    let router = make(.temporaryDirectory, "test", false, config, .memoryOnly, "legacy")
                    let value: @MainActor (Int, Int, RoutingPolicy, RoutingWorkload, RoutingDeadline?, @escaping Retry,
                        @escaping Cloud, @escaping Local) async throws -> String? = router.respond
                    let result: @MainActor (Int, Int, RoutingPolicy, RoutingWorkload, RoutingAvailability,
                        RoutingDeadline?, @escaping Retry, ((RoutingAttempt) -> Void)?, @escaping Cloud, @escaping Local)
                        async throws -> RoutingResult<String> = router.respondDetailed
                    let canRunLocal = policy != .cloudRequired && capacity >= 612
                    var calls: [InferenceRoute] = []
                    let cloud: Cloud = { calls.append(.cloud); return nil }
                    let local: Local = { calls.append(.onDevice); return "local" }
                    let output: String?
                    if detailed {
                        var attempts: [RoutingAttempt] = []
                        let answer = try await result(100, capacity, policy, workload, .init(), .unlimited,
                            { _, _ in true }, { attempts.append($0) }, cloud, local)
                        XCTAssertEqual(attempts.map(\.route), calls)
                        XCTAssertEqual(answer.attempts, attempts)
                        output = answer.value
                    } else {
                        output = try await value(100, capacity, policy, workload, .unlimited, { _, _ in true }, cloud, local)
                    }
                    XCTAssertEqual(output, canRunLocal ? "local" : nil)
                    let expected: [InferenceRoute] = policy == .localOnly ? [] : [.cloud]
                    XCTAssertEqual(calls, expected + (canRunLocal ? [.onDevice] : []))
                    XCTAssertFalse(router.isCalibrating)
                }
            }
        }
    }
}
