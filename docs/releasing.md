# Release AdaptiveModelRouting

Release Me uses Release Please to prepare a version and changelog PR from Conventional Commits on `main`.

## Prepare the release

1. In the repository's Actions settings, enable **Allow GitHub Actions to create and approve pull requests** so Release Please can open the PR. The workflow only creates or updates it. A maintainer uses **Approve workflows to run** on the bot PR if GitHub holds its checks for approval.
2. Review the generated version, changelog, and migration notes. Wait for Swift validation on the PR. **Merging the release PR authorizes public publication.**
3. Follow **Release Me** on `main`. When Release Please creates a draft, the same run stages its exact tag and target commit, publishes after staging succeeds, then verifies the public package. Ordinary pushes with no new draft skip publication. An outstanding draft blocks the next release proposal.

Staging runs the Xcode 27 suite on the exact draft commit. It covers Debug and Release tests, demo model tests, the offline routing walkthrough, iOS cross-compilation, DocC, and documentation-comment coverage. The SwiftPM smoke test builds the single-import consumer pinned to the proposed version from a temporary Git repository and confirms the resolved commit.

GitHub runners need the Apple SDK to compile the adapter. All executable test flows, including demo tests that switch to Apple mode, use fixtures for inference. The consumer is compile-only. Hosted jobs require zero live Apple Intelligence or PCC calls and no Apple signing credentials.

## Publish and verify

The repository owner controls public visibility. Before making it public, review the source and history, PRs, and Actions logs that will become visible. The publish workflow requires the repository to be public.

The workflow rechecks the draft and remote tag, and publishes the draft. Publication creates the stable Git tag that Xcode and SwiftPM use. The verification job independently resolves and builds that version from the public GitHub URL and compares the resolved commit to the staged commit.

## Recover a stalled release

If a draft already exists, rerunning Release Me may skip publication. Run **Stage or publish Swift package** from `main` with the draft's tag and full target SHA. Leave **Publish** unchecked for a rehearsal or select it to stage, publish and verify. Both entry points run the same checks.

If staging fails and the fix changes the source, merge the fix through the required checks on `main`. Confirm the release is still a draft and the version has no Git tag. Update the draft through the [GitHub Releases API](https://docs.github.com/en/rest/releases/releases#update-a-release). Send both the intended `tag_name` and the full fix commit SHA as `target_commitish`. GitHub can replace an omitted tag name with an `untagged-…` placeholder.

Confirm the updated release is still a draft with the intended tag name and target SHA, and that the Git tag is still absent. Review the draft notes and run staging with the new SHA. The manifest at the selected commit and on `main` must match the draft version.

A conflicting or orphaned tag stops the workflow for inspection. If publication succeeds and verification fails, rerun with the same tag and SHA to verify again. Published tags are immutable by convention. Release a newer version to correct a package defect.

After the first public release and a successful anonymous SwiftPM smoke test, submit the repository URL to the [Swift Package Index](https://swiftpackageindex.com/add-a-package) once. Subsequent versions use the same GitHub release flow.

## Qualify live Apple inference separately

On a supported Mac, run `swift run -c release --package-path Demo RoutingLocalCheck`. Record the commit, OS, preflight counts and outcome. The check uses a synthetic receipt, validates a complete response and checks the structured stream’s first-update and completion times. It runs locally with a zero-call cloud allowance. Ordinary CI only compiles the executable.

Record live checks against the release SHA. On a supported Mac or physical iPhone with Apple Intelligence ready, a `.localOnly` generation and stream exercise the on-device path. Live PCC requires explicit opt-in, an entitled and signed consuming app, and a connection. Use synthetic prompts and record the requests made and their outcomes. Report any checks that were skipped or unavailable separately from hosted CI.
