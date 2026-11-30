import Foundation
import Testing
@testable import SMCKit
@testable import MacFanCurveCore

@Suite("SMCKit Codec & Live Read-Only Mac15,6 Smoke Tests")
struct SMCKitAndLiveHardwareSmokeTests {
    @Test("SMCFourCC packs 4 ASCII bytes in big-endian key order")
    func fourCCPacking() {
        #expect(SMCFourCC("FNum").rawValue == 0x464E756D)
        #expect(SMCFourCC("FNum").description == "FNum")
        #expect(SMCFourCC("flt ").description == "flt ")
        #expect(SMCFourCC("ui8 ").description == "ui8 ")
    }

    @Test("SMCDataCodec decodes verified Mac15,6 raw bytes accurately")
    func codecDecodingAndEncoding() throws {
        // Verified Mac15,6 F0Mn = 2317.0 RPM (00 d0 10 45 LE float32)
        let minRPM = try SMCDataCodec.decodeDouble(
            key: "F0Mn",
            dataType: SMCDataCodec.typeFloat,
            bytes: [0x00, 0xD0, 0x10, 0x45]
        )
        #expect(abs(minRPM - 2317.0) < 0.01)

        // Verified Mac15,6 F0Mx = 6800.0 RPM (00 80 d4 45 LE float32)
        let maxRPM = try SMCDataCodec.decodeDouble(
            key: "F0Mx",
            dataType: SMCDataCodec.typeFloat,
            bytes: [0x00, 0x80, 0xD4, 0x45]
        )
        #expect(abs(maxRPM - 6800.0) < 0.01)

        // Round-trip float32 RPM encoding
        let encodedFloat = try SMCDataCodec.encodeRPM(4500, for: "F0Tg", dataType: SMCDataCodec.typeFloat)
        let decodedFloat = try SMCDataCodec.decodeDouble(key: "F0Tg", dataType: SMCDataCodec.typeFloat, bytes: encodedFloat)
        #expect(abs(decodedFloat - 4500.0) < 0.01)

        // Verified Mac15,6 #KEY = 2424 (00 00 09 78 BE ui32)
        let keyCount = try SMCDataCodec.decodeDouble(
            key: "#KEY",
            dataType: SMCDataCodec.typeUInt32,
            bytes: [0x00, 0x00, 0x09, 0x78]
        )
        #expect(keyCount == 2424.0)

        // Legacy fpe2 BE fallback round-trip
        let encodedFPE2 = try SMCDataCodec.encodeRPM(3500, for: "F0Tg", dataType: SMCDataCodec.typeFPE2)
        let decodedFPE2 = try SMCDataCodec.decodeDouble(key: "F0Tg", dataType: SMCDataCodec.typeFPE2, bytes: encodedFPE2)
        #expect(abs(decodedFPE2 - 3500.0) < 0.01)

        // ioft Q48.16 LE (42.5 = 42.5 * 65536 = 2785280 = 0x002A8000)
        let ioftBytes: [UInt8] = [0x00, 0x80, 0x2A, 0x00, 0x00, 0x00, 0x00, 0x00]
        let ioftVal = try SMCDataCodec.decodeDouble(key: "TEST", dataType: SMCDataCodec.typeIOFT, bytes: ioftBytes)
        #expect(abs(ioftVal - 42.5) < 0.001)
    }

    @Test(
        "Live read-only AppleSMC smoke test reads real fans and temperatures without root",
        .enabled(if: HardwareTestEnvironment.supportsLivePhysicalHardwareSmokeTests)
    )
    func liveHardwareReadOnlySmokeTest() throws {
        let smc = LiveSMCProvider()
        let chip = smc.chipInfo()
        #expect(chip.isSupportedAppleSilicon == true)
        #expect(!chip.chipDisplayName.isEmpty)

        let model = smc.hardwareModelIdentifier()
        #expect(!model.isEmpty && model != "UnknownMac")

        let snapshot = try smc.readSnapshot()
        #expect(snapshot.hardwareModel == model)
        #expect(snapshot.chipDisplayName == chip.chipDisplayName)
        // Fanless Apple Silicon Macs (e.g. MacBook Air) legitimately expose 0 fans.
        #expect(snapshot.fans.count >= 0)

        if model == "Mac15,6" {
            #expect(snapshot.fans.count == 2)
            let cpuIDs = Set(snapshot.temperatures.filter { $0.kind == .cpu }.map(\.id))
            let ambientSensors = snapshot.temperatures.filter { $0.kind == .ambient }
            let ambientIDs = Set(ambientSensors.map(\.id))
            // M3 Pro Mac15,6 exposes 14 Tp* + 3 Te* (Te04, Te0G, Te0R) unbiased Col-0 diodes
            #expect(cpuIDs.count == 17)
            #expect(Set(["Te04", "Te0G", "Te0R"]).isSubset(of: cpuIDs))
            #expect(!cpuIDs.contains("Te0P") && !cpuIDs.contains("Te0U") && !cpuIDs.contains("Te0S"))
            #expect(Set(["TW0P", "TPSP", "TaLP", "TaRF", "TaLT", "TaRT", "Ts0P", "Ts1P"]).isSubset(of: ambientIDs))
            #expect(!ambientSensors.contains { $0.name.contains("机身传感器") || $0.name.contains("Chassis Sensor") })
        }

        for fan in snapshot.fans {
            #expect(fan.minRPM > 0)
            #expect(fan.maxRPM > fan.minRPM)
            #expect(fan.actualRPM >= 0 && fan.actualRPM <= fan.maxRPM + 500)
        }

        // Verify dynamic multi-gen AppleSMC thermal discovery returns plausible calibrated temperatures
        // and strictly excludes bogus firmware setpoints (Tf*) and virtual constants (TV*).
        #expect(!snapshot.temperatures.isEmpty)
        #expect(snapshot.temperatures.allSatisfy { !$0.id.hasPrefix("Tf") && !$0.id.hasPrefix("TV") && !$0.id.hasPrefix("TG") })
        let thermal = ThermalSnapshot.from(sensors: snapshot.temperatures.map(ThermalSensorReading.init(smcReading:)))
        let primary = try #require(thermal.primaryTempC)
        #expect(primary > 15.0 && primary < 115.0)
        #expect(thermal.cpuTempC != nil || thermal.socTempC != nil)
    }
}
