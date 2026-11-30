import Foundation

/// Immutable snapshot of an editable preset's undoable fields (`name` and `mode`).
public struct PresetEditSnapshot: Sendable, Equatable, Hashable {
    public let name: String
    public let mode: FanPresetMode

    public init(name: String, mode: FanPresetMode) {
        self.name = name
        self.mode = mode
    }

    public init(preset: FanPreset) {
        self.name = preset.name
        self.mode = preset.mode
    }
}

/// Deterministic value-type per-preset Undo/Redo stack with bounded depth.
public struct PresetEditHistory: Sendable, Equatable {
    public static let defaultMaxDepth = 50

    public let maxDepth: Int

    private struct StackPair: Sendable, Equatable {
        var undo: [PresetEditSnapshot] = []
        var redo: [PresetEditSnapshot] = []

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

    /// Records `previous` before applying `next`. No-op if `previous == next`. Clears redo stack for `presetID`.
    public mutating func recordChange(
        for presetID: UUID,
        from previous: PresetEditSnapshot,
        to next: PresetEditSnapshot
    ) {
        guard previous != next else { return }

        var pair = stacksByPreset[presetID] ?? StackPair()
        pair.redo.removeAll()
        appendBounded(previous, to: &pair.undo)
        store(pair, for: presetID)
    }

    /// Pops the latest undo snapshot (pushing `current` onto redo) and returns it.
    public mutating func undo(
        for presetID: UUID,
        current: PresetEditSnapshot
    ) -> PresetEditSnapshot? {
        guard var pair = stacksByPreset[presetID], let previous = pair.undo.popLast() else {
            return nil
        }

        appendBounded(current, to: &pair.redo)
        store(pair, for: presetID)
        return previous
    }

    /// Pops the latest redo snapshot (pushing `current` onto undo) and returns it.
    public mutating func redo(
        for presetID: UUID,
        current: PresetEditSnapshot
    ) -> PresetEditSnapshot? {
        guard var pair = stacksByPreset[presetID], let next = pair.redo.popLast() else {
            return nil
        }

        appendBounded(current, to: &pair.undo)
        store(pair, for: presetID)
        return next
    }

    public mutating func clear(for presetID: UUID) {
        stacksByPreset.removeValue(forKey: presetID)
    }

    public mutating func clearAll() {
        stacksByPreset.removeAll()
    }

    // MARK: - Helpers

    private func appendBounded(_ snapshot: PresetEditSnapshot, to stack: inout [PresetEditSnapshot]) {
        guard maxDepth > 0 else {
            stack.removeAll()
            return
        }
        stack.append(snapshot)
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
