# Device and simulator verification checklist

The build and simulator checks require full Xcode; the hardware checklist requires a physical iPhone. Do not infer HealthKit consent, hardware file protection or background scheduling behavior from a simulator build.

**2026-11-29 simulator check:** Both schemes built unsigned in their debug and release configurations using Xcode 27.2. The Personal app launched to its Welcome screen on a disposable iPhone 15 Pro Max simulator (iOS 26.3.1). The synthetic Foundation Core suite also ran as an iOS Simulator executable. This was not a physical installation or a complete UI walkthrough. See [performance and verification](export-performance.md).

## Unsigned simulator builds

```bash
xcodebuild -project OpenHealth.xcodeproj -scheme OpenHealthPersonal \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build

xcodebuild -project OpenHealth.xcodeproj -scheme OpenHealth \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build
```

## Physical Personal Team install

Record pass/fail with date, Xcode version, device OS, and scheme (`OpenHealthPersonal`).

- [ ] Personal Team install from Xcode
- [ ] Health permission prompt after explicit in-app action
- [ ] Empty results remain ambiguous (no data **or** access not granted)
- [ ] Short JSON export
- [ ] Short CSV export
- [ ] Route opt-in and GPX
- [ ] Share → Save to Files (manual iCloud Drive choice is allowed)
- [ ] REST only against a deliberate test endpoint using **synthetic** data
- [ ] Cancel during read and during delivery
- [ ] Foreground and background overlap (busy rejection)
- [ ] Background expiry cancels the owned run and stops a due batch
- [ ] Locked-device HealthKit unavailability
- [ ] App restart preserves history and automations
- [ ] Renewal without deleting the app (local data remains)

## Accessibility (runtime screenshots required before claiming UI verified)

- [ ] VoiceOver: result, error, and cancel actions
- [ ] Largest Dynamic Type
- [ ] Light and dark
- [ ] Small iPhone layout
- [ ] iPad layout

## Explicitly out of scope until those gates exist

Do not call the app production-ready. Physical install, simulator UI, iCloud account provisioning, and production HealthKit behavior remain unverified without full Xcode/device access.
