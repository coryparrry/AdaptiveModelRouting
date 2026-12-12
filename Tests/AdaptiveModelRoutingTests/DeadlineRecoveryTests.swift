import Foundation
import XCTest
@testable import AdaptiveModelRouting

/// A cold single-provider router has no successful latency evidence when its first choice always times out.
@MainActor
final class DeadlineRecoveryTests: XCTestCase {
    /// Drives the real dispatch and attempt lifecycle beyond a virtual cutoff with no wall-clock delay.
    private func expire(_ router: AdaptiveRouter, tokens: Int = 100, workload: RoutingWorkload = .init(),
        budget: Duration = .seconds(1), preflight: Duration = .zero, policy: RoutingPolicy = .automatic,
        mode: RoutingResponseMode = .complete, expected: InferenceRoute = .cloud,
        validator: RoutingValidator<String>? = nil, during: @escaping () -> Void = {}) async throws {
        var instant = ContinuousClock.now
        let context = try RoutingRequestContext(deadline: .after(budget), now: { instant }, observer: nil)
        instant = instant.advanced(by: preflight)
        var calls: [InferenceRoute] = []
        /// The provider runs past the cutoff. Its eventual result must never be returned or trained.
        func late(_ route: InferenceRoute) -> String {
            calls.append(route)
            during()
            instant = instant.advanced(by: budget)
            return "late"
        }
        do {
            _ = try await router.performDetailed(context: context, inputTokens: tokens, localContextCapacity: 8192,
                policy: policy, workload: workload, availability: .init(), responseMode: mode, validator: validator,
                shouldFallback: { _, _ in true }, cloud: { _, _ in late(.cloud) }, onDevice: { _, _ in late(.onDevice) })
            XCTFail("Expected the shared deadline")
        } catch RoutingRequestError.deadlineExceeded {}
        XCTAssertEqual(calls, [expected])
        XCTAssertEqual(context.attempts.map(\.outcome), [.timedOut])
    }

    /// Repeated misses must change a later request even without any successful timing observations.
    func testColdStartEscapesRepeatedDeadlineMisses() async throws {
        for minimum in 1...4 {
            let router = AdaptiveRouter(monitorConnection: false,
                configuration: .init(minimumSamples: minimum, calibration: .singleProvider, factors: [.deadline]),
                persistence: .memoryOnly)
            for _ in 0..<minimum {
                XCTAssertEqual(router.preview(inputTokens: 100, localContextCapacity: 500,
                    deadline: .after(.seconds(1))).firstRoute, .cloud)
                try await expire(router)
            }
            XCTAssertTrue(router.profile.samples.isEmpty)
            XCTAssertTrue(router.profile.failures.isEmpty)
            let preview = router.preview(inputTokens: 100, localContextCapacity: 500, deadline: .after(.seconds(1)))
            XCTAssertEqual(preview.firstRoute, .onDevice)
            var cloudCalls = 0
            let result = try await router.respondDetailed(inputTokens: 100, localContextCapacity: 500,
                deadline: .after(.seconds(1)), cloud: { cloudCalls += 1; return "cloud" }, onDevice: { "local" })
            XCTAssertEqual(result.decision, preview.decision)
            XCTAssertEqual(result.value, "local")
            XCTAssertEqual(cloudCalls, 0)
        }
    }

