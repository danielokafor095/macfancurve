import Foundation
import Testing
import os
@testable import SMCKit
@testable import MacFanCurveCore

/// Programmable transport recording per-key `readRawBytes` counts to verify static fan hardware metadata caching.
private final class FanMetadataCountingTransport: SMCKeyTransport, Sendable {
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

    func setFanID(_ index: Int, label: String) {
        var bytes = Array(label.utf8)
        bytes.append(0)
        setRaw("F\(index)ID", dataType: SMCDataCodec.typeString, bytes: bytes)
    }

    func setRaw(_ key: String, dataType: SMCFourCC, bytes: [UInt8]) {
        state.withLock { s in
            s.keyInfos[key] = SMCKeyInfo(key: key, dataSize: UInt32(bytes.count), dataType: dataType, dataAttributes: 0xD4)
            s.values[key] = bytes
        }
    }

    func configureDualFan(actual0: Float = 2400, actual1: Float = 2450) {
        setUInt8("FNum", 2)
        setUInt8("Ftst", 0)
        for (idx, actual, label) in [(0, actual0, "Left side"), (1, actual1, "Right side")] {
            setFloat("F\(idx)Ac", actual)
            setFloat("F\(idx)Mn", 2317)
            setFloat("F\(idx)Mx", 6800)
            setFloat("F\(idx)Tg", actual)
            setUInt8("F\(idx)Md", 3)
            setFanID(idx, label: label)
        }
        setFloat("Tp04", 54.0)
        setFloat("Te04", 48.0)
        state.withLock { s in s.enumeratedKeys = Array(s.keyInfos.keys).sorted() }
    }

