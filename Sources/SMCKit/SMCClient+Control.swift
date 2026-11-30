import Foundation
import Darwin

/// Retry timing policy for Apple Silicon SMC unlock (`Ftst` + `F{i}Md` + `F{i}Tg`) and Auto-restore handoffs.
struct SMCRetryPolicy: Sendable {
    /// Number of initial fast-cadence retry sleeps (production: 30 × 100ms = 3.0s).
    let manualUnlockFastSleeps: Int
    /// Delay per sleep during the initial fast-cadence phase (production: 100ms).
    let manualUnlockFastDelayMicroseconds: UInt32
    /// Number of stepped-backoff retry sleeps after the fast phase (production: 60 × 200ms = 12.0s; total 15.0s).
    let manualUnlockSlowSleeps: Int
    /// Delay per sleep during the stepped-backoff phase (production: 200ms).
    let manualUnlockSlowDelayMicroseconds: UInt32
    /// Hard total wait cap in microseconds across unlock retries, mid-wait `Ftst` drop recovery, and stale `Ftst` dwell
    /// (production: 15.0s = 15_000_000 µs; `0` means count-bounded only for zero-delay unit tests).
    let manualUnlockMaxBudgetMicroseconds: UInt64
    /// Bounded extra recovery sleeps permitted once when `Ftst` drops `1→0` mid-wait (always capped by
    /// `manualUnlockMaxBudgetMicroseconds` when non-zero).
    let manualUnlockRecoveryExtraSleeps: Int
    /// Continuous duration with `Ftst == 1` while `F*Md` keeps returning `0x82` before a single `0→1` rising-edge re-trigger
    /// (production: 3.0s = 3_000_000 µs; `0` disables re-trigger).
    let staleForceTestRetriggerThresholdMicroseconds: UInt64
    /// Dwell time between writing `Ftst = 0` and re-writing `Ftst = 1` during the single rising-edge re-trigger
    /// (production: 300ms = 300_000 µs).
    let forceTestRetriggerDwellMicroseconds: UInt32
    /// Maximum total write attempts for `F{i}Tg` when transient `0x82` occurs (re-entering manual-unlock check).
    let targetWriteMaxAttempts: Int
    /// Maximum total write attempts for `F{i}Md = 0` / `Ftst = 0` when transient `0x82` occurs during `setAutoMode()`.
    let autoRestoreMaxAttempts: Int
    let autoRestoreDelayMicroseconds: UInt32
    /// Injectable sleep hook (`usleep` in production; no-op/recorder in unit tests).
    let sleepMicroseconds: @Sendable (UInt32) -> Void

    /// Total baseline unlock sleep steps (`fast + slow`).
    var manualUnlockMaxSleeps: Int {
        max(0, manualUnlockFastSleeps) + max(0, manualUnlockSlowSleeps)
    }

    /// Total configured unlock wait window in seconds (capped by `manualUnlockMaxBudgetMicroseconds` when non-zero).
    var totalManualUnlockBudgetSeconds: Double {
        let fast = UInt64(max(0, manualUnlockFastSleeps)) * UInt64(manualUnlockFastDelayMicroseconds)
        let slow = UInt64(max(0, manualUnlockSlowSleeps)) * UInt64(manualUnlockSlowDelayMicroseconds)
        let raw = fast + slow
        let capped = manualUnlockMaxBudgetMicroseconds > 0 ? min(raw, manualUnlockMaxBudgetMicroseconds) : raw
        return Double(capped) / 1_000_000.0
    }

    init(
        manualUnlockFastSleeps: Int,
        manualUnlockFastDelayMicroseconds: UInt32,
        manualUnlockSlowSleeps: Int,
        manualUnlockSlowDelayMicroseconds: UInt32,
        manualUnlockMaxBudgetMicroseconds: UInt64,
        manualUnlockRecoveryExtraSleeps: Int = 30,
        staleForceTestRetriggerThresholdMicroseconds: UInt64 = 3_000_000,
        forceTestRetriggerDwellMicroseconds: UInt32 = 300_000,
        targetWriteMaxAttempts: Int,
        autoRestoreMaxAttempts: Int,
        autoRestoreDelayMicroseconds: UInt32,
        sleepMicroseconds: @escaping @Sendable (UInt32) -> Void
    ) {
        self.manualUnlockFastSleeps = max(0, manualUnlockFastSleeps)
        self.manualUnlockFastDelayMicroseconds = manualUnlockFastDelayMicroseconds
        self.manualUnlockSlowSleeps = max(0, manualUnlockSlowSleeps)
        self.manualUnlockSlowDelayMicroseconds = manualUnlockSlowDelayMicroseconds
        self.manualUnlockMaxBudgetMicroseconds = manualUnlockMaxBudgetMicroseconds
        self.manualUnlockRecoveryExtraSleeps = max(0, manualUnlockRecoveryExtraSleeps)
        self.staleForceTestRetriggerThresholdMicroseconds = staleForceTestRetriggerThresholdMicroseconds
        self.forceTestRetriggerDwellMicroseconds = forceTestRetriggerDwellMicroseconds
        self.targetWriteMaxAttempts = max(1, targetWriteMaxAttempts)
        self.autoRestoreMaxAttempts = max(1, autoRestoreMaxAttempts)
        self.autoRestoreDelayMicroseconds = autoRestoreDelayMicroseconds
        self.sleepMicroseconds = sleepMicroseconds
    }

