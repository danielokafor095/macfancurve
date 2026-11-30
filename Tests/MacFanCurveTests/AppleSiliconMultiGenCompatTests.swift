import Foundation
import Testing
import os
@testable import SMCKit
@testable import MacFanCurveCore

/// Programmable multi-generation AppleSMC transport supporting 0/1/2/3+ fans, asymmetric bounds,
/// optional `Ftst` / `FNum` / `F{i}ID`, and `#KEY` dynamic thermal key enumeration.
private final class MultiGenSMCTransport: SMCKeyTransport, Sendable {
    struct State: Sendable {
        var keyInfos: [String: SMCKeyInfo] = [:]
        var values: [String: [UInt8]] = [:]
        var enumeratedKeys: [String]? = nil
        var enumerateCalls: Int = 0
        var writtenKeys: [String] = []
        var writeHandlers: [String: @Sendable (inout State, [UInt8]) throws -> Void] = [:]
    }

    let state = OSAllocatedUnfairLock(initialState: State())

    func setFloatKey(_ key: String, value: Float) {
        let bits = value.bitPattern
        let bytes: [UInt8] = [UInt8(bits & 0xFF), UInt8((bits >> 8) & 0xFF), UInt8((bits >> 16) & 0xFF), UInt8((bits >> 24) & 0xFF)]
        setRawKey(key, dataType: SMCDataCodec.typeFloat, bytes: bytes)
    }

    func setSP78Key(_ key: String, celsius: Double) {
        let bits = UInt16(bitPattern: Int16((celsius * 256.0).rounded()))
        setRawKey(key, dataType: SMCDataCodec.typeSP78, bytes: [UInt8((bits >> 8) & 0xFF), UInt8(bits & 0xFF)])
    }

    func setUInt8Key(_ key: String, value: UInt8) {
        setRawKey(key, dataType: SMCDataCodec.typeUInt8, bytes: [value])
    }

    func setRawKey(_ key: String, dataType: SMCFourCC, bytes: [UInt8]) {
        state.withLock { s in
            s.keyInfos[key] = SMCKeyInfo(key: key, dataSize: UInt32(bytes.count), dataType: dataType, dataAttributes: 0xD4)
            s.values[key] = bytes
        }
    }

    func addFan(index: Int, actual: Int, minRPM: Int, maxRPM: Int, target: Int? = nil, mode: UInt8 = 3, fdsLabel: String? = nil, ch8Label: String? = nil) {
        setFloatKey("F\(index)Ac", value: Float(actual))
        setFloatKey("F\(index)Mn", value: Float(minRPM))
        setFloatKey("F\(index)Mx", value: Float(maxRPM))
        setFloatKey("F\(index)Tg", value: Float(target ?? actual))
        setUInt8Key("F\(index)Md", value: mode)

        if let fdsLabel {
            var bytes = [UInt8](repeating: 0, count: 16)
            bytes[0] = 1
            for (offset, b) in fdsLabel.utf8.prefix(11).enumerated() {
                bytes[4 + offset] = b
            }
            setRawKey("F\(index)ID", dataType: SMCDataCodec.typeFDS, bytes: bytes)
        } else if let ch8Label {
            var bytes = Array(ch8Label.utf8)
            bytes.append(0)
            setRawKey("F\(index)ID", dataType: SMCDataCodec.typeString, bytes: bytes)
        }
    }

    func setWriteHandler(for key: String, handler: @escaping @Sendable (inout State, [UInt8]) throws -> Void) {
        state.withLock { $0.writeHandlers[key] = handler }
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
        try state.withLock { s in
            guard let info = s.keyInfos[key] else { throw SMCError.keyNotFound(key) }
            guard bytes.count == Int(info.dataSize) else { throw SMCError.invalidValue("size mismatch") }
            s.writtenKeys.append(key)
            if let handler = s.writeHandlers[key] {
                try handler(&s, bytes)
            } else {
                s.values[key] = bytes
                if key.hasSuffix("Tg") {
                    s.values[key.replacingOccurrences(of: "Tg", with: "Ac")] = bytes
                }
            }
        }
    }

