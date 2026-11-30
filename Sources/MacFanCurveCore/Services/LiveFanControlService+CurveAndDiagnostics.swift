import Foundation
import SMCKit

extension LiveFanControlService {
    // MARK: - Dynamic Thermal Curve Execution

    func executeCurveApply(
        _ spec: FanCurveSpec,
        leaseSeconds: Double?
    ) async throws -> (
        response: HelperResponse,
        targets: [Int: Int]?,
        controller: ThermalCurveController,
        status: ActiveCurveRuntimeStatus
    ) {
        let evalTelemetry = snapshot.telemetry ?? readLiveTelemetryOrPrevious()
        var nextController = ThermalCurveController()
        let decision = nextController.evaluate(
            spec: spec,
            thermal: evalTelemetry?.thermal,
            ranges: profile.fanRanges,
            isInitialApply: true
        )

        let response: HelperResponse
        let nextTargets: [Int: Int]?
        switch decision.action {
        case .setAuto:
            response = try await helperClient.send(.setAuto, timeoutSeconds: Self.writeCommandTimeoutSeconds)
            nextTargets = nil
        case .setManual(let targets):
            let targetSpec = FanTargetSpec.perFan(targets).clamped(to: profile)
            response = try await helperClient.send(
                .setTarget(spec: targetSpec, failsafeLeaseSeconds: leaseSeconds),
                timeoutSeconds: Self.writeCommandTimeoutSeconds
            )
            nextTargets = targetSpec.resolvedPerFanTargets(for: profile.fanRanges)
        case .hold:
            response = try await helperClient.send(.setAuto, timeoutSeconds: Self.writeCommandTimeoutSeconds)
            nextTargets = nil
        }

        return (response, nextTargets, nextController, decision.runtimeStatus)
    }

    func evaluateActiveCurveStep(
        spec: FanCurveSpec,
        telemetry: TelemetrySnapshot,
        now: Date
    ) async -> (telemetry: TelemetrySnapshot, error: String?, superseded: Bool) {
        let revisionBeforeStep = userCommandRevision
        var candidateController = curveController
        let decision = candidateController.evaluate(
            spec: spec,
            thermal: telemetry.thermal,
            ranges: profile.fanRanges,
            isInitialApply: false
        )

        switch decision.action {
        case .hold:
            curveController = candidateController
            activeCurveStatus = decision.runtimeStatus
            return (telemetry, nil, false)

        case .setAuto:
            do {
                let response = try await helperClient.send(.setAuto, timeoutSeconds: Self.writeCommandTimeoutSeconds)
                guard userCommandRevision == revisionBeforeStep, !isApplyingControlCommand else {
                    return (telemetry, nil, true)
                }
                lastHelperCheckAt = now
                curveController = candidateController
                expectedManualTargets = nil
                driftTracker.reset()
                activeCurveStatus = decision.runtimeStatus
                return (mergeAppliedFans(from: response, into: telemetry, now: now), nil, false)
            } catch {
                guard userCommandRevision == revisionBeforeStep, !isApplyingControlCommand else {
                    return (telemetry, nil, true)
                }
                return (telemetry, error.localizedDescription, false)
            }

        case .setManual(let targets):
            do {
                let targetSpec = FanTargetSpec.perFan(targets).clamped(to: profile)
                let response = try await helperClient.send(
                    .setTarget(spec: targetSpec, failsafeLeaseSeconds: currentFailsafeLeaseSeconds()),
                    timeoutSeconds: Self.writeCommandTimeoutSeconds
                )
                guard userCommandRevision == revisionBeforeStep, !isApplyingControlCommand else {
                    return (telemetry, nil, true)
                }
                lastHelperHeartbeatAt = now
                lastHelperCheckAt = now
                curveController = candidateController
                if case .applied(let applied) = response.payload, let clamped = applied.clampedTargets {
                    expectedManualTargets = clamped
                } else {
                    expectedManualTargets = targetSpec.resolvedPerFanTargets(for: profile.fanRanges)
                }
                driftTracker.reset()
                activeCurveStatus = decision.runtimeStatus
                return (mergeAppliedFans(from: response, into: telemetry, now: now), nil, false)
            } catch {
                guard userCommandRevision == revisionBeforeStep, !isApplyingControlCommand else {
                    return (telemetry, nil, true)
                }
                return (telemetry, error.localizedDescription, false)
            }
        }
    }

    private func mergeAppliedFans(
        from response: HelperResponse,
        into telemetry: TelemetrySnapshot,
        now: Date
    ) -> TelemetrySnapshot {
        guard case .applied(let applied) = response.payload, !applied.fans.isEmpty else {
            return telemetry
        }
        return TelemetrySnapshot(
            timestamp: now,
            hardwareModel: telemetry.hardwareModel,
            chipDisplayName: telemetry.chipDisplayName,
            cpuCoreTopologyLabel: telemetry.cpuCoreTopologyLabel,
            gpuCoreCount: telemetry.gpuCoreCount,
            gpuModelName: telemetry.gpuModelName,
            ssdModelName: telemetry.ssdModelName,
            ssdCapacityBytes: telemetry.ssdCapacityBytes,
            fans: Self.relocalizeFans(applied.fans),
            thermal: telemetry.thermal,
            forceTestEnabled: applied.manualControlActive
        )
    }

