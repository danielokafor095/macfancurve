import AppKit
import MacFanCurveCore
import SwiftUI

extension MenuAndWindowVerifier {
    // MARK: - v1.2.8 Dynamic Save Toolbar Visibility & macOS Settings UI

    static func verifyV128SettingsUI() async throws {
        let suiteName = "org.macfancurve.verify.v128.\(UUID().uuidString)"
        let defaults = try unwrap(UserDefaults(suiteName: suiteName), "v128: failed to create isolated defaults")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let vm = await makeViewModel(scenario: .normal, extraPresets: 0)
        let controller = PreferencesWindowController(viewModel: vm, userDefaults: defaults)
        defer { controller.teardown() }

        let window = controller.ensureWindow()
        presentHeadlessWindow(window)
        let contentView = try unwrap(window.contentView, "v128: missing contentView")
        let themeFrame = try unwrap(contentView.superview, "v128: missing NSThemeFrame")
        await settleLayout(themeFrame)
        controller.attachAndRestoreSidebarIfNeeded()
        await settleLayout(themeFrame)

        // 1. Verify Toolbar Save button is PRESENT left of '+' on custom strategy pages,
        //    and ABSENT on General, Thermal Monitor, System Control (auto), and Full Blast!
        let expectedSaveVisibility: [(label: String, dest: PreferencesDestination, expectSave: Bool)] = [
            ("balanced-curve", .preset(FanPreset.balancedSeedPresetID), true),
            ("general", .general, false),
            ("thermal-monitor", .thermalMonitor, false),
            ("builtin-auto", .preset(FanPreset.autoPresetID), false),
            ("builtin-fullblast", .preset(FanPreset.fullBlastPresetID), false),
            ("silent-curve", .preset(FanPreset.lightSeedPresetID), true),
        ]
        for entry in expectedSaveVisibility {
            vm.selectedDestination = entry.dest
            await settleLayout(themeFrame)
            let items = window.toolbar?.items ?? []
            let saveIndex = items.firstIndex { $0.itemIdentifier == PreferencesWindowController.savePresetToolbarItemIdentifier }
            let plusIndex = items.firstIndex { $0.itemIdentifier == PreferencesWindowController.newPresetToolbarItemIdentifier }
            let pIdx = try unwrap(plusIndex, "v128-toolbar(\(entry.label)): '+' item must stay present on fan-equipped Macs")
            try assertTrue(!items[pIdx].isHidden && items[pIdx].isVisible, "v128-toolbar(\(entry.label)): '+' item must stay visible")
            if entry.expectSave {
                let sIdx = try unwrap(saveIndex, "v128-toolbar(\(entry.label)): Save button must be PRESENT on custom strategy page")
                let saveItem = items[sIdx]
                try assertTrue(
                    !saveItem.isHidden && saveItem.isVisible && sIdx == pIdx - 1,
                    "v128-toolbar(\(entry.label)): Save button must be visible directly left of '+' (hidden=\(saveItem.isHidden), visible=\(saveItem.isVisible), saveIdx=\(sIdx), plusIdx=\(pIdx))"
                )
            } else {
                let saveHidden = saveIndex.map { items[$0].isHidden && !items[$0].isVisible } ?? true
                try assertTrue(
                    saveHidden,
                    "v128-toolbar(\(entry.label)): Save button must be HIDDEN on non-editable page"
                )
            }
        }

        // 2. Verify Built-in Auto page uses "系统控制" & keeps plain text live-status title without icon badge.
        vm.selectedDestination = .preset(FanPreset.autoPresetID)
        await settleLayout(contentView)
        try assertTrue(
            renderedTagText("preset.header.title", in: contentView) == "系统控制",
            "v128-builtin: expected '系统控制' header title"
        )
        try assertTrue(
            findView(tagged: "preset.builtin.liveStatusTitle", in: contentView) != nil,
            "v128-builtin: missing plain-text live status title"
        )

        // 3. Verify General Settings 3-group layout (Display & Language, Startup, Safety),
        //    absence of removed Chip Info card, right-aligned Reset button below Safety card,
        //    and smooth animated Startup toggle expansion/collapse (false -> true -> requiresApproval -> false).
        try await verifyGeneralSettingsLayoutAndStartupTransitions(vm: vm, window: window, contentView: contentView)

        // 4. Verify Sidebar geometry: top telemetry card is NON-CLICKABLE above presetsList,
        //    and BOTH Thermal Monitor + General rows are pinned at the bottom below presetsList (thermal directly above general, both h >= 32pt).
        let telemetryRect = try viewRect(tagged: "sidebar.telemetry.dualFan", in: contentView)
        let presetsListRect = try viewRect(tagged: "sidebar.presetsList", in: contentView)
        let pinnedFooterRect = try viewRect(tagged: "sidebar.pinnedFooter", in: contentView).insetBy(dx: -2, dy: -2)
        let thermalRowRect = try viewRect(tagged: "sidebar.item.thermalMonitor", in: contentView)
        let generalRowRect = try viewRect(tagged: "sidebar.item.general", in: contentView)
        try assertNoInteractiveSidebarRow(overlapping: telemetryRect, in: contentView, context: "v128-sidebar-telemetry")
        let telemetryAbovePresets = contentView.isFlipped
            ? (telemetryRect.maxY <= presetsListRect.minY + 12.0)
            : (telemetryRect.minY >= presetsListRect.maxY - 12.0)
        let thermalBelowPresetsAndAboveGeneral = contentView.isFlipped
            ? (thermalRowRect.minY >= presetsListRect.maxY - 1.0 && thermalRowRect.maxY <= generalRowRect.minY + 1.0)
            : (thermalRowRect.maxY <= presetsListRect.minY + 1.0 && thermalRowRect.minY >= generalRowRect.maxY - 1.0)
        try assertTrue(
            telemetryAbovePresets
                && !telemetryRect.intersects(thermalRowRect)
                && pinnedFooterRect.contains(thermalRowRect)
                && pinnedFooterRect.contains(generalRowRect)
                && thermalBelowPresetsAndAboveGeneral
                && thermalRowRect.height >= 32.0
                && generalRowRect.height >= 32.0,
            "v128-sidebar: non-clickable telemetry must sit above presetsList and bottom-pinned thermalMonitor/general (h>=32pt) must sit below presetsList (telemetry=\(telemetryRect), presets=\(presetsListRect), thermal=\(thermalRowRect), general=\(generalRowRect))"
        )

        // 5. Regression check: ALL MacSettingsPopUpPicker dropdowns wire native NSMenuItem actions & keep single exact ✓ checkmark!
        try await verifyMacSettingsPopUpCheckmarks(
            vm: vm,
            window: window,
            contentView: contentView
        )

        print("PASS [v128-settings-ui]: dynamic Save toolbar visibility, System Control built-in card, General 3-group layout (no Chip Info card) + Startup expand/collapse transition, bottom-pinned Thermal Monitor/General sidebar & MacSettingsPopUpPicker single-checkmark invariants verified")
    }

