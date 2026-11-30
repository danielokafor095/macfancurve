import Foundation
import Testing
@testable import MacFanCurveCore

@Suite("Custom Preset Draft, Non-Destructive Mode Switching & v1.2.6 Localization", .serialized)
struct CustomPresetDraftTests {
    private let dualFanProfile = HardwareProfile.mac15_6Default

    @Test("Curve -> Fixed -> Curve switching preserves 100% of curve points, sensor, auto-stop, and clean dirty state")
    func curveToFixedToCurvePreservesFullCurveState() {
        var customCurve = FanCurveSpec.balancedDefault
        customCurve.sensorSource = .gpuAverage
        customCurve.allowAutoStopBelowMinTemp = true
        customCurve.hysteresisC = 3.5
        customCurve.points = [
            FanCurvePoint(temperatureC: 38, speedPercent: 0),
            FanCurvePoint(temperatureC: 52, speedPercent: 25),
            FanCurvePoint(temperatureC: 66, speedPercent: 52),
            FanCurvePoint(temperatureC: 79, speedPercent: 78),
            FanCurvePoint(temperatureC: 91, speedPercent: 100),
        ]
        let saved = FanPreset(
            id: UUID(),
            name: "GPU Studio",
            icon: "gauge.with.needle",
            mode: .curve(customCurve)
        )

        let thermal = ThermalSnapshot(
            socTempC: 59,
            cpuTempC: 58,
            gpuTempC: 66,
            sensors: []
        )

        var draft = CustomPresetDraft.initial(from: saved, profile: dualFanProfile, thermal: thermal)
        #expect(draft.presetID == saved.id)
        #expect(draft.name == "GPU Studio")
        #expect(draft.isCurveMode == true)
        #expect(draft.curveSpec == customCurve.normalized())
        #expect(draft.isDirty(comparedTo: saved) == false)

        // Initial fixed seed evaluates live GPU temp (66°C -> 52%)
        let expectedSeedRPM = FanCurvePoint.rpm(
            forPercent: 52,
            minRPM: dualFanProfile.commonMinRPM,
            maxRPM: dualFanProfile.commonMaxRPM
        )
        #expect(draft.fixedTargetSpec == .linked(rpm: expectedSeedRPM))

        // Switch to Fixed Speed tab (dirty while on Fixed tab, but curveSpec untouched)
        draft.isCurveMode = false
        #expect(draft.isDirty(comparedTo: saved) == true)
        #expect(draft.curveSpec == customCurve.normalized())

        // Switch back to Curve tab without changing anything -> 100% identical & clean!
        draft.isCurveMode = true
        #expect(draft.curveSpec == customCurve.normalized())
        #expect(draft.curveSpec.points.count == 5)
        #expect(draft.curveSpec.sensorSource == .gpuAverage)
        #expect(draft.curveSpec.allowAutoStopBelowMinTemp == true)
        #expect(draft.curveSpec.hysteresisC == 3.5)
        #expect(draft.isDirty(comparedTo: saved) == false)

        // Fallback to 55°C when thermal snapshot is nil
        let noThermalDraft = CustomPresetDraft.initial(from: saved, profile: dualFanProfile, thermal: nil)
        let pctAt55 = customCurve.evaluateSpeedPercent(at: 55.0)
        let expected55RPM = FanCurvePoint.rpm(
            forPercent: pctAt55,
            minRPM: dualFanProfile.commonMinRPM,
            maxRPM: dualFanProfile.commonMaxRPM
        )
        #expect(noThermalDraft.fixedTargetSpec == .linked(rpm: expected55RPM))
        #expect(noThermalDraft.isDirty(comparedTo: saved) == false)
    }

    @Test("Fixed -> Curve -> Fixed switching preserves independent per-fan and linked RPMs losslessly")
    func fixedToCurveToFixedPreservesIndependentAndLinkedSpecs() {
        let perFanSpec: FanTargetSpec = .perFan([0: 2600, 1: 3900])
        let savedPerFan = FanPreset(
            id: UUID(),
            name: "Split Airflow",
            icon: "wind",
            mode: .custom(perFanSpec)
        )

        var draft = CustomPresetDraft.initial(from: savedPerFan, profile: dualFanProfile, thermal: nil)
        #expect(draft.isCurveMode == false)
        #expect(draft.fixedTargetSpec == perFanSpec.clamped(to: dualFanProfile))
        #expect(draft.curveSpec.points.count == 4)
        #expect(draft.curveSpec.displayUnit == .rpm)
        #expect(draft.isDirty(comparedTo: savedPerFan) == false)

        // Switch to Curve tab and edit curve, then switch back to Fixed -> independent RPMs intact
        draft.isCurveMode = true
        #expect(draft.isDirty(comparedTo: savedPerFan) == true)
        draft.curveSpec.points[1].temperatureC = 60
        draft.isCurveMode = false
        #expect(draft.fixedTargetSpec == perFanSpec.clamped(to: dualFanProfile))
        #expect(draft.isDirty(comparedTo: savedPerFan) == false)

        // Switch back to Curve -> earlier Curve edit is STILL preserved too
        draft.isCurveMode = true
        #expect(draft.curveSpec.points[1].temperatureC == 60)
        #expect(draft.isDirty(comparedTo: savedPerFan) == true)

        // Linked preset round-trip
        let savedLinked = FanPreset(
            id: UUID(),
            name: "Steady",
            icon: "fanblades",
            mode: .custom(.linked(rpm: 3100))
        )
        var linkedDraft = CustomPresetDraft.initial(from: savedLinked, profile: dualFanProfile, thermal: nil)
        #expect(linkedDraft.isDirty(comparedTo: savedLinked) == false)
        linkedDraft.isCurveMode = true
        #expect(linkedDraft.isDirty(comparedTo: savedLinked) == true)
        linkedDraft.isCurveMode = false
        #expect(linkedDraft.fixedTargetSpec == .linked(rpm: 3100))
        #expect(linkedDraft.isDirty(comparedTo: savedLinked) == false)
    }

