import AppKit
import MacFanCurveCore
import Observation
import os
import SwiftUI

extension MenuAndWindowVerifier {
    // MARK: - v1.2.10 Live/Config Observation Split, Spline Memoization, LayoutTag Gating & Service Wiring

    static func verifyV1210PerfOptimizations() async throws {
        try await verifyViewModelLiveVsConfigObservationSplit()
        try await verifyLayoutTagProbeGating()
        try verifyThermalHistorySplineCacheAndQuantization()
        try await verifyWindowVisibilityMenuRefreshAndSleepFlushWiring()
        print("PASS [v1210-perf]: live/config @Observable split, LayoutTagProbe gating, 10s spline memoization, and window/menu/sleep service wiring verified")
    }

    // MARK: - 1. Live Telemetry vs Low-Frequency Config Observation Split

    private static func verifyViewModelLiveVsConfigObservationSplit() async throws {
        let vm = await makeViewModel(scenario: .normal, extraPresets: 1)

        let liveTelemetryChanged = OSAllocatedUnfairLock(initialState: false)
        let cpuAvgChanged = OSAllocatedUnfairLock(initialState: false)
        let batteryAvgChanged = OSAllocatedUnfairLock(initialState: false)
        let snapshotObserved = OSAllocatedUnfairLock(initialState: false)
        let lowFreqChanged = OSAllocatedUnfairLock(initialState: false)

        withObservationTracking {
            _ = vm.liveTelemetry.telemetry
        } onChange: {
            liveTelemetryChanged.withLock { $0 = true }
        }
        withObservationTracking {
            _ = vm.liveTelemetry.categoryState(for: .cpu)?.averageCelsius
        } onChange: {
            cpuAvgChanged.withLock { $0 = true }
        }
        withObservationTracking {
            _ = vm.liveTelemetry.categoryState(for: .battery)?.averageCelsius
        } onChange: {
            batteryAvgChanged.withLock { $0 = true }
        }
        withObservationTracking {
            _ = vm.snapshot
        } onChange: {
            snapshotObserved.withLock { $0 = true }
        }
        withObservationTracking {
            _ = vm.activeSelection
            _ = vm.activePresetID
            _ = vm.helperStatus
            _ = vm.thermalOverride
            _ = vm.isThermalOverrideActive
            _ = vm.conflicts
            _ = vm.lastError
            _ = vm.hardwareProfile
            _ = vm.presets
            _ = vm.preferences
            _ = vm.launchAtLoginState
            _ = vm.selectedDestination
        } onChange: {
            lowFreqChanged.withLock { $0 = true }
        }

        // Apply a CPU-only thermal delta (battery untouched) with identical config state.
        let base = try unwrap(vm.snapshot.telemetry, "v1210-obs: missing initial telemetry")
        let nextSensors = base.thermal.sensors.map { sensor in
            sensor.category == .cpu
                ? ThermalSensorReading(id: sensor.id, name: sensor.name, category: .cpu, celsius: sensor.celsius + 2.5)
                : sensor
        }
        let nextThermal = ThermalSnapshot.from(sensors: nextSensors)
        let now = base.timestamp.addingTimeInterval(2)
        let nextTelemetry = TelemetrySnapshot(
            timestamp: now,
            hardwareModel: base.hardwareModel,
            chipDisplayName: base.chipDisplayName,
            cpuCoreTopologyLabel: base.cpuCoreTopologyLabel,
            fans: base.fans,
            thermal: nextThermal,
            forceTestEnabled: base.forceTestEnabled
        )
        vm.applyIncomingSnapshot(
            MacFanCurveSnapshot(
                telemetry: nextTelemetry,
                thermalHistory: vm.snapshot.thermalHistory,
                thermalHistoryBucketRevision: vm.snapshot.thermalHistoryBucketRevision,
                helperStatus: vm.snapshot.helperStatus,
                activeSelection: vm.snapshot.activeSelection,
                activeCurveStatus: vm.snapshot.activeCurveStatus,
                thermalOverride: vm.snapshot.thermalOverride,
                conflicts: vm.snapshot.conflicts,
                lastError: vm.snapshot.lastError,
                lastUpdated: now
            ),
            profile: vm.hardwareProfile
        )

        try assertTrue(liveTelemetryChanged.withLock { $0 }, "v1210-obs: pure telemetry tick must mutate viewModel.liveTelemetry")
        try assertTrue(cpuAvgChanged.withLock { $0 }, "v1210-obs: CPU-only delta must notify CPU category live state")
        try assertTrue(!batteryAvgChanged.withLock { $0 }, "v1210-obs: CPU-only delta must NOT invalidate unchanged Battery category live state")
        try assertTrue(!snapshotObserved.withLock { $0 }, "v1210-obs: reading non-observed vm.snapshot must NOT subscribe views to 2s ticks")
        try assertTrue(
            !lowFreqChanged.withLock { $0 },
            "v1210-obs: pure telemetry tick must NOT invalidate activeSelection/activePresetID/helperStatus/thermalOverride/conflicts/lastError/hardwareProfile/presets/preferences/launchAtLoginState/selectedDestination"
        )

        // Verify genuine low-frequency changes DO notify observers.
        let selectionChanged = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking { _ = vm.activePresetID } onChange: { selectionChanged.withLock { $0 = true } }
        vm.applyIncomingSnapshot(
            MacFanCurveSnapshot(
                telemetry: nextTelemetry,
                thermalHistory: vm.snapshot.thermalHistory,
                thermalHistoryBucketRevision: vm.snapshot.thermalHistoryBucketRevision,
                helperStatus: vm.snapshot.helperStatus,
                activeSelection: .preset(FanPreset.fullBlastPresetID),
                lastUpdated: now.addingTimeInterval(1)
            ),
            profile: vm.hardwareProfile
        )
        try assertTrue(selectionChanged.withLock { $0 }, "v1210-obs: activeSelection change must notify activePresetID observers")
    }

