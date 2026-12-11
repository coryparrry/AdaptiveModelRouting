import AdaptiveModelRouting

// The fixtures stand in for a local and a cloud model. Neither performs network I/O.
let budget = RoutingCloudBudget(maximumCalls: 3)
let router = AdaptiveRouter(monitorConnection: false, persistence: .memoryOnly, cloudBudget: budget)
let label = RoutingValidator<String>(id: "inbox-labels-v1") { ["work", "personal", "other"].contains($0) }

/// Runs one request and checks both the provider sequence and the accepted result.
@MainActor
func classify(_ number: Int, local: String, cloud: String, expected: [InferenceRoute],
    policy: RoutingPolicy = .automatic) async throws {
    let preview = router.preview(inputTokens: 80, localContextCapacity: 4096, policy: policy, validator: label)
    var calls: [InferenceRoute] = []
    let result = try await router.respondDetailed(inputTokens: 80, localContextCapacity: 4096,
        policy: policy, validator: label, cloud: { calls.append(.cloud); return cloud },
        onDevice: { calls.append(.onDevice); return local })
    precondition(calls == expected && result.attempts.map(\.route) == expected)
    precondition(preview.firstRoute == expected.first && preview.decision == result.decision)
    precondition(result.route == expected.last)
    let attempts = result.attempts.map { "\($0.route.rawValue) \($0.outcome.rawValue)" }.joined(separator: " → ")
    let action = attempts.isEmpty ? "no call" : attempts
    print("\(number). \(preview.decision.reason.rawValue) | \(action) | \(result.value ?? "unavailable") | \(budget.remainingCalls) cloud calls left")
}

print("Offline inbox classifier • 3 cloud calls • 2 local rejections before switching")
try await classify(1, local: "work", cloud: "work", expected: [.onDevice])
try await classify(2, local: "maybe", cloud: "other", expected: [.onDevice, .cloud])
try await classify(3, local: "work or personal", cloud: "work", expected: [.onDevice, .cloud])
try await classify(4, local: "unknown", cloud: "personal", expected: [.cloud])
try await classify(5, local: "other", cloud: "other", expected: [.onDevice])
try await classify(6, local: "work", cloud: "work", expected: [], policy: .cloudRequired)
precondition(budget.usedCalls == 3 && !router.isCalibrating)

replayRoutingConditions()
replayAnswerLength()
