import Foundation
import XCTest
@testable import AdaptiveModelRouting

/// Tests the difference between early feedback and a fast complete answer.
final class StreamTimingTests: XCTestCase {
    private let wifi = PerformanceProfile.Connection(kind: .wifi)
    private let now = Date(timeIntervalSinceReferenceDate: 810_000_000)

    /// Builds strictly comparable stream histories with separate first and last snapshot latencies.
    private func profile(early: InferenceRoute, lead: Double, delay: Double, count: Int = 4,
        now: Date? = nil) -> PerformanceProfile {
        var profile = PerformanceProfile()
        for index in 0..<count {
            let date = (now ?? self.now).addingTimeInterval(Double(index - count))
            for route in [InferenceRoute.onDevice, .cloud] {
                profile.record(model: route, tokens: 100, seconds: route == early ? 1 + delay : 1,
                    connection: wifi, now: date, firstUpdateSeconds: route == early ? 0.875 - lead : 0.875)
            }
        }
        return profile
    }

    /// Validate the break-even point exactly with binary fractions, in both directions.
    func testFirstUpdateTradeoffProperty() {
        var cases = 0
        for early in [InferenceRoute.cloud, .onDevice] {
            let fast: InferenceRoute = early == .cloud ? .onDevice : .cloud
            for lag in 1...8 {
                for lead in 0...7 {
                    let history = profile(early: early, lead: Double(lead) / 8, delay: Double(lag) / 8)
                    for minimum in 0...3 {
                        cases += 1
                        let config = RoutingConfiguration(customizing: .adaptive,
                            minimumFirstUpdateSavingSeconds: Double(minimum) / 8)
                        let decision = history.decision(inputTokens: 100, localCapacity: 500,
                            connection: wifi, now: now, configuration: config, responseMode: .streaming)
                        let switchProvider = lead > lag && lead - lag >= minimum
                        XCTAssertEqual(decision.route, switchProvider ? early : fast)
                        XCTAssertEqual(decision.reason == .firstUpdate, switchProvider)
                        XCTAssertEqual(history.choose(inputTokens: 100, localCapacity: 500, connection: wifi,
                            now: now, configuration: config), fast)
                    }
                }
            }
        }
        XCTAssertEqual(cases, 512)
    }

    /// A deadline, device pressure, custom margins and hard policy all take precedence.
    func testFirstUpdateCannotOverrideEarlierConstraints() {
        let history = profile(early: .onDevice, lead: 0.75, delay: 0.25)
        for config in [RoutingConfiguration.fastest, .init(customizing: .adaptive, factors: [.deadline]),
                       .init(customizing: .adaptive, minimumLocalSavingSeconds: 0.75),
                       .init(customizing: .adaptive, minimumLocalSavingFraction: 0.75),
                       .init(customizing: .adaptive, minimumFirstUpdateSavingSeconds: 0.6)] {
            XCTAssertEqual(history.choose(inputTokens: 100, localCapacity: 500, connection: wifi,
                now: now, configuration: config, responseMode: .streaming), .cloud)
        }
        let cutoff = history.decision(inputTokens: 100, localCapacity: 500, connection: wifi, now: now,
            configuration: .adaptive, deadline: .after(.milliseconds(1100)), responseMode: .streaming)
        XCTAssertEqual(cutoff.reason, .deadlineFit)
        XCTAssertEqual(cutoff.route, .cloud)
        XCTAssertEqual(history.decision(inputTokens: 100, localCapacity: 500, connection: wifi, now: now,
            configuration: .adaptive, conditions: .init(thermalPressure: true), responseMode: .streaming).reason, .thermalPressure)
        XCTAssertEqual(history.decision(inputTokens: 100, localCapacity: 500, connection: wifi, now: now,
            configuration: .adaptive, policy: .cloudRequired, responseMode: .streaming).reason, .cloudRequired)
        XCTAssertEqual(history.decision(inputTokens: 100, localCapacity: 500, connection: wifi, now: now,
            configuration: .adaptive, responseMode: .streaming).reason, .firstUpdate)
    }

