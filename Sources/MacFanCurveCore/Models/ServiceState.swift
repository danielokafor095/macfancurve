import Foundation

/// Connection and authorization state of the privileged `MacFanCurveHelper` LaunchDaemon.
public enum HelperConnectionStatus: Codable, Sendable, Equatable {
    case connected(version: String)
    case notInstalled
    case disconnected(reason: String)
    case needsUpdate(installedVersion: String, expectedVersion: String)
    case permissionDenied(reason: String)

    public var canControlFans: Bool {
        switch self {
        case .connected, .needsUpdate:
            return true
        case .notInstalled, .disconnected, .permissionDenied:
            return false
        }
    }

    public var isInstalled: Bool {
        if case .notInstalled = self { return false }
        return true
    }

    public var localizedShortStatus: String {
        switch self {
        case .connected: return MacFanCurveL10n.string("helper.status.connected")
        case .notInstalled: return MacFanCurveL10n.string("helper.status.readonly")
        case .disconnected: return MacFanCurveL10n.string("helper.status.disconnected")
        case .needsUpdate: return MacFanCurveL10n.string("helper.status.needs_update")
        case .permissionDenied: return MacFanCurveL10n.string("helper.status.permission_denied")
        }
    }
}

/// The user's currently selected fan control target (independent of any temporary thermal safety override).
public enum ActiveFanSelection: Codable, Sendable, Equatable {
    case preset(UUID)
    case adHoc(FanTargetSpec)

    public var presetID: UUID? {
        if case .preset(let id) = self { return id }
        return nil
    }

    public var adHocTarget: FanTargetSpec? {
        if case .adHoc(let target) = self { return target }
        return nil
    }
}

/// Active emergency thermal protection override state.
public struct ThermalOverrideState: Codable, Sendable, Equatable {
    public let triggeredAt: Date
    public let triggerTempC: Double
    public let currentTempC: Double
    public let thresholdTempC: Double
    public let recoveryTempC: Double
    public let previousSelection: ActiveFanSelection

    public init(
        triggeredAt: Date,
        triggerTempC: Double,
        currentTempC: Double,
        thresholdTempC: Double,
        recoveryTempC: Double,
        previousSelection: ActiveFanSelection
    ) {
        self.triggeredAt = triggeredAt
        self.triggerTempC = triggerTempC
        self.currentTempC = currentTempC
        self.thresholdTempC = thresholdTempC
        self.recoveryTempC = recoveryTempC
        self.previousSelection = previousSelection
    }

    public var reason: String {
        let currentStr = String(format: "%.0f", currentTempC)
        let thresholdStr = String(format: "%.0f", thresholdTempC)
        let recoveryStr = String(format: "%.0f", recoveryTempC)
        return MacFanCurveL10n.format("thermal.override.reason", currentStr, thresholdStr, recoveryStr)
    }
}

/// Source of a detected fan-control conflict.
public enum ConflictSource: Codable, Sendable, Equatable {
    case runningProcess
    case smcStateDrift(expected: String, observed: String)
}

/// Information about a competing fan controller or unexpected SMC state drift.
public struct CompetingControllerInfo: Codable, Sendable, Equatable, Identifiable {
    public var id: String {
        switch source {
        case .runningProcess:
            return "proc-\(processName)-\(pid ?? -1)"
        case .smcStateDrift:
            return "drift-\(processName)"
        }
    }

    public let processName: String
    public let displayName: String
    public let pid: Int32?
    public let source: ConflictSource

    public init(
        processName: String,
        displayName: String,
        pid: Int32? = nil,
        source: ConflictSource = .runningProcess
    ) {
        self.processName = processName
        self.displayName = displayName
        self.pid = pid
        self.source = source
    }
}

