import Foundation

/// Deterministic demo/preview scenarios for `--demo-mode` / `--preview-state` UI rendering and topology verification.
public enum MockPreviewScenario: String, CaseIterable, Sendable, Codable {
    case normal
    case auto
    case readonly
    case thermalWarning
    case conflict
    case fullBlast
    case error
    /// 0-fan MacBook Air (M3) monitor-only scenario.
    case fanless
    /// 1-fan Mac mini (M4, 1700–4900 RPM) scenario.
    case singleFan
    /// 3-fan Mac Pro (M2 Ultra, 1000–3200 RPM) scenario.
    case tripleFan

    /// Representative Apple Silicon hardware profile matching this preview scenario.
    public var defaultHardwareProfile: HardwareProfile {
        switch self {
        case .fanless:
            return .macBookAirM3Fanless
        case .singleFan:
            return .macMiniM4SingleFan
        case .tripleFan:
            return .macProM2UltraTripleFan
        case .normal, .auto, .readonly, .thermalWarning, .conflict, .fullBlast, .error:
            return .mac15_6Default
        }
    }
}

extension MockFanControlService {
    static func localizedMockSensorName(forID id: String) -> String? {
        switch id {
        case "Tp04": return MacFanCurveL10n.format("sensor.pcore_zone", 1)
        case "Tp0C": return MacFanCurveL10n.format("sensor.pcore_zone", 2)
        case "Tp0K": return MacFanCurveL10n.format("sensor.pcore_zone", 3)
        case "Tp0R": return MacFanCurveL10n.format("sensor.pcore_zone", 4)
        case "Tp0U": return MacFanCurveL10n.format("sensor.pcore_zone", 5)
        case "Tp0a": return MacFanCurveL10n.format("sensor.pcore_zone", 6)
        case "Te04": return MacFanCurveL10n.format("sensor.ecore_zone", 1)
        case "Te0G": return MacFanCurveL10n.format("sensor.ecore_zone", 2)
        case "Tg00": return MacFanCurveL10n.format("sensor.gpu", 1)
        case "Tg04": return MacFanCurveL10n.format("sensor.gpu", 2)
        case "Tg0C": return MacFanCurveL10n.format("sensor.gpu", 3)
        case "Tg0K": return MacFanCurveL10n.format("sensor.gpu", 4)
        case "TH0a": return MacFanCurveL10n.string("sensor.ssd_a")
        case "TH0b": return MacFanCurveL10n.string("sensor.ssd_b")
        case "TH0x": return MacFanCurveL10n.string("sensor.ssd_controller")
        case "TB0T": return MacFanCurveL10n.format("sensor.battery", 1)
        case "TB1T": return MacFanCurveL10n.format("sensor.battery", 2)
        case "TB2T": return MacFanCurveL10n.format("sensor.battery", 3)
        case "TaLP": return MacFanCurveL10n.string("sensor.airflow_left")
        case "TaRF": return MacFanCurveL10n.string("sensor.airflow_right")
        case "TaLT": return MacFanCurveL10n.string("sensor.intake_left")
        case "TaRT": return MacFanCurveL10n.string("sensor.intake_right")
        case "TW0P": return MacFanCurveL10n.string("sensor.airport")
        case "TPSP": return MacFanCurveL10n.string("sensor.power_supply")
        case "Ts0P": return MacFanCurveL10n.string("sensor.palm_left")
        case "Ts1P": return MacFanCurveL10n.string("sensor.palm_right")
        case "TCMb": return MacFanCurveL10n.string("sensor.tcmb")
        default: return nil
        }
    }

