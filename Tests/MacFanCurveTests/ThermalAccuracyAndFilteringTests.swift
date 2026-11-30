import Foundation
import Testing
import os
@testable import SMCKit
@testable import MacFanCurveCore

/// Minimal in-memory SMC transport for cross-generation thermal sensor discovery and aggregation tests.
private final class ThermalTestSMCTransport: SMCKeyTransport, Sendable {
    struct State: Sendable {
        var keyInfos: [String: SMCKeyInfo] = [:]
        var values: [String: [UInt8]] = [:]
        var enumeratedKeys: [String]? = nil
    }

    let state = OSAllocatedUnfairLock(initialState: State())

    func setFloat(_ key: String, _ value: Float) {
        let bits = value.bitPattern
        let bytes: [UInt8] = [
            UInt8(bits & 0xFF),
            UInt8((bits >> 8) & 0xFF),
            UInt8((bits >> 16) & 0xFF),
            UInt8((bits >> 24) & 0xFF),
        ]
        state.withLock { s in
            s.keyInfos[key] = SMCKeyInfo(key: key, dataSize: 4, dataType: SMCDataCodec.typeFloat, dataAttributes: 0xD4)
            s.values[key] = bytes
        }
    }

    func setUInt8(_ key: String, _ value: UInt8) {
        state.withLock { s in
            s.keyInfos[key] = SMCKeyInfo(key: key, dataSize: 1, dataType: SMCDataCodec.typeUInt8, dataAttributes: 0xD4)
            s.values[key] = [value]
        }
    }

    func finalizeEnumeration() {
        state.withLock { s in
            s.enumeratedKeys = Array(s.keyInfos.keys).sorted()
        }
    }

    func keyInfo(for key: String) throws -> SMCKeyInfo {
        try state.withLock { s in
            guard let info = s.keyInfos[key] else { throw SMCError.keyNotFound(key) }
            return info
        }
    }

    func readRawBytes(for key: String) throws -> (info: SMCKeyInfo, bytes: [UInt8]) {
        try state.withLock { s in
            guard let info = s.keyInfos[key], let bytes = s.values[key] else {
                throw SMCError.keyNotFound(key)
            }
            return (info, bytes)
        }
    }

    func writeRawBytes(_ bytes: [UInt8], for key: String) throws {
        throw SMCError.permissionDenied("read-only test transport")
    }

    func enumerateAllKeys() throws -> [String] {
        try state.withLock { s in
            guard let keys = s.enumeratedKeys else { throw SMCError.keyNotFound("#KEY") }
            return keys
        }
    }
}

