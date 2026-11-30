import Foundation

/// In-memory draft state for editing a custom fan preset with independent Thermal Curve and Fixed Speed drafts.
///
/// Switching `isCurveMode` never overwrites `curveSpec` or `fixedTargetSpec`, and edits remain strictly
/// in memory until explicitly saved to `PresetStore`.
public struct CustomPresetDraft: Equatable, Sendable {
    public let presetID: UUID
    public var name: String
    public var isCurveMode: Bool
    public var curveSpec: FanCurveSpec
    public var fixedTargetSpec: FanTargetSpec

    public init(
        presetID: UUID,
        name: String,
        isCurveMode: Bool,
        curveSpec: FanCurveSpec,
        fixedTargetSpec: FanTargetSpec
    ) {
        self.presetID = presetID
        self.name = name
        self.isCurveMode = isCurveMode
        self.curveSpec = curveSpec
        self.fixedTargetSpec = fixedTargetSpec
    }

    /// Canonical control mode currently selected by this draft.
    public var activeMode: FanPresetMode {
        isCurveMode ? .curve(curveSpec.normalized()) : .custom(fixedTargetSpec)
    }

    /// Builds an initial draft from a persisted preset, seeding the inactive control mode ONCE
    /// so subsequent Curve <-> Fixed tab switches preserve both sides losslessly.
    public static func initial(
        from preset: FanPreset,
        profile: HardwareProfile,
        thermal: ThermalSnapshot?
    ) -> CustomPresetDraft {
        let displayName = preset.localizedDisplayName

        switch preset.mode {
        case .curve(let spec):
            let normalized = spec.normalized()
            let evalTemp = thermal.flatMap { normalized.sensorSource.temperature(from: $0) } ?? 55.0
            let evalPercent = normalized.evaluateSpeedPercent(at: evalTemp)
            let evaluatedRPM = FanCurvePoint.rpm(
                forPercent: evalPercent,
                minRPM: profile.commonMinRPM,
                maxRPM: profile.commonMaxRPM
            )
            return CustomPresetDraft(
                presetID: preset.id,
                name: displayName,
                isCurveMode: true,
                curveSpec: normalized,
                fixedTargetSpec: FanTargetSpec.linked(rpm: evaluatedRPM).clamped(to: profile)
            )

        case .custom(let spec):
            let clamped = spec.clamped(to: profile)
            let seedRPM: Int = switch clamped {
            case .linked(let rpm):
                rpm
            case .perFan(let map):
                map[profile.fanRanges.first?.index ?? 0]
                    ?? map.sorted(by: { $0.key < $1.key }).first?.value
                    ?? profile.commonMinRPM
            }
            let seededCurve = FanCurveSpec.fromFixedRPM(seedRPM, profile: profile, displayUnit: .rpm)
            return CustomPresetDraft(
                presetID: preset.id,
                name: displayName,
                isCurveMode: false,
                curveSpec: seededCurve,
                fixedTargetSpec: clamped
            )

        case .auto, .fullBlast:
            let midRPM = min(
                max((profile.commonMinRPM + profile.commonMaxRPM) / 2, profile.commonMinRPM),
                profile.commonMaxRPM
            )
            return CustomPresetDraft(
                presetID: preset.id,
                name: displayName,
                isCurveMode: true,
                curveSpec: .balancedDefault,
                fixedTargetSpec: .linked(rpm: midRPM)
            )
        }
    }

    /// Returns `true` when the trimmed draft name or canonical active mode differs from `saved`.
    /// Peeking into the inactive tab and switching back without editing yields `false`.
    public func isDirty(comparedTo saved: FanPreset) -> Bool {
        let trimmedDraftName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSavedName = saved.localizedDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedDraftName != trimmedSavedName {
            return true
        }

        let normalizedSavedMode: FanPresetMode = switch saved.mode {
        case .curve(let spec):
            .curve(spec.normalized())
        case .custom(let spec):
            .custom(spec)
        case .auto:
            .auto
        case .fullBlast:
            .fullBlast
        }
        return activeMode != normalizedSavedMode
    }

