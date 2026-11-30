import Foundation

/// Hardware command decision emitted by `ThermalCurveController` on each evaluation tick.
public enum ThermalCurveAction: Sendable, Equatable {
    case setManual([Int: Int])
    case setAuto
    case hold
}

/// Complete decision + observable runtime status returned by `ThermalCurveController.evaluate`.
public struct ThermalCurveDecision: Sendable, Equatable {
    public let action: ThermalCurveAction
    public let runtimeStatus: ActiveCurveRuntimeStatus

    public init(action: ThermalCurveAction, runtimeStatus: ActiveCurveRuntimeStatus) {
        self.action = action
        self.runtimeStatus = runtimeStatus
    }
}

/// Pure, deterministic dynamic BIOS PWM thermal curve controller with:
/// - Asymmetric EMA temperature smoothing (`alphaRise = 0.50`, `alphaFall = 0.25`)
/// - Low-temperature System Auto handoff hysteresis (`allowAutoStopBelowMinTemp`)
/// - Deadband anti-hunting (`>= 60 RPM` or `>= 2%` of span, plus immediate boundary writes)
public struct ThermalCurveController: Sendable, Equatable {
    public static let defaultAlphaRise: Double = 0.50
    public static let defaultAlphaFall: Double = 0.25
    public static let defaultRPMDeadband: Int = 60
    public static let defaultSpanDeadbandFraction: Double = 0.02

    public let alphaRise: Double
    public let alphaFall: Double
    public let rpmDeadband: Int
    public let spanDeadbandFraction: Double

    public private(set) var smoothedTemperatureC: Double?
    public private(set) var isAutoStopped: Bool = false
    public private(set) var lastAppliedTargets: [Int: Int]?
    private var hasEvaluatedOnce: Bool = false

    public init(
        alphaRise: Double = defaultAlphaRise,
        alphaFall: Double = defaultAlphaFall,
        rpmDeadband: Int = defaultRPMDeadband,
        spanDeadbandFraction: Double = defaultSpanDeadbandFraction
    ) {
        self.alphaRise = min(max(alphaRise, 0.05), 1.0)
        self.alphaFall = min(max(alphaFall, 0.05), 1.0)
        self.rpmDeadband = max(0, rpmDeadband)
        self.spanDeadbandFraction = min(max(spanDeadbandFraction, 0.0), 1.0)
    }

    /// Clears smoothing history, auto-stop state, and deadband baseline.
    public mutating func reset() {
        smoothedTemperatureC = nil
        isAutoStopped = false
        lastAppliedTargets = nil
        hasEvaluatedOnce = false
    }

