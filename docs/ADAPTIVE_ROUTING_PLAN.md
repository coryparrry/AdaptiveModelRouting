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

Progress and verification results will be recorded here before handoff.