    func enumerateAllKeys() throws -> [String] {
        try state.withLock { s in
            s.enumerateCalls += 1
            guard let keys = s.enumeratedKeys else {
                throw SMCError.keyNotFound("#KEY")
            }
            return keys
        }
    }
}

private final class RecordingNoopHelperClient: HelperIPCClientProtocol, Sendable {
    let commands = OSAllocatedUnfairLock(initialState: [HelperCommand]())
    func isHelperInstalledOnDisk() -> Bool { true }
    func send(_ command: HelperCommand, timeoutSeconds: Double) async throws -> HelperResponse {
        try sendSynchronously(command, timeoutSeconds: timeoutSeconds)
    }
    func sendSynchronously(_ command: HelperCommand, timeoutSeconds: Double) throws -> HelperResponse {
        commands.withLock { $0.append(command) }
        let info = HelperDaemonInfo(helperVersion: MacFanCurveIdentifiers.helperVersion, protocolVersion: MacFanCurveIdentifiers.helperProtocolVersion, pid: 42, uptimeSeconds: 1, manualControlActive: false, failsafeLeaseRemainingSeconds: nil)
        return .success(requestID: UUID(), payload: .pong(info))
    }
}

@Suite("Apple Silicon M1–M4 Compatibility, Fan Topologies & First-Run Seeding")
struct AppleSiliconMultiGenCompatTests {
    private static let fastRetry = SMCRetryPolicy(
        manualUnlockMaxSleeps: 5, manualUnlockDelayMicroseconds: 0,
        targetWriteMaxAttempts: 3, autoRestoreMaxAttempts: 3, autoRestoreDelayMicroseconds: 0,
        sleepMicroseconds: { _ in }
    )

    @Test("AppleSiliconChipInfo parses M1–M5+ chips accurately and rejects Intel / non-arm64")
    func chipDetectionAndRejection() {
        let cases: [(String, String)] = [
            ("Apple M1", "M1"), ("Apple M1 Pro", "M1 Pro"),
            ("Apple M2 Max", "M2 Max"), ("Apple M2 Ultra", "M2 Ultra"),
            ("Apple M3 Pro", "M3 Pro"), ("Apple M4", "M4"),
            ("Apple M4 Pro", "M4 Pro"), ("Apple M5 Ultra", "M5 Ultra"),
        ]
        for (brand, expected) in cases {
            let parsed = AppleSiliconChipInfo.parse(brandString: brand, modelIdentifier: "Mac16,1", isArm64Architecture: true, hasArm64Hardware: true)
            #expect(parsed.isSupportedAppleSilicon == true)
            #expect(parsed.chipDisplayName == expected)
            #expect(parsed.unsupportedReason == nil)
        }

        // Empty brand on native arm64 falls back cleanly to Apple Silicon
        let fallback = AppleSiliconChipInfo.parse(brandString: "", modelIdentifier: "Mac16,9", isArm64Architecture: true, hasArm64Hardware: true)
        #expect(fallback.isSupportedAppleSilicon == true)
        #expect(fallback.chipDisplayName == "Apple Silicon")

        // Intel brand string rejected regardless of arch flag
        let intel = AppleSiliconChipInfo.parse(brandString: "Intel(R) Core(TM) i9-9880H CPU @ 2.30GHz", modelIdentifier: "MacBookPro16,1", isArm64Architecture: false, hasArm64Hardware: false)
        #expect(intel.isSupportedAppleSilicon == false)
        #expect(intel.unsupportedReason != nil)

        let intelEvenArmFlag = AppleSiliconChipInfo.parse(brandString: "Intel(R) Core(TM) i7-9750H", modelIdentifier: "MacBookPro15,1", isArm64Architecture: true, hasArm64Hardware: true)
        #expect(intelEvenArmFlag.isSupportedAppleSilicon == false)

        // M4 brand under non-arm64 build rejected
        let nonArmArch = AppleSiliconChipInfo.parse(brandString: "Apple M4 Pro", modelIdentifier: "Mac16,6", isArm64Architecture: false, hasArm64Hardware: true)
        #expect(nonArmArch.isSupportedAppleSilicon == false)

        // LiveSMCProvider rejects unsupported hardware cleanly
        let transport = MultiGenSMCTransport()
        let intelSMC = LiveSMCProvider(transport: transport, hardwareModel: "MacBookPro16,1", chipInfo: intel, retryPolicy: Self.fastRetry)
        #expect(throws: SMCError.self) {
            _ = try intelSMC.readSnapshot()
        }

