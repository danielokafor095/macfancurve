import Foundation
import SMCKit

extension LiveFanControlService {
    // MARK: - Polling, Watchdog & Conflict Detection

    func pollOnce(
        forceHelperCheck: Bool,
        now: Date = Date(),
        forcedReadMode: SMCThermalReadMode? = nil
    ) async {
        let prefs = preferencesStore.preferences
        let chipInfo = telemetryProvider.chipInfo()
        let readMode = resolvedThermalReadMode(now: now, forcedReadMode: forcedReadMode)
        let reuseCachedHistory = !isPreferencesWindowVisible && forcedReadMode == nil

        // 1. Rootless SMC telemetry read (tiered `.essential` vs `.full`)
        var telemetry = snapshot.telemetry
        var readError: String?
        let history: ThermalHistorySnapshot
        do {
            let raw = try telemetryProvider.readSnapshot(mode: readMode)
            recordCompletedThermalRead(mode: readMode, at: now)
            let snap = Self.makeTelemetrySnapshot(from: raw, chipInfo: chipInfo, timestamp: now)
            telemetry = snap
            if snap.hardwareProfile != profile {
                profile = snap.hardwareProfile
                presetStore.updateHardwareProfile(profile)
            }
            history = thermalHistoryStore.recordAndHistorySnapshot(
                groups: snap.thermal.sensorGroups,
                at: snap.timestamp,
                reuseCachedSnapshotIfBucketUnchanged: reuseCachedHistory
            )
        } catch {
            readError = error.localizedDescription
            history = reuseCachedHistory
                ? snapshot.thermalHistorySnapshot
                : thermalHistoryStore.historySnapshot(now: telemetry?.timestamp ?? now)
        }

        // Fanless Macs (MacBook Air M1-M4) and unsupported hardware stay cleanly in monitor-only mode.
        guard chipInfo.isSupportedAppleSilicon, profile.hasFans else {
            pendingLaunchSelection = nil
            expectedManualTargets = nil
            curveController.reset()
            activeCurveStatus = nil
            driftTracker.reset()
            publish(
                MacFanCurveSnapshot(
                    telemetry: telemetry,
                    thermalHistorySnapshot: history,
                    helperStatus: .notInstalled,
                    activeSelection: .preset(FanPreset.autoPresetID),
                    activeCurveStatus: nil,
                    thermalOverride: nil,
                    conflicts: [],
                    lastError: readError,
                    isApplyingCommand: false,
                    lastUpdated: now
                )
            )
            return
        }

        // 2. Helper health / throttled manual-mode heartbeat check (>= 5.0s vs 20s failsafe lease).
        // Skip all helper IPC probes/heartbeats while a control command is actively in flight so a 2s tick
        // never races stale writes behind the helper's controlLock.
        var helperStatus = snapshot.helperStatus
        let needsLaunchRestoreProbe = pendingLaunchSelection != nil
            && (!snapshot.helperStatus.canControlFans || launchRestoreAttempts < Self.maxLaunchRestoreAttempts)
        let hbElapsed = now.timeIntervalSince(lastHelperHeartbeatAt)
        let needsManualHeartbeat = expectedManualTargets != nil
            && (lastHelperHeartbeatAt == .distantPast || hbElapsed >= Self.helperHeartbeatIntervalSeconds || hbElapsed < 0)
        let needsInitialProbe = lastHelperCheckAt == .distantPast
        if !isApplyingControlCommand,
           forceHelperCheck || needsManualHeartbeat || needsLaunchRestoreProbe || needsInitialProbe
        {
            let sentHeartbeat = expectedManualTargets != nil
            lastHelperCheckAt = now
            helperStatus = await probeHelperStatus()
            if sentHeartbeat && helperStatus.canControlFans { lastHelperHeartbeatAt = now }
            let canControlFans = helperStatus.canControlFans
            if canControlFans && !previousHelperCanControlFans { launchRestoreAttempts = 0 }
            previousHelperCanControlFans = canControlFans
        }

        // 3. Pending launch strategy restoration (runs before watchdog so restored manual speed is immediately protected)
        if !isApplyingControlCommand,
           pendingLaunchSelection != nil,
           helperStatus.canControlFans,
           !isApplyingLaunchRestore,
           launchRestoreAttempts < Self.maxLaunchRestoreAttempts
        {
            publish(
                MacFanCurveSnapshot(
                    telemetry: telemetry,
                    thermalHistorySnapshot: history,
                    helperStatus: helperStatus,
                    activeSelection: snapshot.activeSelection,
                    activeCurveStatus: activeCurveStatus,
                    thermalOverride: snapshot.thermalOverride,
                    conflicts: snapshot.conflicts,
                    lastError: readError,
                    isApplyingCommand: isApplyingControlCommand,
                    lastUpdated: now
                )
            )
            await attemptPendingLaunchRestoreIfNeeded()
            telemetry = snapshot.telemetry ?? telemetry
            helperStatus = snapshot.helperStatus
            if let restoreError = snapshot.lastError {
                readError = restoreError
            }
        }

        // 4. Competing controller (throttled to 30s unless first poll, manual refresh, or SMC drift) & drift detection
        // Skip manual drift checks while a control command is in flight so transitional SMC states never false-alarm.
        var conflicts: [CompetingControllerInfo] = []
        if prefs.conflictDetectionEnabled {
            let drift: CompetingControllerInfo? = isApplyingControlCommand
                ? nil
                : telemetry.flatMap { driftTracker.evaluate(expectedManualTargets: expectedManualTargets, observedFans: $0.fans) }
            let scanElapsed = now.timeIntervalSince(lastConflictScanAt)
            if !isApplyingControlCommand,
               (forceHelperCheck || drift != nil || lastConflictScanAt == .distantPast || scanElapsed >= Self.conflictScanIntervalSeconds || scanElapsed < 0)
            {
                cachedRunningConflicts = conflictDetector.detectRunningControllers()
                lastConflictScanAt = now
            }
            conflicts.append(contentsOf: cachedRunningConflicts)
            if let drift { conflicts.append(drift) }
        } else {
            driftTracker.reset()
            cachedRunningConflicts = []
            lastConflictScanAt = .distantPast
        }

        // 5. Thermal safety watchdog evaluation (deferred until any in-flight user apply command completes)
        var overrideState = snapshot.thermalOverride
        if !isApplyingControlCommand, let currentTelemetry = telemetry, helperStatus.canControlFans {
            let resolvedMode = resolveMode(for: snapshot.activeSelection)
            let action = watchdog.evaluate(
                thermal: currentTelemetry.thermal,
                preferences: prefs,
                activeSelection: snapshot.activeSelection,
                resolvedActiveMode: resolvedMode,
                currentOverride: overrideState,
                now: now
            )

            switch action {
            case .none:
                break
            case .engageFullBlast(let newOverride):
                inFlightControlCommandCount += 1
                defer { inFlightControlCommandCount = max(0, inFlightControlCommandCount - 1) }
                do {
                    _ = try await helperClient.send(
                        .setFullBlast(failsafeLeaseSeconds: currentFailsafeLeaseSeconds()),
                        timeoutSeconds: Self.writeCommandTimeoutSeconds
                    )
                    lastHelperHeartbeatAt = now; lastHelperCheckAt = now
                    overrideState = newOverride
                    expectedManualTargets = Dictionary(uniqueKeysWithValues: profile.fanRanges.map { ($0.index, $0.maxRPM) })
                    curveController.reset()
                    activeCurveStatus = nil
                    driftTracker.reset()
                } catch {
                    readError = error.localizedDescription
                }
            case .updateOverride(let updatedOverride):
                overrideState = updatedOverride
            case .recover(let previousSelection):
                if let previousMode = resolveMode(for: previousSelection) {
                    do {
                        try await applySelection(previousSelection, mode: previousMode, clearOverride: true, persistPreference: false)
                        return
                    } catch {
                        readError = error.localizedDescription
                    }
                } else {
                    // Previous custom preset was deleted during override; fall back safely to System Auto.
                    do {
                        try await applySelection(.preset(FanPreset.autoPresetID), mode: .auto, clearOverride: true, persistPreference: true)
                        return
                    } catch {
                        readError = error.localizedDescription
                    }
                }
            }
        }

        // 6. Dynamic thermal curve evaluation (runs only when no apply command is in flight and override is inactive)
        let activeSelectionIsCurve: Bool = {
            if case .curve = resolveMode(for: snapshot.activeSelection) { return true }
            return false
        }()
        if !isApplyingControlCommand,
           overrideState == nil,
           helperStatus.canControlFans,
           let currentTelemetry = telemetry,
           case .curve(let curveSpec) = resolveMode(for: snapshot.activeSelection)
        {
            let stepResult = await evaluateActiveCurveStep(spec: curveSpec, telemetry: currentTelemetry, now: now)
            if stepResult.superseded { return }
            telemetry = stepResult.telemetry
            if let curveError = stepResult.error {
                readError = curveError
            }
        } else if isApplyingControlCommand || (overrideState == nil && activeSelectionIsCurve) {
            // Apply command in flight or helper temporarily unavailable; preserve last status without issuing writes.
        } else {
            curveController.reset()
            activeCurveStatus = nil
        }

        publish(
            MacFanCurveSnapshot(
                telemetry: telemetry,
                thermalHistorySnapshot: history,
                helperStatus: helperStatus,
                activeSelection: snapshot.activeSelection,
                activeCurveStatus: activeCurveStatus,
                thermalOverride: overrideState,
                conflicts: conflicts,
                lastError: readError,
                isApplyingCommand: isApplyingControlCommand,
                lastUpdated: now
            )
        )
    }

