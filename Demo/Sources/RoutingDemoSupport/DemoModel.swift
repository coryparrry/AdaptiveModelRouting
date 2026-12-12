import Foundation
import Observation
import AdaptiveModelRouting

/// Selects fixture providers by default so launching the sample never consumes model quota.
public enum DemoMode: String, CaseIterable, Identifiable, Sendable {
    case simulated = "Simulated"
    case apple = "Apple models"
    public var id: String { rawValue }
}

/// Exposes the package's three hard routing policies in app-facing language.
public enum DemoPolicy: String, CaseIterable, Identifiable, Sendable {
    case local = "Local only"
    case automatic = "Automatic"
    case cloud = "Cloud required"
    public var id: String { rawValue }
    /// Names the cloud destination explicitly when using the Apple adapter.
    public func label(in mode: DemoMode) -> String {
        self == .cloud && mode == .apple ? "PCC required" : rawValue
    }

    /// Maps app labels to the actual package constraint.
    var value: RoutingPolicy {
        switch self {
        case .local: .localOnly
        case .automatic: .automatic
        case .cloud: .cloudRequired
        }
    }
}

/// Lets the sample select presets without duplicating their tuning values.
public enum DemoPreset: String, CaseIterable, Identifiable, Sendable {
    case fastest = "Fastest"
    case adaptive = "Adaptive"
    case balanced = "Balanced"
    case quality = "Quality first"
    case latency = "Latency first"
    public var id: String { rawValue }
    /// Uses the package's validated default configuration for each choice.
    var value: RoutingConfiguration {
        switch self {
        case .fastest: .fastest
        case .adaptive: .adaptive
        case .balanced: .balanced
        case .quality: .qualityFirst
        case .latency: .latencyFirst
        }
    }
}

/// Supplies coarse fixture paths without inspecting or changing the Mac's network.
public enum DemoConnection: String, CaseIterable, Identifiable, Sendable {
    case wifi = "Wi-Fi"
    case hotspot = "Personal hotspot"
    case lowData = "Low Data Mode"
    case offline = "Offline"
    public var id: String { rawValue }

    /// Exercises cost, data restrictions and offline behavior separately.
    var path: PerformanceProfile.Connection {
        switch self {
        case .wifi: .init(kind: .wifi)
        case .hotspot: .init(kind: .wifi, expensive: true)
        case .lowData: .init(kind: .wifi, constrained: true)
        case .offline: .init(kind: .offline)
        }
    }
}

/// Injects cloud behavior in simulated mode for deterministic recovery, partial-output and deadline demonstrations.
public enum DemoFault: String, CaseIterable, Identifiable, Sendable {
    case none = "None"
    case beforeOutput = "Fail before output"
    case afterOutput = "Fail after partial output"
    case stall = "Stall until deadline"
    public var id: String { rawValue }
}

/// Identifies an attempt row for its lifetime rather than regenerating identity during rendering.
public struct DemoAttempt: Identifiable, Sendable {
    public let id = UUID()
    public let route: String
    public let outcome: String
    public let duration: String
    public let firstUpdate: String?
}

/// Keeps disk opt-in independent for simulated and Apple workloads.
private struct DemoStoragePreferences: Codable {
    var simulated = false
    var apple = false

    /// Reads and updates the explicit choice for exactly one provider mode.
    subscript(mode: DemoMode) -> Bool {
        get { mode == .simulated ? simulated : apple }
        set {
            switch mode {
            case .simulated: simulated = newValue
            case .apple: apple = newValue
            }
        }
    }
}

/// Keeps a provider's adapter and its calibration state together.
@MainActor
enum DemoRoutingOwner {
    case simulated(AdaptiveRouter)
    case apple(FoundationModelsRouter)

    /// Provides the same storage and calibration controls for either provider.
    var router: AdaptiveRouter {
        switch self {
        case .simulated(let router): router
        case .apple(let adapter): adapter.router
        }
    }

    /// Creates a fixture workload with the same storage controls as the native demo.
    static func fixture(cacheRoot: URL, configuration: RoutingConfiguration, persistence: RoutingPersistence) -> Self {
        .simulated(AdaptiveRouter(directory: cacheRoot, monitorConnection: false,
            configuration: configuration, persistence: persistence, calibrationIdentifier: "simulated-v1"))
    }
}

