# Getting started

Add one package product and retain one router for each workload.

## Install

Add [AdaptiveModelRouting](https://github.com/coryparrry/AdaptiveModelRouting) to your app in Xcode or SwiftPM. Choose the `AdaptiveModelRouting` product and use `import AdaptiveModelRouting`.

Version 0.3.0 includes the Apple adapter, routing policies and streaming. Use a local dependency on this checkout for <doc:AdaptiveSelection>, <doc:ValidatingAnswers>, <doc:CloudBudgets> and <doc:PreviewingRequests> until those additions ship.

To see the router respond to rejected labels and compare five adaptive decisions without calling a model, run `swift run --package-path Demo RoutingWalkthrough` from the repository root on macOS 27+.

## Use the Apple adapter

```swift
import AdaptiveModelRouting

// Retain this in an @MainActor app model.
let router = FoundationModelsRouter(
    workload: "summaries",
    instructions: "Summarize accurately and concisely.",
    configuration: .fastest
)

let output = try await router.respond(to: transcript, policy: .localOnly)
```

The Apple adapter has two destinations. The `.onDevice` route uses `SystemLanguageModel` and the `.cloud` route uses `PrivateCloudComputeLanguageModel` (PCC).

The adapter uses fresh provider sessions. It counts the local transcript, including instructions, framing and structured-response schemas, and reserves the actual response limit. It checks readiness and known quota exhaustion only for permitted providers. Local-only requests do not construct a PCC model or inspect its readiness or quota.

Apple's `GenerationOptions` can be supplied as `options:` to customize generation. The default maximum response is 512 tokens; an unset limit uses the configured local reserve. Native context, refusal and unknown errors remain visible.

To declare a structured model, import Apple's `FoundationModels` framework where you use its `@Generable` macro. Call `respond(to:generating:)` with that type. This does not require another package product.

## Use your own providers

``AdaptiveRouter`` accepts cloud and local closures and preserves their native error types. Count the full local input and supply the real local capacity. Providers execute on `MainActor`; asynchronous operations should suspend rather than block that actor.

``InferenceExecutor`` is the lower-level fallback-only API. Use ``AdaptiveRouter`` when you also need request deadlines, timing, storage and diagnostics.

## Understand availability

Local inference needs a supported device and ready Apple Intelligence model. PCC also requires the consuming app's approved managed entitlement and signing. This package does not provision entitlement access. A no-result error distinguishes unavailable providers from input that needs chunking.
