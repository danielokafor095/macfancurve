import Foundation
import SMCKit

/// Hardware control mode reported for an individual fan.
public enum FanControlMode: String, Codable, Sendable, Equatable, Hashable {
    case auto
    case manual

    public var localizedTitle: String {
        switch self {
        case .auto: return MacFanCurveL10n.string("fan.mode.auto")
        case .manual: return MacFanCurveL10n.string("fan.mode.manual")
        }
    }
}

/// Hardware speed envelope for one fan.
public struct FanHardwareRange: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: Int { index }
    public let index: Int
    public let name: String
    public let rawLabel: String
    public let minRPM: Int
    public let maxRPM: Int

    public init(
        index: Int,
        name: String? = nil,
        rawLabel: String = "",
        minRPM: Int,
        maxRPM: Int,
        fanCount: Int? = nil
    ) {
        self.index = index
        self.rawLabel = rawLabel
        self.name = name ?? FanInfo.localizedFanName(index: index, rawLabel: rawLabel, fanCount: fanCount)
        self.minRPM = min(minRPM, maxRPM)
        self.maxRPM = max(minRPM, maxRPM)
    }

    public func clamp(_ rpm: Int) -> Int {
        min(max(rpm, minRPM), maxRPM)
    }
}

/// Hardware profile describing the Apple Silicon Mac model, chip display name, CPU/GPU/SSD metadata, and fan envelopes (`0`, `1`, `2`, `3+` fans).
public struct HardwareProfile: Codable, Sendable, Equatable {
    public let modelIdentifier: String
    public let chipDisplayName: String
    public let cpuCoreTopologyLabel: String?
    public let cpuPerformanceCoreCount: Int?
    public let cpuEfficiencyCoreCount: Int?
    public let cpuTotalCoreCount: Int?
    public let gpuCoreCount: Int?
    public let gpuModelName: String?
    public let ssdModelName: String?
    public let ssdCapacityBytes: UInt64?
    public let fanRanges: [FanHardwareRange]

    public var fanCount: Int { fanRanges.count }
    public var hasFans: Bool { !fanRanges.isEmpty }
    public var hasMultipleFans: Bool { fanRanges.count > 1 }
    public var commonMinRPM: Int { fanRanges.map(\.minRPM).min() ?? 1200 }
    public var commonMaxRPM: Int { fanRanges.map(\.maxRPM).max() ?? 6000 }

    public init(
        modelIdentifier: String,
        chipDisplayName: String = "",
        cpuCoreTopologyLabel: String? = nil,
        cpuPerformanceCoreCount: Int? = nil,
        cpuEfficiencyCoreCount: Int? = nil,
        cpuTotalCoreCount: Int? = nil,
        gpuCoreCount: Int? = nil,
        gpuModelName: String? = nil,
        ssdModelName: String? = nil,
        ssdCapacityBytes: UInt64? = nil,
        fanRanges: [FanHardwareRange]
    ) {
        let resolvedCores = AppleSiliconChipInfo.resolvedCoreCounts(
            topologyLabel: cpuCoreTopologyLabel,
            performance: cpuPerformanceCoreCount,
            efficiency: cpuEfficiencyCoreCount,
            total: cpuTotalCoreCount
        )
        self.modelIdentifier = modelIdentifier
        self.chipDisplayName = chipDisplayName
        self.cpuCoreTopologyLabel = cpuCoreTopologyLabel
        self.cpuPerformanceCoreCount = resolvedCores.performance
        self.cpuEfficiencyCoreCount = resolvedCores.efficiency
        self.cpuTotalCoreCount = resolvedCores.total
        self.gpuCoreCount = gpuCoreCount
        self.gpuModelName = gpuModelName
        self.ssdModelName = ssdModelName
        self.ssdCapacityBytes = ssdCapacityBytes
        self.fanRanges = fanRanges.sorted { $0.index < $1.index }
    }

