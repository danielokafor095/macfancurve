import AppKit
import MacFanCurveCore
import Foundation
import Observation

/// Sidebar selection target inside the two-column Preferences window.
enum PreferencesDestination: Hashable, Sendable {
    case preset(UUID)
    case thermalMonitor
    case general
}

/// Main `@MainActor @Observable` state coordinator for MacFanCurve's native menu bar and Preferences window.
/// Splits low-frequency structural/configuration state (tracked here with equality guards) from
/// high-frequency (`2s`) live telemetry (`liveTelemetry`) so 2s sensor polls never invalidate static
/// sidebar rows, General Settings, Built-in/Custom headers, pickers, or curve node controls.
@MainActor
@Observable
final class MacFanCurveViewModel {
    // MARK: - Dependencies & Isolated Live Telemetry

    let service: any FanControlService
    let isDemoMode: Bool
    let helperInstaller = HelperInstaller()
    let launchAtLoginManager: LaunchAtLoginManager
    let liveTelemetry: MacFanCurveLiveTelemetry

    // MARK: - Low-Frequency Observable Configuration & Structural State

    var activeSelection: ActiveFanSelection
    var helperStatus: HelperConnectionStatus
    var thermalOverride: ThermalOverrideState?
    var isThermalOverrideActive: Bool
    var conflicts: [CompetingControllerInfo]
    var lastError: String?

    var presets: [FanPreset]
    var preferences: AppPreferences
    var hardwareProfile: HardwareProfile
    var launchAtLoginState: LaunchAtLoginState

    var selectedDestination: PreferencesDestination? {
        didSet {
            guard selectedDestination != oldValue else { return }
            if let draftID = activeCustomDraft?.presetID,
               selectedDestination != .preset(draftID)
            {
                draftEditHistory.clear(for: draftID)
                activeCustomDraft = nil
                pendingDraftUndoBaseline = nil
            }
            if selectedDestination == .general {
                refreshLaunchAtLoginState()
            }
            onDraftStateChanged?()
        }
    }
    var expandedThermalCategories: Set<SensorCategory> = [.cpu]
    var presetEditHistory = PresetEditHistory()
    var activeCustomDraft: CustomPresetDraft?
    var draftEditHistory = CustomPresetDraftHistory()
    var pendingDraftUndoBaseline: CustomPresetDraft?
    var draftUndoRevision: Int = 0
    var isApplyingCommand = false
    var isWaitingForSystemHandoff = false
    var isPreferencesWindowActivelyVisible = false
    var transientError: String?
    var languageRevision: Int = 0

    /// Non-observed latest snapshot for AppKit menu/status-bar consumers and tests without
    /// subscribing SwiftUI views to 2s telemetry ticks. Setting `snapshot` syncs both
    /// low-frequency equality-guarded fields and `liveTelemetry`.
    @ObservationIgnored private var _snapshot: MacFanCurveSnapshot
    var snapshot: MacFanCurveSnapshot {
        get { _snapshot }
        set { syncSnapshotState(newValue) }
    }

