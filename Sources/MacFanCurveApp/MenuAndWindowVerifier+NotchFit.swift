import AppKit
import MacFanCurveCore

extension MenuAndWindowVerifier {
    /// Verifies compact `2,450 · 47°C` formatting and deterministic `StatusBarController` notch auto-degradation,
    /// hysteresis recovery, external-display recovery, and `--debug-statusbar` diagnostics fields.
    static func verifyStatusBarNotchFitIntegration() async throws {
        let vm = await makeViewModel(scenario: .normal, extraPresets: 0)
        let profile = vm.hardwareProfile
        let sampleFans = profile.fanRanges.map { range in
            FanInfo(
                index: range.index,
                name: range.name,
                rawLabel: range.rawLabel,
                actualRPM: 2450,
                minRPM: range.minRPM,
                maxRPM: range.maxRPM,
                targetRPM: 2450,
                mode: .manual,
                fanCount: profile.fanCount
            )
        }
        let sampleThermal = ThermalSnapshot(
            socTempC: 47.0,
            cpuTempC: 47.0,
            gpuTempC: 42.0,
            batteryTempC: 30.0,
            storageTempC: 31.0,
            sensors: [
                ThermalSensorReading(id: "TCMb", name: "SoC 核心聚合", category: .soc, celsius: 47.0),
            ]
        )
        let sampleTelemetry = TelemetrySnapshot(
            timestamp: Date(),
            hardwareModel: profile.modelIdentifier,
            chipDisplayName: profile.chipDisplayName,
            fans: sampleFans,
            thermal: sampleThermal,
            forceTestEnabled: true
        )
        vm.snapshot = MacFanCurveSnapshot(
            telemetry: sampleTelemetry,
            helperStatus: vm.snapshot.helperStatus,
            activeSelection: vm.snapshot.activeSelection,
            lastUpdated: Date()
        )
        vm.preferences.menuBarDisplayMode = .rpmAndTemperature

        // 1. Verify exact compact formatting on MacFanCurveViewModel.
        try assertTrue(
            vm.menuBarTitleText(for: .rpmAndTemperature) == "2,450 · 47°C",
            "compact .rpmAndTemperature must format as '2,450 · 47°C', got \(String(describing: vm.menuBarTitleText(for: .rpmAndTemperature)))"
        )
        try assertTrue(
            vm.menuBarTitleText == "2,450 · 47°C",
            "menuBarTitleText must delegate to effectiveMenuBarDisplayMode"
        )
        try assertTrue(
            vm.menuBarTitleText(for: .rpm) == "2,450 RPM",
            "menuBarTitleText(.rpm) must format as '2,450 RPM', got \(String(describing: vm.menuBarTitleText(for: .rpm)))"
        )
        try assertTrue(
            vm.menuBarTitleText(for: .temperature) == "47°C",
            "menuBarTitleText(.temperature) must format as '47°C', got \(String(describing: vm.menuBarTitleText(for: .temperature)))"
        )
        try assertTrue(
            vm.menuBarTitleText(for: .iconOnly) == nil,
            "menuBarTitleText(.iconOnly) must return nil"
        )

        let statusBar = StatusBarController(viewModel: vm)
        defer { statusBar.teardown() }

        let item = statusBar.currentStatusItem
        let button = try unwrap(item.button, "notch-fit: missing NSStatusBarButton")
        let auxRight = CGRect(x: 848, y: 945, width: 664, height: 37)

        try assertTrue(
            button.title == " 2,450 · 47°C" && statusBar.currentRenderedDisplayMode == .rpmAndTemperature && !statusBar.isNotchDegraded,
            "notch-fit: initial status item must render compact ' 2,450 · 47°C', got \(String(reflecting: button.title))"
        )

        // 2. t=0.0s AppKit transient y=-37 frame must be strictly ignored.
        let d0 = statusBar.evaluateNotchFit(
            windowFrame: CGRect(x: 0, y: -37, width: 112, height: 37),
            auxRightArea: auxRight
        )
        try assertTrue(
            d0 == .ignoredUnplaced && statusBar.currentRenderedDisplayMode == .rpmAndTemperature && !statusBar.isNotchDegraded,
            "notch-fit: transient y=-37 frame must be ignored"
        )

        // 3. t=0.5s M1 Pro collision degrades .rpmAndTemperature -> .temperature without modifying preferences!
        let d1 = statusBar.evaluateNotchFit(
            windowFrame: CGRect(x: 807, y: 945, width: 112, height: 37),
            auxRightArea: auxRight
        )
        try assertTrue(
            d1 == .degraded(from: .rpmAndTemperature, to: .temperature),
            "notch-fit: collision must degrade .rpmAndTemperature -> .temperature"
        )
        try assertTrue(
            statusBar.currentRenderedDisplayMode == .temperature && statusBar.isNotchDegraded,
            "notch-fit: controller must report rendered=.temperature and notchDegraded=true"
        )
        try assertTrue(
            button.title == " 47°C" && item.length == NSStatusItem.variableLength && button.imagePosition == .imageLeading,
            "notch-fit: degraded .temperature button title mismatch: \(String(reflecting: button.title))"
        )
        try assertTrue(
            vm.preferences.menuBarDisplayMode == .rpmAndTemperature,
            "notch-fit: auto-degradation must NEVER mutate user's saved preferences.menuBarDisplayMode"
        )

        // 4. Verify --debug-statusbar diagnostics report includes all notch-fit fields.
        let report = statusBar.debugDiagnosticsReport(elapsedLabel: "0.5s")
        for token in ["rendered=temperature", "notchDegraded=true", "auxRight=", "availableClearance="] {
            try assertTrue(
                report.contains(token),
                "notch-fit: debugDiagnosticsReport missing '\(token)':\n\(report)"
            )
        }

        // 5. Tighter clearance cascades .temperature -> .iconOnly (squareLength + imageOnly).
        let d2 = statusBar.evaluateNotchFit(
            windowFrame: CGRect(x: 836, y: 945, width: 62, height: 37),
            auxRightArea: auxRight
        )
        try assertTrue(
            d2 == .degraded(from: .temperature, to: .iconOnly)
                && statusBar.currentRenderedDisplayMode == .iconOnly
                && item.length == NSStatusItem.squareLength
                && button.imagePosition == .imageOnly
                && button.title.isEmpty,
            "notch-fit: tight clearance must cascade cleanly to .iconOnly"
        )

        // 6. Hysteresis holds against flapping and promotes once clearance >= 112 + 16.
        let d3 = statusBar.evaluateNotchFit(
            windowFrame: CGRect(x: 848 + 115 - 38, y: 945, width: 38, height: 37),
            auxRightArea: auxRight
        )
        try assertTrue(
            d3 == .recovered(from: .iconOnly, to: .temperature) && button.title == " 47°C",
            "notch-fit: 115pt clearance should recover to .temperature (78pt needed) without jumping to .rpmAndTemperature (128pt needed)"
        )
        let d4 = statusBar.evaluateNotchFit(
            windowFrame: CGRect(x: 848 + 115 - 62, y: 945, width: 62, height: 37),
            auxRightArea: auxRight
        )
        try assertTrue(
            d4 == .unchanged(.temperature),
            "notch-fit: 115pt clearance must hold .temperature due to 16pt hysteresis"
        )
        let d5 = statusBar.evaluateNotchFit(
            windowFrame: CGRect(x: 848 + 135 - 62, y: 945, width: 62, height: 37),
            auxRightArea: auxRight
        )
        try assertTrue(
            d5 == .recovered(from: .temperature, to: .rpmAndTemperature)
                && !statusBar.isNotchDegraded
                && button.title == " 2,450 · 47°C",
            "notch-fit: 135pt clearance must cleanly promote back to .rpmAndTemperature"
        )

        // 7. Moving to a non-notched external display (auxRight == nil) immediately recovers from degradation.
        _ = statusBar.evaluateNotchFit(windowFrame: CGRect(x: 807, y: 945, width: 112, height: 37), auxRightArea: auxRight)
        try assertTrue(statusBar.isNotchDegraded, "notch-fit: expected degraded state before external display move")
        let d6 = statusBar.evaluateNotchFit(windowFrame: CGRect(x: 1200, y: 1416, width: 62, height: 24), auxRightArea: nil)
        try assertTrue(
            d6 == .recovered(from: .temperature, to: .rpmAndTemperature)
                && !statusBar.isNotchDegraded
                && button.title == " 2,450 · 47°C",
            "notch-fit: non-notched external display must immediately recover to user's preferred mode"
        )

        print("PASS [statusbar-notch-fit]: compact '2,450 · 47°C', y=-37 guard, cascade, 16pt hysteresis, external recovery, and diagnostics verified")
    }
}
