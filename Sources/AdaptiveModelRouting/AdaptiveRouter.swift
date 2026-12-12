import Foundation
import Network
import Darwin

/// Persists timing metadata locally and observes coarse connection changes for the live router.
@MainActor
public final class AdaptiveRouter {
    /// Namespaces default metadata by host app, including unsandboxed macOS and command-line consumers.
    public nonisolated static var defaultCacheDirectory: URL {
        let application = Bundle.main.bundleIdentifier ?? Bundle.main.executableURL?.standardizedFileURL.path
            ?? ProcessInfo.processInfo.processName
        return RoutingFingerprint.cacheDirectory(application: application,
            root: URL.applicationSupportDirectory.appendingPathComponent("AdaptiveModelRouting", isDirectory: true))
    }

    /// Tags an in-flight request so an old network response cannot calibrate a new connection.
    public struct Snapshot: Sendable {
        public let connection: PerformanceProfile.Connection
        public let generation: Int
        public let profileGeneration: Int
    }

    /// Invalidates calibration after an OS update that may replace either model's implementation.
    private struct Cache: Codable {
        let version: Int
        let system: String
        let profile: PerformanceProfile
        let identity: String?
        let lastCloudUse: Date?
        let cloudRetryAfter: Date?
        let lastLocalLearning: Date?
    }

    public private(set) var profile = PerformanceProfile()
    private var cloudRetryAfter: Date?
    private var lastKnownCloudQuota: CloudQuotaStatus = .unknown
    private var connection = PerformanceProfile.Connection(kind: .unknown)
    private var generation = 0
    private var profileGeneration = 0
    private var identity: String?
    public private(set) var persistence: RoutingPersistence = .disk
    public private(set) var storageStatus: RoutingStorageStatus = .notPersisted
    private var lastPathUpdate: ContinuousClock.Instant?
    private var lastNativePath: NWPath?
    private var lastLocalLearning: Date?
    private var activeCalls: [InferenceRoute: Int] = [:]
    /// Read only for opt-in device routing. Tests inject transitions without changing system state.
    var deviceConditions: () -> (lowPowerMode: Bool, thermalPressure: Bool) = {
        let process = ProcessInfo.processInfo
        let heat = process.thermalState
        return (process.isLowPowerModeEnabled, heat == .serious || heat == .critical)
    }
    /// Reads monotonic time for latency samples. Deterministic tests can supply a controlled clock.
    var measurementTime: (InferenceRoute) -> ContinuousClock.Instant = { _ in .now }
    /// Supports opt-in, content-free diagnostics in integration qualification without built-in telemetry.
    var onConnectionObservation: ((RoutingConnectionObservation) -> Void)?
    private let directory: URL
    private let system: String
    public private(set) var configuration: RoutingConfiguration
    /// Optional shared allowance for every cloud dispatch owned by this router.
    public let cloudBudget: RoutingCloudBudget?
    private let monitor: NWPathMonitor?
    /// Separates normal storage, deliberately preserved bytes and a file awaiting another read.
    private enum CacheAccess {
        case writable
        case preserved
        case awaitingRead(PerformanceProfile.CacheRecovery?)
    }
    private var cacheAccess: CacheAccess = .writable
    private let calibration: RoutingCalibrationCoordinator
    private var file: URL { directory.appendingPathComponent("latency.json") }

    /// Loads a device-local, backup-excluded profile; tests can disable live path monitoring.
    /// A supplied identifier restricts cache reuse; otherwise the stored identity is retained until explicitly updated.
    public init(
        directory: URL = AdaptiveRouter.defaultCacheDirectory,
        system: String = ProcessInfo.processInfo.operatingSystemVersionString,
        monitorConnection: Bool = true,
        configuration: RoutingConfiguration = .fastest,
        persistence: RoutingPersistence = .disk, calibrationIdentifier: String? = nil,
        cloudBudget: RoutingCloudBudget? = nil
    ) {
        self.cloudBudget = cloudBudget
        self.directory = directory
        self.system = system
        self.configuration = configuration
        self.persistence = persistence
        self.identity = calibrationIdentifier.map { RoutingFingerprint.make([$0]) }
        self.monitor = monitorConnection ? NWPathMonitor() : nil
        self.calibration = RoutingCalibrationCoordinator(awaitStartupObservations: monitorConnection)
        if persistence == .memoryOnly { storageStatus = .memoryOnly }
        else { try? loadCache(restoring: .init()) }
        monitor?.pathUpdateHandler = { [weak self] path in
            let observedAt = ContinuousClock.now
            Task { @MainActor [weak self] in self?.receiveNativePath(path, observedAt: observedAt) }
        }
        monitor?.start(queue: DispatchQueue(label: "AdaptiveModelRouting.connection"))
    }

    /// Stops observation when an isolated test router or the app releases this instance.
    isolated deinit { monitor?.cancel() }

    /// Reports background calibration separately from foreground request attempts.
    public var isCalibrating: Bool { calibration.isRunning }

    /// Exposes content-free startup readiness to internal integration qualification without changing routing previews.
    var isStartupCloudCalibrationDeferred: Bool { calibration.startupCloudCalibrationDeferred }
    /// Contains timing and outcome only; shadow output is never exposed as a second answer.
    public var lastCalibrationAttempt: RoutingAttempt? { calibration.lastAttempt }
    /// Waits for the currently running calibration, without starting another inference.
    public func waitForCalibration() async { await calibration.wait() }
    /// Stops background inference when the app no longer wants to spend calibration resources.
    public func cancelCalibration() { calibration.cancel() }

