import Foundation
import Testing
import os
@testable import MacFanCurveCore
@testable import SMCKit

/// Deterministic synchronization gate for tests that need to hold a slow SMC write
/// inside `HelperCommandProcessor.controlLock` while issuing concurrent IPC commands.
private final class ManualWriteGate: Sendable {
    private struct State: Sendable {
        var entered: Bool = false
        var released: Bool = false
        var timedOut: Bool = false
        var enteredWaiters: [CheckedContinuation<Bool, Never>] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let releaseGate = DispatchSemaphore(value: 0)
    private let safetyTimeoutSeconds: Double

    init(safetyTimeoutSeconds: Double = 5.0) {
        self.safetyTimeoutSeconds = safetyTimeoutSeconds
    }

    /// Invoked synchronously on the helper server's GCD `clientQueue` inside `setManualTargets`.
    /// Signals `enteredSignal` waiters and blocks on `releaseGate` until released (or 5s safety timeout).
    func enterAndBlock() {
        let (waiters, alreadyReleased) = state.withLock { s -> ([CheckedContinuation<Bool, Never>], Bool) in
            s.entered = true
            let pending = s.enteredWaiters
            s.enteredWaiters.removeAll()
            return (pending, s.released)
        }
        for waiter in waiters {
            waiter.resume(returning: true)
        }
        if !alreadyReleased {
            _ = releaseGate.wait(timeout: .now() + safetyTimeoutSeconds)
        }
    }

    /// Cooperatively suspends (without blocking a Swift Concurrency thread) until `enterAndBlock()` is reached.
    func waitUntilEntered(timeoutSeconds: Double = 3.0) async -> Bool {
        let alreadyEntered = state.withLock { $0.entered }
        if alreadyEntered { return true }

        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                await withCheckedContinuation { continuation in
                    let immediateResult: Bool? = self.state.withLock { s in
                        if s.entered { return true }
                        if s.timedOut { return false }
                        s.enteredWaiters.append(continuation)
                        return nil
                    }
                    if let immediateResult {
                        continuation.resume(returning: immediateResult)
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                return false
            }

            let first = await group.next() ?? false
            group.cancelAll()
            if !first {
                let remaining = self.state.withLock { s -> [CheckedContinuation<Bool, Never>] in
                    s.timedOut = true
                    let pending = s.enteredWaiters
                    s.enteredWaiters.removeAll()
                    return pending
                }
                for waiter in remaining {
                    waiter.resume(returning: false)
                }
            }
            return first
        }
    }

    /// Idempotently unblocks the waiting `setManualTargets` call.
    func release() {
        let shouldSignal = state.withLock { s -> Bool in
            guard !s.released else { return false }
            s.released = true
            return s.entered
        }
        if shouldSignal {
            releaseGate.signal()
        }
    }
}

private final class WatchdogFakeSMC: SMCFanControlling, Sendable {
    struct State: Sendable {
        var fans: [SMCFanReading]
        var autoRestoreCount: Int = 0
        var manualWriteCount: Int = 0
        var manualWriteGate: ManualWriteGate? = nil
    }

    let state: OSAllocatedUnfairLock<State>

    init() {
        self.state = OSAllocatedUnfairLock(
            initialState: State(
                fans: [
                    SMCFanReading(index: 0, label: "Left side", actualRPM: 2320, minRPM: 2317, maxRPM: 6800, targetRPM: 2317, isManual: false),
                    SMCFanReading(index: 1, label: "Right side", actualRPM: 2340, minRPM: 2317, maxRPM: 6800, targetRPM: 2317, isManual: false),
                ]
            )
        )
    }

    var autoRestoreCount: Int { state.withLock { $0.autoRestoreCount } }
    var manualWriteCount: Int { state.withLock { $0.manualWriteCount } }

    func setManualWriteGate(_ gate: ManualWriteGate?) {
        state.withLock { $0.manualWriteGate = gate }
    }

    func readFans() throws -> [SMCFanReading] {
        state.withLock { $0.fans }
    }

    func setAutoMode() throws -> [SMCFanReading] {
        state.withLock { s in
            s.autoRestoreCount += 1
            s.fans = s.fans.map {
                SMCFanReading(index: $0.index, label: $0.label, actualRPM: $0.minRPM, minRPM: $0.minRPM, maxRPM: $0.maxRPM, targetRPM: $0.minRPM, isManual: false)
            }
            return s.fans
        }
    }

