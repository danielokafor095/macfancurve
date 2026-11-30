import Foundation
import Testing
import os
@testable import SMCKit
@testable import MacFanCurveCore

/// Minimal in-memory SMC transport for edge-case sensor filtering and cross-generation ambient whitelist tests.
private final class EdgeCaseSMCTransport: SMCKeyTransport, Sendable {
    struct State: Sendable {
        var keyInfos: [String: SMCKeyInfo] = [:]
        var values: [String: [UInt8]] = [:]
        var enumeratedKeys: [String] = []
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
        state.withLock { $0.enumeratedKeys }
    }
}

@Suite("SMCKit Interior Triplet Boundary Physics & Cross-Gen Ambient Compatibility")
struct SMCSensorEdgeCaseTests {
    @Test("Recovers Te0R under localized E-core load even when Te0P - Te0R is 0°C or -1°C")
    func recoversTe0RWhenClusterPeakTe0PEqualsOrTrailsTe0R() throws {
        for (te0P, te0Q, te0R) in [(Float(44.0), Float(49.5), Float(44.0)), (Float(44.0), Float(49.5), Float(45.0))] {
            let transport = EdgeCaseSMCTransport()
            transport.setUInt8("FNum", 0)
            for (k, v) in [
                ("Te04", Float(37.5)), ("Te05", 43.3), ("Te06", 49.5),
                ("Te0G", 36.8), ("Te0H", 42.6), ("Te0I", 48.0),
                ("Te0P", te0P), ("Te0Q", te0Q),
                ("Te0R", te0R), ("Te0S", te0R + 8.0), ("Te0T", te0R + 14.0),
                ("Te0U", te0R + 8.5), ("Te0V", te0R + 14.0),
            ] {
                transport.setFloat(k, v)
            }
            transport.finalizeEnumeration()

            let snap = try LiveSMCProvider(transport: transport, hardwareModel: "Mac15,6").readSnapshot()
            let cpuIDs = Set(snap.temperatures.filter { $0.kind == .cpu }.map(\.id))
            #expect(cpuIDs == Set(["Te04", "Te0G", "Te0R"]))
        }
    }

    @Test("Recovers leading Col-0 triplet on length-5 [triplet + pair] alongside exact triplets")
    func recoversLeadingTripletInLength5TripletPlusPairRun() throws {
        let transport = EdgeCaseSMCTransport()
        transport.setUInt8("FNum", 0)
        for (k, v) in [
            ("Te04", Float(38.65)), ("Te05", 44.45), ("Te06", 51.02),
            ("Te0G", 37.87), ("Te0H", 43.67), ("Te0I", 47.70),
            // Contiguous length-5 [triplet(Te0R/0S/0T) + cluster-peak pair(Te0U/0V)]
            ("Te0R", 37.80), ("Te0S", 45.80), ("Te0T", 51.95),
            ("Te0U", 46.30), ("Te0V", 51.95),
        ] {
            transport.setFloat(k, v)
        }
        transport.finalizeEnumeration()

        let snap = try LiveSMCProvider(transport: transport, hardwareModel: "Mac15,6").readSnapshot()
        let cpuIDs = Set(snap.temperatures.filter { $0.kind == .cpu }.map(\.id))
        #expect(cpuIDs == Set(["Te04", "Te0G", "Te0R"]))
    }

    @Test("Rejects ramping all-pair adversarial length-7 blocks with zero false positives")
    func rejectsRampingAllPairAdversarialLength7Block() throws {
        // Every consecutive cluster-peak pair ramps +3°C higher (+6°C internal pair step) + trailing stray
        let transport = EdgeCaseSMCTransport()
        transport.setUInt8("FNum", 0)
        for (k, v) in [
            ("Te04", Float(34.72)), ("Te05", 40.52), ("Te06", 44.52),
            ("Te0P", 45.00), ("Te0Q", 51.00),
            ("Te0R", 48.00), ("Te0S", 54.00),
            ("Te0T", 51.00), ("Te0U", 57.00),
            ("Te0V", 54.00),
        ] {
            transport.setFloat(k, v)
        }
        transport.finalizeEnumeration()

        let snap = try LiveSMCProvider(transport: transport, hardwareModel: "Mac15,6").readSnapshot()
        let cpuIDs = Set(snap.temperatures.filter { $0.kind == .cpu }.map(\.id))
        #expect(cpuIDs == Set(["Te04"]))
    }

