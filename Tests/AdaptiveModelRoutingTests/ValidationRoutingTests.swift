import Foundation
import XCTest
import AdaptiveModelRouting

/// Checks a real sequential cascade against an independent exact-call oracle.
@MainActor
final class ValidationRoutingTests: XCTestCase {
    private let validator = RoutingValidator<String>(id: "category-v1") { ["travel", "food"].contains($0) }

    /// Every combination returns only accepted output, without duplicate work, disallowed inference or shadow calls.
    func testAcceptanceProperty() async throws {
        var cases = 0
        for policy in [RoutingPolicy.automatic, .cloudRequired, .localOnly] {
            for ready in [true, false] {
                for capacity in [499, 500, 501] {
                    for quota in [CloudQuotaStatus.available, .approachingLimit, .exhausted] {
                        for limit in 0...1 {
                            for localOK in [true, false] {
                                for cloudOK in [true, false] {
                                    cases += 1
                                    let budget = RoutingCloudBudget(maximumCalls: limit, maximumCalibrationCalls: 1)
                                    let router = AdaptiveRouter(monitorConnection: false, persistence: .memoryOnly, cloudBudget: budget)
                                    let local = policy != .cloudRequired && ready && capacity >= 500
                                    let cloud = policy != .localOnly && limit > 0 && quota != .exhausted
                                        && (policy == .cloudRequired || quota != .approachingLimit)
                                    var expected: [InferenceRoute] = local ? [.onDevice] : []
                                    if cloud && !(local && localOK) { expected.append(.cloud) }
                                    let accepted = (local && localOK) || (cloud && cloudOK)
                                    var calls: [InferenceRoute] = []
                                    var attempts: [RoutingAttempt] = []
                                    do {
                                        let result = try await router.respondDetailed(inputTokens: 100, localContextCapacity: capacity,
                                            policy: policy, availability: .init(onDevice: ready, cloudQuota: quota),
                                            validator: validator, shouldFallback: { _, _ in XCTFail(); return false },
                                            onAttempt: { attempts.append($0) },
                                            cloud: { calls.append(.cloud); return cloudOK ? "food" : "bad" },
                                            onDevice: { calls.append(.onDevice); return localOK ? "travel" : "bad" })
                                        XCTAssertTrue(expected.isEmpty || accepted)
                                        XCTAssertEqual(result.value, accepted ? (local && localOK ? "travel" : "food") : nil)
                                        XCTAssertEqual(result.route, expected.last)
                                        XCTAssertEqual(result.didFallback, expected.count > 1)
                                    } catch let error as RoutingValidationError {
                                        XCTAssertFalse(accepted)
                                        XCTAssertEqual(error.route, expected.last)
                                    }
                                    await router.waitForCalibration()
                                    XCTAssertEqual(calls, expected)
                                    XCTAssertEqual(attempts.map(\.route), expected)
                                    XCTAssertEqual(attempts.map(\.outcome), expected.map {
                                        ($0 == .cloud ? cloudOK : localOK) ? .succeeded : .rejected
                                    })
                                    XCTAssertNil(router.lastCalibrationAttempt)
                                    XCTAssertEqual(budget.usedCalls, expected.contains(.cloud) ? 1 : 0)
                                    XCTAssertEqual(router.profile.samples.map(\.model), accepted ? [expected.last!] : [])
                                    XCTAssertTrue(router.profile.failures.isEmpty)
                                }
                            }
                        }
                    }
                }
            }
        }
        XCTAssertEqual(cases, 432)
    }

    /// The same workload learns a useful shortcut, then falls back to local if cloud quality changes.
    func testLearningAndRecovery() async throws {
        let router = AdaptiveRouter(monitorConnection: false, persistence: .memoryOnly)
        for count in 0...2 {
            let preview = router.decision(inputTokens: 100, localCapacity: 800, validator: validator)
            let result = try await router.respondDetailed(inputTokens: 100, localContextCapacity: 800,
                validator: validator, cloud: { "food" }, onDevice: { "bad" })
            XCTAssertEqual(preview, result.decision)
            XCTAssertEqual(preview.reason, count < 2 ? .localFirst : .validationHistory)
            XCTAssertEqual(preview.validationEvidence?.consecutiveLocalRejections, count)
            XCTAssertEqual(preview.validationEvidence?.lastCloudAccepted, count == 0 ? nil : true)
            XCTAssertEqual(result.attempts.map(\.route), count < 2 ? [.onDevice, .cloud] : [.cloud])
        }
        let result = try await router.respondDetailed(inputTokens: 100, localContextCapacity: 800,
            validator: validator, cloud: { "bad" }, onDevice: { "travel" })
        XCTAssertEqual(result.value, "travel")
        XCTAssertEqual(result.attempts.map(\.outcome), [.rejected, .succeeded])
        let next = router.decision(inputTokens: 100, localCapacity: 800, validator: validator)
        XCTAssertEqual(next.reason, .localFirst)
        XCTAssertEqual(next.validationEvidence?.consecutiveLocalRejections, 0)
        XCTAssertEqual(next.validationEvidence?.lastCloudAccepted, false)
    }

