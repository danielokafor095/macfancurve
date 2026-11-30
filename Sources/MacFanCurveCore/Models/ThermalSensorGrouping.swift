import Foundation

/// Logical sub-section within a multi-sensor `ThermalSensorGroup` (e.g., CPU `性能核` and `能效核`).
public struct ThermalSensorSubgroup: Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let title: String
    public let sensors: [ThermalSensorReading]

    public init(id: String, title: String, sensors: [ThermalSensorReading]) {
        self.id = id
        self.title = title
        self.sensors = sensors
    }
}

/// Logical display group of hardware thermal sensors sharing the same `SensorCategory`.
/// Multi-sensor categories (e.g., CPU/GPU die thermal diodes, battery cells, chassis/airflow sensors)
/// group cleanly behind their category header displaying the arithmetic mean temperature.
public struct ThermalSensorGroup: Sendable, Equatable, Hashable, Identifiable {
    public var id: SensorCategory { category }
    public let category: SensorCategory
    private let explicitTitle: String?
    public var title: String { explicitTitle ?? category.groupTitle }
    public let sensors: [ThermalSensorReading]
    public let averageCelsius: Double
    public let maxCelsius: Double

    public init(
        category: SensorCategory,
        title: String? = nil,
        sensors: [ThermalSensorReading]
    ) {
        self.category = category
        self.explicitTitle = title
        self.sensors = sensors
        if sensors.isEmpty {
            self.averageCelsius = 0
            self.maxCelsius = 0
        } else {
            let sum = sensors.reduce(0.0) { $0 + $1.celsius }
            self.averageCelsius = sum / Double(sensors.count)
            self.maxCelsius = sensors.map(\.celsius).max() ?? 0
        }
    }

    /// True when the group contains multiple individual sensors and should render as a collapsible disclosure group.
    public var isCollapsible: Bool {
        sensors.count > 1
    }

    /// Concise localized sensor count caption for group headers (e.g., `16 个传感器` / `16 sensors`).
    public var countSummary: String {
        let key = sensors.count == 1 ? "thermal.sensor_count.singular" : "thermal.sensor_count.plural"
        return MacFanCurveL10n.format(key, sensors.count)
    }

    /// Indicates a package-level reference sensor (such as `TCMb`) rather than an average of individual die sensors.
    public var isReferencePackageGroup: Bool {
        category == .soc
    }

    /// Optional logical sub-sections inside the expanded sensor tray.
    /// Populated for `.cpu` when BOTH `Tp*` (performance) and `Te*` (efficiency) sensors exist,
    /// with redundant zone prefixes stripped from tile display names; empty otherwise.
    public var subgroups: [ThermalSensorSubgroup] {
        guard category == .cpu else { return [] }
        var perf: [ThermalSensorReading] = []
        var eff: [ThermalSensorReading] = []
        var other: [ThermalSensorReading] = []

        for sensor in sensors {
            if sensor.id.hasPrefix("Tp") {
                perf.append(Self.strippingZoneQualifier(
                    from: sensor,
                    prefixes: Self.performancePrefixes,
                    infixes: Self.performanceInfixes
                ))
            } else if sensor.id.hasPrefix("Te") {
                eff.append(Self.strippingZoneQualifier(
                    from: sensor,
                    prefixes: Self.efficiencyPrefixes,
                    infixes: Self.efficiencyInfixes
                ))
            } else {
                other.append(sensor)
            }
        }

        guard !perf.isEmpty, !eff.isEmpty else { return [] }

        var result: [ThermalSensorSubgroup] = [
            ThermalSensorSubgroup(id: "performance", title: MacFanCurveL10n.string("thermal.subgroup.performance"), sensors: perf),
            ThermalSensorSubgroup(id: "efficiency", title: MacFanCurveL10n.string("thermal.subgroup.efficiency"), sensors: eff),
        ]
        if !other.isEmpty {
            result.append(ThermalSensorSubgroup(id: "other", title: MacFanCurveL10n.string("thermal.subgroup.other"), sensors: other))
        }
        return result
    }

    private static let performancePrefixes = [
        "CPU 性能核区", "CPU 性能区", "性能核区",
        "CPU 效能核心區", "效能核心區",
        "高性能コア領域",
        "성능 코어 영역 ", "성능 코어 영역",
        "CPU P-Core Zone ", "CPU P-Core Zone",
        "Performance Core Zone ", "Performance Core Zone",
        "P-Core Zone ", "P-Core Zone",
        "P-Kern-Zone ", "P-Kern-Zone",
    ]
    private static let efficiencyPrefixes = [
        "CPU 能效核区", "CPU 能效区", "能效核区",
        "CPU 節能核心區", "節能核心區", "效率核心區",
        "高効率コア領域",
        "효율 코어 영역 ", "효율 코어 영역",
        "CPU E-Core Zone ", "CPU E-Core Zone",
        "Efficiency Core Zone ", "Efficiency Core Zone",
        "E-Core Zone ", "E-Core Zone",
        "E-Kern-Zone ", "E-Kern-Zone",
    ]
    private static let performanceInfixes = [
        "zone P-Core ", "zona P-Core ",
    ]
    private static let efficiencyInfixes = [
        "zone E-Core ", "zona E-Core ",
    ]

