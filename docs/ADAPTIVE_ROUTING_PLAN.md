# Adaptive routing for app developers

## Scope and intent

The current latency router can reward unusable output and has no shared ceiling for cloud dispatches. Keep existing unvalidated behavior and the one-import API. Add two independent, opt-in controls.

1. Give apps a shared, in-memory cloud call budget across workloads, including fallback, paired calibration, streaming and standalone measurement. Charge at dispatch even if inference fails. Make optional cloud calibration an explicit choice on a budget.
2. Let an app describe an acceptable complete answer with a versioned validator. Start locally when eligible, check both providers, and retry at most once within existing permissions and deadlines. Prefer cloud temporarily after repeated comparable local rejections and observed cloud success. Avoid parallel probes on these calls. Expose evidence and rejection outcomes without returning invalid content.
3. Share eligibility and calibration scheduling between execution and an inference-free preview for custom providers and Apple text and structured requests. A preview must respect policy, leave learned identity and cadence intact, and distinguish preference from actual eligibility.
4. Provide a runnable offline example, accurate installation instructions, an adoption guide, and compiled external-consumer examples. Keep the Swift package free of third-party dependencies.

## Boundaries and risks

- Work in Sources/AdaptiveModelRouting, the Apple adapter, Tests, examples, Demo, documentation and validation scripts. Keep unrelated telemetry, release state and app signing unchanged.
- A validator tests app-defined invariants. It cannot establish truth or replace moderation. Partial streaming output cannot be recalled, so validation is for complete responses only.
- Never bypass hard policy, eligibility, retry hints, cancellation or context limits. Recheck cloud allowance after suspension. Budget counts router calls, independent of provider billing or SDK retries.
- Bound and age validation history. Retain no prompts, outputs or raw rule names. Preserve existing caches, reset semantics and model isolation.
- Adding decision reasons and attempt outcomes affects exhaustive switches. Document migration before release.

## Verification and handoff

Exercise cross-router contention and call counts, policy and quota combinations, invalid responses, learning, expiry, reset, disk restore, cancellation, Apple fixtures and streaming. Recheck existing regressions for privacy, fallback, quota, cancellation and consent. Run the offline validation suite, example, targeted fault injection, diff checks and one independent review of the finished change. Live Apple inference and publication are separate release steps.

### Completed on 11 December 2026

- Added shared allowances, content-free verdict history, real request previews, a six-request offline walkthrough and integration guidance. All controls are opt-in. No pricing or billing assumptions are built in.
- The admission regression first failed for both automatic and cloud-required requests. An already admitted cloud probe now finishes when another request encounters an empty allowance. Explicit quota pressure still cancels optional work.
- One independent review of `5204611` found two additional cases. An explicit cloud withdrawal at the budget limit could be missed, and a rejection without a timing could appear persisted after unlock. Both reproduced in new tests before implementation changes. The fixes in `defb797` distinguish uninspected PCC readiness from withdrawal and count pending verdicts until the next successful write.
- Audited historical fixes for hard policy, workload matching, quota, consent and release staging. Existing matrices cover routing. Added 486 consent sequences and 16 draft combinations to the prior directed tests.

### Evidence

- `python3 scripts/validate.py --artifacts .build/final-verification` passed all 13 stages, including 284 package tests per configuration, 39 Python tests, 19 demo tests, both iOS cross-builds, the external consumer, walkthrough and DocC. The new matrices cover 432 validation and 720 preview combinations.
- `python3 scripts/test_cost_mutations.py --artifacts .build/final-mutations --timeout 360` detected all 35 deliberately broken guards. Both isolated baselines passed.
- `swift test --jobs 2 --scratch-path .build/final-coverage --enable-code-coverage` passed. The compiler reported 2,392 of 2,586 routing-library lines covered (92.5%), including the Apple adapter. The offline tests replace live provider operations with fixtures.
- `node --test Telemetry/Worker/worker.test.mjs` passed four tests. No collector was contacted.
- A temporary SwiftPM mirror tagged `v0.4.0` resolved and compiled the single-import Release consumer at `defb797`. No version or tag changed in the project.
- The local-only macOS 27.3 receipt check accepted the exact expected fields, rejected a second response under a failing rule and recorded one timing. See the DocC qualification record.

