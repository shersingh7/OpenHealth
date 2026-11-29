import Foundation
@testable import OpenHealthCore

enum ExportArtifactTests {
    static let cases: [(String, () async throws -> Void)] = [
        ("testGPXRequestsOnlyRouteInputsAndCountsWrittenTracks", gpxProjection),
        ("testGPXDoesNotGrantLocationConsent", gpxConsent),
        ("testTabularAndJSONProjection", csvAndJSONProjection),
        ("testCancelAtEncodingProducesNoArtifactOrDelivery", cancelAtEncoding),
        ("testFailedRetryPreservesLastCompleteArtifact", failedRetry),
        ("testFileJSONMatchesCodableIncludingNestedAndOversizeValues", jsonParity),
        ("testBufferedFilePublishesOnlyAfterClose", bufferedFile),
        ("testCancelAfterRealFlushPreservesPreviousFile", cancelAfterFlush),
        ("testFailedPublicationCleansOnlyItsStage", publicationFailure),
        ("testCSVPreservesMultilineUnicodeAndFinalWarning", csvEscaping),
        ("testEmptyFileFormats", emptyFormats)
    ]

    private struct Run {
        let health: FakeHealthDataSource
        let history = FakeHistoryRepository()
        let client = FakeDestinationClient()
        let local = ExportDestination.defaultLocal()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pipeline: ExportPipelineCoordinator
        init(snapshot: HealthDataSnapshot = .init()) {
            health = FakeHealthDataSource(snapshot: snapshot)
            pipeline = ExportPipelineCoordinator(healthDataSource: health, secretStore: FakeSecretStore(),
                historyRepository: history, clock: FixedClock(TestFixtures.fixedNow),
                destinationClients: [.localFiles: client])
        }
        func request(_ format: ExportFormat) -> ExportRequest {
            ExportRequest(selection: .allDetected, format: format, destinationIDs: [local.id],
                          includeMetadata: true, includeWorkoutRoutes: true, includeECGWaveforms: true)
        }
        func run(_ request: ExportRequest, progress: (@Sendable (ExportProgress) -> Void)? = nil) async -> ExportReport {
            await pipeline.run(context: .init(request: request, destinations: [local], temporaryDirectory: dir), progress: progress)
        }
        func clean() { try? FileManager.default.removeItem(at: dir) }
    }

    private static func gpxProjection() async throws {
        let r = Run(snapshot: .init(quantityRecords: [TestFixtures.sampleQuantity()],
            workouts: [TestFixtures.sampleWorkout(withRoute: false), TestFixtures.sampleWorkout(withRoute: true)]))
        defer { r.clean() }
        let report = await r.run(r.request(.gpx))
        let options = await r.health.lastQueryOptions
        XCTAssertEqual(options?.metricIDs, [HealthMetricCatalogCore.workoutsID, HealthMetricCatalogCore.workoutRoutesID])
        XCTAssertEqual(options?.includeMetadata, false)
        XCTAssertEqual(options?.includeECGWaveforms, false)
        XCTAssertEqual(options?.includeWorkoutRoutes, true)
        XCTAssertEqual(report.outcome, .completeSuccess)
        XCTAssertEqual(report.serializedRecordCount, 1)
        let history = try await r.history.loadRecent(limit: 1)
        XCTAssertEqual(history.first?.serializedRecordCount, 1)
        guard let url = report.artifactURL else { return XCTFail("Missing GPX file") }
        let xml = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(xml.components(separatedBy: "<trk>").count - 1, 1)
    }

    private static func gpxConsent() async throws {
        let r = Run(); defer { r.clean() }
        var request = r.request(.gpx)
        request.selection = .explicit(["HKQuantityTypeIdentifierStepCount"])
        let unrelated = await r.run(request)
        XCTAssertEqual(unrelated.outcome, .failure)
        request.selection = .explicit([HealthMetricCatalogCore.workoutsID]); request.includeWorkoutRoutes = false
        let denied = await r.run(request)
        XCTAssertEqual(denied.outcome, .failure)
        let count = await r.health.fetchCallCount
        XCTAssertEqual(count, 0)
        // Selecting the route type itself is also a deliberate opt-in, independent of the toggle.
        request.selection = .explicit([HealthMetricCatalogCore.workoutRoutesID])
        _ = await r.run(request)
        let options = await r.health.lastQueryOptions
        XCTAssertEqual(options?.metricIDs, [HealthMetricCatalogCore.workoutRoutesID])
        XCTAssertEqual(options?.includeWorkoutRoutes, true)
    }

