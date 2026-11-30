import Foundation
import Testing
@testable import MacFanCurveCore

@Suite("Thermal Monitor Sensor Grouping, Averages & Accurate Sensor Labels")
struct ThermalMonitorViewTests {
    @Test("Groups all detected sensor categories in canonical display order without silent drops")
    func canonicalDisplayOrderAndAllCategoriesPresent() {
        // Deliberately supply sensors in scrambled reverse order across all 7 SensorCategory cases.
        let readings: [ThermalSensorReading] = [
            ThermalSensorReading(id: "TX99", name: "自定义传感器", category: .other, celsius: 39.0),
            ThermalSensorReading(id: "TCMb", name: "SoC 综合传感（参考）", category: .soc, celsius: 52.2),
            ThermalSensorReading(id: "Ts1P", name: "掌托右侧", category: .ambient, celsius: 27.5),
            ThermalSensorReading(id: "TaLP", name: "左侧气流", category: .ambient, celsius: 34.5),
            ThermalSensorReading(id: "TB2T", name: "电池 3", category: .battery, celsius: 29.6),
            ThermalSensorReading(id: "TB0T", name: "电池 1", category: .battery, celsius: 29.0),
            ThermalSensorReading(id: "TH0x", name: "SSD 主控", category: .storage, celsius: 31.0),
            ThermalSensorReading(id: "TH0a", name: "SSD 传感器 A", category: .storage, celsius: 30.0),
            ThermalSensorReading(id: "Tg0K", name: "GPU 传感器 2", category: .gpu, celsius: 37.4),
            ThermalSensorReading(id: "Tg00", name: "GPU 传感器 1", category: .gpu, celsius: 36.6),
            ThermalSensorReading(id: "Te04", name: "能效核区传感器 1", category: .cpu, celsius: 37.5),
            ThermalSensorReading(id: "Tp0C", name: "性能核区传感器 2", category: .cpu, celsius: 41.5),
            ThermalSensorReading(id: "Tp04", name: "性能核区传感器 1", category: .cpu, celsius: 41.0),
        ]

        MacFanCurveL10n.withLanguage(MacFanCurveL10n.currentLanguage) {
            let snapshot = ThermalSnapshot.from(sensors: readings)
            let groups = snapshot.sensorGroups

            #expect(groups.map(\.category) == [.cpu, .gpu, .storage, .battery, .ambient, .soc, .other])
            #expect(Set(groups.map(\.category)) == Set(SensorCategory.allCases))
            #expect(snapshot.validSensorCount == readings.count)
            #expect(groups.map(\.title) == SensorCategory.thermalMonitorDisplayOrder.map(\.groupTitle))

            // Multi-sensor groups are collapsible; single-sensor groups report isCollapsible == false.
            let byCategory = Dictionary(uniqueKeysWithValues: groups.map { ($0.category, $0) })
            #expect(byCategory[.cpu]?.isCollapsible == true)
            #expect(byCategory[.gpu]?.isCollapsible == true)
            #expect(byCategory[.storage]?.isCollapsible == true)
            #expect(byCategory[.battery]?.isCollapsible == true)
            #expect(byCategory[.ambient]?.isCollapsible == true)
            #expect(byCategory[.soc]?.isCollapsible == false)
            #expect(byCategory[.other]?.isCollapsible == false)
            #expect(byCategory[.soc]?.isReferencePackageGroup == true)
            #expect(byCategory[.cpu]?.countSummary == MacFanCurveL10n.format("thermal.sensor_count.plural", 3))
            #expect(byCategory[.gpu]?.countSummary == MacFanCurveL10n.format("thermal.sensor_count.plural", 2))
            #expect(byCategory[.storage]?.countSummary == MacFanCurveL10n.format("thermal.sensor_count.plural", 2))
            #expect(byCategory[.battery]?.countSummary == MacFanCurveL10n.format("thermal.sensor_count.plural", 2))
            #expect(byCategory[.ambient]?.countSummary == MacFanCurveL10n.format("thermal.sensor_count.plural", 2))
            #expect(byCategory[.soc]?.countSummary == MacFanCurveL10n.format("thermal.sensor_count.singular", 1))
            #expect(SensorCategory.allCases.allSatisfy { $0.countUnitLabel == MacFanCurveL10n.string("thermal.sensor_count.unit") })
            #expect(groups.allSatisfy { !$0.title.contains("核心") && !$0.countSummary.contains("核心") })
        }
    }

