# AdaptiveModelRouting

Route Swift requests between Apple's on-device model and Apple Private Cloud Compute (PCC). Keep private prompts on device, adapt to deadlines and network conditions, or check a local answer before spending a PCC call.

`FoundationModelsRouter` has two destinations. The `.onDevice` route uses `SystemLanguageModel` and `.cloud` uses `PrivateCloudComputeLanguageModel`. For custom providers, supply two Swift closures to `AdaptiveRouter`.

**One import · No third-party dependencies · MIT**

Build with an iOS or macOS 27 SDK. The core runs on iOS 26+ and macOS 26+. The Apple adapter requires iOS 27+ or macOS 27+.

## Try it without a model

From this checkout on macOS 27+, run the offline inbox classifier. It needs no API key, Apple Intelligence setup, entitlement or network access.

```sh
swift run --package-path Demo RoutingWalkthrough
```

The [example](Demo/Sources/RoutingWalkthrough/main.swift) uses fixed answers to make each decision reproducible. It accepts only three labels and has a budget of three cloud calls.

| Request | What happens | Cloud calls left |
| --- | --- | ---: |
| 1 | The local label passes | 3 |
| 2–3 | The local labels fail the check. Cloud supplies valid replacements | 1 |
| 4 | Two recent local rejections and a cloud success move cloud to the front | 0 |
| 5 | The cloud budget is spent. The local label passes | 0 |
| 6 | Cloud is required. Neither provider runs | 0 |

The walkthrough also replays five synthetic scenarios through `.fastest` and `.adaptive`. Watch the choice change when the deadline tightens, a stream starts earlier, the connection gets expensive, the device gets hot, or another request occupies the cloud provider.

For the interactive sample, run `swift run --package-path Demo RoutingDemo`. It starts with simulated providers and a local-only policy. Select **Preview** to inspect the first choice, possible fallback and calibration without generating an answer. With Apple Intelligence ready, `swift run -c release --package-path Demo RoutingLocalCheck` runs two real on-device requests on a synthetic receipt with a zero-call cloud budget. [Demo guide](Demo/README.md)

## Install

In Xcode, choose **File → Add Package Dependencies**, enter `https://github.com/coryparrry/AdaptiveModelRouting.git` and select the **AdaptiveModelRouting** library. For SwiftPM, add the package and then add `.product(name: "AdaptiveModelRouting", package: "AdaptiveModelRouting")` to your target dependencies.

```swift
.package(url: "https://github.com/coryparrry/AdaptiveModelRouting.git", .upToNextMinor(from: "0.3.0"))
```