    // MARK: - Helper Probing & Launch Restoration

    func probeHelperStatus() async -> HelperConnectionStatus {
        let lease = expectedManualTargets != nil ? currentFailsafeLeaseSeconds() : nil
        let command: HelperCommand = expectedManualTargets != nil ? .heartbeat(failsafeLeaseSeconds: lease) : .ping

        do {
            let response = try await helperClient.send(command, timeoutSeconds: 2.0)
            switch response.payload {
            case .pong(let info), .status(let info, _):
                if info.helperVersion != MacFanCurveIdentifiers.helperVersion {
                    return .needsUpdate(
                        installedVersion: info.helperVersion,
                        expectedVersion: MacFanCurveIdentifiers.helperVersion
                    )
                }
                return .connected(version: info.helperVersion)
            case .applied, .none:
                return .connected(version: MacFanCurveIdentifiers.helperVersion)
            }
        } catch {
            return mapErrorToHelperStatus(error) ?? .disconnected(reason: error.localizedDescription)
        }
    }

    func cancelPendingLaunchRestore() {
        pendingLaunchSelection = nil
        launchRestoreAttempts = 0
        userCommandRevision &+= 1
    }

    func attemptPendingLaunchRestoreIfNeeded() async {
        guard !isApplyingLaunchRestore,
              let selection = pendingLaunchSelection,
              snapshot.helperStatus.canControlFans,
              launchRestoreAttempts < Self.maxLaunchRestoreAttempts
        else {
            return
        }

        guard preferencesStore.preferences.restoreLastPresetOnLaunch,
              let mode = resolveMode(for: selection),
              mode != .auto
        else {
            pendingLaunchSelection = nil
            launchRestoreAttempts = 0
            return
        }

        let normalizedSelection: ActiveFanSelection
        let normalizedMode: FanPresetMode
        if case .adHoc(let target) = selection {
            let clamped = target.clamped(to: profile)
            normalizedSelection = .adHoc(clamped)
            normalizedMode = .custom(clamped)
        } else {
            normalizedSelection = selection
            normalizedMode = mode
        }

        let revisionBeforeRestore = userCommandRevision
        isApplyingLaunchRestore = true
        launchRestoreAttempts += 1
        defer { isApplyingLaunchRestore = false }

        do {
            try await applySelection(
                normalizedSelection,
                mode: normalizedMode,
                clearOverride: true,
                persistPreference: false,
                expectedUserCommandRevision: revisionBeforeRestore
            )
            if userCommandRevision == revisionBeforeRestore {
                pendingLaunchSelection = nil
                launchRestoreAttempts = 0
            }
        } catch {
            // Preserve pendingLaunchSelection so subsequent polls retry up to maxLaunchRestoreAttempts,
            // and automatically reset the counter whenever helper transitions back to connected.
        }
    }

