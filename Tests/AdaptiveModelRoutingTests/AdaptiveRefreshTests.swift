import Foundation
import XCTest
@testable import AdaptiveModelRouting

/// Recent context should not freeze either lane out of future calibration.
final class AdaptiveRefreshTests: XCTestCase {
    private let wifi = PerformanceProfile.Connection(kind: .wifi)
    private let now = Date(timeIntervalSinceReferenceDate: 810_000_000)

    /// Once a lane is due for rechecking, stale deadline misses on it must release the optional calibration slot.
    func testExpiredDeadlineEvidenceReopensRefreshProperty() {
        for slow in [InferenceRoute.onDevice, .cloud] {
            for halfLife in [10, 30, 300] {
                let age = Double(halfLife)
                let settings = RoutingConfiguration(cloudRetryInterval: age, localRefreshInterval: age,
                    requestDeadline: .after(.seconds(1)), predictionHalfLife: age, factors: [.deadline])
                for elapsed in [age - 1, age + 1, age * 2] {
                    var profile = PerformanceProfile()
                    let fast: InferenceRoute = slow == .cloud ? .onDevice : .cloud
                    for _ in 0..<3 {
                        profile.record(model: slow, tokens: 100, seconds: 1.4, connection: wifi,
                            now: now.addingTimeInterval(-elapsed))
                    }
                    for _ in 0..<3 {
                        profile.record(model: fast, tokens: 100, seconds: 0.5, connection: wifi, now: now)
                    }
                    let decision = profile.decision(inputTokens: 100, localCapacity: 500, connection: wifi, now: now,
                        configuration: settings)
                    XCTAssertEqual(decision.route, fast)
                    XCTAssertNotNil(decision.cloudEstimate)
                    XCTAssertNotNil(decision.localEstimate)
                    let required = profile.needsCalibration(inputTokens: 100, localCapacity: 500, connection: wifi,
                        now: now, configuration: settings, policy: .automatic, workload: .init(), availability: .init(),
                        decision: decision, pathReady: true)
                    XCTAssertEqual(required, elapsed < age ? nil : true)
                    XCTAssertEqual(decision.reason == .deadlineFit, elapsed < age)
                }
            }
        }
    }

    /// Sparse fresh traffic must not revive a stale first-update advantage on a different day.
    func testOldStreamMediansNeedFreshSupport() {
        for recentCount in 0...3 {
            var profile = PerformanceProfile()
            for index in 0..<6 {
                let date = index < 6 - recentCount ? now.addingTimeInterval(-3600) : now
                profile.record(model: .cloud, tokens: 100, seconds: 1, connection: wifi,
                    now: date, firstUpdateSeconds: 0.8)
                profile.record(model: .onDevice, tokens: 100, seconds: 1.1, connection: wifi,
                    now: date, firstUpdateSeconds: 0.1)
            }
            let decision = profile.decision(inputTokens: 100, localCapacity: 500, connection: wifi, now: now,
                configuration: .adaptive, responseMode: .streaming)
            XCTAssertEqual(decision.reason, recentCount < 3 ? .cloudPreferred : .firstUpdate)
            XCTAssertEqual(decision.assessment?.cloudStream?.sampleCount, recentCount < 3 ? nil : 3)
        }
    }

    /// An unobserved alternate lane can still supply evidence when only the selected lane has been slow.
    func testSlowForegroundDoesNotPreventColdCalibration() {
        for known in [InferenceRoute.cloud, .onDevice] {
            var profile = PerformanceProfile()
            for _ in 0..<3 { profile.record(model: known, tokens: 100, seconds: 2, connection: wifi, now: now) }
            let config = RoutingConfiguration(requestDeadline: .after(.seconds(1)), factors: [.deadline])
            let decision = profile.decision(inputTokens: 100, localCapacity: 500, connection: wifi, now: now,
                configuration: config)
            XCTAssertEqual(decision.route, known)
            XCTAssertEqual(profile.needsCalibration(inputTokens: 100, localCapacity: 500, connection: wifi,
                now: now, configuration: config, policy: .automatic, workload: .init(), availability: .init(),
                decision: decision, pathReady: true), true)
        }
    }
}