    static func relocalizeThermal(_ thermal: ThermalSnapshot) -> ThermalSnapshot {
        let refreshedSensors = thermal.sensors.map { sensor in
            ThermalSensorReading(
                id: sensor.id,
                name: localizedMockSensorName(forID: sensor.id) ?? sensor.name,
                category: sensor.category,
                celsius: sensor.celsius
            )
        }
        return ThermalSnapshot(
            socTempC: thermal.socTempC,
            cpuTempC: thermal.cpuTempC,
            gpuTempC: thermal.gpuTempC,
            batteryTempC: thermal.batteryTempC,
            storageTempC: thermal.storageTempC,
            sensors: refreshedSensors
        )
    }

    static func makeThermal(
        soc: Double,
        cpu: Double,
        gpu: Double,
        battery: Double?,
        ssd: Double
    ) -> ThermalSnapshot {
        // Zero-sum CPU/GPU thermal diode offsets so arithmetic averages match `cpu`/`gpu` exactly.
        let cpuSpecs: [(id: String, offset: Double)] = [
            ("Tp04", 0.8), ("Tp0C", 1.1), ("Tp0K", 0.4), ("Tp0R", 0.9),
            ("Tp0U", 1.3), ("Tp0a", 0.7), ("Te04", -2.5), ("Te0G", -2.7),
        ]
        let gpuSpecs: [(id: String, offset: Double)] = [
            ("Tg00", -0.3), ("Tg04", 0.4), ("Tg0C", -0.2), ("Tg0K", 0.1),
        ]
        func reading(_ id: String, _ category: SensorCategory, _ celsius: Double) -> ThermalSensorReading {
            ThermalSensorReading(id: id, name: localizedMockSensorName(forID: id) ?? id, category: category, celsius: celsius)
        }

        var sensors: [ThermalSensorReading] = cpuSpecs.map { reading($0.id, .cpu, cpu + $0.offset) }
        sensors.append(contentsOf: gpuSpecs.map { reading($0.id, .gpu, gpu + $0.offset) })
        sensors.append(contentsOf: [
            reading("TH0a", .storage, ssd - 0.4), reading("TH0b", .storage, ssd - 0.1), reading("TH0x", .storage, ssd),
        ])
        if let battery {
            sensors.append(contentsOf: [
                reading("TB0T", .battery, battery - 0.2), reading("TB1T", .battery, battery - 0.5), reading("TB2T", .battery, battery),
            ])
        }
        let ambientBase = battery ?? max(24.0, ssd - 3.0)
        sensors.append(contentsOf: [
            reading("TW0P", .ambient, ambientBase + 3.5), reading("TPSP", .ambient, ambientBase + 3.1),
            reading("TaLP", .ambient, ambientBase + 3.2), reading("TaRF", .ambient, ambientBase + 3.8),
            reading("Ts0P", .ambient, ambientBase - 0.8), reading("Ts1P", .ambient, ambientBase - 1.4),
            reading("TCMb", .soc, soc),
        ])

        return ThermalSnapshot(socTempC: soc, cpuTempC: cpu, gpuTempC: gpu, batteryTempC: battery, storageTempC: ssd, sensors: sensors)
    }

    static func makeFans(
        profile: HardwareProfile,
        mode: FanControlMode,
        fraction: Double,
        explicitTargets: [Int: Int]? = nil
    ) -> [FanInfo] {
        let offsets = [-14, 12, -8, 10]
        let fanCount = profile.fanCount
        return profile.fanRanges.enumerated().map { idx, range in
            let computedTarget: Int
            if let explicit = explicitTargets?[range.index] {
                computedTarget = range.clamp(explicit)
            } else {
                let raw = Double(range.minRPM) + Double(range.maxRPM - range.minRPM) * fraction
                computedTarget = range.clamp(Int((raw / 50.0).rounded()) * 50)
            }
            let offset = offsets[idx % offsets.count]
            let actual = range.clamp(computedTarget + offset)
            return FanInfo(
                index: range.index,
                name: nil,
                rawLabel: range.rawLabel,
                actualRPM: actual,
                minRPM: range.minRPM,
                maxRPM: range.maxRPM,
                targetRPM: computedTarget,
                mode: mode,
                fanCount: fanCount
            )
        }
    }