@Suite("Cross-Generation Thermal Accuracy, Variant Filtering & Safety Watchdog")
struct ThermalAccuracyAndFilteringTests {
    @Test("MacBookPro17,1 (2020 M1 base) keeps ONLY *a variants, strips *b/*x/*z and TCMz, and prevents false watchdog triggers")
    func m1BaseFourVariantFilteringAndNoFalseWatchdog() throws {
        let transport = ThermalTestSMCTransport()
        transport.setUInt8("FNum", 0)

        // Realistic MacBookPro17,1 idle + brief burst dump:
        // *a = real filtered core temps (30.84..35.47°C, avg 33.72°C)
        // *b = +7..10°C offset; *x = instant peak; *z & TCMz = +15..20°C guardband (up to 98°C!)
        let stems: [(stem: String, a: Float, b: Float, x: Float, z: Float)] = [
            ("Te0", 31.93, 39.50, 33.30, 53.30),
            ("Te3", 30.84, 39.54, 32.73, 52.73),
            ("Tp2", 34.23, 43.33, 38.88, 53.88),
            ("Tp3", 34.17, 41.57, 40.95, 52.95),
            ("Tp4", 35.47, 45.57, 78.00, 98.00), // Guardband *z hits 98°C while real *a is 35.47°C!
            ("Tp5", 32.56, 42.76, 35.33, 51.33),
            ("Tp7", 34.50, 43.60, 40.41, 55.41),
            ("Tp8", 35.09, 42.49, 40.67, 52.67),
            ("Tp9", 34.69, 44.79, 40.66, 57.66),
        ]
        for entry in stems {
            transport.setFloat("\(entry.stem)a", entry.a)
            transport.setFloat("\(entry.stem)b", entry.b)
            transport.setFloat("\(entry.stem)x", entry.x)
            transport.setFloat("\(entry.stem)z", entry.z)
        }
        // Inactive M1 base GPU keys (0°C at idle) and SoC aggregates
        transport.setFloat("Tg1b", 0.0)
        transport.setFloat("Tg4b", 0.0)
        transport.setFloat("TCMb", 45.57)
        transport.setFloat("TCMz", 98.00)
        transport.setFloat("TB0T", 30.20)
        transport.finalizeEnumeration()

        let smc = LiveSMCProvider(
            transport: transport,
            hardwareModel: "MacBookPro17,1",
            chipInfo: AppleSiliconChipInfo.parse(brandString: "Apple M1", modelIdentifier: "MacBookPro17,1")
        )
        let snapshot = try smc.readSnapshot()
        let cpuIDs = Set(snapshot.temperatures.filter { $0.kind == .cpu }.map(\.id))
        let allIDs = Set(snapshot.temperatures.map(\.id))

        #expect(cpuIDs == Set(["Te0a", "Te3a", "Tp2a", "Tp3a", "Tp4a", "Tp5a", "Tp7a", "Tp8a", "Tp9a"]))
        #expect(!allIDs.contains("TCMz"))
        #expect(!allIDs.contains("Tp4z"))
        #expect(!allIDs.contains("Tp4x"))
        #expect(!allIDs.contains("Tp4b"))

        let thermal = ThermalSnapshot.from(sensors: snapshot.temperatures.map(ThermalSensorReading.init(smcReading:)))
        let expectedAvg = stems.map { Double($0.a) }.reduce(0, +) / Double(stems.count)
        #expect(abs((thermal.primaryTempC ?? 0) - expectedAvg) < 0.02)
        #expect(abs((thermal.cpuTempC ?? 0) - expectedAvg) < 0.02)
        #expect(abs((thermal.maxTempC ?? 0) - 35.47) < 0.02)

        // Watchdog must NOT false-trigger despite Tp4z / TCMz == 98°C
        let watchdog = ThermalSafetyWatchdog(minimumHoldSeconds: 5.0)
        let action = watchdog.evaluate(
            thermal: thermal,
            preferences: AppPreferences(thermalProtectionEnabled: true, thermalProtectionThresholdC: 95.0),
            activeSelection: .preset(FanPreset.lightSeedPresetID),
            resolvedActiveMode: .custom(.linked(rpm: 2500)),
            currentOverride: nil
        )
        #expect(action == .none)
    }

