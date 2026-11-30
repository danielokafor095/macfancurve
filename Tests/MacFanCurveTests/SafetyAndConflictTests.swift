import Foundation
import Testing
@testable import MacFanCurveCore

private struct StubProcessInspector: ProcessInspecting {
    let processes: [RunningProcessSnapshot]
    func runningProcesses() -> [RunningProcessSnapshot] { processes }
}

@Suite("ThermalSafetyWatchdog & ConflictDetector")
struct SafetyAndConflictTests {
    @Test("Watchdog triggers Full Blast on overheating custom preset and recovers with hysteresis + min hold")
    func watchdogTriggerHysteresisAndHold() {
        let watchdog = ThermalSafetyWatchdog(minimumHoldSeconds: 5.0)
        let prefs = AppPreferences(
            thermalProtectionEnabled: true,
            thermalProtectionThresholdC: 95.0,
            thermalRecoveryHysteresisC: 8.0 // recover at <= 87°C
        )
        let selection: ActiveFanSelection = .preset(FanPreset.lightSeedPresetID)
        let mode: FanPresetMode = .custom(.linked(rpm: 3000))
        let t0 = Date(timeIntervalSince1970: 1_000_000)

        // Below threshold -> none
        let a0 = watchdog.evaluate(
            thermal: ThermalSnapshot(socTempC: 92.0),
            preferences: prefs,
            activeSelection: selection,
            resolvedActiveMode: mode,
            currentOverride: nil,
            now: t0
        )
        #expect(a0 == .none)

        // Hits 95.5°C -> engage Full Blast
        let a1 = watchdog.evaluate(
            thermal: ThermalSnapshot(socTempC: 95.5),
            preferences: prefs,
            activeSelection: selection,
            resolvedActiveMode: mode,
            currentOverride: nil,
            now: t0
        )
        guard case .engageFullBlast(let overrideState) = a1 else {
            Issue.record("Expected engageFullBlast")
            return
        }
        #expect(overrideState.previousSelection == selection)
        #expect(overrideState.recoveryTempC == 87.0)

        // Still above 87°C hysteresis band (89°C after 10s) -> remains overridden
        let a2 = watchdog.evaluate(
            thermal: ThermalSnapshot(socTempC: 89.0),
            preferences: prefs,
            activeSelection: selection,
            resolvedActiveMode: mode,
            currentOverride: overrideState,
            now: t0.addingTimeInterval(10)
        )
        guard case .updateOverride(let updated) = a2 else {
            Issue.record("Expected updateOverride while inside hysteresis band")
            return
        }
        #expect(updated.currentTempC == 89.0)

        // Cooled below 87°C too early (only 2s elapsed < 5s minimum hold) -> stays overridden
        let a3 = watchdog.evaluate(
            thermal: ThermalSnapshot(socTempC: 84.0),
            preferences: prefs,
            activeSelection: selection,
            resolvedActiveMode: mode,
            currentOverride: updated,
            now: t0.addingTimeInterval(2)
        )
        if case .updateOverride = a3 {
            // Expected
        } else {
            Issue.record("Expected minimum hold time to prevent premature recovery")
        }

        // Cooled to 86.5°C after 6s -> recovers previous selection
        let a4 = watchdog.evaluate(
            thermal: ThermalSnapshot(socTempC: 86.5),
            preferences: prefs,
            activeSelection: selection,
            resolvedActiveMode: mode,
            currentOverride: updated,
            now: t0.addingTimeInterval(6)
        )
        #expect(a4 == .recover(previousSelection: selection))
    }

    @Test("Watchdog never overrides Auto or Full Blast modes")
    func watchdogSkipsAutoAndFullBlast() {
        let watchdog = ThermalSafetyWatchdog()
        let prefs = AppPreferences(thermalProtectionEnabled: true, thermalProtectionThresholdC: 95.0)
        let hot = ThermalSnapshot(socTempC: 99.0)

        let autoAction = watchdog.evaluate(
            thermal: hot,
            preferences: prefs,
            activeSelection: .preset(FanPreset.autoPresetID),
            resolvedActiveMode: .auto,
            currentOverride: nil
        )
        #expect(autoAction == .none)

        let blastAction = watchdog.evaluate(
            thermal: hot,
            preferences: prefs,
            activeSelection: .preset(FanPreset.fullBlastPresetID),
            resolvedActiveMode: .fullBlast,
            currentOverride: nil
        )
        #expect(blastAction == .none)
    }