    /// Applies a preset's latency margins, variability allowance and sample-count settings to future decisions.
    /// Keeps provider pacing, calibration history and the router's existing execution and storage policies.
    public func updateSelectionThresholds(from preset: RoutingConfiguration) {
        configuration = .init(customizing: configuration,
            minimumLocalSavingSeconds: preset.minimumLocalSavingSeconds,
            minimumLocalSavingFraction: preset.minimumLocalSavingFraction,
            minimumSamples: preset.minimumSamples, predictionSampleLimit: preset.predictionSampleLimit,
            variabilityAllowance: preset.variabilityAllowance,
            minimumFirstUpdateSavingSeconds: preset.minimumFirstUpdateSavingSeconds)
    }

    /// Changes selection thresholds and factors without replacing this workload or its safety settings.
    /// When both configurations use pairing, adopt the new cadence and keep the current probe timeout.
    /// The existing calibration mode, cloud restrictions, budget, pacing and request deadline stay in force.
    public func applySelectionPreset(_ preset: RoutingConfiguration) {
        calibration.cancel()
        updateSelectionThresholds(from: preset)
        var schedule = configuration.calibration
        if case .paired(_, let timeout) = schedule, case .paired(let frequency, _) = preset.calibration {
            schedule = .paired(refreshEvery: frequency, timeout: timeout)
        }
        configuration = .init(customizing: configuration, calibration: schedule, factors: preset.factors)
    }

    /// Captures coarse path identity and request generation without retaining network names.
    public func snapshot() -> Snapshot { Snapshot(connection: connection, generation: generation, profileGeneration: profileGeneration) }

    /// Manual connections supply the coarse flags directly. A native path must also be usable now.
    private var pathReady: Bool {
        guard configuration.cloudNetwork != .any, let path = lastNativePath else { return true }
        return path.status == .satisfied && !path.isUltraConstrained && !path.usesInterfaceType(.cellular)
    }

    /// Applies before adapter inspection as well as at the final call boundary.
    var allowsCloudOnCurrentNetwork: Bool {
        configuration.cloudNetwork.permits(connection, pathReady: pathReady)
    }

    /// Snapshots transient signals without storing them in the timing profile.
    private var conditions: RoutingConditions {
        let factors = configuration.factors
        let (lowPower, thermal) = factors.contains(.device) ? deviceConditions() : (false, false)
        let weak = factors.contains(.network) &&
            (lastNativePath?.linkQuality == .minimal || lastNativePath?.isUltraConstrained == true)
        let load = factors.contains(.providerLoad)
        return .init(lowPowerMode: lowPower, thermalPressure: thermal, weakLink: weak,
            localBusy: load && activeCalls[.onDevice, default: 0] > 0,
            cloudBusy: load && activeCalls[.cloud, default: 0] > 0)
    }

    /// Chooses a lane using current device history and current network health.
    public func choose(
        inputTokens: Int, localCapacity: Int, now: Date = .now,
        policy: RoutingPolicy = .automatic, workload: RoutingWorkload = .init(), deadline: RoutingDeadline? = nil,
        responseMode: RoutingResponseMode = .complete
    ) -> InferenceRoute {
        decision(inputTokens: inputTokens, localCapacity: localCapacity, now: now,
            policy: policy, workload: workload, deadline: deadline, responseMode: responseMode).route
    }

    /// Explains the current preference without running either provider or changing calibration.
    public func decision(
        inputTokens: Int, localCapacity: Int, now: Date = .now,
        policy: RoutingPolicy = .automatic, workload: RoutingWorkload = .init(),
        availability: RoutingAvailability = .init(), deadline: RoutingDeadline? = nil,
        responseMode: RoutingResponseMode = .complete
    ) -> RoutingDecision {
        decision(inputTokens: inputTokens, localCapacity: localCapacity, now: now, policy: policy,
            workload: workload, availability: availability, validationRule: nil, deadline: deadline, responseMode: responseMode)
    }

    /// Previews a validated request without running either provider or the acceptance check.
    public func decision<Value>(
        inputTokens: Int, localCapacity: Int, now: Date = .now,
        policy: RoutingPolicy = .automatic, workload: RoutingWorkload = .init(),
        availability: RoutingAvailability = .init(), validator: RoutingValidator<Value>
    ) -> RoutingDecision {
        decision(inputTokens: inputTokens, localCapacity: localCapacity, now: now, policy: policy,
            workload: workload, availability: availability, validationRule: validator.rule, deadline: nil, responseMode: .complete)
    }

    /// Shares eligibility and learned evidence between previews and actual dispatch.
    private func decision(inputTokens: Int, localCapacity: Int, now: Date, policy: RoutingPolicy,
        workload: RoutingWorkload, availability: RoutingAvailability, validationRule: ValidationRule?, deadline: RoutingDeadline?,
        responseMode: RoutingResponseMode
    ) -> RoutingDecision {
        let ready = providerAvailability(availability, now: now)
        return selection(profile: profile, inputTokens: inputTokens, localCapacity: localCapacity,
            now: now, policy: policy, workload: workload, ready: ready, validationRule: validationRule,
            deadline: deadline, responseMode: responseMode)
    }

