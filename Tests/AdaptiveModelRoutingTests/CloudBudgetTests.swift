import Foundation
import XCTest
import AdaptiveModelRouting

/// Verifies the allowance through public API calls, independently of predicted speed.
@MainActor
final class CloudBudgetTests: XCTestCase {
    /// Creates independent workloads sharing one application allowance.
    private func owner(_ budget: RoutingCloudBudget) -> AdaptiveRouter {
        AdaptiveRouter(monitorConnection: false, persistence: .memoryOnly, cloudBudget: budget)
    }

    /// Across every policy, API and quota state a consumed slot corresponds to one real cloud invocation.
    func testDispatchProperty() async throws {
        for limit in 0...2 {
            for quota in [CloudQuotaStatus.unknown, .available, .approachingLimit, .exhausted] {
                for policy in [RoutingPolicy.automatic, .localOnly, .cloudRequired] {
                    for api in 0..<3 {
                        let budget = RoutingCloudBudget(maximumCalls: limit)
                        let router = owner(budget)
                        let ready = RoutingAvailability(cloudQuota: quota)
                        var calls = 0
                        for _ in 0..<4 {
                            let allowed = policy != .localOnly && quota != .exhausted
                                && (policy == .cloudRequired || quota != .approachingLimit) && calls < limit
                            let expected: InferenceRoute? = allowed ? .cloud : (policy == .cloudRequired ? nil : .onDevice)
                            var result: RoutingResult<String>?
                            if api == 0 {
                                result = try await router.respondDetailed(inputTokens: 100, localContextCapacity: 800,
                                    policy: policy, availability: ready, cloud: { calls += 1; return "cloud" }, onDevice: { "local" })
                            } else {
                                let stream = api == 1
                                    ? router.streamOwned(inputTokens: 100, localContextCapacity: 800,
                                        policy: policy, availability: ready,
                                        cloud: { calls += 1; return RoutingProviderStream { $0.yield("cloud") } },
                                        onDevice: { RoutingProviderStream { $0.yield("local") } })
                                    : router.stream(inputTokens: 100, localContextCapacity: 800,
                                        policy: policy, availability: ready,
                                        cloud: { calls += 1; return AsyncThrowingStream { $0.yield("cloud"); $0.finish() } },
                                        onDevice: { AsyncThrowingStream { $0.yield("local"); $0.finish() } })
                                for try await event in stream {
                                    if case .completed(let value) = event { result = value }
                                }
                            }
                            await router.waitForCalibration()
                            XCTAssertNotNil(result)
                            XCTAssertEqual(result?.route, expected)
                            XCTAssertEqual(calls, budget.usedCalls)
                            XCTAssertLessThanOrEqual(calls, limit)
                            XCTAssertEqual(budget.remainingCalls, limit - calls)
                        }
                    }
                }
            }
        }
    }

    /// An eligible fallback succeeds only if the second router leaves a slot for it.
    func testFallbackLosesLastSlot() async throws {
        let validator = RoutingValidator<String>(id: "local-first") { _ in true }
        for limit in 1...2 {
            let budget = RoutingCloudBudget(maximumCalls: limit)
            let first = owner(budget)
            let second = owner(budget)
            first.updateConnection(.init(kind: .wifi))
            second.updateConnection(.init(kind: .wifi))
            let plan = first.preview(inputTokens: 100, localContextCapacity: 800, validator: validator)
            XCTAssertEqual(plan.firstRoute, .onDevice)
            XCTAssertEqual(plan.fallbackRoute, .cloud)
            XCTAssertNil(plan.calibrationRoute)
            var calls: [String] = []
            do {
                let result = try await first.respond(inputTokens: 100, localContextCapacity: 800,
                    validator: validator, cloud: { calls.append("fallback"); return "recovered" }, onDevice: {
                        calls.append("local")
                        _ = try await second.respond(inputTokens: 100, localContextCapacity: 800,
                            policy: .cloudRequired, cloud: { calls.append("other"); return "ok" },
                            onDevice: { XCTFail(); return "wrong" })
                        throw URLError(.timedOut)
                    })
                XCTAssertEqual(limit, 2)
                XCTAssertEqual(result, "recovered")
            } catch let error as URLError {
                XCTAssertEqual(limit, 1)
                XCTAssertEqual(error.code, .timedOut)
            }
            XCTAssertEqual(calls, limit == 1 ? ["local", "other"] : ["local", "other", "fallback"])
            XCTAssertEqual(budget.usedCalls, limit)
            XCTAssertEqual(first.decision(inputTokens: 100, localCapacity: 800).reason, .cloudBudgetExhausted)
            try second.resetProfile()
            XCTAssertEqual(budget.remainingCalls, 0)
            budget.reset()
            XCTAssertEqual(first.cloudBudget?.remainingCalls, limit)
        }
    }