    private enum CodingKeys: String, CodingKey {
        case modelIdentifier, chipDisplayName, cpuCoreTopologyLabel
        case cpuPerformanceCoreCount, cpuEfficiencyCoreCount, cpuTotalCoreCount
        case gpuCoreCount, gpuModelName, ssdModelName, ssdCapacityBytes
        case fanRanges
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let topologyLabel = try container.decodeIfPresent(String.self, forKey: .cpuCoreTopologyLabel)
        let decodedPerf = try container.decodeIfPresent(Int.self, forKey: .cpuPerformanceCoreCount)
        let decodedEff = try container.decodeIfPresent(Int.self, forKey: .cpuEfficiencyCoreCount)
        let decodedTotal = try container.decodeIfPresent(Int.self, forKey: .cpuTotalCoreCount)
        let resolvedCores = AppleSiliconChipInfo.resolvedCoreCounts(
            topologyLabel: topologyLabel,
            performance: decodedPerf,
            efficiency: decodedEff,
            total: decodedTotal
        )
        self.modelIdentifier = try container.decode(String.self, forKey: .modelIdentifier)
        self.chipDisplayName = try container.decodeIfPresent(String.self, forKey: .chipDisplayName) ?? ""
        self.cpuCoreTopologyLabel = topologyLabel
        self.cpuPerformanceCoreCount = resolvedCores.performance
        self.cpuEfficiencyCoreCount = resolvedCores.efficiency
        self.cpuTotalCoreCount = resolvedCores.total
        self.gpuCoreCount = try container.decodeIfPresent(Int.self, forKey: .gpuCoreCount)
        self.gpuModelName = try container.decodeIfPresent(String.self, forKey: .gpuModelName)
        self.ssdModelName = try container.decodeIfPresent(String.self, forKey: .ssdModelName)
        self.ssdCapacityBytes = try container.decodeIfPresent(UInt64.self, forKey: .ssdCapacityBytes)
        let decodedRanges = try container.decode([FanHardwareRange].self, forKey: .fanRanges)
        self.fanRanges = decodedRanges.sorted { $0.index < $1.index }
    }

    public func range(for fanIndex: Int) -> FanHardwareRange? {
        fanRanges.first { $0.index == fanIndex }
    }

    /// Creates a 0-fan (fanless) profile such as MacBook Air M1–M4.
    public static func fanless(
        modelIdentifier: String,
        chipDisplayName: String = "Apple Silicon",
        cpuCoreTopologyLabel: String? = nil,
        cpuPerformanceCoreCount: Int? = nil,
        cpuEfficiencyCoreCount: Int? = nil,
        cpuTotalCoreCount: Int? = nil,
        gpuCoreCount: Int? = nil,
        gpuModelName: String? = nil,
        ssdModelName: String? = nil,
        ssdCapacityBytes: UInt64? = nil
    ) -> HardwareProfile {
        HardwareProfile(
            modelIdentifier: modelIdentifier,
            chipDisplayName: chipDisplayName,
            cpuCoreTopologyLabel: cpuCoreTopologyLabel,
            cpuPerformanceCoreCount: cpuPerformanceCoreCount,
            cpuEfficiencyCoreCount: cpuEfficiencyCoreCount,
            cpuTotalCoreCount: cpuTotalCoreCount,
            gpuCoreCount: gpuCoreCount,
            gpuModelName: gpuModelName,
            ssdModelName: ssdModelName,
            ssdCapacityBytes: ssdCapacityBytes,
            fanRanges: []
        )
    }
}