    /// Fixed-step convenience initializer primarily used by deterministic unit tests.
    init(
        manualUnlockMaxSleeps: Int,
        manualUnlockDelayMicroseconds: UInt32,
        targetWriteMaxAttempts: Int,
        autoRestoreMaxAttempts: Int,
        autoRestoreDelayMicroseconds: UInt32,
        sleepMicroseconds: @escaping @Sendable (UInt32) -> Void
    ) {
        let clampedSleeps = max(0, manualUnlockMaxSleeps)
        self.init(
            manualUnlockFastSleeps: clampedSleeps,
            manualUnlockFastDelayMicroseconds: manualUnlockDelayMicroseconds,
            manualUnlockSlowSleeps: 0,
            manualUnlockSlowDelayMicroseconds: manualUnlockDelayMicroseconds,
            manualUnlockMaxBudgetMicroseconds: UInt64(clampedSleeps) * UInt64(manualUnlockDelayMicroseconds),
            manualUnlockRecoveryExtraSleeps: 0,
            staleForceTestRetriggerThresholdMicroseconds: 3_000_000,
            forceTestRetriggerDwellMicroseconds: 300_000,
            targetWriteMaxAttempts: targetWriteMaxAttempts,
            autoRestoreMaxAttempts: autoRestoreMaxAttempts,
            autoRestoreDelayMicroseconds: autoRestoreDelayMicroseconds,
            sleepMicroseconds: sleepMicroseconds
        )
    }

    /// Production Apple Silicon unlock timing:
    /// - First 3.0s at 100ms steps (30 sleeps) for fast normal unlock responsiveness.
    /// - Next 12.0s at 200ms steps (60 sleeps) up to a hard 15.0s cap to cover 10–13s `Ftst: 1→0→1` handoff tails.
    static let production = SMCRetryPolicy(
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
        sleepMicroseconds: { usleep($0) }
    )
}

/// Bounded retry budget shared across `ensureManualModeUnlocked` and transient `F{i}Tg` re-unlock passes.
struct ManualUnlockBudget: Sendable {
    var elapsedMicroseconds: UInt64 = 0
    var sleepsUsed: Int = 0
    var allowedSleeps: Int
    let maxAllowedSleepsWithRecovery: Int
    var hasGrantedDropRecovery: Bool = false
    var hasPerformedStaleFtstRetrigger: Bool = false

    init(policy: SMCRetryPolicy) {
        let base = policy.manualUnlockMaxSleeps
        self.allowedSleeps = base
        self.maxAllowedSleepsWithRecovery = base + max(0, policy.manualUnlockRecoveryExtraSleeps)
    }
}

/// Privileged SMC unlock, handoff recovery, and Auto-restore retry helpers for `LiveSMCProvider`.
extension LiveSMCProvider {
    func isAlreadyManual(
        fanIndices: [Int],
        manualStateByIndex: [Int: Bool],
        hasFtst: Bool
    ) -> Bool {
        if hasFtst {
            guard (try? readUInt8("Ftst")) == 1 else { return false }
        }
        for idx in fanIndices {
            guard manualStateByIndex[idx] == true else { return false }
        }
        return true
    }

