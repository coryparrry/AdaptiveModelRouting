import Foundation
import XCTest
import AdaptiveModelRouting

/// Checks that workload metadata and timing variability constrain learned lane preferences.
final class WorkloadEstimationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let wifi = PerformanceProfile.Connection(kind: .wifi)

    /// Produces three observations per lane with independently supplied response latencies.
    private func trained(
        local: [Double] = [1, 1, 1], cloud: [Double] = [4, 4, 4],
        workload: RoutingWorkload = .init()
    ) -> PerformanceProfile {
        var profile = PerformanceProfile()
        for index in 0..<3 {
            let date = now.addingTimeInterval(Double(index - 3))
            profile.record(model: .onDevice, tokens: 1_000, seconds: local[index],
                connection: wifi, now: date, workload: workload)
            profile.record(model: .cloud, tokens: 1_000, seconds: cloud[index],
                connection: wifi, now: date, workload: workload)
        }
        return profile
    }

    /// Long, short and unspecified responses cannot borrow one another's timing evidence.
    func testExpectedOutputSeparatesTimingHistory() {
        let profile = trained(workload: .init(expectedOutputTokens: 100))
        for output in [80, 100, 125] {
            XCTAssertEqual(profile.choose(inputTokens: 1_000, localCapacity: 8_192, connection: wifi, now: now,
                workload: .init(expectedOutputTokens: output)), .onDevice)
        }
        for output: Int? in [nil, 0, 1_000] {
            XCTAssertEqual(profile.choose(inputTokens: 1_000, localCapacity: 8_192, connection: wifi, now: now,
                workload: .init(expectedOutputTokens: output)), .cloud)
        }
    }

    /// Each pair shares its input and cap. Replay rounded historical timings with illustrative length hints.
    func testMixedAnswerLengthsRetainBothWinnersAfterReload() throws {
        let short = RoutingWorkload(expectedOutputTokens: 16, maximumResponseTokens: 256)
        let long = RoutingWorkload(expectedOutputTokens: 192, maximumResponseTokens: 256)
        let pairs = [(short, 0.523, 0.704), (long, 3.447, 2.984), (long, 3.472, 2.683),
                     (long, 3.503, 2.698), (short, 0.382, 0.617), (short, 0.413, 0.752)]
        for offset in pairs.indices {
            var history = PerformanceProfile()
            for index in pairs.indices {
                let (work, local, cloud) = pairs[(index + offset) % pairs.count]
                let date = now.addingTimeInterval(Double(index - pairs.count))
                history.record(model: .onDevice, tokens: 313, seconds: local, connection: wifi, now: date, workload: work)
                history.record(model: .cloud, tokens: 313, seconds: cloud, connection: wifi, now: date, workload: work)
            }
            let profile = try JSONDecoder().decode(PerformanceProfile.self, from: JSONEncoder().encode(history))
            for (work, winner) in [(short, InferenceRoute.onDevice), (long, .cloud)] {
                let result = profile.decision(inputTokens: 313, localCapacity: 4096, connection: wifi,
                    now: now, configuration: .adaptive, workload: work)
                XCTAssertEqual(result.route, winner)
                XCTAssertEqual(result.localEstimate?.sampleCount, 3)
                XCTAssertEqual(result.cloudEstimate?.sampleCount, 3)
                for other in [RoutingWorkload(expectedOutputTokens: work.expectedOutputTokens),
                              .init(expectedOutputTokens: work.expectedOutputTokens, maximumResponseTokens: 512)] {
                    let cold = profile.decision(inputTokens: 313, localCapacity: 4096, connection: wifi,
                        now: now, configuration: .adaptive, workload: other)
                    XCTAssertEqual(cold.reason, .insufficientEvidence)
                }
            }
        }
    }

    /// Cloud session reuse cannot supply fresh-session estimates, and local reuse requires new calibration.
    func testSessionStatesAreComparedPerProvider() {
        var profile = trained(workload: .init(cloudSession: .reused))
        XCTAssertEqual(profile.choose(inputTokens: 1_000, localCapacity: 8_192, connection: wifi, now: now,
            workload: .init(cloudSession: .reused)), .onDevice)
        let fresh = profile.decision(inputTokens: 1_000, localCapacity: 8_192, connection: wifi, now: now)
        XCTAssertEqual(fresh.route, .onDevice)
        XCTAssertEqual(fresh.reason, .insufficientEvidence)
        XCTAssertNotNil(fresh.localEstimate)
        XCTAssertNil(fresh.cloudEstimate, "Reused cloud sessions cannot supply a fresh-session estimate.")
        let reused = RoutingWorkload(localSession: .reused, cloudSession: .reused)
        profile.record(model: .onDevice, tokens: 1_000, seconds: 0.1, connection: wifi, now: now, workload: reused)
        XCTAssertEqual(profile.choose(inputTokens: 1_000, localCapacity: 8_192, connection: wifi, now: now,
            workload: reused), .cloud, "One reused local session is not three comparable observations.")
    }

    /// A mean advantage is insufficient when either provider's recent latency has a wide spread.
    func testVariableLatencyRetainsCloudPreference() {
        for profile in [trained(cloud: [0.5, 5, 1.5]), trained(local: [0.1, 0.1, 3])] {
            XCTAssertEqual(profile.choose(inputTokens: 1_000, localCapacity: 8_192, connection: wifi, now: now,
                configuration: .balanced), .cloud)
        }
        XCTAssertEqual(trained().choose(inputTokens: 1_000, localCapacity: 8_192, connection: wifi, now: now), .onDevice)
    }

    /// Quality requirements override established local speed, offline state and cloud cooldown.
    func testCloudRequirementOverridesLearnedAndHealthPreferences() {
        var profile = trained()
        profile.recordFailure(connection: wifi, now: now)
        for connection in [wifi, .init(kind: .offline)] {
            XCTAssertEqual(profile.choose(inputTokens: 1_000, localCapacity: 8_192, connection: connection,
                now: now, policy: .cloudRequired), .cloud)
        }
    }

    /// Old caches decode as unspecified output and fresh sessions without being reused for richer metadata.
    func testLegacySamplesRemainReadable() throws {
        let data = try JSONEncoder().encode(trained())
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var samples = try XCTUnwrap(json["samples"] as? [[String: Any]])
        for index in samples.indices { samples[index].removeValue(forKey: "workload") }
        json["samples"] = samples
        let profile = try JSONDecoder().decode(PerformanceProfile.self,
            from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(profile.choose(inputTokens: 1_000, localCapacity: 8_192, connection: wifi, now: now), .onDevice)
        XCTAssertEqual(profile.choose(inputTokens: 1_000, localCapacity: 8_192, connection: wifi, now: now,
            workload: .init(expectedOutputTokens: 100)), .cloud)
    }

    /// Public orchestration persists only the supplied output budget and session flags alongside timings.
    @MainActor
    func testWorkloadMetadataPersists() async throws {
        let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let workload = RoutingWorkload(expectedOutputTokens: 600, localSession: .reused)
        let router = singleProviderRouter(directory: directory, monitorConnection: false)
        let _: Int? = try await router.respond(inputTokens: 100, localContextCapacity: 8_192,
            workload: workload, cloud: { 1 }, onDevice: { 2 })
        let restored = singleProviderRouter(directory: directory, monitorConnection: false)
        XCTAssertEqual(restored.profile.samples.first?.workload, workload)
    }

    /// An expected output larger than the configured reserve still protects the full local context.
    @MainActor
    func testExpectedOutputAlsoReservesLocalCapacity() async throws {
        let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let router = singleProviderRouter(directory: directory, monitorConnection: false,
            configuration: .init(localResponseReserve: 100))
        let result: Int? = try await router.respond(inputTokens: 900, localContextCapacity: 1_000,
            workload: .init(expectedOutputTokens: 200), cloud: { nil },
            onDevice: { XCTFail("Generation must fit alongside the full input."); return 0 })
        XCTAssertNil(result)
    }

    /// Decoding must apply the same cap as construction and keep both session states intact.
    func testDecodedWorkloadProperty() throws {
        for estimate: Int? in [nil, 0, 16, 257, Int.max] {
            for limit: Int? in [nil, 0, 16, 256, Int.max] {
                var fields: [String: Any] = ["localSession": "reused", "cloudSession": "fresh"]
                fields["expectedOutputTokens"] = estimate
                fields["maximumResponseTokens"] = limit
                let data = try JSONSerialization.data(withJSONObject: fields)
                let work = try JSONDecoder().decode(RoutingWorkload.self, from: data)
                XCTAssertEqual(work.expectedOutputTokens, estimate.map { min($0, limit ?? Int.max) })
                XCTAssertEqual(work, RoutingWorkload(expectedOutputTokens: estimate, maximumResponseTokens: limit,
                    localSession: .reused, cloudSession: .fresh))
            }
        }
    }

    /// Corrupt saved token counts must be recoverable errors, even when the other count is valid.
    func testNegativeTokenCountsProperty() throws {
        for field in ["expectedOutputTokens", "maximumResponseTokens"] {
            for value in [Int.min, -256, -1] {
                var fields: [String: Any] = ["localSession": "fresh", "cloudSession": "reused",
                    "expectedOutputTokens": 16, "maximumResponseTokens": 64]
                fields[field] = value
                let data = try JSONSerialization.data(withJSONObject: fields)
                XCTAssertThrowsError(try JSONDecoder().decode(RoutingWorkload.self, from: data)) { error in
                    guard case DecodingError.dataCorrupted(let context) = error else {
                        return XCTFail("Unexpected error \(error)")
                    }
                    XCTAssertEqual(context.codingPath.last?.stringValue, field)
                }
            }
        }
    }

    /// Restored estimates must respect the configured reserve and the generation cap.
    @MainActor
    func testRestoredOutputLimitProperty() async throws {
        for reserve in [1, 400, 1_024] {
            let router = AdaptiveRouter(monitorConnection: false,
                configuration: .init(localResponseReserve: reserve), persistence: .memoryOnly)
            for limit in [64, 512, 1_024] {
                for estimate in [1, limit / 2, limit, limit + 1] {
                    let data = try JSONSerialization.data(withJSONObject: [
                        "localSession": "fresh", "cloudSession": "fresh",
                        "expectedOutputTokens": estimate, "maximumResponseTokens": limit
                    ])
                    let work = try JSONDecoder().decode(RoutingWorkload.self, from: data)
                    for space in [-1, 0, 1] {
                        let capacity = 100 + max(reserve, limit) + space
                        let plan = router.preview(inputTokens: 100, localContextCapacity: capacity,
                            policy: .localOnly, workload: work)
                        XCTAssertEqual(plan.localInputLimit, 100 + space)
                        let result = try await router.respondDetailed(inputTokens: 100, localContextCapacity: capacity,
                            policy: .localOnly, workload: work, cloud: { XCTFail(); return nil }, onDevice: { "local" })
                        XCTAssertEqual(result.status, space < 0 ? .requiresChunking : .completed)
                        XCTAssertEqual(result.attempts.count, space < 0 ? 0 : 1)
                        XCTAssertEqual(result.route, plan.firstRoute)
                    }
                }
            }
        }
    }
}