/// Live telemetry for a single system fan.
public struct FanInfo: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: Int { index }
    public let index: Int
    public let name: String
    public let rawLabel: String
    public let actualRPM: Int
    public let minRPM: Int
    public let maxRPM: Int
    public let targetRPM: Int
    public let mode: FanControlMode

    public init(
        index: Int,
        name: String? = nil,
        rawLabel: String = "",
        actualRPM: Int,
        minRPM: Int,
        maxRPM: Int,
        targetRPM: Int,
        mode: FanControlMode,
        fanCount: Int? = nil
    ) {
        self.index = index
        self.rawLabel = rawLabel
        self.name = name ?? Self.localizedFanName(index: index, rawLabel: rawLabel, fanCount: fanCount)
        self.actualRPM = max(0, actualRPM)
        self.minRPM = min(minRPM, maxRPM)
        self.maxRPM = max(minRPM, maxRPM)
        self.targetRPM = max(0, targetRPM)
        self.mode = mode
    }

    /// Fraction of max RPM in `0...1` (Apple Silicon fans may legitimately report 0 RPM at idle).
    public var speedFraction: Double {
        guard maxRPM > 0 else { return 0 }
        return min(max(Double(actualRPM) / Double(maxRPM), 0), 1)
    }

    /// Target fraction of max RPM in `0...1`.
    public var targetFraction: Double {
        guard maxRPM > 0 else { return 0 }
        return min(max(Double(targetRPM) / Double(maxRPM), 0), 1)
    }

    public var speedPercentage: Int {
        Int((speedFraction * 100.0).rounded())
    }

    public var isStopped: Bool {
        actualRPM < 50
    }

    public var hardwareRange: FanHardwareRange {
        FanHardwareRange(index: index, name: name, rawLabel: rawLabel, minRPM: minRPM, maxRPM: maxRPM)
    }

    /// Topology-aware localized fan naming:
    /// - 1 fan -> `内置风扇` / `Built-in Fan`
    /// - 2 fans -> `左侧风扇`/`右侧风扇` or `Left Fan`/`Right Fan`
    /// - 3+ fans -> optional hardware `F{i}ID` label if present, else `风扇 N` / `Fan N`
    public static func localizedFanName(index: Int, rawLabel: String, fanCount: Int? = nil) -> String {
        let trimmed = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()

        if fanCount == 1 { return MacFanCurveL10n.string("fan.name.builtin", fallback: "Built-in Fan") }

        if let fanCount, fanCount >= 3 {
            if !trimmed.isEmpty, !isGenericFallbackLabel(lower) { return trimmed }
            return MacFanCurveL10n.format("fan.name.numbered", fallback: "Fan %d", index + 1)
        }

        if fanCount == 2 || (fanCount == nil && index < 2) {
            if lower.contains("left") { return MacFanCurveL10n.string("fan.name.left", fallback: "Left Fan") }
            if lower.contains("right") { return MacFanCurveL10n.string("fan.name.right", fallback: "Right Fan") }
            return MacFanCurveL10n.string(index == 0 ? "fan.name.left" : "fan.name.right", fallback: index == 0 ? "Left Fan" : "Right Fan")
        }

        if !trimmed.isEmpty, !isGenericFallbackLabel(lower) { return trimmed }
        return MacFanCurveL10n.format("fan.name.numbered", fallback: "Fan %d", index + 1)
    }

    private static func isGenericFallbackLabel(_ lowerLabel: String) -> Bool {
        if lowerLabel.isEmpty || lowerLabel == "main" || lowerLabel == "built-in"
            || lowerLabel == "left side" || lowerLabel == "right side"
        {
            return true
        }
        if lowerLabel.hasPrefix("fan ") {
            let suffix = lowerLabel.dropFirst(4)
            return !suffix.isEmpty && suffix.allSatisfy(\.isNumber)
        }
        return false
    }

    public init(smcReading: SMCFanReading, fanCount: Int? = nil) {
        self.init(
            index: smcReading.index,
            rawLabel: smcReading.label,
            actualRPM: smcReading.actualRPM,
            minRPM: smcReading.minRPM,
            maxRPM: smcReading.maxRPM,
            targetRPM: smcReading.targetRPM,
            mode: smcReading.isManual ? .manual : .auto,
            fanCount: fanCount
        )
    }
}