    func ensureManualModeUnlocked(
        fanIndices: [Int],
        hasFtst: Bool,
        budget: inout ManualUnlockBudget
    ) throws {
        var lastError: Error?
        var lastPendingKey: String?
        var previousObservedFtst: UInt8?
        var continuousFtstOneSinceMicroseconds: UInt64?

        while true {
            if hasFtst {
                try maintainForceTestKey(
                    budget: &budget,
                    previousObservedFtst: &previousObservedFtst,
                    continuousFtstOneSinceMicroseconds: &continuousFtstOneSinceMicroseconds,
                    lastError: &lastError,
                    lastPendingKey: &lastPendingKey
                )
            }

            // Always attempt F{i}Md = 1 even if Ftst returned 0x82/didn't latch (covers M1 firmware variants).
            // Break immediately on the first failing fan key so F0Md's 0x82 is preserved (never overwritten by F1Md)
            // and remaining fans are not spammed with wasted SMC writes during a thermalmonitord lock.
            var allManual = true
            var attemptFirstError: Error?
            var attemptFirstPendingKey: String?

            for idx in fanIndices {
                let modeKey = "F\(idx)Md"
                if (try? readUInt8(modeKey)) == 1 {
                    continue
                }
                do {
                    try transport.writeRawBytes(SMCDataCodec.encodeUInt8(1), for: modeKey)
                    let readback = try readUInt8(modeKey)
                    if readback != 1 {
                        allManual = false
                        attemptFirstPendingKey = modeKey
                        break
                    }
                } catch {
                    if Self.isNotWritableError(error) {
                        attemptFirstError = error
                        attemptFirstPendingKey = modeKey
                        allManual = false
                        break
                    } else {
                        throw error
                    }
                }
            }

            if let attemptFirstError {
                lastError = attemptFirstError
            }
            if let attemptFirstPendingKey {
                lastPendingKey = attemptFirstPendingKey
            }

            if allManual {
                return
            }

            guard let nextDelay = nextUnlockSleepDelay(budget: &budget) else {
                break
            }
            retryPolicy.sleepMicroseconds(nextDelay)
        }

        if let lastError {
            throw lastError
        }
        let fallbackKey = lastPendingKey ?? fanIndices.first.map { "F\($0)Md" } ?? "F0Md"
        throw SMCError.smcResultFailed(key: fallbackKey, code: SMCKeyDataPacket.resultNotWritable)
    }

    func nextUnlockSleepDelay(budget: inout ManualUnlockBudget) -> UInt32? {
        guard budget.sleepsUsed < budget.allowedSleeps else {
            return nil
        }
        let rawDelay: UInt32 = budget.sleepsUsed < retryPolicy.manualUnlockFastSleeps
            ? retryPolicy.manualUnlockFastDelayMicroseconds
            : retryPolicy.manualUnlockSlowDelayMicroseconds

        let maxBudget = retryPolicy.manualUnlockMaxBudgetMicroseconds
        if maxBudget > 0 {
            guard budget.elapsedMicroseconds < maxBudget else {
                return nil
            }
            let remaining = maxBudget - budget.elapsedMicroseconds
            let clampedDelay = UInt32(min(UInt64(rawDelay), remaining))
            budget.sleepsUsed += 1
            budget.elapsedMicroseconds += UInt64(clampedDelay)
            return clampedDelay
        } else {
            budget.sleepsUsed += 1
            budget.elapsedMicroseconds += UInt64(rawDelay)
            return rawDelay
        }
    }

