import Foundation
import os
@testable import MacFanCurveCore
@testable import SMCKit

final class LaunchRestoreStubTelemetry: SMCTelemetryProviding, Sendable {
    func hardwareModelIdentifier() -> String { "Mac15,6" }

    func readSnapshot() throws -> SMCHardwareSnapshot {
        SMCHardwareSnapshot(
            hardwareModel: "Mac15,6",
            fans: [
                SMCFanReading(index: 0, label: "Left side", actualRPM: 2400, minRPM: 2317, maxRPM: 6800, targetRPM: 2400, isManual: false),
                SMCFanReading(index: 1, label: "Right side", actualRPM: 2420, minRPM: 2317, maxRPM: 6800, targetRPM: 2420, isManual: false),
            ],
            temperatures: [
                SMCTemperatureReading(id: "TCMb", name: "SoC 核心聚合", kind: .soc, celsius: 52.0),
                SMCTemperatureReading(id: "Tp05", name: "CPU 性能核", kind: .cpu, celsius: 54.0),
            ],
            forceTestEnabled: false
        )
    }
}

final class LaunchRestoreStubHelper: HelperIPCClientProtocol, Sendable {
    enum Connectivity: Sendable {
        case connected
        case disconnected(String)
        case notInstalled
    }

    struct State: Sendable {
        var installedOnDisk: Bool
        var connectivity: Connectivity
        var commands: [HelperCommand] = []
        var failNextWriteCount: Int = 0
        var failAllWrites: Bool = false
        var failWithError: FanControlError = .smcWriteFailed("模拟 SMC 暂时繁忙 (0x82)")
        var pauseNextWrite: Bool = false
        var pausedWriteStarted: CheckedContinuation<Void, Never>?
        var pausedWriteRelease: CheckedContinuation<Void, Never>?
    }

    let state: OSAllocatedUnfairLock<State>

    init(installedOnDisk: Bool = true, connectivity: Connectivity = .connected) {
        self.state = OSAllocatedUnfairLock(
            initialState: State(installedOnDisk: installedOnDisk, connectivity: connectivity)
        )
    }

    func isHelperInstalledOnDisk() -> Bool {
        state.withLock { $0.installedOnDisk }
    }

    func writeCommands() -> [HelperCommand] {
        state.withLock { s in
            s.commands.filter { cmd in
                switch cmd {
                case .setAuto, .setFullBlast, .setTarget:
                    return true
                case .ping, .getStatus, .heartbeat:
                    return false
                }
            }
        }
    }

    func waitUntilPausedWriteStarts() async {
        let alreadyPaused: Bool = state.withLock { $0.pausedWriteRelease != nil }
        if alreadyPaused { return }
        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { s -> Bool in
                if s.pausedWriteRelease != nil {
                    return true
                }
                s.pausedWriteStarted = continuation
                return false
            }
            if resumeNow {
                continuation.resume()
            }
        }
    }

    func releasePausedWrite() {
        let release = state.withLock { s -> CheckedContinuation<Void, Never>? in
            let cont = s.pausedWriteRelease
            s.pausedWriteRelease = nil
            return cont
        }
        release?.resume()
    }

    func send(_ command: HelperCommand, timeoutSeconds: Double) async throws -> HelperResponse {
        let isWrite: Bool
        switch command {
        case .setAuto, .setFullBlast, .setTarget:
            isWrite = true
        case .ping, .getStatus, .heartbeat:
            isWrite = false
        }

        if isWrite {
            let shouldPause = state.withLock { s -> Bool in
                if s.pauseNextWrite {
                    s.pauseNextWrite = false
                    return true
                }
                return false
            }
            if shouldPause {
                await withCheckedContinuation { continuation in
                    let starter = state.withLock { s -> CheckedContinuation<Void, Never>? in
                        s.pausedWriteRelease = continuation
                        let started = s.pausedWriteStarted
                        s.pausedWriteStarted = nil
                        return started
                    }
                    starter?.resume()
                }
            }
        }

        return try sendSynchronously(command, timeoutSeconds: timeoutSeconds)
    }

    func sendSynchronously(_ command: HelperCommand, timeoutSeconds: Double) throws -> HelperResponse {
        let result = state.withLock { s -> (Connectivity, FanControlError?) in
            s.commands.append(command)
            let isWrite: Bool
            switch command {
            case .setAuto, .setFullBlast, .setTarget:
                isWrite = true
            case .ping, .getStatus, .heartbeat:
                isWrite = false
            }

            if isWrite {
                if s.failAllWrites {
                    return (s.connectivity, s.failWithError)
                }
                if s.failNextWriteCount > 0 {
                    s.failNextWriteCount -= 1
                    return (s.connectivity, s.failWithError)
                }
            }
            return (s.connectivity, nil)
        }

        switch result.0 {
        case .notInstalled:
            throw FanControlError.helperNotInstalled
        case .disconnected(let reason):
            throw FanControlError.helperUnavailable(reason)
        case .connected:
            break
        }

        if let writeError = result.1 {
            throw writeError
        }

        let info = HelperDaemonInfo(
            helperVersion: MacFanCurveIdentifiers.helperVersion,
            protocolVersion: MacFanCurveIdentifiers.helperProtocolVersion,
            pid: 1234,
            uptimeSeconds: 42,
            manualControlActive: true,
            failsafeLeaseRemainingSeconds: MacFanCurveIdentifiers.defaultFailsafeLeaseSeconds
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
            return .success(
                requestID: reqID,
                payload: .applied(AppliedFanState(fans: [], manualControlActive: true, clampedTargets: [0: 6800, 1: 6800]))
            )
        case .setTarget(let spec, _):
            let resolved = spec.resolvedPerFanTargets(for: HardwareProfile.mac15_6Default.fanRanges)
            return .success(
                requestID: reqID,
                payload: .applied(AppliedFanState(fans: [], manualControlActive: true, clampedTargets: resolved))
            )
        }
    }
}
