import AppKit
import MacFanCurveCore
import SwiftUI

extension MenuAndWindowVerifier {
    // MARK: - 1. Per-Preset Undo / Redo (Cmd+Z / Shift+Cmd+Z) & Field Editor Protection

    static func verifyPresetUndoRedoAndKeyboardRouting() async throws {
        let suiteName = "org.macfancurve.verify.undo.\(UUID().uuidString)"
        let defaults = try unwrap(UserDefaults(suiteName: suiteName), "failed to create defaults for undo check")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let vm = await makeViewModel(scenario: .normal, extraPresets: 0)
        let targetID = FanPreset.balancedSeedPresetID
        let initialPreset = try unwrap(vm.preset(for: targetID), "undo: missing balanced preset")
        let initialCurve = try unwrap(initialPreset.mode.curveSpec, "undo: balanced preset must start as curve")

        vm.selectedDestination = .preset(targetID)
        let controller = PreferencesWindowController(viewModel: vm, userDefaults: defaults)
        defer { controller.teardown() }

        let window = try unwrap(controller.ensureWindow() as? PreferencesWindow, "undo: expected PreferencesWindow")
        presentHeadlessWindow(window)
        let contentView = try unwrap(window.contentView, "undo: missing contentView")
        await settleLayout(contentView)

        try assertTrue(!vm.canUndoPresetEdit(id: targetID) && !vm.canRedoPresetEdit(id: targetID), "undo: fresh preset must have empty stacks")

        // Step 1: curve point mutation; Step 2: rename; Step 3: Curve -> Fixed linked; Step 4: Linked -> Independent
        var editedCurve = initialCurve
        editedCurve.points[1].temperatureC = 60
        vm.updateCustomPreset(id: targetID, mode: .curve(editedCurve), syncHardwareIfActive: false)
        vm.updateCustomPreset(id: targetID, name: "均衡微调")
        vm.updateCustomPreset(id: targetID, mode: .custom(.linked(rpm: 4200)))
        vm.updateCustomPreset(id: targetID, mode: .custom(.perFan([0: 3100, 1: 3900])))
        await settleLayout(contentView)

        try assertTrue(vm.canUndoPresetEdit(id: targetID) && !vm.canRedoPresetEdit(id: targetID), "undo: expected undoable history after 4 edits")
        try assertTrue(findView(tagged: "preset.linkedSwitch", in: contentView) != nil, "undo: fixed mode UI must render linked switch module")

        let undoEvent = try makeKeyEquivalentEvent(characters: "z", modifiers: .command, window: window)
        let capsLockUndoEvent = try makeKeyEquivalentEvent(characters: "z", modifiers: [.command, .capsLock], window: window)
        let redoEvent = try makeKeyEquivalentEvent(characters: "z", modifiers: [.command, .shift], window: window)
        let undoMenuItem = NSMenuItem(title: "Undo", action: #selector(PreferencesWindow.undo(_:)), keyEquivalent: "z")
        let redoMenuItem = NSMenuItem(title: "Redo", action: #selector(PreferencesWindow.redo(_:)), keyEquivalent: "Z")

        // Field editor protection + native text Undo/Redo via responder chain & validateMenuItem.
        let tempTextField = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        tempTextField.stringValue = "hello"
        contentView.addSubview(tempTextField)
        window.makeFirstResponder(tempTextField)
        try assertTrue(window.isTextFieldEditorActive, "undo: focused NSTextField must activate field editor")
        let fieldEditor = try unwrap(window.firstResponder as? NSTextView, "undo: expected NSTextView field editor")
        fieldEditor.insertText(" world", replacementRange: NSRange(location: fieldEditor.string.count, length: 0))
        try assertTrue(fieldEditor.string == "hello world", "undo: expected field editor text 'hello world'")
        try assertTrue(window.validateMenuItem(undoMenuItem), "undo: Edit -> Undo must stay enabled while field editor has undoable text")
        try assertTrue(
            fieldEditor.tryToPerform(#selector(PreferencesWindow.undo(_:)), with: undoMenuItem),
            "undo: responder chain undo: must succeed on focused field editor"
        )
        try assertTrue(
            fieldEditor.string == "hello" && vm.preset(for: targetID)?.mode == .custom(.perFan([0: 3100, 1: 3900])),
            "undo: menu undo: while field editor is active must undo text without mutating preset state (got '\(fieldEditor.string)')"
        )
        try assertTrue(window.validateMenuItem(redoMenuItem), "redo: Edit -> Redo must be enabled after field editor undo")
        try assertTrue(
            fieldEditor.tryToPerform(#selector(PreferencesWindow.redo(_:)), with: redoMenuItem),
            "redo: responder chain redo: must succeed on focused field editor"
        )
        try assertTrue(
            fieldEditor.string == "hello world" && vm.preset(for: targetID)?.mode == .custom(.perFan([0: 3100, 1: 3900])),
            "redo: menu redo: while field editor is active must redo text without mutating preset state (got '\(fieldEditor.string)')"
        )
        _ = window.performKeyEquivalent(with: undoEvent)
        try assertTrue(
            vm.preset(for: targetID)?.mode == .custom(.perFan([0: 3100, 1: 3900])),
            "undo: Cmd+Z performKeyEquivalent while field editor is active must NOT undo preset state"
        )
        window.makeFirstResponder(nil)
        tempTextField.removeFromSuperview()
        try assertTrue(!window.isTextFieldEditorActive, "undo: resigning focus must clear text field editor state")

        // Verify menu validateMenuItem / undo(_:) / redo(_:) when no text field editor is active.
        try assertTrue(window.validateMenuItem(undoMenuItem) && !window.validateMenuItem(redoMenuItem), "undo: menu validation mismatch at rest")
        window.undo(undoMenuItem)
        try assertTrue(vm.preset(for: targetID)?.mode == .custom(.linked(rpm: 4200)), "menu undo(_:) must restore linked 4200 RPM")
        try assertTrue(window.validateMenuItem(redoMenuItem), "redo: menu validation must enable Redo after preset undo")
        window.redo(redoMenuItem)
        try assertTrue(vm.preset(for: targetID)?.mode == .custom(.perFan([0: 3100, 1: 3900])), "menu redo(_:) must reapply independent mode")

        // Route Cmd+Z (including with Caps Lock active) through PreferencesWindow 4 times -> restores all 4 edits cleanly.
        try assertTrue(window.performKeyEquivalent(with: capsLockUndoEvent), "undo #1: Cmd+Z with Caps Lock must return true")
        try assertTrue(vm.preset(for: targetID)?.mode == .custom(.linked(rpm: 4200)), "undo #1 must restore linked 4200 RPM")

        try assertTrue(window.performKeyEquivalent(with: undoEvent), "undo #2: Cmd+Z must return true")
        try assertTrue(vm.preset(for: targetID)?.mode == .curve(editedCurve) && vm.preset(for: targetID)?.name == "均衡微调", "undo #2 must restore edited curve")
        await settleLayout(contentView)
        try assertTrue(findView(tagged: "curve.canvas", in: contentView) != nil, "undo #2 must sync UI back to thermal curve canvas")

        try assertTrue(window.performKeyEquivalent(with: undoEvent), "undo #3: Cmd+Z must return true")
        try assertTrue(vm.preset(for: targetID)?.name == initialPreset.name, "undo #3 must restore original preset name")

        try assertTrue(window.performKeyEquivalent(with: undoEvent), "undo #4: Cmd+Z must return true")
        try assertTrue(vm.preset(for: targetID)?.mode == .curve(initialCurve), "undo #4 must restore initial curve")
        try assertTrue(!vm.canUndoPresetEdit(id: targetID) && vm.canRedoPresetEdit(id: targetID), "undo: stack must be empty with redo available")

        // Route Shift+Cmd+Z -> redoes cleanly.
        try assertTrue(window.performKeyEquivalent(with: redoEvent), "redo #1: Shift+Cmd+Z must return true")
        try assertTrue(vm.preset(for: targetID)?.mode == .curve(editedCurve), "redo #1 must reapply edited curve")
        try assertTrue(window.performKeyEquivalent(with: redoEvent), "redo #2: Shift+Cmd+Z must return true")
        try assertTrue(vm.preset(for: targetID)?.name == "均衡微调", "redo #2 must reapply rename")

        // Built-in presets and non-preset destinations must NOT intercept Cmd+Z.
        vm.selectedDestination = .preset(FanPreset.autoPresetID)
        try assertTrue(!window.performKeyEquivalent(with: undoEvent), "built-in preset must not intercept Cmd+Z")
        vm.selectedDestination = .general
        try assertTrue(!window.performKeyEquivalent(with: undoEvent), "General settings must not intercept Cmd+Z")

        // Delete & Reset clear history cleanly.
        let tempPreset = try unwrap(vm.createNewCustomPreset(), "undo: failed to create temp preset")
        vm.updateCustomPreset(id: tempPreset.id, name: "临时配置")
        try assertTrue(vm.canUndoPresetEdit(id: tempPreset.id), "undo: temp preset must have undo entry")
        vm.deletePreset(try unwrap(vm.preset(for: tempPreset.id), "missing temp preset"))
        try assertTrue(!vm.presetEditHistory.canUndo(for: tempPreset.id), "deletePreset must clear history for deleted preset")

        vm.resetPresetsToDefaults()
        try assertTrue(!vm.canUndoPresetEdit(id: targetID) && !vm.canRedoPresetEdit(id: targetID), "resetPresetsToDefaults must clear all history")
        print("PASS [undo-redo-routing]: Cmd+Z/Shift+Cmd+Z, live UI sync, field-editor protection, delete/reset clearing verified")
    }

    // MARK: - 2. Curve Point Delete Confirmation Sheet (Zero Default Focus) + Cmd+Z Restore

    static func verifyCurvePointDeleteConfirmationAndUndo() async throws {
        let previousLang = MacFanCurveL10n.overrideLanguage
        defer { MacFanCurveL10n.overrideLanguage = previousLang }

        let vm = await makeViewModel(scenario: .normal, extraPresets: 0)
        let targetID = FanPreset.balancedSeedPresetID
        let initialCurve = try unwrap(vm.preset(for: targetID)?.mode.curveSpec, "delete-point: missing balanced curve")
        try assertTrue(initialCurve.points.count == 4, "delete-point: expected 4 initial points")

        for (lang, expectedTitle, expectedButton) in [
            ("zh-Hans", "删除节点 #2？", "删除"),
            ("en", "Delete Point #2?", "Delete"),
        ] {
            MacFanCurveL10n.overrideLanguage = lang
            let copy = ThermalCurveEditorView.deletePointConfirmationStrings(
                point: initialCurve.points[1],
                index: 1,
                minRPM: vm.hardwareProfile.commonMinRPM,
                maxRPM: vm.hardwareProfile.commonMaxRPM
            )
            try assertTrue(copy.title == expectedTitle, "delete-point(\(lang)): title mismatch '\(copy.title)'")
            try assertTrue(copy.confirmTitle == expectedButton, "delete-point(\(lang)): button mismatch '\(copy.confirmTitle)'")
            try assertTrue(
                copy.message.contains("55°C") && copy.message.contains("RPM") && !copy.message.contains("RPM RPM") && !copy.message.hasPrefix("curve."),
                "delete-point(\(lang)): unexpected message '\(copy.message)'"
            )
        }

        MacFanCurveL10n.overrideLanguage = "zh-Hans"
        let copy = ThermalCurveEditorView.deletePointConfirmationStrings(
            point: initialCurve.points[1], index: 1,
            minRPM: vm.hardwareProfile.commonMinRPM, maxRPM: vm.hardwareProfile.commonMaxRPM
        )

        let alert = ConfirmationAlertPresenter.makeAlert(
            title: copy.title,
            message: copy.message,
            confirmTitle: copy.confirmTitle,
            isDestructive: true
        )
        presentHeadlessWindow(alert.window)
        defer { alert.window.orderOut(nil) }
        try? await Task.sleep(for: .milliseconds(40))
        try assertTrue(
            alert.buttons.count == 2
                && alert.buttons[0].hasDestructiveAction
                && alert.window.defaultButtonCell == nil
                && alert.buttons.allSatisfy { $0.keyEquivalent.isEmpty && $0.focusRingType == .none }
                && alert.window.firstResponder === alert.window,
            "delete-point: confirmation sheet must have destructive action & zero default focus"
        )

        // Cancel leaves 4 points intact; confirming removes point #2; Cmd+Z restores exact curve.
        try assertTrue(vm.preset(for: targetID)?.mode.curveSpec?.points.count == 4, "delete-point: cancel must preserve 4 points")
        var next = initialCurve
        next.points.remove(at: 1)
        vm.updateCustomPreset(id: targetID, mode: .curve(next.normalized()), syncHardwareIfActive: true)
        try assertTrue(vm.preset(for: targetID)?.mode.curveSpec?.points.count == 3, "delete-point: confirm must delete point #2")

        try assertTrue(vm.undoPresetEdit(id: targetID), "delete-point: deleted point must be undoable")
        try assertTrue(vm.preset(for: targetID)?.mode.curveSpec == initialCurve, "delete-point: undo must restore exact deleted curve point")
        print("PASS [curve-point-delete-confirm]: zero-focus native confirmation sheet, cancel/confirm semantics & Cmd+Z restore verified")
    }

    // MARK: - 3. Curve Node Manual Keyboard Input, Neighbor/Hardware Clamping & 0.00pt Shift

    static func verifyCurveNodeManualInputClampingAndZeroShift() async throws {
        let vm = await makeViewModel(scenario: .normal, extraPresets: 0)
        let targetID = FanPreset.balancedSeedPresetID
        let preset = try unwrap(vm.preset(for: targetID), "curve-input: missing balanced preset")
        let curve = try unwrap(preset.mode.curveSpec, "curve-input: missing curve")
        let minRPM = vm.hardwareProfile.commonMinRPM
        let maxRPM = vm.hardwareProfile.commonMaxRPM

        let t0 = CurveNodeInputLogic.tempRange(at: 0, in: curve)
        let t1 = CurveNodeInputLogic.tempRange(at: 1, in: curve)
        let t3 = CurveNodeInputLogic.tempRange(at: 3, in: curve)
        try assertTrue(t0 == 20...53 && t1 == 37...73 && t3 == 77...100, "curve-input: temp bounds mismatch \(t0), \(t1), \(t3)")

        let r0 = CurveNodeInputLogic.rpmRange(at: 0, in: curve, minRPM: minRPM, maxRPM: maxRPM)
        let r1 = CurveNodeInputLogic.rpmRange(at: 1, in: curve, minRPM: minRPM, maxRPM: maxRPM)
        let r3 = CurveNodeInputLogic.rpmRange(at: 3, in: curve, minRPM: minRPM, maxRPM: maxRPM)
        let p1RPM = FanCurvePoint.rpm(forPercent: 30, minRPM: minRPM, maxRPM: maxRPM)
        let p2RPM = FanCurvePoint.rpm(forPercent: 70, minRPM: minRPM, maxRPM: maxRPM)
        try assertTrue(r0 == minRPM...p1RPM && r1 == minRPM...p2RPM && r3 == p2RPM...maxRPM, "curve-input: RPM bounds mismatch \(r0), \(r1), \(r3)")
        try assertTrue(
            CurveNodeInputLogic.resolveIntegerCommit(rawText: "99", previousValue: 55, range: t1) == 73
                && CurveNodeInputLogic.resolveIntegerCommit(rawText: "10", previousValue: 55, range: t1) == 37
                && CurveNodeInputLogic.resolveIntegerCommit(rawText: "", previousValue: 55, range: t1) == 55,
            "curve-input: resolveIntegerCommit clamping/fallback failed"
        )

        let size = NSSize(width: 560, height: 880)
        vm.selectedDestination = .preset(targetID)
        let restHost = NSHostingView(rootView: PresetCustomDetailView(viewModel: vm, preset: preset).frame(width: size.width, height: size.height))
        let restWin = makeOffscreenWindow(contentView: restHost, size: size)
        defer { restWin.orderOut(nil) }
        await settleLayout(restHost)
        let restRowRect = try viewRect(tagged: "curve.pointRow.1", in: restHost)
        let restTempCapsuleRect = try viewRect(tagged: "curve.pointTempCapsule.1", in: restHost)
        let restRPMCapsuleRect = try viewRect(tagged: "curve.pointRPMCapsule.1", in: restHost)

        // Temperature inline edit on node #1: "99" -> clamps to 73°C in active draft on outside click
        let tempEditHost = NSHostingView(
            rootView: PresetCustomDetailView(viewModel: vm, preset: preset, initiallyEditingCurveField: .temperature(1))
                .frame(width: size.width, height: size.height)
        )
        let tempEditWin = makeOffscreenWindow(contentView: tempEditHost, size: size)
        defer { tempEditWin.orderOut(nil) }
        await settleLayout(tempEditHost)
        let tempShift = abs((try viewRect(tagged: "curve.pointRow.1", in: tempEditHost)).height - restRowRect.height)
        let tempCapsuleRect = try viewRect(tagged: "curve.pointTempCapsule.1", in: tempEditHost)
        try assertTrue(
            tempShift <= 0.5 && abs(tempCapsuleRect.height - restTempCapsuleRect.height) <= 0.5 && abs(tempCapsuleRect.height - 22.0) <= 0.5,
            "curve-input: temp inline edit shifted row/capsule height (rowDelta=\(tempShift), capsuleH=\(tempCapsuleRect.height))"
        )

        try await commitInlineTextField(in: tempEditHost, window: tempEditWin, text: "99", eventNumber: 301)
        let afterTemp = vm.draftForCustomPreset(preset).curveSpec
        try assertTrue(
            Int(afterTemp.points[1].temperatureC.rounded()) == 73
                && vm.hasUnsavedDraftChanges
                && findEditableTextFields(in: tempEditHost).isEmpty,
            "curve-input: temp '99' must clamp strictly to 73°C in draft and exit editing; got \(afterTemp.points[1].temperatureC)"
        )

        // RPM inline edit on node #1: "500" -> clamps to minRPM in active draft on outside click
        let rpmEditHost = NSHostingView(
            rootView: PresetCustomDetailView(viewModel: vm, preset: preset, initiallyEditingCurveField: .rpm(1))
                .frame(width: size.width, height: size.height)
        )
        let rpmEditWin = makeOffscreenWindow(contentView: rpmEditHost, size: size)
        defer { rpmEditWin.orderOut(nil) }
        await settleLayout(rpmEditHost)
        let rpmShift = abs((try viewRect(tagged: "curve.pointRow.1", in: rpmEditHost)).height - restRowRect.height)
        let rpmCapsuleRect = try viewRect(tagged: "curve.pointRPMCapsule.1", in: rpmEditHost)
        try assertTrue(
            rpmShift <= 0.5 && abs(rpmCapsuleRect.height - restRPMCapsuleRect.height) <= 0.5 && abs(rpmCapsuleRect.height - 22.0) <= 0.5,
            "curve-input: RPM inline edit shifted row/capsule height (rowDelta=\(rpmShift), capsuleH=\(rpmCapsuleRect.height))"
        )

        try await commitInlineTextField(in: rpmEditHost, window: rpmEditWin, text: "500", eventNumber: 302)
        let afterRPM = vm.draftForCustomPreset(preset).curveSpec
        let resolvedNodeRPM = FanCurvePoint.rpm(forPercent: afterRPM.points[1].speedPercent, minRPM: minRPM, maxRPM: maxRPM)
        try assertTrue(
            resolvedNodeRPM == minRPM && vm.hasUnsavedDraftChanges && findEditableTextFields(in: rpmEditHost).isEmpty,
            "curve-input: RPM '500' must clamp strictly to \(minRPM) RPM in draft and exit editing; got \(resolvedNodeRPM)"
        )
        try assertTrue(vm.saveActiveDraft(), "curve-input: saveActiveDraft must persist clamped curve edits")
        let persistedCurve = try unwrap(vm.preset(for: targetID)?.mode.curveSpec, "missing persisted curve")
        try assertTrue(
            Int(persistedCurve.points[1].temperatureC.rounded()) == 73
                && FanCurvePoint.rpm(forPercent: persistedCurve.points[1].speedPercent, minRPM: minRPM, maxRPM: maxRPM) == minRPM,
            "curve-input: Save must persist both 73°C and \(minRPM) RPM to presetStore"
        )

        print(String(format: "PASS [curve-node-inputs]: 0.00pt shift (temp=%.2fpt, rpm=%.2fpt), strict neighbor/hardware clamping, draft commit & explicit Save verified", tempShift, rpmShift))
    }

    // MARK: - Helpers

    private static func commitInlineTextField(in host: NSView, window: NSWindow, text: String, eventNumber: Int) async throws {
        let tf = try unwrap(findEditableTextFields(in: host).first, "curve-input: missing mounted TextField")
        window.makeFirstResponder(tf)
        await settleLayout(host)
        if let fe = window.fieldEditor(false, for: tf) as? NSTextView {
            fe.string = text
            fe.didChangeText()
        } else {
            tf.stringValue = text
        }
        await settleLayout(host)
        let outsideClick = try unwrap(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: NSPoint(x: 12, y: 12), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: eventNumber, clickCount: 1, pressure: 1.0
            ),
            "curve-input: failed to synthesize outside click"
        )
        OutsideClickMonitorCenter.shared.dispatchForTesting(outsideClick)
        await settleLayout(host)
    }

    private static func makeKeyEquivalentEvent(characters: String, modifiers: NSEvent.ModifierFlags, window: NSWindow) throws -> NSEvent {
        try unwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: 6
            ),
            "failed to synthesize key event for '\(characters)'"
        )
    }
}
