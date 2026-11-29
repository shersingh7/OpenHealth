# OpenHealth Personal Installation and Reliability Implementation Plan

**Executor:** Grok Build, explicitly requested by David. Implement this plan, not another rewrite proposal.
**Goal:** Make personal/free-account installation a first-class configuration, and fix export/automation correctness without replacing the native app.
**Architecture:** Retain SwiftUI → injected coordinators → Foundation Core protocols → platform adapters. Extract only lifecycle/cancellation/execution policies that need independent testing. No server, analytics, AI health analysis, or third-party runtime dependency.
**Tech stack:** Swift 5.10+, iOS/iPadOS 17+, SwiftUI, HealthKit, Foundation, Keychain, BGTaskScheduler, SwiftPM native test harness.

## Baseline and evidence

Review performed September 5, 2026 against a clean working tree. Executed Scripts/run_core_tests.sh: 91 passed, 0 failed; reference validation passed (78 production Swift sources); secret scan passed. xcode-select -p returns /Library/Developer/CommandLineTools. Do not claim simulator/device verification from Core tests or syntax parsing.

### Ranked findings

1. HIGH — Free-team signing blocked by the default iCloud entitlements. Resources/OpenHealth.entitlements:11–22 always declares CloudDocuments and a provisioned container. README:82 implies a paid team is required even for HealthKit. Apple officially permits HealthKit and Background modes for free Apple Developer accounts, but not iCloud containers.
2. HIGH — HealthKit cancellation is not connected to HKHealthStore.stop. LiveHealthDataSource.swift:293–307,326–340,353–367,376–390,426–451,465–474,479–496 wrap queries in continuations without cancellation handlers; inspect WorkoutRouteReader too. Task.cancel alone cannot interrupt these pending reads, especially at background expiry.
3. HIGH — Automation actor reentrancy permits overlapping execution and stale configuration writeback. AutomationCoordinator.runSaved:166 has no execution gate; executeDueAutomations:188 guards only that path; execute:296 shares a single activeExportTask across suspension points. execute:341 writes a pre-run copy after awaited work and can resurrect deleted or overwrite edited jobs. Expiry cancels only the currently referenced task; the due loop does not stop at cancellation.
4. HIGH (scale risk, not observed OOM) — fetchSnapshot plus no-limit HealthKit sample queries and whole-document encoders materialize the export in memory. Core/Export/ExportPipelineCoordinator.swift:104–155; LiveHealthDataSource:297,330,357,380. All Time plus ECG/routes can exceed mobile memory. Documentation admits this; users need an enforced safety policy now, not an unsupported streaming claim.
5. MEDIUM — Pipeline cancellation during delivery can become failure/success, and later destinations still run. ExportPipelineCoordinator:173–217 has no per-delivery cancellation gate; RESTDestination:98 catches cancellation as Network error.
6. MEDIUM — Operational history is incomplete and persistence failures hidden. Pipeline early failure/cancel returns bypass append; line 261 ignores append failure. AutomationCoordinator lines 277/341 similarly ignore durable run-state writes. The user cannot distinguish a delivered export from a saved operational record.
7. MEDIUM — Core-only test coverage misses actual automation coordinator and platform adapters. Package.swift includes only Core as production target. Tests/AutomationCoordinatorLogicTests exercises extracted schedule logic, not actor execution. CI additionally parses Package.swift among production Swift files via git ls-files; tighten source scope and build both signing variants.

## Decision: targeted evolution, not wholesale overhaul

Keep AppContainer as composition root, protocol injection, secret staging, privacy-correct read-access wording, route opt-in, existing JSON schema v1 and migration. Do NOT migrate to React Native, Flutter, a PWA (no direct HealthKit), CloudKit backend, or a complex multi-package graph. Keep existing installations/data compatible.

