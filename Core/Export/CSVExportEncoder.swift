import Foundation

/// Multi-section CSV. Each section is a separate table with a header comment line.
public enum CSVExportEncoder {
    public enum Error: Swift.Error, LocalizedError {
        case writeFailed

        public var errorDescription: String? { "Failed to write CSV file." }
    }

    public static func encode(_ document: ExportDocument, to url: URL) throws {
        try BufferedArtifactWriter.withFile(at: url) { writer in
            try write(document, to: writer)
        }
    }

    private static func write(_ document: ExportDocument, to writer: BufferedArtifactWriter) throws {
        var isFirstLine = true
        func line(_ text: String) throws {
            if !isFirstLine { try writer.write("\n") }
            isFirstLine = false
            try writer.write(text)
        }
        try line("# OpenHealth Export schemaVersion=\(document.schemaVersion) exportID=\(document.exportID.uuidString)")
        try line("# generatedAt=\(ExportDocument.iso8601Fractional.string(from: document.generatedAt))")
        try line("# totalRecords=\(document.totalRecords)")
        try line("")

        if !document.quantityRecords.isEmpty {
            try line("# SECTION: quantity")
            try line(CSVSanitizer.joinRow([
                "id", "metricID", "value", "unit", "startDate", "endDate", "sourceName", "sourceBundleID"
            ]))
            for r in document.quantityRecords {
                try line(CSVSanitizer.joinRow([
                    r.id.uuidString,
                    r.metricID,
                    String(r.value),
                    r.unit,
                    ExportDocument.iso8601Fractional.string(from: r.startDate),
                    ExportDocument.iso8601Fractional.string(from: r.endDate),
                    r.sourceName ?? "",
                    r.sourceBundleID ?? ""
                ]))
            }
            try line("")
        }

        if !document.categoryRecords.isEmpty {
            try line("# SECTION: category")
            try line(CSVSanitizer.joinRow([
                "id", "metricID", "value", "valueLabel", "startDate", "endDate", "sourceName", "sourceBundleID"
            ]))
            for r in document.categoryRecords {
                try line(CSVSanitizer.joinRow([
                    r.id.uuidString,
                    r.metricID,
                    String(r.value),
                    r.valueLabel ?? "",
                    ExportDocument.iso8601Fractional.string(from: r.startDate),
                    ExportDocument.iso8601Fractional.string(from: r.endDate),
                    r.sourceName ?? "",
                    r.sourceBundleID ?? ""
                ]))
            }
            try line("")
        }

        if !document.workouts.isEmpty {
            try line("# SECTION: workouts")
            try line(CSVSanitizer.joinRow([
                "id", "activityType", "activityTypeRaw", "startDate", "endDate", "durationSeconds",
                "totalEnergyBurnedKilocalories", "totalDistanceMeters", "routePointCount", "sourceName"
            ]))
            for w in document.workouts {
                try line(CSVSanitizer.joinRow([
                    w.id.uuidString,
                    w.activityType,
                    String(w.activityTypeRaw),
                    ExportDocument.iso8601Fractional.string(from: w.startDate),
                    ExportDocument.iso8601Fractional.string(from: w.endDate),
                    String(w.duration),
                    w.totalEnergyBurnedKilocalories.map { String($0) } ?? "",
                    w.totalDistanceMeters.map { String($0) } ?? "",
                    String(w.routePoints?.count ?? 0),
                    w.sourceName ?? ""
                ]))
            }
            try line("")
        }

        if !document.electrocardiograms.isEmpty {
            try line("# SECTION: electrocardiograms")
            try line(CSVSanitizer.joinRow([
                "id", "startDate", "endDate", "classification", "averageHeartRate", "samplingFrequency", "voltagePointCount"
            ]))
            for e in document.electrocardiograms {
                try line(CSVSanitizer.joinRow([
                    e.id.uuidString,
                    ExportDocument.iso8601Fractional.string(from: e.startDate),
                    ExportDocument.iso8601Fractional.string(from: e.endDate),
                    e.classification ?? "",
                    e.averageHeartRate.map { String($0) } ?? "",
                    e.samplingFrequency.map { String($0) } ?? "",
                    String(e.voltagePoints?.count ?? 0)
                ]))
            }
            try line("")
        }

        if !document.activitySummaries.isEmpty {
            try line("# SECTION: activitySummaries")
            try line(CSVSanitizer.joinRow([
                "id", "date", "activeEnergyBurned", "activeEnergyBurnedGoal",
                "appleExerciseTime", "appleExerciseTimeGoal", "appleStandHours", "appleStandHoursGoal"
            ]))
            for a in document.activitySummaries {
                try line(CSVSanitizer.joinRow([
                    a.id.uuidString,
                    ExportDocument.iso8601Fractional.string(from: a.date),
                    String(a.activeEnergyBurned),
                    String(a.activeEnergyBurnedGoal),
                    String(a.appleExerciseTime),
                    String(a.appleExerciseTimeGoal),
                    String(a.appleStandHours),
                    String(a.appleStandHoursGoal)
                ]))
            }
            try line("")
        }

        if !document.warnings.isEmpty {
            try line("# SECTION: warnings")
            try line(CSVSanitizer.joinRow(["code", "message", "metricID"]))
            for w in document.warnings {
                try line(CSVSanitizer.joinRow([w.code, w.message, w.metricID ?? ""]))
            }
        }
    }
}
