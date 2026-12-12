import Foundation
import XCTest
@testable import AdaptiveModelRouting

/// Exercises device signals and concurrent work at the provider boundary with no native model calls.
@MainActor
final class AdaptiveConditionsTests: XCTestCase {
    /// Avoids dependence on the test host's battery, temperature or internet connection.
    private func owner(configuration: RoutingConfiguration = .adaptive) -> AdaptiveRouter {
        let router = AdaptiveRouter(monitorConnection: false, configuration: configuration, persistence: .memoryOnly)
        router.deviceConditions = { (false, false) }
        router.updateConnection(.init(kind: .wifi))
        return router
    }

    /// Simulates measured timings without sleeping or replacing the request deadline clock.
    private func train(_ router: AdaptiveRouter, model: InferenceRoute, seconds: [Double]) async throws {
        for duration in seconds {
            let start = ContinuousClock.now
            var first = true
            router.measurementTime = { _ in
                defer { first = false }
                return first ? start : start.advanced(by: .seconds(duration))
            }
            _ = try await router.measure(model: model, inputTokens: 100, snapshot: router.snapshot()) { "fixture" }
        }
        router.measurementTime = { _ in .now }
    }

    /// Use remaining time, even when earlier stages used most of the original deadline.
    func testDeadlineAfterPreflightAndPublicOverrides() async throws {
        let router = owner()
        try await train(router, model: .onDevice, seconds: [1.4, 1.4, 1.4, 1.4, 0.1, 0.1])
        try await train(router, model: .cloud, seconds: Array(repeating: 0.7, count: 6))
        let short = RoutingDeadline.after(.seconds(1))
        XCTAssertEqual(router.choose(inputTokens: 100, localCapacity: 500), .onDevice)
        XCTAssertEqual(router.choose(inputTokens: 100, localCapacity: 500, deadline: short), .cloud)
        let preview = router.preview(inputTokens: 100, localContextCapacity: 500, deadline: short)
        XCTAssertEqual(preview.decision.reason, .deadlineFit)
        XCTAssertNil(preview.calibrationRoute)
        let start = ContinuousClock.now
        var clock = start
        let context = try RoutingRequestContext(deadline: .after(.seconds(10)), now: { clock }, observer: nil)
        clock = start.advanced(by: .seconds(9))
        let result = try await router.performDetailed(context: context, inputTokens: 100, localContextCapacity: 500,
            policy: .automatic, workload: .init(), availability: .init(), shouldFallback: { _, _ in false },
            cloud: { _, _ in "on time" }, onDevice: { _, _ in XCTFail("Would risk a miss"); return "late" })
        XCTAssertEqual(result.decision, preview.decision)
        XCTAssertEqual(result.value, "on time")
        XCTAssertEqual(result.attempts.map(\.route), [.cloud])
        XCTAssertNil(router.lastCalibrationAttempt)
    }

    /// Power alone makes no latency or energy assertion. Heat can move work off the device.
    func testDeviceConditionsAndProbeSuppression() async throws {
        for lowPower in [false, true] {
            for hot in [false, true] {
                let router = owner()
                router.deviceConditions = { (lowPower, hot) }
                let preview = router.preview(inputTokens: 100, localContextCapacity: 500)
                XCTAssertEqual(preview.decision.reason, hot ? .thermalPressure : .insufficientEvidence)
                XCTAssertEqual(preview.calibrationRoute, lowPower || hot ? nil : .onDevice)
                var calls: [InferenceRoute] = []
                let result = try await router.respondDetailed(inputTokens: 100, localContextCapacity: 500,
                    cloud: { calls.append(.cloud); return "cloud" }, onDevice: { calls.append(.onDevice); return "local" })
                await router.waitForCalibration()
                XCTAssertEqual(result.decision, preview.decision)
                XCTAssertEqual(calls.count, lowPower || hot ? 1 : 2)
                XCTAssertEqual(Set(calls), lowPower || hot ? [.cloud] : [.cloud, .onDevice])
                XCTAssertEqual(router.lastCalibrationAttempt?.route, preview.calibrationRoute)
                try await train(router, model: .onDevice, seconds: [0.1, 0.1, 0.1])
                try await train(router, model: .cloud, seconds: [2, 2, 2])
                XCTAssertEqual(router.choose(inputTokens: 100, localCapacity: 500), hot ? .cloud : .onDevice)
                router.deviceConditions = { (false, false) }
                XCTAssertEqual(router.choose(inputTokens: 100, localCapacity: 500), .onDevice)
            }
        }
    }

