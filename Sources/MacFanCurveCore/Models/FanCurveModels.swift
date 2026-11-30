import Foundation

/// Thermal sensor source driving a dynamic BIOS-style PWM fan curve.
public enum ThermalCurveSource: String, Codable, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
    case cpuAverage, gpuAverage, cpuOrGpuMax, hottestCore, storageAverage, batteryAverage, ambientAverage

    public var id: String { rawValue }

    /// Full localized display name suitable for pickers and detail views.
    public var localizedTitle: String {
        switch self {
        case .cpuAverage: return MacFanCurveL10n.string("curve.source.cpu_average")
        case .gpuAverage: return MacFanCurveL10n.string("curve.source.gpu_average")
        case .cpuOrGpuMax: return MacFanCurveL10n.string("curve.source.cpu_or_gpu_max")
        case .hottestCore: return MacFanCurveL10n.string("curve.source.hottest_core")
        case .storageAverage: return MacFanCurveL10n.string("curve.source.storage_average")
        case .batteryAverage: return MacFanCurveL10n.string("curve.source.battery_average")
        case .ambientAverage: return MacFanCurveL10n.string("curve.source.ambient_average")
        }
    }

    /// Compact localized label suitable for sidebar rows and menu bar summaries.
    public var compactLabel: String {
        switch self {
        case .cpuAverage: return MacFanCurveL10n.string("curve.source.compact.cpu_average")
        case .gpuAverage: return MacFanCurveL10n.string("curve.source.compact.gpu_average")
        case .cpuOrGpuMax: return MacFanCurveL10n.string("curve.source.compact.cpu_or_gpu_max")
        case .hottestCore: return MacFanCurveL10n.string("curve.source.compact.hottest_core")
        case .storageAverage: return MacFanCurveL10n.string("curve.source.compact.storage_average")
        case .batteryAverage: return MacFanCurveL10n.string("curve.source.compact.battery_average")
        case .ambientAverage: return MacFanCurveL10n.string("curve.source.compact.ambient_average")
        }
    }

    /// Returns `true` when this specific sensor source has a direct valid reading in `thermal`.
    public func available(in thermal: ThermalSnapshot?) -> Bool {
        thermal.flatMap(directTemperature(from:)) != nil
    }

    /// Resolves live temperature in °C, computing category averages from `thermal.sensorGroups`
    /// for storage/battery/ambient and falling back safely to `thermal.primaryTempC` when absent.
    public func temperature(from thermal: ThermalSnapshot) -> Double? {
        directTemperature(from: thermal) ?? sanitize(thermal.primaryTempC) ?? sanitize(thermal.maxTempC)
    }

    private func directTemperature(from thermal: ThermalSnapshot) -> Double? {
        switch self {
        case .cpuAverage: return sanitize(thermal.cpuTempC) ?? groupAverage(.cpu, in: thermal) ?? sanitize(thermal.socTempC)
        case .gpuAverage: return sanitize(thermal.gpuTempC) ?? groupAverage(.gpu, in: thermal)
        case .cpuOrGpuMax:
            let cpu = sanitize(thermal.cpuTempC) ?? groupAverage(.cpu, in: thermal)
            let gpu = sanitize(thermal.gpuTempC) ?? groupAverage(.gpu, in: thermal)
            return [cpu, gpu].compactMap { $0 }.max()
        case .hottestCore: return sanitize(thermal.maxTempC)
        case .storageAverage: return groupAverage(.storage, in: thermal) ?? sanitize(thermal.storageTempC)
        case .batteryAverage: return groupAverage(.battery, in: thermal) ?? sanitize(thermal.batteryTempC)
        case .ambientAverage: return groupAverage(.ambient, in: thermal)
        }
    }

    private func groupAverage(_ category: SensorCategory, in thermal: ThermalSnapshot) -> Double? {
        guard let group = thermal.sensorGroups.first(where: { $0.category == category }), !group.sensors.isEmpty else { return nil }
        return sanitize(group.averageCelsius)
    }

    private func sanitize(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0, value < 135 else { return nil }
        return value
    }
}