    /// Evaluates either the current evidence or a cold profile for a proposed model change.
    private func selection(profile: PerformanceProfile, inputTokens: Int, localCapacity: Int, now: Date,
        policy: RoutingPolicy, workload: RoutingWorkload, ready: RoutingAvailability, validationRule: ValidationRule?,
        deadline: RoutingDeadline?, responseMode: RoutingResponseMode
    ) -> RoutingDecision {
        let decision = profile.executionDecision(inputTokens: inputTokens, localCapacity: localCapacity, connection: connection,
            now: now, configuration: configuration, policy: policy, workload: workload, availability: ready,
            lastCloudUse: calibration.lastCloudUse, lastLocalLearning: lastLocalLearning ?? .distantPast,
            validationRule: validationRule, conditions: conditions, deadline: deadline, pathReady: pathReady,
            responseMode: responseMode)
        if policy != .localOnly, cloudBudget?.remainingCalls == 0 {
            return .init(route: decision.route, reason: .cloudBudgetExhausted)
        }
        if let cloudRetryAfter, now < cloudRetryAfter, decision.reason == .cloudUnavailable {
            return .init(route: .onDevice, reason: .cloudBackoff)
        }
        return decision
    }

    /// Simulates adapter identity changes without resetting the active workload or cancelling its probes.
    func preview(inputTokens: Int, localContextCapacity: Int, policy: RoutingPolicy, workload: RoutingWorkload,
        availability: RoutingAvailability, validationRule: ValidationRule?, calibrationIdentifier: String?,
        deadline: RoutingDeadline? = nil, responseMode: RoutingResponseMode = .complete
    ) -> RoutingPreview {
        let now = Date.now
        let ready = providerAvailability(availability, now: now)
            .restricted(to: policy, conserveQuota: configuration.conserveCloudQuota)
        let changesIdentity = calibrationIdentifier.map { RoutingFingerprint.make([$0]) != identity } ?? false
        let evidence = changesIdentity ? PerformanceProfile() : profile
        return plan(profile: evidence, inputTokens: inputTokens, localCapacity: localContextCapacity, now: now,
            policy: policy, workload: workload, ready: ready, validationRule: validationRule,
            deadline: deadline, responseMode: responseMode, previewOnly: true)
    }

    /// Uses the same selection, capacity and probe checks for previews and request admission.
    private func plan(profile: PerformanceProfile, inputTokens: Int, localCapacity: Int, now: Date,
        policy: RoutingPolicy, workload: RoutingWorkload, ready: RoutingAvailability,
        validationRule: ValidationRule?, deadline: RoutingDeadline?, responseMode: RoutingResponseMode, previewOnly: Bool
    ) -> RoutingPreview {
        let decision = selection(profile: profile, inputTokens: inputTokens, localCapacity: localCapacity, now: now,
            policy: policy, workload: workload, ready: ready, validationRule: validationRule,
            deadline: deadline, responseMode: responseMode)
        let other: InferenceRoute = decision.route == .cloud ? .onDevice : .cloud
        let requestError = previewOnly ? deadline?.validationError : nil
        var probe: InferenceRoute?
        if requestError == nil, validationRule == nil, other != .cloud || cloudBudget?.permitsCalibration != false {
            let required = profile.needsCalibration(inputTokens: inputTokens, localCapacity: localCapacity,
                connection: connection, now: now, configuration: configuration, policy: policy,
                workload: workload, availability: ready, decision: decision, pathReady: pathReady)
            if calibration.shouldProbe(required: required, configuration: configuration.calibration,
                route: other, cloudInterval: configuration.cloudRetryInterval, now: now, previewOnly: previewOnly) {
                probe = other
            }
        }
        return RoutingPreview(decision: decision, availability: ready, inputTokens: inputTokens,
            localCapacity: localCapacity, reserve: workload.responseReserve(minimum: configuration.localResponseReserve),
            calibrationRoute: probe, remainingCloudCalls: cloudBudget?.remainingCalls, requestError: requestError)
    }

    /// Preserves the original value-only API and native error/cancellation behavior.
    public func respond<Value>(
        inputTokens: Int, localContextCapacity: Int,
        policy: RoutingPolicy = .automatic, workload: RoutingWorkload = .init(),
        deadline: RoutingDeadline? = nil, validator: RoutingValidator<Value>? = nil,
        shouldFallback: @escaping @MainActor (InferenceRoute, any Error) -> Bool = { _, error in InferenceExecutor.isRetryable(error) },
        cloud: @escaping @MainActor () async throws -> Value?, onDevice: @escaping @MainActor () async throws -> Value
    ) async throws -> Value? {
        try await respondDetailed(inputTokens: inputTokens, localContextCapacity: localContextCapacity,
            policy: policy, workload: workload, deadline: deadline, validator: validator,
            shouldFallback: shouldFallback, cloud: cloud, onDevice: onDevice).value
    }

    /// Reports original preference, actual provider and attempts without retaining model content.
    /// Native errors still throw; onAttempt exposes failure/cancellation metadata before propagation.
    public func respondDetailed<Value>(
        inputTokens: Int, localContextCapacity: Int,
        policy: RoutingPolicy = .automatic, workload: RoutingWorkload = .init(),
        availability: RoutingAvailability = .init(), deadline: RoutingDeadline? = nil, validator: RoutingValidator<Value>? = nil,
        shouldFallback: @escaping @MainActor (InferenceRoute, any Error) -> Bool = { _, error in InferenceExecutor.isRetryable(error) },
        onAttempt: ((RoutingAttempt) -> Void)? = nil,
        cloud: @escaping @MainActor () async throws -> Value?, onDevice: @escaping @MainActor () async throws -> Value
    ) async throws -> RoutingResult<Value> {
        try await withRequest(deadline: deadline, onAttempt: onAttempt) { context in
            try await self.performDetailed(context: context, inputTokens: inputTokens,
                localContextCapacity: localContextCapacity, policy: policy, workload: workload,
                availability: availability, validator: validator, shouldFallback: shouldFallback,
                cloud: { _, _ in try await cloud() }, onDevice: { _, _ in try await onDevice() })
        }
    }