    /// A valid input neighborhood alone is insufficient without matching response style, age and generation budget.
    func testTimeoutComparabilityProperty() async throws {
        let router = AdaptiveRouter(monitorConnection: false,
            configuration: .init(minimumSamples: 2, sampleLifetime: 60, calibration: .singleProvider, factors: [.deadline]),
            persistence: .memoryOnly)
        let work = RoutingWorkload(expectedOutputTokens: 100, cloudSession: .reused)
        for _ in 0..<2 {
            try await expire(router, workload: work, budget: .seconds(10), preflight: .seconds(9))
        }
        var cases = 0
        for size in [79, 80, 100, 133, 134] {
            for output in [79, 100, 134] {
                for reused in [false, true] {
                    for mode in [RoutingResponseMode.complete, .streaming] {
                        for milliseconds in [500, 1_000, 1_050, 1_051, 10_000] {
                            for age in [-100, 0, 61] {
                                cases += 1
                                let decision = router.decision(inputTokens: size, localCapacity: 8192,
                                    now: Date.now.addingTimeInterval(Double(age)),
                                    workload: .init(expectedOutputTokens: output, cloudSession: reused ? .reused : .fresh),
                                    deadline: .after(.milliseconds(milliseconds)), responseMode: mode)
                                let expected = (80...133).contains(size) && output == 100 && reused &&
                                    mode == .complete && milliseconds <= 1_050 && age == 0
                                XCTAssertEqual(decision.reason == .recentTimeouts, expected)
                                XCTAssertEqual(decision.assessment?.cloudTimeouts, expected ? 2 : 0)
                            }
                        }
                    }
                }
            }
        }
        XCTAssertEqual(cases, 900)
        XCTAssertEqual(router.choose(inputTokens: 100, localCapacity: 8192, workload: work, deadline: .unlimited), .cloud)
        for limit in [100, 256, 512] {
            let hinted = RoutingWorkload(expectedOutputTokens: 100, maximumResponseTokens: limit, cloudSession: .reused)
            let plan = router.preview(inputTokens: 100, localContextCapacity: 8192, workload: hinted, deadline: .after(.seconds(1)))
            XCTAssertEqual(plan.decision.assessment?.cloudTimeouts, 0)
        }
    }

    /// Recent misses influence later work on either lane but can never relax a hard provider or quota rule.
    func testTimeoutOverridesAreSoftAndBounded() async throws {
        for lane in [InferenceRoute.onDevice, .cloud] {
            let router = AdaptiveRouter(monitorConnection: false,
                configuration: .init(minimumSamples: 1, factors: [.deadline]), persistence: .memoryOnly)
            let policy: RoutingPolicy = lane == .cloud ? .cloudRequired : .localOnly
            try await expire(router, policy: policy, expected: lane)
            let short = RoutingDeadline.after(.milliseconds(900))
            let proposal = router.preview(inputTokens: 100, localContextCapacity: 500, deadline: short)
            XCTAssertEqual(proposal.decision.reason, .recentTimeouts)
            XCTAssertEqual(proposal.firstRoute, lane == .cloud ? .onDevice : .cloud)
            XCTAssertNil(proposal.calibrationRoute)
            XCTAssertEqual(router.choose(inputTokens: 100, localCapacity: 500, policy: policy, deadline: short), lane)
            XCTAssertEqual(router.preview(inputTokens: 100, localContextCapacity: 500,
                availability: .init(cloudQuota: .exhausted), deadline: short).firstRoute, .onDevice)
            XCTAssertEqual(router.preview(inputTokens: 100, localContextCapacity: 499, deadline: short).firstRoute, .cloud)
            XCTAssertEqual(router.decision(inputTokens: 100, localCapacity: 500,
                now: .now.addingTimeInterval(301), deadline: short).assessment?.cloudTimeouts, 0)
            let restored = try JSONDecoder().decode(PerformanceProfile.self, from: JSONEncoder().encode(router.profile))
            let afterRelaunch = restored.decision(inputTokens: 100, localCapacity: 500,
                connection: .init(kind: .unknown), now: .now, configuration: router.configuration, deadline: short)
            XCTAssertNotEqual(afterRelaunch.reason, .recentTimeouts)
            _ = try await router.respond(inputTokens: 100, localContextCapacity: 500, policy: policy,
                cloud: { "ok" }, onDevice: { "ok" })
            XCTAssertNotEqual(router.decision(inputTokens: 100, localCapacity: 500, deadline: short).reason, .recentTimeouts)
        }
    }

