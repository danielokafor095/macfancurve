import Foundation
import Testing
import os
@testable import MacFanCurveCore
@testable import SMCKit

/// Recording telemetry provider that captures every requested `SMCThermalReadMode` and timestamp.
private final class AdaptiveTestTelemetryProvider: SMCTelemetryProviding, Sendable {
    struct State: Sendable {
        var cpuTempC: Double
        var gpuTempC: Double
        var storageTempC: Double
        var requestedModes: [SMCThermalReadMode] = []
    }

    let state: OSAllocatedUnfairLock<State>
    let hasFans: Bool
    let chip: AppleSiliconChipInfo

    init(cpuTempC: Double = 52.0, gpuTempC: Double = 44.0, storageTempC: Double = 35.0, hasFans: Bool = true) {
        self.state = OSAllocatedUnfairLock(initialState: State(cpuTempC: cpuTempC, gpuTempC: gpuTempC, storageTempC: storageTempC))
        self.hasFans = hasFans
        self.chip = AppleSiliconChipInfo.parse(
            brandString: hasFans ? "Apple M3 Pro" : "Apple M3",
            modelIdentifier: hasFans ? "Mac15,6" : "Mac15,12",
            cpuCoreTopologyLabel: hasFans ? "5P + 6E" : "4P + 4E"
        )
    }

    var requestedModes: [SMCThermalReadMode] {
        state.withLock { $0.requestedModes }
    }

    func clearRecordedModes() {
        state.withLock { $0.requestedModes.removeAll() }
    }

    func setTemperatures(cpu: Double, gpu: Double? = nil, storage: Double? = nil) {
        state.withLock { s in
            s.cpuTempC = cpu
            if let gpu { s.gpuTempC = gpu }
            if let storage { s.storageTempC = storage }
        }
    }

    func hardwareModelIdentifier() -> String { chip.modelIdentifier }
    func chipInfo() -> AppleSiliconChipInfo { chip }

    func readSnapshot() throws -> SMCHardwareSnapshot {
        try readSnapshot(mode: .full)
    }

    func readSnapshot(mode: SMCThermalReadMode) throws -> SMCHardwareSnapshot {
        let current = state.withLock { s -> (Double, Double, Double) in
            s.requestedModes.append(mode)
            return (s.cpuTempC, s.gpuTempC, s.storageTempC)
        }
        let fans: [SMCFanReading] = hasFans
            ? [
                SMCFanReading(index: 0, label: "Left side", actualRPM: 2400, minRPM: 2317, maxRPM: 6800, targetRPM: 2400, isManual: false),
                SMCFanReading(index: 1, label: "Right side", actualRPM: 2420, minRPM: 2317, maxRPM: 6800, targetRPM: 2420, isManual: false),
            ]
            : []
        return SMCHardwareSnapshot(
            hardwareModel: chip.modelIdentifier,
            chipDisplayName: chip.chipDisplayName,
            fans: fans,
            temperatures: [
                SMCTemperatureReading(id: "Tp04", name: "P-Core 1", kind: .cpu, celsius: current.0),
                SMCTemperatureReading(id: "Tg00", name: "GPU 1", kind: .gpu, celsius: current.1),
                SMCTemperatureReading(id: "TH0a", name: "SSD A", kind: .storage, celsius: current.2),
                SMCTemperatureReading(id: "TB0T", name: "Battery 1", kind: .battery, celsius: 30.0),
            ],
            forceTestEnabled: hasFans ? false : nil
        )
    }
}

private final class AdaptiveTestHelperClient: HelperIPCClientProtocol, Sendable {
    struct State: Sendable {
        var connected: Bool = true
        var commands: [HelperCommand] = []
    }

    let state = OSAllocatedUnfairLock(initialState: State())

    func isHelperInstalledOnDisk() -> Bool { true }
    var commands: [HelperCommand] { state.withLock { $0.commands } }
    func clearCommands() { state.withLock { $0.commands.removeAll() } }

    func pingCount() -> Int {
        state.withLock { s in s.commands.filter { if case .ping = $0 { return true }; return false }.count }
    }