    // MARK: - 2. LayoutTagProbe Production Gating

    private static func verifyLayoutTagProbeGating() async throws {
        try assertTrue(
            !LayoutTagProbeConfig.defaultEnabled(arguments: ["MacFanCurve"], environment: [:]),
            "v1210-probe: LayoutTagProbeConfig must default to false in production launch"
        )
        try assertTrue(
            !LayoutTagProbeConfig.defaultEnabled(arguments: ["MacFanCurve", "--open-window"], environment: [:]),
            "v1210-probe: --open-window without verifier flags must keep LayoutTagProbe disabled"
        )
        try assertTrue(
            LayoutTagProbeConfig.defaultEnabled(arguments: ["MacFanCurve", "--verify-menu"], environment: [:]),
            "v1210-probe: --verify-menu must enable LayoutTagProbe"
        )
        try assertTrue(
            LayoutTagProbeConfig.defaultEnabled(arguments: ["MacFanCurve", "--render-snapshots", "/tmp"], environment: [:]),
            "v1210-probe: --render-snapshots must enable LayoutTagProbe"
        )
        try assertTrue(
            LayoutTagProbeConfig.defaultEnabled(
                arguments: ["MacFanCurve"],
                environment: ["XCTestConfigurationFilePath": "/tmp/MacFanCurve.xctestconfiguration"]
            ),
            "v1210-probe: XCTestConfigurationFilePath must enable LayoutTagProbe"
        )

        let vm = await makeViewModel(scenario: .normal, extraPresets: 0)
        let previous = LayoutTagProbeConfig.isEnabled
        defer { LayoutTagProbeConfig.isEnabled = previous }

        LayoutTagProbeConfig.isEnabled = false
        let disabledHost = NSHostingView(
            rootView: PreferencesGeneralView(viewModel: vm).frame(width: 580, height: 560)
        )
        let disabledWin = makeOffscreenWindow(contentView: disabledHost, size: NSSize(width: 580, height: 560))
        defer { disabledWin.orderOut(nil) }
        await settleLayout(disabledHost)
        try assertTrue(
            findTaggedView("settings.title", in: disabledHost) == nil
                && findTaggedView("settings.card.startup", in: disabledHost) == nil
                && findTaggedView("settings.device.chip", in: disabledHost) == nil
                && findTaggedView("preset.card", in: disabledHost) == nil,
            "v1210-probe: disabled LayoutTagProbeConfig must mount ZERO tagged PassThroughProbeNSView bridges"
        )

        LayoutTagProbeConfig.isEnabled = true
        let enabledHost = NSHostingView(
            rootView: PreferencesGeneralView(viewModel: vm).frame(width: 580, height: 560)
        )
        let enabledWin = makeOffscreenWindow(contentView: enabledHost, size: NSSize(width: 580, height: 560))
        defer { enabledWin.orderOut(nil) }
        await settleLayout(enabledHost)
        try assertTrue(
            findTaggedView("settings.title", in: enabledHost) != nil
                && findTaggedView("settings.card.startup", in: enabledHost) != nil
                && findTaggedView("settings.device.chip", in: enabledHost) == nil,
            "v1210-probe: enabled LayoutTagProbeConfig must mount tagged probes for verifier checks (and keep removed settings.device.chip absent)"
        )
    }

