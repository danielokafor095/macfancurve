import Foundation
import Testing
import os
@testable import MacFanCurveCore
@testable import SMCKit

private final class MutableTelemetryStub: SMCTelemetryProviding, Sendable {
    struct State: Sendable {
        var cpuTempC: Double
        var fanRPM: Int
        var fanIsManual: Bool
    }

    let state: OSAllocatedUnfairLock<State>

    init(cpuTempC: Double = 52.0, fanRPM: Int = 2800, fanIsManual: Bool = false) {
        self.state = OSAllocatedUnfairLock(initialState: State(cpuTempC: cpuTempC, fanRPM: fanRPM, fanIsManual: fanIsManual))
    }

    func update(cpuTempC: Double? = nil, fanRPM: Int? = nil, fanIsManual: Bool? = nil) {
        state.withLock { s in
            if let cpuTempC { s.cpuTempC = cpuTempC }
            if let fanRPM { s.fanRPM = fanRPM }
            if let fanIsManual { s.fanIsManual = fanIsManual }
        }
    }

    func hardwareModelIdentifier() -> String { "Mac15,6" }

    func readSnapshot() throws -> SMCHardwareSnapshot {
        let s = state.withLock { $0 }
        return SMCHardwareSnapshot(
            hardwareModel: "Mac15,6",
            chipDisplayName: "M3 Pro",
            fans: [
                SMCFanReading(index: 0, label: "Left side", actualRPM: s.fanRPM, minRPM: 2317, maxRPM: 6800, targetRPM: s.fanRPM, isManual: s.fanIsManual),
                SMCFanReading(index: 1, label: "Right side", actualRPM: s.fanRPM, minRPM: 2317, maxRPM: 6800, targetRPM: s.fanRPM, isManual: s.fanIsManual),
            ],
            temperatures: [
                SMCTemperatureReading(id: "Tp04", name: "P-Core 1", kind: .cpu, celsius: s.cpuTempC),
                SMCTemperatureReading(id: "Tg00", name: "GPU 1", kind: .gpu, celsius: s.cpuTempC - 4.0),
            ],
            forceTestEnabled: s.fanIsManual
        )
    }
}

/// Async-controllable `HelperIPCClientProtocol` stub allowing tests to pause an in-flight apply command
/// right at `helperClient.send(...)` and inject deterministic SMC `0x82` failures.
private final class ControlledHelperClientStub: HelperIPCClientProtocol, Sendable {
    struct State: Sendable {
        var commands: [HelperCommand] = []
        var nextWriteError: Error? = nil
        var pauseNextWrite: Bool = false
        var pausedWriteStarted: CheckedContinuation<Void, Never>? = nil
        var pausedWriteRelease: CheckedContinuation<Void, Never>? = nil
    }

    let state = OSAllocatedUnfairLock(initialState: State())

    func isHelperInstalledOnDisk() -> Bool { true }
    var commands: [HelperCommand] { state.withLock { $0.commands } }
    func clearCommands() { state.withLock { $0.commands.removeAll() } }

    func armPauseForNextWrite() {
        state.withLock { $0.pauseNextWrite = true }
    }

    func waitUntilWriteEntered() async {
        await withCheckedContinuation { cont in
            let alreadyWaiting = state.withLock { s -> Bool in
                if s.pausedWriteRelease != nil { return true }
                s.pausedWriteStarted = cont
                return false
            }
            if alreadyWaiting { cont.resume() }
        }
    }

    func releasePausedWrite() {
        let release = state.withLock { s -> CheckedContinuation<Void, Never>? in
            let r = s.pausedWriteRelease
            s.pausedWriteRelease = nil
            return r
        }
        release?.resume()
    }

    func send(_ command: HelperCommand, timeoutSeconds: Double) async throws -> HelperResponse {
        let shouldPause: Bool = state.withLock { s in
            let isWrite: Bool
            switch command {
            case .setAuto, .setFullBlast, .setTarget: isWrite = true
            case .ping, .getStatus, .heartbeat: isWrite = false
            }
            if isWrite && s.pauseNextWrite {
                s.pauseNextWrite = false
                return true
            }
            return false
        }

        if shouldPause {
            await withCheckedContinuation { (releaseCont: CheckedContinuation<Void, Never>) in
                let waiter = state.withLock { s -> CheckedContinuation<Void, Never>? in
                    s.pausedWriteRelease = releaseCont
                    let w = s.pausedWriteStarted
                    s.pausedWriteStarted = nil
                    return w
                }
                waiter?.resume()
            }
        }

        return try sendSynchronously(command, timeoutSeconds: timeoutSeconds)
    }

