import Foundation
import Testing
@testable import MacFanCurveCore
@testable import SMCKit

@Suite("v1.4.0 Copy Audit (A1–A8, B1A–B8A) & 8-Language Infrastructure", .serialized)
struct LocalizationV14Tests {
    @Test("A1 & A6: Curve subtitle and thermal card accessibility helpers produce clean CJK-Latin spacing")
    func cjkLatinSpacingHelpers() {
        MacFanCurveL10n.withLanguage("zh-Hans") {
            #expect(MacFanCurveL10n.curveSubtitle(for: .batteryAverage) == "根据电池温度实时调节转速")
            #expect(MacFanCurveL10n.curveSubtitle(for: .hottestCore) == "根据最高单核温度实时调节转速")
            #expect(MacFanCurveL10n.curveSubtitle(for: .ambientAverage) == "根据机身与环境温度实时调节转速")
            #expect(MacFanCurveL10n.curveSubtitle(for: .cpuAverage) == "根据 CPU 平均温度实时调节转速")
            #expect(MacFanCurveL10n.curveSubtitle(for: .gpuAverage) == "根据 GPU 平均温度实时调节转速")
            #expect(MacFanCurveL10n.curveSubtitle(for: .cpuOrGpuMax) == "根据 CPU / GPU 较高温度实时调节转速")
            #expect(MacFanCurveL10n.curveSubtitle(for: .storageAverage) == "根据 SSD 存储温度实时调节转速")
            #expect(MacFanCurveL10n.curveSubtitle(sensorName: "SSD 固态硬盘") == "根据 SSD 固态硬盘温度实时调节转速")

            #expect(MacFanCurveL10n.thermalCardToggleA11y(isExpanded: false, groupTitle: "CPU") == "展开 CPU 详细传感器")
            #expect(MacFanCurveL10n.thermalCardToggleA11y(isExpanded: true, groupTitle: "CPU") == "收起 CPU 详细传感器")
            #expect(MacFanCurveL10n.thermalCardToggleA11y(isExpanded: false, groupTitle: "SSD 存储") == "展开 SSD 存储详细传感器")
            #expect(MacFanCurveL10n.thermalCardToggleA11y(isExpanded: false, groupTitle: "电池") == "展开电池详细传感器")
        }

        MacFanCurveL10n.withLanguage("en") {
            #expect(MacFanCurveL10n.curveSubtitle(for: .cpuAverage) == "Adjusts dynamically by CPU Average temperature")
            #expect(MacFanCurveL10n.curveSubtitle(for: .batteryAverage) == "Adjusts dynamically by Battery temperature")
            #expect(MacFanCurveL10n.thermalCardToggleA11y(isExpanded: false, groupTitle: "CPU") == "Expand CPU sensors")
            #expect(MacFanCurveL10n.thermalCardToggleA11y(isExpanded: true, groupTitle: "Battery") == "Collapse Battery sensors")
        }
    }