    // MARK: - General Settings 3-Group Layout & Animated Startup Toggle Verification (v1.3.4)

    private static func verifyGeneralSettingsLayoutAndStartupTransitions(
        vm: MacFanCurveViewModel,
        window: NSWindow,
        contentView: NSView
    ) async throws {
        vm.selectedDestination = .general
        await settleLayout(contentView)

        try assertTrue(
            findView(tagged: "settings.device.chip", in: contentView) == nil
                && findView(tagged: "settings.section.display_language", in: contentView) != nil
                && findView(tagged: "settings.section.startup", in: contentView) != nil
                && findView(tagged: "settings.section.behavior", in: contentView) == nil,
            "v128-general: expected Display & Language + Startup headers, zero legacy System Behavior header, and removed settings.device.chip absent"
        )

        let startupCollapsedRect = try viewRect(tagged: "settings.card.startup", in: contentView)
        let safetyCollapsedRect = try viewRect(tagged: "settings.card.safety", in: contentView)
        let resetCollapsedRect = try viewRect(tagged: "settings.resetDefaultsButton", in: contentView)
        let footerCollapsedRect = try viewRect(tagged: "settings.versionFooter", in: contentView)
        let isFlipped = contentView.isFlipped
        func isBelow(_ lower: NSRect, _ upper: NSRect) -> Bool {
            isFlipped ? (lower.minY >= upper.maxY - 1.0) : (lower.maxY <= upper.minY + 1.0)
        }
        func verticalDelta(_ after: NSRect, _ before: NSRect) -> CGFloat {
            isFlipped ? (after.minY - before.minY) : (before.maxY - after.maxY)
        }

        try assertTrue(
            !safetyCollapsedRect.intersects(resetCollapsedRect)
                && isBelow(safetyCollapsedRect, startupCollapsedRect)
                && isBelow(resetCollapsedRect, safetyCollapsedRect)
                && isBelow(footerCollapsedRect, resetCollapsedRect)
                && abs(resetCollapsedRect.maxX - safetyCollapsedRect.maxX) <= 3.0,
            "v128-general: expected Startup -> Safety -> right-aligned Reset -> Footer order (startup=\(startupCollapsedRect), safety=\(safetyCollapsedRect), reset=\(resetCollapsedRect), footer=\(footerCollapsedRect))"
        )
        try assertTrue(
            !vm.launchAtLoginState.isEnabled
                && findView(tagged: "settings.hideWindowOnLoginToggle", in: contentView) == nil
                && findView(tagged: "settings.loginApprovalHint", in: contentView) == nil,
            "v128-general: silent-login row and approval hint must be hidden when launchAtLoginState is disabled"
        )

        // Toggle Launch at Login ON -> silent-login row expands cleanly inside clipped Startup card, shifting lower items down in unison.
        vm.toggleLaunchAtLogin(true)
        try? await Task.sleep(for: .milliseconds(320))
        await settleLayout(contentView)

        let startupExpandedRect = try viewRect(tagged: "settings.card.startup", in: contentView)
        let hideToggleRect = try viewRect(tagged: "settings.hideWindowOnLoginToggle", in: contentView)
        let safetyExpandedRect = try viewRect(tagged: "settings.card.safety", in: contentView)
        let resetExpandedRect = try viewRect(tagged: "settings.resetDefaultsButton", in: contentView)
        let footerExpandedRect = try viewRect(tagged: "settings.versionFooter", in: contentView)
        let heightDelta = startupExpandedRect.height - startupCollapsedRect.height

        try assertTrue(
            vm.launchAtLoginState.isEnabled
                && findView(tagged: "settings.hideWindowOnLoginCaption", in: contentView) != nil
                && heightDelta > 35.0
                && startupExpandedRect.insetBy(dx: -1, dy: -1).contains(hideToggleRect)
                && isBelow(safetyExpandedRect, startupExpandedRect)
                && isBelow(resetExpandedRect, safetyExpandedRect)
                && isBelow(footerExpandedRect, resetExpandedRect)
                && abs(verticalDelta(safetyExpandedRect, safetyCollapsedRect) - heightDelta) <= 2.5
                && abs(verticalDelta(resetExpandedRect, resetCollapsedRect) - heightDelta) <= 2.5
                && abs(verticalDelta(footerExpandedRect, footerCollapsedRect) - heightDelta) <= 2.5,
            "v128-general: enabling launchAtLogin must expand Startup card and shift Safety/Reset/Footer smoothly (delta=\(heightDelta), startup=\(startupExpandedRect), hide=\(hideToggleRect), safety=\(safetyExpandedRect))"
        )

        // Requires-approval state -> approval hint expands inside Startup card while silent-login row hides.
        vm.launchAtLoginState = .requiresApproval
        try? await Task.sleep(for: .milliseconds(320))
        await settleLayout(contentView)
        let startupApprovalRect = try viewRect(tagged: "settings.card.startup", in: contentView)
        let approvalHintRect = try viewRect(tagged: "settings.loginApprovalHint", in: contentView)
        try assertTrue(
            findView(tagged: "settings.hideWindowOnLoginToggle", in: contentView) == nil
                && startupApprovalRect.insetBy(dx: -1, dy: -1).contains(approvalHintRect),
            "v128-general: .requiresApproval must show approval hint inside Startup card and hide silent-login row"
        )

        // Toggle Launch at Login OFF -> card collapses cleanly back to original height and lower items return.
        vm.toggleLaunchAtLogin(false)
        try? await Task.sleep(for: .milliseconds(320))
        await settleLayout(contentView)

        let startupRestoredRect = try viewRect(tagged: "settings.card.startup", in: contentView)
        let safetyRestoredRect = try viewRect(tagged: "settings.card.safety", in: contentView)
        let resetRestoredRect = try viewRect(tagged: "settings.resetDefaultsButton", in: contentView)
        try assertTrue(
            !vm.launchAtLoginState.isEnabled
                && findView(tagged: "settings.hideWindowOnLoginToggle", in: contentView) == nil
                && findView(tagged: "settings.loginApprovalHint", in: contentView) == nil
                && abs(startupRestoredRect.height - startupCollapsedRect.height) <= 1.5
                && abs(verticalDelta(safetyRestoredRect, safetyCollapsedRect)) <= 1.5
                && abs(verticalDelta(resetRestoredRect, resetCollapsedRect)) <= 1.5
                && !(window.firstResponder is NSText) && !(window.firstResponder is NSControl),
            "v128-general: disabling launchAtLogin must collapse Startup card cleanly with zero focus ring (restored=\(startupRestoredRect), baseline=\(startupCollapsedRect))"
        )

        // Static guard: PreferencesGeneralView respects Reduce Motion and keeps zero 2s liveTelemetry subscriptions.
        let generalPath = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("PreferencesGeneralView.swift")
        let generalSource = try String(contentsOf: generalPath, encoding: .utf8)
        try assertTrue(
            generalSource.contains("accessibilityReduceMotion")
                && generalSource.contains(".animation(startupTransitionAnimation, value: viewModel.launchAtLoginState)")
                && generalSource.contains(".transition(expandRowTransition)")
                && !generalSource.contains("liveTelemetry")
                && !generalSource.contains("settings.device.chip"),
            "v128-general: PreferencesGeneralView must keep Reduce Motion animated Startup transition, zero liveTelemetry reads, and zero Chip Info card"
        )
    }

