import AppKit
import MacFanCurveCore
import ObjectiveC
import SwiftUI

extension MenuAndWindowVerifier {
    static let expectedNativeLanguageAutonyms: [String] = [
        "简体中文", "繁體中文", "English", "日本語", "한국어", "Deutsch", "Français", "Español",
    ]

    // MARK: - Live In-App Language Switcher Verification (System + 8 Languages)

    static func verifyLanguageSwitcherLiveRefresh() async throws {
        let previousOverride = MacFanCurveL10n.overrideLanguage
        let previousMainMenu = NSApp.mainMenu
        defer {
            MacFanCurveL10n.overrideLanguage = previousOverride
            NSApp.mainMenu = previousMainMenu
        }

        let suiteName = "org.macfancurve.verify.language.\(UUID().uuidString)"
        let defaults = try unwrap(UserDefaults(suiteName: suiteName), "language-switcher: failed to create isolated defaults")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        MacFanCurveL10n.overrideLanguage = "zh-Hans"
        let vm = await makeViewModel(scenario: .normal, extraPresets: 0)
        try assertTrue(
            vm.preferences.languagePreference == .system,
            "language-switcher: default languagePreference must be .system, got \(vm.preferences.languagePreference)"
        )

        let statusBar = StatusBarController(viewModel: vm)
        defer { statusBar.teardown() }

        let controller = PreferencesWindowController(viewModel: vm, userDefaults: defaults)
        defer { controller.teardown() }

        vm.onLanguageDidChange = { [weak controller] in
            MacFanCurveAppDelegate.installStandardMenuShortcuts()
            controller?.refreshLocalizedToolbar()
        }
        MacFanCurveAppDelegate.installStandardMenuShortcuts()

        vm.selectedDestination = .general
        let window = controller.ensureWindow()
        presentHeadlessWindow(window)
        let contentView = try unwrap(window.contentView, "language-switcher: missing contentView")
        await settleLayout(contentView)

        // Verify General view initial pickers, visibility without clip, and zero focus ring (BEFORE any click).
        try assertTrue(
            findView(tagged: "settings.languagePicker", in: contentView) != nil
                && findView(tagged: "settings.menuBarDisplayPicker", in: contentView) != nil,
            "language-switcher: missing settings.languagePicker or settings.menuBarDisplayPicker"
        )
        let footerRect = try viewRect(tagged: "settings.versionFooter", in: contentView)
        try assertTrue(
            footerRect.height > 0 && contentView.bounds.insetBy(dx: -2, dy: -2).contains(footerRect),
            "language-switcher: General view version footer clipped at 780×560 (footer=\(footerRect), bounds=\(contentView.bounds))"
        )
        try assertTrue(
            !(window.firstResponder is NSText) && !(window.firstResponder is NSControl),
            "language-switcher: initial General view must have zero focus ring; got \(String(describing: window.firstResponder))"
        )
        let initialPopUps = findPopUpButtons(in: contentView)
        let initialLanguagePopUp = try unwrap(
            initialPopUps.first { $0.title == "跟随系统" || $0.title == "Follow System" },
            "language-switcher: missing resting language NSPopUpButton; found titles: \(initialPopUps.map(\.title))"
        )
        let initialLanguageTitles = popUpMenuTitles(initialLanguagePopUp)
        try assertTrue(
            initialLanguageTitles.count == 9
                && Array(initialLanguageTitles.dropFirst()) == expectedNativeLanguageAutonyms,
            "language-switcher: expected 9 language options (Follow System + 8 autonyms), got \(initialLanguageTitles)"
        )
        try assertTrue(
            !(window.firstResponder is NSText) && !(window.firstResponder is NSControl),
            "language-switcher: headless NSPopUpButton inspection must not alter firstResponder; got \(String(describing: window.firstResponder))"
        )

        // Exercise full live cycle: system -> .english -> .simplifiedChinese -> .system.
        let systemResolved = MacFanCurveL10n.resolveSystemLanguage(preferredLanguages: Locale.preferredLanguages)
        let transitions: [(preference: AppLanguagePreference, resolvedLang: String)] = [
            (.english, "en"),
            (.simplifiedChinese, "zh-Hans"),
            (.system, systemResolved),
        ]

        for step in transitions {
            vm.selectedDestination = .general
            vm.setLanguagePreference(step.preference)
            try? await Task.sleep(for: .milliseconds(90))
            await settleLayout(contentView)

            let label = "\(step.preference.rawValue)->\(step.resolvedLang)"

            // 1. Global MacFanCurveL10n & SMCLocalization overrides synchronized.
            try assertTrue(
                MacFanCurveL10n.overrideLanguage == step.preference.overrideLanguageCode
                    && MacFanCurveL10n.smcOverrideLanguage == step.preference.overrideLanguageCode
                    && MacFanCurveL10n.currentLanguage == step.resolvedLang,
                "language-switcher(\(label)): override mismatch (l10n=\(String(describing: MacFanCurveL10n.overrideLanguage)), smc=\(String(describing: MacFanCurveL10n.smcOverrideLanguage)), current=\(MacFanCurveL10n.currentLanguage))"
            )

            // 2. Persisted on disk in preferences.json immediately.
            try assertTrue(
                vm.service.preferencesStore.preferences.languagePreference == step.preference,
                "language-switcher(\(label)): preferencesStore memory mismatch"
            )
            let reloadedFromDisk = PreferencesStore(directoryURL: vm.service.preferencesStore.directoryURL)
            try assertTrue(
                reloadedFromDisk.preferences.languagePreference == step.preference,
                "language-switcher(\(label)): preferences.json on disk mismatch"
            )

            // 3. Zero focus ring after live switch.
            try assertTrue(
                !(window.firstResponder is NSText) && !(window.firstResponder is NSControl),
                "language-switcher(\(label)): live language switch stole focus (\(String(describing: window.firstResponder)))"
            )

            guard step.resolvedLang == "zh-Hans" || step.resolvedLang == "en" else { continue }
            let expectedIsChinese = (step.resolvedLang == "zh-Hans")

            // 4. Sidebar & General live mounted SwiftUI cell/header probes refreshed live (no '通用', '系统行为', or removed '芯片信息' card!).
            try assertTrue(
                findView(tagged: "sidebar.section.general", in: contentView) == nil
                    && findView(tagged: "settings.section.behavior", in: contentView) == nil
                    && findView(tagged: "settings.device.chip", in: contentView) == nil,
                "language-switcher(\(label)): sidebar.section.general, legacy settings.section.behavior, and removed settings.device.chip must be absent"
            )
            let expectedProbes: [(tag: String, expected: String)] = [
                ("sidebar.section.presets", expectedIsChinese ? "温控策略" : "Cooling Profiles"),
                ("sidebar.item.thermalMonitor", expectedIsChinese ? "温度监测" : "Thermal Monitor"),
                ("sidebar.item.general", expectedIsChinese ? "通用设置" : "General"),
                (
                    "\(PreferencesSidebarView.presetRowTagPrefix)\(FanPreset.autoPresetID.uuidString)",
                    expectedIsChinese ? "系统控制|自动温控" : "System Control|Auto Control"
                ),
                (
                    "\(PreferencesSidebarView.presetRowTagPrefix)\(FanPreset.lightSeedPresetID.uuidString)",
                    expectedIsChinese ? "静音|温控 · CPU" : "Silent|Curve · CPU"
                ),
                (
                    "\(PreferencesSidebarView.presetRowTagPrefix)\(FanPreset.balancedSeedPresetID.uuidString)",
                    expectedIsChinese ? "均衡|温控 · CPU" : "Balanced|Curve · CPU"
                ),
                (
                    "\(PreferencesSidebarView.presetRowTagPrefix)\(FanPreset.performanceSeedPresetID.uuidString)",
                    expectedIsChinese ? "性能|温控 · CPU" : "Performance|Curve · CPU"
                ),
                (
                    "\(PreferencesSidebarView.presetRowTagPrefix)\(FanPreset.fullBlastPresetID.uuidString)",
                    expectedIsChinese ? "全速散热|最高转速" : "Full Blast|Max Speed"
                ),
                ("settings.title", expectedIsChinese ? "通用设置" : "General"),
                ("settings.section.display_language", expectedIsChinese ? "显示与语言" : "Display & Language"),
                ("settings.menuBarDisplayPicker", expectedIsChinese ? "菜单栏样式" : "Menu Bar Style"),
                ("settings.languagePicker", expectedIsChinese ? "显示语言" : "Display Language"),
                ("settings.section.startup", expectedIsChinese ? "启动" : "Startup"),
                ("settings.launchAtLoginToggle", expectedIsChinese ? "开机自启动" : "Launch at Login"),
                ("settings.restoreAutoOnQuitToggle", expectedIsChinese ? "退出时恢复系统控制" : "Restore System Control on Quit"),
                ("settings.resetDefaultsButton", expectedIsChinese ? "恢复默认配置" : "Reset Default Profiles"),
            ]
            for check in expectedProbes {
                let actual = try renderedTagText(check.tag, in: contentView)
                try assertTrue(
                    actual == check.expected,
                    "language-switcher(\(label)): mounted probe '\(check.tag)' expected '\(check.expected)', got '\(actual)'"
                )
            }
            let expectedHideTitle = expectedIsChinese ? "开机自启静默打开" : "Launch Silently at Login"
            let expectedHideCaption = expectedIsChinese
                ? "开机自启时仅在菜单栏静默启动服务，不会打开应用窗口"
                : "Start silently in the menu bar at login without opening the window"
            try assertTrue(
                MacFanCurveL10n.string("settings.behavior.hide_window_on_login") == expectedHideTitle
                    && MacFanCurveL10n.string("settings.behavior.hide_window_on_login_caption") == expectedHideCaption,
                "language-switcher(\(label)): silent login copy mismatch"
            )
            let footerText = try renderedTagText("settings.versionFooter", in: contentView)
            let expectedFooterPrefix = expectedIsChinese ? "MacFanCurve 版本 " : "MacFanCurve Version "
            try assertTrue(
                footerText.hasPrefix(expectedFooterPrefix),
                "language-switcher(\(label)): footer text expected prefix '\(expectedFooterPrefix)', got '\(footerText)'"
            )

            // 5. Both AppKit NSPopUpButtons (Menu Bar Display & Language) refreshed resting titles AND dropdown items live!
            let popUps = findPopUpButtons(in: contentView)
            let expectedDisplayTitles = expectedIsChinese
                ? ["仅图标", "风扇转速", "核心温度", "转速与温度"]
                : ["Icon Only", "Fan Speed", "Core Temperature", "Speed & Temp"]
            let expectedLanguageTitles = [
                expectedIsChinese ? "跟随系统" : "Follow System",
            ] + expectedNativeLanguageAutonyms
            // Check resting titles AND headless dropdown items without ever popping up a modal menu.
            let restingTitles = popUps.map(\.title)
            try assertTrue(
                restingTitles.contains(expectedDisplayTitles[0])
                    && restingTitles.contains(step.preference.localizedTitle),
                "language-switcher(\(label)): resting NSPopUpButton titles stale; got \(restingTitles)"
            )
            let popUpMenuPairs = popUps.map { (button: $0, titles: popUpMenuTitles($0)) }
            try assertTrue(
                !(window.firstResponder is NSText) && !(window.firstResponder is NSControl),
                "language-switcher(\(label)): headless NSPopUpButton inspection stole focus (\(String(describing: window.firstResponder)))"
            )
            try assertTrue(
                popUpMenuPairs.contains { $0.titles == expectedDisplayTitles },
                "language-switcher(\(label)): Display Mode NSPopUpButton did not refresh menu titles; got \(popUpMenuPairs.map { ($0.button.title, $0.titles) })"
            )
            try assertTrue(
                popUpMenuPairs.contains { $0.titles == expectedLanguageTitles },
                "language-switcher(\(label)): Language NSPopUpButton did not refresh menu titles; got \(popUpMenuPairs.map { ($0.button.title, $0.titles) })"
            )

            // 6. NSToolbar '+' button label, paletteLabel, toolTip, and accessibilityDescription refreshed live.
            let toolbarItems = window.toolbar?.items ?? []
            let plusItem = try unwrap(
                toolbarItems.first { $0.itemIdentifier == PreferencesWindowController.newPresetToolbarItemIdentifier },
                "language-switcher(\(label)): missing '+' NSToolbarItem"
            )
            let expectedPlusLabel = expectedIsChinese ? "新建配置" : "New Profile"
            let expectedPlusHelp = expectedIsChinese ? "新建自定义配置" : "Create a new custom fan profile"
            try assertTrue(
                plusItem.label == expectedPlusLabel
                    && plusItem.paletteLabel == expectedPlusLabel
                    && plusItem.toolTip == expectedPlusHelp
                    && plusItem.image?.accessibilityDescription == expectedPlusLabel,
                "language-switcher(\(label)): NSToolbar '+' item stale (label='\(plusItem.label)', toolTip='\(plusItem.toolTip ?? "nil")')"
            )

            // 7. StatusBarController NSMenu items (including all 3 starter presets) refreshed live.
            let statusMenu = NSMenu()
            statusBar.menuNeedsUpdate(statusMenu)
            let statusTitles = statusMenu.items.map(\.title)
            let expectedStatusPrefs = expectedIsChinese ? "通用设置…" : "Settings…"
            let expectedStatusQuit = expectedIsChinese ? "退出 MacFanCurve" : "Quit MacFanCurve"
            let expectedStatusAuto = expectedIsChinese ? "系统控制" : "System Control"
            let expectedStarterMenus = expectedIsChinese
                ? ["静音（温控 · CPU）", "均衡（温控 · CPU）", "性能（温控 · CPU）"]
                : ["Silent (Curve · CPU)", "Balanced (Curve · CPU)", "Performance (Curve · CPU)"]
            try assertTrue(
                statusTitles.contains(expectedStatusPrefs)
                    && statusTitles.contains(expectedStatusQuit)
                    && statusTitles.contains(expectedStatusAuto)
                    && expectedStarterMenus.allSatisfy(statusTitles.contains),
                "language-switcher(\(label)): StatusBar NSMenu stale: \(statusTitles)"
            )

            // 8. NSApp.mainMenu items refreshed live.
            let mainMenu = try unwrap(NSApp.mainMenu, "language-switcher(\(label)): missing NSApp.mainMenu")
            let submenus = mainMenu.items.compactMap(\.submenu)
            let editMenu = try unwrap(submenus.dropFirst().first, "language-switcher(\(label)): missing Edit submenu")
            let expectedEditTitle = expectedIsChinese ? "编辑" : "Edit"
            let expectedUndoTitle = expectedIsChinese ? "撤销" : "Undo"
            let expectedQuitMenu = expectedIsChinese ? "退出 MacFanCurve" : "Quit MacFanCurve"
            try assertTrue(
                submenus.first?.items.contains(where: { $0.title == expectedQuitMenu }) == true
                    && editMenu.title == expectedEditTitle
                    && editMenu.items.contains(where: { $0.title == expectedUndoTitle }),
                "language-switcher(\(label)): NSApp.mainMenu stale (edit='\(editMenu.title)', items=\(editMenu.items.map(\.title)))"
            )

            // 9. Live/Mock telemetry sensor names & fan names re-localized immediately.
            let expectedFans = expectedIsChinese ? ["左侧风扇", "右侧风扇"] : ["Left Fan", "Right Fan"]
            let expectedTp04 = expectedIsChinese ? "性能核区传感器 1" : "P-Core Zone Sensor 1"
            let expectedTcmb = expectedIsChinese ? "SoC 综合传感器" : "SoC Composite"
            try assertTrue(
                vm.fans.map(\.name) == expectedFans
                    && vm.hardwareProfile.fanRanges.map(\.name) == expectedFans
                    && vm.thermal?.sensors.first(where: { $0.id == "Tp04" })?.name == expectedTp04
                    && vm.thermal?.sensors.first(where: { $0.id == "TCMb" })?.name == expectedTcmb,
                "language-switcher(\(label)): telemetry names stale (fans=\(vm.fans.map(\.name)), Tp04=\(vm.thermal?.sensors.first(where: { $0.id == "Tp04" })?.name ?? "nil"))"
            )

            // 10. All 3 starter presets' PresetDetailHeaderView titles reflect live switched language without resetting defaults!
            let starterHeaderExpectations: [(UUID, String)] = [
                (FanPreset.lightSeedPresetID, expectedIsChinese ? "静音" : "Silent"),
                (FanPreset.balancedSeedPresetID, expectedIsChinese ? "均衡" : "Balanced"),
                (FanPreset.performanceSeedPresetID, expectedIsChinese ? "性能" : "Performance"),
            ]
            for (presetID, expectedTitle) in starterHeaderExpectations {
                vm.selectedDestination = .preset(presetID)
                await settleLayout(contentView)
                let headerTitle = try renderedTagText("preset.header.title", in: contentView)
                let deleteTitle = try renderedTagText("preset.deleteButton", in: contentView)
                try assertTrue(
                    headerTitle == expectedTitle && deleteTitle == (expectedIsChinese ? "删除配置" : "Delete Profile"),
                    "language-switcher(\(label)): starter PresetCustomDetailView expected header='\(expectedTitle)' delete, got header='\(headerTitle)' delete='\(deleteTitle)'"
                )
            }

            // 11. Thermal Monitor detail view (including CPU/GPU headers) reflects live switched language immediately when visited.
            vm.selectedDestination = .thermalMonitor
            await settleLayout(contentView)
            let thermalTitle = try renderedTagText("thermal.title", in: contentView)
            let thermalStatus = try renderedTagText("thermal.status", in: contentView)
            let perfSubgroup = try renderedTagText("thermal.subgroup.performance", in: contentView)
            let cpuHeader = try renderedTagText("thermal.chipTopology", in: contentView)
            let gpuHeader = try renderedTagText("thermal.gpuInfo", in: contentView)
            let expectedCPUHeader = expectedIsChinese ? "Apple M3 Pro · 11 核（5 性能 + 6 能效）" : "Apple M3 Pro · 11-Core (5P + 6E)"
            let expectedGPUHeader = expectedIsChinese ? "Apple M3 Pro · 14 核" : "Apple M3 Pro · 14-Core"
            try assertTrue(
                thermalTitle == (expectedIsChinese ? "温度监测" : "Thermal Monitor")
                    && thermalStatus == (expectedIsChinese ? "监测中" : "Monitoring")
                    && perfSubgroup == (expectedIsChinese ? "性能核" : "Performance Cores")
                    && cpuHeader == expectedCPUHeader
                    && gpuHeader == expectedGPUHeader,
                "language-switcher(\(label)): ThermalMonitorView did not refresh live (title='\(thermalTitle)', status='\(thermalStatus)', perf='\(perfSubgroup)', cpu='\(cpuHeader)', gpu='\(gpuHeader)')"
            )
        }

        // Verify all 8 supported languages (zh-Hans, zh-Hant, en, ja, ko, de, fr, es) live across Sidebar, General, Thermal Monitor & Curve Editor.
        try await verifyAllEightLanguagesLiveSwitching(vm: vm, window: window, contentView: contentView, statusBar: statusBar)

        // Mounted starter PresetDetailHeaderView must update live in-place when language changes while already open!
        vm.selectedDestination = .preset(FanPreset.balancedSeedPresetID)
        vm.setLanguagePreference(.english)
        try? await Task.sleep(for: .milliseconds(90))
        await settleLayout(contentView)
        try assertTrue(
            try renderedTagText("preset.header.title", in: contentView) == "Balanced",
            "language-switcher(mounted-header): expected 'Balanced' while mounted"
        )
        vm.setLanguagePreference(.simplifiedChinese)
        try? await Task.sleep(for: .milliseconds(90))
        await settleLayout(contentView)
        try assertTrue(
            try renderedTagText("preset.header.title", in: contentView) == "均衡",
            "language-switcher(mounted-header): expected '均衡' in-place without remounting"
        )

        // Regression check: rapid updatePreferences + back-to-back setLanguagePreference must never revert either field.
        vm.updatePreferences { $0.menuBarDisplayMode = .rpm }
        vm.setLanguagePreference(.english)
        vm.setLanguagePreference(.simplifiedChinese)
        try? await Task.sleep(for: .milliseconds(120))
        await settleLayout(contentView)

        let diskAfterRace = PreferencesStore(directoryURL: vm.service.preferencesStore.directoryURL).preferences
        try assertTrue(
            vm.preferences.menuBarDisplayMode == .rpm
                && vm.preferences.languagePreference == .simplifiedChinese
                && vm.service.preferencesStore.preferences.menuBarDisplayMode == .rpm
                && vm.service.preferencesStore.preferences.languagePreference == .simplifiedChinese
                && diskAfterRace.menuBarDisplayMode == .rpm
                && diskAfterRace.languagePreference == .simplifiedChinese
                && MacFanCurveL10n.overrideLanguage == "zh-Hans"
                && vm.fans.map(\.name) == ["左侧风扇", "右侧风扇"],
            "language-switcher(race-regression): rapid updatePreferences + language switches reverted state (mem=\(vm.preferences), disk=\(diskAfterRace))"
        )

        try await verifyHeadlessPopUpMenuDetectsStaleTitles()

        print("PASS [language-switcher]: live system + 8-language refresh, 9-option Display Language picker, headless NSPopUpButton staleness guard & preference race guard verified")
    }

