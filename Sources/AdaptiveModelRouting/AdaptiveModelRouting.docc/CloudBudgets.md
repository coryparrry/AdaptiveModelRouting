# Limit cloud calls across workloads

Share one allowance between routers when several features draw on the same pool of cloud calls. The budget and its routers are isolated to `@MainActor`. Run this example on the main actor, including the read of `remainingCalls`.

```swift
let budget = RoutingCloudBudget(maximumCalls: 20)
let notes = FoundationModelsRouter(workload: "notes", cloudBudget: budget)
let titles = FoundationModelsRouter(workload: "titles", cloudBudget: budget)
let result = try await notes.respondDetailed(to: "Summarize the public schedule.")
print(result.route as Any, budget.remainingCalls)

let plan = try await titles.preview(for: "Suggest a title for the public schedule.")
print(plan.firstRoute as Any, plan.remainingCloudCalls as Any)
```

An empty allowance makes cloud unavailable. Automatic requests can still run locally if the model is ready and the input fits. Cloud-required requests never downgrade to local. A detailed cloud-required request with an empty budget reports an unavailable result with no attempts. An exhausted budget during fallback preserves the original error. Standalone cloud measurement throws ``RoutingCloudBudget/Exhausted``.

## What counts

- Each cloud provider invocation costs one slot, including failed, cancelled, empty and timed-out calls. A whole stream counts once. Previews, token counting and local attempts are free.
- By default a budget disables optional cloud calibration. To allow up to two of the 20 slots for it, pass `maximumCalibrationCalls: 2`. A promoted calibration attempt still counts just once. Optional on-device calibration can still run.
- The router checks the allowance again at dispatch. A preview or an earlier availability check does not reserve a slot.
- The count covers routers using this instance in this process. SDK retries, calls outside the router, token volume, currency, account quotas and other processes need separate controls.

## Choose a lifetime

Retain the budget as long as the allowance applies. For a session allowance, create it at sign-in and share it with every workload. Call `budget.reset()` to explicitly open a new allowance. Already dispatched calls belong to the previous allowance. Resetting learned timings never replenishes the allowance. A new process starts with a new budget.

Use `.localOnly` when a prompt must stay on the device, even if slots are available.
