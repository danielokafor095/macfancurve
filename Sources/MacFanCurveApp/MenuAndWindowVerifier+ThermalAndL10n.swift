import AppKit
import MacFanCurveCore
import SwiftUI

extension MenuAndWindowVerifier {
    private struct HorizontalMetrics {
        let minX: CGFloat
        let width: CGFloat
    }

    // MARK: - Thermal Monitor Persistence, Mid-Animation Stability, SoC Layout & Zero-Leak Identity Text Audit

    static func verifyFanEquippedThermalMonitorAndPersistence() async throws {
        let suiteName = "org.macfancurve.verify.thermal.\(UUID().uuidString)"
        let defaults = try unwrap(UserDefaults(suiteName: suiteName), "failed to create defaults for thermal check")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let vm = await makeViewModel(scenario: .normal, extraPresets: 1)
        try assertTrue(vm.hasFans, "thermal-monitor: expected fan-equipped Mac")

        let controller = PreferencesWindowController(viewModel: vm, userDefaults: defaults)
        defer { controller.teardown() }

        let window = controller.ensureWindow()
        presentHeadlessWindow(window)

        let contentView = try unwrap(window.contentView, "thermal-monitor: missing contentView")
        await settleLayout(contentView)

        try assertTrue(
            findView(tagged: "sidebar.item.thermalMonitor", in: contentView) != nil
                && findView(tagged: "sidebar.item.general", in: contentView) != nil
                && findView(tagged: "sidebar.section.general", in: contentView) == nil,
            "thermal-monitor: fan-equipped sidebar must expose bottom-pinned 温度监测 + 通用设置 without '通用' section header"
        )

        vm.selectedDestination = .thermalMonitor
        await settleLayout(contentView)

        let groups = vm.thermal?.sensorGroups ?? []
        try assertTrue(groups.count == 6, "thermal-monitor: expected 6 sensor groups, got \(groups.count)")
        for tag in ["preset.header", "preset.card", "preset.footer"] {
            try assertTrue(findView(tagged: tag, in: contentView) != nil, "thermal-monitor: missing '\(tag)'")
        }
        try assertTrue(findView(tagged: "thermal.sectionHeader", in: contentView) == nil, "thermal-monitor: legacy section header must be removed")

        // Verify default CPU expanded, uniform Max pill on ALL cards (including SoC), and NO raw ID (TCMb) on single-sensor cards.
        try assertTrue(vm.expandedThermalCategories == [.cpu], "thermal-monitor: CPU must be expanded by default")
        try assertTrue(
            findView(tagged: "thermal.chipTopology", in: contentView) != nil
                && findView(tagged: "thermal.gpuInfo", in: contentView) != nil
                && findView(tagged: "thermal.ssdInfo", in: contentView) != nil,
            "thermal-monitor: missing CPU/GPU/SSD header metadata labels"
        )
        for group in groups {
            let key = group.category.rawValue
            let cardRect = try viewRect(tagged: "thermal.group.\(key)", in: contentView)
            let chartRect = try viewRect(tagged: "thermal.chart.\(key)", in: contentView)
            let avgRect = try viewRect(tagged: "thermal.avg.\(key)", in: contentView)
            let maxRect = try viewRect(tagged: "thermal.max.\(key)", in: contentView)
            try assertTrue(abs(avgRect.height - 32.0) <= 1.0, "thermal-monitor: direct avg text '\(key)' height must be 32pt, got \(avgRect.height)")
            let maxAligned = contentView.isFlipped ? (maxRect.minY >= avgRect.minY - 2.0 && maxRect.maxY <= avgRect.maxY + 2.5) : (maxRect.maxY <= avgRect.maxY + 2.0 && maxRect.minY >= avgRect.minY - 2.5)
            try assertTrue(maxAligned, "thermal-monitor: Max pill '\(key)' misaligned with 32pt avg text (avg=\(avgRect), max=\(maxRect))")
            try assertTrue(findView(tagged: "thermal.bar.\(key)", in: contentView) == nil, "thermal-monitor: legacy bar '\(key)' must be removed")
            try assertTrue(abs(chartRect.height - ThermalHistoryLineChart.totalHeight) <= 1.0, "thermal-monitor: chart '\(key)' height mismatch")
            if group.isCollapsible {
                let toggleRect = try viewRect(tagged: "thermal.toggle.\(key)", in: contentView)
                try assertTrue(abs(toggleRect.midX - cardRect.midX) <= 1.5, "thermal-monitor: chevron '\(key)' must be centered")
                let toggleBelowChart = contentView.isFlipped ? (toggleRect.minY >= chartRect.maxY - 0.5) : (toggleRect.maxY <= chartRect.minY + 0.5)
                try assertTrue(toggleBelowChart, "thermal-monitor: chevron '\(key)' must sit below 24h line chart")
                try assertTrue(
                    (group.category == .cpu) == (findView(tagged: "thermal.groupBody.\(key)", in: contentView) != nil),
                    "thermal-monitor: unexpected default expand state for '\(key)'"
                )
            } else {
                try assertTrue(findView(tagged: "thermal.toggle.\(key)", in: contentView) == nil, "thermal-monitor: single-sensor '\(key)' must hide chevron")
                if let singleSensor = group.sensors.first {
                    try assertTrue(
                        findView(tagged: "thermal.sensor.\(singleSensor.id)", in: contentView) == nil,
                        "thermal-monitor: single-sensor '\(key)' must NOT render raw sensor ID '\(singleSensor.id)' in header"
                    )
                }
            }
        }
        try assertTrue(
            findView(tagged: "thermal.subgroup.performance", in: contentView) != nil
                && findView(tagged: "thermal.subgroup.efficiency", in: contentView) != nil
                && findView(tagged: "thermal.sensor.Tp04", in: contentView) != nil,
            "thermal-monitor: default expanded CPU must show P/E subgroups and tiles immediately"
        )
        let perfTileW = try viewRect(tagged: "thermal.sensor.Tp04", in: contentView).width
        let effTileW = try viewRect(tagged: "thermal.sensor.Te04", in: contentView).width
        try assertTrue(abs(perfTileW - effTileW) <= 1.0, "thermal-monitor: 3-col tiles must match width (\(perfTileW) vs \(effTileW))")
        try assertThermalFramesStrictlyContained(groups: groups, in: contentView, cpuExpanded: true)

        // Capture baselines before card collapse -> re-expand AND sidebar collapse -> expand.
        let trackedTags = ["preset.header", "thermal.group.cpu", "thermal.chart.cpu", "thermal.group.gpu"]
        let baselineHorizontal = try captureHorizontalMetrics(tags: trackedTags, in: contentView)
        let baselineWindowSize = window.frame.size
        let splitView = try unwrap(controller.currentSplitView, "thermal-monitor: missing NSSplitView")
        let baselineSidebar = try unwrap(splitView.arrangedSubviews.first?.frame, "missing sidebar frame")
        let baselineDetail = try unwrap(splitView.arrangedSubviews.last?.frame, "missing detail frame")
        let initialExpandedCPUHeight = try viewRect(tagged: "thermal.group.cpu", in: contentView).height

        try await pumpThermalUpdatesAndAssertContained(vm: vm, groups: groups, in: contentView, cycles: 4, expectCPUExpanded: true)

        // Item 3 & Item 4: Mid-animation 20ms polling during CPU card collapse + concurrent direct identity-transition temp updates (43.1 -> 44.8 -> 41.2 -> 47.6).
        try triggerToggle(tagged: "thermal.toggle.cpu", labelNeedle: "收起 CPU", in: contentView, window: window)
        try await pollCardTransitionZeroHorizontalShift(
            vm: vm, groups: groups, window: window, splitView: splitView, contentView: contentView,
            baselineHorizontal: baselineHorizontal, expectedWindowSize: baselineWindowSize,
            expectedSidebar: baselineSidebar, expectedDetail: baselineDetail, phase: "card-collapse"
        )
        await settleLayout(contentView)
        try assertZeroHorizontalShift(baseline: baselineHorizontal, in: contentView, phase: "after-card-collapse")
        let collapsedCPUHeight = try viewRect(tagged: "thermal.group.cpu", in: contentView).height
        try assertTrue(
            findView(tagged: "thermal.groupBody.cpu", in: contentView) == nil && initialExpandedCPUHeight > collapsedCPUHeight + 40,
            "thermal-monitor: collapsing CPU must hide tray and reduce height"
        )

        // Expand GPU, switch pages (preset -> general -> thermalMonitor), assert GPU stays expanded & CPU collapsed.
        try triggerToggle(tagged: "thermal.toggle.gpu", labelNeedle: "展开 GPU", in: contentView, window: window)
        await settleLayout(contentView)
        try assertTrue(vm.expandedThermalCategories == [.gpu] && findView(tagged: "thermal.groupBody.gpu", in: contentView) != nil, "thermal-monitor: GPU must expand")
        for dest in [PreferencesDestination.preset(FanPreset.autoPresetID), .general, .thermalMonitor] {
            vm.selectedDestination = dest
            await settleLayout(contentView)
        }
        try assertTrue(
            vm.expandedThermalCategories == [.gpu]
                && findView(tagged: "thermal.groupBody.cpu", in: contentView) == nil
                && findView(tagged: "thermal.groupBody.gpu", in: contentView) != nil,
            "thermal-monitor: expanded categories must persist across destination switches"
        )

        // Item 3 & Item 4: Mid-animation 20ms polling during CPU card re-expand + concurrent direct identity-transition temp updates.
        try triggerToggle(tagged: "thermal.toggle.cpu", labelNeedle: "展开 CPU", in: contentView, window: window)
        try await pollCardTransitionZeroHorizontalShift(
            vm: vm, groups: groups, window: window, splitView: splitView, contentView: contentView,
            baselineHorizontal: baselineHorizontal, expectedWindowSize: baselineWindowSize,
            expectedSidebar: baselineSidebar, expectedDetail: baselineDetail, phase: "card-reexpand"
        )
        await settleLayout(contentView)
        try assertZeroHorizontalShift(baseline: baselineHorizontal, in: contentView, phase: "after-card-reexpand")
        try assertThermalFramesStrictlyContained(groups: groups, in: contentView, cpuExpanded: true)

        // Item 4 CRITICAL REGRESSION: Poll every 20ms during SIDEBAR collapse -> expand at 780×560 & 1000×700
        // (ZERO right-squeeze, ZERO splitView width blow-up, ZERO sidebar clipping, ZERO toolbar overflow).
        try await verifySidebarToggleZeroRightSqueeze(
            controller: controller, window: window, splitView: splitView, contentView: contentView,
            vm: vm, groups: groups, phasePrefix: "780x560"
        )

        let narrowCardWidth = try viewRect(tagged: "thermal.group.cpu", in: contentView).width
        window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 1000, height: 700)), display: true)
        await settleLayout(contentView)
        let wideCardWidth = try viewRect(tagged: "thermal.group.cpu", in: contentView).width
        try assertTrue(wideCardWidth > narrowCardWidth + 150, "thermal-monitor: widening window must widen cards cleanly")
        try assertThermalFramesStrictlyContained(groups: groups, in: contentView, cpuExpanded: true)
        try await verifySidebarToggleZeroRightSqueeze(
            controller: controller, window: window, splitView: splitView, contentView: contentView,
            vm: vm, groups: groups, phasePrefix: "1000x700"
        )

        await vm.service.refreshNow()
        let refreshed = await vm.service.currentSnapshot
        vm.applyIncomingSnapshot(refreshed, profile: refreshed.telemetry?.hardwareProfile ?? vm.hardwareProfile)
        await settleLayout(contentView)
        try assertTrue(
            vm.selectedDestination == .thermalMonitor && findView(tagged: "thermal.groupBody.cpu", in: contentView) != nil,
            "thermal-monitor: live refresh must keep .thermalMonitor and expanded CPU state"
        )

        // Full-height expanded view check: all Max pills, collapsible sensors, NO SoC TCMb tag, P/E subgroups, zero forbidden strings, zero focus rings.
        let bentoSize = NSSize(width: 580, height: 2200)
        vm.expandedThermalCategories = Set(groups.filter(\.isCollapsible).map(\.category))
        let bentoHosting = NSHostingView(rootView: ThermalMonitorView(viewModel: vm).frame(width: bentoSize.width, height: bentoSize.height))
        let bentoWindow = makeOffscreenWindow(contentView: bentoHosting, size: bentoSize)
        defer { bentoWindow.orderOut(nil) }
        await settleLayout(bentoHosting)

        for group in groups {
            _ = try unwrap(findView(tagged: "thermal.max.\(group.category.rawValue)", in: bentoHosting), "missing max pill for \(group.category.rawValue)")
            if group.isCollapsible {
                for sensor in group.sensors {
                    _ = try unwrap(findView(tagged: "thermal.sensor.\(sensor.id)", in: bentoHosting), "missing sensor '\(sensor.id)'")
                }
            } else {
                for sensor in group.sensors {
                    try assertTrue(
                        findView(tagged: "thermal.sensor.\(sensor.id)", in: bentoHosting) == nil,
                        "thermal-monitor: single-sensor '\(group.category.rawValue)' must NOT render '\(sensor.id)' header tag"
                    )
                }
            }
        }
        let cpuGroup = try unwrap(groups.first { $0.category == .cpu }, "thermal-monitor: missing CPU sensor group")
        try assertTrue(vm.chipDisplayWithCoreTopology == "Apple M3 Pro · 11 核（5 性能 + 6 能效）", "thermal-monitor: chip topology mismatch, got '\(vm.chipDisplayWithCoreTopology)'")
        try assertTrue(vm.gpuDisplayWithCoreCount == "Apple M3 Pro · 14 核", "thermal-monitor: GPU header metadata mismatch")
        try assertTrue(vm.ssdDisplayWithCapacity == "APPLE SSD AP0512Z · 500 GB", "thermal-monitor: SSD header metadata mismatch")
        try assertTrue(cpuGroup.subgroups.map(\.title) == ["性能核", "能效核"], "thermal-monitor: CPU subgroup titles mismatch")
        let subgroupSensorNames = cpuGroup.subgroups.flatMap { $0.sensors.map(\.name) }
        try assertTrue(
            subgroupSensorNames.contains("传感器 1") && !subgroupSensorNames.contains { $0.contains("性能核区") || $0.contains("能效核区") },
            "thermal-monitor: expanded CPU subgroup tiles must strip zone prefixes"
        )
        let strings = collectAccessibilityAndTextStrings(in: contentView) + collectAccessibilityAndTextStrings(in: bentoHosting)
        for forbidden in ["参考", "核心平均温度", "全部收起", "全部展开", "个传感器", "点击折叠", "点击展开", "性能核区", "能效核区", "0123456789", "TCMb"] {
            try assertTrue(!strings.contains { $0.contains(forbidden) }, "thermal-monitor: forbidden text '\(forbidden)' rendered")
        }
        try assertTrue(
            findEditableTextFields(in: bentoHosting).isEmpty
                && !(bentoWindow.firstResponder is NSText) && !(bentoWindow.firstResponder is NSControl)
                && !(window.firstResponder is NSText) && !(window.firstResponder is NSControl),
            "thermal-monitor: unified Bento UI must have zero focus rings"
        )

        print("PASS [fan-thermal-monitor]: direct zero-leak identity-transition average text (zero nested NSHostingView), 32pt containment audit, SoC Max, and 20ms mid-animation stability verified")
    }

    // MARK: - Floating Tooltip & Multi-Language Parity (zh-Hans & en)

    static func verifyHoverTooltipAndLocalizationParity() async throws {
        let plotW: CGFloat = 460
        let plotH = ThermalHistoryLineChart.plotHeight
        let pillSize = CGSize(width: 86, height: 19)
        for (px, py) in [(4.0, 10.0), (4, 52), (120, 14), (229, 45), (231, 18), (360, 48), (456, 12), (456, 54)] {
            let rect = ThermalHistoryLineChart.computeTooltipPlacement(
                pointX: px, pointY: py, plotWidth: plotW, plotHeight: plotH, pillSize: pillSize
            ).rect
            try assertTrue(
                rect.minX >= 3.9 && rect.maxX <= plotW - 3.9 && rect.minY >= 3.9 && rect.maxY <= plotH - 3.9,
                "tooltip clipped plot bounds at (\(px),\(py)): rect=\(rect)"
            )
            try assertTrue(!rect.intersects(CGRect(x: px - 4.2, y: py - 4.2, width: 8.4, height: 8.4)), "tooltip obscured hovered dot at (\(px),\(py))")
        }

        let now = Date()
        let samplePoints = (0..<24).map { idx in
            ThermalHistoryPoint(timestamp: now.addingTimeInterval(Double(idx - 23) * 3600), celsius: 42.0 + Double(idx % 6) * 2.1)
        }
        let chartHost = NSHostingView(
            rootView: ThermalHistoryLineChart(
                points: samplePoints, currentCelsius: 48.3, category: .cpu, referenceDate: now, forcedHoverX: 140
            ).frame(width: 480, height: ThermalHistoryLineChart.totalHeight)
        )
        let chartWin = makeOffscreenWindow(contentView: chartHost, size: NSSize(width: 480, height: ThermalHistoryLineChart.totalHeight))
        defer { chartWin.orderOut(nil) }
        await settleLayout(chartHost)
        let chartRect = try viewRect(tagged: "thermal.chart.cpu", in: chartHost)
        let tooltipRect = try viewRect(tagged: "thermal.chartTooltip.cpu", in: chartHost)
        try assertTrue(chartRect.insetBy(dx: -1, dy: -1).contains(tooltipRect), "floating tooltip escaped chart plot area")

        let previousLang = MacFanCurveL10n.overrideLanguage
        defer { MacFanCurveL10n.overrideLanguage = previousLang }
        let keyPrefixes = ["app.", "menubar.", "format.", "fan.", "preset.", "curve.", "sidebar.", "thermal.", "sensor.", "settings.", "helper.", "error.", "conflict."]

        for (lang, expectedMenuPref, expectedSidebarThermal, expectedAutoName, expectedMonitoring, expectedSubgroups) in [
            ("zh-Hans", "通用设置…", "温度监测", "系统控制", "监测中", ["性能核", "能效核"]),
            ("en", "Settings…", "Thermal Monitor", "System Control", "Monitoring", ["Performance Cores", "Efficiency Cores"]),
        ] {
            MacFanCurveL10n.overrideLanguage = lang
            let vm = await makeViewModel(scenario: .normal, extraPresets: 0)
            let statusBar = StatusBarController(viewModel: vm)
            defer { statusBar.teardown() }

            let menu = NSMenu()
            statusBar.menuNeedsUpdate(menu)
            let menuTitles = menu.items.map(\.title).filter { !$0.isEmpty }
            try assertTrue(menuTitles.contains(expectedMenuPref), "l10n(\(lang)): missing menu item '\(expectedMenuPref)'")
            try assertTrue(menuTitles.contains(expectedAutoName), "l10n(\(lang)): missing built-in preset '\(expectedAutoName)'")
            try assertTrue(PreferencesSidebarView.thermalMonitorItemTitle == expectedSidebarThermal, "l10n(\(lang)): sidebar title mismatch")
            try assertTrue(MacFanCurveL10n.string("thermal.status.monitoring") == expectedMonitoring, "l10n(\(lang)): monitoring badge mismatch")

            let groups = vm.thermal?.sensorGroups ?? []
            let cpuSubgroups = groups.first(where: { $0.category == .cpu })?.subgroups.map(\.title) ?? []
            try assertTrue(cpuSubgroups == expectedSubgroups, "l10n(\(lang)): CPU subgroup titles mismatch")

            let suiteName = "org.macfancurve.verify.l10n.\(lang).\(UUID().uuidString)"
            let defaults = try unwrap(UserDefaults(suiteName: suiteName), "l10n(\(lang)): failed to create defaults")
            defer { defaults.removePersistentDomain(forName: suiteName) }

            vm.selectedDestination = .thermalMonitor
            let controller = PreferencesWindowController(viewModel: vm, userDefaults: defaults)
            defer { controller.teardown() }
            let win = controller.ensureWindow()
            presentHeadlessWindow(win)
            let content = try unwrap(win.contentView, "l10n(\(lang)): missing contentView")
            await settleLayout(content)
            try assertThermalFramesStrictlyContained(groups: groups, in: content, cpuExpanded: true)

            let directStrings = menuTitles + [
                PreferencesSidebarView.presetsSectionTitle,
                PreferencesSidebarView.generalItemTitle, PreferencesSidebarView.thermalMonitorItemTitle,
                PresetCustomDetailView.linkedSwitchTitle(forFanCount: 2),
                PresetCustomDetailView.linkedSwitchTitle(forFanCount: 3),
                PresetCustomDetailView.linkedSwitchCaption(forFanCount: 2, isLinked: true),
                PresetCustomDetailView.linkedSwitchCaption(forFanCount: 2, isLinked: false),
                PresetCustomDetailView.linkedSwitchCaption(forFanCount: 3, isLinked: true),
                PresetCustomDetailView.linkedSwitchCaption(forFanCount: 3, isLinked: false),
                ThermalMonitorView.activeCoolingNote, ThermalMonitorView.passiveCoolingNote,
                StatusBarController.fanlessNoteMenuTitle, MacFanCurveFormat.presetSidebarSummary(.auto),
                MacFanCurveFormat.presetSidebarSummary(.fullBlast), MacFanCurveFormat.fanTopologyLabel(fanCount: 0),
                MacFanCurveFormat.fanTopologyLabel(fanCount: 2), MacFanCurveFormat.fanTelemetrySummary(vm.fans),
                MacFanCurveFormat.coreTempSummary(vm.thermal),
            ] + [vm.gpuDisplayWithCoreCount, vm.ssdDisplayWithCapacity].compactMap { $0 }
                + MenuBarDisplayMode.allCases.map(\.localizedTitle) + groups.map(\.title) + groups.flatMap { $0.sensors.map(\.name) }
            let rendered = collectAccessibilityAndTextStrings(in: content) + directStrings
            try assertTrue(!rendered.contains { $0.contains("参考") }, "l10n(\(lang)): forbidden '参考' found")
            for text in rendered {
                for prefix in keyPrefixes {
                    try assertTrue(!text.hasPrefix(prefix), "l10n(\(lang)): missing localization key leaked: '\(text)'")
                }
            }
        }

        try await verifyThermalHardwareMetadataHeaders()
        print("PASS [tooltip-and-l10n]: floating hover tooltip placement, CPU/GPU/SSD header metadata & zh-Hans/en localization parity (zero missing keys) verified")
    }

    // MARK: - Mid-Animation Stability & Anti-Overflow Containment Helpers

    private static func pollCardTransitionZeroHorizontalShift(
        vm: MacFanCurveViewModel, groups: [ThermalSensorGroup], window: NSWindow, splitView: NSSplitView,
        contentView: NSView, baselineHorizontal: [String: HorizontalMetrics],
        expectedWindowSize: NSSize, expectedSidebar: NSRect, expectedDetail: NSRect, phase: String
    ) async throws {
        var seqIndex = 0
        for step in 1...14 {
            if step % 3 == 1 {
                applySyntheticThermalDelta(vm: vm, step: step, targetCPUCelsius: rapidAuditSequence[seqIndex % rapidAuditSequence.count])
                seqIndex += 1
            }
            contentView.layoutSubtreeIfNeeded()
            try assertTrue(
                abs(window.frame.width - expectedWindowSize.width) <= 0.5 && abs(window.frame.height - expectedWindowSize.height) <= 0.5,
                "\(phase)@\(step * 20)ms: window size drifted \(expectedWindowSize) -> \(window.frame.size)"
            )
            if let sb = splitView.arrangedSubviews.first, let dt = splitView.arrangedSubviews.last {
                try assertTrue(
                    abs(sb.frame.width - expectedSidebar.width) <= 0.5 && abs(dt.frame.width - expectedDetail.width) <= 0.5,
                    "\(phase)@\(step * 20)ms: split pane drifted sb=\(sb.frame) dt=\(dt.frame)"
                )
            }
            if let detailSV = findDetailScrollView(in: splitView) {
                try assertTrue(abs(detailSV.contentView.bounds.origin.x) <= 0.5, "\(phase)@\(step * 20)ms: scrollView shifted x")
            }
            try assertZeroHorizontalShift(baseline: baselineHorizontal, in: contentView, phase: "\(phase)@\(step * 20)ms")
            try assertThermalFramesStrictlyContained(groups: groups, in: contentView, cpuExpanded: false)
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func verifySidebarToggleZeroRightSqueeze(
        controller: PreferencesWindowController, window: NSWindow, splitView: NSSplitView,
        contentView: NSView, vm: MacFanCurveViewModel, groups: [ThermalSensorGroup], phasePrefix: String
    ) async throws {
        let svc = try unwrap(controller.currentSplitViewController, "sidebar-toggle: missing NSSplitViewController")
        let expectedWinSize = window.frame.size
        let expectedContentWidth = contentView.bounds.width
        let expectedRightEdge = expectedContentWidth - PresetDetailLayout.horizontalPadding

        for action in ["collapse", "expand"] {
            svc.toggleSidebar(nil)
            for step in 1...16 {
                if step % 4 == 1 { applySyntheticThermalDelta(vm: vm, step: step + 10) }
                let phase = "\(phasePrefix)-sidebar-\(action)@\(step * 20)ms"
                try assertTrue(
                    abs(window.frame.width - expectedWinSize.width) <= 0.5 && abs(window.frame.height - expectedWinSize.height) <= 0.5,
                    "\(phase): window size shifted \(expectedWinSize) -> \(window.frame.size)"
                )
                try assertTrue(
                    abs(splitView.frame.width - expectedContentWidth) <= 0.5,
                    "\(phase): NSSplitView expanded beyond window (\(splitView.frame.width) vs \(expectedContentWidth))"
                )
                if let detail = splitView.arrangedSubviews.last {
                    try assertTrue(
                        detail.frame.maxX <= expectedContentWidth + 0.5 && detail.frame.width <= expectedContentWidth + 0.5,
                        "\(phase): detail pane squeezed/overflowed right edge: detail=\(detail.frame)"
                    )
                }
                if let detailSV = findDetailScrollView(in: splitView) {
                    try assertTrue(abs(detailSV.contentView.bounds.origin.x) <= 0.5, "\(phase): detail scrollView clipped horizontally")
                }
                for tag in ["preset.header", "thermal.group.cpu", "thermal.group.gpu"] {
                    let rect = try viewRect(tagged: tag, in: contentView)
                    try assertTrue(
                        rect.minX >= PresetDetailLayout.horizontalPadding - 1.0 && abs(rect.maxX - expectedRightEdge) <= 1.5,
                        "\(phase): '\(tag)' squeezed or shifted right edge: rect=\(rect), expectedMaxX=\(expectedRightEdge)"
                    )
                }
                if let visibleToolbar = window.toolbar?.visibleItems {
                    try assertTrue(
                        visibleToolbar.contains {
                            $0.itemIdentifier == PreferencesWindowController.toggleSidebarToolbarItemIdentifier
                                || $0.itemIdentifier == .toggleSidebar
                        }
                            && (!vm.hasFans || visibleToolbar.contains { $0.itemIdentifier == PreferencesWindowController.newPresetToolbarItemIdentifier }),
                        "\(phase): toolbar overflowed/hid items (\(visibleToolbar.map(\.itemIdentifier.rawValue)))"
                    )
                }
                try assertThermalFramesStrictlyContained(groups: groups, in: contentView, cpuExpanded: false)
                try? await Task.sleep(for: .milliseconds(20))
            }
            await settleLayout(contentView)
        }
    }

    private static func findDetailScrollView(in splitView: NSSplitView) -> NSScrollView? {
        guard let detail = splitView.arrangedSubviews.last else { return nil }
        func walk(_ view: NSView) -> NSScrollView? {
            if let sv = view as? NSScrollView { return sv }
            for sub in view.subviews {
                if let found = walk(sub) { return found }
            }
            return nil
        }
        return walk(detail)
    }

    private static func captureHorizontalMetrics(tags: [String], in root: NSView) throws -> [String: HorizontalMetrics] {
        var result: [String: HorizontalMetrics] = [:]
        for tag in tags {
            let rect = try viewRect(tagged: tag, in: root)
            result[tag] = HorizontalMetrics(minX: rect.minX, width: rect.width)
        }
        return result
    }

    private static func assertZeroHorizontalShift(baseline: [String: HorizontalMetrics], in root: NSView, phase: String) throws {
        for (tag, expected) in baseline {
            let current = try viewRect(tagged: tag, in: root)
            let dx = abs(current.minX - expected.minX)
            let dw = abs(current.width - expected.width)
            try assertTrue(dx <= 0.5 && dw <= 0.5, "horizontal-shift(\(phase)) on '\(tag)': dx=\(dx)pt, dw=\(dw)pt")
        }
    }
}