    /// Shares one deadline and attempt scope with adapter preflight rather than starting a second timeout.
    func withRequest<Value>(deadline: RoutingDeadline?, onAttempt: ((RoutingAttempt) -> Void)?,
        operation: @escaping @MainActor (RoutingRequestContext) async throws -> Value) async throws -> Value {
        let context = try RoutingRequestContext(deadline: deadline ?? configuration.requestDeadline, observer: onAttempt)
        do { return try await RoutingRequestRunner.run(context: context) { try await operation(context) } }
        catch let rejection as RejectedOutput { throw RoutingValidationError(route: rejection.route) }
    }

    /// Executes within the caller's request scope so streaming and preflight share cancellation and diagnostics.
    func performDetailed<Value>(context: RoutingRequestContext, inputTokens: Int, localContextCapacity: Int,
        policy: RoutingPolicy, workload: RoutingWorkload, availability: RoutingAvailability,
        calibrationIdentifier: String? = nil, cloudReadinessObserved: Bool = true,
        responseMode: RoutingResponseMode = .complete, validator: RoutingValidator<Value>? = nil,
        onDecision: ((RoutingDecision) -> Void)? = nil, canFallback: () -> Bool = { true },
        shouldFallback: @escaping @MainActor (InferenceRoute, any Error) -> Bool,
        cloudPermission: @escaping @MainActor (Bool) -> Bool = { _ in true },
        localPermission: @escaping @MainActor () -> Bool = { true },
        onProbeFallback: ((Value, InferenceRoute) throws -> Void)? = nil,
        cloud: @escaping @MainActor (RoutingRequestContext, Bool) async throws -> Value?,
        onDevice: @escaping @MainActor (RoutingRequestContext, Bool) async throws -> Value
    ) async throws -> RoutingResult<Value> {
        try context.checkActive()
        let reportedUnavailable = cloudReadinessObserved && !availability.cloud
        if availability.cloudQuota != .unknown { lastKnownCloudQuota = availability.cloudQuota }
        let availability = providerAvailability(availability, now: .now)
            .restricted(to: policy, conserveQuota: configuration.conserveCloudQuota)
        let suppliedCloudPermission = cloudPermission
        let cloudPermission: @MainActor (Bool) -> Bool = { isCalibration in
            let current = self.providerAvailability(.init(), now: .now)
                .restricted(to: policy, conserveQuota: self.configuration.conserveCloudQuota)
            guard current.cloud, !isCalibration || current.permitsCloudCalibration,
                  suppliedCloudPermission(isCalibration), self.allowsCloudOnCurrentNetwork else { return false }
            return isCalibration ? self.cloudBudget?.permitsCalibration != false : self.cloudBudget?.remainingCalls != 0
        }
        // Spending the final slot blocks new calls. It does not revoke the call that spent it.
        let cloudWithdrawn = policy != .localOnly
            && (reportedUnavailable || (!availability.cloud && cloudBudget?.remainingCalls != 0))
        if availability.hasCloudQuotaPressure || cloudWithdrawn {
            calibration.cancelCloudProbe()
        }
        if let calibrationIdentifier { updateCalibrationIdentifier(calibrationIdentifier) }
        let snapshot = snapshot()
        if inputTokens > 0 {
            // Any comparable foreground success can retire a miss, even after a preset change.
            let learnMisses = validator == nil && configuration.factors.contains(.deadline)
            context.onDeadlineOutcome = { [weak self] model, outcome in
                if case .expired = outcome, !learnMisses { return }
                guard let self, snapshot.profileGeneration == self.profileGeneration,
                      model == .onDevice || snapshot.generation == self.generation else { return }
                self.profile.deadlines.record(outcome, model: model, tokens: inputTokens, workload: workload,
                    mode: responseMode, connection: snapshot.connection, now: .now, tolerance: self.configuration.sizeTolerance)
            }
        }
        let decisionDate = Date.now
        let request = plan(profile: profile, inputTokens: inputTokens, localCapacity: localContextCapacity, now: decisionDate,
            policy: policy, workload: workload, ready: availability, validationRule: validator?.rule,
            deadline: context.remainingDeadline, responseMode: responseMode, previewOnly: false)
        let decision = request.decision
        if case .paired = configuration.calibration, decision.route == .cloud,
           decision.reason == .insufficientEvidence, decision.localEstimate != nil, decision.cloudEstimate == nil {
            // Consume the successful observation synchronously, including before reentrant observers.
            // Strictly exceed every nonfuture sample even when the wall clock has equal readings.
            let consumedAfter = max(decisionDate, calibration.lastCloudUse ?? decisionDate)
            calibration.recordCloudUse(at: Date(timeIntervalSinceReferenceDate: consumedAfter.timeIntervalSinceReferenceDate.nextUp))
            save()
        }
        if case .paired = configuration.calibration, decision.route == .onDevice, decision.reason == .localCalibration {
            // Local learning cannot reuse a failed or abandoned attempt, including after a relaunch.
            let consumedAfter = max(decisionDate, lastLocalLearning ?? decisionDate)
            lastLocalLearning = Date(timeIntervalSinceReferenceDate: consumedAfter.timeIntervalSinceReferenceDate.nextUp)
            save()
        }
        onDecision?(decision)
        let fits = request.fitsLocal
        var classified: [InferenceRoute: Bool] = [:]
        let classify: @MainActor (InferenceRoute, any Error, RoutingRequestContext) -> Bool = { model, error, scope in
            guard (try? scope.checkActive()) != nil else { return false }
            // An app rejection permits sequential recovery without poisoning provider health.
            if error is RejectedOutput { return true }
            if let previous = classified[model] { return previous }
            let retry = shouldFallback(model, error)
            classified[model] = retry
            if retry && (try? scope.checkActive()) != nil && snapshot.profileGeneration == self.profileGeneration
                && (model == .onDevice || snapshot.generation == self.generation) {
                self.profile.recordFailure(model: model, connection: snapshot.connection, now: .now,
                    configuration: self.configuration)
                self.save()
            }
            return retry
        }
        var probe: RoutingProbe<Value>?
        var comparisonID: UUID?
        if let route = request.calibrationRoute, case .paired(_, let timeout) = configuration.calibration {
            let remaining = context.cutoff.map { ContinuousClock.now.duration(to: $0) } ?? timeout
            guard remaining > .zero else { throw RoutingRequestError.deadlineExceeded }
            let pairID = UUID()
            comparisonID = pairID
            probe = try RoutingProbe(route: route, deadline: .after(min(timeout, remaining)),
                onAttempt: { [calibration] in calibration.record($0) }) { probeContext in
                    do {
                        // Another request or a power change can make a queued probe unnecessary.
                        let current = self.conditions
                        guard !current.lowPowerMode, !current.thermalPressure, !current.weakLink,
                              !(route == .cloud ? current.cloudBusy : current.localBusy) else { return nil }
                        if route == .cloud {
                            guard cloudPermission(true),
                                  self.calibration.permitsOptionalCloud(interval: self.configuration.cloudRetryInterval) else { return nil }
                        } else if !localPermission() { return nil }
                        return try await self.track(model: route, inputTokens: inputTokens, snapshot: snapshot,
                            workload: workload, context: probeContext, comparisonID: pairID, isCalibration: true, available: { $0 != nil }) {
                                if route == .cloud {
                                    return try await cloud(probeContext, true)
                                }
                                return try await onDevice(probeContext, true)
                            }
                    } catch {
                        if !(error is CancellationError), !Task.isCancelled,
                           (error as? RoutingRequestError) != .deadlineExceeded { _ = classify(route, error, probeContext) }
                        throw error
                    }
                }
            if let probe {
                calibration.register(probe)
                context.onAbort = { probe.cancel() }
            }
        }
        let value: Value? = try await InferenceExecutor.execute(preferred: decision.route,
            canUseLocalWhole: fits && availability.onDevice, policy: policy, canFallback: canFallback,
            shouldFallback: { classify($0, $1, context) }, cloud: {
                guard availability.cloud else { return .skipped }
                if let probe, probe.route == .cloud,
                   let outcome = try await consumeProbe(probe, context: context, onValue: onProbeFallback) { return outcome }
                guard cloudPermission(false) else { return .skipped }
                let value: Value? = try await track(model: .cloud, inputTokens: inputTokens, snapshot: snapshot,
                    workload: workload, context: context, comparisonID: comparisonID, available: { $0 != nil }) {
                        guard let value = try await cloud(context, false) else { return nil }
                        try validate(value, with: validator, model: .cloud, tokens: inputTokens,
                            workload: workload, snapshot: snapshot, context: context)
                        return value
                    }
                return .returned(value)
            }, onDevice: {
                if let probe, probe.route == .onDevice,
                   let outcome = try await consumeProbe(probe, context: context, onValue: onProbeFallback) { return outcome }
                guard localPermission() else { return .skipped }
                let value = try await track(model: .onDevice, inputTokens: inputTokens, snapshot: snapshot,
                    workload: workload, context: context, comparisonID: comparisonID, available: { _ in true }) {
                        let value = try await onDevice(context, false)
                        try validate(value, with: validator, model: .onDevice, tokens: inputTokens,
                            workload: workload, snapshot: snapshot, context: context)
                        return value
                    }
                return .returned(value)
            })
        let status: RoutingResultStatus = value != nil ? .completed
            : (policy != .cloudRequired && availability.onDevice && !fits ? .requiresChunking : .unavailable)
        return RoutingResult(value: value, status: status, decision: decision,
            route: context.attempts.last(where: { $0.outcome == .succeeded })?.route, attempts: context.attempts, availability: availability)
    }