    @Test("Mac15,6 (M3 Pro) keeps ONLY Col-0 base triplets/pairs and drops Col-1 offsets, Col-2 peaks, cluster pairs, and TCMz")
    func m3ProTripletsPairsAndClusterPeakExclusion() throws {
        let transport = ThermalTestSMCTransport()
        transport.setUInt8("FNum", 0)

        // Real Mac15,6 Tp* layout: 12 triplets + 1 length-6 stacked triplet (Tp0R..Tp0W) + base-62 wrap (Tp0y/0z/10)
        let tpTriplets: [(String, Float, String, Float, String, Float)] = [
            ("Tp04", 41.95, "Tp05", 48.05, "Tp06", 52.33),
            ("Tp0C", 41.96, "Tp0D", 48.06, "Tp0E", 49.69),
            ("Tp0K", 41.94, "Tp0L", 48.04, "Tp0M", 49.59),
            ("Tp0R", 41.22, "Tp0S", 47.32, "Tp0T", 46.44),
            ("Tp0U", 43.51, "Tp0V", 50.81, "Tp0W", 58.53),
            ("Tp0a", 43.68, "Tp0b", 50.98, "Tp0c", 54.86),
            ("Tp0g", 43.66, "Tp0h", 50.96, "Tp0i", 53.48),
            ("Tp0m", 42.31, "Tp0n", 49.61, "Tp0o", 46.06),
            ("Tp0u", 43.93, "Tp0v", 53.23, "Tp0w", 49.25),
            ("Tp0y", 44.09, "Tp0z", 53.39, "Tp10", 49.17),
            ("Tp16", 42.19, "Tp17", 48.29, "Tp18", 51.41),
            ("Tp1E", 42.04, "Tp1F", 48.14, "Tp1G", 51.95),
            ("Tp1I", 43.86, "Tp1J", 51.16, "Tp1K", 62.80),
            ("Tp1Q", 43.91, "Tp1R", 51.21, "Tp1S", 63.97),
        ]
        for (k0, v0, k1, v1, k2, v2) in tpTriplets {
            transport.setFloat(k0, v0)
            transport.setFloat(k1, v1)
            transport.setFloat(k2, v2)
        }
        // Mac15,6 Tp3* [Col-1, Col-2] cluster aggregate pairs
        transport.setFloat("Tp3O", 47.68)
        transport.setFloat("Tp3P", 58.53)
        transport.setFloat("Tp3S", 48.09)
        transport.setFloat("Tp3T", 49.25)
        transport.setFloat("Tp3W", 47.92)
        transport.setFloat("Tp3X", 72.25)

        // Real Mac15,6 Te* layout: 2 triplets + merged length-7 cluster block (Te0P..Te0V)
        transport.setFloat("Te04", 38.65)
        transport.setFloat("Te05", 44.45)
        transport.setFloat("Te06", 51.02)
        transport.setFloat("Te0G", 37.87)
        transport.setFloat("Te0H", 43.67)
        transport.setFloat("Te0I", 47.70)
        transport.setFloat("Te0P", 45.16)
        transport.setFloat("Te0Q", 51.02)
        transport.setFloat("Te0R", 37.80)
        transport.setFloat("Te0S", 45.80)
        transport.setFloat("Te0T", 51.95)
        transport.setFloat("Te0U", 46.30)
        transport.setFloat("Te0V", 51.95)

        // Real Mac15,6 Tg* layout: 9 [Col-0, Col-1] GPU pairs
        let tgPairs: [(String, Float, String, Float)] = [
            ("Tg00", 37.76, "Tg01", 42.56),
            ("Tg04", 37.55, "Tg05", 43.65),
            ("Tg0C", 37.87, "Tg0D", 43.97),
            ("Tg0K", 37.95, "Tg0L", 44.05),
            ("Tg0U", 37.74, "Tg0V", 43.84),
            ("Tg0u", 37.99, "Tg0v", 44.09),
            ("Tg12", 37.86, "Tg13", 43.96),
            ("Tg1A", 37.80, "Tg1B", 43.90),
            ("Tg1k", 37.93, "Tg1l", 44.03),
        ]
        for (k0, v0, k1, v1) in tgPairs {
            transport.setFloat(k0, v0)
            transport.setFloat(k1, v1)
        }

        transport.setFloat("TCMb", 53.39)
        transport.setFloat("TCMz", 72.25)
        transport.finalizeEnumeration()

        let smc = LiveSMCProvider(
            transport: transport,
            hardwareModel: "Mac15,6",
            chipInfo: AppleSiliconChipInfo.parse(brandString: "Apple M3 Pro", modelIdentifier: "Mac15,6")
        )
        let snapshot = try smc.readSnapshot()
        let cpuIDs = Set(snapshot.temperatures.filter { $0.kind == .cpu }.map(\.id))
        let gpuIDs = Set(snapshot.temperatures.filter { $0.kind == .gpu }.map(\.id))
        let allIDs = Set(snapshot.temperatures.map(\.id))

        let expectedCPU = Set(tpTriplets.map(\.0) + ["Te04", "Te0G", "Te0R"])
        let expectedGPU = Set(tgPairs.map(\.0))
        #expect(cpuIDs == expectedCPU)
        #expect(cpuIDs.count == 17)
        #expect(gpuIDs == expectedGPU)
        #expect(!allIDs.contains("TCMz"))
        #expect(!allIDs.contains("Tp3X"))
        #expect(!allIDs.contains("Tp3O"))
        for excludedTe in ["Te05", "Te06", "Te0H", "Te0I", "Te0P", "Te0Q", "Te0S", "Te0T", "Te0U", "Te0V"] {
            #expect(!allIDs.contains(excludedTe), "Expected derived/cluster-peak key \(excludedTe) to be excluded")
        }

        // Verify accurate localized thermal-sensor naming (14 Tp* + 3 Te* = 17 diodes != 11 physical CPU cores; 9 Tg* != 14 GPU cores).
        let activeLang = MacFanCurveL10n.currentLanguage
        let localizedSnap = try MacFanCurveL10n.withLanguage(activeLang) { try smc.readSnapshot() }
        let tpNames = localizedSnap.temperatures.filter { $0.id.hasPrefix("Tp") }.map(\.name)
        let teNames = localizedSnap.temperatures.filter { $0.id.hasPrefix("Te") }.map(\.name)
        let tgNames = localizedSnap.temperatures.filter { $0.kind == .gpu }.map(\.name)
        MacFanCurveL10n.withLanguage(activeLang) {
            #expect(tpNames == (1...14).map { MacFanCurveL10n.format("sensor.pcore_zone", $0) })
            #expect(teNames == (1...3).map { MacFanCurveL10n.format("sensor.ecore_zone", $0) })
            #expect(tgNames == (1...9).map { MacFanCurveL10n.format("sensor.gpu", $0) })
            #expect(localizedSnap.temperatures.allSatisfy { !$0.name.contains("核心") && !$0.name.contains("参考") })
        }

        let thermal = ThermalSnapshot.from(sensors: snapshot.temperatures.map(ThermalSensorReading.init(smcReading:)))
        let expectedCPUAvg = (tpTriplets.map { Double($0.1) } + [38.65, 37.87, 37.80]).reduce(0, +) / 17.0
        let expectedGPUAvg = tgPairs.map { Double($0.1) }.reduce(0, +) / Double(tgPairs.count)

        #expect(abs((thermal.primaryTempC ?? 0) - expectedCPUAvg) < 0.02)
        #expect(abs((thermal.cpuTempC ?? 0) - expectedCPUAvg) < 0.02)
        #expect(abs((thermal.gpuTempC ?? 0) - expectedGPUAvg) < 0.02)
        // Hottest real core is Tp0y (44.09°C), NOT TCMb (53.39°C) and NOT TCMz (72.25°C)
        #expect(abs((thermal.maxTempC ?? 0) - 44.09) < 0.02)
    }

