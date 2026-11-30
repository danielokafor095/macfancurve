import Foundation
import Testing
@testable import MacFanCurveCore

@Suite("PresetStore & PreferencesStore Persistence")
struct PresetAndPreferencesStoreTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macfancurve-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Seeds Mac15,6 defaults with protected built-ins and editable starter presets")
    func defaultSeeding() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = PresetStore(directoryURL: dir, hardwareProfile: .mac15_6Default)
        #expect(store.presets.count == 5)
        #expect(store.presets.first?.id == FanPreset.autoPresetID)
        #expect(store.presets.first?.isBuiltIn == true)
        #expect(MacFanCurveL10n.withLanguage("zh-Hans") { store.presets.first?.localizedDisplayName } == "系统控制")
        #expect(MacFanCurveL10n.withLanguage("en") { store.presets.first?.localizedDisplayName } == "System Control")
        #expect(store.presets.last?.id == FanPreset.fullBlastPresetID)
        #expect(store.presets.last?.isBuiltIn == true)

        // Starter presets are editable dynamic thermal curves whose evaluated speeds stay within Mac15,6 [2317, 6800] bounds.
        let curves = store.presets.compactMap(\.mode.curveSpec)
        #expect(curves.count == 3)
        for curve in curves {
            let lowRPMs = curve.targetRPMs(forSpeedPercent: curve.evaluateSpeedPercent(at: 20), ranges: HardwareProfile.mac15_6Default.fanRanges)
            let highRPMs = curve.targetRPMs(forSpeedPercent: curve.evaluateSpeedPercent(at: 100), ranges: HardwareProfile.mac15_6Default.fanRanges)
            for rpm in Array(lowRPMs.values) + Array(highRPMs.values) {
                #expect(rpm >= 2317 && rpm <= 6800)
            }
        }
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    @Test("Supports unlimited custom presets CRUD, duplication, reordering, and reload")
    func unlimitedCRUDAndReorder() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = PresetStore(directoryURL: dir, hardwareProfile: .mac15_6Default)

        // Create 15 custom presets (linked and per-fan, including out-of-range values that must clamp).
        var createdIDs: [UUID] = []
        for idx in 0..<15 {
            let mode: FanPresetMode = idx.isMultiple(of: 2)
                ? .custom(.linked(rpm: 2000 + idx * 450))
                : .custom(.perFan([0: 2500 + idx * 200, 1: 2800 + idx * 300]))
            let preset = try store.createPreset(name: "自定义方案 \(idx + 1)", icon: "wind", mode: mode)
            createdIDs.append(preset.id)
        }
        #expect(store.presets.count == 20)

        // Verify clamping on first (2000 -> 2317) and last (2000 + 14*450 = 8300 -> 6800).
        if case .custom(.linked(let rpm)) = store.preset(id: createdIDs[0])?.mode {
            #expect(rpm == 2317)
        } else {
            Issue.record("Expected linked mode on first preset")
        }
        if case .custom(.linked(let rpm)) = store.preset(id: createdIDs[14])?.mode {
            #expect(rpm == 6800)
        } else {
            Issue.record("Expected linked mode on last preset")
        }

        // Update a custom preset
        var editable = try #require(store.preset(id: createdIDs[1]))
        editable.name = "夜间渲染"
        editable.icon = "moon.stars"
        editable.mode = .custom(.perFan([0: 3600, 1: 4100]))
        let updated = try store.updatePreset(editable)
        #expect(updated.name == "夜间渲染")
        #expect(updated.icon == "moon.stars")

        // Duplicate both custom and built-in Full Blast
        try MacFanCurveL10n.withLanguage(MacFanCurveL10n.currentLanguage) {
            let dupCustom = try store.duplicatePreset(id: createdIDs[1])
            #expect(dupCustom.name == MacFanCurveL10n.format("preset.duplicate.name_format", "夜间渲染"))
            #expect(dupCustom.isBuiltIn == false)
        }

        let dupBuiltIn = try store.duplicatePreset(id: FanPreset.fullBlastPresetID, newName: "满载副本")
        #expect(dupBuiltIn.name == "满载副本")
        #expect(dupBuiltIn.isBuiltIn == false)
        #expect(dupBuiltIn.mode == .custom(.linked(rpm: 6800)))

        // Delete a custom preset
        try store.deletePreset(id: createdIDs[0])
        #expect(store.preset(id: createdIDs[0]) == nil)

        // Reorder using movePresets (SwiftUI onMove semantics)
        let originalOrder = store.presets.map(\.id)
        try store.movePresets(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(store.presets.first?.id == originalOrder[2])

        // Verify persistence on reload from disk
        let reloaded = PresetStore(directoryURL: dir, hardwareProfile: .mac15_6Default)
        #expect(reloaded.presets.map(\.id) == store.presets.map(\.id))
        #expect(reloaded.preset(id: createdIDs[1])?.name == "夜间渲染")
    }

    @Test("Protects built-in Auto and Full Blast presets from deletion and mode changes")
    func builtInProtection() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = PresetStore(directoryURL: dir, hardwareProfile: .mac15_6Default)

        #expect(throws: FanControlError.cannotDeleteBuiltInPreset) {
            try store.deletePreset(id: FanPreset.autoPresetID)
        }
        #expect(throws: FanControlError.cannotDeleteBuiltInPreset) {
            try store.deletePreset(id: FanPreset.fullBlastPresetID)
        }
        #expect(throws: FanControlError.invalidPresetName) {
            _ = try store.createPreset(name: "   ", mode: .custom(.linked(rpm: 3000)))
        }

        var auto = try #require(store.preset(id: FanPreset.autoPresetID))
        auto.mode = .custom(.linked(rpm: 4000))
        #expect(throws: FanControlError.cannotModifyBuiltInPresetMode) {
            _ = try store.updatePreset(auto)
        }
    }

    @Test("Recovers gracefully from corrupted JSON files without crashing")
    func corruptedJSONRecovery() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let badPresetFile = dir.appendingPathComponent(MacFanCurveIdentifiers.presetsFileName)
        let badPrefFile = dir.appendingPathComponent(MacFanCurveIdentifiers.preferencesFileName)
        try Data("{ invalid json !!!".utf8).write(to: badPresetFile)
        try Data("not-json".utf8).write(to: badPrefFile)

        let presetStore = PresetStore(directoryURL: dir)
        let prefStore = PreferencesStore(directoryURL: dir)

        #expect(presetStore.presets.count == 5)
        #expect(prefStore.preferences == .default)

        // Corrupted backups were preserved alongside fresh files.
        let contents = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(contents.contains { $0.contains("presets.json.corrupted.") })
        #expect(contents.contains { $0.contains("preferences.json.corrupted.") })
    }

    @Test("PreferencesStore defaults new installs to iconOnly, preserves existing JSON mode, and clamps numeric bounds")
    func preferencesPersistenceAndClamping() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(AppPreferences.default.menuBarDisplayMode == .iconOnly)

        let store = PreferencesStore(directoryURL: dir)
        #expect(store.preferences.menuBarDisplayMode == .iconOnly)

        let saved = try store.update { prefs in
            prefs.menuBarDisplayMode = .rpmAndTemperature
            prefs.pollingIntervalSeconds = 0.1 // should clamp to 1.0
            prefs.thermalProtectionThresholdC = 140.0 // should clamp to 105.0
            prefs.thermalRecoveryHysteresisC = 1.0 // should clamp to 3.0
            prefs.restoreAutoOnQuit = false
            prefs.lastActivePresetID = FanPreset.balancedSeedPresetID
        }

        #expect(saved.menuBarDisplayMode == .rpmAndTemperature)
        #expect(saved.pollingIntervalSeconds == 1.0)
        #expect(saved.thermalProtectionThresholdC == 105.0)
        #expect(saved.thermalRecoveryHysteresisC == 3.0)
        #expect(saved.restoreAutoOnQuit == false)

        // Reloading existing preferences.json preserves user's saved rpmAndTemperature mode unchanged.
        let reloaded = PreferencesStore(directoryURL: dir)
        #expect(reloaded.preferences == saved)
        #expect(reloaded.preferences.menuBarDisplayMode == .rpmAndTemperature)
    }

    @Test("Decodes legacy preferences.json without languagePreference as .system and persists all language options")
    func languagePreferenceMigrationAndPersistence() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Legacy v1.2.3 preferences.json missing `languagePreference` key.
        let legacyJSON = """
        {
          "conflictDetectionEnabled" : false,
          "menuBarDisplayMode" : "temperature",
          "pollingIntervalSeconds" : 3,
          "restoreAutoOnQuit" : false,
          "restoreLastPresetOnLaunch" : true,
          "thermalProtectionEnabled" : true,
          "thermalProtectionThresholdC" : 92,
          "thermalRecoveryHysteresisC" : 6
        }
        """
        let prefURL = dir.appendingPathComponent(MacFanCurveIdentifiers.preferencesFileName)
        try Data(legacyJSON.utf8).write(to: prefURL)

        let migratedStore = PreferencesStore(directoryURL: dir)
        #expect(migratedStore.preferences.languagePreference == .system)
        #expect(migratedStore.preferences.hideWindowOnLoginLaunch == true)
        #expect(migratedStore.preferences.menuBarDisplayMode == .temperature)
        #expect(migratedStore.preferences.pollingIntervalSeconds == 3.0)
        #expect(migratedStore.preferences.restoreAutoOnQuit == false)
        #expect(migratedStore.preferences.conflictDetectionEnabled == false)
        #expect(migratedStore.preferences.thermalProtectionThresholdC == 92.0)
        #expect(migratedStore.preferences.thermalRecoveryHysteresisC == 6.0)

        // Round-trip every AppLanguagePreference option to disk and reload cleanly.
        for option in AppLanguagePreference.allCases {
            let saved = try migratedStore.update { $0.languagePreference = option }
            #expect(saved.languagePreference == option)
            let reloaded = PreferencesStore(directoryURL: dir)
            #expect(reloaded.preferences.languagePreference == option)
            #expect(reloaded.preferences.menuBarDisplayMode == .temperature)
        }
    }

    @Test("Decodes legacy preferences.json without hideWindowOnLoginLaunch as true and persists boolean round-trips")
    func hideWindowOnLoginLaunchMigrationAndPersistence() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(AppPreferences.default.hideWindowOnLoginLaunch == true)
        #expect(AppPreferences(hideWindowOnLoginLaunch: false).validated().hideWindowOnLoginLaunch == false)
        #expect(AppPreferences(hideWindowOnLoginLaunch: true).validated().hideWindowOnLoginLaunch == true)

        // Legacy v1.2.4 preferences.json lacking `hideWindowOnLoginLaunch`.
        let legacyJSON = """
        {
          "conflictDetectionEnabled" : true,
          "languagePreference" : "zh-Hans",
          "menuBarDisplayMode" : "iconOnly",
          "pollingIntervalSeconds" : 2,
          "restoreAutoOnQuit" : true,
          "restoreLastPresetOnLaunch" : true,
          "thermalProtectionEnabled" : true,
          "thermalProtectionThresholdC" : 95,
          "thermalRecoveryHysteresisC" : 8
        }
        """
        let prefURL = dir.appendingPathComponent(MacFanCurveIdentifiers.preferencesFileName)
        try Data(legacyJSON.utf8).write(to: prefURL)

        let store = PreferencesStore(directoryURL: dir)
        #expect(store.preferences.hideWindowOnLoginLaunch == true)
        #expect(store.preferences.languagePreference == .simplifiedChinese)

        for value in [false, true] {
            let saved = try store.update { $0.hideWindowOnLoginLaunch = value }
            #expect(saved.hideWindowOnLoginLaunch == value)
            let reloaded = PreferencesStore(directoryURL: dir)
            #expect(reloaded.preferences.hideWindowOnLoginLaunch == value)
        }
    }

    @Test("AppLaunchWindowPolicy evaluates standalone, CLI diagnostic/demo, login-item, and manual launch combinations")
    func launchWindowPolicyMatrix() {
        // Standalone `--open-window` always opens regardless of other flags.
        for demo in [false, true] {
            for debugSB in [false, true] {
                for loginItem in [false, true] {
                    for hideOnLogin in [false, true] {
                        #expect(
                            AppLaunchWindowPolicy.shouldOpenMainWindowOnLaunch(
                                openStandaloneWindow: true,
                                demoMode: demo,
                                debugStatusBar: debugSB,
                                launchedAsLoginItem: loginItem,
                                hideWindowOnLoginLaunch: hideOnLogin
                            ) == true
                        )
                    }
                }
            }
        }

        // `--demo-mode` and `--debug-statusbar` without `--open-window` stay menu-bar-only.
        for loginItem in [false, true] {
            for hideOnLogin in [false, true] {
                #expect(
                    AppLaunchWindowPolicy.shouldOpenMainWindowOnLaunch(
                        openStandaloneWindow: false,
                        demoMode: true,
                        debugStatusBar: false,
                        launchedAsLoginItem: loginItem,
                        hideWindowOnLoginLaunch: hideOnLogin
                    ) == false
                )
                #expect(
                    AppLaunchWindowPolicy.shouldOpenMainWindowOnLaunch(
                        openStandaloneWindow: false,
                        demoMode: false,
                        debugStatusBar: true,
                        launchedAsLoginItem: loginItem,
                        hideWindowOnLoginLaunch: hideOnLogin
                    ) == false
                )
            }
        }

        // Production login-item launch respects `hideWindowOnLoginLaunch`.
        #expect(
            AppLaunchWindowPolicy.shouldOpenMainWindowOnLaunch(
                openStandaloneWindow: false,
                demoMode: false,
                debugStatusBar: false,
                launchedAsLoginItem: true,
                hideWindowOnLoginLaunch: true
            ) == false
        )
        #expect(
            AppLaunchWindowPolicy.shouldOpenMainWindowOnLaunch(
                openStandaloneWindow: false,
                demoMode: false,
                debugStatusBar: false,
                launchedAsLoginItem: true,
                hideWindowOnLoginLaunch: false
            ) == true
        )

        // Production manual launch always opens the main window regardless of login-hide preference.
        #expect(
            AppLaunchWindowPolicy.shouldOpenMainWindowOnLaunch(
                openStandaloneWindow: false,
                demoMode: false,
                debugStatusBar: false,
                launchedAsLoginItem: false,
                hideWindowOnLoginLaunch: true
            ) == true
        )
        #expect(
            AppLaunchWindowPolicy.shouldOpenMainWindowOnLaunch(
                openStandaloneWindow: false,
                demoMode: false,
                debugStatusBar: false,
                launchedAsLoginItem: false,
                hideWindowOnLoginLaunch: false
            ) == true
        )
    }
}
