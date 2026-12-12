# Adapt provider choice to the current request

Use the time left, recent results and current device conditions to choose between two eligible providers.

## Try a policy

Choose `.adaptive` for interactive work when either model can give an acceptable answer. Use a separate retained router for each workload. This example allows sequential recovery and disables parallel calibration.

```swift
import AdaptiveModelRouting

let settings = RoutingConfiguration(
    customizing: .adaptive,
    requestDeadline: .after(.seconds(3)),
    calibration: .singleProvider
)
let chat = FoundationModelsRouter(workload: "chat", configuration: settings)
let plan = try await chat.preview(for: prompt, responseMode: .streaming)
print(plan.firstRoute as Any, plan.decision.reason)
if let evidence = plan.decision.assessment {
    print(evidence.localTimeouts, evidence.cloudTimeouts)
    print(evidence.localStream?.firstUpdateSeconds as Any)
}
```

A preview spends no inference calls. Its inputs can change before generation. Pass the same policy and deadline to the real request. The router detects streaming automatically when you call `stream` or `streamOwned`.

To use selected signals only, start with `RoutingConfiguration(factors: [.network, .deadline])`. The existing presets leave all factors off. The full adaptive preset enables all five and uses paired calibration with a routine refresh every ten eligible requests. Missing or stale evidence can trigger earlier calibration. Both providers can receive the prompt. See <doc:CalibrationAndStorage>.

## Read a decision

Hard policies, provider readiness, local capacity, backoff, cloud restrictions and quota checks take priority. A <doc:ValidatingAnswers> request uses the app’s acceptance rule and its own history. Those decisions have no adaptive assessment.

When both lanes can run an automatic request, the router checks enabled preferences in order. The first applicable preference supplies the reason. If none applies, the existing latency and learning policy decides.

| Factor | When it changes the choice |
| --- | --- |
| `.deadline` | After repeated comparable timeouts on one provider, try the other. Otherwise favor the one with a strict majority of recent successful calls inside the remaining time when the other lacks a majority. Both timing windows must qualify. |
| `.network` | Prefer local on an expensive or constrained path, or when the system reports minimal link quality or an ultra-constrained connection. |
| `.device` | Prefer cloud under serious or critical thermal pressure. Low Power Mode alone pauses optional paired calls without changing the foreground preference. |
| `.providerLoad` | When only one provider has work in progress on this router, prefer the idle one. |
| `.firstUpdate` | For streams, reward an earlier first snapshot that justifies any extra time to finish. |

Pressure from the network, power mode, heat or active work can defer paired calibration. The router also skips probes against a provider with repeated expirations or poor deadline fit. An unmeasured alternative can still be explored. Check `assessment.defersCalibration` for this signal and `preview.calibrationRoute` for the actual schedule after pacing and budget checks.

Load covers the router’s own operations, including owned producers that ignore cancellation until they exit. It cannot observe another router’s queue or a detached network service. Use <doc:CloudBudgets> to cap dispatches across routers. Choosing cloud under heat or contention can increase cloud use.

## Estimate the reply length

The input size alone cannot distinguish a short label from a long summary of the same document. When the app knows the likely response size, pass that estimate in tokens.

```swift
let notes = FoundationModelsRouter(workload: "notes", configuration: .adaptive,
    options: .init(maximumResponseTokens: 256))
let brief = notes.expectingResponseTokens(16)
let detailed = notes.expectingResponseTokens(192)
let plan = try await brief.preview(for: labelPrompt)
let label = try await brief.respond(to: labelPrompt)
let summary = try await detailed.respond(to: summaryPrompt)
```

The views share their owner’s profile, budget, calibration and network observations. The hint applies only to the view. You can also use it with structured answers, streams and validators. The adapter caps the estimate at the generation limit. A nonpositive hint clears it. Without a hint the adapter uses its original cap-based history.

The core compares estimates within `sizeTolerance` and requires the same explicit generation limit. Timings, deadline misses and validation results from unhinted calls stay separate. Each new size needs enough comparable observations to learn. A bad estimate can lead to a slower choice.