    /// Proves that `popUpMenuTitles(_:)` inspects the real SwiftUI-backed `NSPopUpButton` `NSMenu`
    /// headlessly and genuinely surfaces stale dropdown titles (never returning synthetic/cached data).
    private static func verifyHeadlessPopUpMenuDetectsStaleTitles() async throws {
        struct StaticStalePickerView: View {
            @State private var selection = 0
            let titles: [String]
            var body: some View {
                Form {
                    Picker("Stale Probe", selection: $selection) {
                        ForEach(Array(titles.enumerated()), id: \.offset) { idx, title in
                            Text(title).tag(idx)
                        }
                    }
                }
                .formStyle(.grouped)
            }
        }

        let staleTitles = ["仅图标", "风扇转速", "核心温度", "转速与温度"]
        let englishExpected = ["Icon Only", "Fan Speed", "Core Temperature", "Speed & Temp"]
        let size = NSSize(width: 420, height: 180)
        let host = NSHostingView(rootView: StaticStalePickerView(titles: staleTitles).frame(width: size.width, height: size.height))
        let win = makeOffscreenWindow(contentView: host, size: size)
        defer { win.orderOut(nil) }
        await settleLayout(host)

        let stalePopUp = try unwrap(findPopUpButtons(in: host).first, "language-switcher(staleness-probe): missing NSPopUpButton")
        let observed = popUpMenuTitles(stalePopUp)
        try assertTrue(
            observed == staleTitles && observed != englishExpected,
            "language-switcher(staleness-probe): headless inspection must report exact stale titles \(staleTitles), got \(observed)"
        )
    }