/// Domain errors thrown by `FanControlService`, `PresetStore`, and IPC layers.
public enum FanControlError: Error, LocalizedError, Sendable, Equatable {
    case helperNotInstalled
    case helperUnavailable(String)
    case permissionDenied(String)
    case smcReadFailed(String)
    case smcWriteFailed(String)
    case invalidRPM(requested: Int, min: Int, max: Int)
    case invalidFanIndex(Int)
    case invalidPresetName
    case presetNotFound(UUID)
    case cannotDeleteBuiltInPreset
    case cannotModifyBuiltInPresetMode
    case ipcProtocolError(String)
    case timeout
    case unsupportedHardware(String)
    case noFansAvailable

    public var errorDescription: String? {
        switch self {
        case .helperNotInstalled:
            return MacFanCurveL10n.string("error.helper_not_installed", fallback: "Background fan control helper is not installed")
        case .helperUnavailable(let detail):
            return MacFanCurveL10n.format("error.helper_unavailable", fallback: "Unable to connect to background helper: %@", detail)
        case .permissionDenied(let detail):
            return MacFanCurveL10n.format("error.permission_denied", fallback: "Authorization failed: %@", detail)
        case .smcReadFailed(let detail):
            return MacFanCurveL10n.format("error.smc_read_failed", fallback: "Failed to read SMC data: %@", detail)
        case .smcWriteFailed(let detail):
            return MacFanCurveL10n.format("error.smc_write_failed", fallback: "Failed to write target fan speed: %@", detail)
        case .invalidRPM(let requested, let min, let max):
            return MacFanCurveL10n.format("error.invalid_rpm", fallback: "Target speed %d RPM is outside hardware bounds (%d–%d RPM)", requested, min, max)
        case .invalidFanIndex(let idx):
            return MacFanCurveL10n.format("error.invalid_fan_index", fallback: "Invalid fan index: %d", idx)
        case .invalidPresetName:
            return MacFanCurveL10n.string("error.invalid_preset_name", fallback: "Profile name cannot be empty")
        case .presetNotFound:
            return MacFanCurveL10n.string("error.preset_not_found", fallback: "Fan profile not found")
        case .cannotDeleteBuiltInPreset:
            return MacFanCurveL10n.string("error.cannot_delete_builtin", fallback: "Built-in profiles cannot be deleted")
        case .cannotModifyBuiltInPresetMode:
            return MacFanCurveL10n.string("error.cannot_modify_builtin", fallback: "Built-in profile control modes cannot be modified")
        case .ipcProtocolError(let detail):
            return MacFanCurveL10n.format("error.ipc_protocol", fallback: "Helper IPC protocol error: %@", detail)
        case .timeout:
            return MacFanCurveL10n.string("error.timeout", fallback: "Timed out communicating with background helper")
        case .unsupportedHardware(let detail):
            return detail
        case .noFansAvailable:
            return MacFanCurveL10n.string("error.no_fans_available", fallback: "This Mac has no built-in fans")
        }
    }
}

/// Single timestamped temperature history sample for a `SensorCategory` (rolling 24-hour trend).
public struct ThermalHistoryPoint: Codable, Sendable, Equatable, Hashable {
    public let timestamp: Date
    public let celsius: Double

    public init(timestamp: Date, celsius: Double) {
        self.timestamp = timestamp
        self.celsius = celsius
    }
}

/// Immutable 24-hour thermal history payload paired with a monotonic `bucketRevision`
/// that increments ONLY when a 10s/120s history bucket is appended, compacted, pruned, or reset
/// (NOT on sub-10s in-place live tip updates).
public struct ThermalHistorySnapshot: Sendable, Equatable {
    public let series: [SensorCategory: [ThermalHistoryPoint]]
    public let bucketRevision: UInt64

    public static let empty = ThermalHistorySnapshot()

    public init(
        series: [SensorCategory: [ThermalHistoryPoint]] = [:],
        bucketRevision: UInt64 = 0
    ) {
        self.series = series
        self.bucketRevision = bucketRevision
    }

