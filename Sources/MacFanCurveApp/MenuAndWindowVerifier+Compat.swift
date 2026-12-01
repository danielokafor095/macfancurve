import AppKit
import MacFanCurveCore
import SwiftUI

extension MenuAndWindowVerifier {
    // MARK: - 0-Fan MacBook Air Topology

    static func verifyFanlessMacBookAirTopology() async throws {
        let vm = await makeViewModel(scenario: .fanless, extraPresets: 0)
        try assertTrue(!vm.hasFans, "fanless: viewModel.hasFans must be false")
        try assertTrue(vm.fanCount == 0, "fanless: expected 0 fans")
        try assertTrue(vm.selectedDestination == .thermalMonitor, "fanless: initial destination must be .thermalMonitor")
        try assertTrue(vm.createNewCustomPreset() == nil, "fanless: createNewCustomPreset must return nil")
        try assertTrue(
            vm.availableMenuBarDisplayModes == [.iconOnly, .temperature],
            "fanless: menu bar display modes must exclude RPM options"
        )
        try assertTrue(
            vm.effectiveMenuBarDisplayMode == .iconOnly && vm.menuBarTitleText == nil,
            "fanless: default menu bar mode must be .iconOnly with nil title; got \(String(describing: vm.menuBarTitleText))"
        )

        let statusBar = StatusBarController(viewModel: vm)
        defer { statusBar.teardown() }

        let fanlessButton = try unwrap(statusBar.currentStatusItem.button, "fanless: missing status bar button")
        try assertTrue(
            statusBar.currentStatusItem.isVisible
                && statusBar.currentStatusItem.length == NSStatusItem.squareLength
                && fanlessButton.image != nil
                && fanlessButton.imagePosition == .imageOnly
                && fanlessButton.title.isEmpty,
            "fanless: default iconOnly status item must use squareLength + imageOnly + valid template symbol"
        )

        // Switching to .rpmAndTemperature on fanless Macs must fall back cleanly to temperature-only without RPM.
        vm.preferences.menuBarDisplayMode = .rpmAndTemperature
        statusBar.updateStatusItemDisplay()
        try assertTrue(
            vm.effectiveMenuBarDisplayMode == .temperature,
            "fanless: non-iconOnly mode must coerce to .temperature"
        )
        try assertTrue(
            vm.menuBarTitleText?.hasSuffix("°C") == true && vm.menuBarTitleText?.contains("RPM") != true,
            "fanless: menu bar title must show live temperature without RPM; got \(String(describing: vm.menuBarTitleText))"
        )
        try assertTrue(
            statusBar.currentStatusItem.length == NSStatusItem.variableLength
                && fanlessButton.imagePosition == .imageLeading
                && fanlessButton.title.contains("°C")
                && !fanlessButton.title.contains("RPM"),
            "fanless: temperature mode must update status item to variableLength with °C title"
        )
        vm.preferences.menuBarDisplayMode = .iconOnly
        statusBar.updateStatusItemDisplay()

        let menu = NSMenu()
        statusBar.menuNeedsUpdate(menu)
        let titles = menu.items.map(\.title)
        try assertTrue(
            !titles.contains { $0.hasPrefix("风扇：") },
            "fanless: menu must NOT display a broken fan speed row"
        )
        try assertTrue(
            titles.contains { $0.hasPrefix("核心温度：") && $0.hasSuffix("°C") },
            "fanless: menu must show live core temperature"
        )
        try assertTrue(
            titles.contains(StatusBarController.fanlessNoteMenuTitle),
            "fanless: menu must show calm disabled fanless notice"
        )
        let noteItem = try unwrap(menu.items.first { $0.title == StatusBarController.fanlessNoteMenuTitle }, "missing fanless note item")
        try assertTrue(!noteItem.isEnabled, "fanless: notice item must be disabled")
        try assertTrue(
            menu.items.filter { $0.representedObject is UUID }.isEmpty,
            "fanless: menu must hide all manual speed presets"
        )
        try assertTrue(titles.contains("通用设置…"), "fanless: menu must keep Settings item")
        try assertTrue(titles.contains("退出 MacFanCurve"), "fanless: menu must keep Quit item")
        try assertNoServiceClutter(in: titles, context: "fanless")

        let suiteName = "org.macfancurve.verify.fanless.\(UUID().uuidString)"
        let defaults = try unwrap(UserDefaults(suiteName: suiteName), "failed to create defaults for fanless")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = PreferencesWindowController(viewModel: vm, userDefaults: defaults)
        defer { controller.teardown() }
        let window = controller.ensureWindow()
        presentHeadlessWindow(window)

        let contentView = try unwrap(window.contentView, "fanless: missing contentView")
        await settleLayout(contentView)

        try assertTrue(
            findTaggedView("sidebar.telemetry.fanless", in: contentView) != nil
                && findTaggedView("sidebar.section.general", in: contentView) == nil
                && findTaggedView("sidebar.section.presets", in: contentView) == nil
                && findTaggedView("sidebar.pinnedFooter", in: contentView) == nil
                && findTaggedView("sidebar.item.thermalMonitor", in: contentView) != nil
                && findTaggedView("sidebar.item.general", in: contentView) != nil,
            "fanless: sidebar must render flat 温度监测 + 通用设置 list without section headers or '温控策略'"
        )
        let fanlessTelemetryRect = try viewRect(tagged: "sidebar.telemetry.fanless", in: contentView)
        let fanlessThermalRect = try viewRect(tagged: "sidebar.item.thermalMonitor", in: contentView)
        let fanlessGeneralRect = try viewRect(tagged: "sidebar.item.general", in: contentView)
        try assertNoInteractiveSidebarRow(overlapping: fanlessTelemetryRect, in: contentView, context: "fanless-telemetry")
        let fanlessOrderOK = contentView.isFlipped
            ? (fanlessThermalRect.minY >= fanlessTelemetryRect.maxY - 1.0 && fanlessGeneralRect.minY >= fanlessThermalRect.maxY - 1.0)
            : (fanlessThermalRect.maxY <= fanlessTelemetryRect.minY + 1.0 && fanlessGeneralRect.maxY <= fanlessThermalRect.minY + 1.0)
        let fanlessThermalRow = try findSidebarRowHandler(forTag: "sidebar.item.thermalMonitor", in: contentView)
        let fanlessGeneralRow = try findSidebarRowHandler(forTag: "sidebar.item.general", in: contentView)
        try assertTrue(
            fanlessOrderOK && fanlessThermalRect.height >= 32.0 && fanlessGeneralRect.height >= 32.0
                && fanlessThermalRow.isRowSelected && !fanlessGeneralRow.isRowSelected,
            "fanless: non-clickable telemetry must sit above 温度监测 and 通用设置 rows (h>=32pt); telemetry=\(fanlessTelemetryRect), thermal=\(fanlessThermalRect), general=\(fanlessGeneralRect)"
        )
        try assertTrue(
            vm.chipDisplayWithCoreTopology == "Apple M3 · 8 核（4 性能 + 4 能效）"
                && vm.expandedThermalCategories == [.cpu]
                && findTaggedView("preset.card", in: contentView) != nil
                && findTaggedView("thermal.sectionHeader", in: contentView) == nil
                && findTaggedView("thermal.group.cpu", in: contentView) != nil
                && findTaggedView("thermal.chart.cpu", in: contentView) != nil
                && findTaggedView("thermal.chipTopology", in: contentView) != nil
                && findTaggedView("thermal.toggle.cpu", in: contentView) != nil
                && findTaggedView("thermal.groupBody.cpu", in: contentView) != nil
                && findTaggedView("thermal.sensor.Tp04", in: contentView) != nil
                && findTaggedView("thermal.groupBody.gpu", in: contentView) == nil,
            "fanless: ThermalMonitorView must render CPU expanded by default (4P + 4E topology, 24h chart) while GPU starts collapsed"
        )
        let toolbarItems = window.toolbar?.items ?? []
        let hasNewPresetButton = toolbarItems.contains { item in
            item.label == "新建配置" || item.itemIdentifier.rawValue.localizedCaseInsensitiveContains("new")
        }
        let hasSavePresetButton = toolbarItems.contains { item in
            item.itemIdentifier == PreferencesWindowController.savePresetToolbarItemIdentifier
        }
        try assertTrue(
            !hasNewPresetButton && !hasSavePresetButton,
            "fanless: Preferences toolbar must hide Save and `+ 新建配置` buttons"
        )

        print("PASS [topology-0fan]: MacBook Air menu bar, sidebar telemetry, hidden + toolbar, and thermal monitor verified")
    }