Target additions (exact names can change only with documented reason):
- Core/Models/BuildCapabilities.swift — injectable capability policy, not guessed account detection.
- Resources/OpenHealthPersonal.entitlements — HealthKit only, no iCloud or unnecessary restricted keys.
- OpenHealth.xcodeproj/xcshareddata/xcschemes/OpenHealthPersonal.xcscheme — PersonalDebug/PersonalRelease configs; existing OpenHealth paid/container scheme preserved.
- Core/Utilities/CancellableQueryState.swift — generic lock-protected single-completion/cancellation state, testable without HealthKit.
- Infrastructure/HealthKit/HealthKitQueryExecutor.swift — bridges Core cancellation state to execute/stop.
- Core/Automation/AutomationExecutionGate.swift (or move coordinator behind Foundation-only protocols) — run ownership and cancellation tested against actual coordinator behavior.
- Core/Export/ExportSafetyPolicy.swift — truthful, enforced query/resource budget.
- docs/install-on-iphone.md; docs/device-verification.md.

## Execution rules

Use failing regression tests before each behavior fix; register every test in MiniXCTest bootstrap/package. Preserve existing tests and schema. No commits/pushes, no production health reads, no network upload tests with real data, no credential/account changes, no Xcode install, no provision/device operations. Synthetic fixtures only. No fake successful Xcode outputs. Keep user changes intact. Do not add promises that are only TODO stubs.

## Phase A — Personal Team build and practical UX (implement)

### A1. Signing policy regression gate
- Create Scripts/validate_signing_variants.py using plistlib plus project/scheme parsing.
- Assert personal entitlements contain HealthKit=true and no iCloud/ubiquity keys; existing full scheme retains its container; all referenced configurations exist; no hardcoded Development Team.
- Run python3 Scripts/validate_signing_variants.py before implementation (expected FAIL); after A2 expected PASS.

### A2. Add explicit personal build configurations
- Modify OpenHealth.xcodeproj/project.pbxproj; create Resources/OpenHealthPersonal.entitlements and shared personal scheme.
- Add PersonalDebug and PersonalRelease matching normal configurations except entitlements and an explicit OPENHEALTH_PERSONAL compile condition. Keep Debug/Release full capability behavior.
- Do not pretend removing HealthKit fixes provisioning; retain HealthKit.
- Ensure full and personal variants share storage/bundle identity unless a documented signing requirement mandates a user-local unique identifier.
- Test plutil lint and project validation plus signing gate.

### A3. Inject capabilities through composition
- Create Core/Models/BuildCapabilities.swift and tests. Pass capability policy from AppContainer into pipeline and destination editing/selection.
- Personal build: Local Files + REST selectable; automatic app-managed iCloud unavailable with actionable explanation. Existing iCloud jobs remain intact but cannot silently send elsewhere; unsupported execution gives a clear capability error and does not fetch/upload.
- Full build: existing iCloud behavior preserved.
- UI: clearly label personal build, signing expiry is approximately seven days from issuance (do not fabricate countdown), retain ShareLink and explain Save to Files permits choosing iCloud Drive manually.
- Tests: both policy modes, disabled legacy/full-only destination, no fallback-to-local deception.

### A4. Installation docs
- Create docs/install-on-iphone.md and update README requirements/build instructions.
- Instructions: install compatible full Xcode (a device on iOS beta may require matching Xcode beta), sign into Apple account, select OpenHealthPersonal, choose unique bundle ID locally if needed, choose Personal Team, enable Developer Mode on device, connect/trust/run, request selected Health permissions, export a short interval and use Share → Save to Files.
- Explain seven-day reprovision/reinstall and three installed apps/device limit; avoid deleting app as routine renewal since deletion can destroy local data. Paid membership is not required for beta OS access or HealthKit personal testing; not a permanent unsigned installation workaround.
- Cite https://developer.apple.com/help/account/basics/about-your-developer-account/ and https://developer.apple.com/help/account/reference/supported-capabilities-ios/ . The capability table uses figure alt=yes (plain text extraction drops checkmarks). Verified HealthKit and Background modes: yes for free; iCloud documents/cloudkit/key-value: blank for free.