    /// A success can release existing timeout evidence even when this request cannot add a new miss.
    func testForegroundRecoveryAcrossPresetChangesProperty() async throws {
        let adaptive = RoutingConfiguration(minimumSamples: 1, factors: [.deadline])
        let check = RoutingValidator<String>(id: "accepted") { $0 == "ok" }
        let deadline = RoutingDeadline.after(.milliseconds(900))
        for lane in [InferenceRoute.onDevice, .cloud] {
            let policy: RoutingPolicy = lane == .cloud ? .cloudRequired : .localOnly
            for mode in [RoutingResponseMode.complete, .streaming] {
                for validated in [false, true] where !validated || mode == .complete {
                    let budget = RoutingCloudBudget(maximumCalls: 1)
                    let router = AdaptiveRouter(monitorConnection: false, configuration: adaptive,
                        persistence: .memoryOnly, cloudBudget: budget)
                    try await expire(router, policy: policy, mode: mode, expected: lane)
                    budget.reset()
                    let before = router.preview(inputTokens: 100, localContextCapacity: 8192,
                        deadline: deadline, responseMode: mode)
                    XCTAssertEqual(before.decision.reason, .recentTimeouts)
                    XCTAssertNotEqual(before.firstRoute, lane)

                    for tokens in [200, 100] {
                        if !validated { router.applySelectionPreset(.fastest) }
                        if mode == .streaming {
                            let stream: AsyncThrowingStream<RoutingStreamEvent<String>, any Error> =
                                router.streamOwned(inputTokens: tokens, localContextCapacity: 8192, policy: policy,
                                    deadline: deadline, cloud: { RoutingProviderStream { $0.yield("ok") } },
                                    onDevice: { RoutingProviderStream { $0.yield("ok") } })
                            var completed: InferenceRoute?
                            for try await event in stream {
                                if case .completed(let result) = event { completed = result.route }
                            }
                            XCTAssertEqual(completed, lane)
                        } else {
                            let result = try await router.respondDetailed(inputTokens: tokens, localContextCapacity: 8192,
                                policy: policy, deadline: deadline, validator: validated ? check : nil,
                                cloud: { "ok" }, onDevice: { "ok" })
                            XCTAssertEqual(result.route, lane)
                        }
                        router.applySelectionPreset(adaptive)
                        if lane == .cloud { budget.reset() }
                        let after = router.preview(inputTokens: 100, localContextCapacity: 8192,
                            deadline: deadline, responseMode: mode)
                        let evidence = try XCTUnwrap(after.decision.assessment)
                        XCTAssertEqual(lane == .cloud ? evidence.cloudTimeouts : evidence.localTimeouts,
                            tokens == 100 ? 0 : 1)
                        XCTAssertEqual(after.decision.reason == .recentTimeouts, tokens != 100)
                    }
                    if lane == .onDevice && mode == .complete {
                        let actual = try await router.respond(inputTokens: 100, localContextCapacity: 8192,
                            deadline: deadline, cloud: { "cloud" }, onDevice: { "local" })
                        XCTAssertEqual(actual, "local")
                        XCTAssertEqual(budget.remainingCalls, 1)
                    }
                }
            }
        }
    }

    /// A first-update clock or validator must not opt a request into timeout learning.
    func testDeadlineMissCollectionRemainsOptInProperty() async throws {
        let check = RoutingValidator<String>(id: "never") { _ in XCTFail("Expired response"); return true }
        for lane in [InferenceRoute.onDevice, .cloud] {
            for validated in [true, false] {
                let router = AdaptiveRouter(monitorConnection: false,
                    configuration: .init(minimumSamples: 1, factors: validated ? [.deadline] : [.firstUpdate]),
                    persistence: .memoryOnly)
                try await expire(router, policy: lane == .cloud ? .cloudRequired : .localOnly, expected: lane,
                    validator: validated ? check : nil)
                router.applySelectionPreset(.init(minimumSamples: 1, factors: [.deadline]))
                let decision = router.decision(inputTokens: 100, localCapacity: 8192, deadline: .after(.milliseconds(900)))
                XCTAssertEqual(decision.assessment?.localTimeouts, 0)
                XCTAssertEqual(decision.assessment?.cloudTimeouts, 0)
            }
        }
    }

    /// No stale outcome from before a profile or path change can steer an automatic call.
    func testInvalidationDuringOrAfterExpiration() async throws {
        for change in 0..<3 {
            for during in [false, true] {
                let router = AdaptiveRouter(monitorConnection: false,
                    configuration: .init(minimumSamples: 1, factors: [.deadline]), persistence: .memoryOnly)
                router.updateConnection(.init(kind: .wifi))
                /// Cover network generation, profile generation and full reset independently.
                func invalidate() {
                    switch change {
                    case 0: router.updateConnection(.init(kind: .wifi))
                    case 1: router.updateCalibrationIdentifier("other")
                    default: XCTAssertNoThrow(try router.resetProfile())
                    }
                }
                try await expire(router, policy: .cloudRequired, during: { if during { invalidate() } })
                if !during { invalidate() }
                let next = router.decision(inputTokens: 100, localCapacity: 500, deadline: .after(.seconds(1)))
                XCTAssertEqual(next.assessment?.cloudTimeouts, 0)
                XCTAssertEqual(next.reason, .insufficientEvidence)
            }
        }
    }

