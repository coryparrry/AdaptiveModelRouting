#!/usr/bin/env python3
"""Prove billing-critical tests reject deliberately broken routing guards in an isolated source copy."""

import argparse
import hashlib
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

if __package__:
    from .process_groups import stop_process
else:
    from process_groups import stop_process


ROOT = Path(__file__).resolve().parents[1]


def mutations() -> list[dict]:
    """Keep mutations compilable, bounded and attributable to a named behavioral contract."""
    core = "Sources/AdaptiveModelRouting/AdaptiveRouter.swift"
    executor = "Sources/AdaptiveModelRouting/InferenceExecutor.swift"
    profile = "Sources/AdaptiveModelRouting/PerformanceProfile.swift"
    coordinator = "Sources/AdaptiveModelRouting/CalibrationRuntime.swift"
    factors = "Sources/AdaptiveModelRouting/RoutingFactors.swift"
    runtime = "Sources/AdaptiveModelRouting/RequestRuntime.swift"
    workload = "Sources/AdaptiveModelRouting/RoutingWorkload.swift"
    matrix = "CostSafetyMatrixTests"
    current_profile = "if snapshot.profileGeneration == profileGeneration && (model == .onDevice || snapshot.generation == generation) {"
    current_connection = "if model == .onDevice || snapshot.generation == generation {"
    return [
        {"name": "drop-policy-from-stored-call", "filter": "SourceCompatibilityTests.testStoredProviderReferencesProperty",
         "edits": [("Sources/AdaptiveModelRouting/SourceCompatibility.swift",
                    "respondDetailed(inputTokens: inputTokens, localContextCapacity: localContextCapacity, policy: policy,",
                    "respondDetailed(inputTokens: inputTokens, localContextCapacity: localContextCapacity, policy: .automatic,")]},
        {"name": "exceed-generation-cap", "filter": "WorkloadEstimationTests.testDecodedWorkloadProperty",
         "edits": [(workload, "self.expectedOutputTokens = expectedOutputTokens.map { min($0, maximumResponseTokens ?? $0) }",
                    "self.expectedOutputTokens = expectedOutputTokens")]},
        {"name": "reserve-only-likely-response", "filter": "WorkloadEstimationTests.testRestoredOutputLimitProperty",
         "edits": [(workload, "max(minimum, expectedOutputTokens ?? 0, maximumResponseTokens ?? 0)",
                    "max(minimum, expectedOutputTokens ?? 0)")]},
        {"name": "mix-hinted-and-unhinted-answers", "filter": "WorkloadEstimationTests.testMixedAnswerLengthsRetainBothWinnersAfterReload",
         "edits": [(workload, "session == otherSession, maximumResponseTokens == other.maximumResponseTokens",
                    "session == otherSession")]},
        {"name": "drop-apple-response-hint", "filter": "PCCQuotaTests.testResponseHintsAcrossAppleFormats",
         "edits": [("Sources/AdaptiveModelRouting/Apple/FoundationModelsRouter.swift",
                    "expectedResponseTokens: count > 0 ? count : nil", "expectedResponseTokens: nil")]},
        {"name": "calibrate-on-unready-path", "filter": "CloudNetworkTests.testCalibrationReadinessProperty",
         "edits": [(profile, "configuration.cloudNetwork.permits(connection, pathReady: pathReady),",
                    "configuration.cloudNetwork.permits(connection, pathReady: true),")]},
        {"name": "allow-costly-wifi", "filter": "CloudNetworkTests.testNetworkDispatchProperty",
         "edits": [(factors, "&& !connection.expensive && !connection.constrained)", ")")]},
        {"name": "inspect-restricted-cloud", "filter": "PCCQuotaTests.testNetworkRestrictionSkipsPCCInspection",
         "edits": [("Sources/AdaptiveModelRouting/Apple/FoundationModelsRouter.swift",
                    "!router.allowsCloudOnCurrentNetwork || router.cloudBudget", "router.cloudBudget")]},
        {"name": "measure-on-prohibited-network", "filter": "CloudNetworkTests.testMeasurementUsesLiveConnection",
         "edits": [(core, "guard allowsCloudOnCurrentNetwork else", "guard true else"),
                   (core, "if model == .cloud && !allowsCloudOnCurrentNetwork", "if false && model == .cloud")]},
        {"name": "enable-pairing-on-preset-change", "filter": "AdaptiveConditionsTests.testApplyingPresetsPreservesExecutionBoundaries",
         "edits": [(core, "var schedule = configuration.calibration", "var schedule = preset.calibration")]},
        {"name": "schedule-probe-under-pressure", "filter": "AdaptiveConditionsTests.testDeviceConditionsAndProbeSuppression",
         "edits": [(profile, "decision.assessment?.defersCalibration != true,", "true,")]},
        {"name": "ignore-busy-cloud", "filter": "AdaptiveConditionsTests.testBusyProviderProperty",
         "edits": [(core, "cloudBusy: load && activeCalls[.cloud, default: 0] > 0", "cloudBusy: false")]},
        {"name": "reward-slower-stream-completion", "filter": "StreamTimingTests.testFirstUpdateTradeoffProperty",
         "edits": [("Sources/AdaptiveModelRouting/StreamTiming.swift", "headStart - extraWait", "headStart + extraWait")]},
        {"name": "lose-recovery-snapshot-time", "filter": "StreamTimingTests.testPromotedStreamTimingProperty",
         "edits": [(core, "context.recordPromotedUpdate(from: probe.context)", "// deliberately omit recovery timing")]},
        {"name": "plan-invalid-deadline", "filter": "RoutingPreviewTests.testInvalidDeadlinePreviewProperty",
         "edits": [(core, "let requestError = previewOnly ? deadline?.validationError : nil",
                    "let requestError: RoutingRequestError? = nil")]},
        {"name": "penalize-longer-request-budget", "filter": "DeadlineRecoveryTests.testTimeoutComparabilityProperty",
         "edits": [("Sources/AdaptiveModelRouting/DeadlineHistory.swift", "miss.budget >= minimum", "miss.budget >= minimum / 2")]},
        {"name": "retain-miss-after-recovery", "filter": "DeadlineRecoveryTests.testForegroundRecoveryAcrossPresetChangesProperty",
         "edits": [(core, "if case .expired = outcome, !learnMisses", "if !learnMisses")]},
        {"name": "collect-misses-without-opt-in", "filter": "DeadlineRecoveryTests.testDeadlineMissCollectionRemainsOptInProperty",
         "edits": [(core, "let learnMisses = validator == nil && configuration.factors.contains(.deadline)", "let learnMisses = true")]},
        {"name": "blame-undispatched-provider", "filter": "DeadlineRecoveryTests.testExpiredBeforeDispatchCannotTrainTimeouts",
         "edits": [(runtime, "attempts.isEmpty, let dispatchedAt, let cutoff", "attempts.isEmpty, let cutoff"),
                   (runtime, ".expired(dispatchedAt.duration(to: cutoff))", ".expired(attempt.started.duration(to: cutoff))")]},
        {"name": "block-refresh-on-old-evidence", "filter": "AdaptiveRefreshTests",
         "edits": [(factors, "cloud.prefix { now.timeIntervalSince($0.date) < configuration.predictionHalfLife }",
                    "cloud.prefix { now.timeIntervalSince($0.date) < configuration.sampleLifetime }")]},
        {"name": "skip-fallback-recheck", "filter": "CloudBudgetTests.testFallbackLosesLastSlot",
         "edits": [(core, "guard cloudPermission(false) else { return .skipped }",
                    "// deliberately trust the earlier availability check")]},
        {"name": "skip-budget-charge", "filter": "CloudBudgetTests.testDispatchProperty",
         "edits": [(core, "if model == .cloud { try cloudBudget?.consume(calibration: isCalibration) }",
                    "// deliberately skip charging the cloud dispatch")]},
        {"name": "revoke-last-paid-probe", "filter": "CloudBudgetTests.testSpentSlotDoesNotCancelAlreadyAdmittedWork",
         "edits": [(core, "!availability.cloud && cloudBudget?.remainingCalls != 0", "!availability.cloud")]},
        {"name": "ignore-withdrawal-at-limit", "filter": "CloudBudgetTests.testSpentSlotDoesNotCancelAlreadyAdmittedWork",
         "edits": [(core, "reportedUnavailable || (!availability.cloud", "false || (!availability.cloud")]},
        {"name": "forget-unsaved-rejections", "filter": "ProfileControlTests.testUnsavedValidationHistoryAfterUnlock",
         "edits": [(profile, "validation != nil || !samples.isEmpty", "!samples.isEmpty")]},
        {"name": "publish-rejected-output", "filter": "ValidationRoutingTests.testAcceptanceProperty",
         "edits": [(core, "if !accepted { throw RejectedOutput(route: model) }", "// deliberately return rejected output")]},
        {"name": "promote-after-one-rejection", "filter": "ValidationRoutingTests.testLearningAndRecovery",
         "edits": [("Sources/AdaptiveModelRouting/RoutingValidator.swift", "rejections >= rule.threshold", "rejections >= 1")]},
        {"name": "advance-cadence-on-preview", "filter": "RoutingPreviewTests.testPreviewLeavesCadenceUntouched",
         "edits": [(coordinator, "if !previewOnly { schedule = next }", "schedule = next")]},
        {"name": "restore-cloud-saving-bias", "filter": "PresetsAndDiagnosticsTests.testDefaultChoosesEvenASmallMeasuredAdvantage",
         "edits": [("Sources/AdaptiveModelRouting/RoutingConfiguration.swift",
                    "minimumLocalSavingSeconds: TimeInterval = 0,", "minimumLocalSavingSeconds: TimeInterval = 0.35,")]},
        {"name": "restore-cloud-variability-bias", "filter": "PresetsAndDiagnosticsTests.testDefaultDoesNotApplyACloudVariabilityPreference",
         "edits": [("Sources/AdaptiveModelRouting/RoutingConfiguration.swift",
                    "variabilityAllowance: Double = 0,", "variabilityAllowance: Double = 1,")]},
        {"name": "allow-cloud-after-local-only-failure", "filter": "RequestControlTests.testLocalOnlyNeverCallsCloud",
         "edits": [(executor, "if policy == .localOnly {", "if false && policy == .localOnly {")]},
        {"name": "allow-local-after-cloud-required-nil", "filter": "QuotaEligibilityTests.testDirectExecutorCloudRequiredNilCannotSpendLocal",
         "edits": [(executor, "guard policy != .cloudRequired, canUseLocalWhole else { return nil }",
                    "guard canUseLocalWhole else { return nil }")]},
        {"name": "ignore-local-readiness", "filter": matrix,
         "edits": [(core, "canUseLocalWhole: fits && availability.onDevice,", "canUseLocalWhole: fits,")]},
        {"name": "ignore-cloud-readiness", "filter": matrix,
         "edits": [(core, "guard availability.cloud else { return .skipped }", "guard true else { return .skipped }")]},
        {"name": "ignore-local-context-capacity", "filter": matrix,
         "edits": [(executor,
                    "inputTokens >= 0 && responseReserve >= 0 && localCapacity >= responseReserve\n            && inputTokens <= localCapacity - responseReserve",
                    "true")]},
        {"name": "duplicate-cloud-generation",
         "filter": matrix + "|AdaptiveConditionsTests.testDeviceConditionsAndProbeSuppression|RoutingPreviewTests.testPreviewMatchesDispatchProperty",
         "edits": [(core, "guard let value = try await cloud(context, false)",
                    "_ = try await cloud(context, false); guard let value = try await cloud(context, false)")]},
        {"name": "duplicate-local-generation", "filter": matrix + "|RoutingPreviewTests.testPreviewMatchesDispatchProperty",
         "edits": [(core, "let value = try await onDevice(context, false)",
                    "_ = try await onDevice(context, false); let value = try await onDevice(context, false)")]},
        {"name": "change-cloud-probe-cadence", "filter": "QuotaScheduleTests.testExactCadenceAndCooldown",
         "edits": [(coordinator, "requestsSinceProbe >= frequency", "requestsSinceProbe > frequency")]},
        {"name": "probe-before-refresh-is-due", "filter": "QuotaScheduleTests.testExactCadenceAndCooldown",
         "edits": [(coordinator, "guard required || requestsSinceProbe >= frequency else { return false }", "guard true else { return false }")]},
        {"name": "ignore-single-provider-opt-out", "filter": matrix,
         "edits": [("Sources/AdaptiveModelRouting/RoutingConfiguration.swift", "self.calibration = calibration",
                    "self.calibration = .paired()")]},
        {"name": "release-slot-before-worker-exits", "filter": "PairedCalibrationTests.testProbeTimeoutDiscardsLateResult",
         "edits": [(coordinator, "await probe.waitForWorker()", "// deliberately omit actual worker join")]},
        {"name": "release-slot-before-stream-producer-exits", "filter": "FoundationModelsRouterTests.testStreamingProbeTimeoutRetainsActualProducerSlot",
         "edits": [("Sources/AdaptiveModelRouting/Streaming.swift",
                    "let producerError = await source.finishProducer(cancelling: cancelProducer)",
                    "let producerError: (any Error)? = nil")]},
        {"name": "leave-probe-running-after-parent-cancel", "filter": "PairedCalibrationTests.testForegroundCancellationCancelsProbe",
         "edits": [(core, "context.onAbort = { probe.cancel() }", "context.onAbort = {}") ]},
        {"name": "allow-fallback-after-partial-output", "filter": "CostOwnedStreamTests.testOwnedPartialOutputNeverSwitchesProviders",
         "edits": [("Sources/AdaptiveModelRouting/Streaming.swift", "canFallback: { !published }", "canFallback: { true }")]},
        {"name": "train-reset-profile-with-old-request", "filter": "ProfileControlTests.testResetPreservesSiblingFilesAndRejectsInflightTraining",
         "edits": [(core, current_profile + suffix, current_connection + suffix)
                   for suffix in ["\n                let accepted", "\n                    if accepted"]]},
        {"name": "ignore-approaching-quota", "filter": "QuotaEligibilityTests",
         "edits": [("Sources/AdaptiveModelRouting/RoutingResult.swift",
                    "(self == .approachingLimit && policy == .automatic && conserveQuota)", "false")]},
        {"name": "ignore-exhausted-quota", "filter": "QuotaEligibilityTests",
         "edits": [("Sources/AdaptiveModelRouting/RoutingResult.swift",
                    "self == .exhausted || (self == .approachingLimit", "(self == .approachingLimit")]},
        {"name": "bypass-cloud-cooldown", "filter": "QuotaScheduleTests|QuotaPersistenceTests",
         "edits": [(coordinator, "now.timeIntervalSince(lastCloudUse) >= interval", "true")]},
        {"name": "forget-persisted-cloud-use", "filter": "QuotaPersistenceTests.testFailedCloudUseIsPersistedBeforeGenerationAndSurvivesIdentityReset",
         "edits": [(core, "lastCloudUse: calibration.lastCloudUse, cloudRetryAfter:", "lastCloudUse: nil, cloudRetryAfter:")]},
        {"name": "ignore-persisted-cloud-use", "filter": "QuotaPersistenceTests.testFailedCloudUseIsPersistedBeforeGenerationAndSurvivesIdentityReset",
         "edits": [(core, "cache.lastCloudUse ?? cache.profile", "cache.profile")]},
        {"name": "bypass-final-quota-check", "filter": "PCCQuotaTests.testQuotaChangesImmediatelyBeforeGenerationAreRechecked",
         "edits": [(core, "guard cloudPermission(false) else { return .skipped }", "guard true else { return .skipped }")]},
        {"name": "bypass-secondary-quota-check", "filter": "PCCQuotaTests.testQuotaRecheckBlocksALateOptionalPCCProbe",
         "edits": [(core, "guard cloudPermission(true),", "guard true,")]},
        {"name": "ignore-measurement-age", "filter": "RoutingAccuracyTests.testOnePCCProbeCanDetectAChangedLatencyRegime",
         "edits": [(profile, "exp2(-Double(index) - max(0, latest.timeIntervalSince(sample.date)) / configuration.predictionHalfLife)", "exp2(-Double(index))")]},
        {"name": "break-equal-timestamp-selection", "filter": "RoutingAccuracyTests.testBoundedSelectorMatchesStableSortWithShuffledDatesAndTies",
         "edits": [(profile, "|| ($0.sample.date == sample.date && $0.index > index)", "|| false")]},
        {"name": "repeat-failed-single-provider-refresh", "filter": "QuotaPersistenceTests.testSingleProviderRefreshTimeoutCannotSpendOnEveryRequest",
         "edits": [(profile, "now.timeIntervalSince(max(cloud.latest, lastCloudUse ?? cloud.latest))", "now.timeIntervalSince(cloud.latest)")]},
        {"name": "cancel-promoted-foreground-recovery", "filter": "QuotaEligibilityTests.testAnotherRequestCannotCancelCloudAlreadyUsedForForegroundRecovery",
         "edits": [(coordinator, "cancelJob = { if !probe.isForeground { probe.cancel() } }", "cancelJob = { probe.cancel() }")]},
    ]


