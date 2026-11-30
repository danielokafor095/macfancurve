import Foundation
import SMCKit

/// Computed polling cadence and timer-coalescing tolerance for `LiveFanControlService`.
struct AdaptivePollingSchedule: Sendable, Equatable {
    let intervalSeconds: Double
    let tolerance: Duration
    let isIdleAutoMode: Bool
}

extension LiveFanControlService {
    // MARK: - Monitoring Lifecycle, Window Visibility & History Flush

    public func startMonitoring() async {
        guard monitoringTask == nil else { return }

        await pollOnce(forceHelperCheck: true, forcedReadMode: .full)

        monitoringTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let wokeEarly = await self.sleepForNextPollTick()
                if Task.isCancelled { break }
                if wokeEarly { continue }
                await self.pollOnce(forceHelperCheck: false)
            }
        }
    }

    public func stopMonitoring() async {
        sleepInterrupted = false
        sleepTask?.cancel()
        sleepTask = nil
        monitoringTask?.cancel()
        monitoringTask = nil
    }

    public func refreshNow() async {
        wakePollLoop()
        await pollOnce(forceHelperCheck: true, forcedReadMode: .full)
    }

    public func setPreferencesWindowVisible(_ visible: Bool) async {
        let wasVisible = isPreferencesWindowVisible
        isPreferencesWindowVisible = visible
        guard visible != wasVisible else { return }

        wakePollLoop()
        if visible {
            let now = Date()
            let shouldProbe = shouldProbeHelperOnWindowOpen(now: now)
            await pollOnce(forceHelperCheck: shouldProbe, now: now, forcedReadMode: .full)
        }
    }

    public func flushHistoryNow() async {
        thermalHistoryStore.flushNow()
    }

    // MARK: - Adaptive Polling Policy & Interruptible Coalesced Sleep

    /// Eligible for low-frequency 10s idle Auto polling only when the Preferences window is closed,
    /// menu bar is `.iconOnly`, no thermal safety override or pending launch restore is active,
    /// and the active mode is System Auto (or the Mac is fanless).
    func isEligibleForIdleAutoPolling() -> Bool {
        guard !isPreferencesWindowVisible else { return false }
        guard snapshot.thermalOverride == nil else { return false }
        guard pendingLaunchSelection == nil else { return false }
        guard preferencesStore.preferences.menuBarDisplayMode == .iconOnly else { return false }
        let activeMode = resolveMode(for: snapshot.activeSelection)
        return !profile.hasFans || activeMode == .auto
    }

    func currentPollingSchedule() -> AdaptivePollingSchedule {
        let prefs = preferencesStore.preferences
        if isEligibleForIdleAutoPolling() {
            return AdaptivePollingSchedule(
                intervalSeconds: max(prefs.pollingIntervalSeconds, idleAutoPollingIntervalSeconds),
                tolerance: Self.idleSleepTolerance,
                isIdleAutoMode: true
            )
        }
        return AdaptivePollingSchedule(
            intervalSeconds: prefs.pollingIntervalSeconds,
            tolerance: Self.activeSleepTolerance,
            isIdleAutoMode: false
        )
    }

    func resolvedThermalReadMode(now: Date, forcedReadMode: SMCThermalReadMode?) -> SMCThermalReadMode {
        if let forcedReadMode {
            return forcedReadMode
        }
        if isPreferencesWindowVisible || isEligibleForIdleAutoPolling() {
            return .full
        }
        let elapsed = now.timeIntervalSince(lastFullThermalReadAt)
        let dueForPeriodicFull = lastFullThermalReadAt == .distantPast
            || essentialTicksSinceLastFullRead >= Self.essentialTicksPerFullRead
            || elapsed >= Self.fullThermalReadCadenceSeconds
            || elapsed < 0
        if dueForPeriodicFull {
            return .full
        }
        let extraKinds = requiredEssentialAdditionalThermalKinds(for: resolveMode(for: snapshot.activeSelection))
        return .essential(additionalKinds: extraKinds)
    }

    func recordCompletedThermalRead(mode: SMCThermalReadMode, at now: Date) {
        switch mode {
        case .full:
            lastFullThermalReadAt = now
            essentialTicksSinceLastFullRead = 0
        case .essential:
            essentialTicksSinceLastFullRead += 1
        }
    }

    func requiredEssentialAdditionalThermalKinds(for activeMode: FanPresetMode?) -> Set<SMCTemperatureReading.Kind> {
        guard case .curve(let spec) = activeMode else { return [] }
        switch spec.sensorSource {
        case .cpuAverage, .gpuAverage, .cpuOrGpuMax, .hottestCore:
            return []
        case .storageAverage:
            return [.storage]
        case .batteryAverage:
            return [.battery]
        case .ambientAverage:
            return [.ambient]
        }
    }

    func shouldProbeHelperOnWindowOpen(now: Date) -> Bool {
        guard profile.hasFans else { return false }
        if !snapshot.helperStatus.canControlFans {
            return true
        }
        if lastHelperCheckAt == .distantPast {
            return true
        }
        let elapsed = now.timeIntervalSince(lastHelperCheckAt)
        return elapsed >= Self.windowOpenHelperProbeThrottleSeconds || elapsed < 0
    }

    func sleepForNextPollTick() async -> Bool {
        let schedule = currentPollingSchedule()
        sleepToken &+= 1
        let myToken = sleepToken
        sleepInterrupted = false

        let waiter = Task<Void, Never> {
            _ = try? await Task.sleep(for: .seconds(schedule.intervalSeconds), tolerance: schedule.tolerance)
        }
        sleepTask = waiter

        await withTaskCancellationHandler {
            await waiter.value
        } onCancel: {
            waiter.cancel()
        }

        if sleepToken == myToken {
            sleepTask = nil
        }
        let wasInterrupted = sleepInterrupted
        sleepInterrupted = false
        return wasInterrupted
    }

    func wakePollLoop() {
        guard sleepTask != nil else { return }
        sleepInterrupted = true
        sleepTask?.cancel()
        sleepTask = nil
    }

    static func relocalizeFans(_ fans: [FanInfo]) -> [FanInfo] {
        let count = fans.count
        return fans.map {
            FanInfo(
                index: $0.index, name: nil, rawLabel: $0.rawLabel,
                actualRPM: $0.actualRPM, minRPM: $0.minRPM, maxRPM: $0.maxRPM,
                targetRPM: $0.targetRPM, mode: $0.mode, fanCount: count
            )
        }
    }

    func mapErrorToHelperStatus(_ error: Error) -> HelperConnectionStatus? {
        guard let fanError = error as? FanControlError else { return nil }
        switch fanError {
        case .helperNotInstalled:
            return .notInstalled
        case .permissionDenied(let detail):
            return .permissionDenied(reason: detail)
        case .helperUnavailable(let detail):
            return helperClient.isHelperInstalledOnDisk() ? .disconnected(reason: detail) : .notInstalled
        case .timeout:
            return .disconnected(reason: MacFanCurveL10n.string("helper.status.timeout"))
        default:
            return nil
        }
    }
}
