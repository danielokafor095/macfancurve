import AppKit
import MacFanCurveCore
import SwiftUI

/// Headless verifier (`--verify-menu`) asserting that the ultra-clean `NSMenu` status bar items,
/// silent helper provisioning, macOS 26 two-column Preferences `NSWindow` (sidebar toggle, persisted width,
/// resizable width & height >= 780×560, remembered preset destination, localization parity), and inline RPM editing work cleanly.
@MainActor
enum MenuAndWindowVerifier {
    static func runAllChecks() async throws {
        LayoutTagProbeConfig.isEnabled = true
        let previousLanguage = MacFanCurveL10n.overrideLanguage
        MacFanCurveL10n.overrideLanguage = "zh-Hans"
        defer { MacFanCurveL10n.overrideLanguage = previousLanguage }
        try assertHeadless("start")
        try await verifyMenuNormalState(); try assertHeadless("menu-normal")
        try await verifyMenuSilentHelperProvisioningState(); try assertHeadless("menu-silent")
        try await verifyMenuThermalOverrideState(); try assertHeadless("menu-override")
        try await verifyMenuNoClutterAcrossEdgeStates(); try assertHeadless("menu-edge")
        try await verifyPreferencesWindowLifecycleAndSidebarPersistence(); try assertHeadless("prefs-window")
        try await verifySidebarToggleButtonZeroShiftAndLayout(); try assertHeadless("sidebar-toggle")
        try await verifyRememberedDestinationAndPreferencesPreservation(); try assertHeadless("remember")
        try verifyInlineRPMEditingLogic(); try assertHeadless("inline-rpm-logic")
        try await verifyZeroAutoFocusOnCustomPresetAndNavigation(); try assertHeadless("zero-autofocus")
        try await verifyBuiltInVsCustomZeroPixelShift(); try assertHeadless("zero-pixel-shift")
        try await verifyInlineRPMZeroHeightShiftAndOutsideClickBlur(); try assertHeadless("inline-rpm-precision")
        try await verifyConfirmationAlertsHaveNoDefaultFocus(); try assertHeadless("confirmation")
        try await verifyFanEquippedThermalMonitorAndPersistence(); try assertHeadless("thermal-monitor")
        try await verifyFanlessMacBookAirTopology(); try assertHeadless("0fan")
        try await verifySingleFanMacMiniTopology(); try assertHeadless("1fan")
        try await verifyTripleFanMacProTopology(); try assertHeadless("3fan")
        try await verifyStatusBarDisplayModeTransitions(); try assertHeadless("statusbar")
        try await verifyStatusBarNotchFitIntegration(); try assertHeadless("notch")
        try await verifySequoiaFallbackSwitcherParity(); try assertHeadless("sequoia")
        try await verifyHoverTooltipAndLocalizationParity(); try assertHeadless("tooltip-l10n")
        try await verifyThermalCurveEditorAndTransitions(); try assertHeadless("thermal-curve")
        try await verifyDraftSaveDiscardAndToolbarWorkflow(); try assertHeadless("draft-workflow")
        try await verifyPresetUndoRedoAndKeyboardRouting(); try assertHeadless("undo-redo")
        try await verifyCurvePointDeleteConfirmationAndUndo(); try assertHeadless("delete-confirm")
        try await verifyCurveNodeManualInputClampingAndZeroShift(); try assertHeadless("curve-inputs")
        try await verifyFixedSpeedLinkedSwitchAndNoPercentUnit(); try assertHeadless("fixed-switch")
        try await verifyLanguageSwitcherLiveRefresh(); try assertHeadless("language-switcher")
        try await verifySidebarDoubleClickActivation(); try assertHeadless("sidebar-dblclick")
        try await verifyV128SettingsUI(); try assertHeadless("v128-settings")
        try await verifyPreferencesCloseTeardownAndViewModelGuards(); try assertHeadless("v129-perf")
        try await verifyV1210PerfOptimizations(); try assertHeadless("v1210-perf")
        try await verifyV1211Improvements(); try assertHeadless("v1211")
        try assertTrue(!NSApp.isActive, "headless-guard: --verify-menu must never activate NSApp or steal desktop focus")
        print("MENU_AND_WINDOW_VERIFY_OK: All NSMenu, BIOS PWM curve, v1.2.8–v1.2.11 UI & perf guards, live language switcher, 0/1/2/3-fan topology, localization, and macOS 15.7–26.x PreferencesWindow checks passed.")
    }