### Remaining release work

Before publication, review the new enum cases and release notes, run the normal staging workflow on the release commit, and qualify signed PCC and physical iPhone behavior independently. The offline results do not measure accuracy, savings or latency for another app's workload.

## Context-aware routing follow-up

Let apps opt into a single adaptive preset or individual factors. Respect network cost and weak links, serious thermal pressure, Low Power Mode, actual in-flight providers and the remaining generation deadline. Compare observed completions for similarly sized requests, with no prompt inspection or extra benchmark traffic. Skip optional calibration under pressure. Keep the existing default and the validated-answer policy intact.

A separate hard network rule can restrict cloud work to known, unrestricted Wi-Fi and wired paths. Recheck permission at dispatch, including fallback, streaming, calibration, measurement and Apple preflight. Fail closed on unknown paths. A path change cannot recall an already dispatched request.

Touch the core policy, execution and diagnostics in Sources/AdaptiveModelRouting, the Apple bridge, demo, tests and adoption guides. Risks include cold evidence, oscillation, spending on a busy device, stale permissions after suspension and contaminating estimates. Keep transient condition signals out of storage. Test the factor priorities, dynamic transitions, exact call counts and deadline outcomes with injected providers, including a replay comparison against the existing preset. Run the offline checks and one independent review against the follow-up diff.

The first checkpoint implements four independent factors plus a strict network gate. The existing presets leave all factors off. The adaptive preset keeps paired learning, with routine refresh every ten eligible requests. Under pressure the router pauses secondary work, including a queued probe overtaken by a power change. Low Power Mode alone makes no assumption about which provider uses less energy. The first 84 focused Swift tests passed, including 384 deadline windows, 216 dispatch cases, in-flight cancellation, budget checks and all four Apple response formats.

### Streaming responsiveness

Chat apps can wait a long time for a first update even when total completion times are similar. Add a fifth opt-in factor that measures the first provider snapshot on successful streams, including paired work. Give a faster start credit only after subtracting any delay at completion, with a configurable minimum net saving. Keep explicit provider, deadline and device constraints and healthy learning schedules ahead of this preference. Use separate streaming evidence with an optional numeric field in the existing profile. Never store snapshots or admit failed, cancelled or partial results as successful evidence.

Update the request runtime, stream consumer, profile selection, diagnostics, previews and Apple adapter, plus the consumer, docs and tests. Check old caches, mixed traffic, outliers, incomplete windows, promotion and partial failures. Replay both directions and verify a preview agrees with the provider that actually starts.

The streaming checkpoint uses medians from successful stream samples inside each existing comparison window. It requires 100 ms of net saving by default and leaves complete-response selection unchanged. Added delivery-specific core and Apple previews and first-update attempt diagnostics. All 75 focused tests passed, covering 512 break-even combinations, legacy metadata, loaded histories, failed streams, both Apple stream formats and hidden probes.

### Learning from deadline misses

A caller with single-provider calibration and a cold profile can repeatedly expire on the same lane because there is no successful timing to learn from. Reproduce this with a deterministic clock. The deadline factor should try the other eligible provider on a later comparable automatic request after repeated first-attempt expirations. Keep a bounded short-lived record in memory, separate from successful timings and provider health. Ignore cancellations, late completions, preflight, optional probes, unrelated work and materially longer deadlines. Clear the signal on comparable recovery, network invalidation for cloud, profile reset and model change. Never retry the expired request itself.

Touch the request runtime, adaptive selection, diagnostic reasons and focused tests. Verify actual generation counts, age and size boundaries, deadline and cancellation behavior, rollout defaults, calibration suppression and hard policy isolation. The principal risk is overgeneralizing a brief outage or a slow tokenizer.

Reproduced cold-start repetition with four minimum-sample settings and erroneous attribution of six expirations before dispatch. After the fix, the next eligible request can avoid a provider with repeated recent timeouts. An attempt must actually start to supply evidence. The remaining generation budget, including a 5% planning tolerance capped at 50 ms, scopes each observation. Misses stay in memory for at most five minutes, with at most 128 per lane. The 81-test run passed, including 900 combinations of sizes, sessions, deadlines, delivery styles and ages plus a timer race against a cancellation-ignoring provider.