    @Test("Interior triplet recovery handles warm load, len-5 [pair+triplet], and rejects all-cluster-peak blocks")
    func interiorTripletRecoveryEdgeCasesAndZeroFalsePositives() throws {
        // Case 1: Live warm-load Mac15,6 Te* values (6E + 4P load): Te0R recovered, Te0P/0Q/0S/0T/0U/0V excluded.
        let warmLoad = ThermalTestSMCTransport()
        warmLoad.setUInt8("FNum", 0)
        for (k, v) in [
            ("Te04", Float(45.74)), ("Te05", 51.54), ("Te06", 57.48),
            ("Te0G", 40.39), ("Te0H", 46.19), ("Te0I", 51.56),
            ("Te0P", 52.23), ("Te0Q", 57.48),
            ("Te0R", 39.14), ("Te0S", 47.14), ("Te0T", 53.16),
            ("Te0U", 47.64), ("Te0V", 53.16),
        ] { warmLoad.setFloat(k, v) }
        warmLoad.finalizeEnumeration()
        let warmSnap = try LiveSMCProvider(transport: warmLoad, hardwareModel: "Mac15,6").readSnapshot()
        #expect(Set(warmSnap.temperatures.map(\.id)) == Set(["Te04", "Te0G", "Te0R"]))

        // Case 2: Length-5 [pair(2) + triplet(3)] recovers interior Col-0 Te0R without admitting leading pair Te0P/0Q.
        let len5 = ThermalTestSMCTransport()
        len5.setUInt8("FNum", 0)
        for (k, v) in [
            ("Te04", Float(34.72)), ("Te05", 40.52), ("Te06", 44.52),
            ("Te0P", 41.22), ("Te0Q", 44.52), ("Te0R", 34.43), ("Te0S", 42.43), ("Te0T", 48.34),
        ] { len5.setFloat(k, v) }
        len5.finalizeEnumeration()
        let len5Snap = try LiveSMCProvider(transport: len5, hardwareModel: "Mac15,6").readSnapshot()
        #expect(Set(len5Snap.temperatures.map(\.id)) == Set(["Te04", "Te0R"]))

        // Case 3: Adversarial length-7 block containing ONLY cluster-peak pairs + stray admits ZERO false positives.
        let adversarial = ThermalTestSMCTransport()
        adversarial.setUInt8("FNum", 0)
        for (k, v) in [
            ("Te04", Float(34.72)), ("Te05", 40.52), ("Te06", 44.52),
            ("Te0P", 45.00), ("Te0Q", 51.00), ("Te0R", 45.50), ("Te0S", 51.50),
            ("Te0T", 46.00), ("Te0U", 52.00), ("Te0V", 46.50),
        ] { adversarial.setFloat(k, v) }
        adversarial.finalizeEnumeration()
        let advSnap = try LiveSMCProvider(transport: adversarial, hardwareModel: "Mac15,6").readSnapshot()
        #expect(Set(advSnap.temperatures.map(\.id)) == Set(["Te04"]))
    }

