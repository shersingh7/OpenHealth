import Foundation

/// Project a saved selection onto what the chosen format actually writes. This
/// never changes the user's request or adds location consent. CSV uses optional
/// point counts but has no sample-metadata columns; GPX only has workout tracks.
struct ExportReadPlan {
    let metricIDs: Set<String>
    let includeMetadata: Bool
    let includeWorkoutRoutes: Bool
    let includeECGWaveforms: Bool

    init(_ request: ExportRequest) {
        var ids = MetricSelectionResolver.resolveMetricIDs(selection: request.selection,
                                                          includeWorkoutRoutes: request.includeWorkoutRoutes)
        if request.format == .gpx {
            ids.formIntersection([HealthMetricCatalogCore.workoutsID, HealthMetricCatalogCore.workoutRoutesID])
        }
        metricIDs = ids
        includeWorkoutRoutes = MetricSelectionResolver.shouldIncludeRoutes(metricIDs: ids, includeWorkoutRoutes: request.includeWorkoutRoutes)
        includeECGWaveforms = request.includeECGWaveforms && ids.contains(HealthMetricCatalogCore.electrocardiogramsID)
        includeMetadata = request.includeMetadata && request.format == .json
    }

    func options(interval: DateInterval, safetyPolicy: ExportSafetyPolicy) -> HealthQueryOptions {
        HealthQueryOptions(metricIDs: metricIDs, interval: interval, includeMetadata: includeMetadata,
                           includeWorkoutRoutes: includeWorkoutRoutes, includeECGWaveforms: includeECGWaveforms,
                           safetyPolicy: safetyPolicy)
    }
}

/// Pure selection rules for which HealthKit metrics and location-bearing data to read.
/// Explicit selections never expand to workouts/routes solely because a route toggle is on.
public enum MetricSelectionResolver {
    // Immutable catalog projections are shared across UI validation, planning and automations.
    private static let allWithoutRoutes = HealthMetricCatalogCore.supportedQuantityIDs
        .union(HealthMetricCatalogCore.supportedCategoryIDs)
        .union([HealthMetricCatalogCore.workoutsID, HealthMetricCatalogCore.electrocardiogramsID,
                HealthMetricCatalogCore.activitySummariesID])
    private static let allWithRoutes = allWithoutRoutes.union([HealthMetricCatalogCore.workoutRoutesID])

    /// Resolves the metric ID set for a request.
    /// `.allDetected` is treated as **all supported** catalog types (truthful behavior; not a live detection scan).
    public static func resolveMetricIDs(
        selection: ExportRequest.Selection,
        includeWorkoutRoutes: Bool
    ) -> Set<String> {
        switch selection {
        case .allDetected:
            return includeWorkoutRoutes ? allWithRoutes : allWithoutRoutes
        case .explicit(let ids):
            return ids
        }
    }

    /// Workouts are queried only when workouts or routes appear in the resolved metric set.
    public static func shouldQueryWorkouts(metricIDs: Set<String>) -> Bool {
        metricIDs.contains(HealthMetricCatalogCore.workoutsID)
            || metricIDs.contains(HealthMetricCatalogCore.workoutRoutesID)
    }

    /// Route (location) data is included only when routes are selected, or when the
    /// deliberate route toggle is on **and** workouts are part of the selection.
    public static func shouldIncludeRoutes(
        metricIDs: Set<String>,
        includeWorkoutRoutes: Bool
    ) -> Bool {
        if metricIDs.contains(HealthMetricCatalogCore.workoutRoutesID) {
            return true
        }
        return includeWorkoutRoutes && metricIDs.contains(HealthMetricCatalogCore.workoutsID)
    }
}