    static func makeProfileTelemetry(
        profile: HardwareProfile,
        timestamp: Date,
        fans: [FanInfo],
        thermal: ThermalSnapshot,
        forceTestEnabled: Bool?
    ) -> TelemetrySnapshot {
        TelemetrySnapshot(
            timestamp: timestamp,
            hardwareModel: profile.modelIdentifier,
            chipDisplayName: profile.chipDisplayName,
            cpuCoreTopologyLabel: profile.cpuCoreTopologyLabel,
            cpuPerformanceCoreCount: profile.cpuPerformanceCoreCount,
            cpuEfficiencyCoreCount: profile.cpuEfficiencyCoreCount,
            cpuTotalCoreCount: profile.cpuTotalCoreCount,
            gpuCoreCount: profile.gpuCoreCount,
            gpuModelName: profile.gpuModelName,
            ssdModelName: profile.ssdModelName,
            ssdCapacityBytes: profile.ssdCapacityBytes,
            fans: fans,
            thermal: thermal,
            forceTestEnabled: forceTestEnabled
        )
    }

    static func buildSnapshot(
        for scenario: MockPreviewScenario,
        profile: HardwareProfile,
        presets: [FanPreset]
    ) -> MacFanCurveSnapshot {
        buildInitialState(for: scenario, profile: profile, presets: presets).snapshot
    }

