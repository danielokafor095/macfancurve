import Foundation
import os

/// Thread-safe AppleSMC client supporting rootless telemetry reads and privileged Apple Silicon manual fan control
/// across M1, M2, M3, M4+ Macs (0, 1, 2, 3+ fans).
public final class LiveSMCProvider: SMCTelemetryProviding, SMCFanControlling, Sendable {
    let transport: any SMCKeyTransport
    let cachedChipInfo: AppleSiliconChipInfo
    let retryPolicy: SMCRetryPolicy
    /// Serializes multi-step fan mode/target write sequences without blocking short read-only telemetry probes.
    private let controlLock = NSLock()
    struct ThermalCatalogCache: Sendable {
        var keyPairs: [(key: String, kind: SMCTemperatureReading.Kind)]?
        var language: String?
        var specs: [AppleSiliconThermalSensors.Spec]?
        var lastCelsiusByKey: [String: Double] = [:]
        var hasCompletedFullRead: Bool = false
    }

    struct FanHardwareCache: Sendable {
        var fanCount: Int?
        var metadata: [CachedFanHardwareMetadata]?
    }

    /// 1-time lazily cached temperature sensor keys (`#KEY` + `kSMCReadIndex`) and last-read secondary values.
    let thermalCatalogCache = OSAllocatedUnfairLock<ThermalCatalogCache>(initialState: ThermalCatalogCache())
    /// 1-time lazily cached `FNum` fan count and static per-fan hardware bounds (`F{i}Mn`/`F{i}Mx`/`F{i}ID`).
    let fanHardwareCache = OSAllocatedUnfairLock<FanHardwareCache>(initialState: FanHardwareCache())

    public convenience init() {
        let chip = AppleSiliconChipInfo.current()
        self.init(
            transport: IOKitSMCTransport(),
            hardwareModel: chip.modelIdentifier,
            chipInfo: chip,
            retryPolicy: .production
        )
    }

    init(
        transport: any SMCKeyTransport,
        hardwareModel: String = "Mac15,6",
        chipInfo: AppleSiliconChipInfo? = nil,
        retryPolicy: SMCRetryPolicy = .production
    ) {
        self.transport = transport
        self.cachedChipInfo = chipInfo ?? AppleSiliconChipInfo(
            isAppleSiliconArchitecture: true,
            isSupportedAppleSilicon: true,
            cpuBrandString: "Apple Silicon",
            chipDisplayName: "Apple Silicon",
            modelIdentifier: hardwareModel,
            unsupportedReason: nil
        )
        self.retryPolicy = retryPolicy
    }

    public func hardwareModelIdentifier() -> String {
        cachedChipInfo.modelIdentifier
    }

    public func chipInfo() -> AppleSiliconChipInfo {
        cachedChipInfo
    }

    // MARK: - Telemetry (Rootless)

    public func readSnapshot() throws -> SMCHardwareSnapshot {
        try readSnapshot(mode: .full)
    }

    public func readSnapshot(mode: SMCThermalReadMode) throws -> SMCHardwareSnapshot {
        try ensureSupportedHardware()
        let fans = try readFansInternal()
        let temperatures = readTemperaturesInternal(mode: mode)
        let forceTest = try? readOptionalUInt8("Ftst").map { $0 != 0 }

        return SMCHardwareSnapshot(
            hardwareModel: cachedChipInfo.modelIdentifier,
            chipDisplayName: cachedChipInfo.chipDisplayName,
            fans: fans,
            temperatures: temperatures,
            forceTestEnabled: forceTest
        )
    }

    public func readFans() throws -> [SMCFanReading] {
        try ensureSupportedHardware()
        return try readFansInternal()
    }

    public func readKeyInfo(for key: String) throws -> SMCKeyInfo {
        try ensureSupportedHardware()
        return try transport.keyInfo(for: key)
    }

    public func readNumericKey(_ key: String) throws -> Double {
        try ensureSupportedHardware()
        return try readDouble(key)
    }

    // MARK: - Privileged Fan Control (Root Helper Only)

    /// Safely restores all fans to macOS automatic thermal control on a best-effort basis:
    /// 1. Fanless Macs (`FNum == 0` or missing `FNum`) return `[]` cleanly.
    /// 2. For each fan `0..<FNum`, check current `F{i}Md`: skip writing `0` if already `0` (Auto) or `3` (System Auto).
    /// 3. If `Ftst` exists and reads `!= 0`, write `Ftst = 0` (with brief retry on transient `0x82`).
    public func setAutoMode() throws -> [SMCFanReading] {
        try ensureSupportedHardware()
        return try controlLock.withLock {
            let fanCount = try readFanCountInternal()
            guard fanCount > 0 else {
                return []
            }

            var firstError: Error?

            for idx in 0..<fanCount {
                do {
                    try restoreFanAutoModeIfNeeded(modeKey: "F\(idx)Md")
                } catch {
                    if firstError == nil { firstError = error }
                }
            }

            if hasForceTestKey() {
                do {
                    try clearForceTestIfNeeded()
                } catch {
                    if firstError == nil { firstError = error }
                }
            }

            if let firstError {
                throw firstError
            }
            return try readFansInternal()
        }
    }