    @Test("Ambient whitelist accepts TW0P/TPSP and curated Ta* airflow/intake keys while rejecting PMU/noisy/generic keys")
    func ambientWhitelistTW0PTPSPAndCuratedTaLabels() throws {
        let transport = ThermalTestSMCTransport()
        transport.setUInt8("FNum", 0)

        // Curated M3 Pro ambient keys (should be accepted with accurate bilingual names)
        for (k, v) in [
            ("TW0P", Float(34.93)), ("TPSP", 34.43),
            ("TaLP", 34.62), ("TaRF", 35.34), ("TaLT", 29.99), ("TaRT", 28.78),
            ("Ts0P", 29.25), ("Ts1P", 27.81),
        ] { transport.setFloat(k, v) }

        // Undocumented/redundant Ta*, zeroed Ta0*, noisy PMU/TP*, and non-whitelisted TW* MUST be rejected
        for (k, v) in [
            ("TaLW", Float(29.63)), ("TaRW", 28.78), ("TaTP", 34.77), ("Ta04", 25.00),
            ("TPD0", 40.69), ("TPDf", 39.80), ("TPDX", 41.00), ("TPMP", 34.60), ("TP1b", 40.10),
            ("TW1X", 36.00), ("TW00", 35.00), ("Ts00", 33.00),
        ] { transport.setFloat(k, v) }
        transport.finalizeEnumeration()

        let smc = LiveSMCProvider(
            transport: transport,
            hardwareModel: "Mac15,6",
            chipInfo: AppleSiliconChipInfo.parse(brandString: "Apple M3 Pro", modelIdentifier: "Mac15,6")
        )

        let expectedIDs = Set(["TW0P", "TPSP", "TaLP", "TaRF", "TaLT", "TaRT", "Ts0P", "Ts1P"])
        try MacFanCurveL10n.withLanguage("zh-Hans") {
            let snap = try smc.readSnapshot()
            let ambient = snap.temperatures.filter { $0.kind == .ambient }
            #expect(Set(ambient.map(\.id)) == expectedIDs)
            let byID = Dictionary(uniqueKeysWithValues: ambient.map { ($0.id, $0.name) })
            #expect(byID["TW0P"] == "无线模块")
            #expect(byID["TPSP"] == "供电区域")
            #expect(byID["TaLP"] == "左侧气流")
            #expect(byID["TaRF"] == "右侧气流")
            #expect(byID["TaLT"] == "左侧进风口")
            #expect(byID["TaRT"] == "右侧进风口")
            #expect(byID["Ts0P"] == "掌托左侧")
            #expect(byID["Ts1P"] == "掌托右侧")
            #expect(!ambient.contains { $0.name.contains("机身传感器") })
        }

        try MacFanCurveL10n.withLanguage("en") {
            let snap = try smc.readSnapshot()
            let ambient = snap.temperatures.filter { $0.kind == .ambient }
            #expect(Set(ambient.map(\.id)) == expectedIDs)
            let byID = Dictionary(uniqueKeysWithValues: ambient.map { ($0.id, $0.name) })
            #expect(byID["TW0P"] == "AirPort")
            #expect(byID["TPSP"] == "Power Supply")
            #expect(byID["TaLP"] == "Left Airflow")
            #expect(byID["TaRF"] == "Right Airflow")
            #expect(byID["TaLT"] == "Left Intake")
            #expect(byID["TaRT"] == "Right Intake")
            #expect(byID["Ts0P"] == "Left Palm Rest")
            #expect(byID["Ts1P"] == "Right Palm Rest")
            #expect(!ambient.contains { $0.name.contains("Chassis Sensor") })
        }
    }