    /// Evaluates the curve against live thermal telemetry and hardware fan envelopes.
    public mutating func evaluate(
        spec: FanCurveSpec,
        thermal: ThermalSnapshot?,
        ranges: [FanHardwareRange],
        isInitialApply: Bool = false
    ) -> ThermalCurveDecision {
        let curve = spec.normalized()
        if isInitialApply { reset() }

        let rawTemp = thermal.flatMap { curve.sensorSource.temperature(from: $0) }
        guard !ranges.isEmpty else {
            return makeDecision(.hold, source: curve.sensorSource, raw: rawTemp, smoothed: smoothedTemperatureC, percent: 0, targets: [:], autoStopped: false)
        }

        let effectiveInitial = isInitialApply || !hasEvaluatedOnce
        guard let rawTemp else {
            if effectiveInitial {
                hasEvaluatedOnce = true
                isAutoStopped = false
                let fallbackPercent = curve.points.first?.speedPercent ?? 0.0
                let targets = curve.targetRPMs(forSpeedPercent: fallbackPercent, ranges: ranges)
                lastAppliedTargets = targets
                return makeDecision(.setManual(targets), source: curve.sensorSource, raw: nil, smoothed: nil, percent: fallbackPercent, targets: targets, autoStopped: false)
            }
            let heldSpeed = isAutoStopped ? 0.0 : curve.evaluateSpeedPercent(at: smoothedTemperatureC ?? curve.points[0].temperatureC)
            let heldTargets = isAutoStopped ? [:] : (lastAppliedTargets ?? curve.targetRPMs(forSpeedPercent: heldSpeed, ranges: ranges))
            return makeDecision(.hold, source: curve.sensorSource, raw: nil, smoothed: smoothedTemperatureC, percent: heldSpeed, targets: heldTargets, autoStopped: isAutoStopped)
        }

        // 1. Asymmetric EMA temperature smoothing
        let smoothed: Double
        if effectiveInitial || smoothedTemperatureC == nil {
            smoothed = rawTemp
        } else {
            let previous = smoothedTemperatureC!
            let alpha = rawTemp >= previous ? alphaRise : alphaFall
            smoothed = previous + alpha * (rawTemp - previous)
        }
        smoothedTemperatureC = smoothed
        hasEvaluatedOnce = true

        // 2. Low-temperature Auto-Stop hysteresis
        let firstTemp = curve.points[0].temperatureC
        let hysteresis = curve.hysteresisC
        var transitionedFromAuto = false

        if curve.allowAutoStopBelowMinTemp {
            if effectiveInitial {
                if rawTemp < firstTemp {
                    isAutoStopped = true
                    lastAppliedTargets = nil
                    return makeDecision(.setAuto, source: curve.sensorSource, raw: rawTemp, smoothed: smoothed, percent: 0, targets: [:], autoStopped: true)
                }
                isAutoStopped = false
            } else if isAutoStopped {
                if rawTemp >= firstTemp + hysteresis || smoothed >= firstTemp + hysteresis {
                    isAutoStopped = false
                    transitionedFromAuto = true
                } else {
                    return makeDecision(.hold, source: curve.sensorSource, raw: rawTemp, smoothed: smoothed, percent: 0, targets: [:], autoStopped: true)
                }
            } else if smoothed <= firstTemp - hysteresis {
                isAutoStopped = true
                lastAppliedTargets = nil
                return makeDecision(.setAuto, source: curve.sensorSource, raw: rawTemp, smoothed: smoothed, percent: 0, targets: [:], autoStopped: true)
            }
        } else if isAutoStopped {
            isAutoStopped = false
            transitionedFromAuto = true
        }

        // 3. Manual curve evaluation + deadband anti-hunting
        let speedPercent = curve.evaluateSpeedPercent(at: smoothed)
        let targets = curve.targetRPMs(forSpeedPercent: speedPercent, ranges: ranges)
        let shouldEmitManual = effectiveInitial
            || transitionedFromAuto
            || lastAppliedTargets == nil
            || requiresManualWrite(newTargets: targets, previousTargets: lastAppliedTargets!, ranges: ranges)

        if shouldEmitManual { lastAppliedTargets = targets }

        return makeDecision(
            shouldEmitManual ? .setManual(targets) : .hold,
            source: curve.sensorSource,
            raw: rawTemp,
            smoothed: smoothed,
            percent: speedPercent,
            targets: targets,
            autoStopped: false
        )
    }

    private func makeDecision(
        _ action: ThermalCurveAction,
        source: ThermalCurveSource,
        raw: Double?,
        smoothed: Double?,
        percent: Double,
        targets: [Int: Int],
        autoStopped: Bool
    ) -> ThermalCurveDecision {
        ThermalCurveDecision(
            action: action,
            runtimeStatus: ActiveCurveRuntimeStatus(
                sensorSource: source,
                currentTemperatureC: raw,
                smoothedTemperatureC: smoothed,
                targetSpeedPercent: percent,
                targetRPMByFan: targets,
                isAutoStopped: autoStopped
            )
        )
    }

    private func requiresManualWrite(
        newTargets: [Int: Int],
        previousTargets: [Int: Int],
        ranges: [FanHardwareRange]
    ) -> Bool {
        for range in ranges {
            guard let nextRPM = newTargets[range.index] else { continue }
            guard let prevRPM = previousTargets[range.index] else { return true }

            let hitMinBoundary = (nextRPM == range.minRPM && prevRPM != range.minRPM)
            let hitMaxBoundary = (nextRPM == range.maxRPM && prevRPM != range.maxRPM)
            if hitMinBoundary || hitMaxBoundary { return true }

            let delta = abs(nextRPM - prevRPM)
            let span = max(0, range.maxRPM - range.minRPM)
            let meetsSpanThreshold = span > 0 && Double(delta) >= Double(span) * spanDeadbandFraction
            if delta >= rpmDeadband || meetsSpanThreshold { return true }
        }
        return false
    }
}
