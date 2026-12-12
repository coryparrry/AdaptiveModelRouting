import Foundation
import XCTest
@testable import AdaptiveModelRouting

/// Checks soft network preference independently of the hard cloud dispatch rule.
@MainActor
final class CloudNetworkTests: XCTestCase {
    private let kinds: [PerformanceProfile.Connection.Kind] = [.wifi, .wired, .unknown, .offline, .cellular, .other]

    /// Creates an unmonitored owner with a nonzero allowance for optional and foreground work.
    private func owner() -> AdaptiveRouter {
        AdaptiveRouter(monitorConnection: false, configuration: .init(cloudNetwork: .unrestrictedWiFiOrWired),
            persistence: .memoryOnly, cloudBudget: .init(maximumCalls: 5, maximumCalibrationCalls: 2))
    }

    /// An otherwise available provider still needs a ready path before a restricted probe can run.
    func testCalibrationReadinessProperty() {
        let profile = PerformanceProfile()
        let now = Date(timeIntervalSinceReferenceDate: 10)
        for kind in kinds {
            let connection = PerformanceProfile.Connection(kind: kind)
            for rule in [RoutingCloudNetwork.any, .unrestrictedWiFiOrWired] {
                let configuration = RoutingConfiguration(cloudNetwork: rule)
                for ready in [false, true] {
                    let allowed = rule == .any || (ready && (kind == .wifi || kind == .wired))
                    let decision = profile.executionDecision(inputTokens: 100, localCapacity: 500,
                        connection: connection, now: now, configuration: configuration, policy: .automatic,
                        workload: .init(), availability: .init(), lastCloudUse: nil, lastLocalLearning: nil,
                        pathReady: ready)
                    let probe = profile.needsCalibration(inputTokens: 100, localCapacity: 500,
                        connection: connection, now: now, configuration: configuration, policy: .automatic,
                        workload: .init(), availability: .init(), decision: decision, pathReady: ready)
                    XCTAssertEqual(decision.reason == .cloudNetworkRestricted, !allowed)
                    XCTAssertEqual(probe, allowed && kind != .offline ? true : nil, "\(kind), \(rule), ready \(ready)")
                }
            }
        }
    }

    /// Check call counts independently of decisions for all coarse paths, flags, policies and request formats.
    func testNetworkDispatchProperty() async throws {
        var cases = 0
        for kind in kinds {
            for expensive in [false, true] {
                for constrained in [false, true] {
                    let allowed = (kind == .wifi || kind == .wired) && !expensive && !constrained
                    let path = PerformanceProfile.Connection(kind: kind, expensive: expensive, constrained: constrained)
                    for policy in [RoutingPolicy.automatic, .localOnly, .cloudRequired] {
                        for api in 0..<3 {
                            cases += 1
                            let router = owner()
                            router.updateConnection(path)
                            let cloud = allowed && policy != .localOnly
                            let local = policy != .cloudRequired
                            let preview = router.preview(inputTokens: 100, localContextCapacity: 500, policy: policy)
                            XCTAssertEqual(preview.availability.cloud, cloud)
                            XCTAssertEqual(preview.firstRoute, cloud ? .cloud : (local ? .onDevice : nil))
                            XCTAssertEqual(preview.calibrationRoute, cloud && local ? .onDevice : nil)
                            XCTAssertEqual(preview.blockedStatus, cloud || local ? nil : .unavailable)
                            XCTAssertEqual(preview.decision.reason == .cloudNetworkRestricted, !allowed && policy != .localOnly)
                            var calls: [InferenceRoute] = []
                            var completed: RoutingResult<String>?
                            if api == 0 {
                                completed = try await router.respondDetailed(inputTokens: 100, localContextCapacity: 500,
                                    policy: policy, cloud: { calls.append(.cloud); return "cloud" },
                                    onDevice: { calls.append(.onDevice); return "local" })
                            } else {
                                let stream = api == 1 ? router.streamOwned(inputTokens: 100, localContextCapacity: 500,
                                    policy: policy, cloud: { calls.append(.cloud); return RoutingProviderStream { $0.yield("cloud") } },
                                    onDevice: { calls.append(.onDevice); return RoutingProviderStream { $0.yield("local") } })
                                : router.stream(inputTokens: 100, localContextCapacity: 500, policy: policy,
                                    cloud: { calls.append(.cloud); return AsyncThrowingStream { $0.yield("cloud"); $0.finish() } },
                                    onDevice: { calls.append(.onDevice); return AsyncThrowingStream { $0.yield("local"); $0.finish() } })
                                for try await event in stream {
                                    if case .completed(let result) = event { completed = result }
                                }
                            }
                            await router.waitForCalibration()
                            let result = try XCTUnwrap(completed)
                            XCTAssertEqual(result.decision, preview.decision)
                            XCTAssertEqual(result.route, preview.firstRoute)
                            XCTAssertEqual(calls.filter { $0 == .cloud }.count, cloud ? 1 : 0)
                            XCTAssertEqual(calls.filter { $0 == .onDevice }.count, local ? 1 : 0)
                            XCTAssertEqual(router.cloudBudget?.usedCalls, cloud ? 1 : 0)
                        }
                    }
                }
            }
        }
        XCTAssertEqual(cases, 216)
    }