    /// Complete responses and malformed observations cannot supply missing first updates.
    func testMissingFirstUpdatesAndLegacyCacheProperty() throws {
        for first in [nil, Double.nan, .infinity, -.infinity, -1, 1.01] as [Double?] {
            var history = profile(early: .onDevice, lead: 0.75, delay: 0.25, count: 2)
            history.record(model: .cloud, tokens: 100, seconds: 1, connection: wifi, now: now, firstUpdateSeconds: first)
            history.record(model: .onDevice, tokens: 100, seconds: 1.25, connection: wifi, now: now)
            let bytes = try JSONEncoder().encode(history)
            let restored = try JSONDecoder().decode(PerformanceProfile.self, from: bytes)
            let decision = restored.decision(inputTokens: 100, localCapacity: 500, connection: wifi, now: now,
                configuration: .adaptive, responseMode: .streaming)
            XCTAssertNil(decision.assessment?.cloudStream)
            XCTAssertNil(decision.assessment?.localStream)
            XCTAssertEqual(decision.reason, .cloudPreferred)
            XCTAssertEqual(restored.samples.compactMap(\.firstUpdateSeconds).count, 4)
        }
    }

    /// A single exceptionally slow start or unrelated complete response must not erase a consistent lead.
    func testStreamMediansUseOnlyPairedFirstAndLastObservations() throws {
        var history = profile(early: .onDevice, lead: 0.75, delay: 0.25, count: 3)
        history.record(model: .onDevice, tokens: 100, seconds: 9, connection: wifi, now: now, firstUpdateSeconds: 8)
        history.record(model: .cloud, tokens: 100, seconds: 0.01, connection: wifi, now: now)
        let decision = history.decision(inputTokens: 100, localCapacity: 500, connection: wifi, now: now,
            configuration: .adaptive, responseMode: .streaming)
        let assessment = try XCTUnwrap(decision.assessment)
        XCTAssertEqual(assessment.localStream?.firstUpdateSeconds, 0.125)
        XCTAssertEqual(assessment.localStream?.completionSeconds, 1.25)
        XCTAssertEqual(assessment.localStream?.sampleCount, 4)
        XCTAssertEqual(assessment.cloudStream?.sampleCount, 3)
        XCTAssertEqual(decision.reason, .firstUpdate)
    }

    /// Confirm real stream dispatch against the plan from a restored, timing-only profile.
    @MainActor
    func testPreviewMatchesRestoredStreamChoice() async throws {
        for early in [InferenceRoute.onDevice, .cloud] {
            let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let history = profile(early: early, lead: 0.75, delay: 0.25, now: .now)
            let data = try JSONSerialization.jsonObject(with: JSONEncoder().encode(history))
            let cache: [String: Any] = ["version": 1, "system": "timing", "profile": data]
            try JSONSerialization.data(withJSONObject: cache).write(to: directory.appendingPathComponent("latency.json"))
            let router = AdaptiveRouter(directory: directory, system: "timing", monitorConnection: false,
                configuration: .init(calibration: .singleProvider, factors: [.firstUpdate]))
            router.updateConnection(wifi)
            let preview = router.preview(inputTokens: 100, localContextCapacity: 500, responseMode: .streaming)
            XCTAssertEqual(preview.firstRoute, early)
            XCTAssertNotEqual(router.preview(inputTokens: 100, localContextCapacity: 500).firstRoute, early)
            XCTAssertEqual(router.choose(inputTokens: 100, localCapacity: 500, responseMode: .streaming), early)
            var calls: [InferenceRoute] = []
            var completed: RoutingResult<String>?
            let stream = router.stream(inputTokens: 100, localContextCapacity: 500,
                cloud: { calls.append(.cloud); return AsyncThrowingStream { $0.yield("cloud"); $0.finish() } },
                onDevice: { calls.append(.onDevice); return AsyncThrowingStream { $0.yield("local"); $0.finish() } })
            for try await event in stream {
                if case .completed(let result) = event { completed = result }
            }
            XCTAssertEqual(completed?.decision, preview.decision)
            XCTAssertEqual(calls, [early])
            XCTAssertNotNil(completed?.attempts.first?.firstUpdateSeconds)
        }
    }