For custom providers, pass `RoutingWorkload(expectedOutputTokens: 16, maximumResponseTokens: 256)` to preview and generation. Local admission reserves at least the full limit and the configured `localResponseReserve`. The custom provider is responsible for enforcing its generation limit. The library stores only numeric size metadata for this feature.

## Understand the timing evidence

The router starts with each provider’s bounded window of comparable successful calls. Input size, expected response size, session state, age and the cloud connection all affect matching. Deadline and stream preferences require `minimumSamples` recent observations per provider, three by default. They use only observations younger than `predictionHalfLife`, five minutes by default. Earlier samples can still inform the ordinary weighted prediction. This lets a temporarily slow provider qualify for a recheck.

A one-second budget illustrates the difference. Suppose local took 1.2 seconds four times and 0.1 seconds twice, with the fastest calls most recent. Cloud took 0.8 seconds six times. The weighted estimate favors local. A one-second deadline favors cloud because six of six cloud completions and two of six local completions fit. The counts describe past successes and provide no guarantee about the next call.

### Repeated timeouts

The clock includes tokenization and preflight. Only the time left for generation affects the comparison. Finishing exactly at the cutoff counts as a miss. An expired request stops immediately. This preference applies to a later request.

The router counts first-attempt expirations after actual dispatch, separately from successful timings. At `minimumSamples` comparable expirations on only one provider, the other provider gets priority. Matches require the same delivery mode, comparable workload and at least as much generation time as the new request, allowing 5% scheduling variation capped at 50 ms. An unlimited deadline ignores this signal.

The last 128 misses per provider can qualify for up to five minutes or `sampleLifetime`, whichever is shorter. They stay in memory. A comparable successful foreground answer clears that provider’s matching misses, even if you switch presets or validate the answer. A path change clears cloud misses, and a model change or reset clears both.

Only unvalidated requests with the deadline factor enabled can add misses. Preflight failures, cancellations and secondary timeouts never add one.

### Streaming trade-off

A first update is the first snapshot the router observes from a provider. It can be a partial value, and buffering can affect when the UI sees it. Only completed streams train the medians. Older cache entries and whole responses have no first-update timing.

The router subtracts any additional median completion time from the median head start. Switching requires a positive net gain of at least `minimumFirstUpdateSavingSeconds` (0.1 by default). For example, starting 570 ms earlier and finishing 200 ms later leaves 370 ms of net gain. The configured local margins and variability penalty still apply when switching to local. This preference cannot replace an explicit refresh or a higher-priority deadline choice.

## Restrict cloud dispatch

A network preference allows recovery in the cloud. To forbid new cloud calls unless the observed path meets a requirement, configure a hard rule separately.

```swift
let settings = RoutingConfiguration(
    customizing: .adaptive,
    cloudNetwork: .unrestrictedWiFiOrWired
)
let core = AdaptiveRouter(configuration: settings)
```

An unknown, offline, cellular, expensive or constrained path blocks cloud work. The system path must be satisfied, use Wi-Fi or Ethernet and have no cellular or ultra-constrained indication. With monitoring disabled, supply accurate changes through `updateConnection(_:observedAt:)`. Until the first qualifying observation, `.cloudRequired` can return `.unavailable`. Standalone cloud measurement throws `RoutingCloudNetwork.Restricted`.

The router checks before Apple cloud inspection and again before dispatch, including recovery and calibration. This is an admission rule based on the latest observation. A change cannot recall an already started request or enforce which interface an SDK uses afterwards. For private prompts, choose `.localOnly`.

## Compare policies offline

Run `swift run --package-path Demo RoutingWalkthrough` on macOS 27+ to replay synthetic scenarios. You can also call `PerformanceProfile.decision` with the same history, time, connection and synthetic ``RoutingConditions`` for each preset. No provider is invoked.

Use `applySelectionPreset(_:)` on a retained router to change thresholds and factors. It cancels optional calibration, keeps the existing calibration mode, and adopts the new refresh frequency only when both configurations use pairing. The current probe timeout, request deadline, hard network rule, quota policy, cloud allowance and history stay in place. Use `updateSelectionThresholds(from:)` to leave the current factors and cadence alone.