    // MARK: - 1-Fan Mac mini Topology

    static func verifySingleFanMacMiniTopology() async throws {
        let vm = await makeViewModel(scenario: .singleFan, extraPresets: 0)
        try assertTrue(vm.hasFans && vm.fanCount == 1 && !vm.hasMultipleFans, "singleFan: expected 1-fan topology")

        let statusBar = StatusBarController(viewModel: vm)
        defer { statusBar.teardown() }

        let menu = NSMenu()
        statusBar.menuNeedsUpdate(menu)
        let titles = menu.items.map(\.title)
        try assertTrue(
            titles.contains { $0.hasPrefix("风扇：") && $0.hasSuffix(" RPM") && !$0.contains("左") && !$0.contains("右") },
            "singleFan: menu must display clean single-fan RPM readout; got \(titles.first ?? "<none>")"
        )

        let suiteName = "org.macfancurve.verify.single.\(UUID().uuidString)"
        let defaults = try unwrap(UserDefaults(suiteName: suiteName), "failed to create defaults for singleFan")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = PreferencesWindowController(viewModel: vm, userDefaults: defaults)
        defer { controller.teardown() }
        let window = controller.ensureWindow()
        presentHeadlessWindow(window)

        let contentView = try unwrap(window.contentView, "singleFan: missing contentView")
        await settleLayout(contentView)

        try assertTrue(
            findTaggedView("sidebar.telemetry.singleFan", in: contentView) != nil,
            "singleFan: sidebar must render 2-column (风扇 + 核心) telemetry strip"
        )

        // Verify Built-in vs Curve/Fixed Custom 0.00pt header parity and hidden multi-fan switcher on 1-fan Macs.
        let fixedSingle = try vm.service.presetStore.createPreset(
            name: "单风扇固定",
            icon: "fanblades",
            mode: .custom(.linked(rpm: 2400))
        )
        vm.presets = vm.service.presetStore.presets

        vm.selectedDestination = .preset(FanPreset.autoPresetID)
        await settleLayout(contentView)
        let autoHeaderTop = try topOffset(of: "preset.header", in: contentView)
        let autoCardTop = try topOffset(of: "preset.card", in: contentView)

        vm.selectedDestination = .preset(FanPreset.balancedSeedPresetID)
        await settleLayout(contentView)
        let curveHeaderTop = try topOffset(of: "preset.header", in: contentView)
        let curveCardTop = try topOffset(of: "preset.card", in: contentView)
        try assertTrue(
            abs(curveHeaderTop - autoHeaderTop) <= 0.5 && abs(curveCardTop - autoCardTop) <= 0.5,
            "singleFan: Built-in vs Curve header/card shifted (\(abs(curveHeaderTop - autoHeaderTop))pt / \(abs(curveCardTop - autoCardTop))pt)"
        )
        try assertTrue(
            findTaggedView("curve.canvas", in: contentView) != nil,
            "singleFan: Balanced preset must render BIOS thermal curve canvas"
        )

        vm.selectedDestination = .preset(fixedSingle.id)
        await settleLayout(contentView)
        let customHeaderTop = try topOffset(of: "preset.header", in: contentView)
        let customCardTop = try topOffset(of: "preset.card", in: contentView)

        try assertTrue(
            abs(customHeaderTop - autoHeaderTop) <= 0.5 && abs(customCardTop - autoCardTop) <= 0.5,
            "singleFan: Built-in vs Fixed Custom header/card shifted (\(abs(customHeaderTop - autoHeaderTop))pt / \(abs(customCardTop - autoCardTop))pt)"
        )
        try assertTrue(
            findTaggedView("preset.linkedSwitch", in: contentView) == nil
                && findTaggedView("fixed.unitToggle", in: contentView) == nil
                && findTaggedView("curve.unitToggle", in: contentView) == nil,
            "singleFan: fixed custom detail view must hide multi-fan linked switch and omit % unit toggles"
        )

        print("PASS [topology-1fan]: Mac mini M4 single-fan readout, 2-column telemetry, RPM-only curve + fixed, hidden checkbox, and 0.00pt header parity verified")
    }

