# OpenHealth Architecture

## Scope

OpenHealth is an **export operations** app for **iPhone and iPad on iOS/iPadOS 17+**. It reads Apple Health data the user allows and writes export artifacts to user-chosen destinations. It does not provide medical advice, write to HealthKit, or ship macOS/visionOS/watchOS targets in this phase.

## Dependency flow

```text
SwiftUI Features → MainActor View Models → Use Cases / Coordinators
        ↓                                         ↓
   OpenHealthCore (Foundation-only)     Infrastructure adapters
        ↑                                         ↓
   Protocols & pure logic          HealthKit / Keychain / BGTasks / Files / Network
```

**Rule:** `Core` imports Foundation only. `Infrastructure` depends on Core types. Features depend on protocols and coordinators, not concrete HealthKit/Keychain types. `AppContainer` is the only composition root for live dependencies.

## Modules

| Area | Role |
|------|------|
| `Core/` | Models, protocols, schedule math, path/URL validation, CSV/JSON/GPX encoders, export pipeline coordinator, automation coordinator, capability/safety policy |
| `Infrastructure/` | Live HealthKit source, destinations, Keychain, JSON repos, migration, BGTask/notification adapters, logging |
| `DesignSystem/` | Theme tokens and reusable SwiftUI components |
| `Features/` | Onboarding, Home, Export builder, Automations, Settings |
| `App/` | `AppContainer`, tabs, `@main`, background task registration |

## Single dependency graph

`AppContainer.live()` constructs exactly one of each:

- `LiveHealthDataSource` (+ shared `HKHealthStore`)
- `ExportPipeline` with Local / iCloud / REST clients, injected `BuildCapabilities` and `ExportSafetyPolicy`
- `JSONAutomationRepository` / `JSONExportHistoryRepository` (or non-crashing in-memory fallbacks if storage is unavailable)
- `KeychainSecretStore`
- `UserDefaultsSettingsStore`
- `AutomationCoordinator` + `BGTaskSchedulerClient` + `NotificationClient`

The live container attaches itself to `BackgroundTaskRegistration` at composition time so background-only launches can run without UI. Views and view models receive protocols/use cases via the container. They must not call `HealthKitService()`-style constructors or use a global scheduler singleton.

## HealthKit read access

Apple does **not** reveal whether read access was granted. The app models:

- Health data availability
- Request state (`notRequested` / `requestRecommended` / `previouslyRequested` / `unavailable`)
- Last request timestamp

UI copy never says “Authorized” or “Denied” for read types. Empty query results are treated as ambiguous.

## Export pipeline

1. Validate request and destinations
2. Resolve date interval (start inclusive, end exclusive)
3. `ExportReadPlan` projects the selection onto the output format. For GPX it keeps only selected workout/route IDs; it never opts into location on the user's behalf. CSV skips sample metadata but keeps requested route/ECG point counts; JSON retains the selected sections and options.
4. Reject unsupported destinations for the active `BuildCapabilities` (no silent Local Files fallback). If none remain executable, fail without fetching.
5. Read requested metrics with finite HealthKit limits and `ExportSafetyPolicy` budgets (serial budget-aware reads). Cancellation is connected to `HKHealthStore.stop`.
6. `prepare` owns the full snapshot. The format encoder writes one CSV row, GPX point or Codable JSON section record at a time through `BufferedArtifactWriter`. Small writes share a 64 KiB buffer; an oversized record bypasses it. The iOS staging file is protected before payload writes; close and same-directory rename publish the result. Failure or cancellation before publication discards only that attempt’s staging file. Count caps are not byte guarantees; a JSON workout or ECG may itself contain many points.
7. The preparation stage returns just the completed file URL, count and warnings. Deliver the same artifact to each destination, stopping on cancellation while preserving completed deliveries and the shareable file.
8. The public `run` finalizes every returned report at one point. It attempts exactly one operational history append (counts/status only). Append failure is a warning, not a recast of delivery outcome.
9. Report complete / partial / failed / cancelled

JSON/CSV record counts are derived from the written sections. GPX reports tracks actually emitted, excluding workouts without routes. An unsuccessful encoding produced no completed artifact, so its serialized count is zero.

## Automations

One repository and one coordinator own save/load/run/background paths. Run ownership is **busy rejection** (`AutomationExecutionGate`): saved, draft, and due-batch public entry points refuse to overlap; the due loop uses an internal owned-execution method. Expiration cancels the owned token so a stale background expiry cannot cancel a later run. After a run, only operational fields are written back; deleted automations are not resurrected. Background scheduling maintains **one** pending `BGAppRefreshTaskRequest` for the earliest eligible job. Timing is **best effort** (`earliestBeginDate` is not a guarantee). Enabled non-manual jobs with a missing `nextEligibleAt` are hydrated before reconciliation so BG refresh does not wake and skip forever.

Two Xcode configurations exist: **Debug/Release** (full entitlements, iCloud container) and **PersonalDebug/PersonalRelease** (`OPENHEALTH_PERSONAL`, HealthKit only). They share bundle identity in the shared project.

## Secrets

Destination tokens live only in Keychain (`AfterFirstUnlockThisDeviceOnly`). Codable models store `SecretReference` IDs only. Legacy `UserDefaults` automations merge into Application Support JSON + Keychain by ID. Sensitive legacy headers are moved to Keychain or dropped safely—never written to JSON. Unknown/planned destinations migrate **disabled** with an explicit warning (they do not become enabled Local Files).

## Destinations

| Kind | Status |
|------|--------|
| Local Files | Implemented |
| iCloud Drive | Implemented on the full scheme (requires iCloud capability + container `iCloud.com.shersingh7.openhealth` in the Apple Developer portal and on-device iCloud Drive). Unavailable on the Personal Team scheme |
| REST API | Implemented (HTTPS with TLS 1.3+; redirects stay on the configured HTTPS origin) |
| Google Drive, Dropbox, MQTT, Home Assistant, Calendar | Planned only — not selectable for new configs; legacy entries migrate disabled |

## File protection

Automation, history, and export artifacts use **complete protection until first user authentication** so best-effort background work can run after first unlock without leaving health-related files fully unprotected before unlock. Trade-off: files are inaccessible before first unlock after boot (acceptable for this product).

## Testing

Foundation-only logic is covered by the `OpenHealthCore` package / executable test harness (`Scripts/run_core_tests.sh`). Full Xcode iOS Simulator builds and on-device HealthKit tests are separate gates.
