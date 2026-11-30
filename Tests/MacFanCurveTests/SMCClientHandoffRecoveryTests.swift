import Foundation
import Testing
import os
@testable import SMCKit
@testable import MacFanCurveCore

/// Programmable transport focused on v1.2.11 Apple Silicon handoff races:
/// - `F0Md` `0x82` short-circuiting (`F1Md` untouched)
/// - Mid-wait `Ftst: 1→0` asynchronous clearing by exiting third-party controllers
/// - Stale stuck `Ftst == 1` rising-edge `0→1` re-trigger
private final class HandoffSMCTransport: SMCKeyTransport, Sendable {
    struct WriteEvent: Equatable, Sendable {
        let key: String
        let bytes: [UInt8]
    }

    struct State: Sendable {
        var keyInfos: [String: SMCKeyInfo]
        var values: [String: [UInt8]]
        var writeLog: [WriteEvent] = []
        var writeHandlers: [String: @Sendable (inout State, [UInt8]) throws -> Void] = [:]
        var readHandlers: [String: @Sendable (inout State) -> Void] = [:]
    }

    let state: OSAllocatedUnfairLock<State>

    init(ftst: UInt8 = 0, fanModes: [UInt8] = [3, 3], fanTargets: [Int] = [2317, 2317]) {
        var infos: [String: SMCKeyInfo] = [
            "FNum": SMCKeyInfo(key: "FNum", dataSize: 1, dataType: SMCDataCodec.typeUInt8, dataAttributes: 0x80),
            "Ftst": SMCKeyInfo(key: "Ftst", dataSize: 1, dataType: SMCDataCodec.typeUInt8, dataAttributes: 0xD4),
        ]
        var vals: [String: [UInt8]] = [
            "FNum": [UInt8(fanModes.count)],
            "Ftst": [ftst],
        ]

        for idx in 0..<fanModes.count {
            let tg = idx < fanTargets.count ? fanTargets[idx] : 2317
            let minBytes = (try? SMCDataCodec.encodeRPM(2317, for: "F\(idx)Mn", dataType: SMCDataCodec.typeFloat)) ?? [0, 0, 0, 0]
            let maxBytes = (try? SMCDataCodec.encodeRPM(6800, for: "F\(idx)Mx", dataType: SMCDataCodec.typeFloat)) ?? [0, 0, 0, 0]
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
        state.withLock { $0.writeHandlers[key] = handler }
    }

    func setReadHandler(for key: String, handler: @escaping @Sendable (inout State) -> Void) {
        state.withLock { $0.readHandlers[key] = handler }
    }

    func writeEvents(for key: String) -> [WriteEvent] {
        state.withLock { $0.writeLog.filter { $0.key == key } }
    }

    func keyInfo(for key: String) throws -> SMCKeyInfo {
        try state.withLock { s in
            guard let info = s.keyInfos[key] else { throw SMCError.keyNotFound(key) }
            return info
        }
    }

    func readRawBytes(for key: String) throws -> (info: SMCKeyInfo, bytes: [UInt8]) {
        try state.withLock { s in
            s.readHandlers[key]?(&s)
            guard let info = s.keyInfos[key], let bytes = s.values[key] else {
                throw SMCError.keyNotFound(key)
            }
            return (info, bytes)
        }
    }

    func writeRawBytes(_ bytes: [UInt8], for key: String) throws {
        try state.withLock { s in
            guard s.keyInfos[key] != nil else { throw SMCError.keyNotFound(key) }
            s.writeLog.append(WriteEvent(key: key, bytes: bytes))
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
}

private final class RecordedSleeps: Sendable {
    let lock = OSAllocatedUnfairLock(initialState: [UInt32]())
    func append(_ us: UInt32) { lock.withLock { $0.append(us) } }
    var values: [UInt32] { lock.withLock { $0 } }
    var totalMicroseconds: UInt64 { lock.withLock { $0.reduce(0) { $0 + UInt64($1) } } }
}

@Suite("SMCClient v1.2.11 Handoff Recovery, Rising-Edge Re-Trigger & Stepped 15s Backoff")
struct SMCClientHandoffRecoveryTests {
    @Test("F0Md 0x82 breaks attempt immediately (0 wasted F1Md writes) and preserves F0Md error")
    func f0MdNotWritableBreaksImmediatelyAndPreservesFirstKeyError() {
        let transport = HandoffSMCTransport(ftst: 0, fanModes: [3, 3])
        transport.setWriteHandler(for: "F0Md") { _, _ in
            throw SMCError.smcResultFailed(key: "F0Md", code: SMCKeyDataPacket.resultNotWritable)
        }
        transport.setWriteHandler(for: "F1Md") { _, _ in
            throw SMCError.smcResultFailed(key: "F1Md", code: SMCKeyDataPacket.resultNotWritable)
        }

        let sleeps = RecordedSleeps()
        let policy = SMCRetryPolicy(
            manualUnlockFastSleeps: 5,
            manualUnlockFastDelayMicroseconds: 100_000,
            manualUnlockSlowSleeps: 0,
            manualUnlockSlowDelayMicroseconds: 200_000,
            manualUnlockMaxBudgetMicroseconds: 500_000,
            manualUnlockRecoveryExtraSleeps: 0,
            staleForceTestRetriggerThresholdMicroseconds: 3_000_000,
            forceTestRetriggerDwellMicroseconds: 300_000,
            targetWriteMaxAttempts: 2,
            autoRestoreMaxAttempts: 2,
            autoRestoreDelayMicroseconds: 100_000,
            sleepMicroseconds: { sleeps.append($0) }
        )
        let smc = LiveSMCProvider(transport: transport, retryPolicy: policy)

        do {
            _ = try smc.setManualTargets([0: 4200, 1: 4200])
            Issue.record("Expected F0Md 0x82 error")
        } catch let error as SMCError {
            #expect(error == .smcResultFailed(key: "F0Md", code: 130))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        // F0Md attempted 6 times (initial + 5 retries), F1Md NEVER written!
        #expect(transport.writeEvents(for: "F0Md").count == 6)
        #expect(transport.writeEvents(for: "F1Md").isEmpty)
        #expect(sleeps.values.count == 5)
    }

    @Test("Mid-wait Ftst 1->0 drop re-asserts Ftst=1 and grants bounded recovery window without infinite looping")
    func midWaitFtstDropToZeroReassertsAndRemainsBounded() throws {
        // 1. Recovery succeeds within bounded extra recovery window after external daemon clears Ftst=0 on poll 4.
        let transport = HandoffSMCTransport(ftst: 1, fanModes: [3, 3])
        let f0Polls = OSAllocatedUnfairLock(initialState: 0)
        let ftstClearedOnce = OSAllocatedUnfairLock(initialState: false)

        transport.setWriteHandler(for: "F0Md") { state, bytes in
            let n = f0Polls.withLock { c -> Int in c += 1; return c }
            if n == 4 {
                // Exiting competing controller asynchronously writes Ftst = 0 mid-wait!
                state.values["Ftst"] = [0]
                ftstClearedOnce.withLock { $0 = true }
            }
            // Only unlock after Ftst=1 was re-asserted AND 2 extra recovery polls elapsed (poll 7 > baseline 5).
            if n < 7 || state.values["Ftst"] != [1] {
                throw SMCError.smcResultFailed(key: "F0Md", code: SMCKeyDataPacket.resultNotWritable)
            }
            state.values["F0Md"] = bytes
        }

        let sleeps = RecordedSleeps()
        // Baseline = 3*100ms + 2*200ms = 700ms (5 sleeps); bounded recovery adds up to 4 sleeps capped at 1.5s.
        let policy = SMCRetryPolicy(
            manualUnlockFastSleeps: 3,
            manualUnlockFastDelayMicroseconds: 100_000,
            manualUnlockSlowSleeps: 2,
            manualUnlockSlowDelayMicroseconds: 200_000,
            manualUnlockMaxBudgetMicroseconds: 1_500_000,
            manualUnlockRecoveryExtraSleeps: 4,
            staleForceTestRetriggerThresholdMicroseconds: 3_000_000,
            forceTestRetriggerDwellMicroseconds: 300_000,
            targetWriteMaxAttempts: 2,
            autoRestoreMaxAttempts: 2,
            autoRestoreDelayMicroseconds: 100_000,
            sleepMicroseconds: { sleeps.append($0) }
        )
        let smc = LiveSMCProvider(transport: transport, retryPolicy: policy)
        let fans = try smc.setManualTargets([0: 4400, 1: 4400])

        #expect(ftstClearedOnce.withLock { $0 } == true)
        #expect(fans.allSatisfy { $0.isManual && $0.targetRPM == 4400 })
        #expect(transport.writeEvents(for: "Ftst").map(\.bytes) == [[1]])
        #expect(sleeps.values.count == 6)
        #expect(sleeps.totalMicroseconds <= 1_500_000)

        // 2. Hostile daemon repeatedly resetting Ftst=0 on every attempt MUST still terminate strictly at the cap.
        let hostileTransport = HandoffSMCTransport(ftst: 1, fanModes: [3, 3])
        hostileTransport.setWriteHandler(for: "F0Md") { state, _ in
            state.values["Ftst"] = [0]
            throw SMCError.smcResultFailed(key: "F0Md", code: SMCKeyDataPacket.resultNotWritable)
        }
        let hostileSleeps = RecordedSleeps()
        let hostilePolicy = SMCRetryPolicy(
            manualUnlockFastSleeps: 3,
            manualUnlockFastDelayMicroseconds: 100_000,
            manualUnlockSlowSleeps: 2,
            manualUnlockSlowDelayMicroseconds: 200_000,
            manualUnlockMaxBudgetMicroseconds: 1_500_000,
            manualUnlockRecoveryExtraSleeps: 4,
            staleForceTestRetriggerThresholdMicroseconds: 3_000_000,
            forceTestRetriggerDwellMicroseconds: 300_000,
            targetWriteMaxAttempts: 2,
            autoRestoreMaxAttempts: 2,
            autoRestoreDelayMicroseconds: 100_000,
            sleepMicroseconds: { hostileSleeps.append($0) }
        )
        let hostileSMC = LiveSMCProvider(transport: hostileTransport, retryPolicy: hostilePolicy)
        do {
            _ = try hostileSMC.setManualTargets([0: 4400, 1: 4400])
            Issue.record("Expected bounded termination under hostile Ftst resets")
        } catch let error as SMCError {
            #expect(error == .smcResultFailed(key: "F0Md", code: 130))
        }
        #expect(hostileSleeps.values.count == 9) // 5 baseline + 4 bounded extra
        #expect(hostileSleeps.totalMicroseconds == 1_500_000)
    }

    @Test("Stale Ftst == 1 stuck for >=3.0s performs at most one 0->300ms->1 rising-edge re-trigger")
    func staleFtstTriggersSingleRisingEdgeAndSucceedsOrCapsCleanly() throws {
        // 1. Stuck Ftst == 1 unlocks only after a clean 0 -> 1 rising edge is written to Ftst.
        let transport = HandoffSMCTransport(ftst: 1, fanModes: [3, 3])
        let sawCleanRisingEdge = OSAllocatedUnfairLock(initialState: false)
        let sawZero = OSAllocatedUnfairLock(initialState: false)

        transport.setWriteHandler(for: "Ftst") { state, bytes in
            state.values["Ftst"] = bytes
            if bytes == [0] {
                sawZero.withLock { $0 = true }
            } else if bytes == [1], sawZero.withLock({ $0 }) {
                sawCleanRisingEdge.withLock { $0 = true }
            }
        }
        transport.setWriteHandler(for: "F0Md") { state, bytes in
            guard sawCleanRisingEdge.withLock({ $0 }) else {
                throw SMCError.smcResultFailed(key: "F0Md", code: SMCKeyDataPacket.resultNotWritable)
            }
            state.values["F0Md"] = bytes
        }

        let sleeps = RecordedSleeps()
        let policy = SMCRetryPolicy(
            manualUnlockFastSleeps: 30,
            manualUnlockFastDelayMicroseconds: 100_000,
            manualUnlockSlowSleeps: 60,
            manualUnlockSlowDelayMicroseconds: 200_000,
            manualUnlockMaxBudgetMicroseconds: 15_000_000,
            manualUnlockRecoveryExtraSleeps: 30,
            staleForceTestRetriggerThresholdMicroseconds: 3_000_000,
            forceTestRetriggerDwellMicroseconds: 300_000,
            targetWriteMaxAttempts: 4,
            autoRestoreMaxAttempts: 9,
            autoRestoreDelayMicroseconds: 100_000,
            sleepMicroseconds: { sleeps.append($0) }
        )
        let smc = LiveSMCProvider(transport: transport, retryPolicy: policy)
        let fans = try smc.setManualTargets([0: 4600, 1: 4600])

        #expect(fans.allSatisfy { $0.isManual && $0.targetRPM == 4600 })
        // Ftst was untouched for the first 3.0s, then got exactly one [0] -> 300ms -> [1] rising edge.
        #expect(transport.writeEvents(for: "Ftst").map(\.bytes) == [[0], [1]])
        #expect(sleeps.values.prefix(30).allSatisfy { $0 == 100_000 })
        #expect(sleeps.values.count == 31)
        #expect(sleeps.values.last == 300_000)

        // 2. When F0Md stays permanently 0x82 across the entire 15s stepped-backoff window:
        //    - First 3.0s uses 100ms steps (30 sleeps)
        //    - Single 300ms dwell rising edge fires at 3.0s (never a second time!)
        //    - Remaining budget uses 200ms stepped backoff up to exact 15.0s cap
        let lockedTransport = HandoffSMCTransport(ftst: 1, fanModes: [3, 3])
        lockedTransport.setWriteHandler(for: "F0Md") { _, _ in
            throw SMCError.smcResultFailed(key: "F0Md", code: SMCKeyDataPacket.resultNotWritable)
        }
        let fullSleeps = RecordedSleeps()
        let prodClone = SMCRetryPolicy(
            manualUnlockFastSleeps: SMCRetryPolicy.production.manualUnlockFastSleeps,
            manualUnlockFastDelayMicroseconds: SMCRetryPolicy.production.manualUnlockFastDelayMicroseconds,
            manualUnlockSlowSleeps: SMCRetryPolicy.production.manualUnlockSlowSleeps,
            manualUnlockSlowDelayMicroseconds: SMCRetryPolicy.production.manualUnlockSlowDelayMicroseconds,
            manualUnlockMaxBudgetMicroseconds: SMCRetryPolicy.production.manualUnlockMaxBudgetMicroseconds,
            manualUnlockRecoveryExtraSleeps: SMCRetryPolicy.production.manualUnlockRecoveryExtraSleeps,
            staleForceTestRetriggerThresholdMicroseconds: SMCRetryPolicy.production.staleForceTestRetriggerThresholdMicroseconds,
            forceTestRetriggerDwellMicroseconds: SMCRetryPolicy.production.forceTestRetriggerDwellMicroseconds,
            targetWriteMaxAttempts: SMCRetryPolicy.production.targetWriteMaxAttempts,
            autoRestoreMaxAttempts: SMCRetryPolicy.production.autoRestoreMaxAttempts,
            autoRestoreDelayMicroseconds: SMCRetryPolicy.production.autoRestoreDelayMicroseconds,
            sleepMicroseconds: { fullSleeps.append($0) }
        )
        let lockedSMC = LiveSMCProvider(transport: lockedTransport, retryPolicy: prodClone)

        do {
            _ = try lockedSMC.setManualTargets([0: 4600, 1: 4600])
            Issue.record("Expected F0Md 0x82 after full 15s stepped budget")
        } catch let error as SMCError {
            #expect(error == .smcResultFailed(key: "F0Md", code: 130))
        }

        // Exactly ONE rising-edge re-trigger across the entire 15.0s window!
        #expect(lockedTransport.writeEvents(for: "Ftst").map(\.bytes) == [[0], [1]])
        #expect(lockedTransport.writeEvents(for: "F1Md").isEmpty)
        #expect(fullSleeps.values.prefix(30).allSatisfy { $0 == 100_000 })
        #expect(fullSleeps.values[30] == 300_000)
        #expect(fullSleeps.values[31] == 200_000)
        #expect(fullSleeps.totalMicroseconds == 15_000_000)
    }
}
