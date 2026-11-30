import Foundation

extension MockFanControlService {
    /// Generates a deterministic 24-hour diurnal trend (121 points, 12-minute spacing) per detected sensor group,
    /// smoothly finishing at each group's exact live `averageCelsius`.
    static func makeThermalHistory(
        for thermal: ThermalSnapshot,
        scenario: MockPreviewScenario,
        endingAt now: Date
    ) -> [SensorCategory: [ThermalHistoryPoint]] {
        let groups = thermal.sensorGroups
        guard !groups.isEmpty else { return [:] }

        let totalWindow: TimeInterval = ThermalHistoryStore.defaultRetentionWindow
        let stepCount = 120 // 121 points spanning [now - 24h, now], 12-minute step (< 15m sleep-gap threshold)
        let isThermalSurge = (scenario == .thermalWarning || scenario == .fullBlast)

        var history: [SensorCategory: [ThermalHistoryPoint]] = [:]
        history.reserveCapacity(groups.count)

        for group in groups {
            let liveTemp = group.averageCelsius
            let (amplitude, phase, surgeDrop) = historyCurveProfile(for: group.category, isSurge: isThermalSurge)

            func wave(_ progress: Double) -> Double {
                0.55 * sin(2.0 * .pi * progress - 1.05 + phase)
                    + 0.30 * sin(4.0 * .pi * progress + 0.55 + phase * 1.2)
                    + 0.15 * cos(6.0 * .pi * progress - 0.35)
            }

            let endWave = wave(1.0)
            var points: [ThermalHistoryPoint] = []
            points.reserveCapacity(stepCount + 1)

            for idx in 0...stepCount {
                let progress = Double(idx) / Double(stepCount)
                let timestamp = now.addingTimeInterval(-totalWindow * (1.0 - progress))
                if idx == stepCount {
                    points.append(ThermalHistoryPoint(timestamp: now, celsius: liveTemp))
                    continue
                }
                let diurnalOffset = (wave(progress) - endWave) * amplitude
                let surgeOffset = surgeDrop > 0 ? -(1.0 - pow(progress, 4.0)) * surgeDrop : 0.0
                let raw = liveTemp + diurnalOffset + surgeOffset
                let clamped = min(max(raw, max(20.0, liveTemp - amplitude * 2.2 - surgeDrop)), min(105.0, max(liveTemp, liveTemp + amplitude * 1.4)))
                points.append(ThermalHistoryPoint(timestamp: timestamp, celsius: clamped))
            }

            history[group.category] = points
        }
        return history
    }

    static func appendingThermalTick(
        groups: [ThermalSensorGroup],
        to existing: [SensorCategory: [ThermalHistoryPoint]],
        at now: Date
    ) -> [SensorCategory: [ThermalHistoryPoint]] {
        let cutoff = now.addingTimeInterval(-ThermalHistoryStore.defaultRetentionWindow)
        var updated = existing
        for group in groups where !group.sensors.isEmpty {
            var points = (updated[group.category] ?? []).filter { $0.timestamp >= cutoff }
            let nextPoint = ThermalHistoryPoint(timestamp: now, celsius: group.averageCelsius)
            if let last = points.last, last.timestamp == now {
                points[points.count - 1] = nextPoint
            } else {
                points.append(nextPoint)
            }
            updated[group.category] = points
        }
        return updated
    }

    private static func historyCurveProfile(
        for category: SensorCategory,
        isSurge: Bool
    ) -> (amplitude: Double, phase: Double, surgeDrop: Double) {
        switch category {
        case .cpu:
            return (amplitude: 9.5, phase: 0.0, surgeDrop: isSurge ? 24.0 : 0.0)
        case .gpu:
            return (amplitude: 7.5, phase: 0.45, surgeDrop: isSurge ? 18.0 : 0.0)
        case .soc:
            return (amplitude: 8.0, phase: 0.15, surgeDrop: isSurge ? 21.0 : 0.0)
        case .storage:
            return (amplitude: 3.8, phase: 0.9, surgeDrop: isSurge ? 5.0 : 0.0)
        case .battery:
            return (amplitude: 2.2, phase: 1.4, surgeDrop: isSurge ? 3.5 : 0.0)
        case .ambient:
            return (amplitude: 1.9, phase: 1.85, surgeDrop: isSurge ? 2.5 : 0.0)
        case .other:
            return (amplitude: 3.0, phase: 0.7, surgeDrop: isSurge ? 4.0 : 0.0)
        }
    }
}