    private static func verifyMenuNormalState() async throws {
        let vm = await makeViewModel(scenario: .normal, extraPresets: 1)
        let controller = StatusBarController(viewModel: vm)
        defer { controller.teardown() }

        let menu = NSMenu()
        controller.menuNeedsUpdate(menu)

        let titles = menu.items.map(\.title)
        try assertTrue(
            titles.contains { $0.hasPrefix("风扇：左 ") && $0.contains("· 右 ") && $0.hasSuffix(" RPM") },
            "normal: missing formatted dual-fan telemetry line"
        )
        try assertTrue(
            titles.contains { $0.hasPrefix("核心温度：") && $0.hasSuffix("°C") },
            "normal: missing formatted core temperature line"
        )
        try assertNoServiceClutter(in: titles, context: "normal")

        let fanItem = menu.items[0]
        try assertTrue(!fanItem.isEnabled, "normal: fan telemetry header must be disabled")
        try assertTrue(fanItem.attributedTitle != nil, "normal: fan telemetry header must use monospacedDigit font")

        let tempItem = menu.items[1]
        try assertTrue(!tempItem.isEnabled, "normal: core temp header must be disabled")
        try assertTrue(tempItem.attributedTitle != nil, "normal: core temp header must use monospacedDigit font")

        let presetItems = menu.items.filter { $0.representedObject is UUID }
        try assertTrue(presetItems.count == vm.presets.count, "normal: expected \(vm.presets.count) presets, got \(presetItems.count)")
        try assertTrue(presetItems.allSatisfy(\.isEnabled), "normal: all configs must be clickable")
        try assertTrue(presetItems.first?.representedObject as? UUID == FanPreset.autoPresetID, "normal: 系统控制 must be first")
        try assertTrue(presetItems.last?.representedObject as? UUID == FanPreset.fullBlastPresetID, "normal: 全速散热 must be last")

        let checked = presetItems.filter { $0.state == .on }
        try assertTrue(checked.count == 1, "normal: expected exactly 1 checked config, got \(checked.count)")

        let prefsItem = try unwrap(menu.items.first { $0.title == "通用设置…" }, "missing Settings item")
        try assertTrue(prefsItem.keyEquivalent == ",", "normal: Settings shortcut must be Cmd+,")
        let quitItem = try unwrap(menu.items.first { $0.title == "退出 MacFanCurve" }, "missing Quit item")
        try assertTrue(quitItem.keyEquivalent == "q", "normal: Quit shortcut must be Cmd+Q")
        print("PASS [menu-normal]: \(presetItems.count) clickable configs, live RPM/core temp, zero service clutter")
    }

    private static func verifyMenuSilentHelperProvisioningState() async throws {
        let vm = await makeViewModel(scenario: .readonly, extraPresets: 1)
        let controller = StatusBarController(viewModel: vm)
        defer { controller.teardown() }

        let menu = NSMenu()
        controller.menuNeedsUpdate(menu)

        let titles = menu.items.map(\.title)
        try assertNoServiceClutter(in: titles, context: "readonly")

        let presetItems = menu.items.filter { $0.representedObject is UUID }
        try assertTrue(presetItems.allSatisfy(\.isEnabled), "readonly: all configs must remain clickable for silent provisioning")

        let targetPreset = try unwrap(vm.customPresets.first, "readonly: expected at least one custom preset")
        await vm.activatePresetAsync(targetPreset)
        try assertTrue(vm.snapshot.helperStatus.canControlFans, "readonly: silent provisioning should connect helper")
        try assertTrue(vm.snapshot.activePresetID == targetPreset.id, "readonly: silent provisioning should immediately apply target preset")
        print("PASS [menu-silent-helper]: zero service chrome + 1-click silent provisioning & apply verified")
    }

