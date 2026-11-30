import MacFanCurveCore
import Foundation
import SwiftUI

extension MacFanCurveViewModel {
    // MARK: - Explicit Draft / Save / Discard Architecture

    var isEditingCustomPreset: Bool {
        selectedEditablePresetID != nil
    }

    var hasUnsavedDraftChanges: Bool {
        guard let id = selectedEditablePresetID,
              let saved = preset(for: id),
              let draft = activeCustomDraft,
              draft.presetID == id
        else {
            return false
        }
        return draft.isDirty(comparedTo: saved)
    }

    func activeDraftDisplayNameForPrompt() -> String {
        if let draft = activeCustomDraft {
            let trimmed = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
            if let saved = preset(for: draft.presetID) { return saved.localizedDisplayName }
        }
        if let id = selectedEditablePresetID, let saved = preset(for: id) {
            return saved.localizedDisplayName
        }
        return MacFanCurveL10n.string("preset.custom.default_base_name")
    }

    func draftForCustomPreset(_ preset: FanPreset) -> CustomPresetDraft {
        if let draft = activeCustomDraft, draft.presetID == preset.id {
            return draft
        }
        return CustomPresetDraft.initial(from: preset, profile: hardwareProfile, thermal: thermal)
    }

    func ensureActiveDraft(for preset: FanPreset) {
        guard !preset.isBuiltIn else { return }
        if activeCustomDraft?.presetID == preset.id {
            return
        }
        if let previousID = activeCustomDraft?.presetID {
            draftEditHistory.clear(for: previousID)
        }
        activeCustomDraft = CustomPresetDraft.initial(from: preset, profile: hardwareProfile, thermal: thermal)
        pendingDraftUndoBaseline = nil
        draftEditHistory.clear(for: preset.id)
        draftUndoRevision &+= 1
        onDraftStateChanged?()
    }

    /// Mutates the in-memory draft for `preset` without persisting to disk or writing hardware.
    /// Continuous live drags can pass `recordUndo: false` during movement and `recordUndo: true` on commit
    /// to collapse the entire drag into a single undo step.
    func mutateActiveDraft(
        for preset: FanPreset,
        recordUndo: Bool = true,
        _ mutate: (inout CustomPresetDraft) -> Void
    ) {
        guard !preset.isBuiltIn else { return }
        ensureActiveDraft(for: preset)
        guard let before = activeCustomDraft, before.presetID == preset.id else { return }

        var next = before
        mutate(&next)

        if !recordUndo {
            guard next != before else { return }
            if before.isCurveMode == next.isCurveMode {
                if pendingDraftUndoBaseline?.presetID != preset.id {
                    pendingDraftUndoBaseline = before
                }
            } else {
                pendingDraftUndoBaseline = nil
            }
            activeCustomDraft = next
            onDraftStateChanged?()
            return
        }

        let pending = (pendingDraftUndoBaseline?.presetID == preset.id) ? pendingDraftUndoBaseline : nil
        pendingDraftUndoBaseline = nil

        guard next != before || pending != nil else { return }

        let undoFrom: CustomPresetDraft
        if let pending {
            if next == before || (next.name == before.name && next.isCurveMode == before.isCurveMode) {
                undoFrom = pending
            } else {
                if before != pending {
                    draftEditHistory.recordChange(for: preset.id, from: pending, to: before)
                }
                undoFrom = before
            }
        } else {
            undoFrom = before
        }

        if next != undoFrom {
            draftEditHistory.recordChange(for: preset.id, from: undoFrom, to: next)
            draftUndoRevision &+= 1
        }
        activeCustomDraft = next
        onDraftStateChanged?()
    }

    @discardableResult
    func saveActiveDraft(andActivate: Bool = false) -> Bool {
        guard let id = selectedEditablePresetID,
              var existing = service.presetStore.preset(id: id),
              !existing.isBuiltIn
        else {
            return false
        }

        guard var draft = activeCustomDraft, draft.presetID == id else {
            if andActivate { activatePreset(existing) }
            return true
        }

        if let pending = pendingDraftUndoBaseline, pending.presetID == id, pending != draft {
            draftEditHistory.recordChange(for: id, from: pending, to: draft)
        }
        pendingDraftUndoBaseline = nil

        let trimmedDraftName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentDisplayName = existing.localizedDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedDraftName.isEmpty && trimmedDraftName != currentDisplayName {
            existing.name = trimmedDraftName
        }

        let clampedFixed = draft.fixedTargetSpec.clamped(to: hardwareProfile)
        let normalizedCurve = draft.curveSpec.normalized()
        draft.fixedTargetSpec = clampedFixed
        draft.curveSpec = normalizedCurve
        existing.mode = draft.isCurveMode ? .curve(normalizedCurve) : .custom(clampedFixed)

        do {
            let saved = try service.presetStore.updatePreset(existing)
            presets = service.presetStore.presets
            transientError = nil

            // Keep inactive tab's draft spec cached in memory until leaving this preset.
            draft.name = saved.localizedDisplayName
            activeCustomDraft = draft
            draftEditHistory.clearRedo(for: id)
            draftUndoRevision &+= 1
            onDraftStateChanged?()
            onStatusBarNeedsRefresh?()

            if andActivate {
                activatePreset(saved)
            } else if activePresetID == saved.id {
                scheduleActivePresetSync(saved)
            }
            return true
        } catch {
            transientError = error.localizedDescription
            return false
        }
    }