def source_digest() -> str:
    """Fingerprint the real source/test inputs without writing to the working checkout."""
    digest = hashlib.sha256()
    for directory in ["Sources", "Tests", "Examples", "AppleExamples"]:
        for path in sorted((ROOT / directory).rglob("*.swift")):
            if ".build" in path.parts:
                continue
            digest.update(str(path.relative_to(ROOT)).encode())
            digest.update(path.read_bytes())
    digest.update((ROOT / "Package.swift").read_bytes())
    return digest.hexdigest()


def detected_fault(code: int, output: str, test_filter: str) -> bool:
    """Count a completed XCTest failure only when it belongs to a test selected for this mutation."""
    if code != 1 or not re.search(r"Executed \d+ tests?, with [1-9]\d* failures?", output):
        return False
    failures = re.findall(r"^Test Case '-\[([\w.]+) (\w+)\]' failed ", output, re.MULTILINE)
    return any(re.search(test_filter, f"{suite}/{method}") for suite, method in failures)


def run(name: str, test_filter: str, workspace: Path, artifacts: Path, timeout: int) -> dict:
    """Save complete logs, kill only the owned process group on timeout, and distinguish test kills from compile errors."""
    command = ["swift", "test", "--package-path", str(workspace), "--scratch-path", str(artifacts / "build"),
               "--cache-path", str(artifacts / "spm-cache"), "--disable-sandbox", "--filter", test_filter]
    environment = os.environ.copy()
    environment["CLANG_MODULE_CACHE_PATH"] = str(artifacts / "clang-cache")
    environment["SWIFTPM_MODULECACHE_OVERRIDE"] = str(artifacts / "swift-cache")
    log = artifacts / f"{name}.log"
    started = time.monotonic()
    with log.open("w") as output:
        process = subprocess.Popen(command, cwd=workspace, stdout=output, stderr=subprocess.STDOUT,
                                   env=environment, start_new_session=True)
        try:
            code = process.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            stop_process(process)
            code = 124
        except BaseException:
            stop_process(process)
            raise
    text = log.read_text(errors="replace")
    killed = detected_fault(code, text, test_filter)
    result = {"name": name, "exitCode": code, "testKilled": killed,
              "seconds": round(time.monotonic() - started, 2), "filter": test_filter, "log": log.name}
    print(f"{name}: {'TEST DETECTED FAULT' if killed else 'passed' if code == 0 else 'BUILD/TIMEOUT ERROR'} ({result['seconds']}s)", flush=True)
    return result