/// Display unit for fan speed axes, curve nodes, and fixed-speed controls.
public enum FanSpeedDisplayUnit: String, Codable, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
    case percent, rpm

    public var id: String { rawValue }
    public var symbol: String { self == .percent ? "%" : "RPM" }
    public var localizedTitle: String { MacFanCurveL10n.string(self == .percent ? "curve.unit.percent" : "curve.unit.rpm") }
}

/// Single `(temperatureC, speedPercent)` control point on a dynamic fan curve.
public struct FanCurvePoint: Codable, Sendable, Equatable, Hashable, Identifiable {
    public static let minTemperatureC: Double = 20.0
    public static let maxTemperatureC: Double = 100.0
    public static let minSpeedPercent: Double = 0.0
    public static let maxSpeedPercent: Double = 100.0

    public let id: UUID
    public var temperatureC: Double
    public var speedPercent: Double

    public init(id: UUID = UUID(), temperatureC: Double, speedPercent: Double) {
        self.id = id
        self.temperatureC = Self.clampTemperature(temperatureC)
        self.speedPercent = Self.clampSpeedPercent(speedPercent)
    }

    private enum CodingKeys: String, CodingKey { case id, temperatureC, speedPercent }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.temperatureC = Self.clampTemperature(try container.decode(Double.self, forKey: .temperatureC))
        self.speedPercent = Self.clampSpeedPercent(try container.decode(Double.self, forKey: .speedPercent))
    }

    /// Maps a speed percentage (`0% -> minRPM`, `100% -> maxRPM`) into a clamped hardware RPM.
    public static func rpm(forPercent percent: Double, minRPM: Int, maxRPM: Int) -> Int {
        let low = min(minRPM, maxRPM), high = max(minRPM, maxRPM)
        guard high > low else { return low }
        let raw = Double(low) + Double(high - low) * (clampSpeedPercent(percent) / 100.0)
        return min(max(Int(raw.rounded()), low), high)
    }

    /// Maps a hardware RPM (`minRPM -> 0%`, `maxRPM -> 100%`) into a clamped percentage in `0...100`.
    public static func percent(forRPM rpm: Int, minRPM: Int, maxRPM: Int) -> Double {
        let low = min(minRPM, maxRPM), high = max(minRPM, maxRPM)
        guard high > low else { return 0.0 }
        let clampedRPM = min(max(rpm, low), high)
        return clampSpeedPercent((Double(clampedRPM - low) / Double(high - low)) * 100.0)
    }

    public static func clampTemperature(_ value: Double) -> Double {
        value.isFinite ? min(max(value, minTemperatureC), maxTemperatureC) : minTemperatureC
    }

    public static func clampSpeedPercent(_ value: Double) -> Double {
        value.isFinite ? min(max(value, minSpeedPercent), maxSpeedPercent) : minSpeedPercent
    }
}

/// Multi-point piecewise-linear BIOS PWM fan curve specification controlling all system fans synchronously.
public struct FanCurveSpec: Codable, Sendable, Equatable, Hashable {
    public static let minPointCount = 2
    public static let maxPointCount = 8
    public static let minimumTemperatureGapC: Double = 2.0
    public static let minHysteresisC: Double = 0.5
    public static let maxHysteresisC: Double = 6.0
    public static let defaultHysteresisC: Double = 2.0

    public var sensorSource: ThermalCurveSource
    public var points: [FanCurvePoint]
    public var displayUnit: FanSpeedDisplayUnit
    public var allowAutoStopBelowMinTemp: Bool
    public var hysteresisC: Double

    public init(
        sensorSource: ThermalCurveSource = .cpuAverage,
        points: [FanCurvePoint] = FanCurveSpec.balancedDefault.points,
        displayUnit: FanSpeedDisplayUnit = .percent,
        allowAutoStopBelowMinTemp: Bool = false,
        hysteresisC: Double = defaultHysteresisC
    ) {
        self.sensorSource = sensorSource
        self.points = points
        self.displayUnit = displayUnit
        self.allowAutoStopBelowMinTemp = allowAutoStopBelowMinTemp
        self.hysteresisC = hysteresisC
    }