    static func resolvePendingLaunchSelection(
        preferences: AppPreferences,
        presetStore: PresetStore
    ) -> ActiveFanSelection? {
        guard preferences.restoreLastPresetOnLaunch else { return nil }
        if let presetID = preferences.lastActivePresetID {
            guard let preset = presetStore.preset(id: presetID), preset.mode != .auto else {
                return nil
            }
            return .preset(preset.id)
        }
        if let adHoc = preferences.lastAdHocTarget {
            return .adHoc(adHoc)
        }
        return nil
    }

    // MARK: - Telemetry & Mapping Helpers

    func resolveMode(for selection: ActiveFanSelection) -> FanPresetMode? {
        switch selection {
        case .adHoc(let target):
            return .custom(target)
        case .preset(let id):
            return presetStore.preset(id: id)?.mode
        }
    }

    func currentFailsafeLeaseSeconds() -> Double? {
        preferencesStore.preferences.restoreAutoOnQuit ? MacFanCurveIdentifiers.defaultFailsafeLeaseSeconds : nil
    }

    func readLiveTelemetryOrPrevious(mode: SMCThermalReadMode = .full) -> TelemetrySnapshot? {
        guard let raw = try? telemetryProvider.readSnapshot(mode: mode) else {
            return snapshot.telemetry
        }
        let now = Date()
        recordCompletedThermalRead(mode: mode, at: now)
        return Self.makeTelemetrySnapshot(from: raw, chipInfo: telemetryProvider.chipInfo(), timestamp: now)
    }