    private func maintainForceTestKey(
        budget: inout ManualUnlockBudget,
        previousObservedFtst: inout UInt8?,
        continuousFtstOneSinceMicroseconds: inout UInt64?,
        lastError: inout Error?,
        lastPendingKey: inout String?
    ) throws {
        let currentFtst = try? readUInt8("Ftst")

        // Case 1: Mid-wait Ftst drop from 1 -> 0 (e.g. an exiting fan controller daemon clearing Ftst=0 asynchronously).
        if previousObservedFtst == 1 && currentFtst == 0 {
            continuousFtstOneSinceMicroseconds = nil
            if !budget.hasGrantedDropRecovery {
                budget.hasGrantedDropRecovery = true
                budget.allowedSleeps = budget.maxAllowedSleepsWithRecovery
            }
            let readback = try assertForceTestOne(lastError: &lastError, lastPendingKey: &lastPendingKey)
            previousObservedFtst = readback
            continuousFtstOneSinceMicroseconds = (readback == 1) ? budget.elapsedMicroseconds : nil
            return
        }

        // Case 2: Ftst is not 1 yet (initial unlock or prior write did not latch).
        if currentFtst != 1 {
            continuousFtstOneSinceMicroseconds = nil
            let readback = try assertForceTestOne(lastError: &lastError, lastPendingKey: &lastPendingKey)
            previousObservedFtst = readback
            continuousFtstOneSinceMicroseconds = (readback == 1) ? budget.elapsedMicroseconds : nil
            return
        }

        // Case 3: Ftst reads 1. Track continuous duration and perform at most one clean 0->1 rising-edge re-trigger
        // if Ftst remains stuck at 1 for >= threshold while F*Md keeps returning 0x82.
        previousObservedFtst = 1
        if continuousFtstOneSinceMicroseconds == nil {
            continuousFtstOneSinceMicroseconds = budget.elapsedMicroseconds
        }

        guard let since = continuousFtstOneSinceMicroseconds,
              !budget.hasPerformedStaleFtstRetrigger,
              retryPolicy.staleForceTestRetriggerThresholdMicroseconds > 0,
              budget.elapsedMicroseconds >= since,
              budget.elapsedMicroseconds - since >= retryPolicy.staleForceTestRetriggerThresholdMicroseconds
        else {
            return
        }

        let dwell = retryPolicy.forceTestRetriggerDwellMicroseconds
        let maxBudget = retryPolicy.manualUnlockMaxBudgetMicroseconds
        if maxBudget > 0, budget.elapsedMicroseconds + UInt64(dwell) > maxBudget {
            return
        }

        budget.hasPerformedStaleFtstRetrigger = true
        do {
            try transport.writeRawBytes(SMCDataCodec.encodeUInt8(0), for: "Ftst")
        } catch {
            if !Self.isNotWritableError(error) {
                throw error
            }
        }
        if dwell > 0 {
            budget.elapsedMicroseconds += UInt64(dwell)
            retryPolicy.sleepMicroseconds(dwell)
        }
        let readback = try assertForceTestOne(lastError: &lastError, lastPendingKey: &lastPendingKey)
        previousObservedFtst = readback
        continuousFtstOneSinceMicroseconds = (readback == 1) ? budget.elapsedMicroseconds : nil
    }

    private func assertForceTestOne(
        lastError: inout Error?,
        lastPendingKey: inout String?
    ) throws -> UInt8? {
        do {
            try transport.writeRawBytes(SMCDataCodec.encodeUInt8(1), for: "Ftst")
            let readback = try? readUInt8("Ftst")
            if readback != 1 {
                lastPendingKey = "Ftst"
            }
            return readback
        } catch {
            if Self.isNotWritableError(error) {
                lastError = error
                lastPendingKey = "Ftst"
                return try? readUInt8("Ftst")
            } else {
                throw error
            }
        }
    }

    func restoreFanAutoModeIfNeeded(modeKey: String) throws {
        let maxAttempts = max(1, retryPolicy.autoRestoreMaxAttempts)
        var lastError: Error?

        for attempt in 0..<maxAttempts {
            if let currentMode = try? readUInt8(modeKey), currentMode == 0 || currentMode == 3 {
                return
            }
            do {
                try transport.writeRawBytes(SMCDataCodec.encodeUInt8(0), for: modeKey)
                return
            } catch {
                guard Self.isNotWritableError(error) else {
                    throw error
                }
                if let modeAfter = try? readUInt8(modeKey), modeAfter == 0 || modeAfter == 3 {
                    return
                }
                lastError = error
                if attempt + 1 < maxAttempts {
                    retryPolicy.sleepMicroseconds(retryPolicy.autoRestoreDelayMicroseconds)
                }
            }
        }

        if let lastError {
            throw lastError
        }
    }

    func clearForceTestIfNeeded() throws {
        let maxAttempts = max(1, retryPolicy.autoRestoreMaxAttempts)
        var lastError: Error?

        for attempt in 0..<maxAttempts {
            if let currentFtst = try? readUInt8("Ftst"), currentFtst == 0 {
                return
            }
            do {
                try transport.writeRawBytes(SMCDataCodec.encodeUInt8(0), for: "Ftst")
                return
            } catch {
                guard Self.isNotWritableError(error) else {
                    throw error
                }
                if let afterFtst = try? readUInt8("Ftst"), afterFtst == 0 {
                    return
                }
                lastError = error
                if attempt + 1 < maxAttempts {
                    retryPolicy.sleepMicroseconds(retryPolicy.autoRestoreDelayMicroseconds)
                }
            }
        }

        if let lastError {
            throw lastError
        }
    }

    func hasForceTestKey() -> Bool {
        (try? transport.keyInfo(for: "Ftst")) != nil
    }

    static func isNotWritableError(_ error: Error) -> Bool {
        if case SMCError.smcResultFailed(_, let code) = error {
            return code == SMCKeyDataPacket.resultNotWritable
        }
        return false
    }
}
