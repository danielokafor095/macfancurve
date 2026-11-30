import Foundation
import Testing
import os
@testable import MacFanCurveCore
@testable import SMCKit

private final class StubTelemetryProvider: SMCTelemetryProviding, Sendable {
    let snapshotLock: OSAllocatedUnfairLock<SMCHardwareSnapshot>

    init(socTempC: Double = 56.0, leftRPM: Int = 2400, rightRPM: Int = 2420, isManual: Bool = false) {
        self.snapshotLock = OSAllocatedUnfairLock(
            initialState: SMCHardwareSnapshot(
                hardwareModel: "Mac15,6",
                fans: [
                    SMCFanReading(index: 0, label: "Left side", actualRPM: leftRPM, minRPM: 2317, maxRPM: 6800, targetRPM: leftRPM, isManual: isManual),
                    SMCFanReading(index: 1, label: "Right side", actualRPM: rightRPM, minRPM: 2317, maxRPM: 6800, targetRPM: rightRPM, isManual: isManual),
                ],
                temperatures: [
                    SMCTemperatureReading(id: "TCMb", name: "SoC 核心聚合", kind: .soc, celsius: socTempC),
                    SMCTemperatureReading(id: "Tp05", name: "CPU 性能核", kind: .cpu, celsius: socTempC + 1.5),
                    SMCTemperatureReading(id: "Tg05", name: "GPU 核心", kind: .gpu, celsius: socTempC - 6.0),
                ],
                forceTestEnabled: isManual
            )
        )
    }

    func setTemperature(_ socTempC: Double) {
        snapshotLock.withLock { s in
            s = SMCHardwareSnapshot(
                hardwareModel: s.hardwareModel,
                fans: s.fans,
                temperatures: [
                    SMCTemperatureReading(id: "TCMb", name: "SoC 核心聚合", kind: .soc, celsius: socTempC),
                    SMCTemperatureReading(id: "Tp05", name: "CPU 性能核", kind: .cpu, celsius: socTempC),
                ],
                forceTestEnabled: s.forceTestEnabled
            )
        }
    }

    func hardwareModelIdentifier() -> String { "Mac15,6" }
    func readSnapshot() throws -> SMCHardwareSnapshot { snapshotLock.withLock { $0 } }
}

private final class StubHelperClient: HelperIPCClientProtocol, Sendable {
    struct State: Sendable {
        var installed: Bool
        var helperVersion: String
        var commands: [HelperCommand] = []
        var recordedTimeouts: [Double] = []
        var failNextWriteCount: Int = 0
    }

    let state: OSAllocatedUnfairLock<State>

    init(installed: Bool = true, helperVersion: String = MacFanCurveIdentifiers.helperVersion) {
        self.state = OSAllocatedUnfairLock(initialState: State(installed: installed, helperVersion: helperVersion))
    }

    func isHelperInstalledOnDisk() -> Bool {
        state.withLock { $0.installed }
    }

    func send(_ command: HelperCommand, timeoutSeconds: Double) async throws -> HelperResponse {
        try sendSynchronously(command, timeoutSeconds: timeoutSeconds)
    }