    /// Sets every fan to its dynamically probed hardware maximum RPM in a single locked pass.
    public func setFullBlast() throws -> [SMCFanReading] {
        try ensureSupportedHardware()
        return try controlLock.withLock {
            let current = try readFansInternal()
            guard !current.isEmpty else {
                throw SMCError.invalidValue(SMCLocalization.localizedTable().noBuiltInFans)
            }
            let targets = Dictionary(uniqueKeysWithValues: current.map { ($0.index, $0.maxRPM) })
            return try setManualTargetsLocked(targets, currentFans: current)
        }
    }

    /// Enables Apple Silicon manual control and writes strictly hardware-clamped target RPMs to `F{i}Tg`:
    /// - Works cleanly on both `Ftst`-bearing M2/M3/M4 Macs and `Ftst`-absent early M1 Macs.
    /// - Fast path skips redundant mode writes (and reuses already-read `F{i}Md` state) when target fans are already manual.
    /// - Retries transient `0x82` on `F{i}Md` / `F{i}Tg` writes while waiting for `thermalmonitord` to yield.
    public func setManualTargets(_ targets: [Int: Int]) throws -> [SMCFanReading] {
        try ensureSupportedHardware()
        return try controlLock.withLock {
            let currentFans = try readFansInternal()
            guard !currentFans.isEmpty else {
                throw SMCError.invalidValue(SMCLocalization.localizedTable().noBuiltInFans)
            }
            return try setManualTargetsLocked(targets, currentFans: currentFans)
        }
    }

    private func setManualTargetsLocked(
        _ targets: [Int: Int],
        currentFans: [SMCFanReading]
    ) throws -> [SMCFanReading] {
        var clampedTargets: [Int: Int] = [:]
        var manualStateByIndex: [Int: Bool] = [:]
        for fan in currentFans {
            manualStateByIndex[fan.index] = fan.isManual
            if let requested = targets[fan.index] {
                clampedTargets[fan.index] = min(max(requested, fan.minRPM), fan.maxRPM)
            }
        }
        guard !clampedTargets.isEmpty else {
            throw SMCError.invalidValue(SMCLocalization.localizedTable().invalidFanTargetList)
        }

        let targetIndices = clampedTargets.keys.sorted()
        let hasFtst = hasForceTestKey()
        var unlockBudget = ManualUnlockBudget(policy: retryPolicy)

        if !isAlreadyManual(fanIndices: targetIndices, manualStateByIndex: manualStateByIndex, hasFtst: hasFtst) {
            try ensureManualModeUnlocked(
                fanIndices: targetIndices,
                hasFtst: hasFtst,
                budget: &unlockBudget
            )
        }

        let maxTargetAttempts = max(1, retryPolicy.targetWriteMaxAttempts)
        var targetAttempt = 0

        while true {
            var targetNotWritableError: SMCError?
            for idx in targetIndices {
                guard let rpm = clampedTargets[idx] else { continue }
                let tgKey = "F\(idx)Tg"
                let info = try transport.keyInfo(for: tgKey)
                let encoded = try SMCDataCodec.encodeRPM(rpm, for: tgKey, dataType: info.dataType)
                do {
                    try transport.writeRawBytes(encoded, for: tgKey)
                } catch let error as SMCError where Self.isNotWritableError(error) {
                    targetNotWritableError = error
                    break
                }
            }

            guard let notWritableError = targetNotWritableError else {
                break
            }

            targetAttempt += 1
            guard targetAttempt < maxTargetAttempts else {
                throw notWritableError
            }

            if let delay = nextUnlockSleepDelay(budget: &unlockBudget) {
                retryPolicy.sleepMicroseconds(delay)
            }
            try ensureManualModeUnlocked(
                fanIndices: targetIndices,
                hasFtst: hasFtst,
                budget: &unlockBudget
            )
        }

        return try readFansInternal()
    }

    // MARK: - Hardware Support Guard

    private func ensureSupportedHardware() throws {
        guard cachedChipInfo.isSupportedAppleSilicon else {
            throw SMCError.unsupportedHardware(
                cachedChipInfo.unsupportedReason ?? SMCLocalization.unsupportedAppleSiliconFallback()
            )
        }
    }
}