    @Test("Watchdog recovers immediately when thermal protection is toggled off")
    func watchdogRecoversWhenDisabled() {
        let watchdog = ThermalSafetyWatchdog()
        let disabledPrefs = AppPreferences(thermalProtectionEnabled: false)
        let previous: ActiveFanSelection = .adHoc(.linked(rpm: 3200))
        let existing = ThermalOverrideState(
            triggeredAt: Date(),
            triggerTempC: 96.0,
            currentTempC: 96.0,
            thresholdTempC: 95.0,
            recoveryTempC: 87.0,
            previousSelection: previous
        )

        let action = watchdog.evaluate(
            thermal: ThermalSnapshot(socTempC: 96.0),
            preferences: disabledPrefs,
            activeSelection: previous,
            resolvedActiveMode: .custom(.linked(rpm: 3200)),
            currentOverride: existing
        )
        #expect(action == .recover(previousSelection: previous))
    }

    @Test("ConflictDetector detects Macs Fan Control GUI, smcwrite helper, and iStatMenusFans")
    func detectsCompetingProcesses() {
        let inspector = StubProcessInspector(processes: [
            RunningProcessSnapshot(pid: 100, name: "MacFanCurveApp", executablePath: "/Applications/MacFanCurve.app/Contents/MacOS/MacFanCurveApp"),
            RunningProcessSnapshot(pid: 201, name: "Macs Fan Control", executablePath: "/Applications/Macs Fan Control.app/Contents/MacOS/Macs Fan Control"),
            RunningProcessSnapshot(pid: 202, name: "com.crystalidea.macsfancontrol.smcwrite", executablePath: "/Library/PrivilegedHelperTools/com.crystalidea.macsfancontrol.smcwrite"),
            RunningProcessSnapshot(pid: 203, name: "iStatMenusFans", executablePath: "/Library/Application Support/iStat Menus 6/iStatMenusFans"),
        ])

        MacFanCurveL10n.withLanguage(MacFanCurveL10n.currentLanguage) {
            let detector = ConflictDetector(processInspector: inspector, selfPID: 100)
            let conflicts = detector.detectRunningControllers()
            #expect(conflicts.count == 3)
            #expect(conflicts.contains { $0.displayName == "Macs Fan Control" })
            #expect(conflicts.contains { $0.displayName == MacFanCurveL10n.string("conflict.macs_fan_control_helper") })
            #expect(conflicts.contains { $0.displayName == "iStat Menus" })
        }
    }

    @Test("SMCDriftTracker requires consecutive mismatched polls before reporting drift")
    func driftTrackerRequiresConsecutiveMismatches() {
        var tracker = SMCDriftTracker(toleranceRPM: 250, requiredConsecutiveDrifts: 2)
        let expected = [0: 4500, 1: 4500]
        let driftedFans = [
            FanInfo(index: 0, actualRPM: 2500, minRPM: 2317, maxRPM: 6800, targetRPM: 2500, mode: .auto),
            FanInfo(index: 1, actualRPM: 2500, minRPM: 2317, maxRPM: 6800, targetRPM: 2500, mode: .auto),
        ]
        let matchingFans = [
            FanInfo(index: 0, actualRPM: 4480, minRPM: 2317, maxRPM: 6800, targetRPM: 4500, mode: .manual),
            FanInfo(index: 1, actualRPM: 4520, minRPM: 2317, maxRPM: 6800, targetRPM: 4500, mode: .manual),
        ]

        // 1st mismatch -> still nil (avoids false positives during SMC transition)
        #expect(tracker.evaluate(expectedManualTargets: expected, observedFans: driftedFans) == nil)
        // 2nd consecutive mismatch -> reports drift
        let drift = tracker.evaluate(expectedManualTargets: expected, observedFans: driftedFans)
        #expect(drift != nil)
        if case .smcStateDrift = drift?.source {
            // Expected
        } else {
            Issue.record("Expected smcStateDrift conflict source")
        }
        // Matching poll resets streak
        #expect(tracker.evaluate(expectedManualTargets: expected, observedFans: matchingFans) == nil)
        #expect(tracker.evaluate(expectedManualTargets: expected, observedFans: driftedFans) == nil)
    }