    // MARK: - MacSettingsPopUpPicker Native Action & Single-Checkmark Regression Verification

    private static func verifyMacSettingsPopUpCheckmarks(
        vm: MacFanCurveViewModel,
        window: NSWindow,
        contentView: NSView
    ) async throws {
        let savedOverride = MacFanCurveL10n.overrideLanguage
        defer {
            MacFanCurveL10n.overrideLanguage = savedOverride
        }

        // 5a. Control Mode (调控模式) & Sensor Source (温度源) on custom preset page (Balanced).
        vm.selectedDestination = .preset(FanPreset.balancedSeedPresetID)
        await settleLayout(contentView)

        let zhModeTitles = ["温控曲线", "固定转速"]
        let zhSensorTitles = ThermalCurveSource.allCases.map(\.localizedTitle)

        let modePopUp = try locatePopUpButton(matchingTitles: zhModeTitles, in: contentView, context: "popup-mode-init")
        try assertPopUpCheckmarkInvariant(modePopUp, expectedIndex: 0, expectedTitles: zhModeTitles, context: "popup-mode-init")

        let sensorPopUp = try locatePopUpButton(matchingTitles: zhSensorTitles, in: contentView, context: "popup-sensor-init")
        try assertPopUpCheckmarkInvariant(sensorPopUp, expectedIndex: 0, expectedTitles: zhSensorTitles, context: "popup-sensor-init")

        // Sensor Source: user-click simulation -> native menu item action -> Cmd+Z Undo -> Discard.
        sensorPopUp.selectItem(at: 1)
        sensorPopUp.sendAction(sensorPopUp.action, to: sensorPopUp.target)
        await settleLayout(contentView)
        let sensorAfterClick = try locatePopUpButton(matchingTitles: zhSensorTitles, in: contentView, context: "popup-sensor-click")
        try assertPopUpCheckmarkInvariant(sensorAfterClick, expectedIndex: 1, expectedTitles: zhSensorTitles, context: "popup-sensor-click")

        sensorAfterClick.menu?.performActionForItem(at: 2)
        await settleLayout(contentView)
        let sensorAfterNativeAction = try locatePopUpButton(matchingTitles: zhSensorTitles, in: contentView, context: "popup-sensor-native-action")
        try assertPopUpCheckmarkInvariant(sensorAfterNativeAction, expectedIndex: 2, expectedTitles: zhSensorTitles, context: "popup-sensor-native-action")

        let undoKey = try makePopUpKeyEvent(characters: "z", modifiers: .command, window: window)
        let redoKey = try makePopUpKeyEvent(characters: "z", modifiers: [.command, .shift], window: window)
        try assertTrue(window.performKeyEquivalent(with: undoKey), "popup-sensor-undo: Cmd+Z must return true")
        await settleLayout(contentView)
        let sensorAfterUndo = try locatePopUpButton(matchingTitles: zhSensorTitles, in: contentView, context: "popup-sensor-undo")
        try assertPopUpCheckmarkInvariant(sensorAfterUndo, expectedIndex: 1, expectedTitles: zhSensorTitles, context: "popup-sensor-undo")

        vm.discardActiveDraft()
        await settleLayout(contentView)
        let sensorAfterDiscard = try locatePopUpButton(matchingTitles: zhSensorTitles, in: contentView, context: "popup-sensor-discard")
        try assertPopUpCheckmarkInvariant(sensorAfterDiscard, expectedIndex: 0, expectedTitles: zhSensorTitles, context: "popup-sensor-discard")

        // Control Mode: user-click simulation (Curve -> Fixed Speed), pre-popup state repair, Cmd+Z Undo, Shift+Cmd+Z Redo, native menu item action, preset switch, and Discard!
        let modeBeforeClick = try locatePopUpButton(matchingTitles: zhModeTitles, in: contentView, context: "popup-mode-before-click")
        modeBeforeClick.selectItem(at: 1)
        modeBeforeClick.sendAction(modeBeforeClick.action, to: modeBeforeClick.target)
        await settleLayout(contentView)
        try assertTrue(
            findView(tagged: "fixed.card.speed", in: contentView) != nil && vm.hasUnsavedDraftChanges,
            "popup-mode-click: switching Control Mode to Fixed Speed must display fixed card and mark draft dirty"
        )
        let modeAfterClick = try locatePopUpButton(matchingTitles: zhModeTitles, in: contentView, context: "popup-mode-after-click")
        try assertPopUpCheckmarkInvariant(modeAfterClick, expectedIndex: 1, expectedTitles: zhModeTitles, context: "popup-mode-after-click")

        // Verify HoverTrackingPopUpButton.applySelectedIndexState() (invoked in mouseDown before super.mouseDown) repairs any stale checkmark state.
        let hoverModePopUp = try unwrap(modeAfterClick as? HoverTrackingPopUpButton, "popup-mode-repair: expected HoverTrackingPopUpButton")
        hoverModePopUp.menu?.items[0].state = .on
        hoverModePopUp.menu?.items[1].state = .off
        hoverModePopUp.applySelectedIndexState()
        try assertPopUpCheckmarkInvariant(hoverModePopUp, expectedIndex: 1, expectedTitles: zhModeTitles, context: "popup-mode-mouseDown-repair")

        // Cmd+Z Undo back to Thermal Curve (index 0), Shift+Cmd+Z Redo back to Fixed Speed (index 1).
        try assertTrue(window.performKeyEquivalent(with: undoKey), "popup-mode-undo: Cmd+Z must return true")
        await settleLayout(contentView)
        let modeAfterUndo = try locatePopUpButton(matchingTitles: zhModeTitles, in: contentView, context: "popup-mode-undo")
        try assertPopUpCheckmarkInvariant(modeAfterUndo, expectedIndex: 0, expectedTitles: zhModeTitles, context: "popup-mode-undo")

        try assertTrue(window.performKeyEquivalent(with: redoKey), "popup-mode-redo: Shift+Cmd+Z must return true")
        await settleLayout(contentView)
        let modeAfterRedo = try locatePopUpButton(matchingTitles: zhModeTitles, in: contentView, context: "popup-mode-redo")
        try assertPopUpCheckmarkInvariant(modeAfterRedo, expectedIndex: 1, expectedTitles: zhModeTitles, context: "popup-mode-redo")

        // Real native NSMenuItem action dispatch through TransparentPopUpButtonCell -> NSPopUpButtonCell._popUpItemAction:
        modeAfterRedo.menu?.performActionForItem(at: 0)
        await settleLayout(contentView)
        let modeAfterNativeCurve = try locatePopUpButton(matchingTitles: zhModeTitles, in: contentView, context: "popup-mode-native-curve")
        try assertPopUpCheckmarkInvariant(modeAfterNativeCurve, expectedIndex: 0, expectedTitles: zhModeTitles, context: "popup-mode-native-curve")

        modeAfterNativeCurve.menu?.performActionForItem(at: 1)
        await settleLayout(contentView)
        let modeAfterNativeFixed = try locatePopUpButton(matchingTitles: zhModeTitles, in: contentView, context: "popup-mode-native-fixed")
        try assertPopUpCheckmarkInvariant(modeAfterNativeFixed, expectedIndex: 1, expectedTitles: zhModeTitles, context: "popup-mode-native-fixed")

        vm.discardActiveDraft()
        await settleLayout(contentView)
        let modeAfterDiscard = try locatePopUpButton(matchingTitles: zhModeTitles, in: contentView, context: "popup-mode-discard")
        try assertPopUpCheckmarkInvariant(modeAfterDiscard, expectedIndex: 0, expectedTitles: zhModeTitles, context: "popup-mode-discard")

        // 5b. Menu Bar Style (菜单栏样式) & Display Language (显示语言) on General page.
        vm.selectedDestination = .general
        await settleLayout(contentView)

        let zhMenuBarTitles = ["仅图标", "风扇转速", "核心温度", "转速与温度"]
        let enMenuBarTitles = ["Icon Only", "Fan Speed", "Core Temperature", "Speed & Temp"]

        let menuBarPopUp = try locatePopUpButton(matchingTitles: zhMenuBarTitles, in: contentView, context: "popup-menubar-init")
        try assertPopUpCheckmarkInvariant(menuBarPopUp, expectedIndex: 0, expectedTitles: zhMenuBarTitles, context: "popup-menubar-init")

        menuBarPopUp.selectItem(at: 1)
        menuBarPopUp.sendAction(menuBarPopUp.action, to: menuBarPopUp.target)
        try? await Task.sleep(for: .milliseconds(60))
        await settleLayout(contentView)
        let menuBarAfterRPM = try locatePopUpButton(matchingTitles: zhMenuBarTitles, in: contentView, context: "popup-menubar-rpm")
        try assertPopUpCheckmarkInvariant(menuBarAfterRPM, expectedIndex: 1, expectedTitles: zhMenuBarTitles, context: "popup-menubar-rpm")

        menuBarAfterRPM.menu?.performActionForItem(at: 0)
        try? await Task.sleep(for: .milliseconds(60))
        await settleLayout(contentView)
        let menuBarRestored = try locatePopUpButton(matchingTitles: zhMenuBarTitles, in: contentView, context: "popup-menubar-restore")
        try assertPopUpCheckmarkInvariant(menuBarRestored, expectedIndex: 0, expectedTitles: zhMenuBarTitles, context: "popup-menubar-restore")

        // Display Language cycle: .system (0) -> .english (3) -> .simplifiedChinese (1) -> .system (0).
        let nativeAutonyms = ["简体中文", "繁體中文", "English", "日本語", "한국어", "Deutsch", "Français", "Español"]
        let zhLanguageTitles = ["跟随系统"] + nativeAutonyms
        let enLanguageTitles = ["Follow System"] + nativeAutonyms

        let langInitial = try locatePopUpButton(matchingTitles: zhLanguageTitles, in: contentView, context: "popup-lang-init")
        try assertPopUpCheckmarkInvariant(langInitial, expectedIndex: 0, expectedTitles: zhLanguageTitles, context: "popup-lang-init")

        langInitial.selectItem(at: 3)
        langInitial.sendAction(langInitial.action, to: langInitial.target)
        try? await Task.sleep(for: .milliseconds(90))
        await settleLayout(contentView)
        let langEnglish = try locatePopUpButton(matchingTitles: enLanguageTitles, in: contentView, context: "popup-lang-en")
        try assertPopUpCheckmarkInvariant(langEnglish, expectedIndex: 3, expectedTitles: enLanguageTitles, context: "popup-lang-en")
        let menuBarEnglish = try locatePopUpButton(matchingTitles: enMenuBarTitles, in: contentView, context: "popup-menubar-en")
        try assertPopUpCheckmarkInvariant(menuBarEnglish, expectedIndex: 0, expectedTitles: enMenuBarTitles, context: "popup-menubar-en")

        langEnglish.menu?.performActionForItem(at: 1)
        try? await Task.sleep(for: .milliseconds(90))
        await settleLayout(contentView)
        let langChinese = try locatePopUpButton(matchingTitles: zhLanguageTitles, in: contentView, context: "popup-lang-zh")
        try assertPopUpCheckmarkInvariant(langChinese, expectedIndex: 1, expectedTitles: zhLanguageTitles, context: "popup-lang-zh")

        langChinese.selectItem(at: 0)
        langChinese.sendAction(langChinese.action, to: langChinese.target)
        try? await Task.sleep(for: .milliseconds(90))
        await settleLayout(contentView)
        let systemLanguageTitles = AppLanguagePreference.allCases.map(\.localizedTitle)
        let langSystem = try locatePopUpButton(matchingTitles: systemLanguageTitles, in: contentView, context: "popup-lang-system")
        try assertPopUpCheckmarkInvariant(langSystem, expectedIndex: 0, expectedTitles: systemLanguageTitles, context: "popup-lang-system")

        try assertTrue(!NSApp.isActive, "popup-checkmarks: must remain strictly headless (!NSApp.isActive)")
        try assertTrue(
            !(window.firstResponder is NSText) && !(window.firstResponder is NSControl),
            "popup-checkmarks: dropdown state checks must never create a focus ring (\(String(describing: window.firstResponder)))"
        )
    }