    // MARK: - 3-Fan Mac Pro Topology

    static func verifyTripleFanMacProTopology() async throws {
        let mock = MockFanControlService(scenario: .tripleFan, enableLiveJitter: false)
        let independentPreset = try mock.presetStore.createPreset(
            name: "静音三风道",
            icon: "wind",
            mode: .custom(.perFan([0: 1450, 1: 1800, 2: 2150]))
        )
        let initial = await mock.currentSnapshot
        let profile = await mock.hardwareProfile
        let vm = MacFanCurveViewModel(
            service: mock,
            initialSnapshot: initial,
            initialHardwareProfile: profile,
            isDemoMode: true
        )
        try assertTrue(vm.fanCount == 3 && vm.hasMultipleFans, "tripleFan: expected 3-fan topology")

        let statusBar = StatusBarController(viewModel: vm)
        defer { statusBar.teardown() }

        let menu = NSMenu()
        statusBar.menuNeedsUpdate(menu)
        let titles = menu.items.map(\.title)
        try assertTrue(
            titles.contains { $0.hasPrefix("风扇：风扇 1 ") && $0.contains("风扇 2 ") && $0.contains("风扇 3 ") && $0.hasSuffix(" RPM") },
            "tripleFan: menu must format all 3 fans cleanly; got \(titles.first ?? "<none>")"
        )
        let enTripleSummary = MacFanCurveL10n.withLanguage("en") { MacFanCurveFormat.fanTelemetrySummary(vm.fans) }
        try assertTrue(
            enTripleSummary.hasPrefix("F1 ") && enTripleSummary.contains("F2 ") && enTripleSummary.contains("F3 ") && enTripleSummary.hasSuffix(" RPM"),
            "tripleFan(en): multi-fan summary mismatch: '\(enTripleSummary)'"
        )

        let suiteName = "org.macfancurve.verify.triple.\(UUID().uuidString)"
        let defaults = try unwrap(UserDefaults(suiteName: suiteName), "failed to create defaults for tripleFan")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        vm.selectedDestination = .preset(independentPreset.id)
        let controller = PreferencesWindowController(viewModel: vm, userDefaults: defaults)
        defer { controller.teardown() }
        let window = controller.ensureWindow()
        presentHeadlessWindow(window)

        let contentView = try unwrap(window.contentView, "tripleFan: missing contentView")
        await settleLayout(contentView)

        try assertTrue(
            findTaggedView("sidebar.telemetry.multiFan", in: contentView) != nil,
            "tripleFan: sidebar must render overflow-free multi-fan telemetry strip"
        )
        try assertTrue(
            findTaggedView("preset.linkedSwitch", in: contentView) != nil
                && findTaggedView("preset.linkedSwitch.caption", in: contentView) != nil
                && findTaggedView("fixed.unitToggle", in: contentView) == nil,
            "tripleFan: custom fixed detail view must show multi-fan linked switch module without % unit toggle"
        )

        let rpmRows = findAllTaggedViews("preset.rpmRow", in: contentView)
        try assertTrue(
            rpmRows.count == 3,
            "tripleFan: independent mode must render all 3 fan slider rows, got \(rpmRows.count)"
        )

        print("PASS [topology-3fan]: Mac Pro M2 Ultra menu readout, multi-fan telemetry, linked checkbox, and 3 independent sliders verified")
    }