    @Test("Static filterDerivedSensorVariants with readTemperature: nil skips interior guessing safely")
    func staticFilterWithoutTemperatureReaderSkipsInteriorGuessing() {
        let matches: [(key: String, kind: SMCTemperatureReading.Kind)] = [
            ("Te04", .cpu), ("Te05", .cpu), ("Te06", .cpu),
            ("Te0G", .cpu), ("Te0H", .cpu), ("Te0I", .cpu),
            ("Te0P", .cpu), ("Te0Q", .cpu), ("Te0R", .cpu), ("Te0S", .cpu),
            ("Te0T", .cpu), ("Te0U", .cpu), ("Te0V", .cpu),
        ]
        let filtered = AppleSiliconThermalSensors.filterDerivedSensorVariants(from: matches, readTemperature: nil)
        #expect(Set(filtered.map(\.key)) == Set(["Te04", "Te0G"]))
    }

    @Test("Cross-gen Ta* airflow keys (TaLF/TaRP/TaLC/TaRC) are accepted with bilingual labels while TaLW/TaRW/TaTP/Ta04/TPD*/TW* stay rejected")
    func crossGenTaAirflowAcceptanceAndStrictRejection() throws {
        let transport = EdgeCaseSMCTransport()
        transport.setUInt8("FNum", 0)

        // Cross-gen valid Ta* keys across M1/M2/M3/M4 notebooks & desktops + TW0P/TPSP
        for (k, v) in [
            ("TaLF", Float(33.2)), ("TaRP", 33.8), ("TaLC", 32.9), ("TaRC", 33.1),
            ("TW0P", 34.5), ("TPSP", 34.0),
        ] {
            transport.setFloat(k, v)
        }
        // Excluded redundant M3 Pro Ta*, zeroed Ta0*, PMU TPD*, and non-whitelisted TW*
        for (k, v) in [
            ("TaLW", Float(29.0)), ("TaRW", 28.4), ("TaTP", 33.0), ("Ta04", 25.0),
            ("TPD0", 40.2), ("TPDf", 39.8), ("TP1b", 40.5), ("TW1X", 35.1),
        ] {
            transport.setFloat(k, v)
        }
        transport.finalizeEnumeration()

        let smc = LiveSMCProvider(transport: transport, hardwareModel: "Mac14,13")
        let expected = Set(["TaLF", "TaRP", "TaLC", "TaRC", "TW0P", "TPSP"])

        try MacFanCurveL10n.withLanguage("zh-Hans") {
            let ambient = try smc.readSnapshot().temperatures.filter { $0.kind == .ambient }
            #expect(Set(ambient.map(\.id)) == expected)
            let byID = Dictionary(uniqueKeysWithValues: ambient.map { ($0.id, $0.name) })
            #expect(byID["TaLF"] == "左侧气流")
            #expect(byID["TaLC"] == "左侧气流")
            #expect(byID["TaRP"] == "右侧气流")
            #expect(byID["TaRC"] == "右侧气流")
            #expect(byID["TW0P"] == "无线模块")
            #expect(byID["TPSP"] == "供电区域")
        }

        try MacFanCurveL10n.withLanguage("en") {
            let ambient = try smc.readSnapshot().temperatures.filter { $0.kind == .ambient }
            #expect(Set(ambient.map(\.id)) == expected)
            let byID = Dictionary(uniqueKeysWithValues: ambient.map { ($0.id, $0.name) })
            #expect(byID["TaLF"] == "Left Airflow")
            #expect(byID["TaLC"] == "Left Airflow")
            #expect(byID["TaRP"] == "Right Airflow")
            #expect(byID["TaRC"] == "Right Airflow")
            #expect(byID["TW0P"] == "AirPort")
            #expect(byID["TPSP"] == "Power Supply")
        }
    }
}
