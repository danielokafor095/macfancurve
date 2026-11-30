import MacFanCurveCore
import Foundation
import Observation

/// Per-category observable live telemetry state so each `BentoSensorGroupCard` isolates its own
/// high-frequency temperature, chart history, and sensor-grid updates without invalidating sibling
/// cards or static card chrome.
@MainActor
@Observable
final class ThermalCategoryLiveState {
    let category: SensorCategory

    var groupTitle: String
    var isCollapsible: Bool
    var group: ThermalSensorGroup
    var averageCelsius: Double
    var maxCelsius: Double
    var historyPoints: [ThermalHistoryPoint]
    var historyBucketRevision: UInt64
    var referenceDate: Date

    init(
        group: ThermalSensorGroup,
        historyPoints: [ThermalHistoryPoint],
        historyBucketRevision: UInt64,
        referenceDate: Date
    ) {
        self.category = group.category
        self.groupTitle = group.title
        self.isCollapsible = group.isCollapsible
        self.group = group
        self.averageCelsius = group.averageCelsius
        self.maxCelsius = group.maxCelsius
        self.historyPoints = historyPoints
        self.historyBucketRevision = historyBucketRevision
        self.referenceDate = referenceDate
    }

    func update(
        group nextGroup: ThermalSensorGroup,
        historyPoints nextHistory: [ThermalHistoryPoint],
        historyBucketRevision nextRevision: UInt64,
        referenceDate nextReferenceDate: Date
    ) {
        if groupTitle != nextGroup.title {
            groupTitle = nextGroup.title
        }
        if isCollapsible != nextGroup.isCollapsible {
            isCollapsible = nextGroup.isCollapsible
        }
        if group != nextGroup {
            group = nextGroup
        }
        if averageCelsius != nextGroup.averageCelsius {
            averageCelsius = nextGroup.averageCelsius
        }
        if maxCelsius != nextGroup.maxCelsius {
            maxCelsius = nextGroup.maxCelsius
        }
        if historyBucketRevision != nextRevision {
            historyBucketRevision = nextRevision
        }
        if historyPoints != nextHistory {
            historyPoints = nextHistory
        }
        if referenceDate != nextReferenceDate {
            referenceDate = nextReferenceDate
        }
    }
}

/// Isolated high-frequency (`2s`) live telemetry observable store held as a `let` reference on
/// `MacFanCurveViewModel`. Only dedicated small leaf views subscribe to properties on this object,
/// preventing 2s sensor polls from invalidating static sidebar rows, settings pickers, curve
/// controls, or page headers.
@MainActor
@Observable
final class MacFanCurveLiveTelemetry {
    var telemetry: TelemetrySnapshot?
    var thermalHistory: [SensorCategory: [ThermalHistoryPoint]]
    var thermalHistoryBucketRevision: UInt64
    var activeCurveStatus: ActiveCurveRuntimeStatus?
    var lastUpdated: Date
    var hasThermalSnapshot: Bool
    var sensorCategories: [SensorCategory]

    @ObservationIgnored private var categoryStates: [SensorCategory: ThermalCategoryLiveState] = [:]

    init(snapshot: MacFanCurveSnapshot) {
        let bucketRevision = snapshot.thermalHistoryBucketRevision
        self.telemetry = snapshot.telemetry
        self.thermalHistory = snapshot.thermalHistory
        self.thermalHistoryBucketRevision = bucketRevision
        self.activeCurveStatus = snapshot.activeCurveStatus
        self.lastUpdated = snapshot.lastUpdated
        self.hasThermalSnapshot = snapshot.telemetry != nil
        let initialGroups = snapshot.telemetry?.thermal.sensorGroups ?? []
        self.sensorCategories = initialGroups.map(\.category)
        let refDate = snapshot.telemetry?.timestamp ?? snapshot.lastUpdated
        for group in initialGroups {
            categoryStates[group.category] = ThermalCategoryLiveState(
                group: group,
                historyPoints: snapshot.thermalHistory[group.category] ?? [],
                historyBucketRevision: bucketRevision,
                referenceDate: refDate
            )
        }
    }

    var thermalHistorySnapshot: ThermalHistorySnapshot {
        ThermalHistorySnapshot(series: thermalHistory, bucketRevision: thermalHistoryBucketRevision)
    }

    var fans: [FanInfo] {
        telemetry?.fans ?? []
    }

    var thermal: ThermalSnapshot? {
        telemetry?.thermal
    }

    var thermalReferenceDate: Date {
        telemetry?.timestamp ?? lastUpdated
    }

    func thermalHistory(for category: SensorCategory) -> [ThermalHistoryPoint] {
        thermalHistory[category] ?? []
    }

    func categoryState(for category: SensorCategory) -> ThermalCategoryLiveState? {
        categoryStates[category]
    }

    func update(from snapshot: MacFanCurveSnapshot) {
        let bucketRevision = snapshot.thermalHistoryBucketRevision
        if telemetry != snapshot.telemetry {
            telemetry = snapshot.telemetry
        }
        if thermalHistoryBucketRevision != bucketRevision {
            thermalHistoryBucketRevision = bucketRevision
        }
        if thermalHistory != snapshot.thermalHistory {
            thermalHistory = snapshot.thermalHistory
        }
        if activeCurveStatus != snapshot.activeCurveStatus {
            activeCurveStatus = snapshot.activeCurveStatus
        }
        if lastUpdated != snapshot.lastUpdated {
            lastUpdated = snapshot.lastUpdated
        }

        let nextHasThermal = snapshot.telemetry != nil
        if hasThermalSnapshot != nextHasThermal {
            hasThermalSnapshot = nextHasThermal
        }

        let groups = snapshot.telemetry?.thermal.sensorGroups ?? []
        let nextCategories = groups.map(\.category)
        if sensorCategories != nextCategories {
            sensorCategories = nextCategories
        }

        let refDate = snapshot.telemetry?.timestamp ?? snapshot.lastUpdated
        var activeCategories = Set<SensorCategory>()
        activeCategories.reserveCapacity(groups.count)
        for group in groups {
            activeCategories.insert(group.category)
            let points = snapshot.thermalHistory[group.category] ?? []
            if let existing = categoryStates[group.category] {
                existing.update(
                    group: group,
                    historyPoints: points,
                    historyBucketRevision: bucketRevision,
                    referenceDate: refDate
                )
            } else {
                categoryStates[group.category] = ThermalCategoryLiveState(
                    group: group,
                    historyPoints: points,
                    historyBucketRevision: bucketRevision,
                    referenceDate: refDate
                )
            }
        }
        if categoryStates.count != activeCategories.count {
            for category in Array(categoryStates.keys) where !activeCategories.contains(category) {
                categoryStates.removeValue(forKey: category)
            }
        }
    }
}