## Phase B — Query and delivery cancellation (implement)

### B1. Race-safe cancellation primitive
- Introduce generic query lifecycle state that handles cancellation before continuation registration, before query installation, during execution, and after completion.
- Tests: cancel-before-start, callback-before-cancel, cancel-before-callback, simultaneous/repeated completion, callback after stop, continuation resumed once and stop invoked at most once. Avoid deadlocks by not invoking arbitrary callbacks under locks.
- Cancellation must settle the continuation even if HealthKit.stop does not invoke completion.

### B2. Wire all HealthKit reads
- Modify LiveHealthDataSource.swift and WorkoutRouteReader.swift, introducing HealthKitQueryExecutor.swift if useful.
- Register query, execute, and cancellation consistently for sample, count, summary, ECG and route queries. Preserve existing accumulator thread safety and ensure route/ECG ongoing callbacks cannot append unbounded after cancellation.
- Rethrow CancellationError before converting genuine per-metric errors into warnings. Check cancellation before each next metric/workout/batch and return path.
- Verify Foundation tests and Core+HealthKit subset typecheck on local macOS SDK; record iOS runtime test as pending.

### B3. Delivery cancellation and outcome accounting
- Modify Core/Export/ExportPipelineCoordinator.swift and Infrastructure/Export/RESTDestination.swift.
- Test cancel before fetch, during fetch, between destinations, during upload, and after first successful destination. Subsequent destinations must not run; report cancelled with already-completed delivery results preserved. Do not erase real successful side effects or call them undone.
- Rethrow cancellation from REST instead of returning Network error. Ensure artifact lifecycle still supports explicit user sharing and partial success; cleanup incomplete artifacts on encode error/cancel where safe.

## Phase C — Safe automation ownership and durable outcomes (implement)

### C1. Make actual automation behavior testable
- Depend on an export-running protocol instead of concrete platform ExportPipeline, and inject notifications/scheduler/settings behind Foundation contracts as needed. Prefer move coordinator to Core with injected notification adapter rather than duplicate a toy policy.
- Tests must instantiate the real coordinator or extracted execution owner actually used by it, not just schedule math.

### C2. Serialize competing runs and handle cancellation
- One defined run-ownership mechanism for saved, draft, foreground due, background due. Choose explicit busy rejection or a cancellable serial queue; document choice. No overlapping replacement of activeExportTask.
- Do not deadlock due loop calling a public gated run. Define internal owned execution method.
- Expiry cancels the owned run and stops the due batch; propagate parent cancellation to spawned task; use a run/batch token to prevent an old expiration cancelling a later unrelated run.
- Tests with suspended fake pipeline: manual+due overlap, repeated same saved run, two background wakes, expiry with multiple due jobs, cancellation before task registration.

### C3. Merge runtime state without resurrecting configuration
- After export, reload current automation and update only operational fields. If deleted, do not reinsert. If disabled/edited, preserve current configuration and compute schedule from current schedule/enabled state.
- Avoid broad stale upsert races; add repository atomic runtime-update operation or revision-aware transaction if needed.
- Tests: delete while running, disable while running, edit schedule/destination while running, run-count monotonicity and repository write error.

### C4. Unified pipeline finalization and warnings
- Centralize history append for complete/partial/failure/cancel/validation failure; exactly one entry per attempted run.
- History append failure produces a user-visible persistence warning without lying that an already-delivered file failed. Never recursively retry finalization indefinitely or expose response bodies/tokens/endpoints.
- Automation persistence failure must be visible in operational error/report, not swallowed as clean success; background completion should reflect known operational failures rather than merely !Task.isCancelled.
- Tests verify one history entry on each exit and correct behavior under failing repositories.

## Phase D — Bounded safety, not a fake streaming rewrite (implement guardrails; defer true streaming)