    public var canAddPoint: Bool { points.count < Self.maxPointCount }
    public var canRemovePoint: Bool { points.count > Self.minPointCount }
    public var summaryText: String { MacFanCurveL10n.format("curve.summary_format", sensorSource.compactLabel) }

    /// Returns a canonical copy enforcing `2...8` sorted points, `20...100°C` with `>= 2°C` gap,
    /// monotonic non-decreasing `0...100%` speed, and `0.5...6.0°C` hysteresis.
    public func normalized() -> FanCurveSpec {
        let clampedHysteresis = hysteresisC.isFinite
            ? min(max(hysteresisC, Self.minHysteresisC), Self.maxHysteresisC)
            : Self.defaultHysteresisC

        var sanitized = points.map {
            FanCurvePoint(id: $0.id, temperatureC: FanCurvePoint.clampTemperature($0.temperatureC), speedPercent: FanCurvePoint.clampSpeedPercent($0.speedPercent))
        }
        if sanitized.isEmpty {
            sanitized = Self.balancedDefault.points
        } else if sanitized.count == 1 {
            let only = sanitized[0]
            if only.temperatureC <= FanCurvePoint.maxTemperatureC - 15.0 {
                sanitized.append(FanCurvePoint(temperatureC: min(100.0, only.temperatureC + 15.0), speedPercent: max(only.speedPercent, 100.0)))
            } else {
                sanitized.insert(FanCurvePoint(temperatureC: max(20.0, only.temperatureC - 15.0), speedPercent: min(only.speedPercent, 0.0)), at: 0)
            }
        }

        sanitized.sort {
            if $0.temperatureC != $1.temperatureC { return $0.temperatureC < $1.temperatureC }
            if $0.speedPercent != $1.speedPercent { return $0.speedPercent < $1.speedPercent }
            return $0.id.uuidString < $1.id.uuidString
        }
        if sanitized.count > Self.maxPointCount {
            let lastIndex = sanitized.count - 1
            sanitized = (0..<Self.maxPointCount).map { slot in
                sanitized[min(max(Int((Double(slot) * Double(lastIndex) / Double(Self.maxPointCount - 1)).rounded()), 0), lastIndex)]
            }
        }

        let minGap = Self.minimumTemperatureGapC
        for idx in 1..<sanitized.count where sanitized[idx].temperatureC < sanitized[idx - 1].temperatureC + minGap {
            sanitized[idx].temperatureC = sanitized[idx - 1].temperatureC + minGap
        }
        if let lastTemp = sanitized.last?.temperatureC, lastTemp > FanCurvePoint.maxTemperatureC {
            sanitized[sanitized.count - 1].temperatureC = FanCurvePoint.maxTemperatureC
            for idx in stride(from: sanitized.count - 2, through: 0, by: -1)
                where sanitized[idx].temperatureC > sanitized[idx + 1].temperatureC - minGap
            {
                sanitized[idx].temperatureC = sanitized[idx + 1].temperatureC - minGap
            }
        }

        for idx in sanitized.indices {
            sanitized[idx].temperatureC = FanCurvePoint.clampTemperature(sanitized[idx].temperatureC)
            sanitized[idx].speedPercent = FanCurvePoint.clampSpeedPercent(sanitized[idx].speedPercent)
            if idx > 0, sanitized[idx].speedPercent < sanitized[idx - 1].speedPercent {
                sanitized[idx].speedPercent = sanitized[idx - 1].speedPercent
            }
        }

        return FanCurveSpec(
            sensorSource: sensorSource,
            points: sanitized,
            displayUnit: displayUnit,
            allowAutoStopBelowMinTemp: allowAutoStopBelowMinTemp,
            hysteresisC: clampedHysteresis
        )
    }

