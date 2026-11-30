import Foundation
import SMCKit

/// Production `FanControlService` combining rootless `AppleSMC` telemetry, privileged `MacFanCurveHelper` IPC writes,
/// `ThermalSafetyWatchdog`, and `ConflictDetector` across Apple Silicon M1–M4+ Macs (0/1/2/3+ fans).
public actor LiveFanControlService: FanControlService {
    public nonisolated let presetStore: PresetStore
    public nonisolated let preferencesStore: PreferencesStore
    public nonisolated let thermalHistoryStore: ThermalHistoryStore
    public nonisolated let initialSnapshot: MacFanCurveSnapshot

    let telemetryProvider: any SMCTelemetryProviding
    let helperClient: any HelperIPCClientProtocol
    let watchdog: ThermalSafetyWatchdog
    let conflictDetector: ConflictDetector
    private let broadcaster: AsyncSnapshotBroadcaster

    var profile: HardwareProfile
    var snapshot: MacFanCurveSnapshot
    var driftTracker = SMCDriftTracker()
    var expectedManualTargets: [Int: Int]?
    var curveController = ThermalCurveController()
    var activeCurveStatus: ActiveCurveRuntimeStatus?
    var monitoringTask: Task<Void, Never>?
    var sleepTask: Task<Void, Never>?
    var sleepToken: UInt64 = 0
    var sleepInterrupted = false
    var isPreferencesWindowVisible = false
    var lastFullThermalReadAt: Date = .distantPast
    var essentialTicksSinceLastFullRead = 0
    var idleAutoPollingIntervalSeconds: TimeInterval = 10.0
    var pendingLaunchSelection: ActiveFanSelection?
    var launchRestoreAttempts = 0
    var isApplyingLaunchRestore = false
    var inFlightControlCommandCount = 0
    var isApplyingControlCommand: Bool { inFlightControlCommandCount > 0 }
    var previousHelperCanControlFans = false
    var userCommandRevision: UInt64 = 0
    var lastHelperCheckAt: Date = .distantPast
    var lastHelperHeartbeatAt: Date = .distantPast
    var cachedRunningConflicts: [CompetingControllerInfo] = []
    var lastConflictScanAt: Date = .distantPast

    static let writeCommandTimeoutSeconds: Double = MacFanCurveIdentifiers.helperWriteCommandTimeoutSeconds
    static let maxLaunchRestoreAttempts = 5
    static let conflictScanIntervalSeconds: TimeInterval = 30.0
    static let helperHeartbeatIntervalSeconds: TimeInterval = 5.0
    static let fullThermalReadCadenceSeconds: TimeInterval = 10.0
    static let essentialTicksPerFullRead = 4
    static let activeSleepTolerance: Duration = .milliseconds(300)
    static let idleSleepTolerance: Duration = .seconds(1)
    static let windowOpenHelperProbeThrottleSeconds: TimeInterval = 30.0

    public init(
        telemetryProvider: any SMCTelemetryProviding = LiveSMCProvider(),
        helperClient: any HelperIPCClientProtocol = UnixSocketHelperClient(),
        presetStore: PresetStore? = nil,
        preferencesStore: PreferencesStore? = nil,
        thermalHistoryStore: ThermalHistoryStore? = nil,
        storageDirectoryURL: URL = MacFanCurveIdentifiers.defaultApplicationSupportURL,
        watchdog: ThermalSafetyWatchdog = ThermalSafetyWatchdog(),
        conflictDetector: ConflictDetector = ConflictDetector()
    ) {
        self.telemetryProvider = telemetryProvider
        self.helperClient = helperClient
        self.watchdog = watchdog
        self.conflictDetector = conflictDetector

        let chipInfo = telemetryProvider.chipInfo()
        let initialNow = Date()
        let resolvedStorageDir = presetStore?.directoryURL ?? preferencesStore?.directoryURL ?? storageDirectoryURL
        let resolvedHistoryStore = thermalHistoryStore ?? ThermalHistoryStore(
            fileURL: resolvedStorageDir.appendingPathComponent(ThermalHistoryStore.defaultFileName),
            now: initialNow
        )
        self.thermalHistoryStore = resolvedHistoryStore

        let initialTelemetry: TelemetrySnapshot?
        let initialHistory: ThermalHistorySnapshot
        let probedProfile: HardwareProfile
        let initialError: String?
        let initialFullReadAt: Date
        let fallbackFanlessProfile = {
            HardwareProfile.fanless(
                modelIdentifier: telemetryProvider.hardwareModelIdentifier(),
                chipDisplayName: chipInfo.chipDisplayName,
                cpuCoreTopologyLabel: chipInfo.cpuCoreTopologyLabel,
                cpuPerformanceCoreCount: chipInfo.cpuPerformanceCoreCount,
                cpuEfficiencyCoreCount: chipInfo.cpuEfficiencyCoreCount,
                cpuTotalCoreCount: chipInfo.cpuTotalCoreCount,
                gpuCoreCount: chipInfo.gpuCoreCount,
                gpuModelName: chipInfo.gpuModelName,
                ssdModelName: chipInfo.ssdModelName,
                ssdCapacityBytes: chipInfo.ssdCapacityBytes
            )
        }

        if !chipInfo.isSupportedAppleSilicon {
            initialTelemetry = nil
            initialHistory = resolvedHistoryStore.historySnapshot(now: initialNow)
            probedProfile = fallbackFanlessProfile()
            initialError = chipInfo.unsupportedReason ?? MacFanCurveL10n.string("error.unsupported_apple_silicon")
            initialFullReadAt = .distantPast
        } else if let raw = try? telemetryProvider.readSnapshot(mode: .full) {
            let built = Self.makeTelemetrySnapshot(from: raw, chipInfo: chipInfo, timestamp: initialNow)
            initialTelemetry = built
            probedProfile = built.hardwareProfile
            initialError = nil
            initialHistory = resolvedHistoryStore.recordAndHistorySnapshot(
                groups: built.thermal.sensorGroups,
                at: built.timestamp,
                reuseCachedSnapshotIfBucketUnchanged: false
            )
            initialFullReadAt = initialNow
        } else {
            initialTelemetry = nil
            initialHistory = resolvedHistoryStore.historySnapshot(now: initialNow)
            probedProfile = fallbackFanlessProfile()
            initialError = nil
            initialFullReadAt = .distantPast
        }

        // Probe real hardware profile BEFORE first-run preset seeding so starter presets match actual fan bounds
        // (and 0-fan MacBook Air Macs stay cleanly in monitor-only Auto mode without bogus presets).
        let resolvedPresetStore = presetStore ?? PresetStore(
            directoryURL: storageDirectoryURL,
            hardwareProfile: probedProfile
        )
        if initialTelemetry != nil {
            resolvedPresetStore.updateHardwareProfile(probedProfile)
        }
        let resolvedPreferencesStore = preferencesStore ?? PreferencesStore(directoryURL: storageDirectoryURL)

        let initialProfile = resolvedPresetStore.hardwareProfile
        self.presetStore = resolvedPresetStore
        self.preferencesStore = resolvedPreferencesStore
        self.profile = initialProfile
        self.lastFullThermalReadAt = initialFullReadAt
        self.pendingLaunchSelection = (chipInfo.isSupportedAppleSilicon && initialProfile.hasFans)
            ? Self.resolvePendingLaunchSelection(
                preferences: resolvedPreferencesStore.preferences,
                presetStore: resolvedPresetStore
            )
            : nil

        let initialHelperStatus: HelperConnectionStatus
        if !chipInfo.isSupportedAppleSilicon || !initialProfile.hasFans {
            initialHelperStatus = .notInstalled
        } else {
            initialHelperStatus = helperClient.isHelperInstalledOnDisk()
                ? .disconnected(reason: MacFanCurveL10n.string("helper.status.connecting"))
                : .notInstalled
        }

        let initial = MacFanCurveSnapshot(
            telemetry: initialTelemetry,
            thermalHistorySnapshot: initialHistory,
            helperStatus: initialHelperStatus,
            activeSelection: .preset(FanPreset.autoPresetID),
            lastError: initialError,
            lastUpdated: initialNow
        )
        self.initialSnapshot = initial
        self.snapshot = initial
        self.broadcaster = AsyncSnapshotBroadcaster(initial: initial)
    }

    public var currentSnapshot: MacFanCurveSnapshot {
        snapshot
    }

    public var hardwareProfile: HardwareProfile {
        profile
    }

    public nonisolated func snapshotStream() -> AsyncStream<MacFanCurveSnapshot> {
        broadcaster.makeStream()
    }

    /// Performs a lightweight helper-only connectivity/version probe without re-reading SMC temperature sensors,
    /// scanning running processes, or triggering pending launch strategy restoration.
    public func recheckHelperConnection() async {
        let chipInfo = telemetryProvider.chipInfo()
        guard chipInfo.isSupportedAppleSilicon, profile.hasFans else {
            return
        }

        let now = Date()
        let sentHeartbeat = expectedManualTargets != nil
        lastHelperCheckAt = now
        let nextStatus = await probeHelperStatus()
        let canControlFans = nextStatus.canControlFans
        if sentHeartbeat && canControlFans {
            lastHelperHeartbeatAt = now
        }
        if canControlFans && !previousHelperCanControlFans {
            launchRestoreAttempts = 0
        }
        previousHelperCanControlFans = canControlFans

        guard nextStatus != snapshot.helperStatus else {
            return
        }

        publish(
            MacFanCurveSnapshot(
                telemetry: snapshot.telemetry,
                thermalHistorySnapshot: snapshot.thermalHistorySnapshot,
                helperStatus: nextStatus,
                activeSelection: snapshot.activeSelection,
                activeCurveStatus: activeCurveStatus,
                thermalOverride: snapshot.thermalOverride,
                conflicts: snapshot.conflicts,
                lastError: snapshot.lastError,
                isApplyingCommand: snapshot.isApplyingCommand,
                lastUpdated: now
            )
        )
    }

    public func updatePreferences(_ preferences: AppPreferences) async throws {
        try Task.checkCancellation()
        let sanitized = preferences.validated()
        let updated = try preferencesStore.update { current in
            let preservedPresetID = current.lastActivePresetID
            let preservedAdHocTarget = current.lastAdHocTarget
            current = sanitized
            current.lastActivePresetID = preservedPresetID
            current.lastAdHocTarget = preservedAdHocTarget
        }
        if !updated.restoreLastPresetOnLaunch {
            pendingLaunchSelection = nil
            launchRestoreAttempts = 0
        }
        // If user toggled restoreAutoOnQuit while in manual control, refresh lease policy on the helper immediately.
        if !isApplyingControlCommand, profile.hasFans, expectedManualTargets != nil, snapshot.helperStatus.canControlFans,
           (try? await helperClient.send(.heartbeat(failsafeLeaseSeconds: currentFailsafeLeaseSeconds()))) != nil
        {
            let heartbeatNow = Date()
            lastHelperHeartbeatAt = heartbeatNow
            lastHelperCheckAt = heartbeatNow
        }
        wakePollLoop()
        await pollOnce(forceHelperCheck: false)
    }

    public func applyPreset(_ preset: FanPreset) async throws {
        cancelPendingLaunchRestore()
        try await applySelection(.preset(preset.id), mode: preset.mode, clearOverride: true, persistPreference: true)
    }

    public func applyPreset(id: UUID) async throws {
        guard let preset = presetStore.preset(id: id) else {
            throw FanControlError.presetNotFound(id)
        }
        try await applyPreset(preset)
    }

    public func applyCustomTarget(_ target: FanTargetSpec) async throws {
        cancelPendingLaunchRestore()
        guard profile.hasFans else {
            throw FanControlError.noFansAvailable
        }
        let clamped = target.clamped(to: profile)
        try await applySelection(.adHoc(clamped), mode: .custom(clamped), clearOverride: true, persistPreference: true)
    }

    public func restoreAuto() async throws {
        cancelPendingLaunchRestore()
        try await applySelection(.preset(FanPreset.autoPresetID), mode: .auto, clearOverride: true, persistPreference: true)
    }

    public func applyFullBlast() async throws {
        cancelPendingLaunchRestore()
        try await applySelection(.preset(FanPreset.fullBlastPresetID), mode: .fullBlast, clearOverride: true, persistPreference: true)
    }

    public func dismissThermalOverrideAndRestoreAuto() async throws {
        try await restoreAuto()
    }

    /// Synchronous thermal-history flush and best-effort Auto restore invoked during `applicationWillTerminate(_:)`.
    public nonisolated func handleAppWillTerminateSynchronously() {
        thermalHistoryStore.flushSynchronously()
        guard telemetryProvider.chipInfo().isSupportedAppleSilicon else { return }
        guard presetStore.hardwareProfile.hasFans else { return }
        guard preferencesStore.preferences.restoreAutoOnQuit else { return }
        guard helperClient.isHelperInstalledOnDisk() else { return }
        _ = try? helperClient.sendSynchronously(.setAuto, timeoutSeconds: 1.5)
    }

    // MARK: - Command Execution

    func applySelection(
        _ selection: ActiveFanSelection,
        mode: FanPresetMode,
        clearOverride: Bool,
        persistPreference: Bool,
        expectedUserCommandRevision: UInt64? = nil
    ) async throws {
        let chipInfo = telemetryProvider.chipInfo()
        guard chipInfo.isSupportedAppleSilicon else {
            throw FanControlError.unsupportedHardware(
                chipInfo.unsupportedReason ?? MacFanCurveL10n.string("error.unsupported_apple_silicon")
            )
        }

        if !profile.hasFans {
            if mode == .auto {
                expectedManualTargets = nil
                curveController.reset()
                activeCurveStatus = nil
                publish(
                    MacFanCurveSnapshot(
                        telemetry: snapshot.telemetry,
                        thermalHistorySnapshot: snapshot.thermalHistorySnapshot,
                        helperStatus: .notInstalled,
                        activeSelection: .preset(FanPreset.autoPresetID),
                        activeCurveStatus: nil,
                        thermalOverride: nil,
                        conflicts: [],
                        lastError: nil,
                        isApplyingCommand: false,
                        lastUpdated: Date()
                    )
                )
                return
            }
            throw FanControlError.noFansAvailable
        }

        inFlightControlCommandCount += 1
        defer { inFlightControlCommandCount = max(0, inFlightControlCommandCount - 1) }

        publish(
            MacFanCurveSnapshot(
                telemetry: snapshot.telemetry,
                thermalHistorySnapshot: snapshot.thermalHistorySnapshot,
                helperStatus: snapshot.helperStatus,
                activeSelection: snapshot.activeSelection,
                activeCurveStatus: activeCurveStatus,
                thermalOverride: snapshot.thermalOverride,
                conflicts: snapshot.conflicts,
                lastError: nil,
                isApplyingCommand: true,
                lastUpdated: Date()
            )
        )

        do {
            let leaseSeconds = currentFailsafeLeaseSeconds()
            let response: HelperResponse
            let nextTargets: [Int: Int]?
            var nextCurveController: ThermalCurveController?
            var nextCurveStatus: ActiveCurveRuntimeStatus?
            switch mode {
            case .auto:
                response = try await helperClient.send(.setAuto, timeoutSeconds: Self.writeCommandTimeoutSeconds)
                nextTargets = nil
            case .fullBlast:
                response = try await helperClient.send(
                    .setFullBlast(failsafeLeaseSeconds: leaseSeconds),
                    timeoutSeconds: Self.writeCommandTimeoutSeconds
                )
                nextTargets = Dictionary(uniqueKeysWithValues: profile.fanRanges.map { ($0.index, $0.maxRPM) })
            case .custom(let spec):
                let clamped = spec.clamped(to: profile)
                response = try await helperClient.send(
                    .setTarget(spec: clamped, failsafeLeaseSeconds: leaseSeconds),
                    timeoutSeconds: Self.writeCommandTimeoutSeconds
                )
                nextTargets = clamped.resolvedPerFanTargets(for: profile.fanRanges)
            case .curve(let spec):
                let appliedCurve = try await executeCurveApply(spec, leaseSeconds: leaseSeconds)
                response = appliedCurve.response
                nextTargets = appliedCurve.targets
                nextCurveController = appliedCurve.controller
                nextCurveStatus = appliedCurve.status
            }

            if let expectedRevision = expectedUserCommandRevision, expectedRevision != userCommandRevision {
                return
            }

            expectedManualTargets = nextTargets
            driftTracker.reset()
            if let nextCurveController {
                curveController = nextCurveController
                activeCurveStatus = nextCurveStatus
            } else {
                curveController.reset()
                activeCurveStatus = nil
            }

            let appliedFans: [FanInfo]?
            let appliedManualActive: Bool?
            if case .applied(let applied) = response.payload {
                if let clamped = applied.clampedTargets, applied.manualControlActive {
                    expectedManualTargets = clamped
                } else if !applied.manualControlActive {
                    expectedManualTargets = nil
                }
                appliedFans = applied.fans.isEmpty ? nil : applied.fans
                appliedManualActive = applied.manualControlActive
            } else {
                appliedFans = nil
                appliedManualActive = nil
            }

            if persistPreference {
                _ = try? preferencesStore.update { prefs in
                    switch selection {
                    case .preset(let id):
                        prefs.lastActivePresetID = id
                        prefs.lastAdHocTarget = nil
                    case .adHoc(let spec):
                        prefs.lastActivePresetID = nil
                        prefs.lastAdHocTarget = spec
                    }
                }
            }

            let now = Date()
            lastHelperCheckAt = now
            if expectedManualTargets != nil { lastHelperHeartbeatAt = now }
            let postApply = resolvePostApplyTelemetry(
                appliedFans: appliedFans,
                appliedManualActive: appliedManualActive,
                now: now
            )
            let nextHelperStatus: HelperConnectionStatus = {
                if case .needsUpdate = snapshot.helperStatus {
                    return snapshot.helperStatus
                }
                return .connected(version: MacFanCurveIdentifiers.helperVersion)
            }()
            let hasOtherInFlightCommand = inFlightControlCommandCount > 1
            publish(
                MacFanCurveSnapshot(
                    telemetry: postApply.telemetry,
                    thermalHistorySnapshot: postApply.history,
                    helperStatus: nextHelperStatus,
                    activeSelection: selection,
                    activeCurveStatus: activeCurveStatus,
                    thermalOverride: clearOverride ? nil : snapshot.thermalOverride,
                    conflicts: snapshot.conflicts,
                    lastError: nil,
                    isApplyingCommand: hasOtherInFlightCommand,
                    lastUpdated: now
                )
            )
            wakePollLoop()
        } catch {
            if let expectedRevision = expectedUserCommandRevision, expectedRevision != userCommandRevision {
                return
            }
            let now = Date()
            let diagnosed = diagnoseApplyFailure(error, now: now)
            let mappedStatus = mapErrorToHelperStatus(diagnosed.error) ?? snapshot.helperStatus
            let hasOtherInFlightCommand = inFlightControlCommandCount > 1
            publish(
                MacFanCurveSnapshot(
                    telemetry: snapshot.telemetry,
                    thermalHistorySnapshot: snapshot.thermalHistorySnapshot,
                    helperStatus: mappedStatus,
                    activeSelection: snapshot.activeSelection,
                    activeCurveStatus: activeCurveStatus,
                    thermalOverride: snapshot.thermalOverride,
                    conflicts: diagnosed.conflicts,
                    lastError: diagnosed.error.localizedDescription,
                    isApplyingCommand: hasOtherInFlightCommand,
                    lastUpdated: now
                )
            )
            throw diagnosed.error
        }
    }

    func publish(_ next: MacFanCurveSnapshot) {
        snapshot = next
        broadcaster.publish(next)
    }
}
