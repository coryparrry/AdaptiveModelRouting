# Changelog

## [0.4.0](https://github.com/coryparrry/AdaptiveModelRouting/compare/v0.3.0...v0.4.0) (2026-12-12)

You can now check an on-device answer before spending a cloud call, share a call limit across features, and preview where a request could run. The [new routing controls](https://github.com/coryparrry/AdaptiveModelRouting/pull/13) are opt-in. `.fastest` remains the default.

### Choosing a model

- **Adapt to current conditions.** The new `.adaptive` preset considers the time left, recent timeouts, connection quality and cost, device heat, and work already running on the router. For streams, it weighs an earlier first update against any extra time to finish.
- **Distinguish short and long replies.** Use `expectingResponseTokens(_:)` to learn separate timings for a one-word label and a detailed summary of the same document. The estimate leaves the generation limit unchanged.
- **Preview a request.** See which model would run first, which could take over, and whether calibration is planned. If neither can start, `RoutingPreview` can flag input that needs splitting. A preview runs no inference and reserves no cloud calls.

### Controlling cloud use

- **Validate complete answers.** Use `RoutingValidator` to reject an unexpected label or check fields in a typed response. With both providers eligible, validated requests start on device and can retry once in the cloud. Repeated local rejections and a recent cloud success can put the cloud first for similar requests.
- **Share a call limit.** Pass one `RoutingCloudBudget` to multiple routers. A cloud call counts when it starts, even if it fails or is cancelled. Optional cloud calibration stays off unless you give it an allowance.
- **Restrict cloud access.** Set `cloudNetwork` to `.unrestrictedWiFiOrWired` to allow new cloud calls only on unrestricted Wi-Fi or Ethernet, including during fallback. Use `.localOnly` for prompts that must stay on the device.

### Upgrading from 0.3.0

If you use `.upToNextMinor(from: "0.3.0")` in SwiftPM, change the lower bound to `"0.4.0"`. Update exhaustive switches for the [new `RoutingReason` cases](https://github.com/coryparrry/AdaptiveModelRouting/blob/814343f03c8975890550732cad8eb03158f102a8/README.md#storage-and-migration) and `RoutingAttempt.Outcome.rejected`.

On macOS 27+, run `swift run --package-path Demo RoutingWalkthrough` from the repository root. The [offline walkthrough](https://github.com/coryparrry/AdaptiveModelRouting/blob/814343f03c8975890550732cad8eb03158f102a8/Demo/README.md#offline-walkthrough) shows how the router handles rejected labels and an exhausted cloud budget.

## [0.3.0](https://github.com/coryparrry/AdaptiveModelRouting/compare/v0.2.0...v0.3.0) (2026-11-20)


### Features

* **telemetry:** add opt-in aggregate usage reporting ([#9](https://github.com/coryparrry/AdaptiveModelRouting/issues/9)) ([3c403d4](https://github.com/coryparrry/AdaptiveModelRouting/commit/3c403d4d656b8a3c837c607c93601e55bb468fac))


### Bug Fixes

* **telemetry:** preserve reporting after consent is restored ([#11](https://github.com/coryparrry/AdaptiveModelRouting/issues/11)) ([265a475](https://github.com/coryparrry/AdaptiveModelRouting/commit/265a475a74d1e0ff635d048a4b86a9ad64da3c35))

## [0.2.0](https://github.com/coryparrry/AdaptiveModelRouting/compare/v0.1.0...v0.2.0) (2026-11-20)


### Features

* **routing:** add apple adapter, presets and diagnostics ([#2](https://github.com/coryparrry/AdaptiveModelRouting/issues/2)) ([e98e659](https://github.com/coryparrry/AdaptiveModelRouting/commit/e98e6591173708091f19228d4edb062d33cb9cef))
* **routing:** add quota-aware paired calibration ([#4](https://github.com/coryparrry/AdaptiveModelRouting/issues/4)) ([b1d7b83](https://github.com/coryparrry/AdaptiveModelRouting/commit/b1d7b83b229feb9e38a648ba41c9c6a98ad9f2c2))
* **routing:** add request controls, streaming and launch tooling ([#3](https://github.com/coryparrry/AdaptiveModelRouting/issues/3)) ([b1b56eb](https://github.com/coryparrry/AdaptiveModelRouting/commit/b1b56ebd0f675d9dc3921987c8f6ae68bf19944a))


### Bug Fixes

* **routing:** enforce quality constraints and safer fallback ([#1](https://github.com/coryparrry/AdaptiveModelRouting/issues/1)) ([4366b07](https://github.com/coryparrry/AdaptiveModelRouting/commit/4366b076d539b7f8ee03fe66d7b50a30aae3b4d3))
