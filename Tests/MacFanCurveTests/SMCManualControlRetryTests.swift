import Foundation
import Testing
import os
@testable import SMCKit
@testable import MacFanCurveCore

/// Programmable in-memory `SMCKeyTransport` simulating Apple Silicon M3 Pro (`Mac15,6`) `AppleSMC` key behavior,
/// `thermalmonitord` Mode 3 locks, mid-loop `Ftst` resets, and transient `0x82` (`kSMCNotWritable`) rejections.
private final class FakeSMCTransport: SMCKeyTransport, Sendable {
    struct WriteEvent: Equatable, Sendable {
        let key: String
        let bytes: [UInt8]
    }

    struct State: Sendable {
        var keyInfos: [String: SMCKeyInfo]
        var values: [String: [UInt8]]
        var writeLog: [WriteEvent] = []
        var writeHandlers: [String: @Sendable (inout State, [UInt8]) throws -> Void] = [:]
    }

    let state: OSAllocatedUnfairLock<State>

    init(
        ftst: UInt8? = 0,
        fanModes: [UInt8] = [3, 3],
        fanTargets: [Int] = [2317, 2317],
        minRPM: Int = 2317,
        maxRPM: Int = 6800
    ) {
        var infos: [String: SMCKeyInfo] = [
            "FNum": SMCKeyInfo(key: "FNum", dataSize: 1, dataType: SMCDataCodec.typeUInt8, dataAttributes: 0x80),
        ]
        var vals: [String: [UInt8]] = [
            "FNum": [UInt8(fanModes.count)],
        ]

        if let ftst {
            infos["Ftst"] = SMCKeyInfo(key: "Ftst", dataSize: 1, dataType: SMCDataCodec.typeUInt8, dataAttributes: 0xD4)
            vals["Ftst"] = [ftst]
        }

        for idx in 0..<fanModes.count {
            let tg = idx < fanTargets.count ? fanTargets[idx] : minRPM
            let minBytes = (try? SMCDataCodec.encodeRPM(minRPM, for: "F\(idx)Mn", dataType: SMCDataCodec.typeFloat)) ?? [0, 0, 0, 0]
            let maxBytes = (try? SMCDataCodec.encodeRPM(maxRPM, for: "F\(idx)Mx", dataType: SMCDataCodec.typeFloat)) ?? [0, 0, 0, 0]
            let tgBytes = (try? SMCDataCodec.encodeRPM(tg, for: "F\(idx)Tg", dataType: SMCDataCodec.typeFloat)) ?? [0, 0, 0, 0]

            infos["F\(idx)Ac"] = SMCKeyInfo(key: "F\(idx)Ac", dataSize: 4, dataType: SMCDataCodec.typeFloat, dataAttributes: 0x80)
            infos["F\(idx)Mn"] = SMCKeyInfo(key: "F\(idx)Mn", dataSize: 4, dataType: SMCDataCodec.typeFloat, dataAttributes: 0x80)
            infos["F\(idx)Mx"] = SMCKeyInfo(key: "F\(idx)Mx", dataSize: 4, dataType: SMCDataCodec.typeFloat, dataAttributes: 0x80)
            infos["F\(idx)Tg"] = SMCKeyInfo(key: "F\(idx)Tg", dataSize: 4, dataType: SMCDataCodec.typeFloat, dataAttributes: 0xD4)
            infos["F\(idx)Md"] = SMCKeyInfo(key: "F\(idx)Md", dataSize: 1, dataType: SMCDataCodec.typeUInt8, dataAttributes: 0xD4)

            vals["F\(idx)Ac"] = tgBytes
            vals["F\(idx)Mn"] = minBytes
            vals["F\(idx)Mx"] = maxBytes
            vals["F\(idx)Tg"] = tgBytes
            vals["F\(idx)Md"] = [fanModes[idx]]
        }

        self.state = OSAllocatedUnfairLock(initialState: State(keyInfos: infos, values: vals))
    }

    func setWriteHandler(for key: String, handler: @escaping @Sendable (inout State, [UInt8]) throws -> Void) {
        state.withLock { s in
            s.writeHandlers[key] = handler
        }
    }

    func writeCount(for key: String) -> Int {
        state.withLock { s in
            s.writeLog.filter { $0.key == key }.count
        }
    }

    func writtenKeys() -> [String] {
        state.withLock { s in
            s.writeLog.map(\.key)
        }
    }

    func uint8Value(for key: String) -> UInt8? {
        state.withLock { $0.values[key]?.first }
    }

