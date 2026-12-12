# Route by answer validity

Use an inexpensive, deterministic check when an app can recognize a usable response. For example, a classifier might have to return one of three supported labels.

```swift
let category = RoutingValidator<String>(id: "inbox-labels-v1") { answer in
    ["personal", "work", "other"].contains(answer)
}
let router = FoundationModelsRouter(
    workload: "inbox-labels",
    instructions: "Return just one label: personal, work, or other.",
    cloudBudget: RoutingCloudBudget(maximumCalls: 20)
)
let result = try await router.respondDetailed(
    to: "The project review is tomorrow.", validator: category
)
print(result.decision.reason, result.attempts.map(\.outcome))
```

A matching label establishes that the format is usable. It cannot prove the classification is correct. A typed check can enforce additional invariants across fields, such as an end date following a start date. Use the same `validator:` parameter on `respond(to:generating:)` with a validator for the generated type.

## What runs

1. Hard policy, availability, quota, context capacity, backoff and the shared cloud allowance apply first. Use `.localOnly` for sensitive input.
2. When both providers are eligible, a validated request tries the device first until enough recent evidence favors cloud. There is no paired calibration. Only a completed, accepted value can reach the caller or train latency.
3. Returning false reports a `.rejected` attempt and explicitly permits trying the other eligible provider once under `.automatic`. This is independent of `shouldFallback`, which classifies thrown provider errors. A rejection never marks the provider unhealthy.
4. If the final answer fails validation, the router throws ``RoutingValidationError``. Observe `onAttempt` for the full sequence even on failure. Provider errors, nil cloud responses, cancellation and deadline expiry retain their usual meanings.

A validator runs synchronously on the main actor. Keep it cheap and free of side effects. For streaming, partial snapshots may already be visible before the answer can be checked. Use the complete response APIs when output must pass a check before display.

## How the router learns

By default, the router prefers cloud after two consecutive comparable local rejections if the latest comparable cloud answer passed. A comparable local success, a comparable cloud rejection or expired evidence can restore local preference. There is no periodic paid probe. The next eligible request makes the check.

Evidence uses the validator identifier, input size, expected output size, generation cap and the provider's session state. Use a stable, non-sensitive identifier and change it when the rule or output type changes. Separate workloads and model identifiers as described in <doc:CalibrationAndStorage>. The router hashes the identifier and stores only verdicts, size/session metadata and dates. It never writes the answers. Choose `.memoryOnly` to avoid disk storage.

The default evidence window is five minutes, capped by the configured timing sample lifetime. Set `rejectionThreshold` and `evidenceLifetime` on the validator to tune it. Each provider retains at most 128 verdicts across rules. A zero token count skips learning. The policy uses validation history in place of latency ranking, and `decision.validationEvidence` explains the comparison.

```swift
let core = AdaptiveRouter(monitorConnection: false, persistence: .memoryOnly)
let preview = core.decision(inputTokens: 80, localCapacity: 4096, validator: category)
print(preview.reason)
```

Previewing the core decision runs neither inference nor the validator. A preference does not guarantee that a provider is available at dispatch.