    public subscript(category: SensorCategory) -> [ThermalHistoryPoint]? {
        series[category]
    }

    public var isEmpty: Bool {
        series.isEmpty
    }
}

/// Cohesive observable snapshot emitted by `FanControlService`.
public struct MacFanCurveSnapshot: Sendable, Equatable {
    public let telemetry: TelemetrySnapshot?
    public let thermalHistory: [SensorCategory: [ThermalHistoryPoint]]
    public let thermalHistoryBucketRevision: UInt64
    public let helperStatus: HelperConnectionStatus
    public let activeSelection: ActiveFanSelection
    public let activeCurveStatus: ActiveCurveRuntimeStatus?
    public let thermalOverride: ThermalOverrideState?
    public let conflicts: [CompetingControllerInfo]
    public let lastError: String?
    public let isApplyingCommand: Bool
    public let lastUpdated: Date

    public init(
        telemetry: TelemetrySnapshot? = nil,
        thermalHistory: [SensorCategory: [ThermalHistoryPoint]] = [:],
        thermalHistoryBucketRevision: UInt64 = 0,
        helperStatus: HelperConnectionStatus = .notInstalled,
        activeSelection: ActiveFanSelection = .preset(FanPreset.autoPresetID),
        activeCurveStatus: ActiveCurveRuntimeStatus? = nil,
        thermalOverride: ThermalOverrideState? = nil,
        conflicts: [CompetingControllerInfo] = [],
        lastError: String? = nil,
        isApplyingCommand: Bool = false,
        lastUpdated: Date = Date()
    ) {
        self.telemetry = telemetry
        self.thermalHistory = thermalHistory
        self.thermalHistoryBucketRevision = thermalHistoryBucketRevision
        self.helperStatus = helperStatus
        self.activeSelection = activeSelection
        self.activeCurveStatus = activeCurveStatus
        self.thermalOverride = thermalOverride
        self.conflicts = conflicts
        self.lastError = lastError
        self.isApplyingCommand = isApplyingCommand
        self.lastUpdated = lastUpdated
    }

    public init(
        telemetry: TelemetrySnapshot? = nil,
        thermalHistorySnapshot: ThermalHistorySnapshot,
        helperStatus: HelperConnectionStatus = .notInstalled,
        activeSelection: ActiveFanSelection = .preset(FanPreset.autoPresetID),
        activeCurveStatus: ActiveCurveRuntimeStatus? = nil,
        thermalOverride: ThermalOverrideState? = nil,
        conflicts: [CompetingControllerInfo] = [],
        lastError: String? = nil,
        isApplyingCommand: Bool = false,
        lastUpdated: Date = Date()
    ) {
        self.init(
            telemetry: telemetry,
            thermalHistory: thermalHistorySnapshot.series,
            thermalHistoryBucketRevision: thermalHistorySnapshot.bucketRevision,
            helperStatus: helperStatus,
            activeSelection: activeSelection,
            activeCurveStatus: activeCurveStatus,
            thermalOverride: thermalOverride,
            conflicts: conflicts,
            lastError: lastError,
            isApplyingCommand: isApplyingCommand,
            lastUpdated: lastUpdated
        )
    }

    public var thermalHistorySnapshot: ThermalHistorySnapshot {
        ThermalHistorySnapshot(series: thermalHistory, bucketRevision: thermalHistoryBucketRevision)
    }

    public var activePresetID: UUID? { activeSelection.presetID }
    public var activeAdHocTarget: FanTargetSpec? { activeSelection.adHocTarget }
    public var isThermalOverrideActive: Bool { thermalOverride != nil }
    public var thermalOverrideReason: String? { thermalOverride?.reason }
    public var conflictingApps: [String] {
        var seen = Set<String>()
        return conflicts.compactMap { info in
            guard seen.insert(info.displayName).inserted else { return nil }
            return info.displayName
        }
    }
}