    func readCount(for key: String) -> Int {
        state.withLock { $0.readCounts[key] ?? 0 }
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

@Suite("LiveSMCProvider Static Fan Metadata Caching & Live Language Localization")
struct SMCFanMetadataCacheTests {
    @Test("Caches FNum and immutable F{i}Mn/F{i}Mx/F{i}ID across polls, reads dynamic keys every poll, and re-reads after cache invalidation")
    func cachesStaticFanMetadataAndInvalidatesOnFNumChange() throws {
        let transport = FanMetadataCountingTransport()
        transport.configureDualFan(actual0: 2400, actual1: 2450)

        let smc = LiveSMCProvider(transport: transport, hardwareModel: "Mac15,6")

        // Poll 1: populates FNum + static metadata cache
        let snap1 = try smc.readSnapshot()
        #expect(snap1.fans.count == 2)
        #expect(snap1.fans[0].minRPM == 2317 && snap1.fans[0].maxRPM == 6800 && snap1.fans[0].actualRPM == 2400)
        #expect(snap1.fans[1].minRPM == 2317 && snap1.fans[1].maxRPM == 6800 && snap1.fans[1].actualRPM == 2450)

        // Update dynamic RPM + mode values and run 3 more polls
        transport.setFloat("F0Ac", 4200)
        transport.setFloat("F0Tg", 4200)
        transport.setUInt8("F0Md", 1)
        transport.setFloat("F1Ac", 4350)
        transport.setFloat("F1Tg", 4350)
        transport.setUInt8("F1Md", 1)

        var latest = snap1
        for _ in 0..<3 {
            latest = try smc.readSnapshot()
        }

        #expect(latest.fans[0].actualRPM == 4200 && latest.fans[0].targetRPM == 4200 && latest.fans[0].isManual)
        #expect(latest.fans[1].actualRPM == 4350 && latest.fans[1].targetRPM == 4350 && latest.fans[1].isManual)

        // FNum and static per-fan keys read strictly ONCE across all 4 polls!
        for key in ["FNum", "F0Mn", "F0Mx", "F0ID", "F1Mn", "F1Mx", "F1ID"] {
            #expect(transport.readCount(for: key) == 1, "Expected \(key) to be cached after first read")
        }
        // Dynamic per-fan keys read on every single poll (4 times)
        for key in ["F0Ac", "F0Tg", "F0Md", "F1Ac", "F1Tg", "F1Md"] {
            #expect(transport.readCount(for: key) == 4, "Expected \(key) to be read every poll")
        }

        // Explicit cache invalidation re-reads FNum and static fan bounds cleanly
        transport.setUInt8("FNum", 1)
        transport.setFloat("F0Mn", 1700)
        transport.setFloat("F0Mx", 4900)
        smc.invalidateFanHardwareCache()
        let singleSnap = try smc.readSnapshot()
        #expect(singleSnap.fans.count == 1)
        #expect(singleSnap.fans[0].minRPM == 1700 && singleSnap.fans[0].maxRPM == 4900)
        #expect(transport.readCount(for: "FNum") == 2)
        #expect(transport.readCount(for: "F0Mn") == 2)
        #expect(transport.readCount(for: "F0Mx") == 2)
        #expect(transport.readCount(for: "F0ID") == 2)
    }

    @Test("Cached static fan metadata preserves dynamic zh-Hans <-> en localization on every snapshot")
    func cachedMetadataReflectsLiveLanguageSwitches() throws {
        let transport = FanMetadataCountingTransport()
        transport.configureDualFan()
        let smc = LiveSMCProvider(transport: transport, hardwareModel: "Mac15,6")

        try MacFanCurveL10n.withLanguage("zh-Hans") {
            let raw = try smc.readSnapshot()
            let telemetry = LiveFanControlService.makeTelemetrySnapshot(from: raw, chipInfo: smc.chipInfo(), timestamp: Date())
            #expect(telemetry.fans.map(\.name) == ["左侧风扇", "右侧风扇"])
            #expect(telemetry.thermal.sensors.first(where: { $0.id == "Tp04" })?.name == "性能核区传感器 1")
        }

        try MacFanCurveL10n.withLanguage("en") {
            let raw = try smc.readSnapshot()
            let telemetry = LiveFanControlService.makeTelemetrySnapshot(from: raw, chipInfo: smc.chipInfo(), timestamp: Date())
            #expect(telemetry.fans.map(\.name) == ["Left Fan", "Right Fan"])
            #expect(telemetry.thermal.sensors.first(where: { $0.id == "Tp04" })?.name == "P-Core Zone Sensor 1")
        }

        // Both snapshots reused cached F{i}Mn/F{i}Mx/F{i}ID without redundant reads
        #expect(transport.readCount(for: "F0Mn") == 1)
        #expect(transport.readCount(for: "F0Mx") == 1)
        #expect(transport.readCount(for: "F0ID") == 1)
    }

    @Test(
        "Live read-only LiveSMCProvider reads consistent fan ranges and localized names across repeated polls and language switches",
        .enabled(if: HardwareTestEnvironment.supportsLivePhysicalHardwareSmokeTests)
    )
    func liveHardwareCachedFanMetadataAcrossLanguageSwitches() throws {
        let smc = LiveSMCProvider()
        guard smc.chipInfo().isSupportedAppleSilicon else { return }

        let zhSnap = try MacFanCurveL10n.withLanguage("zh-Hans") {
            let raw = try smc.readSnapshot()
            return LiveFanControlService.makeTelemetrySnapshot(from: raw, chipInfo: smc.chipInfo(), timestamp: Date())
        }
        let enSnap = try MacFanCurveL10n.withLanguage("en") {
            let raw = try smc.readSnapshot()
            return LiveFanControlService.makeTelemetrySnapshot(from: raw, chipInfo: smc.chipInfo(), timestamp: Date())
        }

        #expect(zhSnap.fans.count == enSnap.fans.count)
        for (zhFan, enFan) in zip(zhSnap.fans, enSnap.fans) {
            #expect(zhFan.minRPM == enFan.minRPM && zhFan.minRPM > 0)
            #expect(zhFan.maxRPM == enFan.maxRPM && zhFan.maxRPM > zhFan.minRPM)
        }
        if zhSnap.fans.count == 2 {
            #expect(zhSnap.fans.map(\.name) == ["左侧风扇", "右侧风扇"])
            #expect(enSnap.fans.map(\.name) == ["Left Fan", "Right Fan"])
        }
    }
}