    /// Performs a standalone rootless SMC telemetry read without creating stores, helper sockets, or GUI state.
    public static func readLiveTelemetrySnapshot(
        provider: any SMCTelemetryProviding = LiveSMCProvider()
    ) throws -> TelemetrySnapshot {
        let raw = try provider.readSnapshot()
        return makeTelemetrySnapshot(from: raw, chipInfo: provider.chipInfo(), timestamp: Date())
    }

    static func makeTelemetrySnapshot(
        from raw: SMCHardwareSnapshot,
        chipInfo: AppleSiliconChipInfo,
        timestamp: Date
    ) -> TelemetrySnapshot {
        let fanCount = raw.fans.count
        let fans = raw.fans.map { FanInfo(smcReading: $0, fanCount: fanCount) }
        let sensors = raw.temperatures.map(ThermalSensorReading.init(smcReading:))
        let resolvedChipName = raw.chipDisplayName.isEmpty ? chipInfo.chipDisplayName : raw.chipDisplayName
        return TelemetrySnapshot(
            timestamp: timestamp,
            hardwareModel: raw.hardwareModel,
            chipDisplayName: resolvedChipName,
            cpuCoreTopologyLabel: chipInfo.cpuCoreTopologyLabel,
            cpuPerformanceCoreCount: chipInfo.cpuPerformanceCoreCount,
            cpuEfficiencyCoreCount: chipInfo.cpuEfficiencyCoreCount,
            cpuTotalCoreCount: chipInfo.cpuTotalCoreCount,
            gpuCoreCount: chipInfo.gpuCoreCount,
            gpuModelName: chipInfo.gpuModelName,
            ssdModelName: chipInfo.ssdModelName,
            ssdCapacityBytes: chipInfo.ssdCapacityBytes,
            fans: fans,
            thermal: ThermalSnapshot.from(sensors: sensors),
            forceTestEnabled: raw.forceTestEnabled
        )
    }
}