    private static func csvAndJSONProjection() async throws {
        let r = Run(); defer { r.clean() }
        for format: ExportFormat in [.csv, .json] {
            let request = r.request(format)
            let report = await r.run(request)
            let options = await r.health.lastQueryOptions
            XCTAssertEqual(report.outcome, .completeSuccess)
            XCTAssertEqual(options?.metricIDs, MetricSelectionResolver.resolveMetricIDs(selection: .allDetected, includeWorkoutRoutes: true))
            XCTAssertEqual(options?.includeMetadata, format == .json)
            XCTAssertEqual(options?.includeWorkoutRoutes, true)
            XCTAssertEqual(options?.includeECGWaveforms, true) // CSV writes point counts.
        }
    }

    private static func cancelAtEncoding() async throws {
        for format in ExportFormat.allCases {
            let r = Run(snapshot: .init(workouts: [TestFixtures.sampleWorkout(withRoute: true)]))
            defer { r.clean() }
            let report = await Task {
                await r.run(r.request(format)) { progress in
                    if case .encoding = progress.phase { withUnsafeCurrentTask { $0?.cancel() } }
                }
            }.value
            XCTAssertEqual(report.outcome, .cancelled)
            XCTAssertNil(report.artifactURL)
            XCTAssertEqual(report.serializedRecordCount, 0)
            let calls = await r.client.callCount, entries = try await r.history.count()
            XCTAssertEqual(calls, 0); XCTAssertEqual(entries, 1)
            let files = FileManager.default.fileExists(atPath: r.dir.path) ? try FileManager.default.contentsOfDirectory(atPath: r.dir.path) : []
            XCTAssertEqual(files, [])
        }
    }

    private static func failedRetry() async throws {
        let r = Run(snapshot: .init(quantityRecords: [TestFixtures.sampleQuantity()]))
        defer { r.clean() }
        let request = r.request(.json)
        let first = await r.run(request)
        guard let final = first.artifactURL else { return XCTFail("First encoding did not produce a file") }
        let original = try Data(contentsOf: final)
        let bad = QuantityRecord(id: UUID(), metricID: "test", value: .nan, unit: "count",
                                 startDate: TestFixtures.fixedNow, endDate: TestFixtures.fixedNow)
        await r.health.setSnapshot(.init(quantityRecords: [TestFixtures.sampleQuantity(), bad]))
        let failed = await r.run(request)
        XCTAssertEqual(failed.outcome, .failure); XCTAssertNil(failed.artifactURL)
        XCTAssertEqual(failed.serializedRecordCount, 0)
        let listed = try FileManager.default.contentsOfDirectory(atPath: r.dir.path)
        XCTAssertEqual(listed, [final.lastPathComponent])
        let preserved = try Data(contentsOf: final)
        XCTAssertEqual(preserved, original)
        let calls = await r.client.callCount, entries = try await r.history.count()
        XCTAssertEqual(calls, 1); XCTAssertEqual(entries, 2)
    }

    private static func jsonParity() throws {
        var doc = TestFixtures.sampleDocument()
        let long = String(repeating: "é🩺,\"/\n", count: 12_000)
        doc.warnings = [ExportWarning(code: "large", message: long)]
        doc.electrocardiograms = [ECGRecord(id: UUID(), startDate: TestFixtures.fixedNow, endDate: TestFixtures.fixedNow,
            voltagePoints: [.init(timeSinceSampleStart: 0.125, voltage: 0.25)], metadata: ["k\"": long])]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try JSONExportEncoder.encode(doc, to: url)
        let reference = try JSONSerialization.jsonObject(with: JSONExportEncoder.encodeToData(doc)) as? NSDictionary
        let actual = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? NSDictionary
        XCTAssertNotNil(reference); XCTAssertTrue(reference == actual, "File encoder diverged from v1 Codable schema")
    }

