# OpenHealth

Private, local-first **health export** for **iPhone and iPad (iOS/iPadOS 17+)**.

OpenHealth does **not** collect your data. You choose what to read from Apple Health and where export files go.

**Repository:** [github.com/shersingh7/OpenHealth](https://github.com/shersingh7/OpenHealth)
**License:** MIT
**Status:** Local-first export pipeline with incremental file encoding. See [measured performance](docs/export-performance.md) and the [remaining device checks](docs/device-verification.md). Simulator builds do not establish production readiness.

---

## Implemented

| Capability | Status |
|------------|--------|
| Platforms | iOS / iPadOS 17+ (iPhone + iPad only) |
| HealthKit | Read-only; request after explicit user action |
| Metrics | Quantity + category catalog in Core (count proven by catalog tests, not a marketing “150+”) |
| Special sections | Workouts, workout routes, ECG, activity summaries |
| Formats | CSV, JSON (schema **v1**), GPX (routes only) |
| Destinations | **Local Files**, **iCloud Drive** (full/paid-team scheme), **REST API**. Personal Team scheme: Local Files + REST; Share → Save to Files can choose iCloud Drive manually |
| Automations | Manual / hourly / daily / weekly / monthly — **best-effort** background only; overlapping runs use busy rejection |
| Secrets | Keychain references only (`AfterFirstUnlockThisDeviceOnly`) |
| Tests | Foundation-only `OpenHealthCore` MiniXCTest harness (count is whatever the runner prints; do not treat this table as a live total) |

## Not in this phase (planned / deferred)

- Google Drive, Dropbox, MQTT, Home Assistant, Calendar (shown as non-selectable “Planned”)
- macOS, visionOS, watchOS, Mac Catalyst app targets
- Widget / App Group
- Exact-time background guarantees
- Writing data to HealthKit
- Medical interpretation or clinical scoring
- Paged HealthKit reads / end-to-end byte bounds (file encoding is incremental; the input snapshot is not)

---

## Privacy-correct Health access

Apple does **not** tell apps whether Health **read** access was granted. OpenHealth shows:

- Health access not requested
- Choose data access in Apple Health
- Health access requested
- Empty results: may mean no data **or** access not granted

It never shows “Read access authorized/denied.”

Workout **routes contain precise location** and default **off**. “All supported” uses the full Core catalog (not a silent detection scan). Explicit selection never exports routes solely because a route toggle is on without workouts/routes in the selection.

---

## Destinations

| Destination | Implemented | Notes |
|-------------|-------------|--------|
| Local Files | Yes | Documents / Files app |
| iCloud Drive | Yes (full scheme) | Requires a **paid** team, Apple Developer portal container **`iCloud.com.shersingh7.openhealth`**, matching entitlements, and an on-device iCloud Drive account. **Not** available on the Personal Team scheme |
| REST API | Yes | HTTPS (TLS 1.3+); bearer / API key via Keychain; all redirects stay on the configured HTTPS origin |
| Google Drive / Dropbox / MQTT / HA / Calendar | No | Planned only; legacy entries migrate **disabled** with warnings |

---

## Automations and background

Background exports use a single `BGAppRefreshTask` identifier (`com.shersingh7.openhealth.refresh`) for the earliest eligible job.

**Execution is best effort.** “Earliest after 2:00” is not a promise of exact fire time. Enable Background App Refresh for better odds; still never guaranteed. The live `AppContainer` attaches to background registration at composition time so a background-only launch can run without the UI appearing. On expiration, the active export task is cancelled and outcomes are recorded.

---

## Memory model (export)

The query planner requests only inputs the chosen format can use. In particular, a GPX export reads workouts/routes, not quantities, categories, activity summaries or ECGs. The HealthKit snapshot is still materialized and subject to `ExportSafetyPolicy` record/point limits.

CSV rows, GPX points and JSON section records are written incrementally to a protected staging file. The writer batches small writes in **64 KiB**, closes the file, then atomically publishes it. Delivery keeps the completed artifact, not the snapshot. Neither the buffer nor the count limits are a byte bound on an individual record or on total process memory. [Benchmark method and results →](docs/export-performance.md)

---

## Requirements

- **Xcode 15+** with iOS 17 SDK for app builds, simulator, and device runs (not available on Command Line Tools–only hosts)
- **Personal Team (free Apple ID)** is enough for HealthKit device testing via the `OpenHealthPersonal` scheme. A **paid** Apple Developer Program team is required only for the app-managed iCloud container used by the full `OpenHealth` scheme.
- No third-party runtime dependencies

Local signing: set your **Development Team** in Xcode locally. Shared project settings do **not** hard-code a team. Personal Team profiles expire approximately **seven days** after issuance; re-run from Xcode to renew. Avoid deleting the app as routine renewal.

---

## Build & run (Xcode — required for the app)

**Personal Team (recommended for free accounts):** follow [Install on iPhone](docs/install-on-iphone.md). Select the **OpenHealthPersonal** scheme (`Resources/OpenHealthPersonal.entitlements`, HealthKit only).

**Paid team / iCloud container:**

1. Open `OpenHealth.xcodeproj`
2. Select the **OpenHealth** shared scheme
3. Choose an iPhone/iPad simulator or device
4. Set your Development Team under Signing & Capabilities
5. Ensure HealthKit + iCloud container capabilities match `Resources/OpenHealth.entitlements`
6. Run

These steps have **not** been executed on Command Line Tools–only hosts. Treat them as an explicit external gate.

---

## Tests & local gates (Command Line Tools friendly)

Core logic is Foundation-only and runs without full Xcode:

```bash
# The runner prints the live pass/fail total. Do not copy a stale count into docs.
swift package clean && Scripts/run_core_tests.sh

# Compile the Core library
swift build --build-system native

# Optimized production Core (no testability flag)
swift build --build-system native -c release --target OpenHealthCore
# Optimized executable harness (@testable imports require a testable Core)
swift run --build-system native -c release -Xswiftc -enable-testing OpenHealthCoreTests
```

The package uses an executable MiniXCTest-compatible harness because this development host may have Apple Command Line Tools without the XCTest framework. The shared Xcode scheme / CI simulator job remains the required app-level gate.

### Static and subset checks

```bash
# Production Swift syntax (all App/Core/Infrastructure/DesignSystem/Features sources)
# Prefer an array so paths are not word-split:
bash -c 'files=(); while IFS= read -r f; do files+=("$f"); done < <(find App Core Infrastructure DesignSystem Features -name "*.swift" | sort); xcrun swiftc -parse -sdk "$(xcrun --sdk macosx --show-sdk-path)" -target arm64-apple-macos13 "${files[@]}"'

# Core + HealthKit subset type-check against the local macOS SDK
bash -c 'SDK=$(xcrun --sdk macosx --show-sdk-path); core=(); hk=(); log=(); while IFS= read -r f; do core+=("$f"); done < <(find Core -name "*.swift" | sort); while IFS= read -r f; do hk+=("$f"); done < <(find Infrastructure/HealthKit -name "*.swift" | sort); while IFS= read -r f; do log+=("$f"); done < <(find Infrastructure/Logging -name "*.swift" | sort); xcrun swiftc -typecheck -sdk "$SDK" -target arm64-apple-macos13 "${core[@]}" "${hk[@]}" "${log[@]}"'

# Core + Export + Persistence subset type-check
bash -c 'SDK=$(xcrun --sdk macosx --show-sdk-path); core=(); exp=(); pers=(); log=(); while IFS= read -r f; do core+=("$f"); done < <(find Core -name "*.swift" | sort); while IFS= read -r f; do exp+=("$f"); done < <(find Infrastructure/Export -name "*.swift" | sort); while IFS= read -r f; do pers+=("$f"); done < <(find Infrastructure/Persistence -name "*.swift" | sort); while IFS= read -r f; do log+=("$f"); done < <(find Infrastructure/Logging -name "*.swift" | sort); xcrun swiftc -typecheck -sdk "$SDK" -target arm64-apple-macos13 "${core[@]}" "${exp[@]}" "${pers[@]}" "${log[@]}"'

python3 Scripts/validate_project_references.py
python3 Scripts/validate_signing_variants.py
python3 Scripts/check_secrets.py   # prints rule + path only; never secret values
plutil -lint Resources/Info.plist Resources/OpenHealth.entitlements Resources/OpenHealthPersonal.entitlements Resources/PrivacyInfo.xcprivacy OpenHealth.xcodeproj/project.pbxproj
python3 -c 'import json,pathlib; [json.load(open(p)) for p in pathlib.Path("Resources/Assets.xcassets").rglob("Contents.json")]'
git diff --check
```

### App icon

Source: `Resources/AppIconSource.svg` (solid fills only; no SVG filters/strokes — ImageMagick-compatible).
Checked-in asset: `Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png` (1024×1024, sRGB, opaque).

```bash
# Requires ImageMagick (`magick`). Regenerates PNG + previews and validates pixels/colors.
Scripts/generate_app_icon.sh
```

Previews (not part of the asset catalog): `Resources/icon-previews/`.

### Xcode-only gates (not runnable on CLT-only hosts)

```bash
xcodebuild -project OpenHealth.xcodeproj -scheme OpenHealth \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build

xcodebuild -project OpenHealth.xcodeproj -scheme OpenHealthPersonal \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build
```

Plus the device/accessibility checklist in [Device verification](docs/device-verification.md). **These remain explicitly unverified** when full Xcode is absent.

---

## Project layout

```text
App/               Composition root + @main + background registration
Core/              Foundation-only domain (also SwiftPM OpenHealthCore)
Infrastructure/    HealthKit, destinations, Keychain, automation, persistence
DesignSystem/      Theme + components
Features/          Onboarding, Home, Export, Automations, Settings
Resources/         Info.plist, entitlements, privacy manifest, assets, icon source
Tests/             OpenHealthCore MiniXCTest harness
Scripts/           Test runner, project validation, signing-variant gate, secret scan, icon generation
docs/              Architecture, privacy, export schema, install, device verification, plans
```

---

## Documentation

- [Architecture](docs/architecture.md)
- [Privacy & security](docs/privacy-and-security.md)
- [Export schema v1](docs/export-schema-v1.md)
- [Install on iPhone (Personal Team)](docs/install-on-iphone.md)
- [Device verification](docs/device-verification.md)
- [Personal install reliability plan](docs/plans/2026-09-05-personal-install-reliability.md)

---

## Contributing

Keep Core free of UIKit/HealthKit. Prefer protocols and `AppContainer` injection. Do not commit secrets, signing teams, personal data, or generated `.build` artifacts. Do not claim production readiness without Xcode simulator/device verification.