    /// Pressure arriving after a plan is made prevents a queued, optional inference from starting.
    func testQueuedProbeRechecksDevice() async throws {
        for hot in [false, true] {
            let router = owner()
            var changed = false
            router.deviceConditions = { (changed && !hot, changed && hot) }
            let context = try RoutingRequestContext(deadline: .unlimited, observer: nil)
            let result = try await router.performDetailed(context: context, inputTokens: 100, localContextCapacity: 500,
                policy: .automatic, workload: .init(), availability: .init(), onDecision: { _ in changed = true },
                shouldFallback: { _, _ in false }, cloud: { _, _ in "ok" },
                onDevice: { _, _ in XCTFail("Avoid optional work under pressure"); return "local" })
            await router.waitForCalibration()
            XCTAssertEqual(result.value, "ok")
            XCTAssertNil(router.lastCalibrationAttempt)
        }
    }

    /// Neither real nor injected power state is consulted by any of the original presets.
    func testDisabledDeviceFactorDoesNotReadTheSystem() async throws {
        let router = owner(configuration: .init(factors: [.network, .providerLoad]))
        router.deviceConditions = { XCTFail("Device factor was disabled"); return (true, true) }
        XCTAssertEqual(router.preview(inputTokens: 100, localContextCapacity: 500).calibrationRoute, .onDevice)
        _ = try await router.respond(inputTokens: 100, localContextCapacity: 500, cloud: { "cloud" }, onDevice: { "local" })
        await router.waitForCalibration()
        XCTAssertEqual(router.lastCalibrationAttempt?.route, .onDevice)
    }

    /// A running provider can be bypassed, including when another request uses a strict policy.
    func testBusyProviderProperty() async throws {
        for busy in [InferenceRoute.onDevice, .cloud] {
            for count in 1...3 {
                let router = owner()
                let gates = (0..<count).map { _ in ControlledRoutingProvider() }
                defer { for gate in gates { gate.release() } }
                let tasks = gates.map { gate in
                    Task {
                        try await router.respond(inputTokens: 100, localContextCapacity: 500,
                            policy: busy == .cloud ? .cloudRequired : .localOnly,
                            cloud: { await gate.call() }, onDevice: { await gate.call() })
                    }
                }
                for gate in gates { await gate.started.wait() }
                for (gate, task) in zip(gates, tasks) {
                    let preview = router.preview(inputTokens: 100, localContextCapacity: 500)
                    XCTAssertEqual(preview.firstRoute, busy == .cloud ? .onDevice : .cloud)
                    XCTAssertEqual(preview.decision.reason, .providerBusy)
                    XCTAssertNil(preview.calibrationRoute)
                    let result = try await router.respondDetailed(inputTokens: 100, localContextCapacity: 500,
                        cloud: { "cloud" }, onDevice: { "local" })
                    XCTAssertEqual(result.decision, preview.decision)
                    XCTAssertEqual(result.route, preview.firstRoute)
                    XCTAssertNil(router.lastCalibrationAttempt)
                    gate.release()
                    _ = try await task.value
                }
                let idle = router.decision(inputTokens: 100, localCapacity: 500)
                XCTAssertEqual(idle.assessment?.conditions, RoutingConditions())
                XCTAssertNotEqual(idle.reason, .providerBusy)
            }
        }
    }

