# ``AdaptiveModelRouting``

Route Apple Foundation Models through one product and one import, with explicit privacy policies and observable recovery.

## Overview

Keep one ``FoundationModelsRouter`` per stable workload. Use `.localOnly` when cloud is forbidden, `.cloudRequired` when a task needs cloud capabilities, and `.automatic` when either model's output is acceptable.

```swift
import AdaptiveModelRouting

// In an @MainActor app model on iOS/macOS 27+:
let router = FoundationModelsRouter(
    workload: "summaries",
    configuration: .init(customizing: .fastest, requestDeadline: .after(.seconds(30))),
    persistence: .memoryOnly
)
let summary = try await router.respond(to: transcript, policy: .localOnly)
```

Build with an iOS/macOS 27 SDK. Core APIs support iOS/macOS 26; the Apple adapter requires iOS/macOS 27. Provider qualification and a release tag remain separate from the offline validation in this repository.

## Topics

### Guides
- <doc:GettingStarted>
- <doc:AdaptiveSelection>
- <doc:PoliciesAndDeadlines>
- <doc:PreviewingRequests>
- <doc:ValidatingAnswers>
- <doc:CloudBudgets>
- <doc:StreamingResponses>
- <doc:CalibrationAndStorage>
- <doc:ValidationAndSample>

### Apple model integration
- ``FoundationModelsRouter``
- ``FoundationModelsAdapterError``

### Routing and customization
- ``AdaptiveRouter``
- ``RoutingConfiguration``
- ``RoutingFactors``
- ``RoutingConditions``
- ``RoutingCloudNetwork``
- ``RoutingResponseMode``
- ``RoutingCalibration``
- ``RoutingPolicy``
- ``RoutingWorkload``
- ``RoutingAvailability``
- ``RoutingCloudBudget``
- ``RoutingValidator``
- ``RoutingValidationEvidence``
- ``RoutingValidationError``
- ``InferenceExecutor``
- ``InferenceRoute``

### Streaming and request control
- ``RoutingStreamEvent``
- ``RoutingProviderStream``
- ``RoutingDeadline``
- ``RoutingRequestError``

### Explanations and calibration
- ``RoutingPreview``
- ``RoutingResult``
- ``RoutingResultStatus``
- ``RoutingDecision``
- ``RoutingAssessment``
- ``RoutingReason``
- ``RoutingEstimate``
- ``RoutingAttempt``
- ``PerformanceProfile``
- ``RoutingPersistence``
- ``RoutingStorageStatus``
