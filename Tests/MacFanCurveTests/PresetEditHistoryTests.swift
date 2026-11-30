import Foundation
import Testing
@testable import MacFanCurveCore

@Suite("Preset Edit Undo/Redo History")
struct PresetEditHistoryTests {
    @Test("Multi-step undo and redo across curve, fixed-speed, and rename edits")
    func multiStepUndoRedoAcrossCurveAndFixedEdits() {
        let presetID = UUID()
        var history = PresetEditHistory()

        let initialCurve = FanCurveSpec.balancedDefault
        var editedCurve = initialCurve
        editedCurve.sensorSource = .gpuAverage
        editedCurve.allowAutoStopBelowMinTemp = true
        editedCurve.points[1].temperatureC = 58
        editedCurve.points[1].speedPercent = 42

        let s0 = PresetEditSnapshot(name: "Balanced", mode: .curve(initialCurve))
        let s1 = PresetEditSnapshot(name: "Balanced", mode: .curve(editedCurve))
        let s2 = PresetEditSnapshot(name: "Balanced", mode: .custom(.linked(rpm: 3200)))
        let s3 = PresetEditSnapshot(name: "Balanced", mode: .custom(.perFan([0: 2800, 1: 3600])))
        let s4 = PresetEditSnapshot(name: "Studio Quiet", mode: .custom(.perFan([0: 2800, 1: 3600])))

        #expect(!history.canUndo(for: presetID))
        #expect(!history.canRedo(for: presetID))

        history.recordChange(for: presetID, from: s0, to: s1)
        history.recordChange(for: presetID, from: s1, to: s2)
        history.recordChange(for: presetID, from: s2, to: s3)
        history.recordChange(for: presetID, from: s3, to: s4)

        #expect(history.canUndo(for: presetID))
        #expect(!history.canRedo(for: presetID))

        var current = s4
        for expected in [s3, s2, s1, s0] {
            let restored = history.undo(for: presetID, current: current)
            #expect(restored == expected)
            current = expected
            #expect(history.canRedo(for: presetID))
        }

        #expect(!history.canUndo(for: presetID))
        #expect(history.undo(for: presetID, current: current) == nil)

        for expected in [s1, s2, s3, s4] {
            let restored = history.redo(for: presetID, current: current)
            #expect(restored == expected)
            current = expected
            #expect(history.canUndo(for: presetID))
        }

        #expect(!history.canRedo(for: presetID))
        #expect(history.redo(for: presetID, current: current) == nil)
    }

    @Test("Identical no-op changes are ignored and preserve existing undo/redo stacks")
    func noOpDeduplicationPreservesStacks() {
        let presetID = UUID()
        var history = PresetEditHistory()

        let s0 = PresetEditSnapshot(name: "Silent", mode: .curve(.silentDefault))
        let s1 = PresetEditSnapshot(name: "Silent", mode: .custom(.linked(rpm: 2400)))

        // No-op on empty stack does not create undo history
        history.recordChange(for: presetID, from: s0, to: s0)
        #expect(!history.canUndo(for: presetID))
        #expect(!history.canRedo(for: presetID))
        #expect(history == PresetEditHistory())

        // Record real edit, undo it, then verify a no-op does not wipe redo or push duplicate undo
        history.recordChange(for: presetID, from: s0, to: s1)
        #expect(history.undo(for: presetID, current: s1) == s0)
        #expect(!history.canUndo(for: presetID))
        #expect(history.canRedo(for: presetID))

        history.recordChange(for: presetID, from: s0, to: s0)
        #expect(!history.canUndo(for: presetID))
        #expect(history.canRedo(for: presetID))
        #expect(history.redo(for: presetID, current: s0) == s1)
    }

    @Test("Recording a new edit clears redo stack only for that preset")
    func newEditClearsRedoOnlyForTargetPreset() {
        let presetA = UUID()
        let presetB = UUID()
        var history = PresetEditHistory()

        let a0 = PresetEditSnapshot(name: "A", mode: .custom(.linked(rpm: 2200)))
        let a1 = PresetEditSnapshot(name: "A", mode: .custom(.linked(rpm: 3000)))
        let a2 = PresetEditSnapshot(name: "A", mode: .custom(.linked(rpm: 3800)))
        let aBranch = PresetEditSnapshot(name: "A", mode: .custom(.linked(rpm: 2600)))

        let b0 = PresetEditSnapshot(name: "B", mode: .curve(.silentDefault))
        let b1 = PresetEditSnapshot(name: "B", mode: .curve(.performanceDefault))

        history.recordChange(for: presetA, from: a0, to: a1)
        history.recordChange(for: presetA, from: a1, to: a2)
        #expect(history.undo(for: presetA, current: a2) == a1)
        #expect(history.canRedo(for: presetA))

        history.recordChange(for: presetB, from: b0, to: b1)
        #expect(history.undo(for: presetB, current: b1) == b0)
        #expect(history.canRedo(for: presetB))

        // Branch edit on A clears A's redo stack, leaving B's redo stack intact
        history.recordChange(for: presetA, from: a1, to: aBranch)
        #expect(!history.canRedo(for: presetA))
        #expect(history.redo(for: presetA, current: aBranch) == nil)
        #expect(history.undo(for: presetA, current: aBranch) == a1)
        #expect(history.undo(for: presetA, current: a1) == a0)
        #expect(history.undo(for: presetA, current: a0) == nil)

        #expect(history.canRedo(for: presetB))
        #expect(history.redo(for: presetB, current: b0) == b1)
    }