    func sendSynchronously(_ command: HelperCommand, timeoutSeconds: Double) throws -> HelperResponse {
        let injectedError: Error? = state.withLock { s in
            s.commands.append(command)
            switch command {
            case .setAuto, .setFullBlast, .setTarget:
                let err = s.nextWriteError
                s.nextWriteError = nil
                return err
            case .ping, .getStatus, .heartbeat:
                return nil
            }
        }
        if let injectedError {
            throw injectedError
        }

        let info = HelperDaemonInfo(
            helperVersion: MacFanCurveIdentifiers.helperVersion,
            protocolVersion: MacFanCurveIdentifiers.helperProtocolVersion,
            pid: 5150,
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

private final class MutableProcessInspector: ProcessInspecting, Sendable {
    struct State: Sendable {
        var scanCount = 0
        var processes: [RunningProcessSnapshot] = []
    }
    let state = OSAllocatedUnfairLock(initialState: State())
    var scanCount: Int { state.withLock { $0.scanCount } }
    func setProcesses(_ list: [RunningProcessSnapshot]) { state.withLock { $0.processes = list } }
    func runningProcesses() -> [RunningProcessSnapshot] {
        state.withLock { s in s.scanCount += 1; return s.processes }
    }
}

@Suite("LiveFanControlService v1.2.11 Re-Entrancy Guard & Immediate 0x82 Conflict Detection")
struct LiveServiceReentrancyAndConflictTests {
    private func makeTempDir(_ suffix: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("macfancurve-reentrancy-\(suffix)-\(UUID().uuidString)", isDirectory: true)
    }

    @Test("pollOnce skips curve stepping, manual drift checks, and heartbeats while applySelection is in flight")
    func pollOnceSkipsCurveDriftAndHeartbeatDuringInFlightApply() async throws {
        let dir = makeTempDir("in-flight")
        defer { try? FileManager.default.removeItem(at: dir) }

        let telemetry = MutableTelemetryStub(cpuTempC: 50.0, fanRPM: 3000, fanIsManual: true)
        let helper = ControlledHelperClientStub()
        let inspector = MutableProcessInspector()
        let service = LiveFanControlService(
            telemetryProvider: telemetry,
            helperClient: helper,
            presetStore: PresetStore(directoryURL: dir, hardwareProfile: .mac15_6Default),
            preferencesStore: PreferencesStore(directoryURL: dir),
            conflictDetector: ConflictDetector(processInspector: inspector, selfPID: 100)
        )

        // Activate balanced thermal curve first.
        try await service.applyPreset(id: FanPreset.balancedSeedPresetID)
        let curveAppliedAt = Date()
        helper.clearCommands()

        // Pause the next apply command (switching from Curve -> Full Blast) mid-IPC.
        helper.armPauseForNextWrite()
        let applyTask = Task {
            try await service.applyFullBlast()
        }
        await helper.waitUntilWriteEntered()

        // Simulate conditions that would normally fire curve stepping (temp +25°C),
        // manual drift (fans reading Auto), and heartbeat (+10s elapsed >= 5s)!
        telemetry.update(cpuTempC: 76.0, fanRPM: 2317, fanIsManual: false)
        await service.pollOnce(forceHelperCheck: false, now: curveAppliedAt.addingTimeInterval(10.0))
        await service.pollOnce(forceHelperCheck: false, now: curveAppliedAt.addingTimeInterval(12.0))
        await service.pollOnce(forceHelperCheck: true, now: curveAppliedAt.addingTimeInterval(14.0))

        // ZERO helper IPC writes/heartbeats/pings may be issued by pollOnce while applySelection is in flight!
        #expect(helper.commands.isEmpty)
        let midApplySnap = await service.currentSnapshot
        #expect(midApplySnap.isApplyingCommand == true)
        // Telemetry still updated live, and ZERO false SMC drift conflicts were generated during transition.
        #expect(abs((midApplySnap.telemetry?.thermal.cpuTempC ?? 0) - 76.0) < 0.001)
        #expect(midApplySnap.conflicts.isEmpty)

        // Release the paused applyFullBlast -> completes cleanly with ONLY the single .setFullBlast write!
        helper.releasePausedWrite()
        try await applyTask.value

        let afterApplySnap = await service.currentSnapshot
        #expect(afterApplySnap.isApplyingCommand == false)
        #expect(afterApplySnap.activePresetID == FanPreset.fullBlastPresetID)
        #expect(helper.commands.count == 1)
        if case .setFullBlast = helper.commands.first {
            // Expected
        } else {
            Issue.record("Expected only .setFullBlast command, got \(helper.commands)")
        }
    }

    @Test("SMC 0x82 error in applySelection bypasses 30s conflict cache and names running competing daemon in zh-Hans & en")
    func smcNotWritableForcesImmediateConflictScanAndEnrichesError() async throws {
        for language in ["zh-Hans", "en"] {
            try await MacFanCurveL10n.withLanguage(language) {
                let dir = makeTempDir("conflict-\(language)")
                defer { try? FileManager.default.removeItem(at: dir) }

                let telemetry = MutableTelemetryStub(cpuTempC: 52.0, fanRPM: 2400, fanIsManual: false)
                let helper = ControlledHelperClientStub()
                let inspector = MutableProcessInspector()
                let service = LiveFanControlService(
                    telemetryProvider: telemetry,
                    helperClient: helper,
                    presetStore: PresetStore(directoryURL: dir, hardwareProfile: .mac15_6Default),
                    preferencesStore: PreferencesStore(directoryURL: dir),
                    conflictDetector: ConflictDetector(processInspector: inspector, selfPID: 100)
                )

                // Prime the 30s conflict cache with NO running conflicts at t0.
                let t0 = Date()
                await service.pollOnce(forceHelperCheck: false, now: t0)
                #expect(inspector.scanCount == 1)
                #expect(await service.currentSnapshot.conflicts.isEmpty)

                // Competing daemon starts 2s later (well inside 30s cache window!), and SMC returns 0x82 (result=130).
                inspector.setProcesses([
                    RunningProcessSnapshot(
                        pid: 777,
                        name: "com.crystalidea.macsfancontrol.smcwrite",
                        executablePath: "/Library/PrivilegedHelperTools/com.crystalidea.macsfancontrol.smcwrite"
                    ),
                ])
                let rawSMCDetail = SMCError.smcResultFailed(key: "F0Md", code: 130).localizedDescription
                helper.state.withLock { $0.nextWriteError = FanControlError.smcWriteFailed(rawSMCDetail) }

                let expectedHelperName = MacFanCurveL10n.string("conflict.macs_fan_control_helper", language: language)
                do {
                    try await service.applyCustomTarget(.linked(rpm: 4200))
                    Issue.record("Expected enriched smcWriteFailed error for \(language)")
                } catch let error as FanControlError {
                    let message = error.localizedDescription
                    #expect(message.contains(expectedHelperName))
                    #expect(message.contains("key=F0Md"))
                    #expect(message.contains("result=130"))
                    if language == "zh-Hans" {
                        #expect(message.contains("检测到其他风扇控制软件仍在运行"))
                    } else {
                        #expect(message.contains("Detected competing fan controller still running"))
                    }
                }

                // ConflictDetector cache was bypassed immediately (scanCount 1 -> 2) and snapshot updated.
                #expect(inspector.scanCount == 2)
                let failedSnap = await service.currentSnapshot
                #expect(failedSnap.isApplyingCommand == false)
                #expect(failedSnap.conflicts.contains { $0.processName == "com.crystalidea.macsfancontrol.smcwrite" })
                #expect(failedSnap.lastError?.contains(expectedHelperName) == true)

                // Now clear the competing process and trigger 0x82 again -> rescans, clears stale conflict, preserves raw error.
                inspector.setProcesses([])
                helper.state.withLock { $0.nextWriteError = FanControlError.smcWriteFailed(rawSMCDetail) }
                do {
                    try await service.applyCustomTarget(.linked(rpm: 4200))
                    Issue.record("Expected raw 0x82 error when no conflict is running")
                } catch let error as FanControlError {
                    let message = error.localizedDescription
                    #expect(message.contains("key=F0Md"))
                    #expect(!message.contains(expectedHelperName))
                }
                #expect(inspector.scanCount == 3)
                #expect(await service.currentSnapshot.conflicts.isEmpty)

                // Non-0x82 error does NOT bypass the 30s conflict cache.
                helper.state.withLock { $0.nextWriteError = FanControlError.timeout }
                do {
                    try await service.applyCustomTarget(.linked(rpm: 4200))
                    Issue.record("Expected timeout error")
                } catch let error as FanControlError {
                    #expect(error == .timeout)
                }
                #expect(inspector.scanCount == 3)
            }
        }
    }
}
