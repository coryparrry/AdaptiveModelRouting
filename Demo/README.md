# Routing Demo

## Offline walkthrough

Run `swift run --package-path Demo RoutingWalkthrough` from the repository root on macOS 27+. The [console example](Sources/RoutingWalkthrough/main.swift) prints the decision, attempts, returned label and remaining cloud calls for six requests. It uses synthetic answers and in-memory history. Change the labels, threshold or budget to experiment, and update the expected provider sequences alongside them.

The [second example](Sources/RoutingWalkthrough/ContextReplay.swift) feeds the same synthetic timings to Fastest and Adaptive. For the one-second deadline, only two of six recent local calls fit, while all six cloud calls fit. For chat, the local stream starts 570 ms earlier and finishes 200 ms later. These numbers come from fixed inputs you can edit.

The final example holds input size and generation limit constant. An expected 16-token label selects local and a 192-token summary selects cloud using different parts of the same synthetic history. With the Apple adapter, call `router.expectingResponseTokens(16)` to supply the equivalent hint.

## Check the Mac’s local model

On a supported Mac with Apple Intelligence ready, you can run a separate [live check](Sources/RoutingLocalCheck/RoutingLocalCheck.swift).

```sh
swift run -c release --package-path Demo RoutingLocalCheck
```

This makes two on-device requests for a synthetic receipt, one validated answer and one structured stream. It reports the usable input limit, the number of updates and the first and last response times. Both requests use `.localOnly`, a zero-call cloud budget and memory-only storage. The check exits with a failure if the model is unavailable, returns different fields or supplies inconsistent timing evidence. No PCC entitlement is needed. Timings describe one run on your Mac.

## Interactive sample

Use the macOS 27 sample to preview a routing decision and compare it with the request that runs.

```sh
./script/build_and_run.sh
```

Launch with an Xcode 27 SDK selected. The default **Simulated / Local only** mode makes no model requests and stores calibration only in memory. The selected preset defaults to Fastest, matching the package. Choose Automatic and expand Advanced to try a cloud failure before output (local fallback), a failure after partial output (no provider switch), or a stalled request (deadline).

Select **Preview** (⇧⌘Return) to see the first model, possible fallback, optional calibration and local input size when available. Preview checks eligibility without generating an answer, recording a timing or reserving a call. If fallback and calibration show the same model, recovery can reuse that call. **Run** (⌘Return) checks current conditions again.

To see a decision change, keep **Simulated**, select **Automatic**, expand **Advanced**, then choose **Adaptive** and **Personal hotspot**. Preview a short prompt, then run it. The device takes priority and the attempt shows first-update and total time. Try **Low Data Mode** or switch back to **Wi-Fi**. **Offline** tells Automatic to prefer the device when possible. **Cloud required** still tries the cloud fixture, which can answer without a network. These controls affect only the simulated provider. The Apple adapter observes the Mac’s own path.

Windows share the same request. Closing the last window or pressing Cancel stops the request and any background calibration while preserving visible output. Reset selected profile clears calibration and failure backoff. Disk storage is opt-in and saves only routing metadata for the selected demo mode. Each mode remembers its own storage choice across app launches. If you previously used the version with a shared storage toggle, opt in again for each mode you want to save. Existing profiles remain on disk. Provider and policy controls still open in safe Simulated / Local only mode.

**Apple models** uses the real adapter. **Local only** keeps the prompt on the device. **PCC required** permits only Apple Private Cloud Compute. **Automatic** may send the same prompt to both models, including for calibration. Apple Intelligence must be ready for the local model. PCC requires approved access and signing. Preview can check readiness and count local tokens. The normal tests use fixtures in both modes.

```sh
swift test --package-path Demo
```

The sample has one package dependency, `AdaptiveModelRouting`. Its internal support target lets the app's asynchronous state flow be tested without opening a GUI.

The run script stages a signed macOS app bundle and launches it through Launch Services. Use `./script/build_and_run.sh --build-only` to prepare a candidate while keeping the running demo open. Use `--verify` to check the staged candidate or `--launch-only` to switch to it. Ad-hoc signing supports the simulated demo.

## Sign the demo for Private Cloud Compute

For a live PCC request, use a macOS development signing identity in your keychain and a provisioning profile approved for the app's PCC entitlement. Set `ROUTING_DEMO_SIGNING_ASSETS` to a directory containing these files at the exact relative paths shown.

| Path inside the signing directory | Contents |
|---|---|
| `Info.plist` | A `CFBundleIdentifier` matching the app ID covered by your profile. The launcher uses this identifier for the demo. |
| `entitlements.plist` | The entitlements to pass to `codesign`, including the managed PCC entitlement authorized by your profile. |
| `LiveRouterQualification.app/Contents/embedded.provisionprofile` | The macOS provisioning profile to embed in the demo. The launcher reads only this file from that bundle path. |

From the repository root, substitute your directory and signing identity, then build and launch the signed candidate.

```sh
export ROUTING_DEMO_SIGNING_ASSETS="/absolute/path/to/signing-assets"
export ROUTING_DEMO_SIGNING_IDENTITY="Apple Development: Your Name (IDENTIFIER)"
./script/build_and_run.sh --build-only
./script/build_and_run.sh --launch-only
```

Select **Apple models** and **PCC required** when you are ready to make a live PCC request.

For content-free native call diagnostics, use `./script/build_and_run.sh --telemetry`. The `AdaptiveModelRouting` / `NativeInference` unified debug log records invocation IDs, route, format, completion and duration, without prompts or answers.
