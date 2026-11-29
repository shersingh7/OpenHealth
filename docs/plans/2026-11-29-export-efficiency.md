# Export efficiency implementation plan

**Goal:** Reduce avoidable health reads and peak memory on the app’s main job: exporting data. Measure the improvement against the starting working tree, not against an older Git commit.

**Architecture:** Keep SwiftUI, the injected HealthKit adapter, and Foundation Core. Plan reads from the output format; pass snapshots to format-specific writers; deliver only closed, completed artifacts. Do not change schema v1, location consent, count budgets, or destinations. No new dependencies or personal data.

**Tech stack:** Swift, Foundation, SwiftPM native test harness, unsigned Xcode simulator builds.

1. Capture the starting tree and run `bash Scripts/run_core_tests.sh`. Compile the same deterministic synthetic benchmark against old/new Core using `swiftc -O`; use fresh processes for peak RSS and verify produced files independently.
2. Add Core tests for the actual options passed to `HealthDataSource`, GPX tracks vs snapshot counts, cancellation, failed artifact replacement, and encoder compatibility. Run them before implementation.
3. Put format-aware query planning alongside `HealthQueryOptions`. GPX reads only selected workout/route data, CSV omits unused sample metadata but retains optional point counts, JSON preserves selected data. Have the GPX writer report tracks actually emitted.
4. Give all file encoders a common buffered, protected atomic artifact writer. Emit CSV rows, GPX points and schema-v1 JSON records incrementally. No writer should remove a previous good file on failure. Snapshot reads remain materialized and single records are variable-sized.
5. Separate preparation from delivery and unify history finalization in `ExportPipelineCoordinator`. Preserve cancellation both before and after a completed artifact exists. Align guidance/docs with actual behavior.
6. Run the full Core suite, optimized fixture comparison and benchmarks, project/signing/privacy checks, and unsigned builds of **both** schemes. Keep physical-device performance and HealthKit authorization as separate, unclaimed gates. Leave existing unrelated work and Git index untouched.