/// High-level temperature sensor category.
public enum SensorCategory: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case soc
    case cpu
    case gpu
    case battery
    case storage
    case ambient
    case other

    public var localizedTitle: String {
        switch self {
        case .soc: return MacFanCurveL10n.string("thermal.category.short.soc")
        case .cpu: return MacFanCurveL10n.string("thermal.category.short.cpu")
        case .gpu: return MacFanCurveL10n.string("thermal.category.short.gpu")
        case .battery: return MacFanCurveL10n.string("thermal.category.short.battery")
        case .storage: return MacFanCurveL10n.string("thermal.category.short.storage")
        case .ambient: return MacFanCurveL10n.string("thermal.category.short.ambient")
        case .other: return MacFanCurveL10n.string("thermal.category.short.other")
        }
    }

    public init(smcKind: SMCTemperatureReading.Kind) {
        switch smcKind {
        case .soc: self = .soc
        case .cpu: self = .cpu
        case .gpu: self = .gpu
        case .battery: self = .battery
        case .storage: self = .storage
        case .ambient: self = .ambient
        case .other: self = .other
        }
    }
}

/// Single hardware thermal sensor sample.
public struct ThermalSensorReading: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let category: SensorCategory
    public let celsius: Double

    public init(id: String, name: String, category: SensorCategory, celsius: Double) {
        self.id = id
        self.name = name
        self.category = category
        self.celsius = celsius
    }

    public init(smcReading: SMCTemperatureReading) {
        self.init(
            id: smcReading.id,
            name: smcReading.name,
            category: SensorCategory(smcKind: smcReading.kind),
            celsius: smcReading.celsius
        )
    }
}

/// Semantic temperature band for UI badges and thermal cues.
public enum ThermalLevel: String, Codable, Sendable, Equatable, Hashable {
    case cool
    case normal
    case warm
    case hot

    public static func from(celsius: Double?, warmThreshold: Double = 75, hotThreshold: Double = 90) -> ThermalLevel {
        guard let celsius else { return .normal }
        if celsius >= hotThreshold { return .hot }
        if celsius >= warmThreshold { return .warm }
        if celsius < 55 { return .cool }
        return .normal
    }
}

/// Complete live hardware telemetry reading at a point in time.
public struct TelemetrySnapshot: Codable, Sendable, Equatable {
    public let timestamp: Date
    public let hardwareModel: String
    public let chipDisplayName: String
    public let cpuCoreTopologyLabel: String?
    public let cpuPerformanceCoreCount: Int?
    public let cpuEfficiencyCoreCount: Int?
    public let cpuTotalCoreCount: Int?
    public let gpuCoreCount: Int?
    public let gpuModelName: String?
    public let ssdModelName: String?
    public let ssdCapacityBytes: UInt64?
    public let fans: [FanInfo]
    public let thermal: ThermalSnapshot
    public let forceTestEnabled: Bool?