    // MARK: - Post-Apply Telemetry & SMC 0x82 Conflict Diagnostics

    func resolvePostApplyTelemetry(
        appliedFans: [FanInfo]?,
        appliedManualActive: Bool?,
        now: Date
    ) -> (telemetry: TelemetrySnapshot?, history: ThermalHistorySnapshot) {
        if let existing = snapshot.telemetry, let freshFans = appliedFans {
            let refreshedTelemetry = TelemetrySnapshot(
                timestamp: now,
                hardwareModel: existing.hardwareModel,
                chipDisplayName: existing.chipDisplayName,
                cpuCoreTopologyLabel: existing.cpuCoreTopologyLabel,
                gpuCoreCount: existing.gpuCoreCount,
                gpuModelName: existing.gpuModelName,
                ssdModelName: existing.ssdModelName,
                ssdCapacityBytes: existing.ssdCapacityBytes,
                fans: Self.relocalizeFans(freshFans),
                thermal: existing.thermal,
                forceTestEnabled: appliedManualActive ?? existing.forceTestEnabled
            )
            let refreshedHistory = isPreferencesWindowVisible
                ? thermalHistoryStore.historySnapshot(now: now)
                : snapshot.thermalHistorySnapshot
            return (refreshedTelemetry, refreshedHistory)
        }

        let fresh = readLiveTelemetryOrPrevious(mode: .full)
        let refreshedHistory: ThermalHistorySnapshot
        if let fresh, fresh.timestamp != snapshot.telemetry?.timestamp {
            refreshedHistory = thermalHistoryStore.recordAndHistorySnapshot(
                groups: fresh.thermal.sensorGroups,
                at: fresh.timestamp,
                reuseCachedSnapshotIfBucketUnchanged: !isPreferencesWindowVisible
            )
        } else {
            refreshedHistory = isPreferencesWindowVisible
                ? thermalHistoryStore.historySnapshot(now: now)
                : snapshot.thermalHistorySnapshot
        }
        return (fresh, refreshedHistory)
    }

    /// Detects whether an apply failure originated from SMC `0x82` (`kSMCKeyNotWritable`, decimal `130`).
    static func isSMCNotWritableError(_ error: Error) -> Bool {
        if case SMCError.smcResultFailed(_, let code) = error {
            return code == 0x82
        }
        if case FanControlError.smcWriteFailed(let detail) = error {
            return containsNotWritableMarker(detail)
        }
        return false
    }

    private static func containsNotWritableMarker(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("result=130")
            || lower.contains("0x82")
            || lower.contains("ksmckeynotwritable")
            || lower.contains("ksmcnotwritable")
    }

    /// On SMC `0x82`, bypasses the 30s `ConflictDetector` cache to immediately scan running fan controllers,
    /// refreshes `cachedRunningConflicts`, and enriches the thrown/displayed localized error naming active conflicts.
    func diagnoseApplyFailure(
        _ error: Error,
        now: Date = Date()
    ) -> (error: Error, conflicts: [CompetingControllerInfo]) {
        guard Self.isSMCNotWritableError(error) else {
            return (error, snapshot.conflicts)
        }

        let freshRunning = conflictDetector.detectRunningControllers()
        cachedRunningConflicts = freshRunning
        lastConflictScanAt = now

        let existingDrift = snapshot.conflicts.filter {
            if case .smcStateDrift = $0.source { return true }
            return false
        }
        let updatedConflicts = freshRunning + existingDrift

        var seenNames = Set<String>()
        let runningNames = freshRunning.compactMap { info -> String? in
            guard seenNames.insert(info.displayName).inserted else { return nil }
            return info.displayName
        }

        guard !runningNames.isEmpty else {
            return (error, updatedConflicts)
        }

        let separator = MacFanCurveL10n.string("error.smc_write_conflict_separator", fallback: ", ")
        let namesJoined = runningNames.joined(separator: separator)
        let baseDetail: String = {
            if case FanControlError.smcWriteFailed(let detail) = error {
                return detail
            }
            return error.localizedDescription
        }()
        let enrichedDetail = MacFanCurveL10n.format(
            "error.smc_write_blocked_by_conflict",
            fallback: "Detected competing fan controller still running: %@. Quit it (and its background helper) and try again. (%@)",
            namesJoined,
            baseDetail
        )
        return (FanControlError.smcWriteFailed(enrichedDetail), updatedConflicts)
    }
}