    @Test("A2–A8 & B2B–B8A: Canonical zh-Hans and en strings apply every approved copy polish item")
    func canonicalCopyPolishAuditItems() {
        let zhExpectations: [(String, String)] = [
            ("app.unsupported_mac.message_fallback", "MacFanCurve 仅支持搭载 Apple 芯片（M 系列）的 Mac。"),
            ("menubar.preferences", "通用设置…"),
            ("format.reading", "读取中…"),
            ("format.multi_fan_target_item", "风扇 %d %d"),
            ("format.multi_fan_rpm_item", "风扇 %d %@"),
            ("preset.action.new_help", "新建自定义配置"),
            ("preset.action.save_help", "保存当前配置修改（⌘S）"),
            ("preset.unsaved.message", "“%@”的修改尚未保存，离开前是否保存？"),
            ("preset.card.curve_title", "温控曲线"),
            ("preset.delete.confirm_title", "删除“%@”？"),
            ("preset.delete.confirm_message", "删除后将从配置列表中移除。"),
            ("preset.mode.a11y_label", "调控模式"),
            ("curve.source.compact.hottest_core", "最高单核"),
            ("curve.canvas.auto_stop_zone", "系统控制区"),
            ("curve.live.auto_stop", "系统控制"),
            ("sidebar.action.toggle_help", "显示或隐藏边栏"),
            ("sidebar.section.presets", "温控策略"),
            ("thermal.override.banner", "高温保护：全速散热中"),
            ("thermal.override.restore_auto", "恢复系统控制"),
            ("sensor.tcmb", "SoC 综合传感器"),
            ("settings.behavior.login_approval_hint", "需要在“系统设置 → 通用 → 登录项与扩展”中允许 MacFanCurve"),
            ("settings.behavior.restore_auto_on_quit", "退出时恢复系统控制"),
            ("settings.reset_defaults.confirm_message", "将重置自定义配置为默认列表。"),
            ("settings.login_item.toggle_failed", "设置开机自启动失败：%@"),
            ("helper.status.not_responding", "后台服务未响应"),
            ("helper.installer.binary_missing", "未在应用包内找到后台服务组件（MacFanCurveHelper），请重新下载或重新安装 MacFanCurve.app。"),
            ("helper.installer.prompt_upgrade", "MacFanCurve 需要一次管理员授权，以更新后台风扇调速服务。"),
            ("helper.installer.prompt_install", "MacFanCurve 需要一次管理员授权，以安装后台风扇调速服务。"),
            ("helper.installer.prompt_uninstall", "MacFanCurve 需要管理员授权以卸载后台风扇调速服务，并恢复系统控制。"),
            ("helper.ipc.start_timeout", "后台服务启动超时，请稍后重试"),
            ("helper.ipc.helper_not_running", "后台服务未运行 (errno=%d)"),
            ("helper.auth.unsigned", "未签名"),
            ("error.helper_not_installed", "尚未安装后台服务，当前仅支持只读监测"),
            ("error.helper_unavailable", "无法连接后台服务：%@"),
            ("error.invalid_preset_name", "配置名称不能为空"),
            ("error.preset_not_found", "未找到对应的配置"),
            ("error.cannot_delete_builtin", "系统内置配置不可删除"),
            ("error.cannot_modify_builtin", "系统内置配置的调控模式不可修改"),
            ("error.mock_connection_refused", "无法连接后台服务：连接被拒绝"),
        ]
        for (key, expected) in zhExpectations {
            #expect(MacFanCurveL10n.string(key, language: "zh-Hans") == expected, "Mismatch for \(key) in zh-Hans")
        }

        let enExpectations: [(String, String)] = [
            ("menubar.preferences", "Settings…"),
            ("format.reading", "Reading…"),
            ("format.multi_fan_target_item", "Fan %d %d"),
            ("format.multi_fan_rpm_item", "F%d %@"),
            ("preset.delete.confirm_title", "Delete “%@”?"),
            ("curve.source.compact.hottest_core", "Peak"),
            ("curve.canvas.auto_stop_zone", "System Control"),
            ("curve.live.auto_stop", "System Control"),
            ("sidebar.section.presets", "Cooling Profiles"),
            ("thermal.override.banner", "Thermal Protection: Full Blast Active"),
            ("thermal.override.restore_auto", "Restore System Control"),
            ("sensor.tcmb", "SoC Composite"),
            ("helper.installer.binary_missing", "Background service component (MacFanCurveHelper) was not found inside the app bundle. Please re-download or reinstall MacFanCurve.app."),
            ("helper.auth.unsigned", "<unsigned>"),
        ]
        for (key, expected) in enExpectations {
            #expect(MacFanCurveL10n.string(key, language: "en") == expected, "Mismatch for \(key) in en")
        }

        // Verify A7: zero scripts/build-app.sh developer leak in binary_missing
        #expect(!MacFanCurveL10n.string("helper.installer.binary_missing", language: "zh-Hans").contains("scripts/build-app.sh"))
        #expect(!MacFanCurveL10n.string("helper.installer.binary_missing", language: "en").contains("scripts/build-app.sh"))

        // Verify A8: DefaultHelperPeerValidator uses localized helper.auth.unsigned
        let validator = DefaultHelperPeerValidator(
            expectedSigningIdentifier: MacFanCurveIdentifiers.bundleIdentifier,
            requireSigningIdentifier: true,
            consoleUIDProvider: { 501 }
        )
        let unsignedPeer = HelperPeerIdentity(uid: 501, gid: 20, pid: 777, signingIdentifier: nil)
        MacFanCurveL10n.withLanguage("zh-Hans") {
            if case .denied(let reason) = validator.validate(peer: unsignedPeer) {
                #expect(reason.contains("未签名"))
                #expect(!reason.contains("<unsigned>"))
            } else {
                Issue.record("Expected unsigned peer denial in zh-Hans")
            }
            #expect(MacFanCurveL10n.multiFanRPMItem(fanNumber: 1, formattedRPM: "2,400") == "风扇 1 2,400")
            #expect(FanTargetSpec.perFan([0: 1400, 1: 2100, 2: 2800]).summaryText == "风扇 1 1400 / 风扇 2 2100 / 风扇 3 2800 RPM")
        }
        MacFanCurveL10n.withLanguage("en") {
            if case .denied(let reason) = validator.validate(peer: unsignedPeer) {
                #expect(reason.contains("<unsigned>"))
            } else {
                Issue.record("Expected unsigned peer denial in en")
            }
            #expect(MacFanCurveL10n.multiFanRPMItem(fanNumber: 1, formattedRPM: "2,400") == "F1 2,400")
            #expect(FanTargetSpec.perFan([0: 1400, 1: 2100, 2: 2800]).summaryText == "Fan 1 1400 / Fan 2 2100 / Fan 3 2800 RPM")
        }
    }

