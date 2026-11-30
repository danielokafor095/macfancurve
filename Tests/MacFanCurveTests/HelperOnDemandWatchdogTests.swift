import Foundation
import Testing
import os
@testable import MacFanCurveCore
@testable import SMCKit

private final class WatchdogFakeSMC: SMCFanControlling, Sendable {
    struct State: Sendable {
        var fans: [SMCFanReading]
        var autoRestoreCount: Int = 0
        var manualWriteCount: Int = 0
        var slowManualDelayMicroseconds: UInt32 = 0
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
        let delay = state.withLock { $0.slowManualDelayMicroseconds }
        if delay > 0 {
            usleep(delay)
        }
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

        _ = try await client.send(.setTarget(spec: .linked(rpm: 4200), failsafeLeaseSeconds: 0.10))
        server.flushWatchdogQueueForTesting()
        #expect(server.isWatchdogTimerArmed == true)
        #expect(server.watchdogArmCount == 1)
        #expect(server.watchdogFireCount == 0)
        #expect(smc.autoRestoreCount == 0)

        // Wait up to 1.0s for the single-shot expiry at ~100ms.
        for _ in 0..<40 {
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

        _ = try await client.send(.setTarget(spec: .linked(rpm: 4400), failsafeLeaseSeconds: 0.16))
        server.flushWatchdogQueueForTesting()
        let initialDeadline = try #require(server.watchdogScheduledDeadline)

        // Renew at +70ms with a fresh 220ms lease -> original 160ms deadline must NOT fire!
        try await Task.sleep(for: .milliseconds(70))
        _ = try await client.send(.heartbeat(failsafeLeaseSeconds: 0.22))
        server.flushWatchdogQueueForTesting()
        let renewedDeadline = try #require(server.watchdogScheduledDeadline)
        #expect(renewedDeadline > initialDeadline)

        // Past original 160ms deadline (now ~190ms total), still manual and 0 restores!
        try await Task.sleep(for: .milliseconds(120))
        #expect(smc.autoRestoreCount == 0)
        #expect(server.isWatchdogTimerArmed == true)

        // Wait for renewed deadline (~290ms total) to expire -> restores Auto cleanly once and disarms.
        for _ in 0..<40 {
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

        _ = try await client.send(.setFullBlast(failsafeLeaseSeconds: 0.12))
        server.flushWatchdogQueueForTesting()
        #expect(server.isWatchdogTimerArmed == true)

        // Explicit setAuto restores Auto once and immediately disarms timer.
        _ = try await client.send(.setAuto)
        server.flushWatchdogQueueForTesting()
        #expect(smc.autoRestoreCount == 1)
        #expect(server.isWatchdogTimerArmed == false)

        // Wait well past the cancelled 120ms lease -> 0 watchdog fires and still exactly 1 Auto restore.
        try await Task.sleep(for: .milliseconds(200))
        server.flushWatchdogQueueForTesting()
        #expect(server.watchdogFireCount == 0)
        #expect(smc.autoRestoreCount == 1)
        #expect(server.isWatchdogTimerArmed == false)
    }

    @Test("UnixSocketHelperClient concurrent GCD I/O queue handles overlapping slow write and fast ping cleanly")
    func nonBlockingIPCClientQueueServesConcurrentRequests() async throws {
        let smc = WatchdogFakeSMC()
        smc.state.withLock { $0.slowManualDelayMicroseconds = 150_000 } // 150ms simulated unlock
        let (server, client) = try makeServerAndClient(smc: smc)
        defer { server.stop(restoreAuto: false) }

        async let slowWrite = client.send(.setTarget(spec: .linked(rpm: 4100), failsafeLeaseSeconds: 5.0), timeoutSeconds: 5.0)
        // Give the slow write a moment to enter server handling, then issue a concurrent fast ping.
        try await Task.sleep(for: .milliseconds(20))
        let pingStart = ContinuousClock.now
        let pong = try await client.send(.ping, timeoutSeconds: 2.0)
        let pingElapsed = pingStart.duration(to: ContinuousClock.now)

        let writeResp = try await slowWrite
        #expect(pong.ok == true)
        #expect(writeResp.ok == true)
        // Ping completes without waiting on the 150ms slow write and without starving cooperative tasks.
        #expect(pingElapsed < .milliseconds(120))
    }

    @Test("Slow .setTarget outliving an earlier short lease is never clobbered to Auto by watchdog firing mid-write")
    func slowSetTargetOutlivingEarlierLeaseNotClobberedToAuto() async throws {
        let smc = WatchdogFakeSMC()
        let (server, client) = try makeServerAndClient(smc: smc)
        defer { server.stop(restoreAuto: false) }

        // 1. Establish an initial manual preset with a short 80ms lease.
        let initialResp = try await client.send(.setTarget(spec: .linked(rpm: 3500), failsafeLeaseSeconds: 0.08))
        #expect(initialResp.ok == true)
        server.flushWatchdogQueueForTesting()
        #expect(server.isWatchdogTimerArmed == true)

        // 2. Simulate a slow subsequent .setTarget (180ms > 80ms remaining lease) with a fresh 5.0s lease.
        smc.state.withLock { $0.slowManualDelayMicroseconds = 180_000 }
        async let slowSwitch = client.send(
            .setTarget(spec: .linked(rpm: 5000), failsafeLeaseSeconds: 5.0),
            timeoutSeconds: 5.0
        )

        // Wait until the slow write is inside controlLock and verify .ping still answers non-blockingly.
        try await Task.sleep(for: .milliseconds(30))
        let pingStart = ContinuousClock.now
        let midPong = try await client.send(.ping, timeoutSeconds: 2.0)
        #expect(midPong.ok == true)
        #expect(pingStart.duration(to: ContinuousClock.now) < .milliseconds(100))

        // Wait for the slow switch to complete (the 80ms watchdog fires while slowSwitch holds controlLock).
        let switchResp = try await slowSwitch
        #expect(switchResp.ok == true)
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
