import Foundation

public enum GPXExportEncoder {
    public enum Error: Swift.Error, Equatable, LocalizedError {
        case noRouteData
        case writeFailed

        public var errorDescription: String? {
            switch self {
            case .noRouteData: return "No workout route points available for GPX export."
            case .writeFailed: return "Failed to write GPX file."
            }
        }
    }

    /// Encode only workouts with routes; retain the original file-encoder API.
    public static func encode(workouts: [WorkoutRecord], to url: URL, creator: String = "OpenHealth") throws {
        _ = try writeTracks(workouts: workouts, to: url, creator: creator)
    }

    /// Return the number of published tracks, not the number of input workouts.
    static func writeTracks(workouts: [WorkoutRecord], to url: URL, creator: String = "OpenHealth") throws -> Int {
        try Task.checkCancellation()
        guard let start = workouts.firstIndex(where: { $0.routePoints?.isEmpty == false }) else { throw Error.noRouteData }
        return try BufferedArtifactWriter.withFile(at: url) { writer in
            try writer.write("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n")
            try writer.write("<gpx version=\"1.1\" creator=\"\(XMLSanitizer.escapeAttribute(creator))\" xmlns=\"http://www.topografix.com/GPX/1/1\">\n")
            var tracks = 0
            for workout in workouts[start...] {
                try Task.checkCancellation()
                guard let points = workout.routePoints, !points.isEmpty else { continue }
                let name = XMLSanitizer.escapeText(workout.activityType)
                try writer.write("  <trk>\n    <name>\(name)</name>\n    <type>\(name)</type>\n    <trkseg>\n")
                for point in points {
                    let coordinates = String(format: "      <trkpt lat=\"%.8f\" lon=\"%.8f\">\n", point.latitude, point.longitude)
                    let elevation = point.altitude.map { String(format: "        <ele>%.2f</ele>\n", $0) } ?? ""
                    let timestamp = ExportDocument.iso8601Fractional.string(from: point.timestamp)
                    try writer.write("\(coordinates)\(elevation)        <time>\(timestamp)</time>\n      </trkpt>\n")
                }
                try writer.write("    </trkseg>\n  </trk>\n")
                tracks += 1
            }
            try writer.write("</gpx>\n")
            return tracks
        }
    }
}