    private static func verifyMenuThermalOverrideState() async throws {
        let vm = await makeViewModel(scenario: .thermalWarning, extraPresets: 0)
        let controller = StatusBarController(viewModel: vm)
        defer { controller.teardown() }

        let menu = NSMenu()
        controller.menuNeedsUpdate(menu)

        let warnItem = menu.items.first { $0.title == "高温保护：全速散热中" }
        try assertTrue(warnItem != nil && warnItem?.isEnabled == false, "thermalWarning: expected calm disabled overheat line")
        let restoreItem = menu.items.first { $0.title == "恢复系统控制" }
        try assertTrue(restoreItem != nil && restoreItem?.isEnabled == true, "thermalWarning: expected clickable auto-restore item")

        await vm.dismissThermalOverrideAsync()
        try assertTrue(vm.snapshot.thermalOverride == nil, "thermalWarning: dismissing override should clear override state")
        try assertTrue(vm.snapshot.activePresetID == FanPreset.autoPresetID, "thermalWarning: dismissing override should restore Auto")
        print("PASS [menu-thermal-override]: calm overheat line + 1-click restore-auto verified")
    }

    private static func verifyMenuNoClutterAcrossEdgeStates() async throws {
        let vm = await makeViewModel(scenario: .conflict, extraPresets: 0)
        let controller = StatusBarController(viewModel: vm)
        defer { controller.teardown() }

        for status in [
            HelperConnectionStatus.needsUpdate(installedVersion: "0.9.0", expectedVersion: MacFanCurveIdentifiers.helperVersion),
            HelperConnectionStatus.disconnected(reason: "socket closed"),
            HelperConnectionStatus.permissionDenied(reason: "signature mismatch"),
        ] {
            vm.snapshot = MacFanCurveSnapshot(
                telemetry: vm.snapshot.telemetry,
                helperStatus: status,
                activeSelection: vm.snapshot.activeSelection,
                conflicts: vm.snapshot.conflicts,
                lastError: "transient background error",
                lastUpdated: Date()
            )
            let menu = NSMenu()
            controller.menuNeedsUpdate(menu)
            let titles = menu.items.map(\.title)
            try assertNoServiceClutter(in: titles, context: "\(status)")
            let presetItems = menu.items.filter { $0.representedObject is UUID }
            try assertTrue(presetItems.allSatisfy(\.isEnabled), "status \(status): configs must stay clickable")
        }
        print("PASS [menu-edge-states]: zero helper/conflict/error chrome across all edge states")
    }

    // MARK: - macOS 26 Two-Column Preferences Window + Sidebar Persistence Verification

    private static func verifyPreferencesWindowLifecycleAndSidebarPersistence() async throws {
        let suiteName = "org.macfancurve.verify.\(UUID().uuidString)"
        let isolatedDefaults = try unwrap(UserDefaults(suiteName: suiteName), "failed to create isolated UserDefaults suite")
        defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }

        try assertTrue(
            PreferencesWindowController.defaultSize == PreferencesWindowController.minSize
                && PreferencesWindowController.defaultSize == NSSize(width: 780, height: 560),
            "defaultSize must equal minSize at 780×560"
        )
        try assertTrue(PreferencesWindowController.loadSidebarWidth(from: isolatedDefaults) == 200, "unset sidebar width must default to 200")
        try assertTrue(PreferencesWindowController.loadWindowSize(from: isolatedDefaults) == PreferencesWindowController.defaultSize, "unset window size must default to defaultSize")

        // Verify clamping enforces minimum 780×560 while preserving larger user-resized width AND height.
        for (savedW, savedH, expectW, expectH) in [
            (660.0, 460.0, 780.0, 560.0),
            (920.0, 460.0, 920.0, 560.0),
            (640.0, 680.0, 780.0, 680.0),
            (960.0, 720.0, 960.0, 720.0),
        ] {
            isolatedDefaults.set(savedW, forKey: PreferencesWindowController.windowWidthDefaultsKey)
            isolatedDefaults.set(savedH, forKey: PreferencesWindowController.windowHeightDefaultsKey)
            let loaded = PreferencesWindowController.loadWindowSize(from: isolatedDefaults)
            try assertTrue(loaded == NSSize(width: expectW, height: expectH), "migration clamp (\(savedW)×\(savedH)) expected \(expectW)×\(expectH), got \(loaded)")
        }
        isolatedDefaults.removeObject(forKey: PreferencesWindowController.windowWidthDefaultsKey)
        isolatedDefaults.removeObject(forKey: PreferencesWindowController.windowHeightDefaultsKey)

        let vm = await makeViewModel(scenario: .normal, extraPresets: 2)
        let controller = PreferencesWindowController(viewModel: vm, userDefaults: isolatedDefaults)
        defer { controller.teardown() }