    func sendSynchronously(_ command: HelperCommand, timeoutSeconds: Double) throws -> HelperResponse {
        let (installed, version, shouldFailWrite) = state.withLock { s -> (Bool, String, Bool) in
            s.commands.append(command)
            s.recordedTimeouts.append(timeoutSeconds)
            let isWrite: Bool
            switch command {
            case .setAuto, .setFullBlast, .setTarget: isWrite = true
            case .ping, .getStatus, .heartbeat: isWrite = false
            }
            var fail = false
            if isWrite && s.failNextWriteCount > 0 {
                s.failNextWriteCount -= 1
                fail = true
            }
            return (s.installed, s.helperVersion, fail)
        }
        guard installed else {
            throw FanControlError.helperNotInstalled
        }
        if shouldFailWrite {
            throw FanControlError.smcWriteFailed("模拟临时写入失败")
        }
        let info = HelperDaemonInfo(
            helperVersion: version,
            protocolVersion: MacFanCurveIdentifiers.helperProtocolVersion,
            pid: 999,
            uptimeSeconds: 10,
            manualControlActive: true,
            failsafeLeaseRemainingSeconds: 20
        )
        let reqID = UUID()
        switch command {
        case .ping, .heartbeat:
            return .success(requestID: reqID, payload: .pong(info))
        case .getStatus:
            return .success(requestID: reqID, payload: .status(info: info, fans: []))
        case .setAuto:
            return .success(requestID: reqID, payload: .applied(AppliedFanState(fans: [], manualControlActive: false)))
        case .setFullBlast:
            return .success(requestID: reqID, payload: .applied(AppliedFanState(fans: [], manualControlActive: true, clampedTargets: [0: 6800, 1: 6800])))
        case .setTarget(let spec, _):
            let resolved = spec.resolvedPerFanTargets(for: HardwareProfile.mac15_6Default.fanRanges)
            return .success(requestID: reqID, payload: .applied(AppliedFanState(fans: [], manualControlActive: true, clampedTargets: resolved)))
        }
    }
}

@Suite("FanControlService (Mock & Live)")
struct FanControlServiceTests {
    @Test("MockFanControlService supports all UI preview scenarios and interactive control")
    func mockServiceScenarios() async throws {
        let mock = MockFanControlService(scenario: .readonly)
        let readonlySnap = await mock.currentSnapshot
        #expect(readonlySnap.helperStatus == .notInstalled)
        #expect(readonlySnap.telemetry?.fans.count == 2)

        // Read-only rejects writes cleanly
        do {
            try await mock.applyFullBlast()
            Issue.record("Read-only mode should throw helperNotInstalled")
        } catch let err as FanControlError {
            #expect(err == .helperNotInstalled)
        }

        // Simulate helper installation -> writes now succeed
        await mock.simulateHelperInstall()
        try await mock.applyCustomTarget(.perFan([0: 3600, 1: 4000]))
        let updated = await mock.currentSnapshot
        #expect(updated.helperStatus.canControlFans == true)
        #expect(updated.telemetry?.fans[0].targetRPM == 3600)
        #expect(updated.telemetry?.fans[1].targetRPM == 4000)

        // Verify thermal warning & conflict scenarios expose expected flags
        await mock.setScenario(.thermalWarning)
        let hotSnap = await mock.currentSnapshot
        #expect(hotSnap.isThermalOverrideActive == true)
        #expect(hotSnap.thermalOverrideReason != nil)

        await mock.setScenario(.conflict)
        let conflictSnap = await mock.currentSnapshot
        #expect(conflictSnap.conflictingApps.contains("Macs Fan Control"))
    }

    @Test("LiveFanControlService works read-only without helper and triggers watchdog + quit Auto restore")
    func liveServiceIntegration() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macfancurve-live-svc-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let telemetry = StubTelemetryProvider(socTempC: 58.0)
        let helper = StubHelperClient(installed: false)
        let presetStore = PresetStore(directoryURL: dir, hardwareProfile: .mac15_6Default)
        let prefStore = PreferencesStore(directoryURL: dir)
        let service = LiveFanControlService(
            telemetryProvider: telemetry,
            helperClient: helper,
            presetStore: presetStore,
            preferencesStore: prefStore,
            watchdog: ThermalSafetyWatchdog(minimumHoldSeconds: 0)
        )

        // Synchronous initialSnapshot exposes probed live telemetry immediately after init (no "--" flash)
        #expect(service.initialSnapshot.telemetry?.fans.count == 2)
        #expect(service.initialSnapshot.telemetry?.thermal.primaryTempC == 59.5)
        #expect(service.initialSnapshot.telemetry?.thermal.cpuTempC == 59.5)