    @Test("Dirty detection normalizes names, curves, and localized starter preset names")
    func dirtyDetectionEdgeCases() {
        MacFanCurveL10n.withLanguage("en") {
            let starter = FanPreset(
                id: FanPreset.balancedSeedPresetID,
                name: "均衡",
                icon: "gauge.with.needle",
                mode: .curve(.balancedDefault)
            )
            var draft = CustomPresetDraft.initial(from: starter, profile: dualFanProfile, thermal: nil)
            #expect(draft.name == "Balanced")
            #expect(draft.isDirty(comparedTo: starter) == false)

            // Surrounding whitespace matching saved name is still clean
            draft.name = "  Balanced  "
            #expect(draft.isDirty(comparedTo: starter) == false)

            // Genuine rename makes draft dirty
            draft.name = "Balanced Custom"
            #expect(draft.isDirty(comparedTo: starter) == true)

            // Reversing points order without changing normalized curve yields clean
            draft.name = "Balanced"
            draft.curveSpec.points = Array(FanCurveSpec.balancedDefault.points.reversed())
            #expect(draft.isDirty(comparedTo: starter) == false)

            // Modifying point makes draft dirty
            draft.curveSpec = .balancedDefault
            draft.curveSpec.points[1].speedPercent = 45
            #expect(draft.isDirty(comparedTo: starter) == true)
        }
    }

    @Test("CustomPresetDraftHistory supports multi-step undo/redo, tab-peek collapsing, clearRedo, and name retargeting")
    func draftHistoryUndoRedoAndTabPeekCollapse() {
        let preset = FanPreset(
            id: FanPreset.balancedSeedPresetID,
            name: "均衡",
            icon: "gauge.with.needle",
            mode: .curve(.balancedDefault)
        )
        let d0 = MacFanCurveL10n.withLanguage("zh-Hans") {
            CustomPresetDraft.initial(from: preset, profile: dualFanProfile, thermal: nil)
        }
        var history = CustomPresetDraftHistory()
        #expect(!history.canUndo(for: preset.id) && !history.canRedo(for: preset.id))

        // Clean peek Curve -> Fixed -> Curve collapses back to empty undo stack
        var peekFixed = d0
        peekFixed.isCurveMode = false
        history.recordChange(for: preset.id, from: d0, to: peekFixed)
        #expect(history.canUndo(for: preset.id))
        history.recordChange(for: preset.id, from: peekFixed, to: d0)
        #expect(!history.canUndo(for: preset.id))
        #expect(!history.canRedo(for: preset.id))

        // Edit curve -> peek Fixed -> return Curve -> ONE undo reverts curve edit directly
        var d1 = d0
        d1.curveSpec.points[1].temperatureC = 61
        history.recordChange(for: preset.id, from: d0, to: d1)

        var d1Fixed = d1
        d1Fixed.isCurveMode = false
        history.recordChange(for: preset.id, from: d1, to: d1Fixed)
        history.recordChange(for: preset.id, from: d1Fixed, to: d1)

        let undone = history.undo(for: preset.id, current: d1)
        #expect(undone == d0)
        #expect(!history.canUndo(for: preset.id))
        #expect(history.canRedo(for: preset.id))

        let redone = history.redo(for: preset.id, current: d0)
        #expect(redone == d1)
        #expect(history.canUndo(for: preset.id))
        #expect(!history.canRedo(for: preset.id))

        // Staying on Fixed tab after switching IS undoable back to Curve
        history.recordChange(for: preset.id, from: d1, to: d1Fixed)
        #expect(history.undo(for: preset.id, current: d1Fixed) == d1)

        // clearRedo clears redo while preserving undo
        #expect(history.canRedo(for: preset.id))
        history.clearRedo(for: preset.id)
        #expect(!history.canRedo(for: preset.id))
        #expect(history.canUndo(for: preset.id))

        // retargetName updates unmodified starter names stored in history across live language switches
        history.retargetName(for: preset.id, from: "均衡", to: "Balanced")
        var d1En = d1
        d1En.name = "Balanced"
        let undoneEn = history.undo(for: preset.id, current: d1En)
        #expect(undoneEn?.name == "Balanced")

        // maxDepth bounding works cleanly
        var bounded = CustomPresetDraftHistory(maxDepth: 2)
        var prev = d0
        for step in 1...4 {
            var next = prev
            next.fixedTargetSpec = .linked(rpm: 2000 + step * 200)
            bounded.recordChange(for: preset.id, from: prev, to: next)
            prev = next
        }
        var undoSteps = 0
        while let restored = bounded.undo(for: preset.id, current: prev) {
            prev = restored
            undoSteps += 1
        }
        #expect(undoSteps == 2)
    }