[Version 0.3.0](https://github.com/coryparrry/AdaptiveModelRouting/releases/tag/v0.3.0) includes latency routing, hard provider policies, streaming and the Apple adapter. **The adaptive preset, Apple response estimates, answer validation, cloud budgets, previews and walkthrough are unreleased.** To try them, place this checkout beside your app’s package and use `.package(path: "../AdaptiveModelRouting")` instead of the URL dependency.

## Make a private request

Keep a router on the main actor for each workload so it can reuse timings. With Apple Intelligence ready, this request runs only on device and needs no PCC entitlement.

```swift
import AdaptiveModelRouting

let router = FoundationModelsRouter(workload: "summaries")
let summary = try await router.respond(
    to: "Summarize in one sentence: The garden opens at nine on Saturday.",
    policy: .localOnly
)
print(summary)
```

| Your requirement | Policy |
| --- | --- |
| Keep this prompt on the device, including during recovery | `.localOnly` |
| Require the cloud model even if local would be faster | `.cloudRequired` |
| Either model can answer and the prompt may leave the device | `.automatic` (default) |

**Automatic routing can send the same prompt to both providers.** By default the router learns from paired timings. Choose `RoutingConfiguration(calibration: .singleProvider)` to disable secondary calibration. Recovery can still use the other provider. Apple PCC requires your app’s managed entitlement and appropriate signing.

## Adapt to the current request

On this checkout, use `.adaptive` when either model can answer. The router considers the time left after token counting, recent timeouts, network cost and quality, thermal pressure and other work on the same router. The load signal counts calls in progress on that router. It has no access to Apple’s server utilisation. For streams, it also compares the time to the first update with the time to finish.

```swift
let settings = RoutingConfiguration(
    customizing: .adaptive,
    calibration: .singleProvider,
    cloudNetwork: .unrestrictedWiFiOrWired
)
let chat = FoundationModelsRouter(workload: "chat", configuration: settings)
let deadline = RoutingDeadline.after(.seconds(3))
let plan = try await chat.preview(for: prompt, deadline: deadline, responseMode: .streaming)
print(plan.firstRoute as Any, plan.decision.reason)
for try await event in chat.stream(to: prompt, deadline: deadline) {
    if case .update(let text, _) = event { print(text) }
}
```

The network rule is optional. It blocks new cloud calls until the router observes unrestricted Wi-Fi or Ethernet, including during fallback. Without it, expensive or weak connections are a preference for local work. Use `.localOnly` for private input.

The default remains `.fastest`. Choose individual signals with `RoutingConfiguration(factors: [.deadline, .network])`. Inspect `decision.assessment` for the timing counts, stream medians and conditions behind the choice. [How adaptive routing works](Sources/AdaptiveModelRouting/AdaptiveModelRouting.docc/AdaptiveSelection.md)

## Route by expected reply length

The same document can need a one-word label or a detailed summary. Give each request an estimate so the router learns from similar replies while keeping the full generation limit available.

```swift
let notes = FoundationModelsRouter(workload: "notes", configuration: .adaptive)
let label = try await notes.expectingResponseTokens(16).respond(to: labelPrompt)
let summary = try await notes.expectingResponseTokens(192).respond(to: summaryPrompt)
```

Both requests share the same router and any configured cloud allowance. The hint affects which past calls count. It never truncates the answer. For custom providers, use `RoutingWorkload(expectedOutputTokens: 16, maximumResponseTokens: 256)` and enforce the limit in the provider.

## Check the answer before returning it

In this checkout, pass a validator to a complete text or typed request. A validated request uses sequential calls and skips paired calibration. This example checks a label against the app’s allowed values.

```swift
let budget = RoutingCloudBudget(maximumCalls: 20)
let inbox = FoundationModelsRouter(
    workload: "inbox",
    instructions: "Return just one label: personal, work, or other.",
    cloudBudget: budget
)
let label = RoutingValidator<String>(id: "inbox-labels-v1") {
    ["personal", "work", "other"].contains($0)
}

let result = try await inbox.respondDetailed(
    to: "The project review is tomorrow.", validator: label
)
print(result.value as Any, result.decision.reason, budget.remainingCalls)
```

When both providers are eligible, the router starts locally. A rejected answer permits one retry under `.automatic`. By default, two consecutive local rejections and a recent accepted cloud answer favor cloud for comparable requests. Evidence expires after five minutes. A valid label can still be the wrong classification. The check enforces only what your code tests.

Share the budget across workloads to cap cloud dispatches for a session. Failures and cancellations after dispatch count. Optional cloud calibration is disabled on a budget unless you set `maximumCalibrationCalls`. New processes start fresh. Provider billing, token limits and SDK retries remain separate.

[Validation guide](Sources/AdaptiveModelRouting/AdaptiveModelRouting.docc/ValidatingAnswers.md) · [Budget guide](Sources/AdaptiveModelRouting/AdaptiveModelRouting.docc/CloudBudgets.md) · [Typed Apple example](AppleExamples/AppleGenerator.swift)

## See what could run

In this checkout, preview the request with the same policy and validator. Apple preflight checks readiness and counts permitted local input, including instructions and schema. Previewing generates no answer and spends no cloud call.

```swift
let plan = try await inbox.preview(for: "The project review is tomorrow.", validator: label)
print(plan.firstRoute as Any, plan.fallbackRoute as Any, plan.calibrationRoute as Any)
print(plan.localInputTokens as Any, plan.localInputLimit as Any, plan.blockedStatus as Any)
```

A preview reserves nothing. After generation, `respondDetailed` reports the initial decision, actual route, `didFallback`, and foreground attempts. Use `onAttempt` to see failures even if the call throws. Secondary calibration has separate diagnostics in `lastCalibrationAttempt`. [Preview guide](Sources/AdaptiveModelRouting/AdaptiveModelRouting.docc/PreviewingRequests.md)

## Use your own providers

Supply the complete local input count, context capacity and expected output length. Enforce actual output limits in the providers. Retain one router and cache directory per workload.

```swift
let core = AdaptiveRouter(configuration: .init(calibration: .singleProvider))
let result: String? = try await core.respond(
    inputTokens: requestTokens,
    localContextCapacity: localModelCapacity,
    workload: .init(expectedOutputTokens: 512),
    cloud: { try await generateInCloud() },
    onDevice: { try await generateLocally() }
)
```

Return `nil` from the cloud closure when unavailable. Use `shouldFallback` to classify recoverable provider errors. The same validator and shared budget work with custom providers. [Compiled provider example](Examples/Generator.swift)

## Stream a response

Apple streams cumulative snapshots. Replace the displayed text on each update. Once an update is published, the router stays with that provider. Use the complete-response APIs when an answer must pass validation before display.

```swift
let streamTask = Task { @MainActor in
    var text = ""
    for try await event in router.stream(to: "Describe a maple leaf.", policy: .localOnly) {
        switch event {
        case .selected: break
        case .update(let snapshot, _): text = snapshot
        case .completed(let result): text = result.value ?? text
        }
    }
    print(text)
}
try await streamTask.value
```

Retain the task and call `streamTask.cancel()` on cancellation. The default 60-second deadline covers preflight, generation and recovery. [Streaming guide](Sources/AdaptiveModelRouting/AdaptiveModelRouting.docc/StreamingResponses.md) · [Policies and deadlines](Sources/AdaptiveModelRouting/AdaptiveModelRouting.docc/PoliciesAndDeadlines.md)

## Storage and migration

The router stores bounded timing and health metadata locally, including first-update times when enabled. Validated calls also store verdicts and a digest of the rule identifier. Recent deadline misses, link quality, temperature, power mode and active calls stay in memory. The router saves no prompts or answers. Use `persistence: .memoryOnly` to disable disk storage for a new owner. [Calibration and storage](Sources/AdaptiveModelRouting/AdaptiveModelRouting.docc/CalibrationAndStorage.md) · [Separate opt-in usage reporting](Telemetry/README.md)

**From 0.3.0 to this checkout** — Existing calls retain their default latency policy. The original callable signatures are available for stored references. For an overloaded method, use the argument labels or an explicit function type to select the intended version. [Compiled examples](Tests/SingleImportConsumer/Sources/SingleImportConsumer/StoredReferences.swift)

Update exhaustive switches for the new cases.

| Type | New cases |
| --- | --- |
| `RoutingReason` | `.localFirst`, `.validationHistory`, `.cloudBudgetExhausted`, `.cloudNetworkRestricted`, `.deadlineFit`, `.recentTimeouts`, `.networkPressure`, `.thermalPressure`, `.providerBusy`, `.firstUpdate` |
| `RoutingAttempt.Outcome` | `.rejected` |

**From 0.1.0** — Automatic routing now uses paired calibration, a 60-second request deadline and a per-app cache directory. Select `.singleProvider` to keep one-provider exploration. Provider closures are escaping and main-actor isolated.

## Verify and contribute

Run `python3 scripts/validate.py` for Debug and Release tests, a consumer build, demo tests, the walkthrough, iOS cross-builds and documentation checks. Automated tests use injected providers. Live Apple inference and device qualification are separate.

[Contributing](CONTRIBUTING.md) · [Provider call budgets and tests](docs/COST_SAFETY.md) · [Qualification record](Sources/AdaptiveModelRouting/AdaptiveModelRouting.docc/ValidationAndSample.md) · [MIT license](LICENSE)