    /// Both foreground and hidden streams train only when measurement is enabled and the stream completes.
    @MainActor
    func testSuccessfulProbeAndForegroundCollection() async throws {
        for enabled in [true, false] {
            let router = AdaptiveRouter(monitorConnection: false,
                configuration: .init(factors: enabled ? [.firstUpdate] : []), persistence: .memoryOnly)
            var attempts: [RoutingAttempt] = []
            var updates: [String] = []
            let stream = router.streamOwned(inputTokens: 100, localContextCapacity: 500, onAttempt: { attempts.append($0) },
                cloud: { RoutingProviderStream { $0.yield("c"); $0.yield("cloud") } },
                onDevice: { RoutingProviderStream { $0.yield("l"); $0.yield("local") } })
            for try await event in stream {
                if case .update(let text, _) = event { updates.append(text) }
            }
            await router.waitForCalibration()
            XCTAssertEqual(updates.last, "cloud")
            XCTAssertTrue(updates.allSatisfy { "cloud".hasPrefix($0) })
            XCTAssertEqual(router.profile.samples.count, 2)
            let probe = try XCTUnwrap(router.lastCalibrationAttempt)
            XCTAssertEqual(attempts.count, 1)
            for attempt in attempts + [probe] {
                let sample = try XCTUnwrap(router.profile.samples.first { $0.model == attempt.route })
                XCTAssertEqual(sample.firstUpdateSeconds, attempt.firstUpdateSeconds)
                XCTAssertEqual(sample.firstUpdateSeconds != nil, enabled)
                XCTAssertLessThanOrEqual(sample.firstUpdateSeconds ?? 0, sample.seconds)
            }
        }
    }

    /// Reusing a secondary stream must time the foreground wait and train the original provider exactly once.
    @MainActor
    func testPromotedStreamTimingProperty() async throws {
        let profiles = try CostProfiles(cloudAge: 601)
        defer { profiles.cleanup() }
        for primary in [InferenceRoute.cloud, .onDevice] {
            let recovery: InferenceRoute = primary == .cloud ? .onDevice : .cloud
            let scenario = CostScenario(policy: .automatic, paired: true,
                training: primary == .cloud ? .cold : .localFaster, localReady: true, cloudReady: true,
                offline: false, capacity: 8192, cloud: .success, local: .success)
            for enabled in [false, true] {
                for finishedEarly in [false, true] {
                    for snapshots in [1, 3] {
                        let router = try profiles.router(scenario, configuration: .init(factors: enabled ? [.firstUpdate] : []))
                        let originalCount = router.profile.samples.count
                        let failed = RoutingTestSignal()
                        var calls: [InferenceRoute] = []
                        var reported: [RoutingAttempt] = []
                        var updates: [String] = []
                        var result: RoutingResult<String>?
                        /// Force both possible completion orders without relying on a wall-clock delay.
                        func provider(_ route: InferenceRoute) -> RoutingProviderStream<String> {
                            calls.append(route)
                            return RoutingProviderStream { output in
                                if route == primary {
                                    if finishedEarly { await router.waitForCalibration() }
                                    return
                                }
                                if !finishedEarly { await failed.wait() }
                                for index in 1...snapshots { output.yield("snapshot \(index)") }
                            }
                        }
                        let stream = router.streamOwned(inputTokens: 100, localContextCapacity: 8192, workload: profiles.workload,
                            onAttempt: { reported.append($0); if $0.route == primary { failed.signal() } },
                            cloud: { provider(.cloud) }, onDevice: { provider(.onDevice) })
                        for try await event in stream {
                            if case .update(let text, _) = event { updates.append(text) }
                            if case .completed(let final) = event { result = final }
                        }
                        await router.waitForCalibration()
                        let completed = try XCTUnwrap(result)
                        XCTAssertEqual(completed.route, recovery)
                        XCTAssertEqual(completed.attempts, reported)
                        XCTAssertEqual(reported.map(\.route), [primary, recovery])
                        XCTAssertNil(reported.first?.firstUpdateSeconds)
                        XCTAssertEqual(updates, ["snapshot \(snapshots)"])
                        XCTAssertEqual(calls.count, 2)
                        XCTAssertEqual(Set(calls), [.cloud, .onDevice])
                        XCTAssertEqual(router.profile.samples.count, originalCount + 1)
                        let hidden = try XCTUnwrap(router.lastCalibrationAttempt)
                        XCTAssertEqual(hidden.route, recovery)
                        XCTAssertEqual(hidden.firstUpdateSeconds != nil, enabled)
                        XCTAssertEqual(router.profile.samples.last?.firstUpdateSeconds, hidden.firstUpdateSeconds)
                        let visible = try XCTUnwrap(reported.last)
                        XCTAssertEqual(visible.outcome, .succeeded)
                        XCTAssertEqual(visible.firstUpdateSeconds != nil, enabled)
                        if let first = visible.firstUpdateSeconds {
                            XCTAssertGreaterThanOrEqual(first, 0)
                            XCTAssertLessThanOrEqual(first, visible.seconds)
                        }
                    }
                }
            }
        }
    }