    /// Evaluates piecewise-linear fan speed percentage (`0...100`) for `temperatureC` (flat outside endpoint bounds).
    public func evaluateSpeedPercent(at temperatureC: Double) -> Double {
        let curve = normalized()
        guard let first = curve.points.first, let last = curve.points.last else { return 0.0 }
        guard temperatureC.isFinite else { return first.speedPercent }
        if temperatureC <= first.temperatureC { return first.speedPercent }
        if temperatureC >= last.temperatureC { return last.speedPercent }

        for idx in 0..<(curve.points.count - 1) {
            let lower = curve.points[idx], upper = curve.points[idx + 1]
            if temperatureC >= lower.temperatureC && temperatureC <= upper.temperatureC {
                let span = upper.temperatureC - lower.temperatureC
                guard span > 0 else { return upper.speedPercent }
                let ratio = (temperatureC - lower.temperatureC) / span
                return FanCurvePoint.clampSpeedPercent(lower.speedPercent + (upper.speedPercent - lower.speedPercent) * ratio)
            }
        }
        return last.speedPercent
    }

    /// Scales a speed percentage (`0...100`) synchronously onto each fan's own hardware `[minRPM, maxRPM]` range.
    public func targetRPMs(forSpeedPercent speedPercent: Double, ranges: [FanHardwareRange]) -> [Int: Int] {
        Dictionary(uniqueKeysWithValues: ranges.map {
            ($0.index, FanCurvePoint.rpm(forPercent: speedPercent, minRPM: $0.minRPM, maxRPM: $0.maxRPM))
        })
    }

    /// Inserts a new control point at the midpoint of the largest temperature interval (if `points.count < 8`).
    public func addingMidpoint() -> (spec: FanCurveSpec, insertedPointID: UUID)? {
        let curve = normalized()
        guard curve.points.count < Self.maxPointCount else { return nil }

        var bestGap = 0.0, bestIndex = 0
        for idx in 0..<(curve.points.count - 1) {
            let gap = curve.points[idx + 1].temperatureC - curve.points[idx].temperatureC
            if gap > bestGap { bestGap = gap; bestIndex = idx }
        }
        let lower = curve.points[bestIndex], upper = curve.points[bestIndex + 1]
        let midSpeed = ((lower.speedPercent + upper.speedPercent) / 2.0).rounded()
        let midTemp: Double
        if bestGap >= Self.minimumTemperatureGapC * 2.0 {
            midTemp = ((lower.temperatureC + upper.temperatureC) / 2.0).rounded()
        } else if let last = curve.points.last, last.temperatureC <= FanCurvePoint.maxTemperatureC - Self.minimumTemperatureGapC {
            midTemp = min(FanCurvePoint.maxTemperatureC, (last.temperatureC + 5.0).rounded())
        } else if let first = curve.points.first, first.temperatureC >= FanCurvePoint.minTemperatureC + Self.minimumTemperatureGapC {
            midTemp = max(FanCurvePoint.minTemperatureC, (first.temperatureC - 5.0).rounded())
        } else {
            midTemp = (lower.temperatureC + upper.temperatureC) / 2.0
        }

        let newPoint = FanCurvePoint(temperatureC: midTemp, speedPercent: midSpeed)
        var nextSpec = curve
        nextSpec.points.append(newPoint)
        return (nextSpec.normalized(), newPoint.id)
    }

    // MARK: - Default Starter Curves

    public static let silentDefault = FanCurveSpec(
        sensorSource: .cpuAverage,
        points: [
            FanCurvePoint(id: UUID(uuidString: "00000000-0000-4000-8100-000000000001")!, temperatureC: 45, speedPercent: 0),
            FanCurvePoint(id: UUID(uuidString: "00000000-0000-4000-8100-000000000002")!, temperatureC: 62, speedPercent: 22),
            FanCurvePoint(id: UUID(uuidString: "00000000-0000-4000-8100-000000000003")!, temperatureC: 78, speedPercent: 55),
            FanCurvePoint(id: UUID(uuidString: "00000000-0000-4000-8100-000000000004")!, temperatureC: 90, speedPercent: 100),
        ],
        displayUnit: .percent, allowAutoStopBelowMinTemp: true, hysteresisC: defaultHysteresisC
    )