    // MARK: - Status Bar Display Mode Transitions & Fallback Verification

    static func verifyStatusBarDisplayModeTransitions() async throws {
        let vm = await makeViewModel(scenario: .normal, extraPresets: 0)
        try assertTrue(
            vm.preferences.menuBarDisplayMode == .iconOnly,
            "statusBar: brand-new default menuBarDisplayMode must be .iconOnly"
        )

        let statusBar = StatusBarController(viewModel: vm)
        defer { statusBar.teardown() }

        let item = statusBar.currentStatusItem
        let button = try unwrap(item.button, "statusBar: missing NSStatusBarButton")

        // 1. Initial .iconOnly state: squareLength, imageOnly, valid template symbol, empty title.
        try assertTrue(item.isVisible, "statusBar(.iconOnly): statusItem.isVisible must be true")
        try assertTrue(item.length == NSStatusItem.squareLength, "statusBar(.iconOnly): length must be squareLength")
        try assertTrue(button.image != nil && button.image?.isTemplate == true, "statusBar(.iconOnly): must have template image")
        try assertTrue(button.imagePosition == .imageOnly, "statusBar(.iconOnly): imagePosition must be .imageOnly")
        try assertTrue(button.title.isEmpty, "statusBar(.iconOnly): title must be empty")
        try assertTrue(
            StatusBarController.spinningFanSymbols.contains(statusBar.currentSymbolName ?? ""),
            "statusBar(.iconOnly): expected spinning fan symbol, got \(String(describing: statusBar.currentSymbolName))"
        )

        // Redundant refresh with unchanged state must skip button mutations to avoid 2s layout churn.
        let mutationsAfterInit = statusBar.buttonMutationCount
        statusBar.updateStatusItemDisplay()
        try assertTrue(
            statusBar.buttonMutationCount == mutationsAfterInit,
            "statusBar: unchanged refresh must skip button mutation"
        )

        // 2. Transition to .rpmAndTemperature: variableLength, imageLeading, compact "RPM · °C" native title + image.
        vm.updatePreferences { $0.menuBarDisplayMode = .rpmAndTemperature }
        _ = await waitUntil { item.length == NSStatusItem.variableLength && button.title.contains("°C") }
        try assertTrue(item.isVisible, "statusBar(.rpmAndTemperature): statusItem.isVisible must remain true")
        try assertTrue(item.length == NSStatusItem.variableLength, "statusBar(.rpmAndTemperature): length must be variableLength")
        try assertTrue(button.image != nil && button.image?.isTemplate == true, "statusBar(.rpmAndTemperature): image must remain valid")
        try assertTrue(button.imagePosition == .imageLeading, "statusBar(.rpmAndTemperature): imagePosition must be .imageLeading")
        try assertTrue(
            button.title.contains(" · ") && button.title.contains("°C") && !button.title.contains("RPM"),
            "statusBar(.rpmAndTemperature): title must use compact '<rpm> · <temp>°C' without 'RPM', got \(String(reflecting: button.title))"
        )
        try assertTrue(
            button.font == StatusBarController.statusBarFont,
            "statusBar(.rpmAndTemperature): button.font must be monospacedDigitSystemFont(12, .medium)"
        )

        // 2b. Verify .rpm keeps "RPM" and .temperature shows "°C".
        try assertTrue(
            vm.menuBarTitleText(for: .rpm)?.hasSuffix(" RPM") == true,
            "menuBarTitleText(.rpm) must retain 'RPM' suffix, got \(String(describing: vm.menuBarTitleText(for: .rpm)))"
        )
        try assertTrue(
            vm.menuBarTitleText(for: .temperature)?.hasSuffix("°C") == true
                && vm.menuBarTitleText(for: .temperature)?.contains("·") != true,
            "menuBarTitleText(.temperature) must show temperature only, got \(String(describing: vm.menuBarTitleText(for: .temperature)))"
        )

        // 3. Transition back to .iconOnly: clean return to squareLength + imageOnly + empty title.
        vm.updatePreferences { $0.menuBarDisplayMode = .iconOnly }
        _ = await waitUntil { item.length == NSStatusItem.squareLength && button.title.isEmpty }
        try assertTrue(item.isVisible, "statusBar(back to .iconOnly): statusItem.isVisible must remain true")
        try assertTrue(item.length == NSStatusItem.squareLength, "statusBar(back to .iconOnly): length must return to squareLength")
        try assertTrue(button.image != nil, "statusBar(back to .iconOnly): image must remain valid")
        try assertTrue(button.imagePosition == .imageOnly, "statusBar(back to .iconOnly): imagePosition must return to .imageOnly")
        try assertTrue(button.title.isEmpty, "statusBar(back to .iconOnly): title must be empty")

        // 4. Idle (0 RPM) fan transitions to idle symbol chain cleanly.
        if let currentTelemetry = vm.snapshot.telemetry {
            let idleFans = currentTelemetry.fans.map { fan in
                FanInfo(
                    index: fan.index,
                    name: fan.name,
                    rawLabel: fan.rawLabel,
                    actualRPM: 0,
                    minRPM: fan.minRPM,
                    maxRPM: fan.maxRPM,
                    targetRPM: 0,
                    mode: fan.mode,
                    fanCount: currentTelemetry.fans.count
                )
            }
            let idleTelemetry = TelemetrySnapshot(
                timestamp: Date(), hardwareModel: currentTelemetry.hardwareModel,
                chipDisplayName: currentTelemetry.chipDisplayName, cpuCoreTopologyLabel: currentTelemetry.cpuCoreTopologyLabel,
                fans: idleFans, thermal: currentTelemetry.thermal, forceTestEnabled: currentTelemetry.forceTestEnabled
            )
            vm.snapshot = MacFanCurveSnapshot(
                telemetry: idleTelemetry,
                helperStatus: vm.snapshot.helperStatus,
                activeSelection: vm.snapshot.activeSelection,
                lastUpdated: Date()
            )
            statusBar.updateStatusItemDisplay()
            try assertTrue(
                StatusBarController.idleFanSymbols.contains(statusBar.currentSymbolName ?? ""),
                "statusBar(idle): expected idle fan symbol, got \(String(describing: statusBar.currentSymbolName))"
            )
        }

        // 5. Verify all-symbols-failed fallback prevents 0-width collapse.
        let fallbackBar = StatusBarController(viewModel: vm, symbolImageLoader: { _ in nil })
        defer { fallbackBar.teardown() }
        let fallbackItem = fallbackBar.currentStatusItem
        let fallbackButton = try unwrap(fallbackItem.button, "statusBar(fallback): missing button")
        try assertTrue(fallbackItem.isVisible, "statusBar(fallback): must remain visible")
        try assertTrue(fallbackItem.length == NSStatusItem.variableLength, "statusBar(fallback): length must be variableLength")
        try assertTrue(fallbackButton.image == nil, "statusBar(fallback): image must be nil when all symbols fail")
        try assertTrue(fallbackButton.imagePosition == .noImage, "statusBar(fallback): imagePosition must be .noImage")
        let expectedFallbackTitle = MacFanCurveL10n.string("sidebar.telemetry.fan")
        try assertTrue(fallbackButton.title == expectedFallbackTitle, "statusBar(fallback): title must fall back to localized '\(expectedFallbackTitle)', got \(String(reflecting: fallbackButton.title))")
        try assertTrue(MacFanCurveL10n.withLanguage("en") { MacFanCurveL10n.string("sidebar.telemetry.fan") } == "Fan", "statusBar(fallback/en): expected 'Fan'")

        print("PASS [statusbar-modes]: .iconOnly (squareLength) <-> .rpmAndTemperature (variableLength), no-op cache, and localized Fan fallback verified")
    }