    func keyInfo(for key: String) throws -> SMCKeyInfo {
        try state.withLock { s in
            guard let info = s.keyInfos[key] else {
                throw SMCError.keyNotFound(key)
            }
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
            guard let info = s.keyInfos[key] else {
                throw SMCError.keyNotFound(key)
            }
            guard bytes.count == Int(info.dataSize) else {
                throw SMCError.invalidValue("length mismatch for \(key)")
            }
            s.writeLog.append(WriteEvent(key: key, bytes: bytes))
            if let handler = s.writeHandlers[key] {
                try handler(&s, bytes)
            } else {
                s.values[key] = bytes
                if key.hasSuffix("Tg") {
                    let acKey = key.replacingOccurrences(of: "Tg", with: "Ac")
                    s.values[acKey] = bytes
                }
            }
        }
    }
}

private final class SleepRecorder: Sendable {
    let calls = OSAllocatedUnfairLock(initialState: [UInt32]())
    func record(_ us: UInt32) { calls.withLock { $0.append(us) } }
    var count: Int { calls.withLock { $0.count } }
}

@Suite("Apple Silicon SMC Manual Unlock, Retry & Safe Auto-Restore")
struct SMCManualControlRetryTests {
    private func makeTestPolicy(
        maxSleeps: Int = 20,
        targetWriteMaxAttempts: Int = 4,
        autoRestoreMaxAttempts: Int = 4,
        recorder: SleepRecorder = SleepRecorder()
    ) -> SMCRetryPolicy {
        SMCRetryPolicy(
            manualUnlockMaxSleeps: maxSleeps,
            manualUnlockDelayMicroseconds: 150_000,
            targetWriteMaxAttempts: targetWriteMaxAttempts,
            autoRestoreMaxAttempts: autoRestoreMaxAttempts,
            autoRestoreDelayMicroseconds: 150_000,
            sleepMicroseconds: { recorder.record($0) }
        )
    }

    @Test("Manual -> Manual fast path skips Ftst and F{i}Md writes and writes F{i}Tg directly")
    func manualToManualFastPathSkipsModeWrites() throws {
        let transport = FakeSMCTransport(ftst: 1, fanModes: [1, 1], fanTargets: [3000, 3000])
        let sleeps = SleepRecorder()
        let smc = LiveSMCProvider(transport: transport, retryPolicy: makeTestPolicy(recorder: sleeps))

        let fans = try smc.setManualTargets([0: 4500, 1: 4800])

        #expect(transport.writeCount(for: "Ftst") == 0)
        #expect(transport.writeCount(for: "F0Md") == 0)
        #expect(transport.writeCount(for: "F1Md") == 0)
        #expect(transport.writtenKeys() == ["F0Tg", "F1Tg"])
        #expect(sleeps.count == 0)
        #expect(fans.count == 2)
        #expect(fans[0].targetRPM == 4500 && fans[0].isManual)
        #expect(fans[1].targetRPM == 4800 && fans[1].isManual)
    }

    @Test("Intermittent 0x82 on F0Md/F1Md and mid-loop Ftst reset recover cleanly without rewriting unlocked fans")
    func intermittentNotWritableAndMidLoopFtstResetRecover() throws {
        let transport = FakeSMCTransport(ftst: 0, fanModes: [3, 3], fanTargets: [2317, 2317])
        let f0Attempts = OSAllocatedUnfairLock(initialState: 0)
        let f1Attempts = OSAllocatedUnfairLock(initialState: 0)

        // F0Md fails twice with 0x82, then accepts manual mode 1 on 3rd attempt.
        transport.setWriteHandler(for: "F0Md") { state, bytes in
            let n = f0Attempts.withLock { c -> Int in c += 1; return c }
            if n <= 2 {
                throw SMCError.smcResultFailed(key: "F0Md", code: SMCKeyDataPacket.resultNotWritable)
            }
            state.values["F0Md"] = bytes
        }

        // F1Md fails 5 times with 0x82; on 3rd attempt a competing daemon clears Ftst back to 0!
        transport.setWriteHandler(for: "F1Md") { state, bytes in
            let n = f1Attempts.withLock { c -> Int in c += 1; return c }
            if n == 3 {
                state.values["Ftst"] = [0]
            }
            if n <= 5 {
                throw SMCError.smcResultFailed(key: "F1Md", code: SMCKeyDataPacket.resultNotWritable)
            }
            // Requires Ftst == 1 to be re-asserted before accepting manual mode!
            guard state.values["Ftst"] == [1] else {
                throw SMCError.smcResultFailed(key: "F1Md", code: SMCKeyDataPacket.resultNotWritable)
            }
            state.values["F1Md"] = bytes
        }

        let sleeps = SleepRecorder()
        let smc = LiveSMCProvider(transport: transport, retryPolicy: makeTestPolicy(maxSleeps: 20, recorder: sleeps))

        let fans = try smc.setManualTargets([0: 4200, 1: 4600])

        #expect(fans[0].targetRPM == 4200 && fans[0].isManual)
        #expect(fans[1].targetRPM == 4600 && fans[1].isManual)
        // Ftst was asserted initially AND re-asserted after the mid-loop reset.
        #expect(transport.writeCount(for: "Ftst") == 2)
        // F0Md stopped being rewritten as soon as it reached 1 on attempt 3; breaking on F0Md 0x82 avoided
        // wasted F1Md writes on attempts 1..2, so F1Md ran its 6 attempts starting on attempt 3 (7 sleeps total).
        #expect(transport.writeCount(for: "F0Md") == 3)
        #expect(transport.writeCount(for: "F1Md") == 6)
        #expect(sleeps.count == 7)
    }