    @Test("MacBookPro18,3 (M1 Pro) and M2 spaced keys are all preserved and averaged accurately")
    func m1ProAndM2SpacedKeysPreserved() throws {
        // M1 Pro spaced layout (note uppercase Tp0X must be preserved!)
        let m1ProTransport = ThermalTestSMCTransport()
        m1ProTransport.setUInt8("FNum", 0)
        let m1ProCPU: [(String, Float)] = [
            ("Tp01", 40.0), ("Tp05", 41.0), ("Tp09", 42.0), ("Tp0D", 43.0), ("Tp0H", 44.0),
            ("Tp0L", 45.0), ("Tp0P", 46.0), ("Tp0T", 47.0), ("Tp0X", 48.0), ("Tp0b", 49.0),
        ]
        let m1ProGPU: [(String, Float)] = [
            ("Tg05", 36.0), ("Tg0D", 38.0), ("Tg0L", 40.0), ("Tg0T", 42.0),
        ]
        for (k, v) in m1ProCPU { m1ProTransport.setFloat(k, v) }
        for (k, v) in m1ProGPU { m1ProTransport.setFloat(k, v) }
        // Standalone lowercase *z/*x must still be stripped even on spaced layouts
        m1ProTransport.setFloat("Tp4z", 79.0)
        m1ProTransport.setFloat("Te3x", 75.0)
        m1ProTransport.setFloat("TCMz", 82.0)
        m1ProTransport.finalizeEnumeration()

        let m1ProSMC = LiveSMCProvider(
            transport: m1ProTransport,
            hardwareModel: "MacBookPro18,3",
            chipInfo: AppleSiliconChipInfo.parse(brandString: "Apple M1 Pro", modelIdentifier: "MacBookPro18,3")
        )
        let m1Lang = MacFanCurveL10n.currentLanguage
        let m1ProSnap = try MacFanCurveL10n.withLanguage(m1Lang) { try m1ProSMC.readSnapshot() }
        let m1ProCPUSensors = m1ProSnap.temperatures.filter { $0.kind == .cpu }
        let m1ProGPUSensors = m1ProSnap.temperatures.filter { $0.kind == .gpu }
        #expect(Set(m1ProCPUSensors.map(\.id)) == Set(m1ProCPU.map(\.0)))
        #expect(Set(m1ProGPUSensors.map(\.id)) == Set(m1ProGPU.map(\.0)))
        MacFanCurveL10n.withLanguage(m1Lang) {
            #expect(m1ProCPUSensors.map(\.name) == (1...10).map { MacFanCurveL10n.format("sensor.cpu", $0) })
            #expect(m1ProGPUSensors.map(\.name) == (1...4).map { MacFanCurveL10n.format("sensor.gpu", $0) })
        }

        let m1ProThermal = ThermalSnapshot.from(sensors: m1ProSnap.temperatures.map(ThermalSensorReading.init(smcReading:)))
        #expect(abs((m1ProThermal.primaryTempC ?? 0) - 44.5) < 0.01)
        #expect(abs((m1ProThermal.gpuTempC ?? 0) - 39.0) < 0.01)
        #expect(abs((m1ProThermal.maxTempC ?? 0) - 49.0) < 0.01)

        // M4 stacked 9-key triplet run (Tp0X..Tp0f) + GPU pairs
        let m4Transport = ThermalTestSMCTransport()
        m4Transport.setUInt8("FNum", 0)
        for (k, v) in [
            ("Tp0X", Float(42.0)), ("Tp0Y", 48.0), ("Tp0Z", 55.0),
            ("Tp0a", 43.0), ("Tp0b", 49.0), ("Tp0c", 56.0),
            ("Tp0d", 44.0), ("Tp0e", 50.0), ("Tp0f", 57.0),
            ("Tg0G", 38.0), ("Tg0H", 44.0), ("Tg0K", 40.0), ("Tg0L", 46.0),
        ] {
            m4Transport.setFloat(k, v)
        }
        m4Transport.finalizeEnumeration()

        let m4SMC = LiveSMCProvider(
            transport: m4Transport,
            hardwareModel: "Mac16,8",
            chipInfo: AppleSiliconChipInfo.parse(brandString: "Apple M4 Pro", modelIdentifier: "Mac16,8")
        )
        let m4Snap = try m4SMC.readSnapshot()
        #expect(Set(m4Snap.temperatures.filter { $0.kind == .cpu }.map(\.id)) == Set(["Tp0X", "Tp0a", "Tp0d"]))
        #expect(Set(m4Snap.temperatures.filter { $0.kind == .gpu }.map(\.id)) == Set(["Tg0G", "Tg0K"]))
    }

