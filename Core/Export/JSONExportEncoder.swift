import Foundation

public enum JSONExportEncoder {
    /// Stream the v1 envelope and each section's records. Foundation still owns
    /// all value escaping, dates and nested Codable fields. Peak encoding storage
    /// depends on the largest single record (including its optional route/ECG points).
    public static func encode(_ document: ExportDocument, to url: URL) throws {
        let encoder = makeEncoder(prettyPrinted: false)
        try BufferedArtifactWriter.withFile(at: url) { writer in
            func value<T: Encodable>(_ value: T) throws {
                try writer.write(encoder.encode(value))
            }
            func section<T: Encodable>(_ items: [T]) throws {
                try writer.write("[")
                for (i, item) in items.enumerated() {
                    try writer.write(i == 0 ? "\n    " : ",\n    ")
                    try value(item)
                }
                try writer.write(items.isEmpty ? "]" : "\n  ]")
            }

            try writer.write("{\n")
            for (i, key) in ExportDocument.CodingKeys.allCases.enumerated() {
                if i > 0 { try writer.write(",\n") }
                try writer.write("  \"\(key.rawValue)\": ")
                switch key {
                case .schemaVersion: try value(document.schemaVersion)
                case .exportID: try value(document.exportID)
                case .generatedAt: try value(document.generatedAt)
                case .appVersion: try value(document.appVersion)
                case .requestedRange: try value(document.requestedRange)
                case .includedMetricIDs: try value(document.includedMetricIDs)
                case .quantityRecords: try section(document.quantityRecords)
                case .categoryRecords: try section(document.categoryRecords)
                case .workouts: try section(document.workouts)
                case .electrocardiograms: try section(document.electrocardiograms)
                case .activitySummaries: try section(document.activitySummaries)
                case .warnings: try section(document.warnings)
                }
            }
            try writer.write("\n}")
        }
    }

    public static func decode(from url: URL) throws -> ExportDocument {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { dec in
            let c = try dec.singleValueContainer()
            let string = try c.decode(String.self)
            if let d = ExportDocument.iso8601Fractional.date(from: string) {
                return d
            }
            let fallback = ISO8601DateFormatter()
            fallback.formatOptions = [.withInternetDateTime]
            if let d = fallback.date(from: string) {
                return d
            }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid ISO-8601 date")
        }
        return try decoder.decode(ExportDocument.self, from: data)
    }

    /// Explicit in-memory API; the app's delivery path never calls this.
    public static func encodeToData(_ document: ExportDocument) throws -> Data {
        try makeEncoder(prettyPrinted: true).encode(document)
    }

    private static func makeEncoder(prettyPrinted: Bool) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = prettyPrinted ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, enc in
            var c = enc.singleValueContainer()
            try c.encode(ExportDocument.iso8601Fractional.string(from: date))
        }
        return encoder
    }
}