    public init(
        timestamp: Date = Date(),
        hardwareModel: String,
        chipDisplayName: String = "",
        cpuCoreTopologyLabel: String? = nil,
        cpuPerformanceCoreCount: Int? = nil,
        cpuEfficiencyCoreCount: Int? = nil,
        cpuTotalCoreCount: Int? = nil,
        gpuCoreCount: Int? = nil,
        gpuModelName: String? = nil,
        ssdModelName: String? = nil,
        ssdCapacityBytes: UInt64? = nil,
        fans: [FanInfo],
        thermal: ThermalSnapshot,
        forceTestEnabled: Bool? = nil
    ) {
        let resolvedCores = AppleSiliconChipInfo.resolvedCoreCounts(
            topologyLabel: cpuCoreTopologyLabel,
            performance: cpuPerformanceCoreCount,
            efficiency: cpuEfficiencyCoreCount,
            total: cpuTotalCoreCount
        )
        self.timestamp = timestamp
        self.hardwareModel = hardwareModel
        self.chipDisplayName = chipDisplayName
        self.cpuCoreTopologyLabel = cpuCoreTopologyLabel
        self.cpuPerformanceCoreCount = resolvedCores.performance
        self.cpuEfficiencyCoreCount = resolvedCores.efficiency
        self.cpuTotalCoreCount = resolvedCores.total
        self.gpuCoreCount = gpuCoreCount
        self.gpuModelName = gpuModelName
        self.ssdModelName = ssdModelName
        self.ssdCapacityBytes = ssdCapacityBytes
        self.fans = fans.sorted { $0.index < $1.index }
        self.thermal = thermal
        self.forceTestEnabled = forceTestEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case timestamp, hardwareModel, chipDisplayName, cpuCoreTopologyLabel
        case cpuPerformanceCoreCount, cpuEfficiencyCoreCount, cpuTotalCoreCount
        case gpuCoreCount, gpuModelName, ssdModelName, ssdCapacityBytes
        case fans, thermal, forceTestEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let topologyLabel = try container.decodeIfPresent(String.self, forKey: .cpuCoreTopologyLabel)
        let decodedPerf = try container.decodeIfPresent(Int.self, forKey: .cpuPerformanceCoreCount)
        let decodedEff = try container.decodeIfPresent(Int.self, forKey: .cpuEfficiencyCoreCount)
        let decodedTotal = try container.decodeIfPresent(Int.self, forKey: .cpuTotalCoreCount)
        let resolvedCores = AppleSiliconChipInfo.resolvedCoreCounts(
            topologyLabel: topologyLabel,
            performance: decodedPerf,
            efficiency: decodedEff,
            total: decodedTotal
        )
        self.timestamp = try container.decode(Date.self, forKey: .timestamp)
        self.hardwareModel = try container.decode(String.self, forKey: .hardwareModel)
        self.chipDisplayName = try container.decodeIfPresent(String.self, forKey: .chipDisplayName) ?? ""
        self.cpuCoreTopologyLabel = topologyLabel
        self.cpuPerformanceCoreCount = resolvedCores.performance
        self.cpuEfficiencyCoreCount = resolvedCores.efficiency
        self.cpuTotalCoreCount = resolvedCores.total
        self.gpuCoreCount = try container.decodeIfPresent(Int.self, forKey: .gpuCoreCount)
        self.gpuModelName = try container.decodeIfPresent(String.self, forKey: .gpuModelName)
        self.ssdModelName = try container.decodeIfPresent(String.self, forKey: .ssdModelName)
        self.ssdCapacityBytes = try container.decodeIfPresent(UInt64.self, forKey: .ssdCapacityBytes)
        let decodedFans = try container.decode([FanInfo].self, forKey: .fans)
        self.fans = decodedFans.sorted { $0.index < $1.index }
        self.thermal = try container.decode(ThermalSnapshot.self, forKey: .thermal)
        self.forceTestEnabled = try container.decodeIfPresent(Bool.self, forKey: .forceTestEnabled)
    }

    public var hasFans: Bool { !fans.isEmpty }

    public var averageRPM: Int {
        guard !fans.isEmpty else { return 0 }
        let sum = fans.reduce(0) { $0 + $1.actualRPM }
        return Int((Double(sum) / Double(fans.count)).rounded())
    }

    public var maxActualRPM: Int { fans.map(\.actualRPM).max() ?? 0 }
    public var isAnyFanManual: Bool { fans.contains { $0.mode == .manual } }

    public var hardwareProfile: HardwareProfile {
        HardwareProfile(
            modelIdentifier: hardwareModel,
            chipDisplayName: chipDisplayName,
            cpuCoreTopologyLabel: cpuCoreTopologyLabel,
            cpuPerformanceCoreCount: cpuPerformanceCoreCount,
            cpuEfficiencyCoreCount: cpuEfficiencyCoreCount,
            cpuTotalCoreCount: cpuTotalCoreCount,
            gpuCoreCount: gpuCoreCount,
            gpuModelName: gpuModelName,
            ssdModelName: ssdModelName,
            ssdCapacityBytes: ssdCapacityBytes,
            fanRanges: fans.map(\.hardwareRange)
        )
    }
}