        let window = controller.ensureWindow()
        try assertTrue(window.styleMask.contains([.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]), "window must use resizable fullSizeContentView macOS 26 styleMask")
        try assertTrue(window.titlebarAppearsTransparent && window.titleVisibility == .hidden && window.toolbarStyle == .unified && !window.isReleasedWhenClosed, "window chrome flags mismatch")
        try assertTrue(window.contentMinSize == PreferencesWindowController.defaultSize, "contentMinSize must equal defaultSize; got \(window.contentMinSize)")
        try assertTrue(
            window.contentMaxSize.width > 10_000 && window.contentMaxSize.height > 10_000,
            "contentMaxSize must leave both width and height unrestricted; got \(window.contentMaxSize)"
        )

        presentHeadlessWindow(window)

        let contentView = try unwrap(window.contentView, "Preferences window has no contentView")
        await settleLayout(contentView)
        controller.attachAndRestoreSidebarIfNeeded()
        await settleLayout(contentView)

        // 1. Verify native sidebar toggle toolbar item is present (never removed).
        let toolbarItems = window.toolbar?.items ?? []
        let hasSidebarToggle = toolbarItems.contains { item in
            item.itemIdentifier == .toggleSidebar
                || item.itemIdentifier.rawValue.localizedCaseInsensitiveContains("sidebar")
                || item.action == #selector(NSSplitViewController.toggleSidebar(_:))
        }
        try assertTrue(hasSidebarToggle, "Preferences toolbar must retain native sidebar toggle item; found: \(toolbarItems.map(\.itemIdentifier.rawValue))")

        // 2. Verify sidebar has non-clickable top telemetry, '温控策略' presets list & bottom-pinned '温度监测'+'通用设置'.
        try assertTrue(
            PreferencesSidebarView.presetsSectionTitle == "温控策略"
                && PreferencesSidebarView.thermalMonitorItemTitle == "温度监测"
                && PreferencesSidebarView.generalItemTitle == "通用设置",
            "PreferencesSidebarView section/item labels mismatch"
        )
        let splitView = try unwrap(controller.currentSplitView, "Preferences window must host an NSSplitView")
        try assertTrue(
            findTaggedView("sidebar.section.presets", in: contentView) != nil
                && findTaggedView("sidebar.section.general", in: contentView) == nil,
            "fan-equipped sidebar must render '温控策略' header and omit '通用' section header"
        )
        let telemetryRect = try viewRect(tagged: "sidebar.telemetry.dualFan", in: contentView)
        let presetsRect = try viewRect(tagged: "sidebar.presetsList", in: contentView)
        let thermalRect = try viewRect(tagged: "sidebar.item.thermalMonitor", in: contentView)
        let generalRect = try viewRect(tagged: "sidebar.item.general", in: contentView)
        let sidebarRect = try viewRect(tagged: "sidebar.root", in: contentView)
        try assertNoInteractiveSidebarRow(overlapping: telemetryRect, in: contentView, context: "prefs-window-telemetry")
        let layoutMatches = contentView.isFlipped
            ? (telemetryRect.maxY <= presetsRect.minY + 12.0 && thermalRect.minY >= presetsRect.maxY - 1.0 && thermalRect.maxY <= generalRect.minY + 1.0 && sidebarRect.maxY - generalRect.maxY <= 24.0)
            : (telemetryRect.minY >= presetsRect.maxY - 12.0 && thermalRect.maxY <= presetsRect.minY + 1.0 && thermalRect.minY >= generalRect.maxY - 1.0 && generalRect.minY - sidebarRect.minY <= 24.0)
        try assertTrue(
            layoutMatches && thermalRect.height >= 32.0 && generalRect.height >= 32.0,
            "Sidebar must place non-clickable telemetry above presetsList and pin 温度监测/通用设置 (h>=32pt) at bottom (telemetry=\(telemetryRect), presets=\(presetsRect), thermal=\(thermalRect), general=\(generalRect))"
        )

        // 3. Verify default sidebar width (200pt), resize persistence (248pt), and collapse protection.
        let initialWidth = try unwrap(controller.currentSidebarWidth, "sidebar width unavailable after layout")
        try assertTrue(abs(initialWidth - PreferencesWindowController.defaultSidebarWidth) <= 2.0, "default sidebar width must be ~200pt, got \(initialWidth)")

