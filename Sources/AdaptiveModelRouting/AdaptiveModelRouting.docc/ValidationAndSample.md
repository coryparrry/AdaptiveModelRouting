# Validation and sample app

Run repeatable offline checks before a push, without consuming model quota.

## One validation command

From the repository root:

```sh
python3 scripts/validate.py
```

The command checks documentation coverage, debug/release tests, release compilation, the one-import consumer, sample-app model tests, the offline routing walkthrough, iOS availability and this DocC catalog. It saves complete logs and a machine-readable summary in `.build/validation`. Failures stop the pipeline with the failing stage's log location and bounded output.

GitHub Actions runs the same command on the official `xcode-27` macOS image. Its artifacts contain validation logs and a DocC archive. The workflow does not publish a package version or release.

## Run the offline walkthrough

Run `swift run --package-path Demo RoutingWalkthrough` for six deterministic requests and five comparisons of Fastest and Adaptive. A final example shows how two likely answer lengths can select different providers for the same input size. The program checks the actual provider sequence against the expected calls and previews. It never contacts an inference service.

## Run the sample

```sh
swift run --package-path Demo RoutingDemo
```

The macOS sample defaults to simulated providers, local-only routing and memory-only calibration. Choose Automatic, expand Advanced and select Adaptive. Try the simulated personal hotspot to prefer local work. Select Preview to see the first provider, fallback and calibration without generating a response. Run checks eligibility again. Compare the plan with the attempt row and its first-update and completion timings. Model-level tests cover simulated path changes, recovery before output, failure after partial output, deadline expiry, cancellation and storage reset.

In Apple models mode, Local only keeps the prompt on device and PCC required uses Apple Private Cloud Compute. Automatic can use both for the same prompt. PCC requires the consuming app’s managed entitlement and signing.

## Check a local model

On a supported Mac with Apple Intelligence ready, run `swift run -c release --package-path Demo RoutingLocalCheck`. This separate command sends a synthetic receipt to the local model for a validated answer and a typed stream. It checks the values and the time to the first snapshot. It uses memory-only storage, `.localOnly` and a zero-call cloud budget. The standard validation command uses no live inference.

## On-device qualification, 11 December 2026

On macOS 27.3, the Release library from `defb797` previewed a synthetic receipt with a two-field `@Generable` schema. The local tokenizer counted 148 input tokens against a usable input limit of 7,792. With `.localOnly`, memory-only storage and a zero-call cloud budget, one generation returned the expected item count and total in pence. A second generation used a validator that always returns false. It threw `RoutingValidationError` and left the profile with one accepted timing. No cloud call ran.

These observations cover one Mac and one synthetic input. They do not establish general model accuracy, live PCC behavior or performance on an iPhone.

## Candidate qualification, 18 November 2026

The release candidate at `656d8c0` passed all 11 validation stages with Xcode 27.2 (27B52), including 234 package tests each in Debug and Release and a cross-build targeting iOS 26. In a separate native macOS check, the Apple adapter tokenized two synthetic prompts and completed one buffered and one streaming request using `.localOnly`.

Signed PCC generation in a consuming app, execution on a physical iPhone, and live network handoffs remain unverified for that revision.