        // Dynamic sysctl perflevel CPU topology formatting ("5P + 6E", "4P + 4E", ignoring 0-count/blank levels)
        #expect(AppleSiliconChipInfo.formatCoreTopologyLabel(perfLevels: [("Performance", 5), ("Efficiency", 6)]) == "5P + 6E")
        #expect(AppleSiliconChipInfo.formatCoreTopologyLabel(perfLevels: [("Performance", 4), ("Efficiency", 4)]) == "4P + 4E")
        #expect(AppleSiliconChipInfo.formatCoreTopologyLabel(perfLevels: [("Performance", 4), ("", 2), ("Efficiency", 0)]) == "4P")
        #expect(AppleSiliconChipInfo.formatCoreTopologyLabel(perfLevels: []) == nil)

        // Verify live host Mac populates a non-empty topology label and HardwareProfile presets/Codable preserve it
        if HardwareTestEnvironment.supportsLivePhysicalHardwareSmokeTests {
            #expect(AppleSiliconChipInfo.current().cpuCoreTopologyLabel?.isEmpty == false)
        }
        #expect(HardwareProfile.mac15_6Default.cpuCoreTopologyLabel == "5P + 6E")
        #expect(HardwareProfile.macBookAirM3Fanless.cpuCoreTopologyLabel == "4P + 4E")
        #expect(HardwareProfile.macMiniM4SingleFan.cpuCoreTopologyLabel == "4P + 6E")
        #expect(HardwareProfile.macStudioM2MaxDualFan.cpuCoreTopologyLabel == "8P + 4E")
        #expect(HardwareProfile.macProM2UltraTripleFan.cpuCoreTopologyLabel == "16P + 8E")

