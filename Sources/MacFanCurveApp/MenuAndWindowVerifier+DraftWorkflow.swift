import AppKit
import MacFanCurveCore
import SwiftUI

extension MenuAndWindowVerifier {
    // MARK: - Non-Destructive Mode Switch, Draft/Save/Discard, Dynamic Toolbar Save & Unsaved Prompt

    static func verifyDraftSaveDiscardAndToolbarWorkflow() async throws {
        let suiteName = "org.macfancurve.verify.draft.\(UUID().uuidString)"
        let defaults = try unwrap(UserDefaults(suiteName: suiteName), "draft: failed to create isolated defaults")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let vm = await makeViewModel(scenario: .normal, extraPresets: 0)
        let targetID = FanPreset.balancedSeedPresetID
        let originalPreset = try unwrap(vm.preset(for: targetID), "draft: missing balanced preset")
        let originalCurve = try unwrap(originalPreset.mode.curveSpec, "draft: balanced preset must be a curve")

        vm.selectedDestination = .preset(targetID)
        let controller = PreferencesWindowController(viewModel: vm, userDefaults: defaults)
        defer { controller.teardown() }

        let window = try unwrap(controller.ensureWindow() as? PreferencesWindow, "draft: expected PreferencesWindow")
        presentHeadlessWindow(window)
        let contentView = try unwrap(window.contentView, "draft: missing contentView")
        let themeFrame = try unwrap(contentView.superview, "draft: missing NSThemeFrame")
        await settleLayout(themeFrame)
        controller.attachAndRestoreSidebarIfNeeded()
        await settleLayout(themeFrame)

        // 1. Verify Toolbar Save button sits directly to the left of '+' on custom strategy pages, zero overflow, starts disabled.
        let (saveItem, saveButton) = try locateSaveToolbarControl(in: window, themeFrame: themeFrame, context: "initial")
        let plusItem = try unwrap(
            window.toolbar?.items.first { $0.itemIdentifier == PreferencesWindowController.newPresetToolbarItemIdentifier },
            "draft: missing '+' NSToolbarItem"
        )
        try assertTrue(saveItem.isVisible && plusItem.isVisible, "draft: Save and '+' toolbar items must both be visible at 780×560")

        let plusButton = try unwrap(findToolbarButton(for: plusItem, in: themeFrame), "draft: missing '+' NSButton in toolbar")
        let saveRect = saveButton.convert(saveButton.bounds, to: nil)
        let plusRect = plusButton.convert(plusButton.bounds, to: nil)
        try assertTrue(
            saveRect.maxX < plusRect.minX && abs(saveRect.midY - plusRect.midY) <= 2.0,
            "draft: Save button must sit cleanly to the left of '+' (save=\(saveRect), plus=\(plusRect))"
        )
        try assertTrue(!saveButton.isEnabled && !vm.hasUnsavedDraftChanges, "draft: clean preset must disable Save button")
        try assertTrue(findView(tagged: "preset.unsavedBadge", in: contentView) == nil, "draft: clean preset must hide unsaved badge")

        // 2. Non-destructive mode picker switch: Curve -> Fixed -> Curve preserves 100% of curve points, sensor, auto-stop & stays clean!
        vm.mutateActiveDraft(for: originalPreset, recordUndo: true) { $0.isCurveMode = false }
        await settleLayout(contentView)
        try assertTrue(
            findView(tagged: "fixed.card.speed", in: contentView) != nil && vm.hasUnsavedDraftChanges,
            "draft: switching saved Curve preset to Fixed mode must show fixed card & mark draft dirty"
        )
        vm.mutateActiveDraft(for: originalPreset, recordUndo: true) { $0.isCurveMode = true }
        await settleLayout(contentView)
        let peekedDraft = vm.draftForCustomPreset(originalPreset)
        try assertTrue(
            peekedDraft.curveSpec == originalCurve.normalized()
                && peekedDraft.curveSpec.sensorSource == originalCurve.sensorSource
                && peekedDraft.curveSpec.allowAutoStopBelowMinTemp == originalCurve.allowAutoStopBelowMinTemp
                && !vm.hasUnsavedDraftChanges,
            "draft: Curve -> Fixed -> Curve round-trip must preserve 100% of curve spec and return to clean state"
        )

        // 3. Edit curve point -> marks dirty, enables Save, shows unsaved badge, does NOT auto-save to disk!
        vm.mutateActiveDraft(for: originalPreset, recordUndo: true) { draft in
            draft.curveSpec.points[1].temperatureC = 62
            draft.curveSpec.allowAutoStopBelowMinTemp = true
        }
        await settleLayout(contentView)
        try assertTrue(vm.hasUnsavedDraftChanges, "draft: editing curve must mark hasUnsavedDraftChanges == true")
        try assertTrue(saveButton.isEnabled, "draft: dirty draft must enable toolbar Save button")
        try assertTrue(findView(tagged: "preset.unsavedBadge", in: contentView) != nil, "draft: dirty draft must show unsaved badge")
        try assertTrue(
            vm.service.presetStore.preset(id: targetID)?.mode == .curve(originalCurve),
            "draft: PresetStore on disk must NOT auto-save before explicit Save"
        )

        // 4. Switch Curve -> Fixed (edit fixed RPM too!) -> back to Curve: BOTH drafts stay intact!
        vm.mutateActiveDraft(for: originalPreset, recordUndo: true) { $0.isCurveMode = false }
        vm.mutateActiveDraft(for: originalPreset, recordUndo: true) { $0.fixedTargetSpec = .linked(rpm: 4450) }
        vm.mutateActiveDraft(for: originalPreset, recordUndo: true) { $0.isCurveMode = true }
        await settleLayout(contentView)
        let preservedDraft = vm.draftForCustomPreset(originalPreset)
        try assertTrue(
            Int(preservedDraft.curveSpec.points[1].temperatureC.rounded()) == 62
                && preservedDraft.curveSpec.allowAutoStopBelowMinTemp
                && preservedDraft.fixedTargetSpec == .linked(rpm: 4450),
            "draft: switching between Curve and Fixed modes must preserve edits in BOTH modes"
        )

        // 5. Cmd+Z Undo & Shift+Cmd+Z Redo through PreferencesWindow operate seamlessly on active draft!
        let undoEvent = try makeDraftKeyEvent(characters: "z", modifiers: .command, window: window)
        let redoEvent = try makeDraftKeyEvent(characters: "z", modifiers: [.command, .shift], window: window)
        for _ in 0..<4 {
            try assertTrue(window.performKeyEquivalent(with: undoEvent), "draft-undo: Cmd+Z must return true")
        }
        await settleLayout(contentView)
        try assertTrue(
            vm.draftForCustomPreset(originalPreset).curveSpec == originalCurve.normalized()
                && !vm.hasUnsavedDraftChanges
                && !saveButton.isEnabled,
            "draft-undo: undoing back to saved state must clear hasUnsavedDraftChanges and disable Save"
        )
        try assertTrue(window.performKeyEquivalent(with: redoEvent), "draft-redo: Shift+Cmd+Z must return true")
        await settleLayout(contentView)
        try assertTrue(
            Int(vm.draftForCustomPreset(originalPreset).curveSpec.points[1].temperatureC.rounded()) == 62
                && vm.hasUnsavedDraftChanges
                && saveButton.isEnabled,
            "draft-redo: Shift+Cmd+Z must restore curve edit and re-enable Save"
        )

        // 6. Attempt sidebar navigation away while dirty -> Cancel stays, Don't Save discards, Save persists!
        var promptTriggerCount = 0
        var lastPromptName = ""
        var capturedSave: (@MainActor () -> Void)?
        var capturedDiscard: (@MainActor () -> Void)?
        let originalHandler = vm.onConfirmUnsavedNavigation
        vm.onConfirmUnsavedNavigation = { name, onSave, onDiscard in
            promptTriggerCount += 1
            lastPromptName = name
            capturedSave = onSave
            capturedDiscard = onDiscard
        }
        defer { vm.onConfirmUnsavedNavigation = originalHandler }

        // 6a. Cancel via unified sidebar row click: triggers prompt, stays on Balanced, AND keeps Balanced selected!
        let balancedRowTag = "\(PreferencesSidebarView.presetRowTagPrefix)\(targetID.uuidString)"
        let perfRowTag = "\(PreferencesSidebarView.presetRowTagPrefix)\(FanPreset.performanceSeedPresetID.uuidString)"
        let balancedRow = try findSidebarRowHandler(forTag: balancedRowTag, in: contentView)
        let perfRow = try findSidebarRowHandler(forTag: perfRowTag, in: contentView)
        try assertTrue(
            balancedRow.isRowSelected && !perfRow.isRowSelected,
            "draft-nav(sidebar): expected Balanced selected and Performance unselected"
        )
        perfRow.triggerSingleClickForTesting()
        await settleLayout(contentView)
        try assertTrue(
            promptTriggerCount == 1
                && !lastPromptName.isEmpty
                && vm.selectedDestination == .preset(targetID)
                && vm.hasUnsavedDraftChanges
                && balancedRow.isRowSelected
                && !perfRow.isRowSelected,
            "draft-nav(cancel): Cancel must keep dirty preset AND keep Balanced row selected (prompts=\(promptTriggerCount))"
        )

        // 6b. Request destination (.general) & choose Don't Save: discards draft, navigates to .general, hides Save toolbar item!
        vm.requestSelectDestination(.general)
        try assertTrue(promptTriggerCount == 2, "draft-nav(discard): expected unsaved prompt for .general")
        capturedDiscard?()
        await settleLayout(themeFrame)
        let saveItemOnGeneral = window.toolbar?.items.first {
            $0.itemIdentifier == PreferencesWindowController.savePresetToolbarItemIdentifier
        }
        try assertTrue(
            vm.selectedDestination == .general
                && !vm.hasUnsavedDraftChanges
                && vm.service.presetStore.preset(id: targetID)?.mode == .curve(originalCurve)
                && (saveItemOnGeneral == nil || (saveItemOnGeneral?.isHidden == true && saveItemOnGeneral?.isVisible == false)),
            "draft-nav(discard): Don't Save must discard draft, navigate to .general, hide toolbar Save item & leave disk untouched"
        )

        // 6c. Return to Balanced, edit again, navigate away, choose Save -> persists to disk, navigates & hides Save on Thermal Monitor!
        vm.requestSelectDestination(.preset(targetID))
        await settleLayout(themeFrame)
        vm.mutateActiveDraft(for: originalPreset, recordUndo: true) { $0.curveSpec.points[1].temperatureC = 64 }
        vm.requestSelectDestination(.thermalMonitor)
        try assertTrue(promptTriggerCount == 3 && vm.selectedDestination == .preset(targetID), "draft-nav(save): must prompt before navigating")
        capturedSave?()
        await settleLayout(themeFrame)
        let saveItemOnThermal = window.toolbar?.items.first {
            $0.itemIdentifier == PreferencesWindowController.savePresetToolbarItemIdentifier
        }
        try assertTrue(
            vm.selectedDestination == .thermalMonitor
                && !vm.hasUnsavedDraftChanges
                && Int(vm.service.presetStore.preset(id: targetID)?.mode.curveSpec?.points[1].temperatureC.rounded() ?? 0) == 64
                && (saveItemOnThermal == nil || (saveItemOnThermal?.isHidden == true && saveItemOnThermal?.isVisible == false)),
            "draft-nav(save): Save must persist 64°C to disk, navigate to .thermalMonitor & hide toolbar Save item"
        )

        // 7. Return to Balanced -> Save item reappears beside '+' & Cmd+S persists dirty draft cleanly!
        vm.requestSelectDestination(.preset(targetID))
        await settleLayout(themeFrame)
        let (reattachedSaveItem, reattachedSaveButton) = try locateSaveToolbarControl(in: window, themeFrame: themeFrame, context: "cmdS")
        let updatedSaved = try unwrap(vm.preset(for: targetID), "draft-cmdS: missing updated preset")
        vm.mutateActiveDraft(for: updatedSaved, recordUndo: true) { $0.curveSpec.points[1].temperatureC = 66 }
        await settleLayout(themeFrame)
        try assertTrue(vm.hasUnsavedDraftChanges && reattachedSaveButton.isEnabled, "draft-cmdS: expected dirty draft before Cmd+S")
        let saveEvent = try makeDraftKeyEvent(characters: "s", modifiers: .command, window: window)
        try assertTrue(window.performKeyEquivalent(with: saveEvent), "draft-cmdS: Cmd+S must return true")
        await settleLayout(themeFrame)
        try assertTrue(
            !vm.hasUnsavedDraftChanges
                && !reattachedSaveButton.isEnabled
                && Int(vm.service.presetStore.preset(id: targetID)?.mode.curveSpec?.points[1].temperatureC.rounded() ?? 0) == 66,
            "draft-cmdS: Cmd+S must persist 66°C to disk and clear dirty state"
        )

        // 8. Live localization refresh updates Toolbar Save button title cleanly.
        let prevLang = MacFanCurveL10n.overrideLanguage
        defer { MacFanCurveL10n.overrideLanguage = prevLang }
        for (lang, expectedSaveTitle) in [("en", "Save"), ("zh-Hans", "保存")] {
            MacFanCurveL10n.overrideLanguage = lang
            controller.refreshLocalizedToolbar()
            try assertTrue(
                reattachedSaveItem.label == expectedSaveTitle && reattachedSaveButton.title == expectedSaveTitle,
                "draft-l10n(\(lang)): toolbar Save button expected '\(expectedSaveTitle)', got item='\(reattachedSaveItem.label)', btn='\(reattachedSaveButton.title)'"
            )
        }

        print("PASS [draft-save-workflow]: non-destructive Curve<->Fixed picker, dynamic Save button beside '+', Cmd+Z/Shift+Cmd+Z, Cmd+S, and Save/Discard/Cancel navigation guard verified")
    }