    @Test("Real hot-core >= 95°C still triggers ThermalSafetyWatchdog even when core average is below threshold")
    func realHotCoreTriggersWatchdogDespiteLowerAverage() {
        let thermal = ThermalSnapshot.from(sensors: [
            ThermalSensorReading(id: "Tp2a", name: "CPU 传感器 1", category: .cpu, celsius: 84.0),
            ThermalSensorReading(id: "Tp3a", name: "CPU 传感器 2", category: .cpu, celsius: 86.0),
            ThermalSensorReading(id: "Tp4a", name: "CPU 传感器 3", category: .cpu, celsius: 86.0),
            ThermalSensorReading(id: "Tp5a", name: "CPU 传感器 4", category: .cpu, celsius: 96.0),
        ])

        // Average core display is 88.0°C (< 95°C), while real hottest core maxTempC is 96.0°C (>= 95°C)
        #expect(abs((thermal.primaryTempC ?? 0) - 88.0) < 0.01)
        #expect(abs((thermal.maxTempC ?? 0) - 96.0) < 0.01)

        let watchdog = ThermalSafetyWatchdog(minimumHoldSeconds: 5.0)
        let action = watchdog.evaluate(
            thermal: thermal,
            preferences: AppPreferences(thermalProtectionEnabled: true, thermalProtectionThresholdC: 95.0),
            activeSelection: .preset(FanPreset.lightSeedPresetID),
            resolvedActiveMode: .custom(.linked(rpm: 2800)),
            currentOverride: nil
        )
        guard case .engageFullBlast(let state) = action else {
            Issue.record("Expected ThermalSafetyWatchdog to engage Full Blast when a real core reaches 96.0°C")
            return
        }
        #expect(abs(state.triggerTempC - 96.0) < 0.01)
    }

    @Test("TCMb acts strictly as last-resort .soc fallback only when zero CPU/GPU sensors exist")
    func tcmbLastResortFallbackOnly() {
        let withCPU = ThermalSnapshot.from(sensors: [
            ThermalSensorReading(id: "TCMb", name: "SoC 综合传感（参考）", category: .soc, celsius: 58.0),
            ThermalSensorReading(id: "Tp04", name: "性能核区传感器 1", category: .cpu, celsius: 41.0),
            ThermalSensorReading(id: "Tp0C", name: "性能核区传感器 2", category: .cpu, celsius: 43.0),
        ])
        #expect(abs((withCPU.primaryTempC ?? 0) - 42.0) < 0.01)
        #expect(abs((withCPU.socTempC ?? 0) - 42.0) < 0.01)
        #expect(abs((withCPU.maxTempC ?? 0) - 43.0) < 0.01)

        let socOnly = ThermalSnapshot.from(sensors: [
            ThermalSensorReading(id: "TCMb", name: "SoC 综合传感（参考）", category: .soc, celsius: 51.5),
        ])
        #expect(socOnly.cpuTempC == nil)
        #expect(socOnly.gpuTempC == nil)
        #expect(abs((socOnly.socTempC ?? 0) - 51.5) < 0.01)
        #expect(abs((socOnly.primaryTempC ?? 0) - 51.5) < 0.01)
        #expect(abs((socOnly.maxTempC ?? 0) - 51.5) < 0.01)
    }
}