def main() -> None:
    """Run a clean baseline, each isolated mutation, and a restored baseline without editing the real project."""
    parser = argparse.ArgumentParser(description=__doc__)
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    parser.add_argument("--artifacts", type=Path, default=ROOT / ".build" / f"cost-mutations-{stamp}")
    parser.add_argument("--timeout", type=int, default=180)
    args = parser.parse_args()
    artifacts = args.artifacts.resolve()
    workspace = artifacts / "workspace"
    if workspace.exists():
        raise SystemExit("Choose a fresh artifact directory; existing evidence is preserved.")
    artifacts.mkdir(parents=True, exist_ok=True)
    workspace.mkdir()
    before = source_digest()
    for directory in ["Sources", "Tests", "Examples", "AppleExamples"]:
        shutil.copytree(ROOT / directory, workspace / directory,
                        ignore=shutil.ignore_patterns(".build", ".git", "__pycache__"))
    shutil.copy2(ROOT / "Package.swift", workspace / "Package.swift")
    selected = "RoutingPreviewTests|CloudBudgetTests|ValidationRoutingTests|CostSafety|CostOwnedStream|FoundationModelsRouterTests|PairedCalibrationTests|PairedStreamingTests|PresetsAndDiagnosticsTests|ProfileControlTests|Quota|RoutingAccuracyTests|RequestControlTests"
    selected += "|CloudNetworkTests|AdaptiveConditionsTests|StreamTimingTests|DeadlineRecoveryTests|AdaptiveRefreshTests|RoutingFactorsTests"
    selected += "|WorkloadEstimationTests|SourceCompatibilityTests"
    results = []
    baseline = run("baseline", selected, workspace, artifacts, args.timeout)
    results.append(baseline)
    if baseline["exitCode"]:
        (artifacts / "summary.json").write_text(json.dumps({"results": results}, indent=2) + "\n")
        raise SystemExit("Baseline failed; no mutations were executed. Inspect baseline.log.")
    for mutation in mutations():
        originals = {}
        try:
            for relative, old, new in mutation["edits"]:
                path = workspace / relative
                originals.setdefault(path, path.read_bytes())
                text = path.read_text()
                if text.count(old) != 1:
                    raise RuntimeError(f"Mutation anchor must match once: {mutation['name']} / {relative}")
                path.write_text(text.replace(old, new, 1))
            results.append(run(mutation["name"], mutation["filter"], workspace, artifacts, args.timeout))
        finally:
            for path, original in originals.items():
                path.write_bytes(original)
                if path.read_bytes() != original:
                    raise RuntimeError(f"Failed to restore isolated fixture {path}")
            if source_digest() != before:
                raise RuntimeError("Real source/test inputs changed during the campaign; stop and audit before continuing.")
        (artifacts / "summary.json").write_text(json.dumps({"results": results, "realSourceUnchanged": True}, indent=2) + "\n")
    restored = run("restored-baseline", selected, workspace, artifacts, args.timeout)
    results.append(restored)
    detected = sum(r["testKilled"] for r in results[1:-1])
    summary = {"mutations": len(mutations()), "detected": detected, "realSourceUnchanged": source_digest() == before,
               "sourceSHA256": before, "results": results}
    (artifacts / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    print(f"Detected {detected}/{len(mutations())} deliberate faults; restored baseline exit={restored['exitCode']}. Evidence: {artifacts}")
    if detected != len(mutations()) or restored["exitCode"] or not summary["realSourceUnchanged"]:
        raise SystemExit(1)


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, lambda signum, frame: sys.exit(128 + signum))
    main()
