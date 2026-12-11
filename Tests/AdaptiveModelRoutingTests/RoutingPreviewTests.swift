import Foundation
import XCTest
@testable import AdaptiveModelRouting

/// Compares preview output to independent provider call records for unchanged inputs.
@MainActor
final class RoutingPreviewTests: XCTestCase {
    /// An idle owner and successful providers make the plan exactly observable without timing assumptions.
    func testPreviewMatchesDispatchProperty() async throws {
        var cases = 0
        for policy in [RoutingPolicy.automatic, .localOnly, .cloudRequired] {
            for local in [false, true] {
                for cloud in [false, true] {
                    for capacity in [Int.min, 399, 499, 500, Int.max] {
                        for quota in [CloudQuotaStatus.available, .approachingLimit, .exhausted] {
                            for limit in 0...1 {
                                for validated in [true, false] {
                                    cases += 1
                                    let budget = RoutingCloudBudget(maximumCalls: limit)
                                    let router = AdaptiveRouter(monitorConnection: false, persistence: .memoryOnly, cloudBudget: budget)
                                    let ready = RoutingAvailability(onDevice: local, cloud: cloud, cloudQuota: quota)
                                    var calls: [InferenceRoute] = []
                                    var checks = 0
                                    let rule = RoutingValidator<String>(id: "test") { _ in checks += 1; return true }
                                    let preview = validated
                                        ? router.preview(inputTokens: 100, localContextCapacity: capacity, policy: policy,
                                            availability: ready, validator: rule)
                                        : router.preview(inputTokens: 100, localContextCapacity: capacity, policy: policy, availability: ready)
                                    XCTAssertEqual(budget.remainingCalls, limit)
                                    XCTAssertEqual(checks, 0)
                                    XCTAssertNil(router.lastCalibrationAttempt)
                                    XCTAssertTrue(router.profile.samples.isEmpty)
                                    let result = try await router.respondDetailed(inputTokens: 100, localContextCapacity: capacity,
                                        policy: policy, availability: ready, validator: validated ? rule : nil,
                                        cloud: { calls.append(.cloud); return "cloud" },
                                        onDevice: { calls.append(.onDevice); return "local" })
                                    await router.waitForCalibration()
                                    XCTAssertEqual(preview.decision, result.decision)
                                    XCTAssertEqual(preview.availability, result.availability)
                                    XCTAssertEqual(preview.firstRoute, result.route)
                                    XCTAssertEqual(preview.blockedStatus, result.status == .completed ? nil : result.status)
                                    XCTAssertEqual(preview.calibrationRoute, router.lastCalibrationAttempt?.route)
                                    XCTAssertEqual(Set(calls), Set([preview.firstRoute, preview.calibrationRoute].compactMap { $0 }))
                                    let both = policy == .automatic && local && cloud && capacity >= 500 && quota == .available && limit == 1
                                    XCTAssertEqual(preview.fallbackRoute, both ? (validated ? .cloud : .onDevice) : nil)
                                    XCTAssertEqual(preview.localInputLimit, local && policy != .cloudRequired && capacity >= 400 ? capacity - 400 : nil)
                                }
                            }
                        }
                    }
                }
            }
        }
        XCTAssertEqual(cases, 720)
    }

    /// Repeated display of a plan must not consume the next due calibration request.
    func testPreviewLeavesCadenceUntouched() async throws {
        let configuration = RoutingConfiguration(calibration: .paired(refreshEvery: 3))
        let profiles = try CostProfiles()
        defer { profiles.cleanup() }
        let scenario = CostScenario(policy: .automatic, paired: true, training: .cloudFaster,
            localReady: true, cloudReady: true, offline: false, capacity: 8192, cloud: .success, local: .success)
        let router = try profiles.router(scenario, configuration: configuration)
        for index in 1...3 {
            for _ in 0..<20 {
                let preview = router.preview(inputTokens: 100, localContextCapacity: 8192, workload: profiles.workload)
                XCTAssertEqual(preview.firstRoute, .cloud)
                XCTAssertEqual(preview.calibrationRoute, index == 3 ? .onDevice : nil)
            }
            _ = try await router.respond(inputTokens: 100, localContextCapacity: 8192,
                workload: profiles.workload, cloud: { "cloud" }, onDevice: { "local" })
            await router.waitForCalibration()
            XCTAssertEqual(router.lastCalibrationAttempt?.route, index == 3 ? .onDevice : nil)
        }
    }
}