    /// App checks cannot cause runaway cloud promotion without proof that cloud output can pass.
    func testThresholdPropertyAndEvidenceIsolation() async throws {
        for threshold in 1...5 {
            let router = AdaptiveRouter(monitorConnection: false, persistence: .memoryOnly)
            let rule = RoutingValidator<Int>(id: "positive", rejectionThreshold: threshold) { $0 > 0 }
            for count in 1...threshold {
                let value = try await router.respond(inputTokens: 100, localContextCapacity: 800,
                    validator: rule, cloud: { 1 }, onDevice: { -1 })
                XCTAssertEqual(value, 1)
                for tokens in [0, 50, 80, 100, 133, 134, 200] {
                    let decision = router.decision(inputTokens: tokens, localCapacity: 800, validator: rule)
                    let related = (80...133).contains(tokens)
                    XCTAssertEqual(decision.route, count >= threshold && related ? .cloud : .onDevice)
                    XCTAssertEqual(decision.validationEvidence?.consecutiveLocalRejections, related ? count : 0)
                }
            }
            for workload in [RoutingWorkload(expectedOutputTokens: 10), .init(localSession: .reused), .init(cloudSession: .reused)] {
                XCTAssertEqual(router.decision(inputTokens: 100, localCapacity: 800, workload: workload, validator: rule).route, .onDevice)
            }
            XCTAssertEqual(router.decision(inputTokens: 100, localCapacity: 800, validator: validator).route, .onDevice)
            for offset in [-600.0, 301.0] {
                XCTAssertEqual(router.decision(inputTokens: 100, localCapacity: 800, now: .now.addingTimeInterval(offset),
                    validator: rule).route, .onDevice)
            }
            XCTAssertEqual(router.decision(inputTokens: 100, localCapacity: 800,
                availability: .init(cloudQuota: .exhausted), validator: rule).route, .onDevice)
            XCTAssertEqual(router.decision(inputTokens: 100, localCapacity: 800, policy: .localOnly, validator: rule).route, .onDevice)
            let result = try await router.respondDetailed(inputTokens: 100, localContextCapacity: 800,
                validator: rule, cloud: { -1 }, onDevice: { 2 })
            XCTAssertEqual(result.value, 2)
            XCTAssertEqual(result.decision.reason, .validationHistory)
        }
    }

    /// Persist only bounded metadata. A model replacement or explicit reset invalidates the old verdicts.
    func testDiskPrivacyAndReset() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let rule = RoutingValidator<String>(id: "sensitive-rule-name", rejectionThreshold: 1) { $0 == "private-valid-answer" }
        let first = AdaptiveRouter(directory: root, monitorConnection: false)
        _ = try await first.respond(inputTokens: 100, localContextCapacity: 800, validator: rule,
            cloud: { "private-valid-answer" }, onDevice: { "private-rejected-answer" })
        let data = try String(contentsOf: root.appendingPathComponent("latency.json"), encoding: .utf8)
        for secret in ["sensitive-rule-name", "private-valid-answer", "private-rejected-answer"] {
            XCTAssertFalse(data.contains(secret))
        }
        let next = AdaptiveRouter(directory: root, monitorConnection: false)
        XCTAssertEqual(next.decision(inputTokens: 100, localCapacity: 800, validator: rule).route, .cloud)
        next.updateCalibrationIdentifier("new-model")
        XCTAssertEqual(next.decision(inputTokens: 100, localCapacity: 800, validator: rule).route, .onDevice)
        _ = try await next.respond(inputTokens: 100, localContextCapacity: 800, validator: rule,
            cloud: { "private-valid-answer" }, onDevice: { "invalid" })
        try next.resetProfile()
        XCTAssertEqual(next.decision(inputTokens: 100, localCapacity: 800, validator: rule).route, .onDevice)
    }

    /// The deadline wins before a noncooperative operation can invoke the app check or start another provider.
    func testLateOutputCannotValidateOrEscalate() async throws {
        let router = AdaptiveRouter(monitorConnection: false, persistence: .memoryOnly)
        let blocked = ControlledRoutingProvider()
        defer { blocked.release() }
        let rule = RoutingValidator<String>(id: "late") { _ in XCTFail("Late answer was validated"); return false }
        var attempts: [RoutingAttempt] = []
        do {
            _ = try await router.respondDetailed(inputTokens: 100, localContextCapacity: 800,
                deadline: .after(.milliseconds(50)), validator: rule, onAttempt: { attempts.append($0) },
                cloud: { XCTFail(); return "unexpected" }, onDevice: { await blocked.call() })
            XCTFail()
        } catch let error as RoutingRequestError { XCTAssertEqual(error, .deadlineExceeded) }
        blocked.release()
        await blocked.finished.wait()
        XCTAssertEqual(attempts.map(\.outcome), [.timedOut])
        XCTAssertTrue(router.profile.samples.isEmpty)
        XCTAssertEqual(router.decision(inputTokens: 100, localCapacity: 800, validator: rule)
            .validationEvidence?.consecutiveLocalRejections, 0)
    }
}