    // MARK: - macOS 15.7 Sequoia Fallback vs macOS 26 Liquid Glass Parity

    static func verifySequoiaFallbackSwitcherParity() async throws {
        let vm = await makeViewModel(scenario: .normal, extraPresets: 0)
        let fixedPreset = try vm.service.presetStore.createPreset(
            name: "固定转速对比",
            icon: "fanblades",
            mode: .custom(.linked(rpm: 4200))
        )
        vm.presets = vm.service.presetStore.presets
        let size = NSSize(width: 520, height: 520)

        let modernHost = NSHostingView(
            rootView: PresetCustomDetailView(viewModel: vm, preset: fixedPreset)
                .frame(width: size.width, height: size.height)
                .environment(\.macFanCurveForceLegacySequoiaStyle, false)
        )
        let modernWin = makeOffscreenWindow(contentView: modernHost, size: size)
        defer { modernWin.orderOut(nil) }
        await settleLayout(modernHost)

        let legacyHost = NSHostingView(
            rootView: PresetCustomDetailView(viewModel: vm, preset: fixedPreset)
                .frame(width: size.width, height: size.height)
                .environment(\.macFanCurveForceLegacySequoiaStyle, true)
        )
        let legacyWin = makeOffscreenWindow(contentView: legacyHost, size: size)
        defer { legacyWin.orderOut(nil) }
        await settleLayout(legacyHost)

        let legacyModePicker = try unwrap(
            findTaggedView("preset.modePicker", in: legacyHost),
            "Sequoia fallback mode must render preset.modePicker"
        )
        let modernModePicker = try unwrap(
            findTaggedView("preset.modePicker", in: modernHost),
            "macOS 26 mode must render preset.modePicker"
        )
        let legacyHeader = try unwrap(
            findTaggedView("preset.header", in: legacyHost),
            "Sequoia fallback mode must render preset.header"
        )
        let modernHeader = try unwrap(
            findTaggedView("preset.header", in: modernHost),
            "macOS 26 mode must render preset.header"
        )
        try assertTrue(
            findTaggedView("preset.linkedSwitch", in: legacyHost) != nil
                && findTaggedView("preset.linkedSwitch", in: modernHost) != nil
                && findTaggedView("preset.modeSwitcher", in: legacyHost) == nil
                && findTaggedView("preset.modeSwitcher", in: modernHost) == nil,
            "both macOS 26 and Sequoia modes must render preset.linkedSwitch & preset.modePicker without legacy modeSwitcher"
        )
        let modeHeightDelta = abs(modernModePicker.bounds.height - legacyModePicker.bounds.height)
        let headerHeightDelta = abs(modernHeader.bounds.height - legacyHeader.bounds.height)
        try assertTrue(
            modeHeightDelta <= 0.5 && headerHeightDelta <= 0.5,
            "Sequoia fallback height mismatch vs macOS 26: modeDelta=\(modeHeightDelta)pt, headerDelta=\(headerHeightDelta)pt"
        )
        print(
            String(
                format: "PASS [macos15-fallback]: macOS 26 & Sequoia (15.7) page header + borderless mode picker parity verified (headerH=%.1fpt, modeDelta=%.2fpt)",
                legacyHeader.bounds.height,
                modeHeightDelta
            )
        )
    }

    // MARK: - Local Tag Lookup Helpers

    private static func findAllTaggedViews(_ identifier: String, in root: NSView) -> [NSView] {
        var result: [NSView] = []
        if root.identifier?.rawValue == identifier {
            result.append(root)
        }
        for subview in root.subviews {
            result.append(contentsOf: findAllTaggedViews(identifier, in: subview))
        }
        return result
    }

    private static func topOffset(of identifier: String, in root: NSView) throws -> CGFloat {
        let view = try unwrap(findTaggedView(identifier, in: root), "missing view tagged '\(identifier)'")
        let rect = view.convert(view.bounds, to: root)
        return root.isFlipped ? rect.minY : (root.bounds.maxY - rect.maxY)
    }
}
