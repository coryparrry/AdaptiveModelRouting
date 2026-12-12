# Preview a request before generation

Use a preview when an app needs to explain a possible cloud call, warn about a large input or avoid starting a request that cannot run.

```swift
let router = FoundationModelsRouter(workload: "short-notes")
let plan = try await router.preview(for: "Summarize the public schedule.", policy: .localOnly)

if plan.blockedStatus == .requiresChunking {
    print("Split the note before generating.")
} else if let first = plan.firstRoute {
    print("Expected provider", first)
}
```

For a structured answer, use `preview(for:generating:)` with the same type as the generation request. For a validated answer, pass the same validator. Each Apple preview uses the request deadline, reads permitted readiness and counts the local transcript when appropriate. That work may include invoking your error classifier if tokenization fails. It generates no answer. If you immediately submit the request, the adapter performs preflight again.

## Interpret a plan

| Property | Meaning |
| --- | --- |
| `decision` | Preferred provider and reason, including a hard policy even when its provider is unavailable |
| `firstRoute` | Expected foreground provider, or nil if no operation can start |
| `blockedStatus` | Whether to split the input or handle unavailability when nothing can start |
| `requestError` | Admission error in a synchronous preview, such as `.invalidDeadline` |
| `localInputTokens`, `localInputLimit` | Count and usable input capacity after the response reserve, when available |
| `fallbackRoute` | Possible recovery provider if the first attempt fails before publishing output |
| `calibrationRoute` | Additional provider due for paired calibration even on success |
| `remainingCloudCalls` | Current shared allowance, if configured |

A provider listed for both recovery and calibration runs at most once. Inference can still fail and late eligibility checks can prevent a planned call. Never use a preview as a privacy boundary. Pass `.localOnly` to the generation call itself when the prompt must remain on device.

For custom providers, the core preview is synchronous. Supply the same counts, workload, readiness and deadline as your actual call. Repeated previews do not start probes, change the calibration cadence, spend cloud calls, run a validator or replace the active model identity.

For a zero or negative deadline, the core preview reports `requestError == .invalidDeadline`, `blockedStatus == .unavailable` and no foreground, fallback or calibration route. Provider readiness still describes the underlying providers. An Apple preview or a real request throws `RoutingRequestError.invalidDeadline` before preflight.

## Preview a stream

Pass `responseMode: .streaming` to preview a stream. To weigh time to the first snapshot, choose `.adaptive` or enable the `.firstUpdate` factor explicitly. The default `.fastest` preset leaves this factor off.

```swift
let chat = FoundationModelsRouter(workload: "chat", configuration: .adaptive)
let streamPlan = try await chat.preview(for: "Explain a solar eclipse.", responseMode: .streaming)
print(streamPlan.firstRoute as Any)
```

When both providers have enough comparable streaming history, the router weighs an earlier first snapshot against any extra time to finish. Inspect `streamPlan.decision.assessment` to see how <doc:AdaptiveSelection> evaluated the available timings and conditions. Complete responses use the default `.complete` mode.