    @ObservationIgnored private(set) var isPreferencesWindowVisible = false
    @ObservationIgnored private(set) var launchAtLoginRefreshCount = 0
    @ObservationIgnored var handoffFeedbackDelay: Duration = .milliseconds(1_500)
    @ObservationIgnored var applyingCommandDepth: Int = 0
    @ObservationIgnored nonisolated(unsafe) var appDidBecomeActiveObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) var workspaceWillSleepObserver: NSObjectProtocol?

    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored var activeSyncTask: Task<Void, Never>?
    @ObservationIgnored var preferencesSyncTask: Task<Void, Never>?
    @ObservationIgnored var languageSyncTask: Task<Void, Never>?
    @ObservationIgnored var handoffFeedbackTask: Task<Void, Never>?

    @ObservationIgnored var onStatusBarNeedsRefresh: (() -> Void)?
    @ObservationIgnored var onOpenPreferences: ((PreferencesDestination?) -> Void)?
    @ObservationIgnored var onPresentErrorAlert: ((String) -> Void)?
    @ObservationIgnored var onLanguageDidChange: (() -> Void)?
    @ObservationIgnored var onDraftStateChanged: (() -> Void)?
    @ObservationIgnored var onConfirmUnsavedNavigation: ((_ presetName: String, _ onSave: @escaping @MainActor () -> Void, _ onDiscard: @escaping @MainActor () -> Void) -> Void)?

    var resolvedLocale: Locale {
        preferences.languagePreference.resolvedLocale
    }

    // MARK: - Init

    init(
        service: any FanControlService,
        initialSnapshot: MacFanCurveSnapshot? = nil,
        initialHardwareProfile: HardwareProfile? = nil,
        isDemoMode: Bool = false
    ) {
        self.service = service
        self.isDemoMode = isDemoMode
        self.launchAtLoginManager = LaunchAtLoginManager(isDemoMode: isDemoMode)
        let loadedPresets = service.presetStore.presets
        let loadedPreferences = service.preferencesStore.preferences
        let resolvedProfile = initialHardwareProfile
            ?? initialSnapshot?.telemetry?.hardwareProfile
            ?? service.presetStore.hardwareProfile
        self.presets = loadedPresets
        self.preferences = loadedPreferences
        if !isDemoMode {
            MacFanCurveL10n.overrideLanguage = loadedPreferences.languagePreference.overrideLanguageCode
        }
        self.hardwareProfile = resolvedProfile
        let resolvedSnapshot = initialSnapshot ?? MacFanCurveSnapshot(
            telemetry: nil,
            helperStatus: .notInstalled,
            activeSelection: .preset(FanPreset.autoPresetID)
        )
        self._snapshot = resolvedSnapshot
        self.liveTelemetry = MacFanCurveLiveTelemetry(snapshot: resolvedSnapshot)
        self.activeSelection = resolvedSnapshot.activeSelection
        self.helperStatus = resolvedSnapshot.helperStatus
        self.thermalOverride = resolvedSnapshot.thermalOverride
        self.isThermalOverrideActive = resolvedSnapshot.thermalOverride != nil
        self.conflicts = resolvedSnapshot.conflicts
        self.lastError = resolvedSnapshot.lastError
        self.launchAtLoginState = launchAtLoginManager.currentState

        if !resolvedProfile.hasFans {
            self.selectedDestination = .thermalMonitor
        } else if let explicitID = initialSnapshot?.activePresetID,
                  explicitID != FanPreset.autoPresetID,
                  loadedPresets.contains(where: { $0.id == explicitID })
        {
            self.selectedDestination = .preset(explicitID)
        } else if let rememberedID = loadedPreferences.lastActivePresetID,
                  loadedPresets.contains(where: { $0.id == rememberedID })
        {
            self.selectedDestination = .preset(rememberedID)
        } else if let activeID = resolvedSnapshot.activePresetID,
                  loadedPresets.contains(where: { $0.id == activeID })
        {
            self.selectedDestination = .preset(activeID)
        } else {
            self.selectedDestination = .preset(FanPreset.autoPresetID)
        }
        registerAppLifecycleObservers()
    }

    deinit {
        if let observer = appDidBecomeActiveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = workspaceWillSleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    func setPreferencesWindowVisible(_ visible: Bool) {
        guard isPreferencesWindowVisible != visible else { return }
        isPreferencesWindowVisible = visible
        Task { [service] in
            await service.setPreferencesWindowVisible(visible)
        }
    }

    func setPreferencesWindowActivelyVisible(_ activelyVisible: Bool) {
        guard isPreferencesWindowActivelyVisible != activelyVisible else { return }
        isPreferencesWindowActivelyVisible = activelyVisible
    }

    func refreshLaunchAtLoginState() {
        launchAtLoginRefreshCount += 1
        let next = launchAtLoginManager.currentState
        if next != launchAtLoginState {
            launchAtLoginState = next
        }
    }

    // MARK: - Lifecycle

    func start() {
        guard streamTask == nil else { return }

        let stream = service.snapshotStream()
        streamTask = Task { [weak self] in
            guard let self else { return }
            let initial = await self.service.currentSnapshot
            let profile = await self.service.hardwareProfile
            self.applyIncomingSnapshot(initial, profile: profile)

            // Start monitoring concurrently while consuming the snapshot stream so early `.connected`
            // updates arrive immediately even if initial launch strategy restoration takes several seconds.
            let monitorTask = Task { [service = self.service] in
                await service.startMonitoring()
            }
            defer { monitorTask.cancel() }

            for await next in stream {
                if Task.isCancelled { break }
                let updatedProfile = next.telemetry?.hardwareProfile ?? self.hardwareProfile
                self.applyIncomingSnapshot(next, profile: updatedProfile)
            }
        }
    }

    func stop() {
        if let observer = appDidBecomeActiveObserver {
            NotificationCenter.default.removeObserver(observer)
            appDidBecomeActiveObserver = nil
        }
        if let observer = workspaceWillSleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            workspaceWillSleepObserver = nil
        }
        activeSyncTask?.cancel()
        activeSyncTask = nil
        preferencesSyncTask?.cancel()
        preferencesSyncTask = nil
        languageSyncTask?.cancel()
        languageSyncTask = nil
        handoffFeedbackTask?.cancel()
        handoffFeedbackTask = nil
        applyingCommandDepth = 0
        if isWaitingForSystemHandoff {
            isWaitingForSystemHandoff = false
        }
        if isApplyingCommand {
            isApplyingCommand = false
        }
        if isPreferencesWindowActivelyVisible {
            isPreferencesWindowActivelyVisible = false
        }
        streamTask?.cancel()
        streamTask = nil
        Task { [service] in
            await service.stopMonitoring()
        }
    }

    func handleWillTerminate() {
        service.handleAppWillTerminateSynchronously()
    }

    func syncSnapshotState(_ next: MacFanCurveSnapshot) {
        _snapshot = next
        if activeSelection != next.activeSelection {
            activeSelection = next.activeSelection
        }
        if helperStatus != next.helperStatus {
            helperStatus = next.helperStatus
        }
        if thermalOverride != next.thermalOverride {
            thermalOverride = next.thermalOverride
        }
        let nextOverrideActive = next.thermalOverride != nil
        if isThermalOverrideActive != nextOverrideActive {
            isThermalOverrideActive = nextOverrideActive
        }
        if conflicts != next.conflicts {
            conflicts = next.conflicts
        }
        if lastError != next.lastError {
            lastError = next.lastError
        }
        liveTelemetry.update(from: next)
    }

    // MARK: - Derived Hardware, Selection & Non-Observed Telemetry Helpers

    var activePresetID: UUID? {
        activeSelection.presetID
    }

    var hasFans: Bool {
        hardwareProfile.hasFans
    }

    var fanCount: Int {
        hardwareProfile.fanCount
    }

    var hasMultipleFans: Bool {
        hardwareProfile.hasMultipleFans
    }

    var chipDisplayName: String {
        MacFanCurveFormat.formattedChipName(hardwareProfile.chipDisplayName)
    }

    var chipDisplayWithCoreTopology: String {
        MacFanCurveFormat.chipNameWithCoreTopology(profile: hardwareProfile)
    }

    var gpuDisplayWithCoreCount: String? {
        MacFanCurveFormat.gpuHeaderDetail(profile: hardwareProfile)
    }

    var ssdDisplayWithCapacity: String? {
        MacFanCurveFormat.ssdHeaderDetail(profile: hardwareProfile)
    }

    func thermalCardHeaderDetail(for category: SensorCategory) -> String? {
        switch category {
        case .cpu:
            return chipDisplayWithCoreTopology
        case .gpu:
            return gpuDisplayWithCoreCount
        case .storage:
            return ssdDisplayWithCapacity
        case .battery, .ambient, .soc, .other:
            return nil
        }
    }

    static func mergingStaticHardwareMetadata(incoming: HardwareProfile, existing: HardwareProfile) -> HardwareProfile {
        let topology = incoming.cpuCoreTopologyLabel ?? existing.cpuCoreTopologyLabel
        let cpuPerfCores = incoming.cpuPerformanceCoreCount ?? existing.cpuPerformanceCoreCount
        let cpuEffCores = incoming.cpuEfficiencyCoreCount ?? existing.cpuEfficiencyCoreCount
        let cpuTotalCores = incoming.cpuTotalCoreCount ?? existing.cpuTotalCoreCount
        let gpuCores = incoming.gpuCoreCount ?? existing.gpuCoreCount
        let gpuModel = incoming.gpuModelName ?? existing.gpuModelName
        let ssdModel = incoming.ssdModelName ?? existing.ssdModelName
        let ssdBytes = incoming.ssdCapacityBytes ?? existing.ssdCapacityBytes

        if topology == incoming.cpuCoreTopologyLabel,
           cpuPerfCores == incoming.cpuPerformanceCoreCount,
           cpuEffCores == incoming.cpuEfficiencyCoreCount,
           cpuTotalCores == incoming.cpuTotalCoreCount,
           gpuCores == incoming.gpuCoreCount,
           gpuModel == incoming.gpuModelName,
           ssdModel == incoming.ssdModelName,
           ssdBytes == incoming.ssdCapacityBytes
        {
            return incoming
        }
        return HardwareProfile(
            modelIdentifier: incoming.modelIdentifier,
            chipDisplayName: incoming.chipDisplayName,
            cpuCoreTopologyLabel: topology,
            cpuPerformanceCoreCount: cpuPerfCores,
            cpuEfficiencyCoreCount: cpuEffCores,
            cpuTotalCoreCount: cpuTotalCores,
            gpuCoreCount: gpuCores,
            gpuModelName: gpuModel,
            ssdModelName: ssdModel,
            ssdCapacityBytes: ssdBytes,
            fanRanges: incoming.fanRanges
        )
    }

    /// Non-observed live telemetry readers for AppKit menus, draft seeding, and headless tests.
    /// SwiftUI leaf views requiring reactive 2s updates MUST read `viewModel.liveTelemetry` directly.
    var fans: [FanInfo] {
        _snapshot.telemetry?.fans ?? []
    }

    var thermal: ThermalSnapshot? {
        _snapshot.telemetry?.thermal
    }

    var thermalReferenceDate: Date {
        _snapshot.telemetry?.timestamp ?? _snapshot.lastUpdated
    }

    func thermalHistory(for category: SensorCategory) -> [ThermalHistoryPoint] {
        _snapshot.thermalHistory[category] ?? []
    }

    var autoPreset: FanPreset? {
        presets.first { $0.id == FanPreset.autoPresetID }
    }

    var fullBlastPreset: FanPreset? {
        presets.first { $0.id == FanPreset.fullBlastPresetID }
    }

    var builtInPresets: [FanPreset] {
        guard hasFans else { return [] }
        return [autoPreset, fullBlastPreset].compactMap { $0 }
    }

    var customPresets: [FanPreset] {
        guard hasFans else { return [] }
        return presets.filter { !$0.isBuiltIn }
    }

    var menuOrderedPresets: [FanPreset] {
        guard hasFans else { return [] }
        return [autoPreset].compactMap { $0 } + customPresets + [fullBlastPreset].compactMap { $0 }
    }

    var activePreset: FanPreset? {
        guard hasFans, let id = activePresetID else { return nil }
        return presets.first { $0.id == id }
    }

    func preset(for id: UUID) -> FanPreset? {
        presets.first { $0.id == id }
    }

    var availableMenuBarDisplayModes: [MenuBarDisplayMode] {
        hasFans ? MenuBarDisplayMode.allCases : [.iconOnly, .temperature]
    }

    var effectiveMenuBarDisplayMode: MenuBarDisplayMode {
        let mode = preferences.menuBarDisplayMode
        if hasFans {
            return mode
        }
        return mode == .iconOnly ? .iconOnly : .temperature
    }

    var menuBarTitleText: String? {
        menuBarTitleText(for: effectiveMenuBarDisplayMode)
    }

    func menuBarTitleText(for mode: MenuBarDisplayMode) -> String? {
        let resolvedMode: MenuBarDisplayMode = hasFans ? mode : (mode == .iconOnly ? .iconOnly : .temperature)
        guard resolvedMode != .iconOnly else { return nil }
        guard let telemetry = _snapshot.telemetry else { return "--" }

        let tempStr = MacFanCurveFormat.celsius(telemetry.thermal.primaryTempC, decimals: 0)
        switch resolvedMode {
        case .iconOnly:
            return nil
        case .rpm:
            return MacFanCurveFormat.rpm(telemetry.maxActualRPM)
        case .temperature:
            return tempStr
        case .rpmAndTemperature:
            return "\(MacFanCurveFormat.rpmNumber(telemetry.maxActualRPM)) · \(tempStr)"
        }
    }

    // MARK: - Window Navigation

    var resolvedDefaultDestination: PreferencesDestination {
        guard hasFans else {
            return .thermalMonitor
        }
        if let activeID = activePresetID,
           activeID != FanPreset.autoPresetID,
           presets.contains(where: { $0.id == activeID })
        {
            return .preset(activeID)
        }
        if let rememberedID = preferences.lastActivePresetID,
           presets.contains(where: { $0.id == rememberedID })
        {
            return .preset(rememberedID)
        }
        if let activeID = activePresetID,
           presets.contains(where: { $0.id == activeID })
        {
            return .preset(activeID)
        }
        return .preset(FanPreset.autoPresetID)
    }

    func openPreferences(destination: PreferencesDestination? = nil) {
        if let destination {
            if !hasFans, case .preset = destination {
                selectedDestination = .thermalMonitor
            } else {
                selectedDestination = destination
            }
        } else if selectedDestination == nil {
            selectedDestination = resolvedDefaultDestination
        }
        onOpenPreferences?(selectedDestination)
    }
}