    /// A prohibited path cannot run optional paid work, even with enough spare allowance and local history.
    func testColdPathAndCalibrationTransitions() async throws {
        let router = owner()
        XCTAssertFalse(router.allowsCloudOnCurrentNetwork)
        XCTAssertEqual(router.preview(inputTokens: 101, localContextCapacity: 500).blockedStatus, .requiresChunking)
        for _ in 0..<5 {
            let result = try await router.respondDetailed(inputTokens: 100, localContextCapacity: 500,
                cloud: { XCTFail("No path"); return "cloud" }, onDevice: { "ok" })
            XCTAssertEqual(result.decision.reason, .cloudNetworkRestricted)
            XCTAssertNil(router.lastCalibrationAttempt)
        }
        router.updateConnection(.init(kind: .wifi))
        XCTAssertEqual(router.preview(inputTokens: 100, localContextCapacity: 500).calibrationRoute, .cloud)
        router.updateConnection(.init(kind: .wifi, constrained: true))
        XCTAssertNil(router.preview(inputTokens: 100, localContextCapacity: 500).calibrationRoute)
        XCTAssertEqual(router.cloudBudget?.usedCalls, 0)
        XCTAssertFalse(RoutingCloudNetwork.unrestrictedWiFiOrWired.permits(.init(kind: .wifi), pathReady: false))
    }

    /// A previously captured snapshot cannot authorize a later, standalone operation.
    func testMeasurementUsesLiveConnection() async throws {
        for kind in kinds {
            let router = owner()
            router.updateConnection(.init(kind: .wifi))
            let old = router.snapshot()
            router.updateConnection(.init(kind: kind))
            var called = false
            let permitted = kind == .wifi || kind == .wired
            do {
                _ = try await router.measure(model: .cloud, inputTokens: 100, snapshot: old) { called = true; return "ok" }
                XCTAssertTrue(permitted)
            } catch is RoutingCloudNetwork.Restricted { XCTAssertFalse(permitted) }
            XCTAssertEqual(called, permitted)
            XCTAssertEqual(router.cloudBudget?.usedCalls, permitted ? 1 : 0)
            XCTAssertTrue(router.profile.samples.isEmpty)
            XCTAssertTrue(router.profile.failures.isEmpty)
        }
    }

    /// Changing networks during local generation must not convert a permitted fallback into a cellular dispatch.
    func testFallbackUsesLiveConnection() async throws {
        for kind in kinds {
            for rejected in [false, true] {
                let router = owner()
                router.updateConnection(.init(kind: .wifi))
                let validator = RoutingValidator<String>(id: "complete") { $0 == "ok" }
                var called = false
                let permitted = kind == .wifi || kind == .wired
                do {
                    let result = try await router.respondDetailed(inputTokens: 100, localContextCapacity: 500,
                        validator: validator, cloud: { called = true; return "ok" }, onDevice: {
                            router.updateConnection(.init(kind: kind))
                            if rejected { return "bad" }
                            throw URLError(.timedOut)
                        })
                    XCTAssertTrue(permitted)
                    XCTAssertTrue(result.didFallback)
                    XCTAssertEqual(result.value, "ok")
                } catch let error as URLError {
                    XCTAssertFalse(permitted || rejected)
                    XCTAssertEqual(error.code, .timedOut)
                } catch let error as RoutingValidationError {
                    XCTAssertTrue(rejected && !permitted)
                    XCTAssertEqual(error.route, .onDevice)
                }
                XCTAssertEqual(called, permitted)
                XCTAssertEqual(router.cloudBudget?.usedCalls, permitted ? 1 : 0)
            }
        }
    }

    /// Weak links are preferences. An app can still recover in the cloud when local generation fails.
    func testSoftNetworkPreferenceKeepsFallback() async throws {
        for path in [PerformanceProfile.Connection(kind: .cellular, expensive: true), .init(kind: .wifi, constrained: true)] {
            let router = AdaptiveRouter(monitorConnection: false, configuration: .init(factors: [.network]), persistence: .memoryOnly)
            router.updateConnection(path)
            let preview = router.preview(inputTokens: 100, localContextCapacity: 500)
            XCTAssertEqual(preview.decision.reason, .networkPressure)
            XCTAssertEqual(preview.firstRoute, .onDevice)
            XCTAssertEqual(preview.fallbackRoute, .cloud)
            XCTAssertNil(preview.calibrationRoute)
            let result = try await router.respondDetailed(inputTokens: 100, localContextCapacity: 500,
                cloud: { "ok" }, onDevice: { throw URLError(.timedOut) })
            XCTAssertEqual(result.attempts.map(\.route), [.onDevice, .cloud])
            XCTAssertEqual(result.value, "ok")
        }
        let weak = PerformanceProfile().decision(inputTokens: 100, localCapacity: 500,
            connection: .init(kind: .wifi), now: .now, configuration: .adaptive, conditions: .init(weakLink: true))
        XCTAssertEqual(weak.reason, .networkPressure)
        XCTAssertTrue(weak.assessment?.networkPressure == true)
    }
}