    public static let balancedDefault = FanCurveSpec(
        sensorSource: .cpuAverage,
        points: [
            FanCurvePoint(id: UUID(uuidString: "00000000-0000-4000-8200-000000000001")!, temperatureC: 35, speedPercent: 0),
            FanCurvePoint(id: UUID(uuidString: "00000000-0000-4000-8200-000000000002")!, temperatureC: 55, speedPercent: 30),
            FanCurvePoint(id: UUID(uuidString: "00000000-0000-4000-8200-000000000003")!, temperatureC: 75, speedPercent: 70),
            FanCurvePoint(id: UUID(uuidString: "00000000-0000-4000-8200-000000000004")!, temperatureC: 88, speedPercent: 100),
        ],
        displayUnit: .percent, allowAutoStopBelowMinTemp: false, hysteresisC: defaultHysteresisC
    )

    public static let performanceDefault = FanCurveSpec(
        sensorSource: .cpuAverage,
        points: [
            FanCurvePoint(id: UUID(uuidString: "00000000-0000-4000-8300-000000000001")!, temperatureC: 30, speedPercent: 20),
            FanCurvePoint(id: UUID(uuidString: "00000000-0000-4000-8300-000000000002")!, temperatureC: 50, speedPercent: 50),
            FanCurvePoint(id: UUID(uuidString: "00000000-0000-4000-8300-000000000003")!, temperatureC: 70, speedPercent: 85),
            FanCurvePoint(id: UUID(uuidString: "00000000-0000-4000-8300-000000000004")!, temperatureC: 82, speedPercent: 100),
        ],
        displayUnit: .percent, allowAutoStopBelowMinTemp: false, hysteresisC: defaultHysteresisC
    )

    /// Builds a 4-point curve anchored to a fixed RPM when switching from Fixed Speed to Thermal Curve.
    public static func fromFixedRPM(_ rpm: Int, profile: HardwareProfile, displayUnit: FanSpeedDisplayUnit = .percent) -> FanCurveSpec {
        let base = FanCurvePoint.percent(forRPM: rpm, minRPM: profile.commonMinRPM, maxRPM: profile.commonMaxRPM).rounded()
        return FanCurveSpec(
            sensorSource: .cpuAverage,
            points: [
                FanCurvePoint(temperatureC: 35, speedPercent: max(0.0, base - 15.0)),
                FanCurvePoint(temperatureC: 55, speedPercent: base),
                FanCurvePoint(temperatureC: 75, speedPercent: min(100.0, max(base + 20.0, 70.0))),
                FanCurvePoint(temperatureC: 88, speedPercent: 100),
            ],
            displayUnit: displayUnit, allowAutoStopBelowMinTemp: false, hysteresisC: defaultHysteresisC
        ).normalized()
    }
}

/// Live runtime state published in `MacFanCurveSnapshot` while a dynamic thermal curve preset is active.
public struct ActiveCurveRuntimeStatus: Codable, Sendable, Equatable, Hashable {
    public let sensorSource: ThermalCurveSource
    public let currentTemperatureC: Double?
    public let smoothedTemperatureC: Double?
    public let targetSpeedPercent: Double
    public let targetRPMByFan: [Int: Int]
    public let isAutoStopped: Bool

    public init(
        sensorSource: ThermalCurveSource,
        currentTemperatureC: Double?,
        smoothedTemperatureC: Double?,
        targetSpeedPercent: Double,
        targetRPMByFan: [Int: Int],
        isAutoStopped: Bool
    ) {
        self.sensorSource = sensorSource
        self.currentTemperatureC = currentTemperatureC
        self.smoothedTemperatureC = smoothedTemperatureC
        self.targetSpeedPercent = FanCurvePoint.clampSpeedPercent(targetSpeedPercent)
        self.targetRPMByFan = targetRPMByFan
        self.isAutoStopped = isAutoStopped
    }

    public var primaryTargetRPM: Int? {
        targetRPMByFan[0] ?? targetRPMByFan.sorted { $0.key < $1.key }.first?.value
    }
}