    /// Contention across many owners cannot oversubscribe the last slots even when the provider suspends.
    func testConcurrentAttemptsAndCancellation() async throws {
        let budget = RoutingCloudBudget(maximumCalls: 3)
        var calls = 0
        let tasks = (0..<40).map { _ in
            Task { @MainActor in
                try await self.owner(budget).respondDetailed(inputTokens: 100, localContextCapacity: 800,
                    policy: .cloudRequired, cloud: { () -> String? in
                        calls += 1
                        await Task.yield()
                        throw CancellationError()
                    }, onDevice: { XCTFail(); return "local" })
            }
        }
        var cancellations = 0
        for task in tasks {
            do {
                let result = try await task.value
                XCTAssertEqual(result.status, .unavailable)
                XCTAssertTrue(result.attempts.isEmpty)
            } catch is CancellationError { cancellations += 1 }
        }
        XCTAssertEqual(calls, 3)
        XCTAssertEqual(cancellations, 3)
        XCTAssertEqual(budget.remainingCalls, 0)
    }

    /// Failed and nil calls consume the same allowance as standalone measurements.
    func testStandaloneAdmission() async throws {
        let budget = RoutingCloudBudget(maximumCalls: 2)
        let router = owner(budget)
        do {
            _ = try await router.measure(model: .cloud, inputTokens: 100, snapshot: router.snapshot()) {
                throw URLError(.badURL)
            }
            XCTFail()
        } catch is URLError {}
        _ = try await router.respond(inputTokens: 100, localContextCapacity: 800,
            policy: .cloudRequired, cloud: { nil }, onDevice: { "wrong" })
        do {
            _ = try await router.measure(model: .cloud, inputTokens: 100, snapshot: router.snapshot()) { XCTFail() }
            XCTFail()
        } catch is RoutingCloudBudget.Exhausted {}
        XCTAssertEqual(budget.usedCalls, 2)
    }

    /// Exhausting a shared allowance closes admission without revoking an already paid probe.
    func testSpentSlotDoesNotCancelAlreadyAdmittedWork() async throws {
        for ready in [true, false] {
            for policy in [RoutingPolicy.automatic, .cloudRequired, .localOnly] {
                let budget = RoutingCloudBudget(maximumCalls: 1, maximumCalibrationCalls: 1)
                let router = owner(budget)
                let probe = ControlledRoutingProvider()
                defer { probe.release(); router.cancelCalibration() }
                for _ in 0..<3 {
                    _ = try await router.respond(inputTokens: 100, localContextCapacity: 800,
                        policy: .localOnly, cloud: { XCTFail(); return "wrong" }, onDevice: { "ok" })
                }
                _ = try await router.respond(inputTokens: 100, localContextCapacity: 800,
                    cloud: { await probe.call() }, onDevice: { await probe.started.wait(); return "ok" })
                XCTAssertEqual(budget.remainingCalls, 0)
                _ = try await router.respondDetailed(inputTokens: 100, localContextCapacity: 800,
                    policy: policy, availability: .init(cloud: ready), cloud: { XCTFail(); return "wrong" }, onDevice: { "ok" })
                probe.release()
                await router.waitForCalibration()
                let withdrawn = !ready && policy != .localOnly
                XCTAssertEqual(router.lastCalibrationAttempt?.outcome, withdrawn ? .cancelled : .succeeded,
                    "policy=\(policy), cloudReady=\(ready)")
                XCTAssertEqual(router.profile.samples.contains { $0.model == .cloud }, !withdrawn)
                XCTAssertEqual(budget.usedCalls, 1)
            }
        }
    }

    /// Each fresh owner can schedule a cloud probe, but only the shared sublimit can admit it.
    func testCalibrationSublimit() async throws {
        for optional in 0...2 {
            let budget = RoutingCloudBudget(maximumCalls: 3, maximumCalibrationCalls: optional)
            var calls = 0
            for _ in 0..<4 {
                let router = owner(budget)
                for _ in 0..<3 {
                    _ = try await router.respond(inputTokens: 100, localContextCapacity: 800,
                        policy: .localOnly, cloud: { XCTFail(); return "wrong" }, onDevice: { "ok" })
                }
                let result = try await router.respondDetailed(inputTokens: 100, localContextCapacity: 800,
                    cloud: { calls += 1; return "probe" }, onDevice: { "ok" })
                await router.waitForCalibration()
                XCTAssertEqual(result.route, .onDevice)
            }
            XCTAssertEqual(budget.calibrationCalls, optional)
            XCTAssertEqual(calls, optional)
            XCTAssertEqual(budget.remainingCalls, 3 - optional)
        }
    }
}