    private static func strippingZoneQualifier(
        from sensor: ThermalSensorReading,
        prefixes: [String],
        infixes: [String]
    ) -> ThermalSensorReading {
        for prefix in prefixes where sensor.name.hasPrefix(prefix) {
            let remainder = sensor.name
                .dropFirst(prefix.count)
                .trimmingCharacters(in: .whitespaces)
            guard !remainder.isEmpty else { return sensor }
            return ThermalSensorReading(
                id: sensor.id,
                name: remainder,
                category: sensor.category,
                celsius: sensor.celsius
            )
        }
        for infix in infixes where sensor.name.contains(infix) {
            let stripped = sensor.name
                .replacingOccurrences(of: infix, with: "")
                .trimmingCharacters(in: .whitespaces)
            guard !stripped.isEmpty else { return sensor }
            return ThermalSensorReading(
                id: sensor.id,
                name: stripped,
                category: sensor.category,
                celsius: sensor.celsius
            )
        }
        return sensor
    }
}

public extension SensorCategory {
    /// Stable canonical order in which thermal sensor groups appear in the Thermal Monitor UI.
    static let thermalMonitorDisplayOrder: [SensorCategory] = [
        .cpu,
        .gpu,
        .storage,
        .battery,
        .ambient,
        .soc,
        .other,
    ]

    /// Localized group heading shown in the Thermal Monitor sensor list.
    var groupTitle: String {
        switch self {
        case .cpu: return MacFanCurveL10n.string("thermal.category.group.cpu")
        case .gpu: return MacFanCurveL10n.string("thermal.category.group.gpu")
        case .storage: return MacFanCurveL10n.string("thermal.category.group.storage")
        case .battery: return MacFanCurveL10n.string("thermal.category.group.battery")
        case .ambient: return MacFanCurveL10n.string("thermal.category.group.ambient")
        case .soc: return MacFanCurveL10n.string("thermal.category.group.soc")
        case .other: return MacFanCurveL10n.string("thermal.category.group.other")
        }
    }

    /// Unit phrase paired with the sensor count inside group badges.
    /// Apple Silicon die thermal diodes do not map 1:1 to physical CPU/GPU cores, so every category uses `个传感器` / `sensors`.
    var countUnitLabel: String {
        MacFanCurveL10n.string("thermal.sensor_count.unit")
    }
}

/// Aggregated temperature summary, individual sensor list, and pre-grouped sensor categories cached once at init.
public struct ThermalSnapshot: Codable, Sendable, Equatable {
    public let socTempC: Double?
    public let cpuTempC: Double?
    public let gpuTempC: Double?
    public let batteryTempC: Double?
    public let storageTempC: Double?
    public let sensors: [ThermalSensorReading]
    /// Groups all valid detected thermal sensors by category in canonical display order,
    /// deterministically sorted within each group, with arithmetic-mean `averageCelsius`.
    public let sensorGroups: [ThermalSensorGroup]

    public init(
        socTempC: Double? = nil,
        cpuTempC: Double? = nil,
        gpuTempC: Double? = nil,
        batteryTempC: Double? = nil,
        storageTempC: Double? = nil,
        sensors: [ThermalSensorReading] = []
    ) {
        self.socTempC = socTempC
        self.cpuTempC = cpuTempC
        self.gpuTempC = gpuTempC
        self.batteryTempC = batteryTempC
        self.storageTempC = storageTempC
        self.sensors = sensors
        self.sensorGroups = Self.buildSensorGroups(from: sensors)
    }

    private enum CodingKeys: String, CodingKey {
        case socTempC, cpuTempC, gpuTempC, batteryTempC, storageTempC, sensors
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            socTempC: try container.decodeIfPresent(Double.self, forKey: .socTempC),
            cpuTempC: try container.decodeIfPresent(Double.self, forKey: .cpuTempC),
            gpuTempC: try container.decodeIfPresent(Double.self, forKey: .gpuTempC),
            batteryTempC: try container.decodeIfPresent(Double.self, forKey: .batteryTempC),
            storageTempC: try container.decodeIfPresent(Double.self, forKey: .storageTempC),
            sensors: try container.decodeIfPresent([ThermalSensorReading].self, forKey: .sensors) ?? []
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(socTempC, forKey: .socTempC)
        try container.encodeIfPresent(cpuTempC, forKey: .cpuTempC)
        try container.encodeIfPresent(gpuTempC, forKey: .gpuTempC)
        try container.encodeIfPresent(batteryTempC, forKey: .batteryTempC)
        try container.encodeIfPresent(storageTempC, forKey: .storageTempC)
        try container.encode(sensors, forKey: .sensors)
    }

