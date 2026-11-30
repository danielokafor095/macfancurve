import Foundation

/// Fully interactive in-memory `FanControlService` implementation requiring neither root nor SMC access.
/// Supports 0-fan, 1-fan, 2-fan, and 3+-fan Apple Silicon topologies.
public actor MockFanControlService: FanControlService {
    public nonisolated let presetStore: PresetStore
    public nonisolated let preferencesStore: PreferencesStore
    public nonisolated let initialSnapshot: MacFanCurveSnapshot

    private let broadcaster: AsyncSnapshotBroadcaster
    private var profile: HardwareProfile
    private var currentState: MacFanCurveSnapshot
    private var curveController: ThermalCurveController
    private var monitorTask: Task<Void, Never>?
    private var simulationEnabled: Bool
    private var historyBucketRevision: UInt64 = 1

    public init(
        scenario: MockPreviewScenario = .normal,
        directoryURL: URL? = nil,
        hardwareProfile: HardwareProfile? = nil,
        enableLiveJitter: Bool = false
    ) {
        let resolvedProfile = hardwareProfile ?? scenario.defaultHardwareProfile
        let storageDir = directoryURL ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("macfancurve-mock-\(UUID().uuidString)", isDirectory: true)
        let presets = PresetStore(directoryURL: storageDir, hardwareProfile: resolvedProfile)
        let prefs = PreferencesStore(directoryURL: storageDir)

        self.presetStore = presets
        self.preferencesStore = prefs
        self.profile = resolvedProfile
        self.simulationEnabled = enableLiveJitter

        let initialState = Self.buildInitialState(for: scenario, profile: resolvedProfile, presets: presets.presets)
        self.initialSnapshot = initialState.snapshot
        self.currentState = initialState.snapshot
        self.curveController = initialState.controller
        self.broadcaster = AsyncSnapshotBroadcaster(initial: initialState.snapshot)
    }

    public var currentSnapshot: MacFanCurveSnapshot {
        currentState
    }

    public var hardwareProfile: HardwareProfile {
        profile
    }

    public nonisolated func snapshotStream() -> AsyncStream<MacFanCurveSnapshot> {
        broadcaster.makeStream()
    }

    public func setScenario(_ scenario: MockPreviewScenario) {
        switch scenario {
        case .fanless, .singleFan, .tripleFan:
            profile = scenario.defaultHardwareProfile
            presetStore.updateHardwareProfile(profile)
            try? presetStore.resetToDefaults(hardwareProfile: profile)
        case .normal, .auto, .readonly, .thermalWarning, .conflict, .fullBlast, .error:
            break
        }
        let nextState = Self.buildInitialState(for: scenario, profile: profile, presets: presetStore.presets)
        curveController = nextState.controller
        historyBucketRevision &+= 1
        let stamped = MacFanCurveSnapshot(
            telemetry: nextState.snapshot.telemetry,
            thermalHistory: nextState.snapshot.thermalHistory,
            thermalHistoryBucketRevision: historyBucketRevision,
            helperStatus: nextState.snapshot.helperStatus,
            activeSelection: nextState.snapshot.activeSelection,
            activeCurveStatus: nextState.snapshot.activeCurveStatus,
            thermalOverride: nextState.snapshot.thermalOverride,
            conflicts: nextState.snapshot.conflicts,
            lastError: nextState.snapshot.lastError,
            isApplyingCommand: nextState.snapshot.isApplyingCommand,
            lastUpdated: nextState.snapshot.lastUpdated
        )
        publish(stamped)
    }

    public func simulateHelperInstall() {
        let next = MacFanCurveSnapshot(
            telemetry: currentState.telemetry,
            thermalHistorySnapshot: currentState.thermalHistorySnapshot,
            helperStatus: .connected(version: MacFanCurveIdentifiers.helperVersion),
            activeSelection: currentState.activeSelection,
            activeCurveStatus: currentState.activeCurveStatus,
            thermalOverride: currentState.thermalOverride,
            conflicts: currentState.conflicts,
            lastError: nil,
            isApplyingCommand: false,
            lastUpdated: Date()
        )
        publish(next)
    }

    public func simulateHelperUninstall() {
        curveController.reset()
        let next = MacFanCurveSnapshot(
            telemetry: currentState.telemetry,
            thermalHistorySnapshot: currentState.thermalHistorySnapshot,
            helperStatus: .notInstalled,
            activeSelection: .preset(FanPreset.autoPresetID),
            activeCurveStatus: nil,
            thermalOverride: nil,
            conflicts: currentState.conflicts,
            lastError: nil,
            isApplyingCommand: false,
            lastUpdated: Date()
        )
        publish(next)
    }

    public func startMonitoring() async {
        guard simulationEnabled, monitorTask == nil else { return }
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                await self?.tickSimulation()
            }
        }
    }

    public func stopMonitoring() async {
        monitorTask?.cancel()
        monitorTask = nil
    }

    public func refreshNow() async {
        tickSimulation()
    }

    public func applyPreset(_ preset: FanPreset) async throws {
        if !profile.hasFans {
            if preset.mode == .auto {
                curveController.reset()
                applySimulatedFans(
                    mode: .auto,
                    targets: nil,
                    selection: .preset(FanPreset.autoPresetID),
                    activeCurveStatus: nil,
                    clearOverride: true
                )
                return
            }
            throw FanControlError.noFansAvailable
        }
        try requireHelperControl()
        switch preset.mode {
        case .auto:
            curveController.reset()
            applySimulatedFans(
                mode: .auto,
                targets: nil,
                selection: .preset(preset.id),
                activeCurveStatus: nil,
                clearOverride: true
            )
        case .fullBlast:
            curveController.reset()
            let targets = Dictionary(uniqueKeysWithValues: profile.fanRanges.map { ($0.index, $0.maxRPM) })
            applySimulatedFans(
                mode: .manual,
                targets: targets,
                selection: .preset(preset.id),
                activeCurveStatus: nil,
                clearOverride: true
            )
        case .custom(let spec):
            curveController.reset()
            let resolved = spec.resolvedPerFanTargets(for: profile.fanRanges)
            applySimulatedFans(
                mode: .manual,
                targets: resolved,
                selection: .preset(preset.id),
                activeCurveStatus: nil,
                clearOverride: true
            )
        case .curve(let spec):
            let thermal = currentState.telemetry?.thermal ?? Self.makeThermal(soc: 58, cpu: 60, gpu: 47, battery: 31, ssd: 33)
            var nextController = ThermalCurveController()
            let decision = nextController.evaluate(
                spec: spec,
                thermal: thermal,
                ranges: profile.fanRanges,
                isInitialApply: true
            )
            curveController = nextController
            switch decision.action {
            case .setAuto:
                applySimulatedFans(
                    mode: .auto,
                    targets: nil,
                    selection: .preset(preset.id),
                    activeCurveStatus: decision.runtimeStatus,
                    clearOverride: true
                )
            case .setManual(let targets):
                applySimulatedFans(
                    mode: .manual,
                    targets: targets,
                    selection: .preset(preset.id),
                    activeCurveStatus: decision.runtimeStatus,
                    clearOverride: true
                )
            case .hold:
                applySimulatedFans(
                    mode: .manual,
                    targets: decision.runtimeStatus.targetRPMByFan,
                    selection: .preset(preset.id),
                    activeCurveStatus: decision.runtimeStatus,
                    clearOverride: true
                )
            }
        }
        _ = try? preferencesStore.update {
            $0.lastActivePresetID = preset.id
            $0.lastAdHocTarget = nil
        }
    }

    public func applyPreset(id: UUID) async throws {
        guard let preset = presetStore.preset(id: id) else {
            throw FanControlError.presetNotFound(id)
        }
        try await applyPreset(preset)
    }

    public func applyCustomTarget(_ target: FanTargetSpec) async throws {
        guard profile.hasFans else {
            throw FanControlError.noFansAvailable
        }
        try requireHelperControl()
        curveController.reset()
        let clamped = target.clamped(to: profile)
        let resolved = clamped.resolvedPerFanTargets(for: profile.fanRanges)
        applySimulatedFans(
            mode: .manual,
            targets: resolved,
            selection: .adHoc(clamped),
            activeCurveStatus: nil,
            clearOverride: true
        )
        _ = try? preferencesStore.update {
            $0.lastActivePresetID = nil
            $0.lastAdHocTarget = clamped
        }
    }

    public func restoreAuto() async throws {
        if !profile.hasFans {
            curveController.reset()
            applySimulatedFans(
                mode: .auto,
                targets: nil,
                selection: .preset(FanPreset.autoPresetID),
                activeCurveStatus: nil,
                clearOverride: true
            )
            return
        }
        try requireHelperControl()
        curveController.reset()
        applySimulatedFans(
            mode: .auto,
            targets: nil,
            selection: .preset(FanPreset.autoPresetID),
            activeCurveStatus: nil,
            clearOverride: true
        )
        _ = try? preferencesStore.update {
            $0.lastActivePresetID = FanPreset.autoPresetID
            $0.lastAdHocTarget = nil
        }
    }

    public func applyFullBlast() async throws {
        guard profile.hasFans else {
            throw FanControlError.noFansAvailable
        }
        try requireHelperControl()
        curveController.reset()
        let targets = Dictionary(uniqueKeysWithValues: profile.fanRanges.map { ($0.index, $0.maxRPM) })
        applySimulatedFans(
            mode: .manual,
            targets: targets,
            selection: .preset(FanPreset.fullBlastPresetID),
            activeCurveStatus: nil,
            clearOverride: true
        )
        _ = try? preferencesStore.update {
            $0.lastActivePresetID = FanPreset.fullBlastPresetID
            $0.lastAdHocTarget = nil
        }
    }

    public func dismissThermalOverrideAndRestoreAuto() async throws {
        try await restoreAuto()
    }

    public func recheckHelperConnection() async {
        publish(currentState)
    }

    public func updatePreferences(_ preferences: AppPreferences) async throws {
        try Task.checkCancellation()
        let sanitized = preferences.validated()
        _ = try preferencesStore.update { current in
            let preservedPresetID = current.lastActivePresetID
            let preservedAdHocTarget = current.lastAdHocTarget
            current = sanitized
            current.lastActivePresetID = preservedPresetID
            current.lastAdHocTarget = preservedAdHocTarget
        }
    }

    public nonisolated func handleAppWillTerminateSynchronously() {
        // No hardware writes in mock mode.
    }

    // MARK: - Internal Helpers

    private func requireHelperControl() throws {
        switch currentState.helperStatus {
        case .connected, .needsUpdate:
            return
        case .notInstalled:
            throw FanControlError.helperNotInstalled
        case .disconnected(let reason):
            throw FanControlError.helperUnavailable(reason)
        case .permissionDenied(let reason):
            throw FanControlError.permissionDenied(reason)
        }
    }

    private func applySimulatedFans(
        mode: FanControlMode,
        targets: [Int: Int]?,
        selection: ActiveFanSelection,
        activeCurveStatus: ActiveCurveRuntimeStatus?,
        clearOverride: Bool
    ) {
        let now = Date()
        let fanCount = profile.fanCount
        let fans: [FanInfo] = profile.fanRanges.map { range in
            let rpm = mode == .auto ? range.minRPM : (targets?[range.index] ?? range.minRPM)
            return FanInfo(
                index: range.index,
                name: nil,
                rawLabel: range.rawLabel,
                actualRPM: rpm,
                minRPM: range.minRPM,
                maxRPM: range.maxRPM,
                targetRPM: rpm,
                mode: mode,
                fanCount: fanCount
            )
        }

        let thermal = currentState.telemetry?.thermal ?? Self.makeThermal(soc: 58, cpu: 60, gpu: 47, battery: 31, ssd: 33)
        let telemetry = Self.makeProfileTelemetry(
            profile: profile,
            timestamp: now,
            fans: fans,
            thermal: thermal,
            forceTestEnabled: profile.hasFans ? (mode == .manual) : nil
        )

        publish(
            MacFanCurveSnapshot(
                telemetry: telemetry,
                thermalHistorySnapshot: currentState.thermalHistorySnapshot,
                helperStatus: currentState.helperStatus,
                activeSelection: selection,
                activeCurveStatus: activeCurveStatus,
                thermalOverride: clearOverride ? nil : currentState.thermalOverride,
                conflicts: currentState.conflicts,
                lastError: nil,
                isApplyingCommand: false,
                lastUpdated: now
            )
        )
    }

    private func tickSimulation() {
        guard let telemetry = currentState.telemetry else { return }
        let now = Date()
        let fanCount = telemetry.fans.count

        var nextCurveStatus: ActiveCurveRuntimeStatus?
        var forcedMode: FanControlMode?
        var forcedTargets: [Int: Int]?

        if profile.hasFans,
           currentState.thermalOverride == nil,
           currentState.helperStatus.canControlFans,
           case .preset(let presetID) = currentState.activeSelection,
           case .curve(let spec) = presetStore.preset(id: presetID)?.mode
        {
            let decision = curveController.evaluate(
                spec: spec,
                thermal: telemetry.thermal,
                ranges: profile.fanRanges,
                isInitialApply: false
            )
            nextCurveStatus = decision.runtimeStatus
            switch decision.action {
            case .setAuto:
                forcedMode = .auto
                forcedTargets = nil
            case .setManual(let targets):
                forcedMode = .manual
                forcedTargets = targets
            case .hold:
                break
            }
        } else {
            curveController.reset()
        }

        let relocalizedThermal = Self.relocalizeThermal(telemetry.thermal)
        let jitteredFans = telemetry.fans.map { fan in
            let nextMode = forcedMode ?? fan.mode
            let nextTarget: Int
            if let forcedMode {
                nextTarget = forcedMode == .auto ? fan.minRPM : (forcedTargets?[fan.index] ?? fan.targetRPM)
            } else {
                nextTarget = fan.targetRPM
            }
            let delta = Int.random(in: -18...18)
            let actual = max(0, min(fan.maxRPM, nextTarget + delta))
            return FanInfo(
                index: fan.index,
                name: nil,
                rawLabel: fan.rawLabel,
                actualRPM: actual,
                minRPM: fan.minRPM,
                maxRPM: fan.maxRPM,
                targetRPM: nextTarget,
                mode: nextMode,
                fanCount: fanCount
            )
        }
        let nextTelemetry = Self.makeProfileTelemetry(
            profile: HardwareProfile(
                modelIdentifier: telemetry.hardwareModel,
                chipDisplayName: telemetry.chipDisplayName,
                cpuCoreTopologyLabel: telemetry.cpuCoreTopologyLabel ?? profile.cpuCoreTopologyLabel,
                cpuPerformanceCoreCount: telemetry.cpuPerformanceCoreCount ?? profile.cpuPerformanceCoreCount,
                cpuEfficiencyCoreCount: telemetry.cpuEfficiencyCoreCount ?? profile.cpuEfficiencyCoreCount,
                cpuTotalCoreCount: telemetry.cpuTotalCoreCount ?? profile.cpuTotalCoreCount,
                gpuCoreCount: telemetry.gpuCoreCount ?? profile.gpuCoreCount,
                gpuModelName: telemetry.gpuModelName ?? profile.gpuModelName,
                ssdModelName: telemetry.ssdModelName ?? profile.ssdModelName,
                ssdCapacityBytes: telemetry.ssdCapacityBytes ?? profile.ssdCapacityBytes,
                fanRanges: jitteredFans.map(\.hardwareRange)
            ),
            timestamp: now,
            fans: jitteredFans,
            thermal: relocalizedThermal,
            forceTestEnabled: forcedMode.map { $0 == .manual } ?? telemetry.forceTestEnabled
        )
        profile = nextTelemetry.hardwareProfile
        let nextHistory = Self.appendingThermalTick(
            groups: nextTelemetry.thermal.sensorGroups,
            to: currentState.thermalHistory,
            at: now
        )
        if nextHistory != currentState.thermalHistory {
            historyBucketRevision &+= 1
        }
        publish(
            MacFanCurveSnapshot(
                telemetry: nextTelemetry,
                thermalHistory: nextHistory,
                thermalHistoryBucketRevision: historyBucketRevision,
                helperStatus: currentState.helperStatus,
                activeSelection: currentState.activeSelection,
                activeCurveStatus: nextCurveStatus,
                thermalOverride: currentState.thermalOverride,
                conflicts: currentState.conflicts,
                lastError: currentState.lastError,
                isApplyingCommand: false,
                lastUpdated: now
            )
        )
    }

    private func publish(_ snapshot: MacFanCurveSnapshot) {
        currentState = snapshot
        broadcaster.publish(snapshot)
    }
}