### Adoption and replay

Give the interactive demo an Adaptive preset, simulated connection choices and first-update diagnostics. Support changing the selection preset on a retained router without rebuilding the owner, losing history, enabling pairing on a single-provider router, or relaxing a network restriction. Existing threshold-only edits stay narrow. Add deterministic examples for the command-line walkthrough, external single-import consumer and DocC. Keep all sample-provider defaults unchanged. Verify nested settings, provider occupancy across preset changes, simulated path selection and successful compilation on the supported platforms.

Added runtime preset switching for both sample modes, fixture network selection and first-update timings, with the original launch defaults intact. The offline replay compares five deterministic choices against Fastest. It checks the expected difference for each one and prints deadline counts and streaming medians. The 56 focused tests, 20 sample tests, walkthrough and single-import consumer build passed without native inference.

### Rechecking stale evidence

A deadline preference that suppresses a secondary call can prevent the slower lane from ever supplying new timings until the entire profile ages out. Exercise the old, slow provider on both sides of the decision and verify due refresh resumes. Limit deadline and streaming overrides to fresh evidence using the existing prediction half-life. Preserve ordinary weighted estimates, calibration cadence, explicit opt-outs and cost pacing.

Two red runs exposed 31 stale-history assertions and two blocked cold calibration cases. The adaptive window now expires after one prediction half-life (five minutes by default). A known slow foreground lane may still calibrate an unobserved alternative under the original eligibility and pacing rules. All 68 focused tests passed after the fix.

### Reproducible local qualification

The synthetic receipt check succeeded on this Mac with no cloud dispatch. Make the check available as a separate, explicitly invoked macOS executable in Demo so maintainers can repeat it against their own local model. Keep ordinary validation and the offline walkthrough free of live model calls. Require local-only routing, no cloud allowance, memory-only history and a synthetic input. Check structured preflight, a validated answer and a typed stream, and report timings without printing model content. Model availability and output can vary independently of the router.

The Release command `swift run -c release --package-path Demo RoutingLocalCheck` passed on this Mac with the adaptive preset. The local tokenizer counted 148 input tokens and a usable limit of 7,792. The complete answer passed the validator, the typed stream emitted five updates and both reported the expected fields. Only the stream supplied a first-update timing. There were two local operations and zero cloud calls. This is a smoke check on one Mac, not a speed comparison.

### Follow-up verification

The isolated campaign detected 45 of 45 injected faults with successful initial and restored baselines. All 218 selected tests passed on the original source. The tested Swift source and package manifest fingerprint matched the working checkout. Logs and results are in `.build/factors-mutations`.

The first full follow-up ran all 13 stages of `python3 scripts/validate.py --artifacts .build/factors-verification`. Debug and Release each passed 324 package tests. The suite also passed the 39 script tests, 20 demo tests, single-import build, walkthrough, iOS cross-builds and DocC checks. The coverage build exercised 2,771 of 2,966 library lines (93.4%). All 41 local Markdown and DocC targets resolved.

### Expected response length

In an earlier signed app run, six matched timing pairs shared an input size of 313 tokens and an output cap of 256 tokens. The local provider finished first on three short requests and the cloud provider finished first on three long ones. The cap alone could not distinguish these tasks. This small, selected sample motivates a new input. It cannot establish a general speedup.

Allow apps to supply a likely answer length separately from the maximum generation length. Reuse the current workload, allowance, network state and calibration schedule. Match similar estimates for prediction, validation, streaming and deadline recovery, while reserving the full response limit for local preflight and dispatch. Keep existing unhinted behavior and old profiles. Scope changes to RoutingWorkload, the Apple request preparation and entry points, reserve checks, fixtures, demo, external consumer, mutation checks and guides. Verify mixed short and long requests, exact context boundaries, cache compatibility and actual provider call counts. Run the complete offline suite and one independent review on the finished follow-up.

Implemented `expectingResponseTokens(_:)` as a view over the same Apple router. A supplied estimate is limited to the generation cap. Custom providers can now pass both sizes to `RoutingWorkload`. The restored-workload test first reproduced a dispatch with insufficient capacity when the new limit field was ignored. All 81 boundary cases pass with the full reserve applied throughout. The 93 focused tests passed, including all four Apple formats and six rotations of the paired timings after a cache round trip. The illustrative size estimates in the replay are synthetic. No app text or answer was added to the tests.