    public static func == (lhs: ThermalSnapshot, rhs: ThermalSnapshot) -> Bool {
        lhs.socTempC == rhs.socTempC
            && lhs.cpuTempC == rhs.cpuTempC
            && lhs.gpuTempC == rhs.gpuTempC
            && lhs.batteryTempC == rhs.batteryTempC
            && lhs.storageTempC == rhs.storageTempC
            && lhs.sensors == rhs.sensors
    }

    /// Hottest single real `.cpu` or `.gpu` sensor reading for thermal safety watchdog protection.
    /// Falls back to `.soc` sensors only when neither `.cpu` nor `.gpu` exist, then to stored aggregates.
    public var maxTempC: Double? {
        let validSensors = sensors.filter { $0.celsius.isFinite && $0.celsius > 0 && $0.celsius < 135 }
        if let hottestCore = validSensors.filter({ $0.category == .cpu || $0.category == .gpu }).map(\.celsius).max() {
            return hottestCore
        }
        if let hottestSoC = validSensors.filter({ $0.category == .soc }).map(\.celsius).max() {
            return hottestSoC
        }
        if let peak = [cpuTempC, gpuTempC, socTempC].compactMap({ $0 }).max() {
            return peak
        }
        return validSensors.map(\.celsius).max()
    }

    /// Representative die temperature (real core average) for menu bar and settings display.
    public var primaryTempC: Double? {
        cpuTempC ?? gpuTempC ?? socTempC
    }

    public var level: ThermalLevel {
        ThermalLevel.from(celsius: primaryTempC)
    }

    /// Total count of valid sensors represented across `sensorGroups`.
    public var validSensorCount: Int {
        sensorGroups.reduce(0) { $0 + $1.sensors.count }
    }

    public static func from(sensors: [ThermalSensorReading]) -> ThermalSnapshot {
        let valid = sensors.filter { $0.celsius.isFinite && $0.celsius > 0 && $0.celsius < 135 }

        func averageIn(_ category: SensorCategory) -> Double? {
            let values = valid.filter { $0.category == category }.map(\.celsius)
            guard !values.isEmpty else { return nil }
            return values.reduce(0, +) / Double(values.count)
        }

        func maxIn(_ category: SensorCategory) -> Double? {
            valid.filter { $0.category == category }.map(\.celsius).max()
        }

        let cpu = averageIn(.cpu)
        let gpu = averageIn(.gpu)
        let soc = cpu ?? averageIn(.soc) ?? gpu
        let battery = maxIn(.battery)
        let storage = maxIn(.storage)

        return ThermalSnapshot(
            socTempC: soc,
            cpuTempC: cpu,
            gpuTempC: gpu,
            batteryTempC: battery,
            storageTempC: storage,
            sensors: valid
        )
    }

    // Preserve canonical order and guarantee zero silent drops if new SensorCategory cases are ever added.
    private static let canonicalOrderedCategories: [SensorCategory] = {
        var seen = Set<SensorCategory>()
        var result: [SensorCategory] = []
        for category in SensorCategory.thermalMonitorDisplayOrder + SensorCategory.allCases {
            if seen.insert(category).inserted {
                result.append(category)
            }
        }
        return result
    }()

    private static func buildSensorGroups(from sensors: [ThermalSensorReading]) -> [ThermalSensorGroup] {
        let validSensors = sensors.filter { $0.celsius.isFinite && $0.celsius > 0 && $0.celsius < 135 }
        guard !validSensors.isEmpty else { return [] }

        var buckets: [SensorCategory: [ThermalSensorReading]] = [:]
        for reading in validSensors {
            buckets[reading.category, default: []].append(reading)
        }

        return canonicalOrderedCategories.compactMap { category in
            guard let items = buckets[category], !items.isEmpty else { return nil }
            let sorted = sortedReadings(items, for: category)
            return ThermalSensorGroup(category: category, sensors: sorted)
        }
    }

    private static func sortedReadings(
        _ readings: [ThermalSensorReading],
        for category: SensorCategory
    ) -> [ThermalSensorReading] {
        readings.sorted { lhs, rhs in
            if category == .cpu {
                let lRank = cpuSortRank(for: lhs.id)
                let rRank = cpuSortRank(for: rhs.id)
                if lRank != rRank { return lRank < rRank }
            }
            if lhs.id != rhs.id {
                return lhs.id < rhs.id
            }
            return lhs.name < rhs.name
        }
    }

    private static func cpuSortRank(for sensorID: String) -> Int {
        if sensorID.hasPrefix("Tp") { return 0 }
        if sensorID.hasPrefix("Te") { return 1 }
        return 2
    }
}
