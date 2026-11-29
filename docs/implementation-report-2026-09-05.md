# OpenHealth implementation report — 2026-09-05

**Executor:** Grok Build  
**Plan:** `docs/plans/2026-09-05-personal-install-reliability.md` (preserved; not rewritten)  
**Scope completed:** A–E (targeted evolution), plus a focused cancellation-lifecycle corrective pass. Explicitly deferred roadmap items were not implemented.  
**Commits / pushes:** none.

This report records **actual commands and results** from this host. Do not treat Core tests or `swiftc -parse` as simulator, device, or HealthKit runtime verification.

## Host evidence

```text
$ xcode-select -p
/Library/Developer/CommandLineTools

$ xcodebuild -version
xcode-select: error: tool 'xcodebuild' requires Xcode, but active developer directory
'/Library/Developer/CommandLineTools' is a command line tools instance

$ swift --version
swift-driver version: 1.168.6 Apple Swift version 6.4 (swiftlang-6.4.0.33.1 clang-2100.3.33.1)
Target: arm64-apple-macosx27.0.0

$ xcrun --sdk iphonesimulator --show-sdk-path
iphonesimulator SDK: UNAVAILABLE
```

iOS runtime tests, unsigned simulator builds, physical Personal Team install, VoiceOver, Dynamic Type, and light/dark screenshots remain **pending**. The app is **not production-ready**.

## Architecture retained

SwiftUI → injected coordinators → Foundation Core protocols → platform adapters.

- `AppContainer` remains the only live composition root.
- JSON schema v1, CSV/GPX formats, secret staging, privacy-correct read-access wording, and route opt-in are unchanged.
- Full and personal variants share `PRODUCT_BUNDLE_IDENTIFIER = com.shersingh7.openhealth` in the shared project.
- No server, analytics, AI health analysis, or third-party runtime dependency.
- Synthetic fixtures only. No personal Health data was read. No real uploads, signing/account changes, Xcode install, provisioning, commits, or pushes.

## Product choice: automation run ownership

**Busy rejection.** Saved, draft, and due-batch public entry points acquire `AutomationExecutionGate`. A second public run is rejected (`CoordinatorError.busy` / `DueRunResult.skippedBusy`). The due loop calls internal `executeOwned` so it cannot deadlock by re-entering the public gate. Expiration cancels the owned token id so a stale background expiry cannot cancel a later run. Competing callers never replace `activeExportTask`.

---

## Phase A — Personal Team build and UX

### A1. Signing-variant gate

Created `Scripts/validate_signing_variants.py`.

**Before A2 (expected FAIL):**

```text
$ python3 Scripts/validate_signing_variants.py
validate_signing_variants: FAILED
  - missing Resources/OpenHealthPersonal.entitlements
  - project configuration list missing PersonalDebug
  - target configuration list missing PersonalDebug
  - project configuration list missing PersonalRelease
  - target configuration list missing PersonalRelease
  - PersonalDebug CODE_SIGN_ENTITLEMENTS must be Resources/OpenHealthPersonal.entitlements, got None
  - PersonalRelease CODE_SIGN_ENTITLEMENTS must be Resources/OpenHealthPersonal.entitlements, got None
  - PersonalDebug must set SWIFT_ACTIVE_COMPILATION_CONDITIONS including OPENHEALTH_PERSONAL
  - PersonalRelease must set SWIFT_ACTIVE_COMPILATION_CONDITIONS including OPENHEALTH_PERSONAL
  - missing OpenHealth.xcodeproj/xcshareddata/xcschemes/OpenHealthPersonal.xcscheme
```

**After A2:**

```text
$ python3 Scripts/validate_signing_variants.py
validate_signing_variants: OK
```

### A2. Personal configurations

- `Resources/OpenHealthPersonal.entitlements` — HealthKit true, no iCloud/ubiquity keys. HealthKit was **not** removed.
- `OpenHealthPersonal.xcscheme` — Launch/Test/Analyze = PersonalDebug; Profile/Archive = PersonalRelease.
- `PersonalDebug` / `PersonalRelease` at project and target, matching Debug/Release except entitlements and `OPENHEALTH_PERSONAL`.
- Existing `OpenHealth` scheme and full entitlements (container `iCloud.com.shersingh7.openhealth`) preserved.
- No hardcoded `DEVELOPMENT_TEAM`.

### A3. Injected capabilities

- `Core/Models/BuildCapabilities.swift` — compile-time / composition-root policy, not account detection.
- Personal: Local Files + REST selectable; automatic app-managed iCloud unavailable with an actionable explanation. Existing iCloud destinations are not silently converted to Local Files. iCloud-only execution fails before fetch.
- Full: existing iCloud behavior preserved.
- UI: Personal Team banner (Home, Export, Settings), seven-day issuance guidance (no fabricated countdown), ShareLink footer explaining Save to Files.

### A4. Installation docs