    // MARK: - 3. ThermalHistoryLineChart 10s Bucket Quantization & Spline Memoization

    private static func verifyThermalHistorySplineCacheAndQuantization() throws {
        let baseEpoch: TimeInterval = 1_700_000_100 // exact 10s boundary
        let committed: [ThermalHistoryPoint] = (0..<12).map { idx in
            ThermalHistoryPoint(
                timestamp: Date(timeIntervalSince1970: baseEpoch - Double(11 - idx) * 10),
                celsius: 44.0 + Double(idx % 4) * 1.2
            )
        }
        let cache = ThermalHistorySplineCache()
        let plotSize = CGSize(width: 440, height: ThermalHistoryLineChart.plotHeight)

        var firstKey: ThermalHistorySplineModelKey?
        var firstGeomKey: ThermalHistorySplineGeometryKey?

        // Simulate 5 sub-10s 2s ticks inside [baseEpoch, baseEpoch + 10s) with in-place live tip updates
        // and unchanged bucketRevision = 7.
        for offset in [0.0, 2.0, 4.0, 6.0, 8.0] {
            var tickPoints = committed
            let tipDate = Date(timeIntervalSince1970: baseEpoch + offset)
            let tipTemp = 45.2 + offset * 0.1
            tickPoints[tickPoints.count - 1] = ThermalHistoryPoint(timestamp: tipDate, celsius: tipTemp)

            let modelRes = cache.resolveModel(
                points: tickPoints,
                currentCelsius: tipTemp,
                referenceDate: tipDate,
                bucketRevision: 7,
                languageCode: "zh-Hans"
            )
            let pathRes = cache.resolvePaths(
                model: modelRes.model,
                modelKey: modelRes.modelKey,
                size: plotSize
            )
            if let expected = firstKey {
                try assertTrue(
                    modelRes.modelKey == expected,
                    "v1210-spline: modelKey drifted on sub-10s 2s tick (offset=\(offset))"
                )
            } else {
                firstKey = modelRes.modelKey
            }
            if let expectedGeom = firstGeomKey {
                try assertTrue(
                    pathRes.geometryKey == expectedGeom,
                    "v1210-spline: geometryKey drifted on sub-10s 2s tick (offset=\(offset))"
                )
            } else {
                firstGeomKey = pathRes.geometryKey
            }
        }
        try assertTrue(
            cache.modelRebuildCount == 1 && cache.pathRebuildCount == 1,
            "v1210-spline: expected exactly 1 model/path build across 5 sub-10s ticks, got model=\(cache.modelRebuildCount), path=\(cache.pathRebuildCount)"
        )

        // Next 10s bucket arrives (bucketRevision increments to 8, new point appended) -> rebuilds once.
        let nextBucketDate = Date(timeIntervalSince1970: baseEpoch + 10.0)
        let nextBucketPoints = committed + [ThermalHistoryPoint(timestamp: nextBucketDate, celsius: 46.8)]
        let nextModel = cache.resolveModel(
            points: nextBucketPoints,
            currentCelsius: 46.8,
            referenceDate: nextBucketDate,
            bucketRevision: 8,
            languageCode: "zh-Hans"
        )
        _ = cache.resolvePaths(model: nextModel.model, modelKey: nextModel.modelKey, size: plotSize)
        try assertTrue(
            nextModel.modelKey != firstKey && cache.modelRebuildCount == 2 && cache.pathRebuildCount == 2,
            "v1210-spline: new 10s bucket must invalidate cache once (model=\(cache.modelRebuildCount), path=\(cache.pathRebuildCount))"
        )

        // Canvas resize -> reuses cached model, rebuilds paths once.
        _ = cache.resolvePaths(
            model: nextModel.model,
            modelKey: nextModel.modelKey,
            size: CGSize(width: 620, height: ThermalHistoryLineChart.plotHeight)
        )
        try assertTrue(
            cache.modelRebuildCount == 2 && cache.pathRebuildCount == 3,
            "v1210-spline: canvas resize must rebuild paths without rebuilding model (model=\(cache.modelRebuildCount), path=\(cache.pathRebuildCount))"
        )

        // Temperature spike breaking outside current yMax -> rescales model & paths cleanly.
        let spikeModel = cache.resolveModel(
            points: nextBucketPoints,
            currentCelsius: 92.5,
            referenceDate: nextBucketDate.addingTimeInterval(2),
            bucketRevision: 8,
            languageCode: "zh-Hans"
        )
        _ = cache.resolvePaths(
            model: spikeModel.model,
            modelKey: spikeModel.modelKey,
            size: CGSize(width: 620, height: ThermalHistoryLineChart.plotHeight)
        )
        try assertTrue(
            spikeModel.model.yMax >= 92.5 && cache.modelRebuildCount == 3 && cache.pathRebuildCount == 4,
            "v1210-spline: out-of-bounds temperature spike must rescale Y bounds and rebuild paths"
        )
    }