    /// Returns `true` when two drafts for the same preset differ strictly in `isCurveMode`.
    public func differsOnlyByControlModeTab(from other: CustomPresetDraft) -> Bool {
        presetID == other.presetID
            && isCurveMode != other.isCurveMode
            && name == other.name
            && curveSpec == other.curveSpec
            && fixedTargetSpec == other.fixedTargetSpec
    }
}

/// Deterministic value-type per-preset Undo/Redo stack for `CustomPresetDraft` edits.
public struct CustomPresetDraftHistory: Sendable, Equatable {
    public static let defaultMaxDepth = 50

    public let maxDepth: Int

    private struct StackPair: Sendable, Equatable {
        var undo: [CustomPresetDraft] = []
        var redo: [CustomPresetDraft] = []

        var isEmpty: Bool {
            undo.isEmpty && redo.isEmpty
        }
    }

    private var stacksByPreset: [UUID: StackPair] = [:]

    public init(maxDepth: Int = defaultMaxDepth) {
        self.maxDepth = max(0, maxDepth)
    }

    public func canUndo(for presetID: UUID) -> Bool {
        !(stacksByPreset[presetID]?.undo.isEmpty ?? true)
    }

    public func canRedo(for presetID: UUID) -> Bool {
        !(stacksByPreset[presetID]?.redo.isEmpty ?? true)
    }

    /// Records `previous` before applying `next`. No-op if `previous == next`.
    /// Collapses immediate pure tab-switch round-trips (e.g. Curve -> Fixed -> Curve with no edits)
    /// so peeking the other tab does not pollute the undo stack.
    public mutating func recordChange(
        for presetID: UUID,
        from previous: CustomPresetDraft,
        to next: CustomPresetDraft
    ) {
        guard previous != next else { return }

        var pair = stacksByPreset[presetID] ?? StackPair()
        pair.redo.removeAll()

        if previous.differsOnlyByControlModeTab(from: next), pair.undo.last == next {
            pair.undo.removeLast()
            store(pair, for: presetID)
            return
        }

        appendBounded(previous, to: &pair.undo)
        store(pair, for: presetID)
    }

    /// Pops the latest undo draft (pushing `current` onto redo) and returns it.
    public mutating func undo(
        for presetID: UUID,
        current: CustomPresetDraft
    ) -> CustomPresetDraft? {
        guard var pair = stacksByPreset[presetID], let previous = pair.undo.popLast() else {
            return nil
        }

        appendBounded(current, to: &pair.redo)
        store(pair, for: presetID)
        return previous
    }

    /// Pops the latest redo draft (pushing `current` onto undo) and returns it.
    public mutating func redo(
        for presetID: UUID,
        current: CustomPresetDraft
    ) -> CustomPresetDraft? {
        guard var pair = stacksByPreset[presetID], let next = pair.redo.popLast() else {
            return nil
        }

        appendBounded(current, to: &pair.undo)
        store(pair, for: presetID)
        return next
    }

    public mutating func clearRedo(for presetID: UUID) {
        guard var pair = stacksByPreset[presetID] else { return }
        pair.redo.removeAll()
        store(pair, for: presetID)
    }

    public mutating func clear(for presetID: UUID) {
        stacksByPreset.removeValue(forKey: presetID)
    }

    public mutating func clearAll() {
        stacksByPreset.removeAll()
    }

    /// Updates matching unmodified default starter names in stored draft history after a live language switch.
    public mutating func retargetName(for presetID: UUID, from oldName: String, to newName: String) {
        guard oldName != newName, var pair = stacksByPreset[presetID] else { return }
        for idx in pair.undo.indices where pair.undo[idx].name == oldName {
            pair.undo[idx].name = newName
        }
        for idx in pair.redo.indices where pair.redo[idx].name == oldName {
            pair.redo[idx].name = newName
        }
        store(pair, for: presetID)
    }

    // MARK: - Helpers

    private func appendBounded(_ draft: CustomPresetDraft, to stack: inout [CustomPresetDraft]) {
        guard maxDepth > 0 else {
            stack.removeAll()
            return
        }
        stack.append(draft)
        if stack.count > maxDepth {
            stack.removeFirst(stack.count - maxDepth)
        }
    }

    private mutating func store(_ pair: StackPair, for presetID: UUID) {
        if pair.isEmpty {
            stacksByPreset.removeValue(forKey: presetID)
        } else {
            stacksByPreset[presetID] = pair
        }
    }
}