    @Test("Computes exact arithmetic mean averageCelsius and maxCelsius per sensor group")
    func arithmeticMeanAndMaxPerGroup() {
        let readings: [ThermalSensorReading] = [
            ThermalSensorReading(id: "Tp04", name: "性能核区传感器 1", category: .cpu, celsius: 40.0),
            ThermalSensorReading(id: "Tp0C", name: "性能核区传感器 2", category: .cpu, celsius: 42.0),
            ThermalSensorReading(id: "Tp0K", name: "性能核区传感器 3", category: .cpu, celsius: 44.0),
            ThermalSensorReading(id: "Te04", name: "能效核区传感器 1", category: .cpu, celsius: 38.0),
            ThermalSensorReading(id: "Tg00", name: "GPU 传感器 1", category: .gpu, celsius: 35.5),
            ThermalSensorReading(id: "Tg04", name: "GPU 传感器 2", category: .gpu, celsius: 37.5),
            ThermalSensorReading(id: "Tg0C", name: "GPU 传感器 3", category: .gpu, celsius: 38.0),
            ThermalSensorReading(id: "TB0T", name: "电池 1", category: .battery, celsius: 29.0),
            ThermalSensorReading(id: "TB1T", name: "电池 2", category: .battery, celsius: 29.5),
            ThermalSensorReading(id: "TB2T", name: "电池 3", category: .battery, celsius: 30.0),
        ]

        let snapshot = ThermalSnapshot.from(sensors: readings)
        let byCategory = Dictionary(uniqueKeysWithValues: snapshot.sensorGroups.map { ($0.category, $0) })

        // CPU mean = (40 + 42 + 44 + 38) / 4 = 41.0, max = 44.0
        #expect(abs((byCategory[.cpu]?.averageCelsius ?? 0) - 41.0) < 0.0001)
        #expect(abs((byCategory[.cpu]?.maxCelsius ?? 0) - 44.0) < 0.0001)

        // GPU mean = (35.5 + 37.5 + 38.0) / 3 = 37.0, max = 38.0
        #expect(abs((byCategory[.gpu]?.averageCelsius ?? 0) - 37.0) < 0.0001)
        #expect(abs((byCategory[.gpu]?.maxCelsius ?? 0) - 38.0) < 0.0001)

        // Battery mean = (29.0 + 29.5 + 30.0) / 3 = 29.5, max = 30.0
        #expect(abs((byCategory[.battery]?.averageCelsius ?? 0) - 29.5) < 0.0001)
        #expect(abs((byCategory[.battery]?.maxCelsius ?? 0) - 30.0) < 0.0001)
    }

    @Test("Deterministically sorts CPU performance-zone sensors before efficiency-zone sensors in base-62 key order")
    func deterministicSensorSortingPreservesM3ProSensorOrder() {
        let shuffled: [ThermalSensorReading] = [
            ThermalSensorReading(id: "Te0G", name: "能效核区传感器 2", category: .cpu, celsius: 37.0),
            ThermalSensorReading(id: "Tp16", name: "性能核区传感器 11", category: .cpu, celsius: 40.6),
            ThermalSensorReading(id: "Tp0a", name: "性能核区传感器 6", category: .cpu, celsius: 42.1),
            ThermalSensorReading(id: "Tp04", name: "性能核区传感器 1", category: .cpu, celsius: 40.7),
            ThermalSensorReading(id: "Te04", name: "能效核区传感器 1", category: .cpu, celsius: 37.6),
            ThermalSensorReading(id: "Tp0C", name: "性能核区传感器 2", category: .cpu, celsius: 40.6),
            ThermalSensorReading(id: "Tg1k", name: "GPU 传感器 9", category: .gpu, celsius: 36.8),
            ThermalSensorReading(id: "Tg04", name: "GPU 传感器 2", category: .gpu, celsius: 36.4),
            ThermalSensorReading(id: "Tg0C", name: "GPU 传感器 3", category: .gpu, celsius: 36.9),
            ThermalSensorReading(id: "Tg00", name: "GPU 传感器 1", category: .gpu, celsius: 36.7),
        ]

        let snapshot = ThermalSnapshot.from(sensors: shuffled)
        let cpuGroup = snapshot.sensorGroups.first { $0.category == .cpu }
        let gpuGroup = snapshot.sensorGroups.first { $0.category == .gpu }

        #expect(cpuGroup?.sensors.map(\.id) == ["Tp04", "Tp0C", "Tp0a", "Tp16", "Te04", "Te0G"])
        #expect(gpuGroup?.sensors.map(\.id) == ["Tg00", "Tg04", "Tg0C", "Tg1k"])
    }