    // MARK: - 4. Window Visibility, Menu Instant Refresh & Sleep Flush Wiring

    private static func verifyWindowVisibilityMenuRefreshAndSleepFlushWiring() async throws {
        let spy = SpyFanControlService(wrapping: MockFanControlService(scenario: .auto, enableLiveJitter: false))
        let initial = await spy.currentSnapshot
        let profile = await spy.hardwareProfile
        let vm = MacFanCurveViewModel(service: spy, initialSnapshot: initial, initialHardwareProfile: profile, isDemoMode: true)

        let suiteName = "org.macfancurve.verify.v1210.wiring.\(UUID().uuidString)"
        let defaults = try unwrap(UserDefaults(suiteName: suiteName), "v1210-wiring: failed to create defaults")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = PreferencesWindowController(viewModel: vm, userDefaults: defaults)
        defer { prefs.teardown() }

        prefs.show(destination: .general, headlessForTesting: true)
        let sawShow = await waitUntil(timeout: .seconds(2)) { spy.visibilityEvents == [true] }
        try assertTrue(
            sawShow,
            "v1210-wiring: show() must forward setPreferencesWindowVisible(true), got \(spy.visibilityEvents)"
        )

        // Redundant show while already visible should not duplicate visibility IPC.
        prefs.show(destination: .thermalMonitor, headlessForTesting: true)
        let sawUnexpectedDuplicate = await waitUntil(timeout: .milliseconds(80)) { spy.visibilityEvents.count > 1 }
        try assertTrue(
            !sawUnexpectedDuplicate && spy.visibilityEvents == [true],
            "v1210-wiring: redundant show() while already visible must deduplicate visibility calls, got \(spy.visibilityEvents)"
        )

        prefs.teardown()
        let sawClose = await waitUntil(timeout: .seconds(2)) { spy.visibilityEvents == [true, false] }
        try assertTrue(
            sawClose,
            "v1210-wiring: teardown()/close must forward setPreferencesWindowVisible(false), got \(spy.visibilityEvents)"
        )

        // Status bar menuWillOpen must trigger non-blocking refreshNow() and update open menu items live.
        let statusBar = StatusBarController(viewModel: vm)
        defer { statusBar.teardown() }
        let menu = NSMenu()
        statusBar.menuNeedsUpdate(menu)
        let refreshesBefore = spy.refreshCount
        statusBar.menuWillOpen(menu)
        try assertTrue(statusBar.isMenuOpen, "v1210-wiring: menuWillOpen must mark isMenuOpen = true")
        let sawMenuRefresh = await waitUntil(timeout: .seconds(2)) { spy.refreshCount == refreshesBefore + 1 }
        try assertTrue(
            sawMenuRefresh,
            "v1210-wiring: menuWillOpen must invoke service.refreshNow() (before=\(refreshesBefore), after=\(spy.refreshCount))"
        )
        applySyntheticThermalDelta(vm: vm, step: 1, targetCPUCelsius: 58.0)
        let tempTitleWhileOpen = menu.items.count > 1 ? menu.items[1].title : ""
        try assertTrue(
            tempTitleWhileOpen.contains("58°C"),
            "v1210-wiring: live snapshot arriving while menu is open must refresh temp item in place, got '\(tempTitleWhileOpen)'"
        )
        statusBar.menuDidClose(menu)
        try assertTrue(!statusBar.isMenuOpen, "v1210-wiring: menuDidClose must mark isMenuOpen = false")

        // Workspace sleep notification handler must forward flushHistoryNow().
        let flushesBefore = spy.flushCount
        vm.handleWorkspaceWillSleep()
        let sawSleepFlush = await waitUntil(timeout: .seconds(2)) { spy.flushCount == flushesBefore + 1 }
        try assertTrue(
            sawSleepFlush,
            "v1210-wiring: willSleep handler must invoke service.flushHistoryNow() (before=\(flushesBefore), after=\(spy.flushCount))"
        )
    }
}