        // Rootless read-only telemetry works even when helper is not installed
        await service.refreshNow()
        let roSnap = await service.currentSnapshot
        #expect(roSnap.helperStatus == .notInstalled)
        #expect(roSnap.telemetry?.fans.count == 2)
        #expect(roSnap.telemetry?.thermal.primaryTempC == 59.5)

        // Enable helper and apply custom preset -> sends setTarget with failsafe lease
        helper.state.withLock { $0.installed = true }
        try await service.applyPreset(id: FanPreset.lightSeedPresetID)
        let lastCmd = helper.state.withLock { $0.commands.last }
        if case .setTarget(_, let lease) = lastCmd {
            #expect(lease == MacFanCurveIdentifiers.defaultFailsafeLeaseSeconds)
        } else {
            Issue.record("Expected setTarget command with failsafe lease")
        }

        // Simulate overheating (97°C) -> watchdog overrides to Full Blast
        telemetry.setTemperature(97.0)
        await service.refreshNow()
        let hotSnap = await service.currentSnapshot
        #expect(hotSnap.isThermalOverrideActive == true)
        if case .setFullBlast = helper.state.withLock({ $0.commands.last }) {
            // Expected
        } else {
            Issue.record("Expected watchdog to send setFullBlast")
        }

        // Cool down to 85°C (<= 87°C recovery) -> watchdog recovers previous preset
        telemetry.setTemperature(85.0)
        await service.refreshNow()
        let coolSnap = await service.currentSnapshot
        #expect(coolSnap.isThermalOverrideActive == false)
        #expect(coolSnap.activePresetID == FanPreset.lightSeedPresetID)

