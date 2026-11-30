import Foundation

/// Action produced by `ThermalSafetyWatchdog` on each telemetry evaluation.
public enum ThermalWatchdogAction: Sendable, Equatable {
    case none
    case engageFullBlast(ThermalOverrideState)
    case updateOverride(ThermalOverrideState)
    case recover(previousSelection: ActiveFanSelection)
}

/// Pure, deterministic thermal safety watchdog with hysteresis and minimum hold time.
public struct ThermalSafetyWatchdog: Sendable {
    /// Minimum duration (seconds) to stay in Full Blast before recovering to prevent fan speed oscillation.
    public let minimumHoldSeconds: TimeInterval

    public init(minimumHoldSeconds: TimeInterval = 5.0) {
        self.minimumHoldSeconds = max(0, minimumHoldSeconds)
    }

    public func evaluate(
        thermal: ThermalSnapshot,
        preferences: AppPreferences,
        activeSelection: ActiveFanSelection,
        resolvedActiveMode: FanPresetMode?,
        currentOverride: ThermalOverrideState?,
        now: Date = Date()
    ) -> ThermalWatchdogAction {
        guard preferences.thermalProtectionEnabled else {
            if let override = currentOverride {
                return .recover(previousSelection: override.previousSelection)
            }
            return .none
        }

        guard let peakTempC = thermal.maxTempC else {
            return .none
        }

        let thresholdC = preferences.thermalProtectionThresholdC
        let recoveryC = preferences.thermalRecoveryThresholdC

        if let existing = currentOverride {
            let elapsed = now.timeIntervalSince(existing.triggeredAt)
            if peakTempC <= recoveryC && elapsed >= minimumHoldSeconds {
                return .recover(previousSelection: existing.previousSelection)
            }
            let updated = ThermalOverrideState(
                triggeredAt: existing.triggeredAt,
                triggerTempC: max(existing.triggerTempC, peakTempC),
                currentTempC: peakTempC,
                thresholdTempC: thresholdC,
                recoveryTempC: recoveryC,
                previousSelection: existing.previousSelection
            )
            return .updateOverride(updated)
        }

        // Only override when fans are manually constrained below full blast.
        // Auto mode delegates directly to macOS thermal management, and Full Blast is already at max RPM.
        let isCustomConstrained: Bool
        switch activeSelection {
        case .adHoc:
            isCustomConstrained = true
        case .preset:
            switch resolvedActiveMode {
            case .custom, .curve:
                isCustomConstrained = true
            case .auto, .fullBlast, .none:
                isCustomConstrained = false
            }
        }

        guard isCustomConstrained, peakTempC >= thresholdC else {
            return .none
        }

        let overrideState = ThermalOverrideState(
            triggeredAt: now,
            triggerTempC: peakTempC,
            currentTempC: peakTempC,
            thresholdTempC: thresholdC,
            recoveryTempC: recoveryC,
            previousSelection: activeSelection
        )
        return .engageFullBlast(overrideState)
    }
}