    /// Checks only completed answers, and never lets a late verdict train a replacement profile.
    private func validate<Value>(_ value: Value, with validator: RoutingValidator<Value>?,
        model: InferenceRoute, tokens: Int, workload: RoutingWorkload, snapshot: Snapshot,
        context: RoutingRequestContext) throws {
        guard let validator else { return }
        try context.checkActive()
        let accepted = validator.accepts(value)
        try context.checkActive()
        if snapshot.profileGeneration == profileGeneration && (model == .onDevice || snapshot.generation == generation) {
            profile.recordValidation(accepted, model: model, rule: validator.rule,
                tokens: tokens, workload: workload, now: .now)
            // Accepted results are persisted together with the corresponding successful timing.
            if !accepted { save() }
        }
        if !accepted { throw RejectedOutput(route: model) }
    }

    /// Reuses an already running secondary call during fallback without training its timing twice.
    private func consumeProbe<Value>(_ probe: RoutingProbe<Value>, context: RoutingRequestContext,
        onValue: ((Value, InferenceRoute) throws -> Void)?
    ) async throws -> RoutingDispatch<Value>? {
        try context.checkActive()
        // An explicit invalidation can carry newer quota or model information than this request has.
        if probe.task.isCancelled { return .skipped }
        try context.begin(probe.route)
        probe.promoteToForeground()
        do {
            let value = try await probe.task.value.value
            try context.checkActive()
            if let value, let onValue {
                try onValue(value, probe.route)
                context.recordPromotedUpdate(from: probe.context)
            }
            if value == nil && probe.context.attempts.isEmpty {
                context.discardUndispatchedAttempt()
                return nil
            }
            context.finishAttempt(value == nil ? .unavailable : .succeeded)
            return .returned(value)
        } catch {
            // A queued probe can exhaust its own budget before it starts a provider attempt.
            // Leave fallback to the foreground dispatch path, which rechecks provider eligibility.
            if (error as? RoutingRequestError) == .deadlineExceeded, probe.context.attempts.isEmpty,
               (try? context.checkActive()) != nil {
                context.discardUndispatchedAttempt()
                return nil
            }
            let error = context.effectiveError(error)
            context.finishAttempt((error as? RoutingRequestError) == .deadlineExceeded ? .timedOut
                : (error is CancellationError || Task.isCancelled ? .cancelled : .failed))
            throw error
        }
    }