The Release local-only receipt check passed with a 32-token estimate and a 128-token generation cap. It verified two successful operations, five stream updates and no cloud calls. All ten Swift request examples extracted from the README and adaptive guide type-checked against the Release module with warnings treated as errors.

The first walkthrough used reverse timestamps. The profile correctly retired future samples and the new label check failed. A per-round retention assertion reproduced this before the example was changed to record oldest first. The corrected offline walkthrough now chooses local for the label and cloud for the summary.

The extended fault campaign at `.build/factors-hints-mutations` detected all 48 injected faults. Both clean runs passed 229 tests, and the source and test fingerprint matched the checkout. The coverage run passed 328 tests and exercised 2,790 of 2,984 routing-library lines (93.5%).

At `c98d55d` the Release selector on this Mac used a median of 15.7 microseconds of thread CPU per adaptive decision for complete replies and 16.7 for streams. Fastest used 16.2. These figures come from five batches of 10,000 calls to `PerformanceProfile.choose` with 128 synthetic observations per provider. The timing ranges overlap. The measurements exclude preflight, persistence, UI work and inference. The benchmark source and checkpoint summary are in `.build/factors-verification/DecisionTiming.swift` and `.build/factors-verification/timing-c98d55d.json`.

### Compatibility with 0.3.0

The existing consumer and examples built against the new module. SwiftPM’s comparison of the published API still reported 38 diagnostics. Eleven are intentional enum additions. The others involve changed callable signatures where new defaulted arguments alone cannot preserve stored references.

Check fully labelled references against both the tagged module and the working module. Keep the old callable signatures as thin forwarding overloads with no duplicated routing logic. Cover initializer forwarding, admission, deadlines, fallback and response selection. Keep overloads isolated in the core and Apple adapter, exercise external use and add migration guidance. Check overload resolution, actual call counts and the SwiftPM API report before the final review.

The same twelve labelled references passed against `v0.3.0`, failed against `c98d55d` and passed after forwarding was implemented. SwiftPM also diagnosed missing defaults on an intermediate set of overloads. The final signatures include the original defaults, drawing configuration values from the fastest preset. All 88 focused tests passed, followed by four direct stored-reference tests covering the Apple adapter, configuration and live and replayed policy.

`swift package --scratch-path .build/factors-api --jobs 1 diagnose-api-breaking-changes v0.3.0 --products AdaptiveModelRouting` exits nonzero for the ten new routing reasons and one new attempt outcome. The API report contains no other changes it classifies as breaking. The README lists the cases for exhaustive switches. An untyped reference to an overloaded name can need labels or a function type.

### Review corrections

The independent review of `4bffab0..f4520c6` identified two inconsistencies. A successful paired stream used for recovery can omit its first-update timing in the foreground result and callback. A synchronous preview can advertise dispatches for a deadline that execution rejects.

Exercise both recovery directions with timing enabled and disabled, with the secondary operation already complete or still running. Preserve the original provider measurement for learning. Count only the foreground wait until the recovered snapshot is available in the foreground attempt. Avoid double training, duplicate generation and early publication.

Exercise nonpositive deadlines against actual execution across policies, capacities and formats. Return a blocked core preview with an explicit request error and no scheduled work. Keep valid previews, Apple preflight errors and provider eligibility intact. Scope the changes to request timing, routing and preview, the streaming and preview guides, regression tests and fault checks.

The new tests failed on both defects before the implementation changed. All eight measured recoveries omitted the first-update time. The 72 invalid requests never dispatched, while the previews could still show a route or recommend chunking. The corrected foreground timing now uses its own start and publication times. The synchronous preview reports `.invalidDeadline` in `requestError`, including the overload with a validator. All 87 focused tests passed, including 36 Apple preview combinations that never reached provider inspection.

### Qualification on 12 December 2026

At `8853668`, `python3 scripts/validate.py --artifacts .build/factors-verification` passed all 13 stages. Debug and Release each passed 336 package tests. The run covered 39 Python tests, 20 demo tests, the walkthrough, the one-import consumer, both iOS cross-builds and DocC with warnings treated as errors. All 42 local links resolved. The verified archive contains the updated selection, preview and streaming guides. The separate worker suite passed four tests.

