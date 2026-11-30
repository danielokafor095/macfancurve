import Foundation
import Testing
import os
@testable import SMCKit
@testable import MacFanCurveCore

/// Programmable counting SMC transport for verifying `FNum` caching and tiered `.full` vs `.essential` thermal reads.
private final class TieredCountingSMCTransport: SMCKeyTransport, Sendable {
    struct State: Sendable {
        var keyInfos: [String: SMCKeyInfo] = [:]
        var values: [String: [UInt8]] = [:]
        var readCounts: [String: Int] = [:]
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
        setRaw(key, dataType: SMCDataCodec.typeFloat, bytes: bytes)
    }

    func setUInt8(_ key: String, _ value: UInt8) {
        setRaw(key, dataType: SMCDataCodec.typeUInt8, bytes: [value])
    }

    func setRaw(_ key: String, dataType: SMCFourCC, bytes: [UInt8]) {
        state.withLock { s in
            s.keyInfos[key] = SMCKeyInfo(key: key, dataSize: UInt32(bytes.count), dataType: dataType, dataAttributes: 0xD4)
            s.values[key] = bytes
        }
    }

    func finalizeEnumeration() {
        state.withLock { s in s.enumeratedKeys = Array(s.keyInfos.keys).sorted() }
    }

    func resetReadCounts() {
        state.withLock { $0.readCounts.removeAll() }
    }

    func readCount(for key: String) -> Int {
        state.withLock { $0.readCounts[key] ?? 0 }
    }

    func totalThermalReadCount() -> Int {
        state.withLock { s in
            s.readCounts.filter { $0.key.hasPrefix("T") }.values.reduce(0, +)
        }
    }

