# OpenHealth export performance and verification

**Measured 2026-11-29.** The change is in the native export path, not in the storage format or the HealthKit permission model. The clearest gains were CSV encode time and JSON peak memory. These are not end-to-end iPhone timings.

## Same inputs, old and new file encoders

Apple M2 Pro, macOS, Apple Swift 6.4.2. Both source trees were compiled with the same `swiftc -O -whole-module-optimization` driver. The baseline was the working tree at the start of the refactor, **including** its previous uncommitted changes, not a fresh GitHub checkout. Each value is the median of five fresh processes per version, alternating order. The clock covers encoding through file publication, excluding fixture construction. Peak RSS is for the entire process, including the synthetic fixture, in MiB.

| Format and input | File time, before → after | Peak RSS, before → after | Output verification |
|---|---:|---:|---|
| CSV, 20,000 quantity records | 454.79 → 97.28 ms | 34.36 → 14.77 MiB | Byte-identical |
| JSON, 20,000 quantity records | 178.61 → 188.39 ms | 61.89 → 15.17 MiB | Same parsed JSON; whitespace differs |
| GPX, 15,000 route points in one workout | 72.91 → 68.56 ms | 15.47 → 10.77 MiB | Byte-identical |

CSV throughput was **4.68×** baseline for the same output. JSON took **5.5% longer** in this run, in exchange for **75.5% lower peak RSS**. The JSON file shrank from 7,983,717 to 5,903,660 bytes (26.1%) without dropping data.

## Where the work went

- **Plan reads before fetching.** On the real coordinator with a recording data source, “All supported” GPX with routes enabled went from 115 requested metric IDs to 2: workouts and workout routes. This is a count at the adapter boundary, **not** a claim of exactly two HealthKit queries or an observed battery saving. Workouts without route points are not counted as exported tracks. CSV no longer builds sample-metadata dictionaries it cannot write; it retains optional route/ECG point counts. Explicit selections and location opt-in are unchanged.
- **Separate preparation and delivery.** Preparation owns the count-capped HealthKit snapshot. Delivery gets the file URL, record count and warnings; it does not need to keep the snapshot alive while waiting on a destination. History has one finalization point per attempted run.
- **Write incrementally, publish atomically.** CSV emits rows, GPX emits points, JSON emits section records. A shared 64 KiB buffer batches small writes. A large row/record can bypass it. Staging starts in a private mode-0600 file, with the iOS protection class set before the first payload byte. Failed or cancelled preparation does not replace a prior complete file; cancellation after a completed artifact still allows sharing that artifact. This is atomic visibility, **not** a power-loss durability guarantee.

## Reproduce

From the current tree, on macOS with Swift and Python 3:

```bash
python3 Scripts/benchmark_exports.py --repetitions 5
python3 Scripts/benchmark_exports.py --baseline /path/to/pre-refactor-source-tree --repetitions 5
```

The second command builds both versions with `Benchmarks/ExportBench.swift`. Before returning success, it compares every pair of output files (CSV/GPX bytes and the parsed JSON document). It does not contact HealthKit or a network service.

## Correctness and platform checks

- Original Core suite: 144 passed. Before implementation, new contracts exposed GPX over-fetch/over-counting, CSV copying unused metadata, late cancellation, and deletion of a previous good file on encode failure.
- Final suite: **155 passed, 0 failed** on the Mac (debug and optimized testable builds), and **155 passed, 0 failed** as an arm64 iOS Simulator executable on iOS 26.3.1. These are repeated runs of the same cases. They cover real local files and synthetic records, not the real HealthKit store.
- Both `OpenHealth` and `OpenHealthPersonal` built unsigned in debug and release simulator configurations with Xcode 27.2. The Personal app was installed in a disposable iPhone 15 Pro Max simulator; its Welcome screen was observed. No device accounts, entitlements, or signing settings were changed.
- Native SwiftPM debug build, uninstrumented release `OpenHealthCore` target, project references, signing-variant validator, secret scan, plist/project lint, asset JSON, and diff whitespace passed. The existing MiniXCTest executable imports Core with `@testable`: a bare all-products SwiftPM release build fails on both old and new trees unless testing is enabled. Use the two documented release commands in the README; the actual app release builds do not need a testability flag.

## Remaining bottleneck

HealthKit input is still a full snapshot, and JSON encodes each workout/ECG **including its nested points**. The write buffer is not a total memory limit. The next meaningful measurement is an on-device profile using long time ranges and waveform-heavy records; if snapshot acquisition dominates, page the source rather than further micro-optimizing file writes. Device file protection across lock/reboot, background expiration, actual HealthKit reads, and end-to-end iPhone performance were **not** verified here.