    @Test("DarwinProcessInspector enumerates live OS processes via libproc without truncating count")
    func darwinProcessInspectorListsLiveProcesses() {
        let processes = DarwinProcessInspector().runningProcesses()
        #expect(processes.count > 20)
        #expect(processes.contains { $0.pid == 1 })
        let currentPID = getpid()
        #expect(processes.contains { $0.pid == currentPID })
    }

    @Test("ConflictDetector pure basename slicing handles spaces, trailing slashes, bare names, and empty paths")
    func pureBasenameExtractionEdgeCases() {
        #expect(ConflictDetector.executableBasename(from: "/Applications/Macs Fan Control.app/Contents/MacOS/Macs Fan Control") == "Macs Fan Control")
        #expect(ConflictDetector.executableBasename(from: "/Applications/Macs Fan Control.app/Contents/MacOS/Macs Fan Control/") == "Macs Fan Control")
        #expect(ConflictDetector.executableBasename(from: "/Library/Application Support/iStat Menus 6/iStatMenusFans///") == "iStatMenusFans")
        #expect(ConflictDetector.executableBasename(from: "TGProHelper") == "TGProHelper")
        #expect(ConflictDetector.executableBasename(from: "/") == "")
        #expect(ConflictDetector.executableBasename(from: "///") == "")
        #expect(ConflictDetector.executableBasename(from: "") == "")
    }

    @Test("ConflictDetector matches all known controllers with exact-over-substring priority and truncated proc_name prefixes")
    func matchesAllKnownControllersWithFastASCIIMatching() {
        let inspector = StubProcessInspector(processes: [
            RunningProcessSnapshot(pid: 301, name: "helper", executablePath: "/Applications/Macs Fan Control.app/Contents/MacOS/Macs Fan Control/"),
            RunningProcessSnapshot(pid: 302, name: "tgprohelper", executablePath: "/Library/PrivilegedHelperTools/TGProHelper"),
            RunningProcessSnapshot(pid: 303, name: "TG Pro", executablePath: "/Applications/TG Pro.app/Contents/MacOS/TG Pro"),
            RunningProcessSnapshot(pid: 304, name: "eu.exelban.Stats", executablePath: "/Library/PrivilegedHelperTools/eu.exelban.Stats.SMC.Helper"),
            RunningProcessSnapshot(pid: 305, name: "smcFanControl-beta", executablePath: ""),
            RunningProcessSnapshot(pid: 306, name: "com.apple.WebKit.WebContent", executablePath: "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent"),
        ])

        let detector = ConflictDetector(processInspector: inspector, selfPID: 999)
        let conflicts = detector.detectRunningControllers()
        #expect(conflicts.count == 5)
        let byPID = Dictionary(uniqueKeysWithValues: conflicts.compactMap { c in c.pid.map { ($0, c.processName) } })
        #expect(byPID[301] == "Macs Fan Control")
        // Exact match TGProHelper takes priority over substring match TGPro
        #expect(byPID[302] == "TGProHelper")
        #expect(byPID[303] == "TG Pro")
        #expect(byPID[304] == "eu.exelban.Stats.SMC.Helper")
        #expect(byPID[305] == "smcFanControl")
        #expect(byPID[306] == nil)

        // Verify truncated macOS MAXCOMLEN (15-16 byte) proc_name prefixes still trigger proc_pidpath lookup
        let controllers: [ConflictDetector.PreparedController] = MacFanCurveIdentifiers.competingControllers.map {
            ConflictDetector.PreparedController(
                processName: $0.processName,
                displayName: $0.displayName,
                needleUTF8: Array($0.processName.lowercased().utf8),
                isASCII: true
            )
        }
        func checkBuffer(_ text: String, allowTruncated: Bool) -> Bool {
            let bytes = Array(text.utf8)
            return bytes.withUnsafeBufferPointer {
                ConflictDetector.mightMatchASCIIBuffer($0, controllers: controllers, allowTruncatedPrefix: allowTruncated)
            }
        }
        #expect(checkBuffer("com.crystalidea.", allowTruncated: true) == true)
        #expect(checkBuffer("eu.exelban.Stats", allowTruncated: true) == true)
        #expect(checkBuffer("Macs Fan Contro", allowTruncated: true) == true)
        #expect(checkBuffer("com.apple.WebKit.WebContent", allowTruncated: true) == false)
        #expect(checkBuffer("WindowServer", allowTruncated: false) == false)
    }
}