    private static func locatePopUpButton(
        matchingTitles expectedTitles: [String],
        in root: NSView,
        context: String
    ) throws -> NSPopUpButton {
        var found: [NSPopUpButton] = []
        func walk(_ view: NSView) {
            if let popUp = view as? NSPopUpButton, !popUp.isHiddenOrHasHiddenAncestor {
                found.append(popUp)
            }
            for sub in view.subviews {
                walk(sub)
            }
        }
        walk(root)
        return try unwrap(
            found.first { ($0.menu?.items.map(\.title) ?? []) == expectedTitles },
            "\(context): missing NSPopUpButton with titles \(expectedTitles); found \(found.map { $0.menu?.items.map(\.title) ?? [] })"
        )
    }

    private static func assertPopUpCheckmarkInvariant(
        _ popUp: NSPopUpButton,
        expectedIndex: Int,
        expectedTitles: [String],
        context: String
    ) throws {
        let cell = try unwrap(popUp.cell as? NSPopUpButtonCell, "\(context): expected NSPopUpButtonCell")
        try assertTrue(cell.altersStateOfSelectedItem, "\(context): altersStateOfSelectedItem must be true")

        let items = try unwrap(popUp.menu?.items, "\(context): missing popUp.menu")
        try assertTrue(
            items.map(\.title) == expectedTitles,
            "\(context): menu titles mismatch (expected=\(expectedTitles), got=\(items.map(\.title)))"
        )
        for (idx, item) in items.enumerated() {
            try assertTrue(
                item.action != nil && item.target === cell,
                "\(context): item[\(idx)] '\(item.title)' must have native non-nil action targeting NSPopUpButtonCell (action=\(String(describing: item.action)), targetMatchesCell=\(item.target === cell))"
            )
            try assertTrue(item.isEnabled, "\(context): item[\(idx)] '\(item.title)' must be enabled")
            try assertTrue(item.tag == idx, "\(context): item[\(idx)] tag expected \(idx), got \(item.tag)")
        }

        try assertTrue(
            popUp.indexOfSelectedItem == expectedIndex
                && popUp.selectedItem === items[expectedIndex]
                && popUp.title == expectedTitles[expectedIndex],
            "\(context): selected item mismatch (expectedIndex=\(expectedIndex), actualIndex=\(popUp.indexOfSelectedItem), title='\(popUp.title)')"
        )

        let states = items.map(\.state)
        let checkedIndices = items.enumerated().compactMap { $0.element.state == .on ? $0.offset : nil }
        let offCount = items.filter { $0.state == .off }.count
        try assertTrue(
            checkedIndices == [expectedIndex] && offCount == items.count - 1,
            "\(context): expected EXACTLY ONE checkmark at index \(expectedIndex) and all others .off; checked=\(checkedIndices), states=\(states.map(\.rawValue))"
        )
        if let hoverPopUp = popUp as? HoverTrackingPopUpButton {
            try assertTrue(
                hoverPopUp.expectedSelectedIndex == expectedIndex,
                "\(context): expectedSelectedIndex mismatch (expected=\(expectedIndex), got=\(hoverPopUp.expectedSelectedIndex))"
            )
        }
    }

    private static func makePopUpKeyEvent(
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
                keyCode: 6
            ),
            "popup-checkmarks: failed to synthesize key event '\(characters)'"
        )
    }

    static func assertNoInteractiveSidebarRow(overlapping rect: NSRect, in root: NSView, context: String) throws {
        let probeRect = rect.insetBy(dx: 1, dy: 1)
        func walk(_ view: NSView) throws {
            if let handler = view as? SidebarRowInteractionHandling {
                let handlerRect = view.convert(view.bounds, to: root)
                try assertTrue(
                    !handlerRect.intersects(probeRect),
                    "\(context): telemetry header must NOT be wrapped in SidebarInteractiveRow (overlapped '\(handler.rowTagIdentifier)' at \(handlerRect))"
                )
            }
            for sub in view.subviews {
                try walk(sub)
            }
        }
        try walk(root)
    }
}