    private static func bufferedFile() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let file = dir.appendingPathComponent("éxport.csv"), previous = Data("prior".utf8)
        try previous.write(to: file)
        let chunk = Data(repeating: 65, count: 1024)
        try BufferedArtifactWriter.withFile(at: file) { writer in
            for _ in 0..<100 { try writer.write(chunk) }
            let stages = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter { $0.lastPathComponent != file.lastPathComponent }
            guard stages.count == 1, let stage = stages.first else { return XCTFail("Expected one private staging file") }
            let attrs = try fm.attributesOfItem(atPath: stage.path)
            XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
            let stagedBytes = (attrs[.size] as? NSNumber)?.intValue ?? -1
            XCTAssertGreaterThan(stagedBytes, 0); XCTAssertLessThanOrEqual(100 * chunk.count - stagedBytes, 64 * 1024)
            let visible = try Data(contentsOf: file)
            XCTAssertEqual(visible, previous)
        }
        let committed = try Data(contentsOf: file)
        XCTAssertEqual(committed, Data(repeating: 65, count: 100 * chunk.count))
        let names = try fm.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(names, [file.lastPathComponent])
    }

    private static func cancelAfterFlush() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let file = dir.appendingPathComponent("out"), prior = Data("previous complete export".utf8)
        try prior.write(to: file)
        let cancelled = try await Task {
            do {
                try BufferedArtifactWriter.withFile(at: file) { writer in
                    try writer.write(Data(repeating: 1, count: 128 * 1024))
                    let files = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])
                    let staged = try files.first { $0.lastPathComponent != file.lastPathComponent }?.resourceValues(forKeys: [.fileSizeKey]).fileSize
                    XCTAssertEqual(staged, 128 * 1024)
                    withUnsafeCurrentTask { $0?.cancel() } // after a real write, before publication
                }
                return false
            } catch is CancellationError { return true }
        }.value
        XCTAssertTrue(cancelled)
        let kept = try Data(contentsOf: file), names = try fm.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(kept, prior); XCTAssertEqual(names, [file.lastPathComponent])
    }

    private static func publicationFailure() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let existing = dir.appendingPathComponent("not-a-file", isDirectory: true)
        try fm.createDirectory(at: existing, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let child = existing.appendingPathComponent("keep"), contents = Data("keep".utf8)
        try contents.write(to: child)
        XCTAssertThrowsError(try BufferedArtifactWriter.withFile(at: existing) { try $0.write("new") })
        let kept = try Data(contentsOf: child), names = try fm.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(kept, contents); XCTAssertEqual(names, [existing.lastPathComponent])
    }

    private static func csvEscaping() throws {
        var doc = TestFixtures.sampleDocument()
        let field = "A🩺,\"quoted\"\r\nnext"
        doc.warnings = [ExportWarning(code: "test", message: field)]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try CSVExportEncoder.encode(doc, to: url)
        let csv = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(csv.hasSuffix("# SECTION: warnings\ncode,message,metricID\ntest,\"A🩺,\"\"quoted\"\"\r\nnext\","))
    }

    private static func emptyFormats() throws {
        let t = TestFixtures.fixedNow
        let doc = ExportDocument(exportID: UUID(), generatedAt: t, appVersion: "test", requestedRange: .init(start: t, duration: 1), includedMetricIDs: [])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try CSVExportEncoder.encode(doc, to: url)
        let csv = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(csv, "# OpenHealth Export schemaVersion=1 exportID=\(doc.exportID.uuidString)\n# generatedAt=2024-01-01T00:00:00.000Z\n# totalRecords=0\n")
        try JSONExportEncoder.encode(doc, to: url)
        let actual = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? NSDictionary
        let ref = try JSONSerialization.jsonObject(with: JSONExportEncoder.encodeToData(doc)) as? NSDictionary
        XCTAssertNotNil(ref); XCTAssertTrue(actual == ref)
    }
}