/// Owns the sample's routing flow and guards observable state against late cancelled-task completion.
@MainActor
@Observable
public final class DemoModel {
    public var prompt = "Summarize the trade-offs between local and cloud models." {
        // Canonically equivalent strings can still have different token counts.
        didSet { if !prompt.utf8.elementsEqual(oldValue.utf8) { invalidatePreview() } }
    }
    public var mode: DemoMode = .simulated {
        willSet { if mode != newValue { leaveMode() } }
        didSet { if mode != oldValue { enterMode() } }
    }
    public var policy: DemoPolicy = .local {
        didSet { if policy != oldValue { invalidatePreview() } }
    }
    public var preset: DemoPreset = .fastest {
        didSet {
            guard preset != oldValue else { return }
            cancel()
            activeRouter.applySelectionPreset(preset.value)
        }
    }
    public var simulatedConnection: DemoConnection = .wifi {
        didSet {
            guard simulatedConnection != oldValue else { return }
            if mode == .simulated { cancel() }
            simulatedOwner.router.updateConnection(simulatedConnection.path)
        }
    }
    public var fault: DemoFault = .none {
        didSet { if fault != oldValue { invalidatePreview() } }
    }
    public var deadlineSeconds = 5.0 {
        didSet { if deadlineSeconds != oldValue { invalidatePreview() } }
    }
    public var persistCalibration: Bool { storagePreferences[mode] }
    public private(set) var output = ""
    public private(set) var status = "Ready"
    public private(set) var isRunning = false
    public private(set) var routePreview: DemoRoutePreview?
    public private(set) var previewError: String?
    public var isPreviewing: Bool { previewTask != nil }
    public var canStart: Bool {
        !isRunning && !isPreviewing && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    public var canCancel: Bool { isRunning || isPreviewing || calibrationTask != nil }
    public private(set) var errorMessage: String?
    public private(set) var selectionReason = "No request yet"
    public private(set) var attempts: [DemoAttempt] = []
    public private(set) var sampleCount = 0
    public private(set) var storageLabel = "In memory"
    private var previewTask: Task<Void, Never>?
    private var calibrationTask: Task<Void, Never>?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var visibleWindows = Set<UUID>()
    @ObservationIgnored private let cacheRoot: URL
    @ObservationIgnored private let makeAppleOwner: (URL, RoutingConfiguration, RoutingPersistence) -> DemoRoutingOwner
    private var storagePreferences = DemoStoragePreferences()
    @ObservationIgnored private lazy var simulatedOwner = makeOwner(for: .simulated)
    @ObservationIgnored private lazy var appleOwner = makeOwner(for: .apple)
    private var owner: DemoRoutingOwner {
        switch mode {
        case .simulated: simulatedOwner
        case .apple: appleOwner
        }
    }
    var activeRouter: AdaptiveRouter { owner.router }

    /// Starts with fixture routing and restores only the user's explicit calibration-storage preference.
    public convenience init(cacheRoot: URL = URL.applicationSupportDirectory.appendingPathComponent("AdaptiveModelRoutingDemo")) {
        self.init(cacheRoot: cacheRoot) { directory, configuration, persistence in
            .apple(FoundationModelsRouter(workload: "demo", instructions: "Answer clearly and concisely.",
                configuration: configuration, options: .init(maximumResponseTokens: 256),
                cacheRoot: directory, persistence: persistence))
        }
    }

    /// Allows demo tests to exercise both modes without initializing an Apple model.
    init(cacheRoot: URL, makeAppleOwner: @escaping (URL, RoutingConfiguration, RoutingPersistence) -> DemoRoutingOwner) {
        self.cacheRoot = cacheRoot
        self.makeAppleOwner = makeAppleOwner
        // A legacy global Boolean cannot establish permission for either individual mode.
        if let data = try? Data(contentsOf: cacheRoot.appendingPathComponent("storage-preference.json")),
           let preferences = try? JSONDecoder().decode(DemoStoragePreferences.self, from: data) {
            storagePreferences = preferences
        }
        refreshProfile()
    }

    private var request: DemoRequest {
        DemoRequest(owner: owner, prompt: prompt, policy: policy.value,
            deadline: .after(.seconds(max(0.001, deadlineSeconds))))
    }

    /// Inspects admission without generating a response or disturbing the previous request.
    public func previewRoute() {
        guard canStart else { return }
        invalidatePreview()
        let request = request
        previewTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            do {
                let plan = try await request.preview()
                guard !Task.isCancelled, let self else { return }
                self.routePreview = DemoRoutePreview(plan, mode: self.mode)
            } catch {
                guard !Task.isCancelled else { return }
                self?.previewError = error.localizedDescription
            }
            self?.previewTask = nil
        }
    }