### D1. Explicit query limits before allocation
- Implement ExportSafetyPolicy with a configurable global record budget and separate waveform/route point budgets. Defaults must be conservative and documented as product limits, NOT empirically safe mobile memory guarantees.
- Budget-aware source reads must use finite sample-query limits (remaining+1 to detect overflow) and stop/fail explicitly on exceed; cap accumulation of ECG/route points as callbacks arrive. Do not silently truncate or deliver an incomplete export as complete.
- Use serial/budget-aware reads if required for correctness rather than racing independent per-metric caps that exceed a global cap.
- Core pipeline should enforce the same safety contract for fake/custom data sources as a secondary defense. Distinguish max sample count from bytes; acknowledge metadata and individual records are variable-sized.
- Tests: at limit, over limit, aggregate multiple metrics, one huge route/ECG, cancellation during limit detection; no destination called on rejected export.

### D2. User guidance and progress
- Modify export builder/view model to warn for All Time and waveform/route heavy requests; offer shorter date ranges. Surface budget error directly and keep selection editable. No silent switch of ranges/metrics.
- Preserve schema v1 and existing CSV/GPX formats. Remove any new claims of fully bounded bytes/streaming unless actually implemented and verified.

## Phase E — Verification and documentation (implement)

### E1. Expand meaningful gates
- Fix CI production parse to explicitly enumerate App/Core/Infrastructure/DesignSystem/Features, excluding Package.swift/tests.
- CI unsigned simulator matrix: OpenHealth and OpenHealthPersonal. Add signing-variant static checks and regression tests.
- Run locally: bash Scripts/run_core_tests.sh; swift build --build-system native; python3 Scripts/validate_project_references.py; python3 Scripts/validate_signing_variants.py; python3 Scripts/check_secrets.py; plist lint; git diff --check.
- Parse all production Swift and typecheck platform subsets when SDK permits. Do not mask failed gates with || true.

### E2. Device verification checklist (pending external gate)
- Full Xcode unsigned build both schemes: xcodebuild -project OpenHealth.xcodeproj -scheme OpenHealthPersonal -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build (repeat OpenHealth).
- Physical personal-team install; Health permission prompt; zero data ambiguity; short JSON/CSV export; route opt-in/GPX; manual Save to Files; REST only against deliberate test endpoint using synthetic data; cancel; foreground/background overlap; background expiry; locked-device HealthKit unavailability; app restart/history persistence; renewal without local data loss.
- Accessibility: VoiceOver result/error/cancel actions, largest Dynamic Type, light/dark, small iPhone and iPad layouts. Runtime screenshots required before claiming UI verified.

### E3. Final implementation report
- Create docs/implementation-report-2026-09-05.md with implemented tasks, commands and real results, known blockers and deferred items. No static README test counts that immediately go stale.
- Review git status --short and git diff --check. No commits/push.

## Explicitly deferred roadmap (NOT required in this implementation)

1. True page/stream-based export using anchored HealthKit reads, per-record file writers, consistent schema and order, cancellation-safe atomic finalization, bounded waveform treatment, and synthetic large-fixture peak-RSS benchmarking. A sample cap is not this feature.
2. Incremental sync with persistent anchors and deletion tombstones; requires receiver contract/idempotency and reset/recovery semantics.
3. Export artifact retention settings and user-driven bulk deletion, protected preview, richer history search.
4. App Intents for manual exports, only after real-device correctness; no exact-time background promise.
5. Native XCTest/UI tests in Xcode alongside portable harness, and real-device signing expiry testing.

## Acceptance summary

Implemented scope = A–E, with real passing available gates. Physical install, simulator UI, iCloud account provisioning and production HealthKit behavior are explicitly unverified until full Xcode/device access exists. Do not call the app production-ready. Prioritize correctness/free installation over cosmetic overhaul. If a gate is blocked by the environment, record exact evidence and continue all other gates rather than fabricate output.