    @Test("v1.2.6 Draft/Save, Unsaved Changes, Bento Card, and General Settings localization keys have 100% parity")
    func v126LocalizationKeysAndSubtitleUpdates() {
        MacFanCurveL10n.withLanguage("zh-Hans") {
            #expect(MacFanCurveL10n.string("preset.action.save") == "保存")
            #expect(MacFanCurveL10n.string("preset.action.save_help") == "保存当前配置修改（⌘S）")
            #expect(MacFanCurveL10n.string("preset.unsaved.title") == "有未保存的修改")
            #expect(MacFanCurveL10n.format("preset.unsaved.message", "均衡") == "“均衡”的修改尚未保存，离开前是否保存？")
            #expect(MacFanCurveL10n.string("preset.unsaved.save") == "保存")
            #expect(MacFanCurveL10n.string("preset.unsaved.discard") == "不保存")
            #expect(MacFanCurveL10n.string("preset.unsaved.cancel") == "取消")
            #expect(MacFanCurveL10n.string("preset.unsaved.badge") == "未保存")
            #expect(MacFanCurveL10n.string("preset.card.curve_title") == "温控曲线")
            #expect(MacFanCurveL10n.string("preset.card.points_title") == "控制节点")
            #expect(MacFanCurveL10n.string("preset.card.auto_stop_title") == "低温自动温控")
            #expect(MacFanCurveL10n.string("preset.card.fixed_title") == "固定转速")
            #expect(MacFanCurveL10n.string("settings.title") == "通用设置")
            #expect(MacFanCurveL10n.string("settings.subtitle") == "菜单栏显示、语言与启动行为")
            #expect(MacFanCurveL10n.string("settings.section.display_language") == "显示与语言")
            #expect(!MacFanCurveL10n.string("preset.curve.subtitle").contains("自动保存"))
            #expect(!MacFanCurveL10n.string("preset.custom.subtitle.single").contains("自动保存"))
        }

        MacFanCurveL10n.withLanguage("en") {
            #expect(MacFanCurveL10n.string("preset.action.save") == "Save")
            #expect(MacFanCurveL10n.string("preset.action.save_help") == "Save changes to this profile (⌘S)")
            #expect(MacFanCurveL10n.string("preset.unsaved.title") == "Unsaved Changes")
            #expect(
                MacFanCurveL10n.format("preset.unsaved.message", "Balanced")
                    == "Your changes to “Balanced” haven’t been saved. Do you want to save them before leaving?"
            )
            #expect(MacFanCurveL10n.string("preset.unsaved.save") == "Save")
            #expect(MacFanCurveL10n.string("preset.unsaved.discard") == "Don’t Save")
            #expect(MacFanCurveL10n.string("preset.unsaved.cancel") == "Cancel")
            #expect(MacFanCurveL10n.string("preset.unsaved.badge") == "Unsaved")
            #expect(MacFanCurveL10n.string("preset.card.curve_title") == "Thermal Curve")
            #expect(MacFanCurveL10n.string("preset.card.points_title") == "Curve Points")
            #expect(MacFanCurveL10n.string("preset.card.auto_stop_title") == "Low-Temp Auto Control")
            #expect(MacFanCurveL10n.string("preset.card.fixed_title") == "Fixed Speed")
            #expect(MacFanCurveL10n.string("settings.title") == "General")
            #expect(MacFanCurveL10n.string("settings.subtitle") == "Menu bar display, language, and startup behavior")
            #expect(MacFanCurveL10n.string("settings.section.display_language") == "Display & Language")
            #expect(!MacFanCurveL10n.string("preset.curve.subtitle").localizedCaseInsensitiveContains("auto-saved"))
            #expect(!MacFanCurveL10n.string("preset.custom.subtitle.single").localizedCaseInsensitiveContains("auto-saved"))
        }
    }
}