    // MARK: - Helpers

    private static func locateSaveToolbarControl(
        in window: NSWindow,
        themeFrame: NSView,
        context: String
    ) throws -> (NSToolbarItem, NSButton) {
        let saveItem = try unwrap(
            window.toolbar?.items.first { $0.itemIdentifier == PreferencesWindowController.savePresetToolbarItemIdentifier },
            "draft(\(context)): missing Save NSToolbarItem"
        )
        let saveButton = try unwrap(
            findToolbarButton(for: saveItem, in: themeFrame),
            "draft(\(context)): missing Save NSButton in toolbar"
        )
        return (saveItem, saveButton)
    }

    static func findSidebarRowHandler(forTag tag: String, in root: NSView) throws -> SidebarRowInteractionHandling {
        let hitID = "sidebar.hit.\(tag)"
        func walk(_ view: NSView) -> SidebarRowInteractionHandling? {
            if let handler = view as? SidebarRowInteractionHandling,
               handler.rowTagIdentifier == tag || view.identifier?.rawValue == hitID
            {
                return handler
            }
            for sub in view.subviews {
                if let found = walk(sub) { return found }
            }
            return nil
        }
        return try unwrap(walk(root), "missing SidebarRowInteractionHandling view for '\(tag)'")
    }

    private static func findToolbarButton(for item: NSToolbarItem, in root: NSView) -> NSButton? {
        if let button = item.view as? NSButton {
            return button
        }
        func walk(_ view: NSView) -> NSButton? {
            if let btn = view as? NSButton,
               !btn.isHiddenOrHasHiddenAncestor,
               btn.action == item.action,
               btn.target === item.target
            {
                return btn
            }
            for sub in view.subviews {
                if sub is NSSplitView { continue }
                if let found = walk(sub) { return found }
            }
            return nil
        }
        return walk(root)
    }

    private static func makeDraftKeyEvent(
        characters: String,
        modifiers: NSEvent.ModifierFlags,
        window: NSWindow
    ) throws -> NSEvent {
        try unwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: characters == "s" ? 1 : 6
            ),
            "draft: failed to synthesize key event '\(characters)'"
        )
    }
}