    func setManualTargets(_ targets: [Int: Int]) throws -> [SMCFanReading] {
        let gate = state.withLock { $0.manualWriteGate }
        gate?.enterAndBlock()
        return state.withLock { s in
            s.manualWriteCount += 1
            s.fans = s.fans.map { fan in
                let rpm = min(max(targets[fan.index] ?? fan.targetRPM, fan.minRPM), fan.maxRPM)
                return SMCFanReading(index: fan.index, label: fan.label, actualRPM: rpm, minRPM: fan.minRPM, maxRPM: fan.maxRPM, targetRPM: rpm, isManual: true)
            }
            return s.fans
        }
    }

    func setFullBlast() throws -> [SMCFanReading] {
        let targets = state.withLock { Dictionary(uniqueKeysWithValues: $0.fans.map { ($0.index, $0.maxRPM) }) }
        return try setManualTargets(targets)
    }
}

private struct AllowAllValidator: HelperPeerValidating {
    func validate(peer: HelperPeerIdentity) -> HelperPeerValidationResult { .allowed }
}

@Suite("UnixSocketHelperServer On-Demand Single-Shot Watchdog & Non-Blocking IPC Queue")
struct HelperOnDemandWatchdogTests {
    private func makeServerAndClient(
        smc: WatchdogFakeSMC,
        minimumLeaseSeconds: Double = 0.05,
        leeway: DispatchTimeInterval = .milliseconds(5)
    ) throws -> (UnixSocketHelperServer, UnixSocketHelperClient) {
        let sockPath = "/tmp/macfancurve-wd-\(UUID().uuidString.prefix(8)).sock"
        let processor = HelperCommandProcessor(
            smcController: smc,
            nowProvider: Date.init,
            minimumLeaseSeconds: minimumLeaseSeconds
        )
        let server = UnixSocketHelperServer(
            socketPath: sockPath,
            socketPermissions: 0o600,
            processor: processor,
            peerValidator: AllowAllValidator(),
            watchdogLeeway: leeway
        )
        try server.start()
        let client = UnixSocketHelperClient(
            socketPath: sockPath,
            helperBinaryPath: sockPath,
            launchDaemonPlistPath: sockPath
        )
        return (server, client)
    }

    @Test("Auto mode keeps watchdog completely disarmed with zero wakeups and zero restores")
    func zeroWatchdogWakeupsInAutoMode() async throws {
        let smc = WatchdogFakeSMC()
        let (server, client) = try makeServerAndClient(smc: smc)
        defer { server.stop(restoreAuto: false) }

        server.flushWatchdogQueueForTesting()
        #expect(server.isWatchdogTimerArmed == false)
        #expect(server.watchdogArmCount == 0)
        #expect(server.watchdogFireCount == 0)

        // Read-only commands in Auto mode never arm the watchdog timer.
        _ = try await client.send(.ping)
        _ = try await client.send(.getStatus)
        try await Task.sleep(for: .milliseconds(120))
        server.flushWatchdogQueueForTesting()

        #expect(server.isWatchdogTimerArmed == false)
        #expect(server.watchdogArmCount == 0)
        #expect(server.watchdogFireCount == 0)
        #expect(smc.autoRestoreCount == 0)

        // Manual target with nil lease (restoreAutoOnQuit disabled) also keeps timer disarmed.
        _ = try await client.send(.setTarget(spec: .linked(rpm: 3800), failsafeLeaseSeconds: nil))
        server.flushWatchdogQueueForTesting()
        #expect(server.isWatchdogTimerArmed == false)
        #expect(server.watchdogArmCount == 0)
        #expect(server.watchdogFireCount == 0)
    }

