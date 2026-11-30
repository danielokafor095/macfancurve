import Foundation
import Testing
@testable import MacFanCurveCore
@testable import SMCKit

@Suite("Multi-Language Localization (8 Languages)", .serialized)
struct LocalizationTests {
    @Test("All 8 supported Localizable.strings tables have 100% key parity, non-empty values, and matching format specifiers")
    func stringsTablesParityAndFormatSpecifiers() throws {
        let enTable = try #require(MacFanCurveL10n.rawStringsTable(forLanguage: "en"))
        #expect(enTable.count >= 340)
        #expect(MacFanCurveL10n.supportedLanguages == ["en", "zh-Hans", "zh-Hant", "ja", "ko", "de", "fr", "es"])

        let enKeys = Set(enTable.keys)
        for lang in MacFanCurveL10n.supportedLanguages {
            let table = try #require(
                MacFanCurveL10n.rawStringsTable(forLanguage: lang),
                "Missing Localizable.strings for supported language \(lang)"
            )
            #expect(Set(table.keys) == enKeys, "Key set mismatch between en and \(lang)")

            for key in enTable.keys.sorted() {
                let value = try #require(table[key])
                let enVal = try #require(enTable[key])

                #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty \(lang) value for \(key)")
                #expect(MacFanCurveL10n.string(key, language: lang) == value)
                #expect(MacFanCurveL10n.string(key, language: lang) != key)

                let langSpecs = Self.extractFormatSpecifiers(from: value)
                let enSpecs = Self.extractFormatSpecifiers(from: enVal)
                #expect(
                    langSpecs == enSpecs,
                    "Format specifiers mismatch for \(key) in \(lang): \(langSpecs) vs en=\(enSpecs)"
                )
            }
        }
    }

    @Test("System language resolution maps all 8 supported languages accurately and falls back unsupported locales to en")
    func systemLanguageResolution() {
        #expect(MacFanCurveL10n.resolveSystemLanguage(preferredLanguages: ["zh-Hans-CN"]) == "zh-Hans")
        #expect(MacFanCurveL10n.resolveSystemLanguage(preferredLanguages: ["zh-CN"]) == "zh-Hans")
        #expect(MacFanCurveL10n.resolveSystemLanguage(preferredLanguages: ["zh-SG"]) == "zh-Hans")
        #expect(MacFanCurveL10n.resolveSystemLanguage(preferredLanguages: ["zh-Hans-US", "en-US"]) == "zh-Hans")

        #expect(MacFanCurveL10n.resolveSystemLanguage(preferredLanguages: ["zh-Hant-TW"]) == "zh-Hant")
        #expect(MacFanCurveL10n.resolveSystemLanguage(preferredLanguages: ["zh-TW"]) == "zh-Hant")
        #expect(MacFanCurveL10n.resolveSystemLanguage(preferredLanguages: ["zh-HK"]) == "zh-Hant")
        #expect(MacFanCurveL10n.resolveSystemLanguage(preferredLanguages: ["zh-MO"]) == "zh-Hant")

        #expect(MacFanCurveL10n.resolveSystemLanguage(preferredLanguages: ["en-US"]) == "en")
        #expect(MacFanCurveL10n.resolveSystemLanguage(preferredLanguages: ["en-GB"]) == "en")
        #expect(MacFanCurveL10n.resolveSystemLanguage(preferredLanguages: ["ja-JP"]) == "ja")
        #expect(MacFanCurveL10n.resolveSystemLanguage(preferredLanguages: ["ko-KR"]) == "ko")
        #expect(MacFanCurveL10n.resolveSystemLanguage(preferredLanguages: ["de-DE"]) == "de")
        #expect(MacFanCurveL10n.resolveSystemLanguage(preferredLanguages: ["fr-FR"]) == "fr")
        #expect(MacFanCurveL10n.resolveSystemLanguage(preferredLanguages: ["es-ES"]) == "es")
        #expect(MacFanCurveL10n.resolveSystemLanguage(preferredLanguages: ["es-419"]) == "es")
        #expect(MacFanCurveL10n.resolveSystemLanguage(preferredLanguages: ["pt-BR"]) == "en")
        #expect(MacFanCurveL10n.resolveSystemLanguage(preferredLanguages: ["it-IT"]) == "en")
        #expect(MacFanCurveL10n.resolveSystemLanguage(preferredLanguages: []) == "en")

        #expect(SMCLocalization.resolveSystemLanguage(preferredLanguages: ["zh-Hans-CN"]) == "zh-Hans")
        #expect(SMCLocalization.resolveSystemLanguage(preferredLanguages: ["zh-TW"]) == "zh-Hant")
        #expect(SMCLocalization.resolveSystemLanguage(preferredLanguages: ["ja-JP"]) == "ja")
        #expect(SMCLocalization.resolveSystemLanguage(preferredLanguages: ["ko-KR"]) == "ko")
        #expect(SMCLocalization.resolveSystemLanguage(preferredLanguages: ["de-DE"]) == "de")
        #expect(SMCLocalization.resolveSystemLanguage(preferredLanguages: ["fr-FR"]) == "fr")
        #expect(SMCLocalization.resolveSystemLanguage(preferredLanguages: ["es-MX"]) == "es")
        #expect(SMCLocalization.resolveSystemLanguage(preferredLanguages: ["en-US"]) == "en")
        #expect(SMCLocalization.resolveSystemLanguage(preferredLanguages: ["ru-RU"]) == "en")
    }

    @Test("overrideLanguage synchronizes MacFanCurveL10n and SMCLocalization cleanly")
    func overrideLanguageSynchronizesSMCKit() {
        let previous = MacFanCurveL10n.overrideLanguage
        defer { MacFanCurveL10n.overrideLanguage = previous }

        MacFanCurveL10n.overrideLanguage = "zh-Hans"
        #expect(MacFanCurveL10n.currentLanguage == "zh-Hans")
        #expect(MacFanCurveL10n.isChinese == true)
        #expect(SMCLocalization.overrideLanguage == "zh-Hans")
        #expect(SMCLocalization.isChinese == true)

        MacFanCurveL10n.overrideLanguage = "en"
        #expect(MacFanCurveL10n.currentLanguage == "en")
        #expect(MacFanCurveL10n.isChinese == false)
        #expect(SMCLocalization.overrideLanguage == "en")
        #expect(SMCLocalization.isChinese == false)

        MacFanCurveL10n.overrideLanguage = nil
        #expect(SMCLocalization.overrideLanguage == nil)
    }

    @Test("Built-in presets localize dynamically by UUID even when loaded from existing presets.json")
    func builtInPresetsDynamicLocalizationAndStarterSeeding() throws {
        // Simulate an existing presets.json saved under Chinese, then read under English.
        let legacyAuto = FanPreset(
            id: FanPreset.autoPresetID,
            name: "系统自动",
            icon: "a.circle",
            mode: .auto,
            isBuiltIn: true
        )
        let legacyFull = FanPreset(
            id: FanPreset.fullBlastPresetID,
            name: "全速散热",
            icon: "bolt.fill",
            mode: .fullBlast,
            isBuiltIn: true
        )
        let userCustom = FanPreset(
            name: "Quiet Night",
            icon: "moon.stars",
            mode: .custom(.linked(rpm: 2800)),
            isBuiltIn: false
        )

        MacFanCurveL10n.withLanguage("en") {
            #expect(legacyAuto.localizedDisplayName == "System Control")
            #expect(legacyFull.localizedDisplayName == "Full Blast")
            #expect(userCustom.localizedDisplayName == "Quiet Night")
            #expect(FanPresetMode.auto.summaryText == "System Controlled")
            #expect(FanPresetMode.fullBlast.summaryText == "Max Speed")

            let enSeeded = FanPreset.defaultSeededPresets(for: .mac15_6Default)
            #expect(enSeeded.map(\.name) == ["System Control", "Silent", "Balanced", "Performance", "Full Blast"])
        }

        MacFanCurveL10n.withLanguage("zh-Hans") {
            #expect(legacyAuto.localizedDisplayName == "系统控制")
            #expect(legacyFull.localizedDisplayName == "全速散热")
            #expect(userCustom.localizedDisplayName == "Quiet Night")
            #expect(FanPresetMode.auto.summaryText == "系统控制")
            #expect(FanPresetMode.fullBlast.summaryText == "最高转速")

            let zhSeeded = FanPreset.defaultSeededPresets(for: .mac15_6Default)
            #expect(zhSeeded.map(\.name) == ["系统控制", "静音", "均衡", "性能", "全速散热"])
        }

        // Duplicate preset naming respects active language
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macfancurve-l10n-dup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        try MacFanCurveL10n.withLanguage("en") {
            let store = PresetStore(directoryURL: dir, hardwareProfile: .mac15_6Default)
            let dup = try store.duplicatePreset(id: FanPreset.autoPresetID)
            #expect(dup.name == "System Control Copy")
        }
        try MacFanCurveL10n.withLanguage("zh-Hans") {
            let store = PresetStore(directoryURL: dir, hardwareProfile: .mac15_6Default)
            let dup = try store.duplicatePreset(id: FanPreset.autoPresetID)
            #expect(dup.name == "系统控制 副本")
        }
    }

    @Test("Fan modes, fan names, display modes, helper statuses, and errors localize in zh-Hans and en")
    func fanModelsModesAndErrorsLocalization() {
        MacFanCurveL10n.withLanguage("zh-Hans") {
            #expect(FanControlMode.auto.localizedTitle == "系统控制")
            #expect(FanControlMode.manual.localizedTitle == "手动控制")
            #expect(FanInfo.localizedFanName(index: 0, rawLabel: "Main", fanCount: 1) == "内置风扇")
            #expect(FanInfo.localizedFanName(index: 0, rawLabel: "Left side", fanCount: 2) == "左侧风扇")
            #expect(FanInfo.localizedFanName(index: 1, rawLabel: "Right side", fanCount: 2) == "右侧风扇")
            #expect(FanInfo.localizedFanName(index: 2, rawLabel: "Fan 3", fanCount: 3) == "风扇 3")
            #expect(MenuBarDisplayMode.allCases.map(\.localizedTitle) == ["仅图标", "风扇转速", "核心温度", "转速与温度"])
            #expect(HelperConnectionStatus.connected(version: "1.1.0").localizedShortStatus == "已连接")
            #expect(FanControlError.noFansAvailable.errorDescription == "当前设备未配备内置风扇，仅支持温度监测")
            #expect(FanTargetSpec.perFan([0: 2600, 1: 2800]).summaryText == "左 2600 / 右 2800 RPM")
            #expect(MacFanCurveL10n.format("settings.footer.version_with_build", "1.1.10", "12") == "MacFanCurve 版本 1.1.10 (12)")
            #expect(MacFanCurveL10n.format("settings.footer.version_only", "1.1.10") == "MacFanCurve 版本 1.1.10")
        }

        MacFanCurveL10n.withLanguage("en") {
            #expect(FanControlMode.auto.localizedTitle == "System Control")
            #expect(FanControlMode.manual.localizedTitle == "Manual")
            #expect(FanInfo.localizedFanName(index: 0, rawLabel: "Main", fanCount: 1) == "Built-in Fan")
            #expect(FanInfo.localizedFanName(index: 0, rawLabel: "Left side", fanCount: 2) == "Left Fan")
            #expect(FanInfo.localizedFanName(index: 1, rawLabel: "Right side", fanCount: 2) == "Right Fan")
            #expect(FanInfo.localizedFanName(index: 2, rawLabel: "Fan 3", fanCount: 3) == "Fan 3")
            #expect(MenuBarDisplayMode.allCases.map(\.localizedTitle) == ["Icon Only", "Fan Speed", "Core Temperature", "Speed & Temp"])
            #expect(HelperConnectionStatus.connected(version: "1.1.0").localizedShortStatus == "Connected")
            #expect(FanControlError.noFansAvailable.errorDescription == "This Mac has no built-in fans (temperature monitoring only)")
            #expect(FanTargetSpec.perFan([0: 2600, 1: 2800]).summaryText == "L 2600 / R 2800 RPM")
            #expect(MacFanCurveL10n.format("settings.footer.version_with_build", "1.1.10", "12") == "MacFanCurve Version 1.1.10 (12)")
            #expect(MacFanCurveL10n.format("settings.footer.version_only", "1.1.10") == "MacFanCurve Version 1.1.10")
        }
    }

    @Test("SMCKit sensor names, TCMb cleanup, and unsupported chip messages localize in zh-Hans and en")
    func smcKitSensorsAndUnsupportedChipLocalization() {
        let pairs: [(key: String, kind: SMCTemperatureReading.Kind)] = [
            ("TCMb", .soc), ("Tp04", .cpu), ("Te04", .cpu), ("Tg00", .gpu),
            ("TB0T", .battery), ("TH0x", .storage),
            ("TW0P", .ambient), ("TPSP", .ambient),
            ("TaLP", .ambient), ("TaRF", .ambient), ("TaLT", .ambient), ("TaRT", .ambient), ("Ts0P", .ambient),
        ]

        MacFanCurveL10n.withLanguage("zh-Hans") {
            let specs = Dictionary(uniqueKeysWithValues: AppleSiliconThermalSensors.buildNamedSpecs(from: pairs).map { ($0.key, $0.name) })
            #expect(specs["TCMb"] == "SoC 综合传感器")
            #expect(specs["Tp04"] == "性能核区传感器 1")
            #expect(specs["Te04"] == "能效核区传感器 1")
            #expect(specs["Tg00"] == "GPU 传感器 1")
            #expect(specs["TB0T"] == "电池 1")
            #expect(specs["TH0x"] == "SSD 主控")
            #expect(specs["TW0P"] == "无线模块")
            #expect(specs["TPSP"] == "供电区域")
            #expect(specs["TaLP"] == "左侧气流")
            #expect(specs["TaRF"] == "右侧气流")
            #expect(specs["TaLT"] == "左侧进风口")
            #expect(specs["TaRT"] == "右侧进风口")
            #expect(specs["Ts0P"] == "掌托左侧")
            #expect(!specs.values.contains { $0.contains("参考") })

            let intel = AppleSiliconChipInfo.parse(brandString: "Intel(R) Core(TM) i9", modelIdentifier: "MacBookPro16,1", isArm64Architecture: false)
            #expect(intel.unsupportedReason?.contains("仅支持搭载 Apple 芯片") == true)
        }

        MacFanCurveL10n.withLanguage("en") {
            let specs = Dictionary(uniqueKeysWithValues: AppleSiliconThermalSensors.buildNamedSpecs(from: pairs).map { ($0.key, $0.name) })
            #expect(specs["TCMb"] == "SoC Composite")
            #expect(specs["Tp04"] == "P-Core Zone Sensor 1")
            #expect(specs["Te04"] == "E-Core Zone Sensor 1")
            #expect(specs["Tg00"] == "GPU Sensor 1")
            #expect(specs["TB0T"] == "Battery 1")
            #expect(specs["TH0x"] == "SSD Controller")
            #expect(specs["TW0P"] == "AirPort")
            #expect(specs["TPSP"] == "Power Supply")
            #expect(specs["TaLP"] == "Left Airflow")
            #expect(specs["TaRF"] == "Right Airflow")
            #expect(specs["TaLT"] == "Left Intake")
            #expect(specs["TaRT"] == "Right Intake")
            #expect(specs["Ts0P"] == "Left Palm Rest")
            #expect(!specs.values.contains { $0.contains("参考") || $0.localizedCaseInsensitiveContains("reference") })

            let intel = AppleSiliconChipInfo.parse(brandString: "Intel(R) Core(TM) i9", modelIdentifier: "MacBookPro16,1", isArm64Architecture: false)
            #expect(intel.unsupportedReason?.contains("Apple silicon") == true)
        }
    }

    @Test("ThermalSensorGrouping subgroups and prefix stripping work cleanly in both zh-Hans and en")
    func thermalGroupingAndPrefixStrippingBothLocales() async {
        await MacFanCurveL10n.withLanguage("zh-Hans") {
            let mock = MockFanControlService(scenario: .normal)
            let groups = await mock.currentSnapshot.telemetry?.thermal.sensorGroups ?? []
            let byCat = Dictionary(uniqueKeysWithValues: groups.map { ($0.category, $0) })

            #expect(byCat[.storage]?.title == "SSD 存储")
            #expect(byCat[.battery]?.title == "电池")
            #expect(byCat[.ambient]?.title == "机身与环境")
            #expect(byCat[.soc]?.title == "SoC 芯片封装")
            #expect(byCat[.soc]?.sensors.first?.name == "SoC 综合传感器")
            #expect(byCat[.cpu]?.countSummary == "8 个传感器")
            #expect(byCat[.soc]?.countSummary == "1 个传感器")

            let cpuSubgroups = byCat[.cpu]?.subgroups ?? []
            #expect(cpuSubgroups.map(\.title) == ["性能核", "能效核"])
            #expect(cpuSubgroups[0].sensors.first?.name == "传感器 1")
            #expect(cpuSubgroups[1].sensors.first?.name == "传感器 1")
        }

        await MacFanCurveL10n.withLanguage("en") {
            let mock = MockFanControlService(scenario: .normal)
            let groups = await mock.currentSnapshot.telemetry?.thermal.sensorGroups ?? []
            let byCat = Dictionary(uniqueKeysWithValues: groups.map { ($0.category, $0) })

            #expect(byCat[.storage]?.title == "SSD Storage")
            #expect(byCat[.battery]?.title == "Battery")
            #expect(byCat[.ambient]?.title == "Chassis & Ambient")
            #expect(byCat[.soc]?.title == "SoC Package")
            #expect(byCat[.soc]?.sensors.first?.name == "SoC Composite")
            #expect(byCat[.cpu]?.countSummary == "8 sensors")
            #expect(byCat[.soc]?.countSummary == "1 sensor")

            let cpuSubgroups = byCat[.cpu]?.subgroups ?? []
            #expect(cpuSubgroups.map(\.title) == ["Performance Cores", "Efficiency Cores"])
            #expect(cpuSubgroups[0].sensors.first?.name == "Sensor 1")
            #expect(cpuSubgroups[1].sensors.first?.name == "Sensor 1")
            #expect(!cpuSubgroups.flatMap(\.sensors).contains { $0.name.contains("P-Core Zone") || $0.name.contains("E-Core Zone") })
        }
    }

    @Test("v1.2.1 Undo/Redo, curve inline input, delete confirmation, fixed-speed checkbox, and sidebar double-click keys localize in zh-Hans and en")
    func v121UXPolishKeysLocalization() {
        MacFanCurveL10n.withLanguage("zh-Hans") {
            #expect(MacFanCurveL10n.string("menu.edit.undo") == "撤销")
            #expect(MacFanCurveL10n.string("menu.edit.redo") == "重做")
            #expect(MacFanCurveL10n.format("curve.points.delete_confirm_title", 2) == "删除节点 #2？")
            #expect(
                MacFanCurveL10n.format("curve.points.delete_confirm_message", 55, "3,660")
                    == "将移除 55°C · 3,660 RPM 的控制节点，删除后可通过 ⌘Z 撤销。"
            )
            #expect(MacFanCurveL10n.string("curve.points.delete_confirm_button") == "删除")
            #expect(MacFanCurveL10n.format("curve.points.temp_input_a11y", 2, 37, 73) == "输入节点 #2 温度（37–73°C）")
            #expect(MacFanCurveL10n.format("curve.points.temp_input_help", 37, 73) == "点击手动输入温度（37–73°C）")
            #expect(MacFanCurveL10n.format("curve.points.rpm_input_a11y", 2, "2,300", "5,455") == "输入节点 #2 转速（2,300–5,455 RPM）")
            #expect(MacFanCurveL10n.format("curve.points.rpm_input_help", "2,300", "5,455") == "点击手动输入转速（2,300–5,455 RPM）")
            #expect(MacFanCurveL10n.string("preset.fixed.link_dual_checkbox") == "同步控制左右风扇")
            #expect(MacFanCurveL10n.format("preset.fixed.link_multi_checkbox", 3) == "同步控制全部 3 个风扇")
            #expect(MacFanCurveL10n.string("sidebar.preset.double_click_help") == "双击立即应用此配置")
        }

        MacFanCurveL10n.withLanguage("en") {
            #expect(MacFanCurveL10n.string("menu.edit.undo") == "Undo")
            #expect(MacFanCurveL10n.string("menu.edit.redo") == "Redo")
            #expect(MacFanCurveL10n.format("curve.points.delete_confirm_title", 2) == "Delete Point #2?")
            #expect(
                MacFanCurveL10n.format("curve.points.delete_confirm_message", 55, "3,660")
                    == "Removes the 55°C · 3,660 RPM curve point. You can undo this with ⌘Z."
            )
            #expect(MacFanCurveL10n.string("curve.points.delete_confirm_button") == "Delete")
            #expect(MacFanCurveL10n.format("curve.points.temp_input_a11y", 2, 37, 73) == "Enter Point #2 temperature (37–73°C)")
            #expect(MacFanCurveL10n.format("curve.points.temp_input_help", 37, 73) == "Click to type temperature (37–73°C)")
            #expect(MacFanCurveL10n.format("curve.points.rpm_input_a11y", 2, "2,300", "5,455") == "Enter Point #2 speed (2,300–5,455 RPM)")
            #expect(MacFanCurveL10n.format("curve.points.rpm_input_help", "2,300", "5,455") == "Click to type speed (2,300–5,455 RPM)")
            #expect(MacFanCurveL10n.string("preset.fixed.link_dual_checkbox") == "Link Left & Right Fans")
            #expect(MacFanCurveL10n.format("preset.fixed.link_multi_checkbox", 3) == "Link All 3 Fans")
            #expect(MacFanCurveL10n.string("sidebar.preset.double_click_help") == "Double-click to apply immediately")
        }
    }

    @Test("AppLanguagePreference maps override codes, locales, and native autonyms across all 8 languages")
    func languagePreferenceModelAndStringsParity() {
        #expect(AppPreferences.default.languagePreference == .system)
        #expect(AppLanguagePreference.allCases == [
            .system, .simplifiedChinese, .traditionalChinese, .english,
            .japanese, .korean, .german, .french, .spanish,
        ])
        #expect(AppLanguagePreference.system.overrideLanguageCode == nil)
        #expect(AppLanguagePreference.system.resolvedLocale == .autoupdatingCurrent)

        let expected: [(AppLanguagePreference, String, String)] = [
            (.simplifiedChinese, "zh-Hans", "简体中文"),
            (.traditionalChinese, "zh-Hant", "繁體中文"),
            (.english, "en", "English"),
            (.japanese, "ja", "日本語"),
            (.korean, "ko", "한국어"),
            (.german, "de", "Deutsch"),
            (.french, "fr", "Français"),
            (.spanish, "es", "Español"),
        ]
        for (pref, code, autonym) in expected {
            #expect(pref.overrideLanguageCode == code)
            #expect(pref.resolvedLocale == Locale(identifier: code))
            #expect(pref.localizedTitle == autonym)
        }

        MacFanCurveL10n.withLanguage("zh-Hans") {
            #expect(MacFanCurveL10n.string("settings.section.language") == "语言")
            #expect(MacFanCurveL10n.string("settings.language.display") == "显示语言")
            #expect(MacFanCurveL10n.string("settings.language.follow_system") == "跟随系统")
            #expect(AppLanguagePreference.system.localizedTitle == "跟随系统")
        }

        MacFanCurveL10n.withLanguage("en") {
            #expect(MacFanCurveL10n.string("settings.section.language") == "Language")
            #expect(MacFanCurveL10n.string("settings.language.display") == "Display Language")
            #expect(MacFanCurveL10n.string("settings.language.follow_system") == "Follow System")
            #expect(AppLanguagePreference.system.localizedTitle == "Follow System")
        }
    }

    @Test("MockFanControlService.refreshNow re-localizes thermal sensor and fan names across live language switches")
    func mockServiceRelocalizesTelemetryOnRefresh() async throws {
        let mock = await MacFanCurveL10n.withLanguage("zh-Hans") {
            let service = MockFanControlService(scenario: .normal, enableLiveJitter: false)
            let zhSnap = await service.currentSnapshot
            #expect(zhSnap.telemetry?.fans.map(\.name) == ["左侧风扇", "右侧风扇"])
            #expect(zhSnap.telemetry?.thermal.sensors.first(where: { $0.id == "Tp04" })?.name == "性能核区传感器 1")
            #expect(zhSnap.telemetry?.thermal.sensors.first(where: { $0.id == "TCMb" })?.name == "SoC 综合传感器")
            return service
        }

        await MacFanCurveL10n.withLanguage("en") {
            await mock.refreshNow()
            let enSnap = await mock.currentSnapshot
            #expect(enSnap.telemetry?.fans.map(\.name) == ["Left Fan", "Right Fan"])
            #expect(enSnap.telemetry?.thermal.sensors.first(where: { $0.id == "Tp04" })?.name == "P-Core Zone Sensor 1")
            #expect(enSnap.telemetry?.thermal.sensors.first(where: { $0.id == "TCMb" })?.name == "SoC Composite")
            let enProfile = await mock.hardwareProfile
            #expect(enProfile.fanRanges.map(\.name) == ["Left Fan", "Right Fan"])
        }

        await MacFanCurveL10n.withLanguage("zh-Hans") {
            await mock.refreshNow()
            let zhAgainSnap = await mock.currentSnapshot
            #expect(zhAgainSnap.telemetry?.fans.map(\.name) == ["左侧风扇", "右侧风扇"])
            #expect(zhAgainSnap.telemetry?.thermal.sensors.first(where: { $0.id == "Tp04" })?.name == "性能核区传感器 1")
        }
    }

    @Test("Starter presets localize dynamically across zh-Hans and en unless user-renamed, and duplicate using localized names")
    func starterPresetsDynamicLocalizationAndCustomRenamePreservation() throws {
        // Seed presets in Simplified Chinese, plus legacy "轻度散热" and "Light" variants.
        let zhSeeded = MacFanCurveL10n.withLanguage("zh-Hans") {
            FanPreset.defaultSeededPresets(for: .mac15_6Default)
        }
        let legacyChineseLight = FanPreset(id: FanPreset.lightSeedPresetID, name: " 轻度散热 ", icon: "moon.stars", mode: .curve(.silentDefault))
        let legacyEnglishLight = FanPreset(id: FanPreset.lightSeedPresetID, name: "Light", icon: "moon.stars", mode: .curve(.silentDefault))
        let renamedBalanced = FanPreset(id: FanPreset.balancedSeedPresetID, name: "Gaming", icon: "gamecontroller", mode: .curve(.balancedDefault))
        let renamedPerformance = FanPreset(id: FanPreset.performanceSeedPresetID, name: "夜间模式", icon: "moon.stars", mode: .curve(.performanceDefault))

        #expect(FanPreset.defaultStarterNames(for: FanPreset.lightSeedPresetID).isSuperset(of: ["静音", "轻度散热", "Silent", "Light"]))
        #expect(FanPreset.defaultStarterNames(for: FanPreset.balancedSeedPresetID).isSuperset(of: ["均衡", "Balanced"]))
        #expect(FanPreset.defaultStarterNames(for: FanPreset.performanceSeedPresetID).isSuperset(of: ["性能", "Performance"]))
        #expect(FanPreset.defaultStarterNames(for: FanPreset.autoPresetID).isEmpty)

        #expect(legacyChineseLight.isUsingDefaultStarterName == true)
        #expect(legacyEnglishLight.isUsingDefaultStarterName == true)
        #expect(renamedBalanced.isUsingDefaultStarterName == false)
        #expect(renamedPerformance.isUsingDefaultStarterName == false)

        MacFanCurveL10n.withLanguage("en") {
            #expect(zhSeeded.map(\.localizedDisplayName) == ["System Control", "Silent", "Balanced", "Performance", "Full Blast"])
            #expect(legacyChineseLight.localizedDisplayName == "Silent")
            #expect(legacyEnglishLight.localizedDisplayName == "Silent")
            #expect(renamedBalanced.localizedDisplayName == "Gaming")
            #expect(renamedPerformance.localizedDisplayName == "夜间模式")
        }

        let enSeeded = MacFanCurveL10n.withLanguage("en") {
            FanPreset.defaultSeededPresets(for: .mac15_6Default)
        }

        MacFanCurveL10n.withLanguage("zh-Hans") {
            #expect(enSeeded.map(\.localizedDisplayName) == ["系统控制", "静音", "均衡", "性能", "全速散热"])
            #expect(legacyChineseLight.localizedDisplayName == "静音")
            #expect(legacyEnglishLight.localizedDisplayName == "静音")
            #expect(renamedBalanced.localizedDisplayName == "Gaming")
            #expect(renamedPerformance.localizedDisplayName == "夜间模式")
        }

        // Duplicating a Chinese-seeded starter preset while in English uses its active localized name.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macfancurve-l10n-starter-dup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = MacFanCurveL10n.withLanguage("zh-Hans") {
            PresetStore(directoryURL: dir, hardwareProfile: .mac15_6Default)
        }
        try MacFanCurveL10n.withLanguage("en") {
            let dup = try store.duplicatePreset(id: FanPreset.balancedSeedPresetID)
            #expect(dup.name == "Balanced Copy")
        }
        try MacFanCurveL10n.withLanguage("zh-Hans") {
            let dup = try store.duplicatePreset(id: FanPreset.lightSeedPresetID)
            #expect(dup.name == "静音 副本")
        }
    }

    // MARK: - Helpers

    private static func extractFormatSpecifiers(from text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "%(?:\\d+\\$)?[\\d\\.hl]*[@duifcsxX%]") else {
            return []
        }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        return regex.matches(in: text, range: range)
            .map { ns.substring(with: $0.range) }
            .filter { $0 != "%%" }
    }
}