        // Backward-compatible Codable decoding when legacy JSON omits cpuCoreTopologyLabel
        let legacyJSON = #"{"modelIdentifier":"Mac15,6","chipDisplayName":"M3 Pro","fanRanges":[]}"#
        let decodedLegacy = try? JSONDecoder().decode(HardwareProfile.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy?.modelIdentifier == "Mac15,6")
        #expect(decodedLegacy?.cpuCoreTopologyLabel == nil)
    }

    @Test("Fanless MacBook Air handles both FNum == 0 and missing FNum (0x84) cleanly without crashes or bogus presets")
    func fanlessMacBookAirZeroAndMissingFNum() async throws {
        // Case A: FNum == 0
        let tZero = MultiGenSMCTransport()
        tZero.setUInt8Key("FNum", value: 0)
        tZero.setFloatKey("TCMb", value: 48.5)
        tZero.setFloatKey("Tp05", value: 50.2)
        tZero.setFloatKey("TB0T", value: 29.4)

        let airChip = AppleSiliconChipInfo.parse(brandString: "Apple M3", modelIdentifier: "Mac15,12")
        let smcZero = LiveSMCProvider(transport: tZero, hardwareModel: "Mac15,12", chipInfo: airChip, retryPolicy: Self.fastRetry)
        let snapZero = try smcZero.readSnapshot()
        #expect(snapZero.fans.isEmpty)
        #expect(snapZero.chipDisplayName == "M3")
        #expect(!snapZero.temperatures.isEmpty)
        #expect(try smcZero.setAutoMode().isEmpty)

        // Case B: FNum key absent (0x84 keyNotFound)
        let tMissing = MultiGenSMCTransport()
        tMissing.setFloatKey("Tp05", value: 52.0)
        tMissing.setFloatKey("Tg05", value: 44.0)

        let smcMissing = LiveSMCProvider(transport: tMissing, hardwareModel: "Mac14,2", chipInfo: AppleSiliconChipInfo.parse(brandString: "Apple M2", modelIdentifier: "Mac14,2"), retryPolicy: Self.fastRetry)
        let snapMissing = try smcMissing.readSnapshot()
        #expect(snapMissing.fans.isEmpty)
        #expect(snapMissing.temperatures.count == 2)
        #expect(try smcMissing.setAutoMode().isEmpty)

        // LiveFanControlService on fanless MacBook Air: first-run seeds ONLY System Auto, zero helper calls, rejects manual control
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macfancurve-air-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let helper = RecordingNoopHelperClient()
        let service = LiveFanControlService(
            telemetryProvider: smcZero,
            helperClient: helper,
            storageDirectoryURL: dir
        )

        let profile = await service.hardwareProfile
        #expect(profile.hasFans == false)
        #expect(profile.fanCount == 0)
        #expect(profile.chipDisplayName == "M3")
        #expect(service.presetStore.presets.count == 1)
        #expect(service.presetStore.presets.first?.id == FanPreset.autoPresetID)

        // Even at high temperature, monitor-only fanless Mac never sends helper commands
        tZero.setFloatKey("Tp05", value: 99.0)
        await service.refreshNow()
        #expect(helper.commands.withLock { $0.isEmpty })

        do {
            try await service.applyFullBlast()
            Issue.record("Expected noFansAvailable on fanless MacBook Air")
        } catch let error as FanControlError {
            #expect(error == .noFansAvailable)
        }

        // Restore auto succeeds cleanly and app termination sends zero socket writes
        try await service.restoreAuto()
        service.handleAppWillTerminateSynchronously()
        #expect(helper.commands.withLock { $0.isEmpty })
    }

    @Test("Supports 1-fan, asymmetric 2-fan, and 3-fan topologies with dynamic naming, F{i}ID, and per-fan clamping")
    func multiFanTopologiesNamingAndAsymmetricClamping() throws {
        try MacFanCurveL10n.withLanguage(MacFanCurveL10n.currentLanguage) {
            let t1 = MultiGenSMCTransport()
            t1.setUInt8Key("FNum", value: 1); t1.setUInt8Key("Ftst", value: 0)
            t1.addFan(index: 0, actual: 1700, minRPM: 1700, maxRPM: 4900, mode: 3)
            let smc1 = LiveSMCProvider(transport: t1, hardwareModel: "Mac16,10", retryPolicy: Self.fastRetry)
            let fans1 = try smc1.readFans().map { FanInfo(smcReading: $0, fanCount: 1) }
            #expect(fans1.count == 1)
            #expect(fans1[0].name == MacFanCurveL10n.string("fan.name.builtin"))

            let asymProfile = HardwareProfile(
                modelIdentifier: "Mac15,99",
                chipDisplayName: "M4 Max",
                fanRanges: [
                    FanHardwareRange(index: 0, rawLabel: "Left side", minRPM: 1200, maxRPM: 4800, fanCount: 2),
                    FanHardwareRange(index: 1, rawLabel: "Right side", minRPM: 1500, maxRPM: 5200, fanCount: 2),
                ]
            )
            #expect(asymProfile.fanRanges[0].name == MacFanCurveL10n.string("fan.name.left"))
            #expect(asymProfile.fanRanges[1].name == MacFanCurveL10n.string("fan.name.right"))
            #expect(FanTargetSpec.linked(rpm: 5000).resolvedPerFanTargets(for: asymProfile.fanRanges) == [0: 4800, 1: 5000])
            #expect(FanTargetSpec.perFan([0: 900, 1: 6000]).resolvedPerFanTargets(for: asymProfile.fanRanges) == [0: 1200, 1: 5200])

            let t3Plain = MultiGenSMCTransport()
            t3Plain.setUInt8Key("FNum", value: 3); t3Plain.setUInt8Key("Ftst", value: 0)
            t3Plain.addFan(index: 0, actual: 1000, minRPM: 1000, maxRPM: 3200, mode: 3)
            t3Plain.addFan(index: 1, actual: 1100, minRPM: 1000, maxRPM: 3200, mode: 3)
            t3Plain.addFan(index: 2, actual: 1200, minRPM: 1000, maxRPM: 3400, mode: 3)
            let smc3Plain = LiveSMCProvider(transport: t3Plain, hardwareModel: "Mac14,8", retryPolicy: Self.fastRetry)
            let raw3Plain = try smc3Plain.readFans()
            let fans3Plain = raw3Plain.map { FanInfo(smcReading: $0, fanCount: raw3Plain.count) }
            #expect(fans3Plain.map(\.name) == (1...3).map { MacFanCurveL10n.format("fan.name.numbered", $0) })

            let t3Labeled = MultiGenSMCTransport()
            t3Labeled.setUInt8Key("FNum", value: 3); t3Labeled.setUInt8Key("Ftst", value: 0)
            t3Labeled.addFan(index: 0, actual: 1000, minRPM: 1000, maxRPM: 3200, mode: 3, fdsLabel: "Front Upper")
            t3Labeled.addFan(index: 1, actual: 1000, minRPM: 1000, maxRPM: 3200, mode: 3, fdsLabel: "Front Lower")
            t3Labeled.addFan(index: 2, actual: 1000, minRPM: 1000, maxRPM: 3400, mode: 3, ch8Label: "Exhaust")
            let smc3Labeled = LiveSMCProvider(transport: t3Labeled, hardwareModel: "Mac14,8", retryPolicy: Self.fastRetry)
            let raw3Labeled = try smc3Labeled.readFans()
            let fans3Labeled = raw3Labeled.map { FanInfo(smcReading: $0, fanCount: raw3Labeled.count) }
            #expect(fans3Labeled.map(\.name) == ["Front Upper", "Front Lower", "Exhaust"])

            let processor = HelperCommandProcessor(smcController: smc3Labeled)
            let resp = processor.handle(
                HelperRequest(command: .setTarget(spec: .perFan([0: 500, 1: 2100, 2: 9000]), failsafeLeaseSeconds: 20))
            )
            #expect(resp.ok == true)
            if case .applied(let applied) = resp.payload {
                #expect(applied.clampedTargets == [0: 1000, 1: 2100, 2: 3400])
                #expect(applied.fans.map(\.targetRPM) == [1000, 2100, 3400])
            } else {
                Issue.record("Expected applied payload for 3-fan setTarget")
            }
        }
    }

    @Test("Ftst-absent M1 Macs and read-only Ftst variants support manual control and Auto restore cleanly")
    func ftstAbsentAndReadOnlyFtstM1Control() throws {
        // Case A: Early M1 Mac without Ftst key at all (0x84)
        let tNoFtst = MultiGenSMCTransport()
        tNoFtst.setUInt8Key("FNum", value: 1)
        tNoFtst.addFan(index: 0, actual: 1200, minRPM: 1200, maxRPM: 6200, mode: 0)

        let smcM1 = LiveSMCProvider(
            transport: tNoFtst,
            hardwareModel: "MacBookPro17,1",
            chipInfo: AppleSiliconChipInfo.parse(brandString: "Apple M1", modelIdentifier: "MacBookPro17,1"),
            retryPolicy: Self.fastRetry
        )
        let manual = try smcM1.setManualTargets([0: 3800])
        #expect(manual.count == 1 && manual[0].isManual && manual[0].targetRPM == 3800)
        #expect(!tNoFtst.state.withLock { $0.writtenKeys.contains("Ftst") })

        let auto = try smcM1.setAutoMode()
        #expect(auto.count == 1 && !auto[0].isManual)
        #expect(!tNoFtst.state.withLock { $0.writtenKeys.contains("Ftst") })

        // Case B: Ftst exists but rejects write with 0x82 while F0Md = 1 succeeds
        let tReadOnlyFtst = MultiGenSMCTransport()
        tReadOnlyFtst.setUInt8Key("FNum", value: 1)
        tReadOnlyFtst.setUInt8Key("Ftst", value: 0)
        tReadOnlyFtst.addFan(index: 0, actual: 1200, minRPM: 1200, maxRPM: 6200, mode: 0)
        tReadOnlyFtst.setWriteHandler(for: "Ftst") { _, _ in
            throw SMCError.smcResultFailed(key: "Ftst", code: SMCKeyDataPacket.resultNotWritable)
        }
        let smcROFtst = LiveSMCProvider(transport: tReadOnlyFtst, hardwareModel: "Macmini9,1", retryPolicy: Self.fastRetry)
        let appliedRO = try smcROFtst.setManualTargets([0: 3200])
        #expect(appliedRO[0].isManual && appliedRO[0].targetRPM == 3200)
    }

    @Test("Dynamic M1–M4 SMC temperature discovery caches #KEY scan once and filters bogus Tf*/TV*/TG*/Th* keys")
    func dynamicThermalDiscoveryAndBogusFiltering() throws {
        let transport = MultiGenSMCTransport()
        transport.setUInt8Key("FNum", value: 1)
        transport.addFan(index: 0, actual: 1700, minRPM: 1700, maxRPM: 4900, mode: 0)

        // Valid calibrated sensors across M1–M4
        transport.setFloatKey("TCMb", value: 60.5)
        transport.setFloatKey("TCMz", value: 66.0)
        transport.setFloatKey("Tp01", value: 61.2) // M1/M2 P-core
        transport.setFloatKey("Tp1h", value: 58.0) // M1/M2 E-core
        transport.setFloatKey("Te05", value: 54.5) // M3/M4 E-core
        transport.setFloatKey("Tg0f", value: 46.5) // M1/M2/M4 GPU
        transport.setSP78Key("TB0T", celsius: 28.5) // sp78 battery
        transport.setFloatKey("TH0a", value: 31.0) // SSD
        transport.setFloatKey("Ts0P", value: 25.0) // palm rest
        transport.setFloatKey("TaLP", value: 27.5) // inlet

        // Bogus / non-die keys that MUST be excluded
        transport.setFloatKey("Tf16", value: 85.69) // firmware setpoint (would falsely trip watchdog!)
        transport.setFloatKey("Tf26", value: 81.69)
        transport.setFloatKey("TVHG", value: 50.00) // virtual constant
        transport.setFloatKey("Tz00", value: 0.00)
        transport.setFloatKey("Ta01", value: 42.00) // Ta0* excluded
        transport.setFloatKey("TG0H", value: 92.00) // uppercase TG* excluded
        transport.setRawKey("TG0B", dataType: SMCDataCodec.typeIOFT, bytes: [0, 0, 0x32, 0, 0, 0, 0, 0])
        transport.setFloatKey("Th0a", value: 44.00) // lowercase Th* heatsink excluded
        transport.setFloatKey("Ts00", value: 40.00) // SoC skin excluded
        transport.setFloatKey("TD0P", value: 78.00) // board VR excluded
        transport.setRawKey("Tp99", dataType: SMCDataCodec.typeUInt16, bytes: [0x00, 0x45]) // non-temp type
        transport.setFloatKey("Tp88", value: 145.0) // out-of-range reading

        transport.state.withLock { s in
            s.enumeratedKeys = Array(s.keyInfos.keys).sorted()
        }

        try MacFanCurveL10n.withLanguage(MacFanCurveL10n.currentLanguage) {
            let smc = LiveSMCProvider(transport: transport, hardwareModel: "Mac16,10", retryPolicy: Self.fastRetry)
            let snap1 = try smc.readSnapshot()
            let snap2 = try smc.readSnapshot()

            // 1-time cached #KEY scan: enumerateAllKeys called strictly ONCE across multiple polls
            #expect(transport.state.withLock { $0.enumerateCalls } == 1)
            #expect(snap1.temperatures.count == snap2.temperatures.count)

            let ids = Set(snap1.temperatures.map(\.id))
            #expect(ids == Set(["TCMb", "Tp01", "Tp1h", "Te05", "Tg0f", "TB0T", "TH0a", "Ts0P", "TaLP"]))
            #expect(!ids.contains("TCMz"))
            let namesByID = Dictionary(uniqueKeysWithValues: snap1.temperatures.map { ($0.id, $0.name) })
            #expect(namesByID["Tp01"] == MacFanCurveL10n.format("sensor.pcore_zone", 1))
            #expect(namesByID["Tp1h"] == MacFanCurveL10n.format("sensor.pcore_zone", 2))
            #expect(namesByID["Te05"] == MacFanCurveL10n.format("sensor.ecore_zone", 1))
            #expect(namesByID["Tg0f"] == MacFanCurveL10n.format("sensor.gpu", 1))
            #expect(namesByID["TCMb"] == MacFanCurveL10n.string("sensor.tcmb"))
            #expect(snap1.temperatures.allSatisfy { !$0.name.contains("核心") && !$0.name.contains("参考") })

            let thermal = ThermalSnapshot.from(sensors: snap1.temperatures.map(ThermalSensorReading.init(smcReading:)))
            let expectedCPUAvg = (61.2 + 58.0 + 54.5) / 3.0
            #expect(abs((thermal.cpuTempC ?? 0) - expectedCPUAvg) < 0.01)
            #expect(abs((thermal.socTempC ?? 0) - expectedCPUAvg) < 0.01)
            #expect(abs((thermal.primaryTempC ?? 0) - expectedCPUAvg) < 0.01)
            #expect(abs((thermal.gpuTempC ?? 0) - 46.5) < 0.01)
            #expect(abs((thermal.batteryTempC ?? 0) - 28.5) < 0.01)
            #expect(abs((thermal.storageTempC ?? 0) - 31.0) < 0.01)
            // Watchdog maxTempC uses hottest real CPU/GPU core (61.2°C), NOT TCMz (66.0°C), Tf16 (85.69°C), or TG0H (92.0°C)
            #expect(abs((thermal.maxTempC ?? 0) - 61.2) < 0.01)
        }

        // When #KEY enumeration fails, falls back cleanly to curated M1–M4 catalog
        let fallbackTransport = MultiGenSMCTransport()
        fallbackTransport.setUInt8Key("FNum", value: 0)
        fallbackTransport.setFloatKey("Tp09", value: 57.5)
        fallbackTransport.setFloatKey("Tg0f", value: 43.0)
        let fallbackSMC = LiveSMCProvider(transport: fallbackTransport, hardwareModel: "MacBookAir10,1", retryPolicy: Self.fastRetry)
        let fallbackSnap = try fallbackSMC.readSnapshot()
        #expect(Set(fallbackSnap.temperatures.map(\.id)) == Set(["Tp09", "Tg0f"]))
    }

    @Test("First-run preset seeding probes real Mac Studio [1325, 3500] profile before seeding presets.json")
    func firstRunPresetSeedingUsesRealMacStudioProfile() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macfancurve-studio-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = MultiGenSMCTransport()
        transport.setUInt8Key("FNum", value: 2)
        transport.setUInt8Key("Ftst", value: 0)
        transport.addFan(index: 0, actual: 1325, minRPM: 1325, maxRPM: 3500, mode: 3)
        transport.addFan(index: 1, actual: 1325, minRPM: 1325, maxRPM: 3500, mode: 3)
        transport.setFloatKey("TCMb", value: 44.0)

        let studioChip = AppleSiliconChipInfo.parse(brandString: "Apple M2 Max", modelIdentifier: "Mac14,13")
        let smc = LiveSMCProvider(transport: transport, hardwareModel: "Mac14,13", chipInfo: studioChip, retryPolicy: Self.fastRetry)
        let service = LiveFanControlService(
            telemetryProvider: smc,
            helperClient: RecordingNoopHelperClient(),
            storageDirectoryURL: dir
        )

        let profile = await service.hardwareProfile
        #expect(profile.modelIdentifier == "Mac14,13")
        #expect(profile.chipDisplayName == "M2 Max")
        #expect(profile.commonMinRPM == 1325)
        #expect(profile.commonMaxRPM == 3500)

        // Starter curve presets evaluate strictly within real Mac Studio [1325, 3500] bounds (not Mac15,6 [2317, 6800])
        let presets = service.presetStore.presets
        #expect(presets.count == 5)
        let starterCurves = presets.compactMap(\.mode.curveSpec)
        #expect(starterCurves.count == 3)
        for curve in starterCurves {
            for temp in [20.0, 55.0, 100.0] {
                let targets = curve.targetRPMs(forSpeedPercent: curve.evaluateSpeedPercent(at: temp), ranges: profile.fanRanges)
                for rpm in targets.values {
                    #expect(rpm >= 1325 && rpm <= 3500)
                }
            }
        }
        // Creating a new out-of-range preset clamps to 3500, not 6800
        let created = try service.presetStore.createPreset(name: "过载测试", mode: .custom(.linked(rpm: 6000)))
        #expect(created.mode == .custom(.linked(rpm: 3500)))
    }

    @Test("MockFanControlService supports fanless, singleFan, and tripleFan preview scenarios cleanly")
    func mockTopologyScenarios() async throws {
        try await MacFanCurveL10n.withLanguage(MacFanCurveL10n.currentLanguage) {
            let air = MockFanControlService(scenario: .fanless)
            let airProfile = await air.hardwareProfile
            let airSnap = await air.currentSnapshot
            #expect(airProfile.hasFans == false && airProfile.chipDisplayName == "M3")
            #expect(airSnap.telemetry?.fans.isEmpty == true)
            #expect(air.presetStore.presets.count == 1)

            let mini = MockFanControlService(scenario: .singleFan)
            let miniProfile = await mini.hardwareProfile
            let miniSnap = await mini.currentSnapshot
            #expect(miniProfile.fanCount == 1 && miniProfile.chipDisplayName == "M4")
            #expect(miniProfile.commonMinRPM == 1700 && miniProfile.commonMaxRPM == 4900)
            #expect(miniSnap.telemetry?.fans.first?.name == MacFanCurveL10n.string("fan.name.builtin"))

            let macPro = MockFanControlService(scenario: .tripleFan)
            let proProfile = await macPro.hardwareProfile
            let proSnap = await macPro.currentSnapshot
            #expect(proProfile.fanCount == 3 && proProfile.chipDisplayName == "M2 Ultra")
            #expect(proSnap.telemetry?.fans.map(\.name) == (1...3).map { MacFanCurveL10n.format("fan.name.numbered", $0) })
            try await macPro.applyCustomTarget(.perFan([0: 1400, 1: 2100, 2: 2800]))
            let updatedPro = await macPro.currentSnapshot
            #expect(updatedPro.telemetry?.fans.map(\.targetRPM) == [1400, 2100, 2800])
        }
    }
}