    @Test("maxDepth enforces bounded undo history by evicting the oldest entries")
    func maxDepthEvictsOldestEntries() {
        let presetID = UUID()
        var history = PresetEditHistory(maxDepth: 3)
        #expect(history.maxDepth == 3)

        let states = (0...5).map { step in
            PresetEditSnapshot(name: "Step \(step)", mode: .custom(.linked(rpm: 2000 + step * 300)))
        }
        for idx in 0..<(states.count - 1) {
            history.recordChange(for: presetID, from: states[idx], to: states[idx + 1])
        }

        // Only the 3 most recent prior states (4, 3, 2) remain; 0 and 1 were evicted
        var current = states[5]
        for expected in [states[4], states[3], states[2]] {
            #expect(history.undo(for: presetID, current: current) == expected)
            current = expected
        }
        #expect(!history.canUndo(for: presetID))
        #expect(history.undo(for: presetID, current: current) == nil)

        // Default maxDepth is 50 and retains the latest 50 entries
        var defaultHistory = PresetEditHistory()
        #expect(defaultHistory.maxDepth == PresetEditHistory.defaultMaxDepth && defaultHistory.maxDepth == 50)
        for step in 0..<55 {
            let prev = PresetEditSnapshot(name: "P", mode: .custom(.linked(rpm: 2000 + step * 10)))
            let next = PresetEditSnapshot(name: "P", mode: .custom(.linked(rpm: 2000 + (step + 1) * 10)))
            defaultHistory.recordChange(for: presetID, from: prev, to: next)
        }
        var poppedCount = 0
        var cur = PresetEditSnapshot(name: "P", mode: .custom(.linked(rpm: 2550)))
        while let prev = defaultHistory.undo(for: presetID, current: cur) {
            cur = prev
            poppedCount += 1
        }
        #expect(poppedCount == 50)
        #expect(cur == PresetEditSnapshot(name: "P", mode: .custom(.linked(rpm: 2050))))

        // Zero maxDepth cleanly stays empty
        var zeroHistory = PresetEditHistory(maxDepth: 0)
        zeroHistory.recordChange(for: presetID, from: states[0], to: states[1])
        #expect(!zeroHistory.canUndo(for: presetID))
        #expect(zeroHistory.undo(for: presetID, current: states[1]) == nil)
    }

    @Test("Per-preset isolation, clear(for:), clearAll(), and preset snapshot initializer")
    func perPresetIsolationAndClearing() {
        let presetA = UUID()
        let presetB = UUID()
        var history = PresetEditHistory()

        let a0 = PresetEditSnapshot(preset: FanPreset(id: presetA, name: "Curve A", mode: .curve(.balancedDefault)))
        let a1 = PresetEditSnapshot(name: "Curve A Renamed", mode: .curve(.performanceDefault))
        let b0 = PresetEditSnapshot(name: "Fixed B", mode: .custom(.linked(rpm: 2500)))
        let b1 = PresetEditSnapshot(name: "Fixed B", mode: .custom(.perFan([0: 2500, 1: 3100])))
        let b2 = PresetEditSnapshot(name: "Fixed B", mode: .custom(.linked(rpm: 4000)))

        #expect(a0 == PresetEditSnapshot(name: "Curve A", mode: .curve(.balancedDefault)))
        history.recordChange(for: presetA, from: a0, to: a1)
        history.recordChange(for: presetB, from: b0, to: b1)

        // Clearing A removes A's history without affecting B
        history.clear(for: presetA)
        #expect(!history.canUndo(for: presetA) && !history.canRedo(for: presetA))
        #expect(history.canUndo(for: presetB))

        // Put B into both undo & redo state, then clearAll()
        history.recordChange(for: presetB, from: b1, to: b2)
        #expect(history.undo(for: presetB, current: b2) == b1)
        #expect(history.canUndo(for: presetB) && history.canRedo(for: presetB))

        history.clearAll()
        #expect(!history.canUndo(for: presetB) && !history.canRedo(for: presetB))
        #expect(history == PresetEditHistory())
    }
}