    @Test("Transient 0x82 on F1Tg recovers by re-entering manual unlock check")
    func transientTargetWriteNotWritableRecoversViaReUnlock() throws {
        // Start already in manual mode so fast path runs first.
        let transport = FakeSMCTransport(ftst: 1, fanModes: [1, 1], fanTargets: [3200, 3200])
        let f1TgCalls = OSAllocatedUnfairLock(initialState: 0)
        let f1MdCalls = OSAllocatedUnfairLock(initialState: 0)

        // First F1Tg write simulates thermalmonitord clearing Ftst=0 & F1Md=3 and rejecting F1Tg with 0x82.
        transport.setWriteHandler(for: "F1Tg") { state, bytes in
            let n = f1TgCalls.withLock { c -> Int in c += 1; return c }
            if n == 1 {
                state.values["Ftst"] = [0]
                state.values["F1Md"] = [3]
                throw SMCError.smcResultFailed(key: "F1Tg", code: SMCKeyDataPacket.resultNotWritable)
            }
            guard state.values["Ftst"] == [1], state.values["F1Md"] == [1] else {
                throw SMCError.smcResultFailed(key: "F1Tg", code: SMCKeyDataPacket.resultNotWritable)
            }
            state.values["F1Tg"] = bytes
            state.values["F1Ac"] = bytes
        }

        // During re-unlock, F1Md rejects once with 0x82 before yielding to 1.
        transport.setWriteHandler(for: "F1Md") { state, bytes in
            let n = f1MdCalls.withLock { c -> Int in c += 1; return c }
            if n == 1 {
                throw SMCError.smcResultFailed(key: "F1Md", code: SMCKeyDataPacket.resultNotWritable)
            }
            state.values["F1Md"] = bytes
        }

        let sleeps = SleepRecorder()
        let smc = LiveSMCProvider(transport: transport, retryPolicy: makeTestPolicy(maxSleeps: 20, recorder: sleeps))

        let fans = try smc.setManualTargets([0: 5000, 1: 5200])

        #expect(fans[0].targetRPM == 5000 && fans[0].isManual)
        #expect(fans[1].targetRPM == 5200 && fans[1].isManual)
        // F0Md stayed 1 the entire time so it was never written!
        #expect(transport.writeCount(for: "F0Md") == 0)
        // Ftst was re-written once, F1Md retried twice, and F1Tg retried cleanly.
        #expect(transport.writeCount(for: "Ftst") == 1)
        #expect(transport.writeCount(for: "F1Md") == 2)
        #expect(transport.writeCount(for: "F1Tg") == 2)
        #expect(sleeps.count >= 2)
    }

    @Test("setAutoMode skips F{i}Md = 0 when fan is already in System Auto mode 3 and clears Ftst with retry")
    func setAutoModeSkipsSystemAutoMode3AndClearsFtst() throws {
        // Both fans already reclaimed by thermalmonitord (mode 3), while Ftst is still 1.
        let transport = FakeSMCTransport(ftst: 1, fanModes: [3, 3], fanTargets: [2317, 2317])
        let ftstCalls = OSAllocatedUnfairLock(initialState: 0)

        // Writing F0Md or F1Md when already mode 3 would fail with 0x82 on Apple Silicon M3+.
        transport.setWriteHandler(for: "F0Md") { _, _ in
            throw SMCError.smcResultFailed(key: "F0Md", code: SMCKeyDataPacket.resultNotWritable)
        }
        transport.setWriteHandler(for: "F1Md") { _, _ in
            throw SMCError.smcResultFailed(key: "F1Md", code: SMCKeyDataPacket.resultNotWritable)
        }
        // Ftst = 0 hits transient 0x82 once, then succeeds on 2nd attempt.
        transport.setWriteHandler(for: "Ftst") { state, bytes in
            let n = ftstCalls.withLock { c -> Int in c += 1; return c }
            if n == 1 {
                throw SMCError.smcResultFailed(key: "Ftst", code: SMCKeyDataPacket.resultNotWritable)
            }
            state.values["Ftst"] = bytes
        }

        let sleeps = SleepRecorder()
        let smc = LiveSMCProvider(transport: transport, retryPolicy: makeTestPolicy(recorder: sleeps))

        let fans = try smc.setAutoMode()

        #expect(transport.writeCount(for: "F0Md") == 0)
        #expect(transport.writeCount(for: "F1Md") == 0)
        #expect(transport.writeCount(for: "Ftst") == 2)
        #expect(transport.uint8Value(for: "Ftst") == 0)
        #expect(sleeps.count == 1)
        #expect(fans.allSatisfy { !$0.isManual })
    }