        splitView.setPosition(248, ofDividerAt: 0)
        await settleLayout(contentView)
        let persistedWidth = isolatedDefaults.double(forKey: PreferencesWindowController.sidebarWidthDefaultsKey)
        try assertTrue(abs(persistedWidth - 248.0) <= 2.0, "resizing sidebar to 248pt must persist, got \(persistedWidth)")

        PreferencesWindowController.saveSidebarWidth(0, to: isolatedDefaults)
        PreferencesWindowController.saveSidebarWidth(40, to: isolatedDefaults)
        let afterCollapseWidth = isolatedDefaults.double(forKey: PreferencesWindowController.sidebarWidthDefaultsKey)
        try assertTrue(abs(afterCollapseWidth - 248.0) <= 2.0, "collapsed width must not overwrite persisted sidebar width; got \(afterCollapseWidth)")

        // 4. Navigate destinations & verify inline CRUD.
        let destinations: [PreferencesDestination] = [
            .preset(FanPreset.autoPresetID), .preset(FanPreset.fullBlastPresetID),
            .preset(FanPreset.balancedSeedPresetID), .preset(vm.customPresets.last?.id ?? FanPreset.lightSeedPresetID),
            .thermalMonitor, .general,
        ]
        for destination in destinations {
            vm.selectedDestination = destination
            await settleLayout(contentView)
            try assertTrue(
                abs(contentView.bounds.width - PreferencesWindowController.defaultSize.width) < 2.0
                    && abs(contentView.bounds.height - PreferencesWindowController.defaultSize.height) < 2.0,
                "destination \(destination): unexpected content size \(contentView.bounds.size)"
            )
        }

        let beforeCount = vm.presets.count
        let created = try unwrap(vm.createNewCustomPreset(), "createNewCustomPreset returned nil")
        try assertTrue(vm.presets.count == beforeCount + 1 && vm.selectedDestination == .preset(created.id), "createNewCustomPreset failed")
        await settleLayout(contentView)

        vm.updateCustomPreset(id: created.id, name: "测试静音档", targetSpec: .perFan([0: 2700, 1: 2950]), syncHardwareIfActive: false)
        let updated = try unwrap(vm.preset(for: created.id), "updated custom preset missing")
        try assertTrue(updated.name == "测试静音档" && updated.mode == .custom(.perFan([0: 2700, 1: 2950])), "inline rename/RPM edit did not auto-save")

        let duplicated = try unwrap(vm.duplicatePreset(updated), "duplicatePreset returned nil")
        try assertTrue(vm.selectedDestination == .preset(duplicated.id), "duplicate should be auto-selected")

        vm.deletePreset(duplicated)
        vm.deletePreset(updated)
        try assertTrue(vm.presets.count == beforeCount, "preset count mismatch after deleting test presets")
        if case .preset(let selectedID) = vm.selectedDestination {
            try assertTrue(vm.preset(for: selectedID) != nil, "selected preset dangling after deletion")
        }

        // 5. Verify both width AND height are resizable (>= 780×560 minimum enforced, persisted & restored).
        try assertTrue(
            window.minSize == PreferencesWindowController.minSize
                && window.contentMinSize == PreferencesWindowController.minSize
                && window.maxSize.width > 10_000
                && window.contentMaxSize.width > 10_000
                && window.contentMaxSize.height > 10_000,
            "window size constraints must enforce min=780×560 and unrestricted max after layout; got min=\(window.minSize), max=\(window.maxSize)"
        )
        let clampedBelowMin = controller.windowWillResize(window, to: NSSize(width: 600, height: 420))
        try assertTrue(
            clampedBelowMin == PreferencesWindowController.minSize,
            "windowWillResize must clamp below-min 600×420 to 780×560; got \(clampedBelowMin)"
        )
        let resizedWide = controller.windowWillResize(window, to: NSSize(width: 960, height: 720))
        try assertTrue(
            resizedWide == NSSize(width: 960, height: 720),
            "windowWillResize must allow widening to 960×720; got \(resizedWide)"
        )
        PreferencesWindowController.saveWindowSize(NSSize(width: 960, height: 420), to: isolatedDefaults)
        try assertTrue(
            PreferencesWindowController.loadWindowSize(from: isolatedDefaults) == NSSize(width: 960, height: 560),
            "saving 960×420 must preserve width=960 and clamp height=560"
        )

