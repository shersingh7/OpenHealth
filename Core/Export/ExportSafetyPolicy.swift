import Foundation

/// Product-level query and accumulation budgets.
///
/// These are conservative product limits, **not** empirically verified mobile-memory
/// guarantees. The file writers are incremental, but the input snapshot and
/// individual records can still be large. A sample cap is not a byte budget.
public struct ExportSafetyPolicy: Sendable, Equatable {
    /// Maximum quantity + category + workout + ECG + activity-summary records.
    public var maxSerializedRecords: Int
    /// Maximum ECG voltage points across the entire export.
    public var maxECGVoltagePoints: Int
    /// Maximum workout-route coordinate points across the entire export.
    public var maxRoutePoints: Int

    public init(
        maxSerializedRecords: Int = ExportSafetyPolicy.defaultMaxSerializedRecords,
        maxECGVoltagePoints: Int = ExportSafetyPolicy.defaultMaxECGVoltagePoints,
        maxRoutePoints: Int = ExportSafetyPolicy.defaultMaxRoutePoints
    ) {
        self.maxSerializedRecords = maxSerializedRecords
        self.maxECGVoltagePoints = maxECGVoltagePoints
        self.maxRoutePoints = maxRoutePoints
    }

    /// Conservative default. Individual records and metadata are variable-sized;
    /// this is a count cap, not a byte cap.
    public static let defaultMaxSerializedRecords = 20_000
    public static let defaultMaxECGVoltagePoints = 30_000
    public static let defaultMaxRoutePoints = 15_000

    public static let `default` = ExportSafetyPolicy()

    public var userFacingLimitSummary: String {
        "Product limits (not a memory guarantee): \(maxSerializedRecords) records, \(maxECGVoltagePoints) ECG voltage points, \(maxRoutePoints) route points. Shorten the date range or disable waveforms/routes if an export is rejected."
    }

    public func guidance(for request: ExportRequest) -> [String] {
        var messages: [String] = []
        let plan = ExportReadPlan(request)
        if case .allTime = request.range {
            messages.append(
                "All Time can exceed the record budget (\(maxSerializedRecords) records). Prefer a shorter range. The selection is not changed automatically."
            )
        }
        if plan.includeECGWaveforms {
            messages.append(
                "ECG waveforms can exceed the voltage-point budget (\(maxECGVoltagePoints) points). Disable waveforms or shorten the range if the export is rejected."
            )
        }
        if plan.includeWorkoutRoutes {
            messages.append(
                "Workout routes can exceed the route-point budget (\(maxRoutePoints) points). Disable routes or shorten the range if the export is rejected."
            )
        }
        return messages
    }

    /// Secondary defense for any data source, including fakes. Does not silently truncate.
    public func evaluate(snapshot: HealthDataSnapshot) throws {
        let records = snapshot.totalRecordCount
        if records > maxSerializedRecords {
            throw ExportSafetyError.serializedRecordBudgetExceeded(
                count: records,
                limit: maxSerializedRecords
            )
        }
        let ecgPoints = snapshot.electrocardiograms.reduce(0) { $0 + ($1.voltagePoints?.count ?? 0) }
        if ecgPoints > maxECGVoltagePoints {
            throw ExportSafetyError.ecgVoltagePointBudgetExceeded(
                count: ecgPoints,
                limit: maxECGVoltagePoints
            )
        }
        let routePoints = snapshot.workouts.reduce(0) { $0 + ($1.routePoints?.count ?? 0) }
        if routePoints > maxRoutePoints {
            throw ExportSafetyError.routePointBudgetExceeded(
                count: routePoints,
                limit: maxRoutePoints
            )
        }
    }
}

public enum ExportSafetyError: Error, Equatable, LocalizedError {
    case serializedRecordBudgetExceeded(count: Int, limit: Int)
    case ecgVoltagePointBudgetExceeded(count: Int, limit: Int)
    case routePointBudgetExceeded(count: Int, limit: Int)

    public var errorDescription: String? {
        switch self {
        case .serializedRecordBudgetExceeded(let count, let limit):
            return "Export exceeds the record budget (\(count) records, limit \(limit)). Shorten the date range or select fewer types."
        case .ecgVoltagePointBudgetExceeded(let count, let limit):
            return "Export exceeds the ECG voltage-point budget (\(count) points, limit \(limit)). Disable ECG waveforms or shorten the date range."
        case .routePointBudgetExceeded(let count, let limit):
            return "Export exceeds the route-point budget (\(count) points, limit \(limit)). Disable workout routes or shorten the date range."
        }
    }
}

/// Shared remaining-budget tracker so concurrent or serial reads cannot exceed the global cap.
public actor ExportBudgetTracker {
    private let policy: ExportSafetyPolicy
    private var remainingRecords: Int
    private var remainingECGPoints: Int
    private var remainingRoutePoints: Int

    public init(policy: ExportSafetyPolicy) {
        self.policy = policy
        self.remainingRecords = policy.maxSerializedRecords
        self.remainingECGPoints = policy.maxECGVoltagePoints
        self.remainingRoutePoints = policy.maxRoutePoints
    }

    /// Finite HealthKit sample-query limit: remaining + 1 so overflow is observable.
    public func sampleQueryLimit() -> Int {
        remainingRecords + 1
    }

    public func remainingRoutePointAllowance() -> Int {
        remainingRoutePoints
    }

    public func remainingECGPointAllowance() -> Int {
        remainingECGPoints
    }

    public func consumeRecords(_ count: Int) throws {
        if count > remainingRecords {
            throw ExportSafetyError.serializedRecordBudgetExceeded(
                count: policy.maxSerializedRecords - remainingRecords + count,
                limit: policy.maxSerializedRecords
            )
        }
        remainingRecords -= count
    }

    public func consumeECGPoints(_ count: Int) throws {
        if count > remainingECGPoints {
            throw ExportSafetyError.ecgVoltagePointBudgetExceeded(
                count: policy.maxECGVoltagePoints - remainingECGPoints + count,
                limit: policy.maxECGVoltagePoints
            )
        }
        remainingECGPoints -= count
    }

    public func consumeRoutePoints(_ count: Int) throws {
        if count > remainingRoutePoints {
            throw ExportSafetyError.routePointBudgetExceeded(
                count: policy.maxRoutePoints - remainingRoutePoints + count,
                limit: policy.maxRoutePoints
            )
        }
        remainingRoutePoints -= count
    }
}