    /// Measures one operation and rejects late results before they can train the profile.
    private func track<Value>(model: InferenceRoute, inputTokens: Int, snapshot: Snapshot, workload: RoutingWorkload,
        context: RoutingRequestContext, comparisonID: UUID?, isCalibration: Bool = false,
        available: (Value) -> Bool, operation: @MainActor () async throws -> Value
    ) async throws -> Value {
        if model == .cloud {
            try context.checkActive()
            calibration.recordCloudUse()
            save()
        }
        // Recheck the budget after persistence so only a dispatched provider is timed.
        try context.begin(model)
        do {
            let value = try await measure(model: model, inputTokens: inputTokens, snapshot: snapshot,
                workload: workload, recordErrors: false, comparisonID: comparisonID, context: context,
                isCalibration: isCalibration, available: available) {
                    let value = try await operation()
                    try context.checkActive()
                    return value
                }
            context.finishAttempt(available(value) ? .succeeded : .unavailable)
            return value
        } catch {
            let error = context.effectiveError(error)
            let outcome: RoutingAttempt.Outcome = (error as? RoutingRequestError) == .deadlineExceeded ? .timedOut
                : (error is CancellationError || Task.isCancelled ? .cancelled : .failed)
            context.finishAttempt(error is RejectedOutput ? .rejected : outcome)
            throw error
        }
    }

    /// Invalidates cloud history after a path update while preserving device-only speed observations.
    public func updateConnection(
        _ value: PerformanceProfile.Connection, observedAt: ContinuousClock.Instant = .now
    ) {
        receiveConnection(value, nativePath: nil, observedAt: observedAt)
    }

    /// Observes every unequal native state while preserving historical priors for opaque reassessment.
    func receiveNativePath(_ path: NWPath, observedAt: ContinuousClock.Instant = .now) {
        receiveConnection(RoutingConnectionObservation.connection(for: path), nativePath: path, observedAt: observedAt)
    }

    /// Applies ordered transitions atomically before emitting an optional identity-free diagnostic value.
    private func receiveConnection(_ value: PerformanceProfile.Connection, nativePath: NWPath?,
        observedAt: ContinuousClock.Instant) {
        let previousPath = lastNativePath
        let nativeEqual = nativePath.flatMap { path in previousPath.map { $0 == path } }
        let changes = RoutingConnectionObservation.changes(from: previousPath, to: nativePath)
        if lastPathUpdate.map({ observedAt >= $0 }) ?? true { lastNativePath = nativePath }
        applyConnectionObservation(value, native: nativePath != nil, nativeEqual: nativeEqual,
            changes: changes, observedAt: observedAt)
    }

    /// Commits ordered evidence independently of native object construction for deterministic replay.
    func applyConnectionObservation(_ value: PerformanceProfile.Connection, native: Bool,
        nativeEqual: Bool?, changes: [String: Bool], observedAt: ContinuousClock.Instant) {
        let disposition = RoutingConnectionObservation.disposition(last: lastPathUpdate,
            observedAt: observedAt, nativeEqual: nativeEqual)
        let previousConnection = connection
        let discardHistory = RoutingConnectionObservation.shouldDiscardCloudHistory(previous: previousConnection,
            current: value, native: native, changes: changes)
        let generationBefore = generation
        if disposition != .stale { lastPathUpdate = observedAt }
        if disposition == .applied {
            calibration.cancel()
            profile.deadlines.clearCloud()
            if discardHistory {
                profile.changedConnection(value)
                if case let .awaitingRead(recovery) = cacheAccess { recovery?.invalidate(value) }
            }
            connection = value
            generation += 1
            save()
        }
        if disposition != .stale && (native || value.kind != .unknown) {
            calibration.recordConnectionObservation()
        }
        let event = RoutingConnectionObservation(source: native ? "native" : "manual",
            disposition: disposition, observedAt: observedAt, previousConnection: previousConnection,
            connection: value, generationBefore: generationBefore, generationAfter: generation,
            nativeEqual: nativeEqual, nativeChanges: changes)
        event.log(discardedHistory: disposition == .applied && discardHistory,
            cloudSamples: profile.samples.filter { $0.model == .cloud }.count)
        onConnectionObservation?(event)
    }

