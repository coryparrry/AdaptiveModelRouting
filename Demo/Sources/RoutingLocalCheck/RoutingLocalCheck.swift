import AdaptiveModelRouting
import Foundation
import FoundationModels

/// A fixed extraction task makes the two response formats directly comparable.
@Generable
struct Receipt {
    var itemCount: Int
    var totalPence: Int
}

/// Allows the native structured snapshots to cross the asynchronous stream boundary.
extension Receipt.PartiallyGenerated: Sendable {}

/// Runs only when explicitly invoked. Ordinary tests and the offline walkthrough use fixtures.
@main
@MainActor
struct RoutingLocalCheck {
    /// Reports a failed qualification separately from errors thrown by the provider.
    private struct CheckFailure: LocalizedError {
        let errorDescription: String?

        /// Describes the condition that prevented verification without logging generated text.
        init(_ message: String) { errorDescription = message }
    }

    /// Exits with a nonzero status on unavailable devices, provider errors or failed assertions.
    static func main() async {
        do { try await check() }
        catch {
            print("Local check failed. \(error.localizedDescription)")
            exit(1)
        }
    }

    /// Verifies local admission, structured validation, streaming diagnostics and the cloud allowance.
    private static func check() async throws {
        let budget = RoutingCloudBudget(maximumCalls: 0)
        let router = FoundationModelsRouter(workload: "synthetic-receipt",
            instructions: "Extract the exact number of items and total amount in pence from a receipt.",
            configuration: .init(customizing: .adaptive, calibration: .singleProvider),
            options: .init(maximumResponseTokens: 128), persistence: .memoryOnly, cloudBudget: budget)
            .expectingResponseTokens(32)
        let prompt = "Receipt: tea and toast. Item count: 2. Total: 450 pence."
        let preview = try await router.preview(for: prompt, generating: Receipt.self,
            policy: .localOnly, responseMode: .streaming)
        guard preview.firstRoute == .onDevice else {
            throw CheckFailure("Local generation is unavailable. Check Apple Intelligence readiness.")
        }
        guard let count = preview.localInputTokens, let limit = preview.localInputLimit, count > 0, count <= limit,
              preview.calibrationRoute == nil, preview.fallbackRoute == nil else {
            throw CheckFailure("The preflight did not produce a usable local-only plan.")
        }
        print("Local preflight · \(count) input tokens · \(limit) usable tokens")
        let rule = RoutingValidator<Receipt>(id: "receipt-v1") { $0.itemCount == 2 && $0.totalPence == 450 }
        let answer = try await router.respondDetailed(to: prompt, generating: Receipt.self,
            policy: .localOnly, validator: rule)
        guard answer.route == .onDevice, answer.attempts.count == 1,
              answer.attempts.first?.firstUpdateSeconds == nil, answer.value != nil else {
            throw CheckFailure("Expected one validated local answer.")
        }
        print("Validated the complete receipt on device")
        var updates = 0
        var completed = false
        for try await event in router.stream(to: prompt, generating: Receipt.self, policy: .localOnly) {
            switch event {
            case .selected(let decision):
                guard decision == preview.decision else { throw CheckFailure("Stream selection changed.") }
            case .update(_, let route):
                guard route == .onDevice else { throw CheckFailure("Unexpected stream provider.") }
                updates += 1
            case .completed(let result):
                guard result.value?.itemCount == 2, result.value?.totalPence == 450 else {
                    throw CheckFailure("The streamed fields did not match the synthetic receipt.")
                }
                guard result.route == .onDevice, result.decision == preview.decision, result.attempts.count == 1,
                      let timing = result.attempts.first, let first = timing.firstUpdateSeconds,
                      first >= 0, first <= timing.seconds, router.profile.samples.last?.firstUpdateSeconds == first else {
                    throw CheckFailure("The stream did not report a valid first update and completion.")
                }
                print(String(format: "Stream · %d updates · first %.3f s · total %.3f s", updates, first, timing.seconds))
                completed = true
            }
        }
        guard completed, updates > 0, router.profile.samples.count == 2,
              router.profile.samples.allSatisfy({ $0.workload == .init(expectedOutputTokens: 32, maximumResponseTokens: 128) }),
              router.profile.samples.compactMap(\.firstUpdateSeconds).count == 1,
              budget.usedCalls == 0, !router.isCalibrating else {
            throw CheckFailure("Expected two successful timings, one stream and zero cloud calls.")
        }
        print("Verified two local operations and zero cloud calls")
    }
}
