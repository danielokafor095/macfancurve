import AppKit
import MacFanCurveCore
import Foundation

extension MacFanCurveViewModel {
    // MARK: - Fan Control Actions (Silent Helper Auto-Install)

    func activatePreset(_ preset: FanPreset, surfaceErrorAlert: Bool = false) {
        guard hasFans else { return }
        activeSyncTask?.cancel()
        Task {
            await activatePresetAsync(preset, surfaceErrorAlert: surfaceErrorAlert)
        }
    }

    func activatePresetAsync(_ preset: FanPreset, surfaceErrorAlert: Bool = false) async {
        guard hasFans else { return }
        let hadError = transientError != nil
        transientError = nil
        if hadError { onStatusBarNeedsRefresh?() }
        beginApplyingCommand()
        defer { endApplyingCommand() }

        do {
            guard try await ensureHelperReadyIfNeeded() else { return }
            try await service.applyPreset(preset)
            let updated = await service.currentSnapshot
            applyIncomingSnapshot(updated, profile: updated.telemetry?.hardwareProfile ?? hardwareProfile)
        } catch {
            let msg = error.localizedDescription
            transientError = msg
            onStatusBarNeedsRefresh?()
            if surfaceErrorAlert { onPresentErrorAlert?(msg) }
        }
    }

    func applyCustomTarget(_ target: FanTargetSpec, surfaceErrorAlert: Bool = false) {
        guard hasFans else { return }
        activeSyncTask?.cancel()
        Task {
            await applyCustomTargetAsync(target, surfaceErrorAlert: surfaceErrorAlert)
        }
    }

    func applyCustomTargetAsync(_ target: FanTargetSpec, surfaceErrorAlert: Bool = false) async {
        guard hasFans else { return }
        let hadError = transientError != nil
        transientError = nil
        if hadError { onStatusBarNeedsRefresh?() }
        beginApplyingCommand()
        defer { endApplyingCommand() }

        do {
            guard try await ensureHelperReadyIfNeeded() else { return }
            try await service.applyCustomTarget(target)
            let updated = await service.currentSnapshot
            applyIncomingSnapshot(updated, profile: updated.telemetry?.hardwareProfile ?? hardwareProfile)
        } catch {
            let msg = error.localizedDescription
            transientError = msg
            onStatusBarNeedsRefresh?()
            if surfaceErrorAlert { onPresentErrorAlert?(msg) }
        }
    }

    func dismissThermalOverride(surfaceErrorAlert: Bool = false) {
        guard hasFans else { return }
        activeSyncTask?.cancel()
        Task {
            await dismissThermalOverrideAsync(surfaceErrorAlert: surfaceErrorAlert)
        }
    }

    func dismissThermalOverrideAsync(surfaceErrorAlert: Bool = false) async {
        guard hasFans else { return }
        let hadError = transientError != nil
        transientError = nil
        if hadError { onStatusBarNeedsRefresh?() }
        beginApplyingCommand()
        defer { endApplyingCommand() }

        do {
            guard try await ensureHelperReadyIfNeeded() else { return }
            try await service.dismissThermalOverrideAndRestoreAuto()
            let updated = await service.currentSnapshot
            applyIncomingSnapshot(updated, profile: updated.telemetry?.hardwareProfile ?? hardwareProfile)
        } catch {
            let msg = error.localizedDescription
            transientError = msg
            onStatusBarNeedsRefresh?()
            if surfaceErrorAlert { onPresentErrorAlert?(msg) }
        }
    }

    func beginApplyingCommand() {
        applyingCommandDepth += 1
        if !isApplyingCommand {
            isApplyingCommand = true
        }
        guard applyingCommandDepth == 1 else { return }
        if isWaitingForSystemHandoff {
            isWaitingForSystemHandoff = false
        }
        handoffFeedbackTask?.cancel()
        let delay = handoffFeedbackDelay
        handoffFeedbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.isApplyingCommand else { return }
            if !self.isWaitingForSystemHandoff {
                self.isWaitingForSystemHandoff = true
            }
        }
    }

    func endApplyingCommand() {
        applyingCommandDepth = max(0, applyingCommandDepth - 1)
        guard applyingCommandDepth == 0 else { return }
        handoffFeedbackTask?.cancel()
        handoffFeedbackTask = nil
        if isWaitingForSystemHandoff {
            isWaitingForSystemHandoff = false
        }
        if isApplyingCommand {
            isApplyingCommand = false
        }
    }

    func quitApp() {
        NSApplication.shared.terminate(nil)
    }

    // MARK: - Silent Core Service Provisioning

    private func ensureHelperReadyIfNeeded() async throws -> Bool {
        if case .connected = helperStatus {
            return true
        }

        if let mock = service as? MockFanControlService {
            await mock.simulateHelperInstall()
            let refreshed = await mock.currentSnapshot
            applyIncomingSnapshot(refreshed, profile: refreshed.telemetry?.hardwareProfile ?? hardwareProfile)
            return true
        }

        return try await HelperProvisioningCoordinator.ensureReady(
            currentStatus: { [weak self] in
                self?.helperStatus ?? .notInstalled
            },
            recheckConnection: { [weak self] in
                guard let self else { return .notInstalled }
                await self.service.recheckHelperConnection()
                let probed = await self.service.currentSnapshot
                self.applyIncomingSnapshot(probed, profile: probed.telemetry?.hardwareProfile ?? self.hardwareProfile)
                return probed.helperStatus
            },
            installHelper: { [helperInstaller] isUpgrade in
                do {
                    try await helperInstaller.installHelper(isUpgrade: isUpgrade)
                    return .installed
                } catch HelperInstallError.cancelled {
                    return .cancelled
                }
            }
        )
    }

    // MARK: - Internal Helpers

    func roundedToStep(_ value: Int, step: Int) -> Int {
        guard step > 0 else { return value }
        return Int((Double(value) / Double(step)).rounded()) * step
    }
}