    @Test("Single-shot watchdog fires exactly once when lease expires, restores Auto, and disarms")
    func singleShotAutoRestoreOnLeaseExpiry() async throws {
        let smc = WatchdogFakeSMC()
        let (server, client) = try makeServerAndClient(smc: smc)
        defer { server.stop(restoreAuto: false) }

        _ = try await client.send(.setTarget(spec: .linked(rpm: 4200), failsafeLeaseSeconds: 0.25))
        server.flushWatchdogQueueForTesting()
        #expect(server.isWatchdogTimerArmed == true)
        #expect(server.watchdogArmCount == 1)
        #expect(server.watchdogFireCount == 0)
        #expect(smc.autoRestoreCount == 0)

        // Wait up to 2.0s for the single-shot expiry at ~250ms.
        for _ in 0..<80 {
            if smc.autoRestoreCount >= 1 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        server.flushWatchdogQueueForTesting()

        #expect(smc.autoRestoreCount == 1)
        #expect(server.watchdogFireCount == 1)
        #expect(server.isWatchdogTimerArmed == false)

        // Ensure no repeating wakeup occurs after expiry.
        try await Task.sleep(for: .milliseconds(150))
        server.flushWatchdogQueueForTesting()
        #expect(server.watchdogFireCount == 1)
        #expect(smc.autoRestoreCount == 1)
        #expect(server.isWatchdogTimerArmed == false)
    }

    @Test("Heartbeat lease renewal pushes single-shot deadline forward cleanly without premature restore")
    func leaseRenewalPushesDeadlineForward() async throws {
        let smc = WatchdogFakeSMC()
        let (server, client) = try makeServerAndClient(smc: smc)
        defer { server.stop(restoreAuto: false) }

        _ = try await client.send(.setTarget(spec: .linked(rpm: 4400), failsafeLeaseSeconds: 0.70))
        server.flushWatchdogQueueForTesting()
        let initialDeadline = try #require(server.watchdogScheduledDeadline)

        // Renew at +100ms (~600ms headroom before 700ms expiry) with a fresh 1.20s lease -> original deadline must NOT fire!
        try await Task.sleep(for: .milliseconds(100))
        _ = try await client.send(.heartbeat(failsafeLeaseSeconds: 1.20))
        server.flushWatchdogQueueForTesting()
        let renewedDeadline = try #require(server.watchdogScheduledDeadline)
        #expect(renewedDeadline > initialDeadline)

        // Past original 700ms deadline (~780ms total, ~520ms headroom before renewed 1.20s expiry), still manual and 0 restores!
        try await Task.sleep(for: .milliseconds(680))
        #expect(smc.autoRestoreCount == 0)
        #expect(server.isWatchdogTimerArmed == true)

        // Wait up to 3.0s for renewed deadline (~1.30s total) to expire -> restores Auto cleanly once and disarms.
        for _ in 0..<120 {
            if smc.autoRestoreCount >= 1 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        server.flushWatchdogQueueForTesting()
        #expect(smc.autoRestoreCount == 1)
        #expect(server.isWatchdogTimerArmed == false)
    }

    @Test("Explicit .setAuto disarms watchdog immediately with zero subsequent fires or duplicate restores")
    func setAutoDisarmsWatchdogImmediately() async throws {
        let smc = WatchdogFakeSMC()
        let (server, client) = try makeServerAndClient(smc: smc)
        defer { server.stop(restoreAuto: false) }

        _ = try await client.send(.setFullBlast(failsafeLeaseSeconds: 0.60))
        server.flushWatchdogQueueForTesting()
        #expect(server.isWatchdogTimerArmed == true)

        // Explicit setAuto restores Auto once and immediately disarms timer (600ms headroom before expiry).
        _ = try await client.send(.setAuto)
        server.flushWatchdogQueueForTesting()
        #expect(smc.autoRestoreCount == 1)
        #expect(server.isWatchdogTimerArmed == false)

        // Wait well past the cancelled 600ms lease -> 0 watchdog fires and still exactly 1 Auto restore.
        try await Task.sleep(for: .milliseconds(700))
        server.flushWatchdogQueueForTesting()
        #expect(server.watchdogFireCount == 0)
        #expect(smc.autoRestoreCount == 1)
        #expect(server.isWatchdogTimerArmed == false)
    }

    @Test("UnixSocketHelperClient concurrent GCD I/O queue handles overlapping slow write and fast ping cleanly")
    func nonBlockingIPCClientQueueServesConcurrentRequests() async throws {
        let smc = WatchdogFakeSMC()
        let gate = ManualWriteGate(safetyTimeoutSeconds: 5.0)
        smc.setManualWriteGate(gate)
        let (server, client) = try makeServerAndClient(smc: smc)
        defer { server.stop(restoreAuto: false) }

        async let slowWrite = client.send(
            .setTarget(spec: .linked(rpm: 4100), failsafeLeaseSeconds: 5.0),
            timeoutSeconds: 5.0
        )
        defer {
            smc.setManualWriteGate(nil)
            gate.release()
        }

        // Wait deterministically until slowWrite is actively blocked inside server handling & controlLock.
        let entered = await gate.waitUntilEntered(timeoutSeconds: 3.0)
        #expect(entered == true)
        #expect(smc.manualWriteCount == 0)

        // Issue a concurrent fast ping while slowWrite is guaranteed in-flight.
        // If client ioQueue, server clientQueue, or processor controlLock serialized ping behind slowWrite,
        // this would time out (2.0s) or only return after slowWrite finished.
        let pong = try await client.send(.ping, timeoutSeconds: 2.0)
        #expect(pong.ok == true)
        #expect(smc.manualWriteCount == 0)

        // Release the blocked slow write and verify it completes cleanly afterward.
        gate.release()
        let writeResp = try await slowWrite
        #expect(writeResp.ok == true)
        #expect(smc.manualWriteCount == 1)
    }

    @Test("Slow .setTarget outliving an earlier short lease is never clobbered to Auto by watchdog firing mid-write")
    func slowSetTargetOutlivingEarlierLeaseNotClobberedToAuto() async throws {
        let smc = WatchdogFakeSMC()
        let (server, client) = try makeServerAndClient(smc: smc)
        defer { server.stop(restoreAuto: false) }

        // 1. Establish an initial manual preset with a short 500ms lease (generous headroom for slowSwitch to enter controlLock).
        let initialResp = try await client.send(.setTarget(spec: .linked(rpm: 3500), failsafeLeaseSeconds: 0.50))
        #expect(initialResp.ok == true)
        #expect(smc.manualWriteCount == 1)
        server.flushWatchdogQueueForTesting()
        #expect(server.isWatchdogTimerArmed == true)

        // 2. Hold a subsequent .setTarget (fresh 5.0s lease) inside controlLock via a deterministic gate.
        let gate = ManualWriteGate(safetyTimeoutSeconds: 5.0)
        smc.setManualWriteGate(gate)
        async let slowSwitch = client.send(
            .setTarget(spec: .linked(rpm: 5000), failsafeLeaseSeconds: 5.0),
            timeoutSeconds: 5.0
        )
        defer {
            smc.setManualWriteGate(nil)
            gate.release()
        }

        // Wait deterministically until slowSwitch is inside controlLock before the initial 500ms lease expires.
        let entered = await gate.waitUntilEntered(timeoutSeconds: 3.0)
        #expect(entered == true)
        #expect(smc.autoRestoreCount == 0)

        // Verify .ping still answers non-blockingly while slowSwitch is gated inside controlLock.
        let midPong = try await client.send(.ping, timeoutSeconds: 2.0)
        #expect(midPong.ok == true)
        #expect(smc.manualWriteCount == 1)

        // Keep slowSwitch gated until the initial 500ms watchdog actually fires and contends on controlLock.
        // UnixSocketHelperServer increments watchdogFireCount before checkFailsafeLeaseExpiration() acquires controlLock.
        for _ in 0..<120 {
            if server.watchdogFireCount >= 1 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(server.watchdogFireCount >= 1)
        #expect(smc.autoRestoreCount == 0)

        // Release slowSwitch and wait for both the write and the queued watchdog check to finish.
        gate.release()
        let switchResp = try await slowSwitch
        #expect(switchResp.ok == true)
        #expect(smc.manualWriteCount == 2)
        server.flushWatchdogQueueForTesting()

        // Watchdog actually fired during the slow write, yet SMC was NEVER clobbered back to Auto!
        #expect(server.watchdogFireCount >= 1)
        #expect(smc.autoRestoreCount == 0)
        #expect(server.isWatchdogTimerArmed == true)
        let fansAfter = smc.state.withLock { $0.fans }
        #expect(fansAfter.allSatisfy { $0.isManual && $0.targetRPM == 5000 })

        let finalPong = try await client.send(.ping, timeoutSeconds: 2.0)
        if case .pong(let info) = finalPong.payload {
            #expect(info.manualControlActive == true)
            #expect((info.failsafeLeaseRemainingSeconds ?? 0) > 3.0)
        } else {
            Issue.record("Expected pong payload")
        }
    }
}