    @Test("B1A: Structured CPU core topology parses perflevels/labels and localizes dynamically")
    func structuredCPUCoreTopologyLocalization() throws {
        let fromPerf = AppleSiliconChipInfo.parseCoreCounts(perfLevels: [("Performance", 5), ("Efficiency", 6)])
        #expect(fromPerf.total == 11 && fromPerf.performance == 5 && fromPerf.efficiency == 6)

        let fromLabel = AppleSiliconChipInfo.parseCoreCounts(fromTopologyLabel: "16P + 8E")
        #expect(fromLabel.total == 24 && fromLabel.performance == 16 && fromLabel.efficiency == 8)

        let singleTier = AppleSiliconChipInfo.parseCoreCounts(fromTopologyLabel: "8P")
        #expect(singleTier.total == 8 && singleTier.performance == 8 && singleTier.efficiency == nil)

        // All 5 representative mock profiles carry exact structured core counts
        let profiles: [(HardwareProfile, Int, Int, Int)] = [
            (.mac15_6Default, 5, 6, 11),
            (.macBookAirM3Fanless, 4, 4, 8),
            (.macMiniM4SingleFan, 4, 6, 10),
            (.macStudioM2MaxDualFan, 8, 4, 12),
            (.macProM2UltraTripleFan, 16, 8, 24),
        ]
        for (profile, p, e, total) in profiles {
            #expect(profile.cpuPerformanceCoreCount == p)
            #expect(profile.cpuEfficiencyCoreCount == e)
            #expect(profile.cpuTotalCoreCount == total)
        }

        // Dynamic localization in zh-Hans and en
        MacFanCurveL10n.withLanguage("zh-Hans") {
            #expect(MacFanCurveL10n.cpuCoreTopologyLabel(profile: .mac15_6Default) == "11 核（5 性能 + 6 能效）")
            #expect(MacFanCurveL10n.cpuCoreTopologyLabel(total: 10, performance: nil, efficiency: nil) == "10 核")
            #expect(MacFanCurveL10n.cpuCoreTopologyLabel(total: nil, performance: nil, efficiency: nil, fallbackLabel: "4P + 4E") == "8 核（4 性能 + 4 能效）")
        }
        MacFanCurveL10n.withLanguage("en") {
            #expect(MacFanCurveL10n.cpuCoreTopologyLabel(profile: .mac15_6Default) == "11-Core (5P + 6E)")
            #expect(MacFanCurveL10n.cpuCoreTopologyLabel(total: 10, performance: nil, efficiency: nil) == "10-Core")
            #expect(MacFanCurveL10n.cpuCoreTopologyLabel(total: nil, performance: nil, efficiency: nil, fallbackLabel: "4P + 4E") == "8-Core (4P + 4E)")
        }

        // Legacy HardwareProfile JSON with cpuCoreTopologyLabel upgrades seamlessly on decode
        let legacyWithLabel = #"{"modelIdentifier":"Mac15,6","chipDisplayName":"M3 Pro","cpuCoreTopologyLabel":"5P + 6E","fanRanges":[]}"#
        let decodedWithLabel = try JSONDecoder().decode(HardwareProfile.self, from: Data(legacyWithLabel.utf8))
        #expect(decodedWithLabel.cpuPerformanceCoreCount == 5)
        #expect(decodedWithLabel.cpuEfficiencyCoreCount == 6)
        #expect(decodedWithLabel.cpuTotalCoreCount == 11)
    }

