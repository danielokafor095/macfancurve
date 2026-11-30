import AppKit
import MacFanCurveCore
import SwiftUI

extension MenuAndWindowVerifier {
    private static let l10nKeyPrefixes = [
        "app.", "menubar.", "format.", "fan.", "preset.", "curve.",
        "sidebar.", "thermal.", "sensor.", "settings.", "helper.", "error.", "conflict.",
    ]

    /// Verifies live switching across all 8 supported languages (`zh-Hans`, `zh-Hant`, `en`, `ja`,
    /// `ko`, `de`, `fr`, `es`) on Sidebar, General Settings, Thermal Monitor CPU/GPU headers,
    /// Curve Editor (including A1 CJK-Latin subtitle spacing & auto-stop zone), and Status Bar NSMenu,
    /// enforcing non-empty localized titles, zero leaked keys, and zero overlap/clipping at 780×560.
    static func verifyAllEightLanguagesLiveSwitching(
        vm: MacFanCurveViewModel,
        window: NSWindow,
        contentView: NSView,
        statusBar: StatusBarController
    ) async throws {
        let explicitLanguages: [AppLanguagePreference] = AppLanguagePreference.allCases.filter { $0 != .system }
        try assertTrue(
            explicitLanguages.count == 8,
            "v14-l10n: expected 8 explicit languages in AppLanguagePreference.allCases, got \(explicitLanguages.count)"
        )

        let tripleSampleFans: [FanInfo] = (0..<3).map { idx in
            FanInfo(
                index: idx,
                name: nil,
                rawLabel: "F\(idx)",
                actualRPM: 1450 + idx * 350,
                minRPM: 1000,
                maxRPM: 6000,
                targetRPM: 1450 + idx * 350,
                mode: .manual,
                fanCount: 3
            )
        }

        for preference in explicitLanguages {
            let lang = try unwrap(preference.overrideLanguageCode, "v14-l10n: missing overrideLanguageCode for \(preference)")
            vm.selectedDestination = .general
            vm.setLanguagePreference(preference)
            try? await Task.sleep(for: .milliseconds(90))
            await settleLayout(contentView)

            // 1. Localization tables & runtime synchronization.
            try assertTrue(
                MacFanCurveL10n.overrideLanguage == lang
                    && MacFanCurveL10n.smcOverrideLanguage == lang
                    && MacFanCurveL10n.currentLanguage == lang
                    && MacFanCurveL10n.rawStringsTable(forLanguage: lang) != nil,
                "v14-l10n(\(lang)): bundle or override mismatch (l10n=\(String(describing: MacFanCurveL10n.overrideLanguage)), smc=\(String(describing: MacFanCurveL10n.smcOverrideLanguage)))"
            )
            try assertTrue(
                !(window.firstResponder is NSText) && !(window.firstResponder is NSControl),
                "v14-l10n(\(lang)): switching language stole focus (\(String(describing: window.firstResponder)))"
            )

            let followSystemTitle = MacFanCurveL10n.string("settings.language.follow_system")
            let thermalSidebarTitle = MacFanCurveL10n.string("sidebar.item.thermal_monitor")
            let autoPresetTitle = MacFanCurveL10n.string("preset.auto.name")
            if lang != "en" {
                try assertTrue(
                    followSystemTitle != "Follow System"
                        && thermalSidebarTitle != "Thermal Monitor"
                        && autoPresetTitle != "System Control",
                    "v14-l10n(\(lang)): expected localized non-English strings (follow='\(followSystemTitle)', thermal='\(thermalSidebarTitle)', auto='\(autoPresetTitle)')"
                )
            }

            // 2. Display Language NSPopUpButton exposes all 9 options (localized Follow System + 8 native autonyms).
            let expectedLanguageTitles = [followSystemTitle] + expectedNativeLanguageAutonyms
            let popUps = findPopUpButtons(in: contentView)
            let popUpMenuPairs = popUps.map { (button: $0, titles: popUpMenuTitles($0)) }
            try assertTrue(
                popUpMenuPairs.contains { $0.titles == expectedLanguageTitles && $0.button.title == preference.localizedTitle },
                "v14-l10n(\(lang)): Display Language picker expected 9 options \(expectedLanguageTitles) with resting '\(preference.localizedTitle)'; got \(popUpMenuPairs.map { ($0.button.title, $0.titles) })"
            )

            // 3. General Settings & Sidebar non-empty localized probes + zero overlap/clipping at 780×560.
            let generalAndSidebarTags = [
                "sidebar.section.presets",
                "sidebar.item.thermalMonitor",
                "sidebar.item.general",
                "\(PreferencesSidebarView.presetRowTagPrefix)\(FanPreset.autoPresetID.uuidString)",
                "\(PreferencesSidebarView.presetRowTagPrefix)\(FanPreset.lightSeedPresetID.uuidString)",
                "\(PreferencesSidebarView.presetRowTagPrefix)\(FanPreset.balancedSeedPresetID.uuidString)",
                "\(PreferencesSidebarView.presetRowTagPrefix)\(FanPreset.performanceSeedPresetID.uuidString)",
                "\(PreferencesSidebarView.presetRowTagPrefix)\(FanPreset.fullBlastPresetID.uuidString)",
                "settings.title",
                "settings.section.display_language",
                "settings.menuBarDisplayPicker",
                "settings.languagePicker",
                "settings.section.startup",
                "settings.launchAtLoginToggle",
                "settings.restoreAutoOnQuitToggle",
                "settings.resetDefaultsButton",
                "settings.versionFooter",
            ]
            for tag in generalAndSidebarTags {
                let text = try renderedTagText(tag, in: contentView)
                try assertCleanLocalizedText(text, context: "v14-l10n(\(lang))/\(tag)")
            }

            let bounds = contentView.bounds.insetBy(dx: -2, dy: -2)
            let sidebarRect = try viewRect(tagged: "sidebar.root", in: contentView).insetBy(dx: -2, dy: -2)
            let thermalRowRect = try viewRect(tagged: "sidebar.item.thermalMonitor", in: contentView)
            let generalRowRect = try viewRect(tagged: "sidebar.item.general", in: contentView)
            try assertTrue(
                sidebarRect.contains(thermalRowRect)
                    && sidebarRect.contains(generalRowRect)
                    && !thermalRowRect.intersects(generalRowRect),
                "v14-l10n(\(lang)): sidebar footer rows clipped or overlapped (sidebar=\(sidebarRect), thermal=\(thermalRowRect), general=\(generalRowRect))"
            )

            let safetyCardRect = try viewRect(tagged: "settings.card.safety", in: contentView)
            let resetButtonRect = try viewRect(tagged: "settings.resetDefaultsButton", in: contentView)
            let versionFooterRect = try viewRect(tagged: "settings.versionFooter", in: contentView)
            let langRowRect = try viewRect(tagged: "settings.languagePicker", in: contentView).insetBy(dx: -2, dy: -2)
            let langControlRect = try viewRect(tagged: "settings.languagePicker.control", in: contentView)
            try assertTrue(
                bounds.contains(safetyCardRect)
                    && bounds.contains(resetButtonRect)
                    && bounds.contains(versionFooterRect)
                    && !safetyCardRect.intersects(resetButtonRect)
                    && langRowRect.contains(langControlRect),
                "v14-l10n(\(lang)): General Settings layout clipped or overlapped at 780×560"
            )

            // 4. Thermal Monitor: CPU/GPU/SSD headers localized, zero overlap, strictly contained.
            vm.selectedDestination = .thermalMonitor
            await settleLayout(contentView)

            let expectedCPUTopology = MacFanCurveFormat.chipNameWithCoreTopology(profile: vm.hardwareProfile)
            let expectedGPUDetail = try unwrap(MacFanCurveFormat.gpuHeaderDetail(profile: vm.hardwareProfile), "v14-l10n(\(lang)): missing GPU detail")
            let thermalChecks: [(tag: String, expectedExact: String?)] = [
                ("thermal.title", MacFanCurveL10n.string("thermal.title")),
                ("thermal.status", MacFanCurveL10n.string("thermal.status.monitoring")),
                ("thermal.chipTopology", expectedCPUTopology),
                ("thermal.gpuInfo", expectedGPUDetail),
                ("thermal.subgroup.performance", MacFanCurveL10n.string("thermal.subgroup.performance")),
                ("thermal.subgroup.efficiency", MacFanCurveL10n.string("thermal.subgroup.efficiency")),
            ]
            for check in thermalChecks {
                let actual = try renderedTagText(check.tag, in: contentView)
                try assertCleanLocalizedText(actual, context: "v14-l10n(\(lang))/\(check.tag)")
                if let expected = check.expectedExact {
                    try assertTrue(
                        actual == expected,
                        "v14-l10n(\(lang)): '\(check.tag)' expected '\(expected)', got '\(actual)'"
                    )
                }
            }
            for (categoryKey, detailTag) in [("cpu", "thermal.chipTopology"), ("gpu", "thermal.gpuInfo"), ("storage", "thermal.ssdInfo")] {
                let cardRect = try viewRect(tagged: "thermal.group.\(categoryKey)", in: contentView).insetBy(dx: -1, dy: -1)
                let titleRect = try viewRect(tagged: "thermal.headerTitle.\(categoryKey)", in: contentView)
                let detailRect = try viewRect(tagged: detailTag, in: contentView)
                try assertTrue(
                    cardRect.contains(titleRect)
                        && cardRect.contains(detailRect)
                        && !titleRect.intersects(detailRect)
                        && titleRect.maxX <= detailRect.minX - 4.0
                        && detailRect.height <= 22.0,
                    "v14-l10n(\(lang)): Thermal '\(categoryKey)' header overlapped or wrapped (title=\(titleRect), detail=\(detailRect))"
                )
            }
            try assertThermalFramesStrictlyContained(
                groups: vm.thermal?.sensorGroups ?? [],
                in: contentView,
                cpuExpanded: true
            )
            let toggleA11yCPU = MacFanCurveL10n.thermalCardToggleA11y(isExpanded: true, groupTitle: SensorCategory.cpu.groupTitle)
            try assertCleanLocalizedText(toggleA11yCPU, context: "v14-l10n(\(lang))/thermalCardToggleA11y")

            // 5. Curve Editor (Silent preset with auto-stop ON): subtitle, mode, auto-stop zone & containment.
            vm.selectedDestination = .preset(FanPreset.lightSeedPresetID)
            await settleLayout(contentView)

            let expectedSubtitle = MacFanCurveL10n.curveSubtitle(for: .cpuAverage)
            let expectedAutoStopZone = MacFanCurveL10n.string("curve.canvas.auto_stop_zone")
            let curveChecks: [(tag: String, expectedExact: String?)] = [
                ("preset.header.title", MacFanCurveL10n.string("preset.starter.light")),
                ("preset.header.subtitle", expectedSubtitle),
                ("preset.modeLabel", MacFanCurveL10n.string("preset.mode.label")),
                ("curve.autoStopTitle", MacFanCurveL10n.string("curve.auto_stop.toggle_title")),
                ("curve.autoStopCaption", nil),
                ("curve.autoStopZone", expectedAutoStopZone),
                ("curve.liveBadge", nil),
            ]
            for check in curveChecks {
                let actual = try renderedTagText(check.tag, in: contentView)
                try assertCleanLocalizedText(actual, context: "v14-l10n(\(lang))/\(check.tag)")
                if let expected = check.expectedExact {
                    try assertTrue(
                        actual == expected,
                        "v14-l10n(\(lang)): '\(check.tag)' expected '\(expected)', got '\(actual)'"
                    )
                }
            }

            let presetCardRect = try viewRect(tagged: "preset.card", in: contentView).insetBy(dx: -2, dy: -2)
            let canvasRect = try viewRect(tagged: "curve.canvas", in: contentView).insetBy(dx: -2, dy: -2)
            let autoStopZoneRect = try viewRect(tagged: "curve.autoStopZone", in: contentView)
            let sensorPickerRect = try viewRect(tagged: "curve.sensorPicker", in: contentView)
            let liveBadgeRect = try viewRect(tagged: "curve.liveBadge", in: contentView)
            try assertTrue(
                presetCardRect.contains(sensorPickerRect)
                    && presetCardRect.contains(liveBadgeRect)
                    && canvasRect.contains(autoStopZoneRect)
                    && !sensorPickerRect.intersects(liveBadgeRect)
                    && sensorPickerRect.maxX <= liveBadgeRect.minX + 1.0,
                "v14-l10n(\(lang)): Curve Editor controls overlapped or clipped (sensor=\(sensorPickerRect), live=\(liveBadgeRect), zone=\(autoStopZoneRect), canvas=\(canvasRect))"
            )

            // 6. StatusBar NSMenu + multi-fan RPM summary + zh-Hans/en A1/A6/B6 exact checks.
            let menu = NSMenu()
            statusBar.menuNeedsUpdate(menu)
            let menuTitles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
            for title in menuTitles {
                try assertCleanLocalizedText(title, context: "v14-l10n(\(lang))/statusMenu")
            }
            try assertTrue(
                menuTitles.contains(MacFanCurveL10n.string("menubar.preferences"))
                    && menuTitles.contains(MacFanCurveL10n.string("menubar.quit")),
                "v14-l10n(\(lang)): StatusBar menu missing preferences/quit items: \(menuTitles)"
            )
            let tripleSummary = MacFanCurveFormat.fanTelemetrySummary(tripleSampleFans)
            try assertCleanLocalizedText(tripleSummary, context: "v14-l10n(\(lang))/tripleFanSummary")
            try assertTrue(tripleSummary.hasSuffix(" RPM"), "v14-l10n(\(lang)): invalid 3-fan summary '\(tripleSummary)'")

            if lang == "zh-Hans" {
                try assertTrue(
                    expectedSubtitle == "根据 CPU 平均温度实时调节转速"
                        && MacFanCurveL10n.curveSubtitle(for: .batteryAverage) == "根据电池温度实时调节转速"
                        && expectedAutoStopZone == "系统控制区"
                        && MacFanCurveL10n.string("curve.live.auto_stop") == "系统控制"
                        && toggleA11yCPU == "收起 CPU 详细传感器"
                        && MacFanCurveL10n.thermalCardToggleA11y(isExpanded: false, groupTitle: "电池") == "展开电池详细传感器",
                    "v14-l10n(zh-Hans): A1/A6/B6 copy invariants mismatch"
                )
            } else if lang == "en" {
                try assertTrue(
                    expectedAutoStopZone == "System Control"
                        && MacFanCurveL10n.string("curve.live.auto_stop") == "System Control"
                        && MacFanCurveL10n.string("menubar.preferences") == "Settings…",
                    "v14-l10n(en): B2/B6 copy invariants mismatch"
                )
            }
        }

        print("PASS [v14-8lang-ui]: all 8 languages (zh-Hans/zh-Hant/en/ja/ko/de/fr/es) live-switched across Sidebar, General, Thermal CPU/GPU headers, Curve Editor & StatusBar menu with zero overlap/clipping")
    }

    private static func assertCleanLocalizedText(_ text: String, context: String) throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        try assertTrue(!trimmed.isEmpty, "\(context): rendered empty localized text")
        for prefix in l10nKeyPrefixes {
            try assertTrue(!trimmed.hasPrefix(prefix), "\(context): leaked localization key '\(trimmed)'")
        }
    }
}