    func discardActiveDraft() {
        if let id = activeCustomDraft?.presetID {
            draftEditHistory.clear(for: id)
        }
        activeCustomDraft = nil
        pendingDraftUndoBaseline = nil
        draftUndoRevision &+= 1
        onDraftStateChanged?()
    }

    // MARK: - Unsaved-Changes Guarded Navigation & Creation

    func requestSelectDestination(_ next: PreferencesDestination) {
        guard next != selectedDestination else { return }
        if hasUnsavedDraftChanges, let handler = onConfirmUnsavedNavigation {
            let presetName = activeDraftDisplayNameForPrompt()
            handler(
                presetName,
                { [weak self] in
                    guard let self else { return }
                    _ = self.saveActiveDraft()
                    self.completeSelectDestination(next)
                },
                { [weak self] in
                    guard let self else { return }
                    self.discardActiveDraft()
                    self.completeSelectDestination(next)
                }
            )
            return
        }
        completeSelectDestination(next)
    }

    func completeSelectDestination(_ next: PreferencesDestination) {
        let target: PreferencesDestination = {
            if !hasFans, case .preset = next { return .thermalMonitor }
            return next
        }()
        if case .preset(let nextID) = target, activeCustomDraft?.presetID == nextID {
            // Staying on the same preset preserves its draft.
        } else {
            if let oldID = activeCustomDraft?.presetID {
                draftEditHistory.clear(for: oldID)
            }
            activeCustomDraft = nil
            pendingDraftUndoBaseline = nil
        }
        selectedDestination = target
        if case .preset(let id) = target, let preset = preset(for: id), !preset.isBuiltIn {
            ensureActiveDraft(for: preset)
        } else {
            onDraftStateChanged?()
        }
    }

    func requestCreateNewPreset(animated: Bool = true) {
        guard hasFans else { return }
        let performCreate: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            if animated {
                withAnimation(.snappy(duration: 0.22)) {
                    _ = self.createNewCustomPreset()
                }
            } else {
                _ = self.createNewCustomPreset()
            }
        }
        if hasUnsavedDraftChanges, let handler = onConfirmUnsavedNavigation {
            let presetName = activeDraftDisplayNameForPrompt()
            handler(
                presetName,
                { [weak self] in
                    guard let self else { return }
                    _ = self.saveActiveDraft()
                    performCreate()
                },
                { [weak self] in
                    guard let self else { return }
                    self.discardActiveDraft()
                    performCreate()
                }
            )
            return
        }
        performCreate()
    }

    func requestDuplicatePreset(_ preset: FanPreset, animated: Bool = true) {
        guard !preset.isBuiltIn else { return }
        let performDuplicate: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            if animated {
                withAnimation(.snappy(duration: 0.22)) {
                    _ = self.duplicatePreset(preset)
                }
            } else {
                _ = self.duplicatePreset(preset)
            }
        }
        if hasUnsavedDraftChanges, let handler = onConfirmUnsavedNavigation {
            let presetName = activeDraftDisplayNameForPrompt()
            handler(
                presetName,
                { [weak self] in
                    guard let self else { return }
                    _ = self.saveActiveDraft()
                    performDuplicate()
                },
                { [weak self] in
                    guard let self else { return }
                    self.discardActiveDraft()
                    performDuplicate()
                }
            )
            return
        }
        performDuplicate()
    }

    // MARK: - Internal Draft Undo / Sync Helpers

    @discardableResult
    func undoActiveDraft(for id: UUID) -> Bool {
        guard let current = activeCustomDraft, current.presetID == id else { return false }
        if let pending = pendingDraftUndoBaseline, pending.presetID == id, pending != current {
            draftEditHistory.recordChange(for: id, from: pending, to: current)
        }
        pendingDraftUndoBaseline = nil
        guard let previous = draftEditHistory.undo(for: id, current: current) else { return false }
        activeCustomDraft = previous
        draftUndoRevision &+= 1
        onDraftStateChanged?()
        return true
    }

    @discardableResult
    func redoActiveDraft(for id: UUID) -> Bool {
        guard let current = activeCustomDraft, current.presetID == id else { return false }
        pendingDraftUndoBaseline = nil
        guard let next = draftEditHistory.redo(for: id, current: current) else { return false }
        activeCustomDraft = next
        draftUndoRevision &+= 1
        onDraftStateChanged?()
        return true
    }

    func syncActiveDraftIfMatching(_ saved: FanPreset) {
        guard var draft = activeCustomDraft, draft.presetID == saved.id else { return }
        draft.name = saved.localizedDisplayName
        switch saved.mode {
        case .curve(let spec):
            draft.isCurveMode = true
            draft.curveSpec = spec.normalized()
        case .custom(let spec):
            draft.isCurveMode = false
            draft.fixedTargetSpec = spec.clamped(to: hardwareProfile)
        case .auto, .fullBlast:
            break
        }
        activeCustomDraft = draft
        pendingDraftUndoBaseline = nil
        onDraftStateChanged?()
    }
}