    @Test("SMCKit sensors, unsupported chip messages, errors, and CPU subgroup stripping work across all 8 languages")
    func smcKitEightLanguagesCoverage() {
        let pairs: [(key: String, kind: SMCTemperatureReading.Kind)] = [
            ("TCMb", .soc), ("Tp04", .cpu), ("Te04", .cpu), ("Tg00", .gpu),
            ("TB0T", .battery), ("TH0a", .storage), ("TH0x", .storage),
            ("TW0P", .ambient), ("TPSP", .ambient), ("Ts0P", .ambient), ("TaLP", .ambient),
        ]

        let expectedTCMb: [String: String] = [
            "en": "SoC Composite",
            "zh-Hans": "SoC 综合传感器",
            "zh-Hant": "SoC 綜合感測器",
            "ja": "SoC 複合センサー",
            "ko": "SoC 통합 센서",
            "de": "SoC-Gesamtsensor",
            "fr": "Capteur SoC composite",
            "es": "Sensor compuesto del SoC",
        ]
        let expectedStrippedSensor: [String: String] = [
            "en": "Sensor 1",
            "zh-Hans": "传感器 1",
            "zh-Hant": "感測器 1",
            "ja": "センサー 1",
            "ko": "센서 1",
            "de": "Sensor 1",
            "fr": "Capteur 1",
            "es": "Sensor 1",
        ]

        for lang in SMCLocalization.supportedLanguages {
            MacFanCurveL10n.withLanguage(lang) {
                #expect(SMCLocalization.resolveLanguage() == lang)
                let specs = Dictionary(uniqueKeysWithValues: AppleSiliconThermalSensors.buildNamedSpecs(from: pairs).map { ($0.key, $0.name) })
                #expect(specs["TCMb"] == expectedTCMb[lang], "TCMb mismatch for \(lang)")
                #expect(specs["Tp04"]?.isEmpty == false)
                #expect(specs["Te04"]?.isEmpty == false)

                let readings = [
                    ThermalSensorReading(id: "Tp04", name: specs["Tp04"] ?? "", category: .cpu, celsius: 45.0),
                    ThermalSensorReading(id: "Te04", name: specs["Te04"] ?? "", category: .cpu, celsius: 40.0),
                ]
                let cpuGroup = ThermalSnapshot.from(sensors: readings).sensorGroups.first
                #expect(cpuGroup?.subgroups.count == 2, "Expected P/E subgroups in \(lang)")
                #expect(cpuGroup?.subgroups[0].sensors.first?.name == expectedStrippedSensor[lang], "P-core strip mismatch in \(lang)")
                #expect(cpuGroup?.subgroups[1].sensors.first?.name == expectedStrippedSensor[lang], "E-core strip mismatch in \(lang)")

                let unknownChip = AppleSiliconChipInfo.parse(
                    brandString: "Custom ARMv9 CPU",
                    modelIdentifier: "Unknown1,1",
                    isArm64Architecture: true,
                    hasArm64Hardware: true
                )
                #expect(unknownChip.isSupportedAppleSilicon == false)
                #expect(unknownChip.unsupportedReason?.contains("Custom ARMv9 CPU") == true)
                if lang == "zh-Hans" {
                    #expect(unknownChip.unsupportedReason?.contains("Apple 芯片（M 系列）") == true)
                }

                #expect(!SMCLocalization.unsupportedAppleSiliconFallback().isEmpty)
                #expect(SMCError.serviceNotFound.errorDescription?.isEmpty == false)
                #expect(SMCError.keyNotFound("F0Ac").errorDescription?.contains("F0Ac") == true)
            }
        }
    }