    /// Completion of the caller and exit of a noncooperative provider are independent events.
    func testAbandonedProviderRemainsBusyUntilExit() async throws {
        let router = owner()
        let gate = ControlledRoutingProvider()
        defer { gate.release() }
        let task = Task {
            try await router.respond(inputTokens: 100, localContextCapacity: 500, policy: .cloudRequired,
                cloud: { await gate.call() }, onDevice: { "local" })
        }
        await gate.started.wait()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        let preview = router.preview(inputTokens: 100, localContextCapacity: 500)
        XCTAssertEqual(preview.firstRoute, .onDevice)
        XCTAssertEqual(preview.decision.assessment?.conditions.cloudBusy, true)
        gate.release()
        await gate.finished.wait()
        XCTAssertEqual(router.decision(inputTokens: 100, localCapacity: 500).assessment?.conditions.cloudBusy, false)
        XCTAssertTrue(router.profile.samples.isEmpty)
    }

    /// Device preference cannot skip an app's required validation or trigger speculative work.
    func testValidatedSelectionIsIndependent() async throws {
        let router = owner()
        router.deviceConditions = { (false, true) }
        let validator = RoutingValidator<String>(id: "needs-local-check") { $0 == "ok" }
        let result = try await router.respondDetailed(inputTokens: 100, localContextCapacity: 500,
            validator: validator, cloud: { XCTFail("Local accepted"); return "cloud" }, onDevice: { "ok" })
        XCTAssertEqual(result.decision.reason, .localFirst)
        XCTAssertNil(result.decision.assessment)
        XCTAssertEqual(result.route, .onDevice)
        XCTAssertNil(router.lastCalibrationAttempt)
    }

    /// Changing preferences cannot loosen admission, increase the probe timeout or enable paired work.
    func testApplyingPresetsPreservesExecutionBoundaries() async throws {
        for paired in [false, true] {
            let original = RoutingConfiguration(requestDeadline: .after(.seconds(7)),
                calibration: paired ? .paired(refreshEvery: 3, timeout: .seconds(2)) : .singleProvider,
                cloudNetwork: .unrestrictedWiFiOrWired)
            let budget = RoutingCloudBudget(maximumCalls: 3)
            let router = AdaptiveRouter(monitorConnection: false, configuration: original,
                persistence: .memoryOnly, cloudBudget: budget)
            router.updateConnection(.init(kind: .wifi))
            _ = try await router.respond(inputTokens: 100, localContextCapacity: 500,
                policy: .cloudRequired, cloud: { "once" }, onDevice: { "unused" })
            router.updateSelectionThresholds(from: .adaptive)
            XCTAssertTrue(router.configuration.factors.isEmpty)
            XCTAssertEqual(router.configuration.calibration, original.calibration)
            for preset in [RoutingConfiguration.adaptive, .qualityFirst, .balanced, .fastest] {
                router.applySelectionPreset(preset)
                XCTAssertEqual(router.configuration.factors, preset.factors)
                XCTAssertEqual(router.configuration.minimumSamples, preset.minimumSamples)
                XCTAssertEqual(router.configuration.requestDeadline, original.requestDeadline)
                XCTAssertEqual(router.configuration.cloudNetwork, original.cloudNetwork)
                let frequency = preset.factors.isEmpty ? 1 : 10
                XCTAssertEqual(router.configuration.calibration,
                    paired ? .paired(refreshEvery: frequency, timeout: .seconds(2)) : .singleProvider)
                XCTAssertEqual(router.profile.samples.count, 1)
                XCTAssertEqual(router.cloudBudget?.remainingCalls, 2)
            }
            router.updateConnection(.init(kind: .cellular))
            XCTAssertNil(router.preview(inputTokens: 100, localContextCapacity: 500, policy: .cloudRequired).firstRoute)
        }
    }

    /// An operation that started before a preset change still occupies its lane until it returns.
    func testEnablingLoadDuringAnActiveCall() async throws {
        let router = owner(configuration: .fastest)
        let gate = ControlledRoutingProvider()
        defer { gate.release() }
        let request = Task {
            try await router.respond(inputTokens: 100, localContextCapacity: 500, policy: .cloudRequired,
                cloud: { await gate.call() }, onDevice: { "local" })
        }
        await gate.started.wait()
        router.applySelectionPreset(.adaptive)
        XCTAssertEqual(router.decision(inputTokens: 100, localCapacity: 500).reason, .providerBusy)
        gate.release()
        _ = try await request.value
        XCTAssertEqual(router.decision(inputTokens: 100, localCapacity: 500).assessment?.conditions.cloudBusy, false)
    }
}