- The coverage build passed 336 tests and exercised 2,885 of 3,086 routing-library lines (93.5%). The test suite uses fixtures for Apple inference.
- The isolated campaign at `.build/factors-review-mutations` detected all 51 faults, including both review regressions. Both clean runs passed 237 tests and the source fingerprint matched the checkout.
- A temporary local SwiftPM tag resolved the Release consumer to `8853668`. The original 0.3.0 consumer, both original provider examples and ten guide examples type-checked. A client using only the public API verified that both invalid plans were blocked and stream recovery reported one timed update with one call per fixture and one training sample. The API comparison still reports the eleven enum additions.
- The offline replay tested all 4,096 ways to order six on-time or late observations for each of two providers, across 32 combinations of device, network and load conditions. All 131,072 decisions followed the documented priorities. With neutral conditions a one-second deadline changed 418 choices relative to Fastest. All 720 orderings of the six mixed-length timings kept the two winners separate.
- Using the same benchmark protocol as above, this Release build used median thread CPU time of 20.9 microseconds for Fastest, 21.0 for Adaptive and 22.7 for adaptive streaming. Values varied between runs. These timings cover selection alone.
- The macOS 27.3 receipt check passed with an estimate of 32 tokens and a cap of 128. Two local operations succeeded with five stream updates and zero cloud calls. A separate passive check first blocked cloud on an unknown path, then matched 20 system observations of connectivity, power and heat without changing networks.

The summary, logs, replay and benchmark sources are under `.build/factors-verification`. The independent reviewer checked the fixes at `8853668`, confirmed both findings were resolved and reported no new actionable issues.

### Remaining work

Before publishing, check migration notes, run release staging, and qualify signed PCC and physical iPhone behavior with explicit opt-in. Test network changes on the target devices. The offline replays and single-Mac checks do not establish production speed, savings or answer quality.

## Apple routing preview and pull request

Show the two built-in destinations before generation. The macOS demo previews the same streaming request it runs, including the first provider, possible recovery, optional calibration and local capacity. In Apple mode the cloud route means Apple Private Cloud Compute (PCC). Keep the initial simulated, local-only setup.

The change covers `Demo/Sources`, fixture tests in `Demo/Tests`, the two READMEs and package guides. A preview must leave answers and timing history intact, guard against cancelled work returning after edits, and explain that conditions can change before Run. Automatic routing can use both providers. An observed busy provider describes work on the current router.

Verify with simulated policy, cancellation, capacity and recovery cases, a native layout check, package validation and a versioned consumer build. Review all changes since `main` independently, address findings, open a ready-for-review pull request and check its workflows. Signed PCC and physical device qualification remain outside this change.

### Demo verification

- All 24 fixture tests passed. Repeated previews matched fresh streams across both provider modes and all three policies. Edits and cancellation retired pending previews. The previous answer and an active calibration survived preview.
- Tested oversized input and server throttling separately. The simulated Offline path is a preference. An explicit cloud requirement still permits an attempt under the default network rule.
- Checked the native layout offscreen with paired work, a simulated hotspot, an oversized local input and Apple labels backed by fixtures. At the 600-point minimum width the preview and policy notice fit without truncation. No live PCC request was made.

### Pull request review corrections

- A preview could survive a canonically equivalent edit that changed the input bytes. The new property test failed on pending and completed previews in both directions across the simulated local limit. Comparing the prompt's UTF-8 bytes in the demo now invalidates both forms of stale state. The test passes with composed and decomposed Latin and Korean text.
- Check that a comparable foreground success releases an earlier deadline penalty across preset changes and validated requests. Otherwise a recovered local provider can be bypassed and a cloud call spent needlessly. Keep recording of new misses opt-in and exclude validators, optional probes, stale identities and unrelated work. Exercise both routes and delivery modes in the request runtime, test actual budget use, and recheck the isolated fault campaign and package suite against the corrected sources.

The deadline regression produced 16 failing assertions. A recovered device still triggered a cloud call, consuming the only slot. The router now clears matching misses on successful foreground answers across preset changes and after successful validation. A timed-out call can still add evidence only when the deadline factor is enabled and there is no validator. Unrelated input sizes retain their original evidence. All nine deadline recovery tests passed, including both providers and streaming. Two new mutations cover the separate rules for success and expiration.