    @Test("v1.2.5–v1.4.0 sidebar, settings, mode, and curve auto-stop keys localize cleanly in zh-Hans and en")
    func v125Through140LocalizationKeysParity() throws {
        let zhTable = try #require(MacFanCurveL10n.rawStringsTable(forLanguage: "zh-Hans"))
        let enTable = try #require(MacFanCurveL10n.rawStringsTable(forLanguage: "en"))
        #expect(zhTable.count == enTable.count)
        #expect(Set(zhTable.keys) == Set(enTable.keys))
        #expect(zhTable["sidebar.section.general"] == nil && enTable["sidebar.section.general"] == nil)
        #expect(zhTable["sidebar.telemetry.monitor_help"] == nil && enTable["sidebar.telemetry.monitor_help"] == nil)

        let pairs: [(key: String, zh: String, en: String)] = [
            ("preset.auto.name", "系统控制", "System Control"),
            ("preset.auto.summary", "系统控制", "System Controlled"),
            ("sidebar.section.presets", "温控策略", "Cooling Profiles"),
            ("sidebar.item.thermal_monitor", "温度监测", "Thermal Monitor"),
            ("sidebar.item.settings", "通用设置", "General"),
            ("menubar.preferences", "通用设置…", "Settings…"),
            ("settings.section.display_language", "显示与语言", "Display & Language"),
            ("settings.section.startup", "启动", "Startup"),
            ("settings.section.safety", "温控安全", "Thermal Safety"),
            ("settings.section.device", "设备", "Device"),
            ("settings.menubar.display", "菜单栏样式", "Menu Bar Style"),
            ("settings.language.display", "显示语言", "Display Language"),
            ("settings.behavior.launch_at_login", "开机自启动", "Launch at Login"),
            ("settings.behavior.hide_window_on_login", "开机自启静默打开", "Launch Silently at Login"),
            ("settings.behavior.hide_window_on_login_caption", "开机自启时仅在菜单栏静默启动服务，不会打开应用窗口", "Start silently in the menu bar at login without opening the window"),
            ("settings.behavior.restore_auto_on_quit", "退出时恢复系统控制", "Restore System Control on Quit"),
            ("settings.device.chip", "芯片信息", "Chip Info"),
            ("settings.device.reset_defaults_button", "恢复默认配置", "Reset Default Profiles"),
            ("preset.mode.label", "调控模式", "Control Mode"),
            ("curve.auto_stop.toggle_title", "低于起始节点温度时，交回系统控制", "Hand off to system below start temperature"),
            ("curve.auto_stop.caption_disabled", "关闭时将保持起始节点设定的转速运行", "When off, fans hold the start point's target RPM"),
            ("preset.linked_switch.caption_dual_linked", "左右风扇保持相同目标转速", "Both fans follow the same target RPM"),
            ("preset.linked_switch.caption_dual_independent", "可分别设置左右风扇的目标转速", "Set target RPM independently for each fan"),
            ("preset.linked_switch.caption_multi_independent", "可分别设置各个风扇的目标转速", "Set target RPM independently for each fan"),
        ]
        for pair in pairs {
            #expect(MacFanCurveL10n.string(pair.key, language: "zh-Hans") == pair.zh)
            #expect(MacFanCurveL10n.string(pair.key, language: "en") == pair.en)
        }
        MacFanCurveL10n.withLanguage("zh-Hans") {
            #expect(MacFanCurveL10n.format("preset.linked_switch.caption_multi_linked_format", 3) == "全部 3 个风扇保持相同目标转速")
            #expect(MacFanCurveL10n.format("curve.auto_stop.caption_format", 45, 49) == "低于 45°C 时交回系统控制，温度回升至 49°C 时恢复温控曲线")
            #expect(MacFanCurveL10n.presetApplyingWaitingHandoff == "等待系统释放控制权…")
        }
        MacFanCurveL10n.withLanguage("en") {
            #expect(MacFanCurveL10n.format("preset.linked_switch.caption_multi_linked_format", 3) == "All 3 fans follow the same target RPM")
            #expect(MacFanCurveL10n.format("curve.auto_stop.caption_format", 45, 49) == "Hands control back to macOS below 45°C and resumes the thermal curve at 49°C.")
            #expect(MacFanCurveL10n.presetApplyingWaitingHandoff == "Waiting for system handoff…")
        }
    }
}