        let expectedResized = clampedVerificationWindowSize(NSSize(width: 960, height: 720), for: window)
        window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 600, height: 420)), display: true)
        await settleLayout(contentView)
        try assertTrue(
            abs(contentView.bounds.width - 780.0) <= 1.0 && abs(contentView.bounds.height - 560.0) <= 1.0,
            "shrinking window to 600×420 must clamp to 780×560; got \(contentView.bounds.size)"
        )
        window.setFrame(NSRect(origin: window.frame.origin, size: expectedResized), display: true)
        await settleLayout(contentView)
        try assertTrue(
            abs(contentView.bounds.width - expectedResized.width) <= 1.0 && abs(contentView.bounds.height - expectedResized.height) <= 1.0,
            "resizing window to \(expectedResized) must apply both width & height; got \(contentView.bounds.size)"
        )

        // 6. Recreate PreferencesWindowController from the same UserDefaults and assert 248pt sidebar + resized size restore!
        controller.teardown()
        let recreatedController = PreferencesWindowController(viewModel: vm, userDefaults: isolatedDefaults)
        defer { recreatedController.teardown() }
        let recreatedWindow = recreatedController.ensureWindow()
        presentHeadlessWindow(recreatedWindow)

        let recreatedContent = try unwrap(recreatedWindow.contentView, "recreated window missing contentView")
        await settleLayout(recreatedContent)
        recreatedController.attachAndRestoreSidebarIfNeeded()
        await settleLayout(recreatedContent)

        let restoredWindowSize = recreatedContent.bounds.size
        try assertTrue(
            abs(restoredWindowSize.width - expectedResized.width) <= 2.0 && abs(restoredWindowSize.height - expectedResized.height) <= 2.0,
            "recreated Preferences window must restore resized \(expectedResized) size, got \(restoredWindowSize)"
        )
        let restoredWidth = try unwrap(recreatedController.currentSidebarWidth, "restored sidebar width unavailable")
        try assertTrue(abs(restoredWidth - 248.0) <= 2.0, "recreated window must restore saved 248pt sidebar width, got \(restoredWidth)")

        print("PASS [preferences-window]: resizable width & height (>=780×560, restored 960×720), '温控策略' + bottom-pinned '温度监测'/'通用设置', sidebar 248pt & CRUD verified")
    }

    // MARK: - Remembered Fan Policy & Preferences Preservation

    private static func verifyRememberedDestinationAndPreferencesPreservation() async throws {
        let mock = MockFanControlService(scenario: .auto, enableLiveJitter: false)
        _ = try mock.preferencesStore.update { prefs in
            prefs.lastActivePresetID = FanPreset.performanceSeedPresetID
        }

        // Passing nil initialSnapshot mirrors production cold launch before start() completes.
        let vm = MacFanCurveViewModel(service: mock, initialSnapshot: nil, isDemoMode: true)
        try assertTrue(
            vm.selectedDestination == .preset(FanPreset.performanceSeedPresetID),
            "cold-launch ViewModel must initialize selectedDestination from lastActivePresetID"
        )

        // Clearing selectedDestination and opening Preferences should fall back to remembered strategy.
        vm.selectedDestination = nil
        vm.openPreferences(destination: nil)
        try assertTrue(
            vm.selectedDestination == .preset(FanPreset.performanceSeedPresetID),
            "openPreferences(destination: nil) must open on remembered preset"
        )

        // Simulate service updating lastActivePresetID on disk while ViewModel still holds an older preferences copy.
        _ = try mock.preferencesStore.update { prefs in
            prefs.lastActivePresetID = FanPreset.balancedSeedPresetID
        }
        vm.updatePreferences { $0.menuBarDisplayMode = .rpm }
        await vm.preferencesSyncTask?.value
        try assertTrue(
            mock.preferencesStore.preferences.lastActivePresetID == FanPreset.balancedSeedPresetID
                && mock.preferencesStore.preferences.menuBarDisplayMode == .rpm,
            "General preference mutation must persist (.rpm) while preserving fresh lastActivePresetID (mode=\(mock.preferencesStore.preferences.menuBarDisplayMode), preset=\(String(describing: mock.preferencesStore.preferences.lastActivePresetID)))"
        )
        print("PASS [policy-remember]: cold-launch destination & fresh preferencesStore preservation verified")
    }

    // MARK: - Inline RPM Editing Logic Verification

    private static func verifyInlineRPMEditingLogic() throws {
        let minRPM = 2317
        let maxRPM = 6800

        // Valid commit within range
        try assertTrue(
            InlineRPMEditorLogic.resolveCommit(rawText: "4650", previousRPM: 3600, minRPM: minRPM, maxRPM: maxRPM) == 4650,
            "valid RPM commit should return exact value"
        )
        // Formatted input with commas/text strips non-digits cleanly
        try assertTrue(
            InlineRPMEditorLogic.resolveCommit(rawText: "5,200 RPM", previousRPM: 3600, minRPM: minRPM, maxRPM: maxRPM) == 5200,
            "formatted RPM commit should extract digits cleanly"
        )
        // Clamping below min and above max
        try assertTrue(
            InlineRPMEditorLogic.resolveCommit(rawText: "500", previousRPM: 3600, minRPM: minRPM, maxRPM: maxRPM) == minRPM,
            "below-min RPM must clamp strictly to minRPM"
        )
        try assertTrue(
            InlineRPMEditorLogic.resolveCommit(rawText: "99999", previousRPM: 3600, minRPM: minRPM, maxRPM: maxRPM) == maxRPM,
            "above-max RPM must clamp strictly to maxRPM"
        )
        // Empty / invalid input restores previous RPM cleanly
        try assertTrue(
            InlineRPMEditorLogic.resolveCommit(rawText: "", previousRPM: 4100, minRPM: minRPM, maxRPM: maxRPM) == 4100,
            "empty inline edit must restore previous RPM"
        )
        try assertTrue(
            InlineRPMEditorLogic.resolveCommit(rawText: "abc", previousRPM: 4100, minRPM: minRPM, maxRPM: maxRPM) == 4100,
            "non-numeric inline edit must restore previous RPM"
        )
        // Sanitizer strips non-digits and caps at 5 chars
        try assertTrue(
            InlineRPMEditorLogic.sanitizeInput("4a,65099") == "46509",
            "sanitizeInput must keep digits only and cap length to 5"
        )
        print("PASS [inline-rpm]: commit, digit stripping, [min,max] clamp, and cancel/fallback verified")
    }

    // MARK: - Helpers

    static func assertNoServiceClutter(in titles: [String], context: String) throws {
        let forbiddenTokens = [
            "后台服务", "Helper", "LaunchDaemon", "未安装", "重新检测",
            "启用风扇调速权限", "更新后台服务", "冲突提示", "打开设置",
        ]
        for token in forbiddenTokens {
            try assertTrue(
                !titles.contains { $0.contains(token) },
                "\(context): unexpected service/conflict clutter containing '\(token)'"
            )
        }
    }

    static func makeViewModel(scenario: MockPreviewScenario, extraPresets: Int) async -> MacFanCurveViewModel {
        let mock = MockFanControlService(scenario: scenario, enableLiveJitter: false)
        let extras: [(String, FanPresetMode)] = [
            ("夜间静音", .custom(.perFan([0: 2600, 1: 2800]))),
            ("编译散热", .custom(.linked(rpm: 4600))),
        ]
        for idx in 0..<min(extraPresets, extras.count) {
            let entry = extras[idx]
            _ = try? mock.presetStore.createPreset(name: entry.0, icon: "fanblades", mode: entry.1)
        }
        let initial = await mock.currentSnapshot
        let profile = await mock.hardwareProfile
        return MacFanCurveViewModel(service: mock, initialSnapshot: initial, initialHardwareProfile: profile, isDemoMode: true)
    }

    static func settleLayout(_ view: NSView) async {
        view.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(110))
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
    }

    static func findTaggedView(_ identifier: String, in root: NSView) -> NSView? {
        if root.identifier?.rawValue == identifier { return root }
        for subview in root.subviews {
            if let found = findTaggedView(identifier, in: subview) { return found }
        }
        return nil
    }

    static func assertTrue(_ condition: Bool, _ message: String) throws {
        guard condition else { throw verificationError(message) }
    }

    static func unwrap<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw verificationError(message) }
        return value
    }

    static func verificationError(_ message: String) -> NSError {
        NSError(domain: "MacFanCurveMenuWindowVerifier", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