    /// Measures one provider operation, including secondary operations scheduled by paired calibration.
    /// Standalone measurement records thrown failures only for recognized temporary network errors.
    public func measure<Value>(
        model: InferenceRoute, inputTokens: Int, snapshot: Snapshot,
        workload: RoutingWorkload = .init(),
        available: (Value) -> Bool = { _ in true },
        operation: () async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        if model == .cloud {
            guard allowsCloudOnCurrentNetwork else { throw RoutingCloudNetwork.Restricted() }
            guard cloudBudget?.remainingCalls != 0 else { throw RoutingCloudBudget.Exhausted() }
            calibration.recordCloudUse()
            save()
        }
        return try await measure(model: model, inputTokens: inputTokens, snapshot: snapshot,
            workload: workload, recordErrors: true, available: available, operation: operation)
    }

    /// Integrated execution classifies errors once in the executor; standalone measurement uses network defaults.
    private func measure<Value>(
        model: InferenceRoute, inputTokens: Int, snapshot: Snapshot,
        workload: RoutingWorkload, recordErrors: Bool, comparisonID: UUID? = nil, context: RoutingRequestContext? = nil,
        isCalibration: Bool = false, available: (Value) -> Bool = { _ in true },
        operation: () async throws -> Value
    ) async throws -> Value {
        let measurementTime = self.measurementTime
        let started = measurementTime(model)
        let slowWatch: Task<Void, Never>? = model == .cloud ? Task { [weak self, slowCloudAfter = configuration.slowCloudAfter] in
            do { try await Task.sleep(for: slowCloudAfter) }
            catch { return }
            guard !Task.isCancelled, let self, snapshot.generation == self.generation, snapshot.profileGeneration == self.profileGeneration else { return }
            if let context, (try? context.checkActive()) == nil { return }
            self.profile.recordFailure(connection: snapshot.connection, now: .now, configuration: self.configuration)
            self.save()
        } : nil
        defer { slowWatch?.cancel() }
        do {
            let result = try await withTaskCancellationHandler {
                try Task.checkCancellation()
                try context?.checkActive()
                if model == .cloud && !allowsCloudOnCurrentNetwork { throw RoutingCloudNetwork.Restricted() }
                if model == .cloud { try cloudBudget?.consume(calibration: isCalibration) }
                // A later preset can opt into occupancy while this operation is suspended.
                activeCalls[model, default: 0] += 1
                defer { activeCalls[model, default: 0] -= 1 }
                context?.recordDispatch(factors: configuration.factors)
                return try await operation()
            } onCancel: {
                slowWatch?.cancel()
            }
            try Task.checkCancellation()
            let elapsed = started.duration(to: measurementTime(model)).components
            let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
            if snapshot.profileGeneration == profileGeneration && (model == .onDevice || snapshot.generation == generation) {
                let accepted = available(result)
                try Task.checkCancellation()
                // A public predicate may synchronously reset identity, change the path or cancel this task.
                if snapshot.profileGeneration == profileGeneration && (model == .onDevice || snapshot.generation == generation) {
                    if accepted {
                        profile.record(model: model, tokens: inputTokens, seconds: seconds,
                            connection: snapshot.connection, now: .now, workload: workload, configuration: configuration,
                            comparisonID: comparisonID, firstUpdateSeconds: context?.firstUpdateSeconds)
                        if case let .awaitingRead(recovery) = cacheAccess, inputTokens >= 0, seconds > 0 {
                            recovery?.recordSuccess(model, connection: snapshot.connection)
                        }
                        if model == .onDevice && inputTokens > 0 && seconds > 0 {
                            calibration.recordLocalObservation()
                        }
                    } else if model == .cloud {
                        profile.recordFailure(connection: snapshot.connection, now: .now, configuration: configuration)
                    }
                    save()
                }
            }
            return result
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if model == .cloud { recordRetryDeadline(error) }
            try Task.checkCancellation()
            if recordErrors && InferenceExecutor.isRetryable(error) && snapshot.profileGeneration == profileGeneration
                && (model == .onDevice || snapshot.generation == generation) {
                profile.recordFailure(model: model, connection: snapshot.connection, now: .now, configuration: configuration)
                save()
            }
            throw error
        }
    }

    /// Tests provider-wide retry eligibility independently of calibration identity or connection history.
    private func permitsCloud(now: Date) -> Bool {
        if case .awaitingRead = cacheAccess {
            guard persistence == .disk else { return false }
            do { try retryPendingCacheRead() }
            catch { return false }
        }
        return cloudRetryAfter.map { now >= $0 } ?? true
    }

    /// Applies server retry pacing and uses the last explicit quota signal when a request supplies none.
    private func providerAvailability(_ value: RoutingAvailability, now: Date) -> RoutingAvailability {
        .init(onDevice: value.onDevice,
            cloud: value.cloud && allowsCloudOnCurrentNetwork && cloudBudget?.remainingCalls != 0 && permitsCloud(now: now),
            cloudQuota: value.cloudQuota == .unknown ? lastKnownCloudQuota : value.cloudQuota)
    }

    /// Keeps the longest finite provider retry hint without storing an error message or response content.
    func recordRetryDeadline(_ error: any Error) {
        guard let date = (error as? any RoutingRetryAfterProviding)?.routingRetryAfter,
              date.timeIntervalSinceReferenceDate.isFinite, date > .now else { return }
        let next = max(cloudRetryAfter ?? date, date)
        guard next != cloudRetryAfter else { return }
        cloudRetryAfter = next
        save()
    }