### Review and delivery

Independent review covered all 64 changed files from `2ef370f` to `9eb2274`. Reviewers checked 25 routing and test files, 21 Apple API, compatibility and guide files, and 18 demo, integration and tooling files. Both issues above were reproduced, fixed and re-reviewed. All nine files changed in the corrections through `de17874` were checked again. No open findings remained.

At `de17874`, `python3 scripts/validate.py --artifacts .build/pr-checks` passed all 13 stages, including 338 tests each in Debug and Release, 25 demo tests, 39 Python tests, the external consumer, walkthrough, iOS cross-builds and DocC. Four worker tests and 42 local documentation links passed separately. No signed PCC or physical device run was part of this review.

The pull request tracks the hosted checks and final isolated fault results. An earlier campaign ran out of disk space in the isolated build after 42 detections. The checked-out sources were unchanged. Only completed campaigns with a passing restored baseline count toward qualification.

The change remains unreleased. Before publication, review migration notes for exhaustive switches, run versioned staging on the release commit and qualify live Apple providers on supported, signed devices with explicit opt-in.

### Feedback on PR #13

Check that restored workloads respect the same generation cap as new requests. Invalid negative counts should throw a decoding error without triggering a precondition. Check calibration against actual path readiness independently of the router's existing availability and dispatch checks. Keep the default network rule and standalone predictions compatible.

Cover these cases in the workload and network properties and the isolated fault campaign. Strengthen the shared allowance race with a permitted fallback control and check the number of provider calls in preview and pressure tests. Clarify streaming configuration, main actor use, comparable validation history and the publication checklist. Re-run package, demo, integration and documentation checks, then review the complete follow-up diff.

Four properties reported 52 failures before the fixes. Restoring an estimate one token over its cap could reject an exact fit locally. Negative counts decoded silently. The calibration helper allowed an unready Wi-Fi or Ethernet path when tested independently with both providers available. The router's existing dispatch checks still applied. Decoding now validates counts and uses the normal initializer, and selection and calibration require explicit readiness. All four properties passed after the changes.

The shared-budget test now proves both outcomes on Wi-Fi. One competing call leaves the local timeout intact at a one-call limit and allows recovery at a two-call limit. The preview and device-condition properties count each invocation. The 71 affected tests passed. Three added faults exercise the estimate cap, calibration readiness and the fallback recheck. The duplicate generation faults now exercise the call-count properties too.

The guides explain which preset weighs streaming snapshots, where to read a shared budget and which validator results are comparable. The publication checklist again covers source history, PRs and logs. Compiling the five budget, preview and validation examples with warnings as errors caught an unused router. All five pass after using the second router to preview the shared allowance.

Independent review covered all 21 follow-up files from `f8cd149` to `35e21df`, including the four additional test fixtures. It found a stale count in the cost guide, now replaced by the capacity boundaries the tests exercise. All 13 validation stages passed, including 341 package tests per configuration, 25 demo tests, 39 script tests, the external consumer, the walkthrough, iOS builds and DocC. The unmodified 0.3.0 consumer and examples still type-check. The offline replay checked 131,072 decisions and 720 reply-length orderings. These synthetic checks do not measure performance on a user's device.

[PR #13](https://github.com/coryparrry/AdaptiveModelRouting/pull/13) tracks the final hosted checks, versioned install, coverage and isolated fault results. The next release step is a maintainer decision on the reviewed changes. Live signed PCC, physical iPhone and network handoff checks remain separate from CI.

## Release automation

The v0.4.0 merge left a draft because publication required manual dispatch. In
`.github/workflows/release-me.yml`, pass a newly created draft's tag and
target SHA with `publish: true` to `swift-package-release.yml`. Keep `publish-swift-package.yml` for
manual recovery. Both callers serialize releases and share staging, publication
and public SwiftPM verification. A failed stage leaves a draft. A failed public
verification can leave a live tag. Follow [release recovery](releasing.md).
Run the Python suite including `scripts/tests/test_release_workflows.py`, lint
all three workflows and inspect the first automatic release on GitHub.