    /// Retires the snapshot and any in-flight preflight before a different request can appear.
    private func invalidatePreview() {
        previewTask?.cancel()
        previewTask = nil
        routePreview = nil
        previewError = nil
    }

    /// Runs one streaming request; a generation token prevents an old task from overwriting a later run.
    public func start() {
        guard canStart else { return }
        generation += 1
        let token = generation
        let request = request
        let fault = fault
        clearDisplayedRequest()
        status = "Generating…"
        isRunning = true
        let observer: (RoutingAttempt) -> Void = { [weak self] attempt in
            guard let self, self.generation == token else { return }
            self.attempts.append(.init(route: self.mode.routeName(attempt.route), outcome: attempt.outcome.rawValue,
                duration: String(format: "%.3f s", attempt.seconds),
                firstUpdate: attempt.firstUpdateSeconds.map { String(format: "%.3f s", $0) }))
        }
        task = Task { @MainActor [weak self] in
            guard let self, self.generation == token, !Task.isCancelled else { return }
            defer {
                if self.generation == token {
                    self.isRunning = false
                    self.task = nil
                    self.refreshProfile()
                    self.observeRemainingCalibration()
                }
            }
            do {
                let stream: AsyncThrowingStream<RoutingStreamEvent<String>, any Error>
                switch request.owner {
                case .apple(let apple):
                    stream = apple.stream(to: request.prompt, policy: request.policy, deadline: request.deadline,
                        onAttempt: observer)
                case .simulated(let core):
                    stream = core.stream(inputTokens: request.fixtureTokens, localContextCapacity: request.fixtureCapacity,
                        policy: request.policy, workload: request.fixtureWorkload, deadline: request.deadline, onAttempt: observer,
                        cloud: { self.fixtureStream(route: .cloud, fault: fault) },
                        onDevice: { self.fixtureStream(route: .onDevice, fault: .none) })
                }
                for try await event in stream {
                    guard self.generation == token else { break }
                    switch event {
                    case .selected(let decision): self.selectionReason = self.mode.reasonName(decision.reason)
                    case .update(let text, _): self.output = text
                    case .completed(let result):
                        self.output = result.value ?? self.output
                        self.selectionReason = self.mode.reasonName(result.decision.reason)
                        switch result.status {
                        case .completed:
                            self.status = result.route == .onDevice ? "Completed on device" : self.mode.cloudCompletion
                        case .requiresChunking: self.status = "Split the input into smaller parts"
                        case .unavailable: self.status = "No permitted model is available"
                        }
                    }
                }
                try Task.checkCancellation()
            } catch is CancellationError {
                if self.generation == token { self.status = "Cancelled" }
            } catch {
                if self.generation == token {
                    self.status = self.output.isEmpty ? "Request failed" : "Stopped after partial output"
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    /// Registers one visible view sharing this demo session.
    public func windowAppeared(_ id: UUID) { visibleWindows.insert(id) }

    /// Stops foreground and calibration work once the last view leaves the shared session.
    public func windowDisappeared(_ id: UUID) {
        guard visibleWindows.remove(id) != nil, visibleWindows.isEmpty else { return }
        cancel()
    }

    /// Cancels preflight, generation and calibration while preserving displayed output.
    public func cancel() {
        invalidatePreview()
        calibrationTask?.cancel()
        calibrationTask = nil
        activeRouter.cancelCalibration()
        refreshProfile()
        guard isRunning else { return }
        generation += 1
        task?.cancel()
        task = nil
        isRunning = false
        status = "Cancelled"
    }

    /// Supports deterministic model-level smoke tests without opening a window or invoking Apple models.
    public func waitUntilFinished() async {
        await previewTask?.value
        await task?.value
    }

    /// Resets only the selected demo mode's calibration and reports filesystem failures.
    public func resetProfile() {
        guard !isRunning else { return }
        invalidatePreview()
        do { try activeRouter.resetProfile(); status = "Calibration reset"; errorMessage = nil }
        catch { errorMessage = error.localizedDescription }
        refreshProfile()
    }

    /// Applies an explicit storage choice to the selected workload and clears its file when disabling disk.
    public func setPersistence(_ enabled: Bool) {
        guard !isRunning else { return }
        invalidatePreview()
        do {
            var updated = storagePreferences
            updated[mode] = enabled
            try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(updated)
            try data.write(to: cacheRoot.appendingPathComponent("storage-preference.json"), options: .atomic)
            storagePreferences = updated
            try activeRouter.setPersistence(enabled ? .disk : .memoryOnly)
            errorMessage = nil
        } catch {
            // Honor an opt-out for this session even if preference persistence or file removal failed.
            if !enabled {
                storagePreferences[mode] = false
                try? activeRouter.setPersistence(.memoryOnly, clearExistingCache: false)
            }
            errorMessage = error.localizedDescription
        }
        refreshProfile()
    }

    /// Stops the outgoing mode's work and disk writes while keeping its in-memory state.
    private func leaveMode() {
        cancel()
        if activeRouter.persistence == .disk {
            try? activeRouter.setPersistence(.memoryOnly, clearExistingCache: false)
        }
    }

    /// Applies the current preset and resumes the returning mode's opted-in disk cache.
    private func enterMode() {
        clearDisplayedRequest()
        status = "Ready"
        activeRouter.applySelectionPreset(preset.value)
        if persistCalibration && activeRouter.persistence == .memoryOnly {
            do { try activeRouter.setPersistence(.disk) }
            catch { errorMessage = error.localizedDescription }
        }
        refreshProfile()
    }

    /// Clears the previous response and its diagnostics before the next provider or request is shown.
    private func clearDisplayedRequest() {
        invalidatePreview()
        output = ""
        attempts = []
        errorMessage = nil
        selectionReason = "No request yet"
    }

    /// Opens a workload on first use with its own persisted storage choice.
    private func makeOwner(for mode: DemoMode) -> DemoRoutingOwner {
        let configuration = preset.value
        let persistence: RoutingPersistence = storagePreferences[mode] ? .disk : .memoryOnly
        switch mode {
        case .apple:
            return makeAppleOwner(cacheRoot.appendingPathComponent("apple"), configuration, persistence)
        case .simulated:
            let fixture = DemoRoutingOwner.fixture(cacheRoot: cacheRoot.appendingPathComponent("simulated"),
                configuration: configuration, persistence: persistence)
            fixture.router.updateConnection(simulatedConnection.path)
            return fixture
        }
    }

    /// Keeps Cancel available until the optional inference finishes, then displays its timing.
    private func observeRemainingCalibration() {
        calibrationTask?.cancel()
        let router = activeRouter
        guard router.isCalibrating else { calibrationTask = nil; return }
        calibrationTask = Task { @MainActor [weak self] in
            await router.waitForCalibration()
            guard !Task.isCancelled, let self else { return }
            self.refreshProfile()
            self.calibrationTask = nil
        }
    }

    /// Updates presentation fields after controls or requests change calibration.
    private func refreshProfile() {
        sampleCount = activeRouter.profile.samples.count
        switch activeRouter.storageStatus {
        case .memoryOnly: storageLabel = "In memory"
        case .notPersisted: storageLabel = "Not saved yet"
        case .persisted: storageLabel = "Saved"
        case .unavailable: storageLabel = "Storage unavailable"
        case .preservedCache: storageLabel = "Existing cache preserved"
        }
    }

    /// Simulates cumulative model snapshots; fixture failures apply only to the cloud lane.
    private func fixtureStream(route: InferenceRoute, fault: DemoFault) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let producer = Task { @MainActor in
                do {
                    if fault == .beforeOutput { throw URLError(.timedOut) }
                    if fault == .stall { try await Task.sleep(for: .seconds(120)) }
                    let words = "Simulated \(route == .onDevice ? "local" : "cloud") reply: cumulative snapshots let your app show progress while the router measures performance.".split(separator: " ")
                    var text = ""
                    for (index, word) in words.enumerated() {
                        try await Task.sleep(for: .milliseconds(route == .onDevice ? 12 : 40))
                        text += (text.isEmpty ? "" : " ") + word
                        if case .terminated = continuation.yield(text) { throw CancellationError() }
                        if fault == .afterOutput && index == 2 { throw URLError(.timedOut) }
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in producer.cancel() }
        }
    }
}
