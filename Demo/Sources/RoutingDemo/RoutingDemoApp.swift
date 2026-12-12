import SwiftUI
import RoutingDemoSupport

/// Runs a native sample whose default mode uses only deterministic simulated providers.
@main
@MainActor
struct RoutingDemoApp: App {
    @State private var model = DemoModel()

    var body: some Scene {
        WindowGroup("Adaptive Model Routing") { RoutingDemoView(model: model) }
            .defaultSize(width: 860, height: 780)
    }
}

/// Keeps the basic prompt/run/response flow visible and places developer controls behind Advanced.
@MainActor
struct RoutingDemoView: View {
    @Bindable var model: DemoModel
    @State private var advanced = false
    @State private var windowID = UUID()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Adaptive Model Routing").font(.largeTitle.bold())
                    Text("Compare on-device inference with Apple Private Cloud Compute (PCC).").foregroundStyle(.secondary)
                }
                request
                response
                DisclosureGroup("Advanced", isExpanded: $advanced) { advancedControls.padding(.top, 12) }
            }
            .padding(24)
            .frame(maxWidth: 1_000, alignment: .leading)
        }
        .frame(minWidth: 600, minHeight: 640)
        .onAppear { model.windowAppeared(windowID) }
        .onDisappear { model.windowDisappeared(windowID) }
    }

    private var request: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Picker("Providers", selection: $model.mode) {
                        ForEach(DemoMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("provider-mode")
                    Picker("Policy", selection: $model.policy) {
                        ForEach(DemoPolicy.allCases) { Text($0.label(in: model.mode)).tag($0) }
                    }
                    .frame(width: 240)
                    .accessibilityIdentifier("routing-policy")
                }
                .disabled(model.isRunning)
                Text(providerNotice)
                    .font(.callout).foregroundStyle(.secondary)
                TextEditor(text: $model.prompt)
                    .frame(height: 105)
                    .padding(6)
                    .border(Color.secondary.opacity(0.25))
                    .accessibilityLabel("Prompt")
                    .accessibilityIdentifier("prompt")
                    .disabled(model.isRunning)
                HStack(spacing: 12) {
                    Button("Run") { model.start() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(!model.canStart)
                        .accessibilityIdentifier("run")
                    Button("Preview") { model.previewRoute() }
                        .keyboardShortcut(.return, modifiers: [.command, .shift])
                        .disabled(!model.canStart)
                        .accessibilityIdentifier("preview")
                    Button("Cancel") { model.cancel() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(!model.canCancel)
                        .accessibilityIdentifier("cancel")
                    if model.isRunning || model.isPreviewing {
                        ProgressView().controlSize(.small)
                            .accessibilityLabel(model.isPreviewing ? "Checking route" : "Generating")
                    }
                    Spacer()
                    Text(model.isPreviewing ? "Checking route…" : model.status)
                        .font(.callout).foregroundStyle(.secondary).accessibilityIdentifier("request-status")
                }
                if let preview = model.routePreview {
                    RoutePreviewView(preview: preview)
                } else if let error = model.previewError {
                    Label("Preview failed. " + error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).accessibilityIdentifier("preview-error")
                }
            }
            .padding(8)
        } label: { Text("Request").font(.headline) }
    }

    private var providerNotice: String {
        guard model.mode == .apple else { return "Simulated providers make no model requests." }
        switch model.policy {
        case .local: return "This prompt stays on your device. Apple Intelligence must be ready."
        case .automatic: return "Automatic may send the same prompt to both the on-device model and PCC. PCC requires approved access."
        case .cloud: return "This prompt will use PCC only. The app needs approved PCC access and signing."
        }
    }

    private var response: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                if let message = model.errorMessage {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).accessibilityIdentifier("request-error")
                }
                Text(model.output.isEmpty ? "Run a request to see its response." : model.output)
                    .foregroundStyle(model.output.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
                    .accessibilityIdentifier("response")
            }
            .padding(8)
        } label: { Text("Response").font(.headline) }
    }

    private var simulationHint: String {
        if model.simulatedConnection == .offline {
            return "Offline favours the device in Automatic. The cloud fixture can still answer without a network."
        }
        return model.preset == .adaptive
            ? "Choose Automatic and try a personal hotspot to see the device take priority."
            : "Choose Automatic to try fallback. Reset calibration to clear previous failure backoff."
    }

    private var advancedControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Picker("Preset", selection: $model.preset) {
                    ForEach(DemoPreset.allCases) { Text($0.rawValue).tag($0) }
                }
                Stepper("Deadline: \(Int(model.deadlineSeconds)) s", value: $model.deadlineSeconds, in: 1...120, step: 1)
                    .frame(width: 210)
                    .accessibilityIdentifier("request-deadline")
            }
            .disabled(model.isRunning)
            if model.mode == .simulated {
                Picker("Simulated connection", selection: $model.simulatedConnection) {
                    ForEach(DemoConnection.allCases) { Text($0.rawValue).tag($0) }
                }
                .disabled(model.isRunning)
                .accessibilityIdentifier("simulated-connection")
                Picker("Simulated cloud fault", selection: $model.fault) {
                    ForEach(DemoFault.allCases) { Text($0.rawValue).tag($0) }
                }
                .disabled(model.isRunning || model.policy == .local)
                .accessibilityIdentifier("simulated-fault")
                Text(simulationHint)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            LabeledContent("Selection", value: model.selectionReason)
            LabeledContent("Stored timings", value: "\(model.sampleCount)")
            LabeledContent("Storage", value: model.storageLabel)
            Toggle("Save calibration for this demo mode", isOn: Binding(
                get: { model.persistCalibration }, set: { model.setPersistence($0) }))
                .disabled(model.isRunning)
            Button("Reset selected profile") { model.resetProfile() }
                .disabled(model.isRunning).accessibilityIdentifier("reset-profile")
            if !model.attempts.isEmpty {
                Divider()
                ForEach(model.attempts) { attempt in
                    HStack {
                        Text(attempt.route).frame(width: 95, alignment: .leading)
                        Text(attempt.outcome).foregroundStyle(.secondary)
                        Spacer()
                        if let first = attempt.firstUpdate {
                            Text("First \(first) · Total \(attempt.duration)").monospacedDigit()
                        } else {
                            Text(attempt.duration).monospacedDigit()
                        }
                    }
                }
            }
        }
    }
}

/// Shows each role separately when optional calibration may double as recovery.
private struct RoutePreviewView: View {
    let preview: DemoRoutePreview

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            HStack {
                Text("Route preview").font(.headline)
                Spacer()
                Text("The route can change when you run.").foregroundStyle(.secondary)
            }
            if let first = preview.first {
                HStack(alignment: .top) {
                    role("First choice", first)
                    role("Possible fallback", preview.fallback)
                    role("Calibration", preview.calibration)
                }
                .padding(.vertical, 4)
            }
            Text(preview.reason)
            if let context = preview.context {
                Text(context).foregroundStyle(.secondary)
            }
            if let fallback = preview.fallback, fallback == preview.calibration {
                Text("Fallback can reuse the calibration call.").foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("route-preview")
    }

    /// Pairs each provider with its role, including when two roles share a call.
    private func role(_ label: String, _ route: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).foregroundStyle(.secondary)
            Text(route ?? "None").fontWeight(.medium)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