    func heartbeatCount() -> Int {
        state.withLock { s in s.commands.filter { if case .heartbeat = $0 { return true }; return false }.count }
    }

    func send(_ command: HelperCommand, timeoutSeconds: Double) async throws -> HelperResponse {
        try sendSynchronously(command, timeoutSeconds: timeoutSeconds)
    }

    func sendSynchronously(_ command: HelperCommand, timeoutSeconds: Double) throws -> HelperResponse {
        let connected = state.withLock { s -> Bool in
            s.commands.append(command)
            return s.connected
        }
        guard connected else {
            throw FanControlError.helperUnavailable("disconnected")
        }
        let info = HelperDaemonInfo(
            helperVersion: MacFanCurveIdentifiers.helperVersion,
            protocolVersion: MacFanCurveIdentifiers.helperProtocolVersion,
            pid: 4242,
            uptimeSeconds: 100,
            manualControlActive: false,
            failsafeLeaseRemainingSeconds: nil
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

private struct EmptyAdaptiveProcessInspector: ProcessInspecting {
    func runningProcesses() -> [RunningProcessSnapshot] { [] }
}

@Suite("LiveFanControlService v1.2.10 Adaptive Polling, Auto Ping Removal, Wakeup & History Flush")
struct LiveServiceAdaptivePollingTests {
    private func makeTempDir(_ suffix: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("macfancurve-adaptive-\(suffix)-\(UUID().uuidString)", isDirectory: true)
    }

    @Test("Auto mode stops periodic 5s .ping calls, probes on startup/window-open/explicit check, and preserves manual >=5s heartbeats")
    func autoStopsPeriodicPingWhileManualPreservesHeartbeats() async throws {
        let dir = makeTempDir("auto-ping")
        defer { try? FileManager.default.removeItem(at: dir) }

        let telemetry = AdaptiveTestTelemetryProvider()
        let helper = AdaptiveTestHelperClient()
        let service = LiveFanControlService(
            telemetryProvider: telemetry,
            helperClient: helper,
            presetStore: PresetStore(directoryURL: dir, hardwareProfile: .mac15_6Default),
            preferencesStore: PreferencesStore(directoryURL: dir),
            conflictDetector: ConflictDetector(processInspector: EmptyAdaptiveProcessInspector())
        )

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        // Initial poll probes helper once
        await service.pollOnce(forceHelperCheck: false, now: t0)
        #expect(helper.pingCount() == 1)

        // Periodic Auto polls across +10s, +30s, +120s, +600s MUST send ZERO additional .ping IPC calls!
        for offset in [10.0, 20.0, 30.0, 60.0, 120.0, 600.0] {
            await service.pollOnce(forceHelperCheck: false, now: t0.addingTimeInterval(offset))
        }
        #expect(helper.pingCount() == 1)
        #expect(helper.heartbeatCount() == 0)

        // Explicit recheckHelperConnection() still probes immediately
        await service.recheckHelperConnection()
        #expect(helper.pingCount() == 2)

        // Opening Preferences window right after fresh probe (within 30s while connected) skips redundant .ping
        await service.setPreferencesWindowVisible(true)
        #expect(helper.pingCount() == 2)

        // Closing window, marking helper disconnected, then reopening probes immediately!
        await service.setPreferencesWindowVisible(false)
        helper.state.withLock { $0.connected = false }
        await service.recheckHelperConnection() // transitions status to .disconnected
        let pingsBeforeReopen = helper.pingCount()
        helper.state.withLock { $0.connected = true }
        await service.setPreferencesWindowVisible(true)
        #expect(helper.pingCount() == pingsBeforeReopen + 1)
        #expect(await service.currentSnapshot.helperStatus.canControlFans == true)

        // Switching to Manual mode preserves exact >=5s failsafe lease heartbeats
        try await service.applyCustomTarget(.linked(rpm: 3600))
        let manualBase = Date()
        let hbBefore = helper.heartbeatCount()
        await service.pollOnce(forceHelperCheck: false, now: manualBase.addingTimeInterval(2.0))
        await service.pollOnce(forceHelperCheck: false, now: manualBase.addingTimeInterval(4.0))
        #expect(helper.heartbeatCount() == hbBefore)
        await service.pollOnce(forceHelperCheck: false, now: manualBase.addingTimeInterval(5.5))
        #expect(helper.heartbeatCount() == hbBefore + 1)
    }

    @Test("Adaptive schedule switches between 10s idle Auto, 2s tiered Curve/Manual/menuBarText, and 2s full open-window polling")
    func adaptivePollingScheduleAndTieredThermalReads() async throws {
        let dir = makeTempDir("schedule")
        defer { try? FileManager.default.removeItem(at: dir) }

        let telemetry = AdaptiveTestTelemetryProvider()
        let helper = AdaptiveTestHelperClient()
        let presetStore = PresetStore(directoryURL: dir, hardwareProfile: .mac15_6Default)
        let prefStore = PreferencesStore(directoryURL: dir)
        let service = LiveFanControlService(
            telemetryProvider: telemetry,
            helperClient: helper,
            presetStore: presetStore,
            preferencesStore: prefStore,
            conflictDetector: ConflictDetector(processInspector: EmptyAdaptiveProcessInspector())
        )

        // 1. Closed + Auto + iconOnly -> 10s interval, 1s tolerance, .full reads
        let idleSchedule = await service.currentPollingSchedule()
        #expect(idleSchedule == AdaptivePollingSchedule(intervalSeconds: 10.0, tolerance: .seconds(1), isIdleAutoMode: true))
        telemetry.clearRecordedModes()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        await service.pollOnce(forceHelperCheck: false, now: t0)
        await service.pollOnce(forceHelperCheck: false, now: t0.addingTimeInterval(10))
        #expect(telemetry.requestedModes == [.full, .full])

        // 2. Closed + Auto + menuBarDisplayMode == .temperature -> 2s active interval, 300ms tolerance, tiered reads (4 essential + 1 full)
        var prefs = prefStore.preferences
        prefs.menuBarDisplayMode = .temperature
        try await service.updatePreferences(prefs)
        let textBarSchedule = await service.currentPollingSchedule()
        #expect(textBarSchedule == AdaptivePollingSchedule(intervalSeconds: 2.0, tolerance: .milliseconds(300), isIdleAutoMode: false))

        telemetry.clearRecordedModes()
        // Sync baseline full read at t1, then pump 5 consecutive 2s ticks
        let t1 = t0.addingTimeInterval(100)
        await service.pollOnce(forceHelperCheck: false, now: t1, forcedReadMode: .full)
        telemetry.clearRecordedModes()
        for step in 1...5 {
            await service.pollOnce(forceHelperCheck: false, now: t1.addingTimeInterval(Double(step * 2)))
        }
        #expect(telemetry.requestedModes == [.essential, .essential, .essential, .essential, .full])

        // 3. Closed + iconOnly + SSD Curve -> 2s active interval, .essential(additionalKinds: [.storage]) on 2s ticks + .full on 5th tick
        prefs.menuBarDisplayMode = .iconOnly
        try await service.updatePreferences(prefs)
        let ssdCurve = FanCurveSpec(sensorSource: .storageAverage, points: FanCurveSpec.balancedDefault.points)
        let ssdPreset = try presetStore.createPreset(name: "SSD Curve", mode: .curve(ssdCurve))
        try await service.applyPreset(ssdPreset)
        let curveSchedule = await service.currentPollingSchedule()
        #expect(curveSchedule == AdaptivePollingSchedule(intervalSeconds: 2.0, tolerance: .milliseconds(300), isIdleAutoMode: false))

        let t2 = t1.addingTimeInterval(100)
        await service.pollOnce(forceHelperCheck: false, now: t2, forcedReadMode: .full)
        telemetry.clearRecordedModes()
        for step in 1...5 {
            await service.pollOnce(forceHelperCheck: false, now: t2.addingTimeInterval(Double(step * 2)))
        }
        let expectedSSD: SMCThermalReadMode = .essential(additionalKinds: [.storage])
        #expect(telemetry.requestedModes == [expectedSSD, expectedSSD, expectedSSD, expectedSSD, .full])

        // 4. Open window -> 2s active interval, .full on EVERY tick
        await service.setPreferencesWindowVisible(true)
        let openSchedule = await service.currentPollingSchedule()
        #expect(openSchedule == AdaptivePollingSchedule(intervalSeconds: 2.0, tolerance: .milliseconds(300), isIdleAutoMode: false))
        telemetry.clearRecordedModes()
        for step in 1...3 {
            await service.pollOnce(forceHelperCheck: false, now: t2.addingTimeInterval(Double(20 + step * 2)))
        }
        #expect(telemetry.requestedModes == [.full, .full, .full])

        // 5. Fanless MacBook Air also enters 10s idle Auto polling when closed + iconOnly
        let airDir = makeTempDir("air-idle")
        defer { try? FileManager.default.removeItem(at: airDir) }
        let airService = LiveFanControlService(
            telemetryProvider: AdaptiveTestTelemetryProvider(hasFans: false),
            helperClient: AdaptiveTestHelperClient(),
            storageDirectoryURL: airDir
        )
        let airIdle = await airService.currentPollingSchedule()
        #expect(airIdle == AdaptivePollingSchedule(intervalSeconds: 10.0, tolerance: .seconds(1), isIdleAutoMode: true))
    }

    @Test("Wakes idle 10s sleep immediately on setPreferencesWindowVisible(true), refreshNow(), and preset switch")
    func immediateWakeupFromIdle10sSleep() async throws {
        let dir = makeTempDir("wakeup")
        defer { try? FileManager.default.removeItem(at: dir) }

        let telemetry = AdaptiveTestTelemetryProvider()
        let helper = AdaptiveTestHelperClient()
        let prefStore = PreferencesStore(directoryURL: dir)
        _ = try prefStore.update { $0.pollingIntervalSeconds = 1.0 }
        let service = LiveFanControlService(
            telemetryProvider: telemetry,
            helperClient: helper,
            presetStore: PresetStore(directoryURL: dir, hardwareProfile: .mac15_6Default),
            preferencesStore: prefStore,
            conflictDetector: ConflictDetector(processInspector: EmptyAdaptiveProcessInspector())
        )

        func waitForParkedSleep(after previousToken: UInt64, timeout: Duration = .seconds(2)) async -> (token: UInt64, isParked: Bool) {
            let deadline = ContinuousClock.now.advanced(by: timeout)
            while !Task.isCancelled && ContinuousClock.now < deadline {
                let token = await service.sleepToken
                let isParked = await service.sleepTask != nil
                if token > previousToken && isParked {
                    return (token, true)
                }
                do {
                    try await Task.sleep(for: .milliseconds(10))
                } catch {
                    break
                }
            }
            return (await service.sleepToken, await service.sleepTask != nil)
        }

        await service.startMonitoring()
        defer { Task { await service.stopMonitoring() } }

        // Wait deterministically until the loop is parked inside its 10s idle Auto sleep.
        let initialSleep = await waitForParkedSleep(after: 0)
        #expect(initialSleep.token >= 1 && initialSleep.isParked)
        telemetry.clearRecordedModes()

        // 1. Opening window wakes immediately (< 2s, vs 10s idle sleep) with a .full refresh!
        let openStart = ContinuousClock.now
        await service.setPreferencesWindowVisible(true)
        let openElapsed = openStart.duration(to: ContinuousClock.now)
        #expect(openElapsed < .seconds(2))
        #expect(telemetry.requestedModes.first == .full)

        // 2. Close window -> back into 10s idle sleep; refreshNow() wakes immediately with .full refresh!
        let tokenBeforeClose = await service.sleepToken
        await service.setPreferencesWindowVisible(false)
        let idleAfterClose = await waitForParkedSleep(after: tokenBeforeClose)
        #expect(idleAfterClose.token > tokenBeforeClose && idleAfterClose.isParked)
        telemetry.clearRecordedModes()

        let refreshStart = ContinuousClock.now
        await service.refreshNow()
        let refreshElapsed = refreshStart.duration(to: ContinuousClock.now)
        #expect(refreshElapsed < .seconds(2))
        #expect(telemetry.requestedModes.first == .full)

        // 3. Switching from Auto to Manual while closed breaks 10s idle sleep so active 1s tick fires well before 10s!
        let idleAfterRefresh = await waitForParkedSleep(after: idleAfterClose.token)
        #expect(idleAfterRefresh.token > idleAfterClose.token && idleAfterRefresh.isParked)
        telemetry.clearRecordedModes()
        try await service.applyCustomTarget(.linked(rpm: 3800))
        // Wait up to 4.0s (well under 10s idle) for the active 1s loop (tolerance 300ms) to fire at least one periodic tick.
        var sawPeriodicTick = false
        for _ in 0..<80 {
            if telemetry.requestedModes.contains(where: { $0 == .essential || $0 == .full }) {
                sawPeriodicTick = true
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(sawPeriodicTick, "Expected active poll loop to wake immediately after switching out of idle 10s Auto mode")

        await service.stopMonitoring()
    }

    @Test("Closed window reuses ThermalHistorySnapshot across sub-10s ticks, emits fresh history on window open, and flushHistoryNow() persists inside 300s window")
    func closedWindowHistoryReuseAndFlushHistoryNow() async throws {
        let dir = makeTempDir("history-flush")
        defer { try? FileManager.default.removeItem(at: dir) }

        let telemetry = AdaptiveTestTelemetryProvider(cpuTempC: 50.0)
        let helper = AdaptiveTestHelperClient()
        let prefStore = PreferencesStore(directoryURL: dir)
        _ = try prefStore.update { $0.menuBarDisplayMode = .temperature }
        let service = LiveFanControlService(
            telemetryProvider: telemetry,
            helperClient: helper,
            presetStore: PresetStore(directoryURL: dir, hardwareProfile: .mac15_6Default),
            preferencesStore: prefStore,
            conflictDetector: ConflictDetector(processInspector: EmptyAdaptiveProcessInspector())
        )

        // Service init recorded sample #1; first periodic poll appends sample #2 (live tip) -> baseline rev
        try await Task.sleep(for: .milliseconds(15))
        await service.pollOnce(forceHelperCheck: false)
        let baselineSnap = await service.currentSnapshot
        let baselineRev = baselineSnap.thermalHistoryBucketRevision

        // Sub-10s tick while window is closed: internal buffer records 61°C, but published history reuses cached snapshot!
        try await Task.sleep(for: .milliseconds(15))
        telemetry.setTemperatures(cpu: 61.0)
        await service.pollOnce(forceHelperCheck: false)
        let closedTickSnap = await service.currentSnapshot
        #expect(closedTickSnap.thermalHistoryBucketRevision == baselineRev)
        #expect(closedTickSnap.thermalHistory == baselineSnap.thermalHistory)
        #expect(abs((closedTickSnap.telemetry?.thermal.cpuTempC ?? 0) - 61.0) < 0.001)
        // Internal ThermalHistoryStore still recorded 61°C even though published snapshot reused cache
        #expect(abs((service.thermalHistoryStore.points(for: .cpu).last?.celsius ?? 0) - 61.0) < 0.001)

        // Opening Preferences window immediately emits fresh history including latest live tip (even within the same 10s bucket)
        try await Task.sleep(for: .milliseconds(15))
        telemetry.setTemperatures(cpu: 62.5)
        await service.setPreferencesWindowVisible(true)
        let openSnap = await service.currentSnapshot
        #expect(openSnap.thermalHistoryBucketRevision == baselineRev)
        #expect(abs((openSnap.thermalHistory[.cpu]?.last?.celsius ?? 0) - 62.5) < 0.001)

        // flushHistoryNow() persists latest data to disk immediately even within the 300s default persist interval
        await service.flushHistoryNow()
        let historyFile = dir.appendingPathComponent(ThermalHistoryStore.defaultFileName)
        #expect(FileManager.default.fileExists(atPath: historyFile.path))
        let reloaded = ThermalHistoryStore(fileURL: historyFile)
        #expect(abs((reloaded.points(for: .cpu).last?.celsius ?? 0) - 62.5) < 0.001)
    }
}