    @Test("M3 Pro 11-core Mac15,6 sensor counts render as 16 个传感器 / 9 个传感器 rather than core counts")
    func m3ProSensorGroupCountsNeverClaimCoreCounts() {
        let tpKeys = ["Tp04", "Tp0C", "Tp0K", "Tp0R", "Tp0U", "Tp0a", "Tp0g", "Tp0m", "Tp0u", "Tp0y", "Tp16", "Tp1E", "Tp1I", "Tp1Q"]
        let teKeys = ["Te04", "Te0G"]
        let tgKeys = ["Tg00", "Tg04", "Tg0C", "Tg0K", "Tg0U", "Tg0u", "Tg12", "Tg1A", "Tg1k"]

        var readings: [ThermalSensorReading] = []
        for (idx, key) in tpKeys.enumerated() {
            readings.append(ThermalSensorReading(id: key, name: "性能核区传感器 \(idx + 1)", category: .cpu, celsius: 40.0))
        }
        for (idx, key) in teKeys.enumerated() {
            readings.append(ThermalSensorReading(id: key, name: "能效核区传感器 \(idx + 1)", category: .cpu, celsius: 36.0))
        }
        for (idx, key) in tgKeys.enumerated() {
            readings.append(ThermalSensorReading(id: key, name: "GPU 传感器 \(idx + 1)", category: .gpu, celsius: 35.0))
        }

        MacFanCurveL10n.withLanguage(MacFanCurveL10n.currentLanguage) {
            let snapshot = ThermalSnapshot.from(sensors: readings)
            let byCategory = Dictionary(uniqueKeysWithValues: snapshot.sensorGroups.map { ($0.category, $0) })

            #expect(byCategory[.cpu]?.title == "CPU")
            #expect(byCategory[.cpu]?.countSummary == MacFanCurveL10n.format("thermal.sensor_count.plural", 16))
            #expect(byCategory[.gpu]?.title == "GPU")
            #expect(byCategory[.gpu]?.countSummary == MacFanCurveL10n.format("thermal.sensor_count.plural", 9))
        }
    }

    @Test("Filters non-finite and out-of-range readings and handles empty snapshots cleanly")
    func filtersInvalidReadingsAndHandlesEmptySnapshot() {
        let empty = ThermalSnapshot(sensors: [])
        #expect(empty.sensorGroups.isEmpty)
        #expect(empty.validSensorCount == 0)

        let mixed = ThermalSnapshot(sensors: [
            ThermalSensorReading(id: "Tp04", name: "性能核区传感器 1", category: .cpu, celsius: 42.5),
            ThermalSensorReading(id: "Tp0C", name: "坏点 0°C", category: .cpu, celsius: 0.0),
            ThermalSensorReading(id: "Tp0K", name: "坏点负数", category: .cpu, celsius: -5.0),
            ThermalSensorReading(id: "Tp0R", name: "坏点超限", category: .cpu, celsius: 140.0),
            ThermalSensorReading(id: "Tp0U", name: "坏点 NaN", category: .cpu, celsius: .nan),
            ThermalSensorReading(id: "Tp0a", name: "坏点 Inf", category: .cpu, celsius: .infinity),
        ])

        #expect(mixed.sensorGroups.count == 1)
        #expect(mixed.sensorGroups[0].category == .cpu)
        #expect(mixed.sensorGroups[0].sensors.map(\.id) == ["Tp04"])
        #expect(mixed.sensorGroups[0].isCollapsible == false)
        #expect(abs(mixed.sensorGroups[0].averageCelsius - 42.5) < 0.0001)
    }

    @Test("MockFanControlService produces accurate sensor groups and diode names across fan-equipped and fanless scenarios")
    func mockScenariosPopulateAccurateSensorGroups() async {
        await MacFanCurveL10n.withLanguage(MacFanCurveL10n.currentLanguage) {
            // Fan-equipped 2-fan MacBook Pro scenario
            let mbp = MockFanControlService(scenario: .normal)
            let mbpThermal = await mbp.currentSnapshot.telemetry?.thermal
            let mbpGroups = mbpThermal?.sensorGroups ?? []

            #expect(mbpGroups.map(\.category) == [.cpu, .gpu, .storage, .battery, .ambient, .soc])
            let mbpByCategory = Dictionary(uniqueKeysWithValues: mbpGroups.map { ($0.category, $0) })
            #expect((mbpByCategory[.cpu]?.sensors.count ?? 0) >= 6)
            #expect(mbpByCategory[.cpu]?.isCollapsible == true)
            #expect(mbpByCategory[.cpu]?.title == "CPU")
            #expect(mbpByCategory[.cpu]?.countSummary == MacFanCurveL10n.format("thermal.sensor_count.plural", 8))
            #expect(abs((mbpByCategory[.cpu]?.averageCelsius ?? 0) - (mbpThermal?.cpuTempC ?? -1)) < 0.001)
            #expect((mbpByCategory[.gpu]?.sensors.count ?? 0) >= 4)
            #expect(mbpByCategory[.gpu]?.isCollapsible == true)
            #expect(mbpByCategory[.gpu]?.title == "GPU")
            #expect(mbpByCategory[.gpu]?.countSummary == MacFanCurveL10n.format("thermal.sensor_count.plural", 4))
            #expect(abs((mbpByCategory[.gpu]?.averageCelsius ?? 0) - (mbpThermal?.gpuTempC ?? -1)) < 0.001)
            #expect(mbpByCategory[.storage]?.isCollapsible == true)
            #expect(mbpByCategory[.battery]?.isCollapsible == true)
            #expect(mbpByCategory[.ambient]?.isCollapsible == true)
            #expect(mbpByCategory[.soc]?.isCollapsible == false)
            #expect(mbpThermal?.sensors.allSatisfy { !$0.name.contains("核心") && !$0.name.contains("参考") } == true)

            // Desktop single-fan scenario (no battery)
            let mini = MockFanControlService(scenario: .singleFan)
            let miniGroups = await mini.currentSnapshot.telemetry?.thermal.sensorGroups ?? []
            #expect(miniGroups.map(\.category) == [.cpu, .gpu, .storage, .ambient, .soc])

            // Fanless MacBook Air scenario
            let air = MockFanControlService(scenario: .fanless)
            let airGroups = await air.currentSnapshot.telemetry?.thermal.sensorGroups ?? []
            #expect(airGroups.map(\.category) == [.cpu, .gpu, .storage, .battery, .ambient, .soc])
        }
    }