- `docs/install-on-iphone.md` with cited Apple account/capability pages and the verified free-vs-paid table (HealthKit and Background modes: yes for free; iCloud documents/CloudKit/key-value: blank for free).
- README requirements and build instructions updated. Stale “91 tests” count removed.

---

## Phase B — Query and delivery cancellation

### B1. `CancellableQueryState`

Generic lock-protected single-completion/cancellation state. Callbacks are not invoked under the lock. Continuation resumes once; stop runs at most once. Cancellation settles the continuation even if stop never produces a callback.

`install` / `start` / `CancellableQueryRunner` own the start/stop lifecycle (see Corrective pass below). Tests: cancel-before-start, cancel between register and start, cancel during start, callback-before-cancel, synchronous completion/reentrancy, weak-token deallocation after success/failure/cancel, both runner paths.

### B2. HealthKit reads

- `Infrastructure/HealthKit/HealthKitQueryExecutor.swift` bridges Core state to `execute` / `stop` through `CancellableQueryRunner` for both `run` and `runStreaming`.
- `LiveHealthDataSource` and `WorkoutRouteReader` register, execute, and cancel sample / count / summary / ECG / route queries consistently.
- `CancellationError` and `ExportSafetyError` are rethrown instead of being converted into per-metric warnings.
- Route/ECG accumulators stop appending after cancel or budget overflow (fail, do not truncate).
- iOS HealthKit **runtime** tests: pending (no simulator SDK).

### B3. Delivery cancellation and history

- Per-destination cancellation gate in `ExportPipelineCoordinator`.
- REST rethrows cancellation instead of returning `"Network error"`.
- Cancel after a successful destination preserves that result, does not run later destinations, reports `.cancelled`, and keeps the encoded artifact for Share.
- Incomplete artifacts are removed on encode failure.

---

## Phase C — Automation ownership and durable outcomes

### C1. Real coordinator is testable

`AutomationCoordinator` moved to Core with `ExportRunning` and `AutomationNotifying`. Tests instantiate the real coordinator with fakes (not only schedule math).

### C2. Serialize competing runs

See busy-rejection choice above. Tests: manual+due overlap, repeated saved run, two background wakes, expiry with multiple due jobs, cancellation before/during task registration.

### C3. Runtime merge without resurrecting configuration

`AutomationRepository.updateIfPresent` reloads current configuration and writes only operational fields. Deleted jobs are not reinserted. Disable/edit-while-running preserves current name/schedule/destination/enabled; `nextEligibleAt` is computed from the current schedule.

### C4. Unified finalization

Exactly one history entry per attempted run, including validation failure and cancel. History append failure adds `history_append_failed` without recasting a delivered file as failed. Automation persist failure is a visible warning (`automation_state_persist_failed`). Background `setTaskCompleted` uses `DueRunResult.backgroundSuccess` rather than merely `!Task.isCancelled`.

---

## Phase D — Bounded safety (guardrails only)

### D1. `ExportSafetyPolicy`

Defaults (product limits, **not** empirically safe mobile-memory guarantees; **not** streaming):

| Budget | Default |
|--------|---------|
| Serialized records | 20_000 |
| ECG voltage points | 30_000 |
| Route points | 15_000 |

Finite sample-query limits use remaining+1 to detect overflow. Serial budget-aware metric reads share a global tracker. Pipeline evaluates fake/custom snapshots as a secondary defense. Over-limit exports fail; destinations are not called; data is not silently truncated.

### D2. User guidance

Export builder warns for All Time and waveform/route-heavy requests. Budget errors surface on the builder; selection remains editable. Schema v1 and CSV/GPX are unchanged. No claim of fully bounded bytes or streaming.

---

## Phase E — Verification and documentation

### E1. Gates run on this host

Original A–E session (before the cancellation-lifecycle corrective pass):

| Command | Result |
|---------|--------|
| `python3 Scripts/validate_signing_variants.py` (pre-A2) | FAILED (expected) |
| `python3 Scripts/validate_signing_variants.py` (post-A2) | OK |
| `bash Scripts/run_core_tests.sh` | **130 passed, 0 failed, 130 total** |
| `swift build --build-system native` | Build complete |
| `python3 Scripts/validate_project_references.py` | OK (85 Swift sources) |
| `python3 Scripts/check_secrets.py` | OK |
| `plutil -lint Resources/Info.plist Resources/OpenHealth.entitlements Resources/OpenHealthPersonal.entitlements Resources/PrivacyInfo.xcprivacy OpenHealth.xcodeproj/project.pbxproj` | all OK |
| `git diff --check` | clean (no output) |
| Production `swiftc -parse` of App/Core/Infrastructure/DesignSystem/Features (85 files, macOS SDK, `arm64-apple-macos13`) | OK |
| Core + HealthKit + Logging `swiftc -typecheck` (macOS SDK) | OK |
| Core + Export + Persistence + Logging `swiftc -typecheck` (macOS SDK) | OK |