    static func buildInitialState(
        for scenario: MockPreviewScenario,
        profile: HardwareProfile,
        presets: [FanPreset]
    ) -> (snapshot: MacFanCurveSnapshot, controller: ThermalCurveController) {
        let now = Date()
        let balancedPreset = presets.first(where: { $0.id == FanPreset.balancedSeedPresetID })
        let balancedID = balancedPreset?.id ?? FanPreset.autoPresetID
        let lightID = presets.first(where: { $0.id == FanPreset.lightSeedPresetID })?.id ?? FanPreset.autoPresetID
        var controller = ThermalCurveController()

        func resolveBalancedScenarioFans(
            thermal: ThermalSnapshot
        ) -> (fans: [FanInfo], forceTestEnabled: Bool?, curveStatus: ActiveCurveRuntimeStatus?) {
            guard profile.hasFans else {
                return ([], nil, nil)
            }
            if case .curve(let spec) = balancedPreset?.mode {
                let decision = controller.evaluate(
                    spec: spec,
                    thermal: thermal,
                    ranges: profile.fanRanges,
                    isInitialApply: true
                )
                if decision.runtimeStatus.isAutoStopped {
                    let minTargets = Dictionary(uniqueKeysWithValues: profile.fanRanges.map { ($0.index, $0.minRPM) })
                    return (
                        makeFans(profile: profile, mode: .auto, fraction: 0.0, explicitTargets: minTargets),
                        false,
                        decision.runtimeStatus
                    )
                }
                return (
                    makeFans(
                        profile: profile,
                        mode: .manual,
                        fraction: decision.runtimeStatus.targetSpeedPercent / 100.0,
                        explicitTargets: decision.runtimeStatus.targetRPMByFan
                    ),
                    true,
                    decision.runtimeStatus
                )
            }
            let explicitTargets: [Int: Int]? = {
                guard case .custom(let spec) = balancedPreset?.mode else { return nil }
                return spec.resolvedPerFanTargets(for: profile.fanRanges)
            }()
            return (
                makeFans(profile: profile, mode: .manual, fraction: 0.52, explicitTargets: explicitTargets),
                true,
                nil
            )
        }

        func makeTelemetry(
            fans: [FanInfo],
            thermal: ThermalSnapshot,
            forceTestEnabled: Bool?
        ) -> TelemetrySnapshot {
            Self.makeProfileTelemetry(
                profile: profile,
                timestamp: now,
                fans: fans,
                thermal: thermal,
                forceTestEnabled: forceTestEnabled
            )
        }

        func wrapSnapshot(
            telemetry: TelemetrySnapshot,
            helperStatus: HelperConnectionStatus,
            activeSelection: ActiveFanSelection,
            activeCurveStatus: ActiveCurveRuntimeStatus? = nil,
            thermalOverride: ThermalOverrideState? = nil,
            conflicts: [CompetingControllerInfo] = [],
            lastError: String? = nil
        ) -> (snapshot: MacFanCurveSnapshot, controller: ThermalCurveController) {
            (
                MacFanCurveSnapshot(
                    telemetry: telemetry,
                    thermalHistory: makeThermalHistory(for: telemetry.thermal, scenario: scenario, endingAt: now),
                    helperStatus: helperStatus,
                    activeSelection: activeSelection,
                    activeCurveStatus: activeCurveStatus,
                    thermalOverride: thermalOverride,
                    conflicts: conflicts,
                    lastError: lastError,
                    lastUpdated: now
                ),
                controller
            )
        }

        switch scenario {
        case .fanless:
            return wrapSnapshot(
                telemetry: makeTelemetry(
                    fans: [],
                    thermal: makeThermal(soc: 49.2, cpu: 51.4, gpu: 41.8, battery: 30.5, ssd: 32.0),
                    forceTestEnabled: nil
                ),
                helperStatus: .notInstalled,
                activeSelection: .preset(FanPreset.autoPresetID)
            )

        case .singleFan:
            let thermal = makeThermal(soc: 54.6, cpu: 56.8, gpu: 45.2, battery: nil, ssd: 34.1)
            let resolved = resolveBalancedScenarioFans(thermal: thermal)
            return wrapSnapshot(
                telemetry: makeTelemetry(
                    fans: resolved.fans,
                    thermal: thermal,
                    forceTestEnabled: resolved.forceTestEnabled
                ),
                helperStatus: .connected(version: MacFanCurveIdentifiers.helperVersion),
                activeSelection: .preset(balancedID),
                activeCurveStatus: resolved.curveStatus
            )

        case .tripleFan:
            let thermal = makeThermal(soc: 57.8, cpu: 59.5, gpu: 49.4, battery: nil, ssd: 35.6)
            let resolved = resolveBalancedScenarioFans(thermal: thermal)
            return wrapSnapshot(
                telemetry: makeTelemetry(
                    fans: resolved.fans,
                    thermal: thermal,
                    forceTestEnabled: resolved.forceTestEnabled
                ),
                helperStatus: .connected(version: MacFanCurveIdentifiers.helperVersion),
                activeSelection: .preset(balancedID),
                activeCurveStatus: resolved.curveStatus
            )

        case .normal:
            let thermal = makeThermal(soc: 61.4, cpu: 63.2, gpu: 48.5, battery: 31.8, ssd: 33.4)
            let resolved = resolveBalancedScenarioFans(thermal: thermal)
            return wrapSnapshot(
                telemetry: makeTelemetry(
                    fans: resolved.fans,
                    thermal: thermal,
                    forceTestEnabled: resolved.forceTestEnabled
                ),
                helperStatus: profile.hasFans ? .connected(version: MacFanCurveIdentifiers.helperVersion) : .notInstalled,
                activeSelection: profile.hasFans ? .preset(balancedID) : .preset(FanPreset.autoPresetID),
                activeCurveStatus: resolved.curveStatus
            )

        case .auto:
            let minTargets = Dictionary(uniqueKeysWithValues: profile.fanRanges.map { ($0.index, $0.minRPM) })
            let fans = makeFans(profile: profile, mode: .auto, fraction: 0.0, explicitTargets: minTargets)
            return wrapSnapshot(
                telemetry: makeTelemetry(
                    fans: fans,
                    thermal: makeThermal(soc: 46.8, cpu: 48.1, gpu: 42.0, battery: 30.2, ssd: 31.6),
                    forceTestEnabled: profile.hasFans ? false : nil
                ),
                helperStatus: profile.hasFans ? .connected(version: MacFanCurveIdentifiers.helperVersion) : .notInstalled,
                activeSelection: .preset(FanPreset.autoPresetID)
            )

        case .readonly:
            let fans = makeFans(profile: profile, mode: .auto, fraction: 0.02)
            return wrapSnapshot(
                telemetry: makeTelemetry(
                    fans: fans,
                    thermal: makeThermal(soc: 53.5, cpu: 55.0, gpu: 44.2, battery: 31.0, ssd: 32.1),
                    forceTestEnabled: profile.hasFans ? false : nil
                ),
                helperStatus: .notInstalled,
                activeSelection: .preset(FanPreset.autoPresetID)
            )

        case .thermalWarning:
            let maxTargets = Dictionary(uniqueKeysWithValues: profile.fanRanges.map { ($0.index, $0.maxRPM) })
            let fans = makeFans(profile: profile, mode: .manual, fraction: 1.0, explicitTargets: maxTargets)
            let override = ThermalOverrideState(
                triggeredAt: now.addingTimeInterval(-12),
                triggerTempC: 97.1,
                currentTempC: 97.1,
                thresholdTempC: 95.0,
                recoveryTempC: 87.0,
                previousSelection: .preset(lightID)
            )
            return wrapSnapshot(
                telemetry: makeTelemetry(
                    fans: fans,
                    thermal: makeThermal(soc: 96.4, cpu: 97.1, gpu: 81.3, battery: 36.2, ssd: 41.0),
                    forceTestEnabled: true
                ),
                helperStatus: .connected(version: MacFanCurveIdentifiers.helperVersion),
                activeSelection: .preset(lightID),
                thermalOverride: override
            )

        case .conflict:
            let fans = makeFans(profile: profile, mode: .manual, fraction: 0.25)
            return wrapSnapshot(
                telemetry: makeTelemetry(
                    fans: fans,
                    thermal: makeThermal(soc: 58.2, cpu: 60.4, gpu: 46.8, battery: 31.4, ssd: 32.8),
                    forceTestEnabled: true
                ),
                helperStatus: .connected(version: MacFanCurveIdentifiers.helperVersion),
                activeSelection: .preset(balancedID),
                conflicts: [
                    CompetingControllerInfo(processName: "Macs Fan Control", displayName: "Macs Fan Control", pid: 4821, source: .runningProcess),
                    CompetingControllerInfo(processName: "iStatMenusFans", displayName: "iStat Menus", pid: 1094, source: .runningProcess),
                ]
            )

        case .fullBlast:
            let maxTargets = Dictionary(uniqueKeysWithValues: profile.fanRanges.map { ($0.index, $0.maxRPM) })
            let fans = makeFans(profile: profile, mode: .manual, fraction: 1.0, explicitTargets: maxTargets)
            return wrapSnapshot(
                telemetry: makeTelemetry(
                    fans: fans,
                    thermal: makeThermal(soc: 74.5, cpu: 76.2, gpu: 64.0, battery: 33.1, ssd: 36.5),
                    forceTestEnabled: true
                ),
                helperStatus: .connected(version: MacFanCurveIdentifiers.helperVersion),
                activeSelection: .preset(FanPreset.fullBlastPresetID)
            )

        case .error:
            let fans = makeFans(profile: profile, mode: .auto, fraction: 0.02)
            return wrapSnapshot(
                telemetry: makeTelemetry(
                    fans: fans,
                    thermal: makeThermal(soc: 55.1, cpu: 56.9, gpu: 45.0, battery: 31.2, ssd: 32.5),
                    forceTestEnabled: false
                ),
                helperStatus: .disconnected(reason: MacFanCurveL10n.string("helper.status.not_responding")),
                activeSelection: .preset(FanPreset.autoPresetID),
                lastError: MacFanCurveL10n.string("error.mock_connection_refused")
            )
        }
    }
}