    /// A late promotion must not copy a provider latency longer than the complete foreground wait.
    @MainActor
    func testPromotedUpdateUsesForegroundClock() throws {
        for wait in [0, 1, 250, 2_000] {
            var clock = ContinuousClock.now
            let probe = try RoutingRequestContext(deadline: .unlimited, now: { clock }, observer: nil)
            try probe.begin(.onDevice)
            probe.recordDispatch(factors: [.firstUpdate])
            clock = clock.advanced(by: .seconds(1))
            probe.recordFirstUpdate()
            let foreground = try RoutingRequestContext(deadline: .unlimited, now: { clock }, observer: nil)
            try foreground.begin(.onDevice)
            clock = clock.advanced(by: .milliseconds(wait))
            probe.finishAttempt(.succeeded)
            foreground.recordPromotedUpdate(from: probe)
            clock = clock.advanced(by: .seconds(1))
            foreground.recordPromotedUpdate(from: probe)
            foreground.finishAttempt(.succeeded)
            XCTAssertEqual(foreground.attempts.last?.firstUpdateSeconds, Double(wait) / 1_000)
            XCTAssertEqual(probe.attempts.last?.firstUpdateSeconds, 1)
        }
    }

    /// A snapshot from a failed stream can be diagnosed but never becomes positive training evidence.
    @MainActor
    func testFailedStreamDoesNotTrainFirstUpdate() async throws {
        let router = AdaptiveRouter(monitorConnection: false,
            configuration: .init(calibration: .singleProvider, factors: [.firstUpdate]), persistence: .memoryOnly)
        var attempts: [RoutingAttempt] = []
        let stream = router.stream(inputTokens: 100, localContextCapacity: 500, onAttempt: { attempts.append($0) },
            cloud: { AsyncThrowingStream { $0.yield("partial"); $0.finish(throwing: URLError(.timedOut)) } },
            onDevice: { XCTFail("No restart after publishing"); return AsyncThrowingStream { $0.finish() } })
        do {
            for try await _ in stream {}
            XCTFail("Expected the original failure")
        } catch let error as URLError { XCTAssertEqual(error.code, .timedOut) }
        XCTAssertTrue(router.profile.samples.isEmpty)
        XCTAssertEqual(attempts.map(\.outcome), [.failed])
        XCTAssertNotNil(attempts.first?.firstUpdateSeconds)
    }

    /// Measurement is scoped to each provider, including when a recovery starts on the same context.
    @MainActor
    func testFirstSnapshotWinsAndRecoveryResetsTimer() throws {
        var clock = ContinuousClock.now
        let context = try RoutingRequestContext(deadline: .unlimited, now: { clock }, observer: nil)
        for route in [InferenceRoute.cloud, .onDevice] {
            try context.begin(route)
            context.recordDispatch(factors: [.firstUpdate])
            XCTAssertNil(context.firstUpdateSeconds)
            clock = clock.advanced(by: .milliseconds(125))
            context.recordFirstUpdate()
            clock = clock.advanced(by: .seconds(1))
            context.recordFirstUpdate()
            context.finishAttempt(.succeeded)
            XCTAssertEqual(context.attempts.last?.firstUpdateSeconds, 0.125)
        }
    }
}