Corrective-pass re-run (same host, Command Line Tools only):

| Command | Result |
|---------|--------|
| `python3 Scripts/validate_signing_variants.py` | OK |
| `bash Scripts/run_core_tests.sh` | **144 passed, 0 failed, 144 total** |
| `swift build --build-system native` | Build complete |
| `python3 Scripts/validate_project_references.py` | OK (85 Swift sources) |
| `python3 Scripts/check_secrets.py` | OK |
| `plutil -lint Resources/Info.plist Resources/OpenHealth.entitlements Resources/OpenHealthPersonal.entitlements Resources/PrivacyInfo.xcprivacy OpenHealth.xcodeproj/project.pbxproj` | all OK |
| `git diff --check` | clean (no output) |
| Production `swiftc -parse` of App/Core/Infrastructure/DesignSystem/Features (85 files, macOS SDK, `arm64-apple-macos13`) | OK |
| Core + HealthKit + Logging `swiftc -typecheck` (macOS SDK) | OK |
| Core + Export + Persistence + Logging `swiftc -typecheck` (macOS SDK) | OK |

CI updates (not executed on GitHub in this session):

- Production parse enumerates `App Core Infrastructure DesignSystem Features` only (no `Package.swift` / tests).
- Unsigned simulator matrix: schemes `OpenHealth` and `OpenHealthPersonal`.
- Signing-variant static check and personal entitlements plist lint added.
- Failed gates are not masked with `|| true`.

### E2. Device / simulator blockers (exact evidence)

```text
$ xcodebuild -project OpenHealth.xcodeproj -scheme OpenHealthPersonal \
    -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
xcode-select: error: tool 'xcodebuild' requires Xcode, but active developer directory
'/Library/Developer/CommandLineTools' is a command line tools instance
```

The same blocker applies to scheme `OpenHealth`. `docs/device-verification.md` lists the pending physical-install, HealthKit, background-expiry, and accessibility checklist.

### E3. Working tree

`git status --short` at report time (no commit):

- Modified production, tests, CI, README, architecture, privacy docs.
- New Core automation/safety/capability types, personal entitlements/scheme, signing-variant script, tests, install and device-verification docs.
- `docs/plans/2026-09-05-personal-install-reliability.md` present and untracked (Hermes-authored plan; preserved).
- Deleted `Infrastructure/Automation/AutomationCoordinator.swift` (moved to Core).

---

## Corrective pass — query start/stop lifecycle

Independent review of the A–E implementation found two defects in `CancellableQueryState` / `HealthKitQueryExecutor`. Existing A–E work was preserved; only the lifecycle was tightened.

### Findings

1. **Stop-before-execute race.** `registerContinuation` returned true, then `store.execute` ran separately. Cancellation in that gap called `stop` before `execute`, and the query still started against an already-cancelled continuation. Both `run` and `runStreaming` were affected.
2. **Retained stop handler.** `complete` left `stopHandler` in place, so `state → stop → HKQuery → completion → state` could retain the query and results after terminal success or failure.

### Fix

- `start` / `install` own execution. Cancellation before start skips execute and does not stop. Cancellation during start defers stop until after execute returns. Callers never invoke start/stop while the state lock is held; synchronous completion and reentrant `complete` from `stop` are ignored after settle.
- Terminal `complete` and `cancel` nil lifecycle closures. In-flight-start cancellation still keeps `stopHandler` until `start` returns, then stops and clears it.
- `CancellableQueryRunner` is the helper wired to both executor paths (`run` creates state; `runStreaming` uses the caller-owned state).

### Regression tests

Deterministic barriers/hooks cover: cancel between registration and start (including `Task.cancel` on the runner), cancel during start (stop after start, not during), synchronous completion, reentrant complete-from-stop, and weak-token deallocation after success, failure, and cancel. Runner tests exercise the same helper `HealthKitQueryExecutor.run` and `runStreaming` call.

No commits, pushes, HealthKit reads, uploads, or Xcode installation.

---

## Unresolved limitations

1. Full Xcode is absent. Unsigned simulator builds, device install, Health permission UI, and accessibility screenshots are unverified.
2. iPhone simulator SDK is unavailable on this Command Line Tools host; iOS-target typecheck of App/Features/SwiftUI was not possible.
3. Live HealthKit cancellation/`stop` behavior is typechecked against the macOS SDK, not executed on iOS.
4. Personal Team seven-day expiry and the three-apps-per-device limit are documented, not runtime-tested.
5. Count caps are not a byte budget and are not streaming export.
6. The app is not production-ready.

## Explicitly deferred (not done)

1. True page/stream-based export with anchored HealthKit reads and peak-RSS benchmarking.
2. Incremental sync with persistent anchors and deletion tombstones.
3. Artifact retention settings, protected preview, richer history search.
4. App Intents for manual exports.
5. Native XCTest/UI tests in Xcode and real-device signing-expiry testing.