    @Test("CPU group splits into 性能核 / 能效核 subgroups with redundant prefixes stripped when both Tp* and Te* exist")
    func cpuPerformanceAndEfficiencySubgrouping() {
        let readings: [ThermalSensorReading] = [
            ThermalSensorReading(id: "Tp04", name: "性能核区传感器 1", category: .cpu, celsius: 41.0),
            ThermalSensorReading(id: "Tp0C", name: "CPU 性能核区传感器 2", category: .cpu, celsius: 42.0),
            ThermalSensorReading(id: "Tp1Q", name: "CPU 性能区传感器 14", category: .cpu, celsius: 43.0),
            ThermalSensorReading(id: "Te04", name: "能效核区传感器 1", category: .cpu, celsius: 36.0),
            ThermalSensorReading(id: "Te0G", name: "CPU 能效核区传感器 2", category: .cpu, celsius: 36.5),
            ThermalSensorReading(id: "Tg00", name: "GPU 传感器 1", category: .gpu, celsius: 35.0),
            ThermalSensorReading(id: "Tg04", name: "GPU 传感器 2", category: .gpu, celsius: 35.5),
        ]

        MacFanCurveL10n.withLanguage(MacFanCurveL10n.currentLanguage) {
            let snapshot = ThermalSnapshot.from(sensors: readings)
            let byCategory = Dictionary(uniqueKeysWithValues: snapshot.sensorGroups.map { ($0.category, $0) })

            let cpuGroup = byCategory[.cpu]!
            #expect(cpuGroup.subgroups.map(\.id) == ["performance", "efficiency"])
            #expect(cpuGroup.subgroups.map(\.title) == [
                MacFanCurveL10n.string("thermal.subgroup.performance"),
                MacFanCurveL10n.string("thermal.subgroup.efficiency"),
            ])
            #expect(cpuGroup.subgroups[0].sensors.map(\.name) == ["传感器 1", "传感器 2", "传感器 14"])
            #expect(cpuGroup.subgroups[1].sensors.map(\.name) == ["传感器 1", "传感器 2"])
            // Raw sensor names on group.sensors stay untouched for debug/CLI consumers.
            #expect(cpuGroup.sensors.first?.name == "性能核区传感器 1")

            // Non-CPU groups have empty subgroups
            #expect(byCategory[.gpu]?.subgroups.isEmpty == true)

            // Optional third "other" subgroup appears only when a non-Tp*/Te* CPU sensor coexists with Tp* and Te*
            let withOther = ThermalSnapshot.from(sensors: readings + [
                ThermalSensorReading(id: "Tc01", name: "辅助传感器", category: .cpu, celsius: 39.0),
            ])
            let cpuWithOther = withOther.sensorGroups.first { $0.category == .cpu }!
            #expect(cpuWithOther.subgroups.map(\.id) == ["performance", "efficiency", "other"])
            #expect(cpuWithOther.subgroups[2].title == MacFanCurveL10n.string("thermal.subgroup.other"))
            #expect(cpuWithOther.subgroups[2].sensors.map(\.name) == ["辅助传感器"])

            // M1 Pro / M2 chips exposing only Tp* (no Te*) return empty subgroups for a clean flat grid
            let tpOnlySnapshot = ThermalSnapshot.from(sensors: [
                ThermalSensorReading(id: "Tp01", name: "CPU 传感器 1", category: .cpu, celsius: 48.0),
                ThermalSensorReading(id: "Tp05", name: "CPU 传感器 2", category: .cpu, celsius: 49.0),
            ])
            #expect(tpOnlySnapshot.sensorGroups.first?.subgroups.isEmpty == true)
        }
    }
}