    static func renderedTagText(_ identifier: String, in root: NSView) throws -> String {
        let view = try unwrap(findView(tagged: identifier, in: root), "missing probe '\(identifier)'")
        let probe = try unwrap(view as? PassThroughProbeNSView, "probe '\(identifier)' is not PassThroughProbeNSView")
        return try unwrap(probe.observedText, "probe '\(identifier)' has nil observedText")
    }

    /// Inspects an `NSPopUpButton`'s live dropdown titles purely headlessly.
    /// Never calls `performClick(nil)`, `menu.popUp(...)`, or any modal `NSMenuTrackingSession` API.
    static func popUpMenuTitles(_ popUp: NSPopUpButton) -> [String] {
        if let menu = popUp.menu {
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
            populateSwiftUIPopUpMenuHeadlessly(popUp: popUp, menu: menu)

            var titles = nonEmptyMenuTitles(in: menu)
            if titles.isEmpty, let delegate = menu.delegate {
                delegate.menuWillOpen?(menu)
                titles = nonEmptyMenuTitles(in: menu)
                delegate.menuDidClose?(menu)
            }
            if !titles.isEmpty {
                return titles
            }
        }
        return popUp.itemTitles.filter { !$0.isEmpty }
    }

    /// Triggers SwiftUI's `AppKitPopUpAdaptor` coordinator to populate its lazy `SwiftUIMenu`
    /// without opening a visible popup window or entering AppKit modal menu tracking.
    private static func populateSwiftUIPopUpMenuHeadlessly(popUp: NSPopUpButton, menu: NSMenu) {
        guard let cell = popUp.cell,
              let delegate = menu.delegate as? NSObject
        else {
            return
        }
        let selector = Selector(("popUpButtonCell:willShowMenu:"))
        guard delegate.responds(to: selector),
              let method = class_getInstanceMethod(type(of: delegate), selector),
              method_getNumberOfArguments(method) == 4
        else {
            return
        }
        var returnTypeBuffer = [CChar](repeating: 0, count: 8)
        method_getReturnType(method, &returnTypeBuffer, returnTypeBuffer.count)
        guard returnTypeBuffer.first == CChar(UInt8(ascii: "v")) else { return }

        typealias WillShowMenuIMP = @convention(c) (AnyObject, Selector, AnyObject, NSMenu) -> Void
        let imp = unsafeBitCast(method_getImplementation(method), to: WillShowMenuIMP.self)
        imp(delegate, selector, cell, menu)
    }

    private static func nonEmptyMenuTitles(in menu: NSMenu) -> [String] {
        menu.items.filter { !$0.isSeparatorItem && !$0.title.isEmpty }.map(\.title)
    }

    static func findPopUpButtons(in root: NSView) -> [NSPopUpButton] {
        var result: [NSPopUpButton] = []
        if let popUp = root as? NSPopUpButton, !popUp.isHiddenOrHasHiddenAncestor {
            result.append(popUp)
        }
        for subview in root.subviews {
            result.append(contentsOf: findPopUpButtons(in: subview))
        }
        return result
    }
}
