import Foundation
import Testing
import os
@testable import MacFanCurveCore
@testable import SMCKit

private final class FakeSMCController: SMCFanControlling, Sendable {
    struct State: Sendable {
        var fans: [SMCFanReading]
        var autoRestoreCount: Int = 0
        var manualWriteHistory: [[Int: Int]] = []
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
        state.withLock { s in
            s.manualWriteHistory.append(targets)
            s.fans = s.fans.map { fan in
                let target = targets[fan.index] ?? fan.targetRPM
                let clamped = min(max(target, fan.minRPM), fan.maxRPM)
                return SMCFanReading(index: fan.index, label: fan.label, actualRPM: clamped, minRPM: fan.minRPM, maxRPM: fan.maxRPM, targetRPM: clamped, isManual: true)
            }
            return s.fans
        }
    }

    func setFullBlast() throws -> [SMCFanReading] {
        let targets = state.withLock { s in
            Dictionary(uniqueKeysWithValues: s.fans.map { ($0.index, $0.maxRPM) })
        }
        return try setManualTargets(targets)
    }
}

private struct MutableClock: Sendable {
    let lock: OSAllocatedUnfairLock<Date>
    init(_ start: Date) { self.lock = OSAllocatedUnfairLock(initialState: start) }
    func now() -> Date { lock.withLock { $0 } }
    func advance(by seconds: TimeInterval) { lock.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

private struct StaticPeerValidator: HelperPeerValidating {
    let result: HelperPeerValidationResult
    func validate(peer: HelperPeerIdentity) -> HelperPeerValidationResult { result }
}

@Suite("Helper IPC Security, Clamping, Failsafe & Sleep/Wake")
struct HelperIPCSecurityAndFailsafeTests {
    @Test("DefaultHelperPeerValidator enforces UID and bundle signing identifier rules")
    func peerValidationPolicy() {
        let validator = DefaultHelperPeerValidator(
            expectedSigningIdentifier: MacFanCurveIdentifiers.bundleIdentifier,
            requireSigningIdentifier: true,
            consoleUIDProvider: { 501 }
        )

        // Root always allowed
        let rootPeer = HelperPeerIdentity(uid: 0, gid: 0, pid: 1, signingIdentifier: nil)
        #expect(validator.validate(peer: rootPeer) == .allowed)

        // Active console user with exact bundle ID allowed
        let validApp = HelperPeerIdentity(uid: 501, gid: 20, pid: 555, signingIdentifier: "org.macfancurve.app")
        #expect(validator.validate(peer: validApp) == .allowed)

        // Active console user with wrong or missing signing ID rejected
        let imposter = HelperPeerIdentity(uid: 501, gid: 20, pid: 556, signingIdentifier: "com.evil.other")
        if case .denied = validator.validate(peer: imposter) {
            // Expected
        } else {
            Issue.record("Imposter signing identifier should be rejected")
        }

        let unsigned = HelperPeerIdentity(uid: 501, gid: 20, pid: 557, signingIdentifier: nil)
        if case .denied = validator.validate(peer: unsigned) {
            // Expected
        } else {
            Issue.record("Unsigned non-root client should be rejected")
        }

        // Different UID rejected
        let otherUser = HelperPeerIdentity(uid: 502, gid: 20, pid: 558, signingIdentifier: "org.macfancurve.app")
        if case .denied = validator.validate(peer: otherUser) {
            // Expected
        } else {
            Issue.record("Non-console UID should be rejected")
        }

        // Sentinel uid_t.max (getpeereid failure) MUST fail closed even when consoleUIDProvider returns nil
        let noConsoleValidator = DefaultHelperPeerValidator(
            expectedSigningIdentifier: MacFanCurveIdentifiers.bundleIdentifier,
            requireSigningIdentifier: false,
            consoleUIDProvider: { nil }
        )
        let invalidUIDPeer = HelperPeerIdentity(uid: uid_t.max, gid: gid_t.max, pid: nil, signingIdentifier: nil)
        if case .denied = noConsoleValidator.validate(peer: invalidUIDPeer) {
            // Expected fail-closed behavior
        } else {
            Issue.record("uid_t.max sentinel must always be rejected")
        }
    }

    @Test("UnixSocketHelperServer + UnixSocketHelperClient round-trip with strict RPM clamping")
    func endToEndUnixSocketIPCAndClamping() async throws {
        let smc = FakeSMCController()
        let clock = MutableClock(Date(timeIntervalSince1970: 2_000_000))
        let processor = HelperCommandProcessor(smcController: smc, nowProvider: { clock.now() })
        let sockPath = "/tmp/macfancurve-test-\(UUID().uuidString.prefix(8)).sock"

        let server = UnixSocketHelperServer(
            socketPath: sockPath,
            socketPermissions: 0o600,
            processor: processor,
            peerValidator: StaticPeerValidator(result: .allowed)
        )
        #expect(server.clientTimeoutSeconds == 20.0)
        try server.start()
        defer { server.stop(restoreAuto: false) }

        let client = UnixSocketHelperClient(
            socketPath: sockPath,
            helperBinaryPath: sockPath,
            launchDaemonPlistPath: sockPath
        )

        // 1. Ping
        let pong = try await client.send(.ping)
        #expect(pong.ok == true)
        if case .pong(let info) = pong.payload {
            #expect(info.helperVersion == MacFanCurveIdentifiers.helperVersion)
            #expect(info.manualControlActive == false)
        } else {
            Issue.record("Expected pong payload")
        }

        // 2. Set out-of-range per-fan targets -> strictly clamped to [2317, 6800]
        let setResp = try await client.send(
            .setTarget(spec: .perFan([0: 500, 1: 99_999]), failsafeLeaseSeconds: 15.0)
        )
        guard case .applied(let applied) = setResp.payload else {
            Issue.record("Expected applied payload")
            return
        }
        #expect(applied.manualControlActive == true)
        #expect(applied.clampedTargets == [0: 2317, 1: 6800])
        #expect(smc.state.withLock { $0.manualWriteHistory.last } == [0: 2317, 1: 6800])

        // 3. Set Auto
        let autoResp = try await client.send(.setAuto)
        guard case .applied(let autoApplied) = autoResp.payload else {
            Issue.record("Expected applied payload for setAuto")
            return
        }
        #expect(autoApplied.manualControlActive == false)
        #expect(smc.state.withLock { $0.autoRestoreCount } == 1)
    }

    @Test("UnixSocketHelperServer rejects unauthorized peers with permissionDenied")
    func rejectsUnauthorizedPeerOverSocket() async throws {
        let smc = FakeSMCController()
        let processor = HelperCommandProcessor(smcController: smc)
        let sockPath = "/tmp/macfancurve-unauth-\(UUID().uuidString.prefix(8)).sock"

        let server = UnixSocketHelperServer(
            socketPath: sockPath,
            socketPermissions: 0o600,
            processor: processor,
            peerValidator: StaticPeerValidator(result: .denied("未授权客户端"))
        )
        try server.start()
        defer { server.stop(restoreAuto: false) }

        let client = UnixSocketHelperClient(
            socketPath: sockPath,
            helperBinaryPath: sockPath,
            launchDaemonPlistPath: sockPath
        )

        do {
            _ = try await client.send(.setFullBlast(failsafeLeaseSeconds: 20))
            Issue.record("Expected permissionDenied error")
        } catch let error as FanControlError {
            if case .permissionDenied = error {
                // Expected
            } else {
                Issue.record("Expected permissionDenied, got \(error)")
            }
        }
        // Ensure zero writes reached SMC
        #expect(smc.state.withLock { $0.manualWriteHistory.isEmpty })
    }

    @Test("Failsafe lease expiration, shutdown, and sleep/wake lifecycle restore Auto safely")
    func failsafeLeaseAndSleepWakeLifecycle() {
        let smc = FakeSMCController()
        let clock = MutableClock(Date(timeIntervalSince1970: 3_000_000))
        let processor = HelperCommandProcessor(smcController: smc, nowProvider: { clock.now() })

        // Apply manual target with 10s lease
        let resp = processor.handle(
            HelperRequest(command: .setTarget(spec: .linked(rpm: 4200), failsafeLeaseSeconds: 10.0))
        )
        #expect(resp.ok == true)
        #expect(processor.checkFailsafeLeaseExpiration() == false)

        // Heartbeat at +7s extends lease by another 10s (to t+17s)
        clock.advance(by: 7.0)
        _ = processor.handle(HelperRequest(command: .heartbeat(failsafeLeaseSeconds: 10.0)))
        clock.advance(by: 6.0) // t+13s (< 17s)
        #expect(processor.checkFailsafeLeaseExpiration() == false)

        // Advance past expiration (t+18s >= 17s) -> auto-restores!
        clock.advance(by: 5.0)
        #expect(processor.checkFailsafeLeaseExpiration() == true)
        #expect(smc.state.withLock { $0.autoRestoreCount } == 1)

        // Sleep/wake while manual active: long sleep (> lease) must NOT trip failsafe; wake restores targets & fresh lease
        _ = processor.handle(HelperRequest(command: .setTarget(spec: .linked(rpm: 4800), failsafeLeaseSeconds: 20.0)))
        processor.handleSystemWillSleep()
        #expect(smc.state.withLock { $0.autoRestoreCount } == 2)

        clock.advance(by: 120.0) // Sleep longer than 20s lease
        #expect(processor.checkFailsafeLeaseExpiration() == false)
        #expect(smc.state.withLock { $0.autoRestoreCount } == 2)

        processor.handleSystemHasPoweredOn()
        #expect(smc.state.withLock { $0.manualWriteHistory.last } == [0: 4800, 1: 4800])
        // Fresh lease starts on wake (not expired immediately, expires after +21s)
        #expect(processor.checkFailsafeLeaseExpiration() == false)
        clock.advance(by: 21.0)
        #expect(processor.checkFailsafeLeaseExpiration() == true)
        #expect(smc.state.withLock { $0.autoRestoreCount } == 3)

        // New target sent before delayed post-wake restoration must NOT be clobbered by stale pre-sleep target
        _ = processor.handle(HelperRequest(command: .setTarget(spec: .linked(rpm: 3500), failsafeLeaseSeconds: 20.0)))
        processor.handleSystemWillSleep()
        _ = processor.handle(HelperRequest(command: .setTarget(spec: .linked(rpm: 5200), failsafeLeaseSeconds: 20.0)))
        processor.handleSystemHasPoweredOn()
        #expect(smc.state.withLock { $0.manualWriteHistory.last } == [0: 5200, 1: 5200])

        // Clean daemon shutdown restores Auto
        processor.restoreAutoOnShutdown()
        #expect(smc.state.withLock { $0.autoRestoreCount } == 5)
    }

    @Test("LaunchDaemon plist template generates valid macOS property list XML")
    func launchDaemonPlistIsValidXML() throws {
        let xml = MacFanCurveIdentifiers.launchDaemonPlistContent()
        let data = Data(xml.utf8)
        let parsed = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        let dict = try #require(parsed as? [String: Any])

        #expect(dict["Label"] as? String == MacFanCurveIdentifiers.helperLabel)
        #expect(dict["RunAtLoad"] as? Bool == true)
        #expect(dict["KeepAlive"] as? Bool == true)
        let args = try #require(dict["ProgramArguments"] as? [String])
        #expect(args == [MacFanCurveIdentifiers.helperInstallPath, "--socket", MacFanCurveIdentifiers.socketPath])
    }
}