    @Test("setAutoMode treats race where thermalmonitord reclaims fan to mode 3 during F0Md = 0 write as success")
    func setAutoModeHandlesReclaimRaceCleanly() throws {
        let transport = FakeSMCTransport(ftst: 1, fanModes: [1, 0], fanTargets: [4000, 2317])

        // Simulate thermalmonitord reclaiming F0Md to mode 3 right as F0Md = 0 is written.
        transport.setWriteHandler(for: "F0Md") { state, _ in
            state.values["F0Md"] = [3]
            throw SMCError.smcResultFailed(key: "F0Md", code: SMCKeyDataPacket.resultNotWritable)
        }

        let sleeps = SleepRecorder()
        let smc = LiveSMCProvider(transport: transport, retryPolicy: makeTestPolicy(recorder: sleeps))

        let fans = try smc.setAutoMode()

        #expect(transport.writeCount(for: "F0Md") == 1)
        #expect(transport.writeCount(for: "F1Md") == 0) // already 0
        #expect(transport.writeCount(for: "Ftst") == 1)
        #expect(transport.uint8Value(for: "Ftst") == 0)
        #expect(sleeps.count == 0)
        #expect(fans.allSatisfy { !$0.isManual })
    }

    @Test("Exhausted 0x82 retries throw clear Chinese error and non-retryable permissionDenied fails fast")
    func exhaustedRetriesAndFailFastPermissionError() {
        // 1. Exhausted 0x82 on F1Md reports clear diagnostic message
        let lockedTransport = FakeSMCTransport(ftst: 0, fanModes: [1, 3], fanTargets: [3000, 3000])
        lockedTransport.setWriteHandler(for: "F1Md") { _, _ in
            throw SMCError.smcResultFailed(key: "F1Md", code: SMCKeyDataPacket.resultNotWritable)
        }
        let lockedSleeps = SleepRecorder()
        let lockedSMC = LiveSMCProvider(
            transport: lockedTransport,
            retryPolicy: makeTestPolicy(maxSleeps: 4, recorder: lockedSleeps)
        )

        do {
            _ = try lockedSMC.setManualTargets([0: 4000, 1: 4000])
            Issue.record("Expected 0x82 error after exhausting retries")
        } catch let error as SMCError {
            #expect(error == .smcResultFailed(key: "F1Md", code: 130))
            let desc = error.localizedDescription
            #expect(desc.contains("key=F1Md"))
            #expect(desc.contains("result=130"))
            #expect(desc.contains("thermalmonitord"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(lockedSleeps.count == 4)

        // 2. Non-retryable permissionDenied throws immediately with 0 sleeps
        let permTransport = FakeSMCTransport(ftst: 0, fanModes: [3, 3], fanTargets: [2317, 2317])
        permTransport.setWriteHandler(for: "Ftst") { _, _ in
            throw SMCError.permissionDenied("需要管理员权限")
        }
        let permSleeps = SleepRecorder()
        let permSMC = LiveSMCProvider(
            transport: permTransport,
            retryPolicy: makeTestPolicy(maxSleeps: 10, recorder: permSleeps)
        )
        do {
            _ = try permSMC.setManualTargets([0: 4000, 1: 4000])
            Issue.record("Expected permissionDenied error")
        } catch let error as SMCError {
            if case .permissionDenied = error {
                // Expected
            } else {
                Issue.record("Expected permissionDenied, got \(error)")
            }
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(permSleeps.count == 0)

        // 3. Verify stepped 15.0s production retry budget fits safely within 20.0s IPC write timeout
        let prod = SMCRetryPolicy.production
        #expect(prod.manualUnlockFastSleeps == 30)
        #expect(prod.manualUnlockFastDelayMicroseconds == 100_000)
        #expect(prod.manualUnlockSlowSleeps == 60)
        #expect(prod.manualUnlockSlowDelayMicroseconds == 200_000)
        #expect(prod.totalManualUnlockBudgetSeconds == 15.0)
        #expect(MacFanCurveIdentifiers.helperWriteCommandTimeoutSeconds == 20.0)
    }
}
