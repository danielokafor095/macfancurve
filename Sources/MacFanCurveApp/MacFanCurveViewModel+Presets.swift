import AppKit
import MacFanCurveCore
import Foundation

extension MacFanCurveViewModel {
    // MARK: - Custom Preset Management

    /// Immediately creates a new custom configuration defaulting to a balanced dynamic thermal curve,
    /// selects it in the sidebar, and opens inline editing.
    @discardableResult
    func createNewCustomPreset() -> FanPreset? {
        guard hardwareProfile.hasFans else { return nil }
        let name = nextUniqueCustomPresetName(base: MacFanCurveL10n.string("preset.custom.default_base_name"))

        do {
            let created = try service.presetStore.createPreset(
                name: name,
                icon: "fanblades",
                mode: .curve(.balancedDefault)
            )
            presets = service.presetStore.presets
            completeSelectDestination(.preset(created.id))
            onStatusBarNeedsRefresh?()
            return created
        } catch {
            transientError = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    func duplicatePreset(_ preset: FanPreset) -> FanPreset? {
        guard !preset.isBuiltIn else { return nil }
        do {
            let duplicated = try service.presetStore.duplicatePreset(id: preset.id)
            presets = service.presetStore.presets
            completeSelectDestination(.preset(duplicated.id))
            onStatusBarNeedsRefresh?()
            return duplicated
        } catch {
            transientError = error.localizedDescription
            return nil
        }
    }

    /// Direct persistence update for a custom preset's name and/or control mode (`.curve` or `.custom`).
    func updateCustomPreset(
        id: UUID,
        name: String? = nil,
        mode: FanPresetMode? = nil,
        syncHardwareIfActive: Bool = false,
        recordUndo: Bool = true
    ) {
        guard var existing = service.presetStore.preset(id: id), !existing.isBuiltIn else { return }
        let previousSnapshot = PresetEditSnapshot(preset: existing)

        if let name {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                existing.name = trimmed
            }
        }
        if let mode {
            switch mode {
            case .custom(let spec):
                existing.mode = .custom(spec.clamped(to: hardwareProfile))
            case .curve(let spec):
                existing.mode = .curve(spec.normalized())
            case .auto, .fullBlast:
                break
            }
        }

        do {
            let saved = try service.presetStore.updatePreset(existing)
            if recordUndo {
                presetEditHistory.recordChange(for: id, from: previousSnapshot, to: PresetEditSnapshot(preset: saved))
            }
            presets = service.presetStore.presets
            syncActiveDraftIfMatching(saved)
            transientError = nil
            onStatusBarNeedsRefresh?()

            if syncHardwareIfActive && activePresetID == saved.id {
                scheduleActivePresetSync(saved)
            }
        } catch {
            transientError = error.localizedDescription
        }
    }

    /// Convenience overload updating a custom preset with a fixed-speed `FanTargetSpec`.
    func updateCustomPreset(
        id: UUID,
        name: String? = nil,
        targetSpec: FanTargetSpec,
        syncHardwareIfActive: Bool = false,
        recordUndo: Bool = true
    ) {
        updateCustomPreset(
            id: id,
            name: name,
            mode: .custom(targetSpec),
            syncHardwareIfActive: syncHardwareIfActive,
            recordUndo: recordUndo
        )
    }

    // MARK: - Per-Preset Undo / Redo

    var selectedEditablePresetID: UUID? {
        guard case .preset(let id) = selectedDestination,
              let preset = preset(for: id),
              !preset.isBuiltIn
        else {
            return nil
        }
        return id
    }

    var canUndoSelectedPreset: Bool {
        guard let id = selectedEditablePresetID else { return false }
        if activeCustomDraft?.presetID == id, draftEditHistory.canUndo(for: id) {
            return true
        }
        return canUndoPresetEdit(id: id)
    }

    var canRedoSelectedPreset: Bool {
        guard let id = selectedEditablePresetID else { return false }
        if activeCustomDraft?.presetID == id, draftEditHistory.canRedo(for: id) {
            return true
        }
        return canRedoPresetEdit(id: id)
    }

    @discardableResult
    func performSelectedPresetUndo() -> Bool {
        guard let id = selectedEditablePresetID else { return false }
        if undoActiveDraft(for: id) {
            return true
        }
        _ = undoPresetEdit(id: id)
        return true
    }

    @discardableResult
    func performSelectedPresetRedo() -> Bool {
        guard let id = selectedEditablePresetID else { return false }
        if redoActiveDraft(for: id) {
            return true
        }
        _ = redoPresetEdit(id: id)
        return true
    }

    func canUndoPresetEdit(id: UUID) -> Bool {
        guard let existing = preset(for: id), !existing.isBuiltIn else { return false }
        return presetEditHistory.canUndo(for: id)
    }

    func canRedoPresetEdit(id: UUID) -> Bool {
        guard let existing = preset(for: id), !existing.isBuiltIn else { return false }
        return presetEditHistory.canRedo(for: id)
    }

    @discardableResult
    func undoPresetEdit(id: UUID) -> Bool {
        guard let existing = service.presetStore.preset(id: id), !existing.isBuiltIn else { return false }
        let current = PresetEditSnapshot(preset: existing)
        guard let previous = presetEditHistory.undo(for: id, current: current) else { return false }
        return restorePresetSnapshot(previous, onto: existing)
    }

    @discardableResult
    func redoPresetEdit(id: UUID) -> Bool {
        guard let existing = service.presetStore.preset(id: id), !existing.isBuiltIn else { return false }
        let current = PresetEditSnapshot(preset: existing)
        guard let next = presetEditHistory.redo(for: id, current: current) else { return false }
        return restorePresetSnapshot(next, onto: existing)
    }

    private func restorePresetSnapshot(_ target: PresetEditSnapshot, onto existing: FanPreset) -> Bool {
        var restored = existing
        restored.name = target.name
        switch target.mode {
        case .custom(let spec):
            restored.mode = .custom(spec.clamped(to: hardwareProfile))
        case .curve(let spec):
            restored.mode = .curve(spec.normalized())
        case .auto, .fullBlast:
            break
        }

        do {
            let saved = try service.presetStore.updatePreset(restored)
            presets = service.presetStore.presets
            syncActiveDraftIfMatching(saved)
            transientError = nil
            onStatusBarNeedsRefresh?()

            if activePresetID == saved.id {
                scheduleActivePresetSync(saved)
            }
            return true
        } catch {
            transientError = error.localizedDescription
            return false
        }
    }

    func deletePreset(_ preset: FanPreset) {
        guard preset.isDeletable else { return }

        let nextDestination = fallbackDestinationAfterDeleting(preset.id)
        let wasActive = activePresetID == preset.id

        do {
            try service.presetStore.deletePreset(id: preset.id)
            presetEditHistory.clear(for: preset.id)
            if activeCustomDraft?.presetID == preset.id {
                discardActiveDraft()
            } else {
                draftEditHistory.clear(for: preset.id)
            }
            presets = service.presetStore.presets
            if selectedDestination == .preset(preset.id) {
                completeSelectDestination(nextDestination)
            }
            onStatusBarNeedsRefresh?()

            if wasActive, helperStatus.canControlFans, let auto = autoPreset {
                activatePreset(auto)
            }
        } catch {
            transientError = error.localizedDescription
        }
    }

    func resetPresetsToDefaults() {
        do {
            try service.presetStore.resetToDefaults(hardwareProfile: hardwareProfile)
            presetEditHistory.clearAll()
            draftEditHistory.clearAll()
            discardActiveDraft()
            presets = service.presetStore.presets
            if case .preset(let selectedID) = selectedDestination,
               !presets.contains(where: { $0.id == selectedID })
            {
                completeSelectDestination(.preset(FanPreset.autoPresetID))
            }
            onStatusBarNeedsRefresh?()
        } catch {
            transientError = error.localizedDescription
        }
    }

    // MARK: - Preferences & Launch at Login

    func setLanguagePreference(_ preference: AppLanguagePreference) {
        guard preferences.languagePreference != preference
            || MacFanCurveL10n.overrideLanguage != preference.overrideLanguageCode
        else {
            return
        }

        let unrenamedStarterDraft: (id: UUID, oldName: String)? = {
            guard let draft = activeCustomDraft,
                  let saved = preset(for: draft.presetID),
                  saved.isUsingDefaultStarterName
            else {
                return nil
            }
            let currentLocalized = saved.localizedDisplayName
            guard draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
                == currentLocalized.trimmingCharacters(in: .whitespacesAndNewlines)
            else {
                return nil
            }
            return (saved.id, draft.name)
        }()

        preferencesSyncTask?.cancel()
        preferencesSyncTask = nil
        languageSyncTask?.cancel()

        do {
            let saved = try service.preferencesStore.update { $0.languagePreference = preference }
            preferences = saved
            transientError = nil
        } catch {
            transientError = error.localizedDescription
            return
        }

        MacFanCurveL10n.overrideLanguage = preference.overrideLanguageCode
        if let starter = unrenamedStarterDraft, let updatedSaved = preset(for: starter.id) {
            let newName = updatedSaved.localizedDisplayName
            if activeCustomDraft?.presetID == starter.id {
                activeCustomDraft?.name = newName
            }
            if pendingDraftUndoBaseline?.presetID == starter.id,
               pendingDraftUndoBaseline?.name == starter.oldName
            {
                pendingDraftUndoBaseline?.name = newName
            }
            draftEditHistory.retargetName(for: starter.id, from: starter.oldName, to: newName)
            onDraftStateChanged?()
        }
        refreshLaunchAtLoginState()
        languageRevision &+= 1
        let targetRevision = languageRevision
        onLanguageDidChange?()
        onStatusBarNeedsRefresh?()

        languageSyncTask = Task { [weak self] in
            guard let self, !Task.isCancelled, self.languageRevision == targetRevision else { return }
            await self.service.refreshNow()
            guard !Task.isCancelled, self.languageRevision == targetRevision else { return }
            let updated = await self.service.currentSnapshot
            self.applyIncomingSnapshot(
                updated,
                profile: updated.telemetry?.hardwareProfile ?? self.hardwareProfile
            )
        }
    }

    func updatePreferences(_ mutate: (inout AppPreferences) -> Void) {
        let saved: AppPreferences
        do {
            saved = try service.preferencesStore.update(mutate)
            preferences = saved
            transientError = nil
        } catch {
            var fallback = service.preferencesStore.preferences
            mutate(&fallback)
            saved = fallback.validated()
            preferences = saved
            transientError = error.localizedDescription
        }
        onStatusBarNeedsRefresh?()

        preferencesSyncTask?.cancel()
        preferencesSyncTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                try await self.service.updatePreferences(saved)
                guard !Task.isCancelled else { return }
                self.preferences = self.service.preferencesStore.preferences
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.transientError = error.localizedDescription
            }
        }
    }

    func toggleLaunchAtLogin(_ enabled: Bool) {
        do {
            let next = try launchAtLoginManager.setEnabled(enabled)
            if next != launchAtLoginState {
                launchAtLoginState = next
            }
        } catch {
            transientError = MacFanCurveL10n.format("settings.login_item.toggle_failed", error.localizedDescription)
            refreshLaunchAtLoginState()
        }
    }

    func openLoginItemsSettings() {
        launchAtLoginManager.openLoginItemsSettings()
    }

    // MARK: - Snapshot Ingestion & App Lifecycle Guards

    func registerAppLifecycleObservers() {
        if appDidBecomeActiveObserver == nil {
            appDidBecomeActiveObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleApplicationDidBecomeActive()
                }
            }
        }
        if workspaceWillSleepObserver == nil {
            workspaceWillSleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleWorkspaceWillSleep()
                }
            }
        }
    }

    func handleApplicationDidBecomeActive() {
        guard isPreferencesWindowVisible else { return }
        refreshLaunchAtLoginState()
    }

    func handleWorkspaceWillSleep() {
        Task { [service] in
            await service.flushHistoryNow()
        }
    }

    func applyIncomingSnapshot(_ next: MacFanCurveSnapshot, profile: HardwareProfile) {
        syncSnapshotState(next)

        let resolvedProfile = Self.mergingStaticHardwareMetadata(incoming: profile, existing: hardwareProfile)
        if resolvedProfile != hardwareProfile {
            hardwareProfile = resolvedProfile
        }

        let nextPresets = service.presetStore.presets
        if nextPresets != presets {
            presets = nextPresets
        }

        let nextPreferences = service.preferencesStore.preferences
        if nextPreferences != preferences {
            preferences = nextPreferences
        }

        if !resolvedProfile.hasFans {
            if case .preset = selectedDestination {
                selectedDestination = .thermalMonitor
            } else if selectedDestination == nil {
                selectedDestination = .thermalMonitor
            }
        } else if case .preset(let selectedID) = selectedDestination,
                  !presets.contains(where: { $0.id == selectedID })
        {
            selectedDestination = .preset(FanPreset.autoPresetID)
        }

        onStatusBarNeedsRefresh?()
    }

    // MARK: - Internal Helpers

    func scheduleActivePresetSync(_ preset: FanPreset) {
        activeSyncTask?.cancel()
        activeSyncTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self else { return }
            await self.activatePresetAsync(preset, surfaceErrorAlert: false)
        }
    }

    private func nextUniqueCustomPresetName(base: String) -> String {
        let existingNames = Set(presets.map(\.name))
        if !existingNames.contains(base) {
            return base
        }
        var suffix = 2
        while existingNames.contains("\(base) \(suffix)") {
            suffix += 1
        }
        return "\(base) \(suffix)"
    }

    private func fallbackDestinationAfterDeleting(_ deletingID: UUID) -> PreferencesDestination {
        let customs = customPresets
        if let idx = customs.firstIndex(where: { $0.id == deletingID }) {
            if idx + 1 < customs.count {
                return .preset(customs[idx + 1].id)
            }
            if idx > 0 {
                return .preset(customs[idx - 1].id)
            }
        }
        return .preset(FanPreset.autoPresetID)
    }
}