/// Lightweight `FanControlService` test double recording v1.2.10 lifecycle hooks.
private final class SpyFanControlService: FanControlService, @unchecked Sendable {
    private struct Counters: Sendable {
        var visibilityEvents: [Bool] = []
        var refreshCount: Int = 0
        var flushCount: Int = 0
    }

    private let base: MockFanControlService
    private let lock = OSAllocatedUnfairLock(initialState: Counters())

    init(wrapping base: MockFanControlService) {
        self.base = base
    }

    var visibilityEvents: [Bool] { lock.withLock { $0.visibilityEvents } }
    var refreshCount: Int { lock.withLock { $0.refreshCount } }
    var flushCount: Int { lock.withLock { $0.flushCount } }

    var presetStore: PresetStore { base.presetStore }
    var preferencesStore: PreferencesStore { base.preferencesStore }
    var currentSnapshot: MacFanCurveSnapshot { get async { await base.currentSnapshot } }
    var hardwareProfile: HardwareProfile { get async { await base.hardwareProfile } }

    func snapshotStream() -> AsyncStream<MacFanCurveSnapshot> { base.snapshotStream() }
    func startMonitoring() async { await base.startMonitoring() }
    func stopMonitoring() async { await base.stopMonitoring() }

    func refreshNow() async {
        lock.withLock { $0.refreshCount += 1 }
        await base.refreshNow()
    }

    func setPreferencesWindowVisible(_ visible: Bool) async {
        lock.withLock { $0.visibilityEvents.append(visible) }
        await base.setPreferencesWindowVisible(visible)
    }

    func flushHistoryNow() async {
        lock.withLock { $0.flushCount += 1 }
        await base.flushHistoryNow()
    }

    func applyPreset(_ preset: FanPreset) async throws { try await base.applyPreset(preset) }
    func applyPreset(id: UUID) async throws { try await base.applyPreset(id: id) }
    func applyCustomTarget(_ target: FanTargetSpec) async throws { try await base.applyCustomTarget(target) }
    func restoreAuto() async throws { try await base.restoreAuto() }
    func applyFullBlast() async throws { try await base.applyFullBlast() }
    func dismissThermalOverrideAndRestoreAuto() async throws { try await base.dismissThermalOverrideAndRestoreAuto() }
    func recheckHelperConnection() async { await base.recheckHelperConnection() }
    func updatePreferences(_ preferences: AppPreferences) async throws { try await base.updatePreferences(preferences) }
    func handleAppWillTerminateSynchronously() { base.handleAppWillTerminateSynchronously() }
}