    /// Only the actual request timer can supply a miss, even when a provider throws a nested timeout.
    func testProviderErrorsAndCancellationsAreNotDeadlineEvidence() async throws {
        let router = AdaptiveRouter(monitorConnection: false,
            configuration: .init(minimumSamples: 1, calibration: .singleProvider, factors: [.deadline]),
            persistence: .memoryOnly)
        for error in [CancellationError(), RoutingRequestError.deadlineExceeded] as [any Error] {
            do {
                _ = try await router.respond(inputTokens: 100, localContextCapacity: 500,
                    cloud: { throw error }, onDevice: { XCTFail(); return "local" })
                XCTFail("Provider should throw")
            } catch {}
            let next = router.decision(inputTokens: 100, localCapacity: 500, deadline: .after(.seconds(1)))
            XCTAssertEqual(next.assessment?.cloudTimeouts, 0)
        }
    }

    /// Crossing the cutoff after reserving the attempt but before dispatch cannot blame either provider.
    func testExpiredBeforeDispatchCannotTrainTimeouts() async throws {
        for policy in [RoutingPolicy.localOnly, .cloudRequired] {
            for limit in [1, 10, 100] {
                let router = AdaptiveRouter(monitorConnection: false,
                    configuration: .init(minimumSamples: 1, factors: [.deadline]), persistence: .memoryOnly)
                var instant = ContinuousClock.now
                let deadline = RoutingDeadline.after(.milliseconds(limit))
                let context = try RoutingRequestContext(deadline: deadline, now: { instant }, observer: nil)
                router.measurementTime = { _ in
                    instant = instant.advanced(by: .milliseconds(limit))
                    return instant
                }
                do {
                    _ = try await router.performDetailed(context: context, inputTokens: 100, localContextCapacity: 500,
                        policy: policy, workload: .init(), availability: .init(), shouldFallback: { _, _ in false },
                        cloud: { _, _ in XCTFail(); return "cloud" }, onDevice: { _, _ in XCTFail(); return "local" })
                    XCTFail("Expected deadline expiry before dispatch")
                } catch RoutingRequestError.deadlineExceeded {}
                let plan = router.preview(inputTokens: 100, localContextCapacity: 500, deadline: deadline)
                XCTAssertEqual(plan.decision.assessment?.cloudTimeouts, 0)
                XCTAssertEqual(plan.decision.assessment?.localTimeouts, 0)
            }
        }
    }

    /// The timer gate owns the miss even while the rejected provider ignores cancellation and eventually succeeds.
    func testRealTimerAndLateResult() async throws {
        let gate = ControlledRoutingProvider()
        defer { gate.release() }
        let router = AdaptiveRouter(monitorConnection: false,
            configuration: .init(minimumSamples: 1, calibration: .singleProvider, factors: [.deadline]),
            persistence: .memoryOnly)
        let request = Task {
            try await router.respond(inputTokens: 100, localContextCapacity: 500, deadline: .after(.milliseconds(200)),
                cloud: { await gate.call() }, onDevice: { XCTFail("No retry on expiry"); return "local" })
        }
        await gate.started.wait()
        do {
            _ = try await request.value
            XCTFail("Expected deadline")
        } catch RoutingRequestError.deadlineExceeded {}
        let short = RoutingDeadline.after(.milliseconds(50))
        XCTAssertEqual(router.choose(inputTokens: 100, localCapacity: 500, deadline: short), .onDevice)
        gate.release()
        await gate.finished.wait()
        await Task.yield()
        let next = router.decision(inputTokens: 100, localCapacity: 500, deadline: short)
        XCTAssertEqual(next.assessment?.cloudTimeouts, 1)
        XCTAssertEqual(next.reason, .recentTimeouts)
        XCTAssertTrue(router.profile.samples.isEmpty)
    }
}