        // App quit restores Auto synchronously when restoreAutoOnQuit == true
        service.handleAppWillTerminateSynchronously()
        #expect(helper.state.withLock { $0.commands.last } == .setAuto)
    }

    @Test("LiveFanControlService detects outdated 0.9.0 helper against 1.0.0 (.needsUpdate) and preserves it on writes")
    func detectsOutdatedHelperVersion() async throws {
        #expect(MacFanCurveIdentifiers.helperVersion == "1.0.0")

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macfancurve-ver-svc-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let telemetry = StubTelemetryProvider()
        let helper = StubHelperClient(installed: true, helperVersion: "0.9.0")
        let service = LiveFanControlService(
            telemetryProvider: telemetry,
            helperClient: helper,
            presetStore: PresetStore(directoryURL: dir),
            preferencesStore: PreferencesStore(directoryURL: dir)
        )

        await service.refreshNow()
        let snap = await service.currentSnapshot
        #expect(snap.helperStatus == .needsUpdate(installedVersion: "0.9.0", expectedVersion: "1.0.0"))
        #expect(snap.helperStatus.canControlFans == true)

        // Applying a preset while outdated should succeed and still keep .needsUpdate visible
        try await service.applyPreset(id: FanPreset.lightSeedPresetID)
        let afterWrite = await service.currentSnapshot
        #expect(afterWrite.helperStatus == .needsUpdate(installedVersion: "0.9.0", expectedVersion: "1.0.0"))
    }

    @Test("LiveFanControlService retries failed thermal override write and falls back to Auto if preset deleted")
    func thermalOverrideWriteFailureRetryAndDeletedPresetFallback() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macfancurve-override-edge-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let telemetry = StubTelemetryProvider(socTempC: 55.0)
        let helper = StubHelperClient(installed: true)
        let presetStore = PresetStore(directoryURL: dir, hardwareProfile: .mac15_6Default)
        let prefStore = PreferencesStore(directoryURL: dir)
        let service = LiveFanControlService(
            telemetryProvider: telemetry,
            helperClient: helper,
            presetStore: presetStore,
            preferencesStore: prefStore,
            watchdog: ThermalSafetyWatchdog(minimumHoldSeconds: 0)
        )

        let custom = try presetStore.createPreset(name: "临时低速", mode: .custom(.linked(rpm: 2800)))
        try await service.applyPreset(custom)
        // Verify write command timeout has headroom above 15.0s Apple Silicon SMC handoff unlock window
        let writeTimeout = try #require(helper.state.withLock { $0.recordedTimeouts.last })
        #expect(writeTimeout >= 20.0)

        // Overheat while next write fails transiently -> override must NOT activate falsely
        helper.state.withLock { $0.failNextWriteCount = 1 }
        telemetry.setTemperature(97.0)
        await service.refreshNow()
        let failedSnap = await service.currentSnapshot
        #expect(failedSnap.isThermalOverrideActive == false)
        #expect(failedSnap.lastError != nil)

        // Next poll retries setFullBlast and succeeds
        await service.refreshNow()
        let engagedSnap = await service.currentSnapshot
        #expect(engagedSnap.isThermalOverrideActive == true)

        // Delete the previously active custom preset while overridden, then cool down -> must fall back to Auto
        try presetStore.deletePreset(id: custom.id)
        telemetry.setTemperature(82.0)
        await service.refreshNow()
        let recoveredSnap = await service.currentSnapshot
        #expect(recoveredSnap.isThermalOverrideActive == false)
        #expect(recoveredSnap.activePresetID == FanPreset.autoPresetID)
        #expect(helper.state.withLock { $0.commands.last } == .setAuto)
    }

    @Test("LiveFanControlService throttles periodic conflict scans to 30s while scanning immediately on first poll or SMC drift")
    func conflictScanThrottlingAndImmediateDriftScan() async throws {
        final class CountingProcessInspector: ProcessInspecting, Sendable {
            struct State: Sendable {
                var calls = 0
                var processes: [RunningProcessSnapshot]
            }
            let state: OSAllocatedUnfairLock<State>
            init(processes: [RunningProcessSnapshot]) {
                self.state = OSAllocatedUnfairLock(initialState: State(processes: processes))
            }
            var callCount: Int { state.withLock { $0.calls } }
            func runningProcesses() -> [RunningProcessSnapshot] {
                state.withLock { s in s.calls += 1; return s.processes }
            }
        }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macfancurve-conflict-throttle-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let telemetry = StubTelemetryProvider(socTempC: 55.0, leftRPM: 2400, rightRPM: 2400, isManual: false)
        let helper = StubHelperClient(installed: true)
        let inspector = CountingProcessInspector(processes: [
            RunningProcessSnapshot(pid: 501, name: "Macs Fan Control", executablePath: "/Applications/Macs Fan Control.app/Contents/MacOS/Macs Fan Control"),
        ])
        let service = LiveFanControlService(
            telemetryProvider: telemetry,
            helperClient: helper,
            presetStore: PresetStore(directoryURL: dir, hardwareProfile: .mac15_6Default),
            preferencesStore: PreferencesStore(directoryURL: dir),
            conflictDetector: ConflictDetector(processInspector: inspector, selfPID: 100)
        )

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        // First periodic poll scans immediately
        await service.pollOnce(forceHelperCheck: false, now: t0)
        #expect(inspector.callCount == 1)
        #expect(await service.currentSnapshot.conflictingApps == ["Macs Fan Control"])

        // Polls within 30s reuse cached conflicts without rescanning
        await service.pollOnce(forceHelperCheck: false, now: t0.addingTimeInterval(2))
        await service.pollOnce(forceHelperCheck: false, now: t0.addingTimeInterval(14))
        await service.pollOnce(forceHelperCheck: false, now: t0.addingTimeInterval(29))
        #expect(inspector.callCount == 1)
        #expect(await service.currentSnapshot.conflictingApps == ["Macs Fan Control"])

        // At +30s, periodic scan refreshes process list
        inspector.state.withLock { $0.processes = [] }
        await service.pollOnce(forceHelperCheck: false, now: t0.addingTimeInterval(30))
        #expect(inspector.callCount == 2)
        #expect(await service.currentSnapshot.conflicts.isEmpty)

        // Apply manual target while observed SMC fans stay in Auto -> 2nd consecutive poll triggers SMC drift & immediate process scan inside 30s window!
        try await service.applyCustomTarget(.linked(rpm: 4500))
        inspector.state.withLock {
            $0.processes = [RunningProcessSnapshot(pid: 502, name: "TGProHelper", executablePath: "/Library/PrivilegedHelperTools/TGProHelper")]
        }
        await service.pollOnce(forceHelperCheck: false, now: t0.addingTimeInterval(32))
        #expect(inspector.callCount == 2) // 1st drift sample -> still within hysteresis
        await service.pollOnce(forceHelperCheck: false, now: t0.addingTimeInterval(34))
        #expect(inspector.callCount == 3) // 2nd consecutive drift -> immediate process scan!
        let driftSnap = await service.currentSnapshot
        #expect(driftSnap.conflicts.contains { $0.processName == "TGProHelper" })
        #expect(driftSnap.conflicts.contains { if case .smcStateDrift = $0.source { return true }; return false })
    }

    @Test("LiveFanControlService throttles manual-mode helper heartbeats to >=5s while sending write commands immediately")
    func manualModeHeartbeatThrottlingAndImmediateWrites() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macfancurve-hb-throttle-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let telemetry = StubTelemetryProvider(socTempC: 55.0, leftRPM: 4000, rightRPM: 4000, isManual: true)
        let helper = StubHelperClient(installed: true)
        let service = LiveFanControlService(
            telemetryProvider: telemetry,
            helperClient: helper,
            presetStore: PresetStore(directoryURL: dir, hardwareProfile: .mac15_6Default),
            preferencesStore: PreferencesStore(directoryURL: dir)
        )

        func heartbeatCount() -> Int {
            helper.state.withLock { s in
                s.commands.filter { if case .heartbeat = $0 { return true }; return false }.count
            }
        }

        // Apply manual custom target -> sends immediate .setTarget with 20s failsafe lease and resets heartbeat timestamp
        try await service.applyCustomTarget(.linked(rpm: 4000))
        let applyBase = Date()
        #expect(heartbeatCount() == 0)

        // Periodic 2s and 4s polls must NOT send redundant heartbeats
        await service.pollOnce(forceHelperCheck: false, now: applyBase.addingTimeInterval(2.0))
        await service.pollOnce(forceHelperCheck: false, now: applyBase.addingTimeInterval(4.0))
        #expect(heartbeatCount() == 0)

        // At +5.5s (>= 5.0s vs 20s lease = ~4x safety margin), periodic poll sends heartbeat with 20s lease
        await service.pollOnce(forceHelperCheck: false, now: applyBase.addingTimeInterval(5.5))
        #expect(heartbeatCount() == 1)
        if case .heartbeat(let lease) = helper.state.withLock({ $0.commands.last }) {
            #expect(lease == MacFanCurveIdentifiers.defaultFailsafeLeaseSeconds)
        } else {
            Issue.record("Expected throttled .heartbeat at +5.5s")
        }

        // Next 2s and 4s polls after heartbeat stay throttled; +5.5s later sends second heartbeat
        await service.pollOnce(forceHelperCheck: false, now: applyBase.addingTimeInterval(7.5))
        await service.pollOnce(forceHelperCheck: false, now: applyBase.addingTimeInterval(9.5))
        #expect(heartbeatCount() == 1)

        await service.pollOnce(forceHelperCheck: false, now: applyBase.addingTimeInterval(11.0))
        #expect(heartbeatCount() == 2)

        // Mode change (Full Blast & System Auto) sends immediately and resets heartbeat timer
        try await service.applyFullBlast()
        if case .setFullBlast(let lease) = helper.state.withLock({ $0.commands.last }) {
            #expect(lease == MacFanCurveIdentifiers.defaultFailsafeLeaseSeconds)
        } else {
            Issue.record("Expected immediate .setFullBlast")
        }
        await service.pollOnce(forceHelperCheck: false, now: Date().addingTimeInterval(2.0))
        #expect(heartbeatCount() == 2)

        try await service.restoreAuto()
        #expect(helper.state.withLock { $0.commands.last } == .setAuto)
    }
}