    /// Retains the most restrictive known pacing when adopting an existing disk cache.
    private func mergeCloudPacing(from cache: Cache) {
        if let deadline = cache.cloudRetryAfter {
            cloudRetryAfter = max(cloudRetryAfter ?? deadline, deadline)
        }
        if let lastUse = cache.lastCloudUse ?? cache.profile.samples.filter({ $0.model == .cloud }).map(\.date).max() {
            calibration.recordCloudUse(at: lastUse)
        }
    }

    /// Loads a known format, preserving malformed or future files until an explicit reset.
    /// Temporary filesystem errors leave the owner able to retry without replacing unread pacing metadata.
    private func loadCache(restoring recovery: PerformanceProfile.CacheRecovery?) throws {
        do {
            let cache = try JSONDecoder().decode(Cache.self, from: Data(contentsOf: file))
            guard cache.version == 1 else {
                cacheAccess = .preserved
                storageStatus = .preservedCache
                return
            }
            cacheAccess = .writable
            mergeCloudPacing(from: cache)
            storageStatus = .notPersisted
            if let recovery {
                if let storedLearning = cache.lastLocalLearning {
                    lastLocalLearning = max(lastLocalLearning ?? storedLearning, storedLearning)
                }
                if cache.system == system && (identity == nil || cache.identity == identity) {
                    let changed = recovery.hasChanges || profile.hasObservations
                    profile.restorePrior(cache.profile, recovery: recovery, configuration: configuration)
                    identity = cache.identity
                    storageStatus = changed ? .notPersisted : .persisted
                }
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            cacheAccess = .writable
            storageStatus = .notPersisted
        } catch {
            if error is DecodingError || (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                cacheAccess = .preserved
                storageStatus = .preservedCache
                return
            }
            cacheAccess = .awaitingRead(recovery)
            storageStatus = .unavailable
            throw error
        }
    }

    /// Reconciles matching history with observations made while the file was locked, or restores pacing alone.
    private func retryPendingCacheRead() throws {
        guard case let .awaitingRead(recovery) = cacheAccess else { return }
        try loadCache(restoring: recovery)
    }

    /// Clears learned timings while preserving any active provider retry deadline and its pacing metadata.
    public func resetProfile() throws {
        if persistence == .disk {
            try retryPendingCacheRead()
            if let cloudRetryAfter, cloudRetryAfter > .now {
                try writeCache(profile: .init())
                storageStatus = .persisted
            } else {
                try removeCache()
                storageStatus = .notPersisted
            }
            cacheAccess = .writable
        } else if case .awaitingRead = cacheAccess {
            cacheAccess = .awaitingRead(nil)
        }
        calibration.cancel()
        profileGeneration += 1
        profile = .init()
    }

    /// Changes storage policy; disabling disk storage clears the owned cache by default.
    public func setPersistence(_ value: RoutingPersistence, clearExistingCache: Bool = true) throws {
        if value == .disk {
            if case .awaitingRead = cacheAccess {
                try? retryPendingCacheRead()
            } else {
                try? loadCache(restoring: nil)
            }
        } else if clearExistingCache {
            // Explicit deletion must retain unread pacing even after a prior, non-clearing detach.
            defer { if persistence == .memoryOnly { storageStatus = .memoryOnly } }
            try retryPendingCacheRead()
            try removeCache()
            cacheAccess = .writable
        }
        persistence = value
        calibration.cancel()
        profileGeneration += 1
        storageStatus = value == .memoryOnly ? .memoryOnly : .notPersisted
        if value == .disk { save() }
    }

    /// Invalidates model/workload calibration without ever persisting the identifier verbatim.
    public func updateCalibrationIdentifier(_ value: String?) {
        let next = value.map { RoutingFingerprint.make([$0]) }
        guard next != identity else { return }
        // The first Apple preflight can identify this workload before its cache becomes readable.
        // A subsequent identity change explicitly abandons the old workload's saved timings.
        if case let .awaitingRead(recovery) = cacheAccess {
            if identity == nil { recovery?.clearWorkloadHealth() }
            else { cacheAccess = .awaitingRead(nil) }
        }
        calibration.cancel()
        identity = next
        profileGeneration += 1
        profile = .init()
        save()
    }

    /// Deletes only this router's metadata file and preserves unrelated files in the cache directory.
    private func removeCache() throws {
        let result = file.withUnsafeFileSystemRepresentation { path -> (Int32, Int32) in
            guard let path else { return (-1, EINVAL) }
            let status = Darwin.unlink(path)
            return (status, errno)
        }
        if result.0 != 0 && result.1 != ENOENT { throw POSIXError(POSIXErrorCode(rawValue: result.1) ?? .EIO) }
    }

    /// Writes bounded metadata only; storage failure must never interrupt recording or inference.
    private func save() {
        guard persistence == .disk else { storageStatus = .memoryOnly; return }
        do {
            try retryPendingCacheRead()
            if case .preserved = cacheAccess { storageStatus = .preservedCache; return }
            try writeCache(profile: profile)
            storageStatus = .persisted
        } catch { storageStatus = .unavailable }
    }

    /// Atomically replaces the owned metadata, preserving the previous file on write failure.
    private func writeCache(profile: PerformanceProfile) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(Cache(version: 1, system: system, profile: profile, identity: identity,
            lastCloudUse: calibration.lastCloudUse, cloudRetryAfter: cloudRetryAfter, lastLocalLearning: lastLocalLearning))
        var staged = directory.appendingPathComponent(".latency-\(UUID().uuidString).tmp")
        #if os(iOS)
        try data.write(to: staged, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: staged, options: .withoutOverwriting)
        #endif
        defer { try? FileManager.default.removeItem(at: staged) }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try staged.setResourceValues(values)
        guard Darwin.rename(staged.path, file.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
