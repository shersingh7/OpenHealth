import Foundation
import Darwin

/// Synthetic input only. The Python driver starts a fresh macOS process for each measurement.
@main
enum ExportBench {
    static func id(_ i: Int) -> UUID {
        UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                    UInt8(truncatingIfNeeded: i >> 8), UInt8(truncatingIfNeeded: i)))
    }

    static func main() throws {
        guard CommandLine.arguments.count == 3,
              let format = ExportFormat(rawValue: CommandLine.arguments[1]) else { exit(2) }
        let url = URL(fileURLWithPath: CommandLine.arguments[2])
        let start = Date(timeIntervalSince1970: 1_700_000_000.125)
        let end = start.addingTimeInterval(20_000)
        let metric = "HKQuantityTypeIdentifierStepCount"
        var document = ExportDocument(exportID: id(0), generatedAt: end, appVersion: "bench",
                                      requestedRange: DateInterval(start: start, end: end),
                                      includedMetricIDs: format == .gpx ? [HealthMetricCatalogCore.workoutRoutesID] : [metric])
        let items: Int
        if format == .gpx {
            items = 15_000
            let points = (0..<items).map { i in
                RoutePointRecord(latitude: Double(i) / 100_000, longitude: -Double(i) / 100_000,
                                 altitude: i.isMultiple(of: 2) ? nil : Double(i % 30),
                                 timestamp: start.addingTimeInterval(Double(i)))
            }
            document.workouts = [WorkoutRecord(id: id(1), activityType: "A & B", activityTypeRaw: 1,
                                               startDate: start, endDate: end, duration: 20_000, routePoints: points)]
        } else {
            items = 20_000
            document.quantityRecords = (0..<items).map { i in
                let t = start.addingTimeInterval(Double(i))
                return QuantityRecord(id: id(i + 1), metricID: metric, value: Double(i % 101), unit: "count",
                                      startDate: t, endDate: t.addingTimeInterval(0.25),
                                      sourceName: i.isMultiple(of: 4) ? "Synthetic, \"A\"" : "Synthetic B",
                                      sourceBundleID: "test.fixture", metadata: ["fixture": "synthetic"])
            }
        }
        let t0 = DispatchTime.now().uptimeNanoseconds
        switch format {
        case .csv: try CSVExportEncoder.encode(document, to: url)
        case .gpx: try GPXExportEncoder.encode(workouts: document.workouts, to: url)
        case .json: try JSONExportEncoder.encode(document, to: url)
        }
        let elapsed = DispatchTime.now().uptimeNanoseconds - t0
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0,
              let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { exit(1) }
        print("\(format.rawValue) \(items) \(elapsed) \(usage.ru_maxrss) \(bytes)")
    }
}