    func configureRepresentativeMac15_6() {
        setUInt8("FNum", 2)
        setUInt8("Ftst", 0)
        for idx in 0..<2 {
            setFloat("F\(idx)Ac", 2400)
            setFloat("F\(idx)Mn", 2317)
            setFloat("F\(idx)Mx", 6800)
            setFloat("F\(idx)Tg", 2400)
            setUInt8("F\(idx)Md", 3)
        }

        // Essential: 4 CPU + 2 GPU (spaced keys so deduplication preserves all 6)
        setFloat("Tp01", 52.0)
        setFloat("Tp05", 54.0)
        setFloat("Te04", 46.0)
        setFloat("Te0G", 47.0)
        setFloat("Tg05", 43.0)
        setFloat("Tg0D", 44.0)

        // Secondary (11 sensors): 1 SoC + 3 Storage + 3 Battery + 4 Ambient
        setFloat("TCMb", 55.0)
        setFloat("TH0a", 34.0)
        setFloat("TH0b", 35.0)
        setFloat("TH0x", 36.0)
        setFloat("TB0T", 30.0)
        setFloat("TB1T", 30.5)
        setFloat("TB2T", 31.0)
        setFloat("TW0P", 35.0)
        setFloat("TPSP", 34.5)
        setFloat("TaLP", 33.0)
        setFloat("Ts0P", 29.0)
        finalizeEnumeration()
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
            s.readCounts[key, default: 0] += 1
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

@Suite("SMCKit FNum Caching, Tiered Thermal Reads & Cached ThermalSnapshot.sensorGroups")
struct SMCTieredReadAndFNumCacheTests {
    @Test("Caches FNum across repeated polls for fan-equipped, zero-fan, and missing-FNum Macs")
    func cachesFNumForAllTopologies() throws {
        // 1. Dual-fan Mac
        let dual = TieredCountingSMCTransport()
        dual.configureRepresentativeMac15_6()
        let dualSMC = LiveSMCProvider(transport: dual, hardwareModel: "Mac15,6")
        for _ in 0..<5 {
            _ = try dualSMC.readSnapshot()
            _ = try dualSMC.readFans()
        }
        #expect(dual.readCount(for: "FNum") == 1)

        // 2. Fanless Mac with FNum == 0
        let zero = TieredCountingSMCTransport()
        zero.setUInt8("FNum", 0)
        zero.setFloat("Tp01", 42.0)
        zero.finalizeEnumeration()
        let zeroSMC = LiveSMCProvider(transport: zero, hardwareModel: "Mac15,12")
        for _ in 0..<4 {
            let snap = try zeroSMC.readSnapshot()
            #expect(snap.fans.isEmpty)
        }
        #expect(zero.readCount(for: "FNum") == 1)

        // 3. Fanless Mac omitting FNum (0x84 keyNotFound)
        let missing = TieredCountingSMCTransport()
        missing.setFloat("Tp01", 42.0)
        missing.finalizeEnumeration()
        let missingSMC = LiveSMCProvider(transport: missing, hardwareModel: "Mac15,12")
        for _ in 0..<4 {
            let snap = try missingSMC.readSnapshot()
            #expect(snap.fans.isEmpty)
        }
        // keyNotFound throws before incrementing readCounts; cached count 0 still returns [] without error
        #expect(missing.readCount(for: "FNum") == 0)
    }

    @Test("Tiered .essential reads ONLY CPU/GPU (plus curve additionalKinds), merges cached secondary sensors, and cuts SMC RPCs")
    func tieredEssentialVsFullReadsAndAdditionalKinds() throws {
        let transport = TieredCountingSMCTransport()
        transport.configureRepresentativeMac15_6()
        let smc = LiveSMCProvider(transport: transport, hardwareModel: "Mac15,6")

        // 1. Cold .essential bootstraps with a .full read so secondary sensors are populated immediately
        let coldSnap = try smc.readSnapshot(mode: .essential)
        #expect(coldSnap.temperatures.count == 17)
        #expect(transport.readCount(for: "TB0T") == 1)
        #expect(transport.readCount(for: "TH0a") == 1)
        #expect(transport.readCount(for: "TaLP") == 1)

        // 2. Mutate ALL sensors; run `.essential` -> ONLY CPU & GPU are read from SMC; secondary reuse cached values!
        transport.resetReadCounts()
        transport.setFloat("Tp01", 68.0)
        transport.setFloat("Tg05", 59.0)
        transport.setFloat("TH0a", 41.0) // SSD changed, but not queried on default .essential
        transport.setFloat("TB0T", 37.0) // Battery changed, but not queried on default .essential
        transport.setFloat("TaLP", 39.0) // Ambient changed, but not queried on default .essential

        let essentialSnap = try smc.readSnapshot(mode: .essential)
        #expect(essentialSnap.temperatures.count == 17)
        #expect(transport.totalThermalReadCount() == 6) // 4 CPU + 2 GPU only (cut 17 -> 6 = -64.7%!)
        #expect(transport.readCount(for: "Tp01") == 1)
        #expect(transport.readCount(for: "Tg05") == 1)
        for skipped in ["TCMb", "TH0a", "TH0b", "TH0x", "TB0T", "TB1T", "TB2T", "TW0P", "TPSP", "TaLP", "Ts0P"] {
            #expect(transport.readCount(for: skipped) == 0, "Expected \(skipped) to be skipped on .essential")
        }
        let essByID = Dictionary(uniqueKeysWithValues: essentialSnap.temperatures.map { ($0.id, $0.celsius) })
        #expect(essByID["Tp01"] == 68.0)
        #expect(essByID["Tg05"] == 59.0)
        #expect(essByID["TH0a"] == 34.0) // Cached from full sweep
        #expect(essByID["TB0T"] == 30.0) // Cached from full sweep

        // 3. `.essential(additionalKinds: [.storage])` reads CPU + GPU + Storage, keeping Battery/Ambient/SoC cached
        transport.resetReadCounts()
        let storageCurveSnap = try smc.readSnapshot(mode: .essential(additionalKinds: [.storage]))
        #expect(transport.totalThermalReadCount() == 9) // 4 CPU + 2 GPU + 3 SSD
        #expect(transport.readCount(for: "TH0a") == 1)
        #expect(transport.readCount(for: "TB0T") == 0)
        #expect(storageCurveSnap.temperatures.first(where: { $0.id == "TH0a" })?.celsius == 41.0)
        #expect(storageCurveSnap.temperatures.first(where: { $0.id == "TB0T" })?.celsius == 30.0)

        // 4. Language switch while running `.essential` re-localizes cached secondary sensor names automatically
        try MacFanCurveL10n.withLanguage("en") {
            transport.resetReadCounts()
            let enEssential = try smc.readSnapshot(mode: .essential)
            #expect(transport.readCount(for: "TW0P") == 0)
            #expect(enEssential.temperatures.first(where: { $0.id == "TW0P" })?.name == "AirPort")
            #expect(enEssential.temperatures.first(where: { $0.id == "TW0P" })?.celsius == 35.0)
        }

        // 5. `.full` reads all 17 sensors and refreshes secondary cache
        transport.resetReadCounts()
        let fullSnap = try smc.readSnapshot(mode: .full)
        #expect(transport.totalThermalReadCount() == 17)
        #expect(fullSnap.temperatures.first(where: { $0.id == "TB0T" })?.celsius == 37.0)
        #expect(fullSnap.temperatures.first(where: { $0.id == "TaLP" })?.celsius == 39.0)
    }

    @Test("ThermalSnapshot caches sensorGroups at init, preserves Codable/Equatable, and keeps group titles dynamically localized")
    func cachedSensorGroupsCodableEquatableAndDynamicTitle() throws {
        let sensors = [
            ThermalSensorReading(id: "Te04", name: "E-Core 1", category: .cpu, celsius: 42.0),
            ThermalSensorReading(id: "Tp04", name: "P-Core 1", category: .cpu, celsius: 48.0),
            ThermalSensorReading(id: "Tg00", name: "GPU 1", category: .gpu, celsius: 40.0),
            ThermalSensorReading(id: "TH0a", name: "SSD A", category: .storage, celsius: 34.0),
            ThermalSensorReading(id: "TB0T", name: "Battery 1", category: .battery, celsius: 30.0),
        ]

        let snap = ThermalSnapshot.from(sensors: sensors)
        #expect(snap.sensorGroups.map(\.category) == [.cpu, .gpu, .storage, .battery])
        #expect(snap.sensorGroups.first?.sensors.map(\.id) == ["Tp04", "Te04"])
        #expect(snap.validSensorCount == 5)

        // Codable round-trip reconstructs identical stored sensorGroups without serializing derived groups
        let encoded = try JSONEncoder().encode(snap)
        let decoded = try JSONDecoder().decode(ThermalSnapshot.self, from: encoded)
        #expect(decoded == snap)
        #expect(decoded.sensorGroups == snap.sensorGroups)

        // Switching language dynamically updates cached group titles without needing to rebuild ThermalSnapshot
        MacFanCurveL10n.withLanguage("zh-Hans") {
            let titles = Dictionary(uniqueKeysWithValues: snap.sensorGroups.map { ($0.category, $0.title) })
            #expect(titles[.storage] == "SSD 存储")
            #expect(titles[.battery] == "电池")
        }
        MacFanCurveL10n.withLanguage("en") {
            let titles = Dictionary(uniqueKeysWithValues: snap.sensorGroups.map { ($0.category, $0.title) })
            #expect(titles[.storage] == "SSD Storage")
            #expect(titles[.battery] == "Battery")
        }
    }
}
