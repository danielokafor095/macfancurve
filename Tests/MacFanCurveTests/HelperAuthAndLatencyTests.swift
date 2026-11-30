import Foundation
import Testing
import os
@testable import MacFanCurveCore
@testable import SMCKit

// MARK: - Lightweight Test Doubles

private final class CountingTelemetryProvider: SMCTelemetryProviding, Sendable {
    struct State: Sendable {
        var readCount: Int = 0
        var snapshot: SMCHardwareSnapshot
    }

    let state: OSAllocatedUnfairLock<State>

    init() {
        self.state = OSAllocatedUnfairLock(
            initialState: State(
                snapshot: SMCHardwareSnapshot(
                    hardwareModel: "Mac15,6",
                    chipDisplayName: "M3 Pro",
                    fans: [
                        SMCFanReading(index: 0, label: "Left side", actualRPM: 2400, minRPM: 2317, maxRPM: 6800, targetRPM: 2400, isManual: false),
                        SMCFanReading(index: 1, label: "Right side", actualRPM: 2410, minRPM: 2317, maxRPM: 6800, targetRPM: 2410, isManual: false),
                    ],
                    temperatures: [
                        SMCTemperatureReading(id: "Tp04", name: "性能核 1", kind: .cpu, celsius: 48.0),
                        SMCTemperatureReading(id: "Tg04", name: "GPU 核心 1", kind: .gpu, celsius: 44.0),
                    ],
                    forceTestEnabled: false
                )
            )
        )
    }

    var readCount: Int { state.withLock { $0.readCount } }
    func resetReadCount() { state.withLock { $0.readCount = 0 } }
    func hardwareModelIdentifier() -> String { "Mac15,6" }

    func readSnapshot() throws -> SMCHardwareSnapshot {
        state.withLock { s in
            s.readCount += 1
            return s.snapshot
        }
    }
}

private final class LatencyHelperClientStub: HelperIPCClientProtocol, Sendable {
    struct State: Sendable {
        var installedOnDisk: Bool
        var reachable: Bool
        var version: String
        var commands: [HelperCommand] = []
    }

    let state: OSAllocatedUnfairLock<State>

    init(installedOnDisk: Bool = true, reachable: Bool = true, version: String = MacFanCurveIdentifiers.helperVersion) {
        self.state = OSAllocatedUnfairLock(
            initialState: State(installedOnDisk: installedOnDisk, reachable: reachable, version: version)
        )
    }

    func isHelperInstalledOnDisk() -> Bool {
        state.withLock { $0.installedOnDisk }
    }

    func send(_ command: HelperCommand, timeoutSeconds: Double) async throws -> HelperResponse {
        try sendSynchronously(command, timeoutSeconds: timeoutSeconds)
    }

    func sendSynchronously(_ command: HelperCommand, timeoutSeconds: Double) throws -> HelperResponse {
        let (installed, reachable, version) = state.withLock { s -> (Bool, Bool, String) in
            s.commands.append(command)
            return (s.installedOnDisk, s.reachable, s.version)
        }
        guard installed else { throw FanControlError.helperNotInstalled }
        guard reachable else { throw FanControlError.helperUnavailable("未运行") }

        let info = HelperDaemonInfo(
            helperVersion: version,
            protocolVersion: MacFanCurveIdentifiers.helperProtocolVersion,
            pid: 4242,
            uptimeSeconds: 5,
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
            let autoFans = [
                FanInfo(index: 0, rawLabel: "Left side", actualRPM: 2317, minRPM: 2317, maxRPM: 6800, targetRPM: 2317, mode: .auto, fanCount: 2),
                FanInfo(index: 1, rawLabel: "Right side", actualRPM: 2317, minRPM: 2317, maxRPM: 6800, targetRPM: 2317, mode: .auto, fanCount: 2),
            ]
            return .success(requestID: reqID, payload: .applied(AppliedFanState(fans: autoFans, manualControlActive: false)))
        case .setFullBlast:
            let blastFans = [
                FanInfo(index: 0, rawLabel: "Left side", actualRPM: 6800, minRPM: 2317, maxRPM: 6800, targetRPM: 6800, mode: .manual, fanCount: 2),
                FanInfo(index: 1, rawLabel: "Right side", actualRPM: 6800, minRPM: 2317, maxRPM: 6800, targetRPM: 6800, mode: .manual, fanCount: 2),
            ]
            return .success(requestID: reqID, payload: .applied(AppliedFanState(fans: blastFans, manualControlActive: true, clampedTargets: [0: 6800, 1: 6800])))
        case .setTarget(let spec, _):
            let targets = spec.resolvedPerFanTargets(for: HardwareProfile.mac15_6Default.fanRanges)
            let manualFans = [
                FanInfo(index: 0, rawLabel: "Left side", actualRPM: targets[0] ?? 3300, minRPM: 2317, maxRPM: 6800, targetRPM: targets[0] ?? 3300, mode: .manual, fanCount: 2),
                FanInfo(index: 1, rawLabel: "Right side", actualRPM: targets[1] ?? 3300, minRPM: 2317, maxRPM: 6800, targetRPM: targets[1] ?? 3300, mode: .manual, fanCount: 2),
            ]
            return .success(requestID: reqID, payload: .applied(AppliedFanState(fans: manualFans, manualControlActive: true, clampedTargets: targets)))
        }
    }
}

private final class CountingSMCController: SMCFanControlling, Sendable {
    struct State: Sendable {
        var readFansCalls: Int = 0
        var setManualCalls: Int = 0
        var setFullBlastCalls: Int = 0
        var fans: [SMCFanReading]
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
        state.withLock { s in
            s.readFansCalls += 1
            return s.fans
        }
    }

    func setAutoMode() throws -> [SMCFanReading] {
        state.withLock { s in
            s.fans = s.fans.map {
                SMCFanReading(index: $0.index, label: $0.label, actualRPM: $0.minRPM, minRPM: $0.minRPM, maxRPM: $0.maxRPM, targetRPM: $0.minRPM, isManual: false)
            }
            return s.fans
        }
    }

    func setManualTargets(_ targets: [Int: Int]) throws -> [SMCFanReading] {
        state.withLock { s in
            s.setManualCalls += 1
            s.fans = s.fans.map { fan in
                let rpm = min(max(targets[fan.index] ?? fan.targetRPM, fan.minRPM), fan.maxRPM)
                return SMCFanReading(index: fan.index, label: fan.label, actualRPM: rpm, minRPM: fan.minRPM, maxRPM: fan.maxRPM, targetRPM: rpm, isManual: true)
            }
            return s.fans
        }
    }

    func setFullBlast() throws -> [SMCFanReading] {
        state.withLock { s in
            s.setFullBlastCalls += 1
            s.fans = s.fans.map { fan in
                SMCFanReading(index: fan.index, label: fan.label, actualRPM: fan.maxRPM, minRPM: fan.minRPM, maxRPM: fan.maxRPM, targetRPM: fan.maxRPM, isManual: true)
            }
            return s.fans
        }
    }
}

private final class ReadCountingSMCTransport: SMCKeyTransport, Sendable {
    struct State: Sendable {
        var keyInfos: [String: SMCKeyInfo]
        var values: [String: [UInt8]]
        var readCounts: [String: Int] = [:]
        var writeKeys: [String] = []
    }

    let state: OSAllocatedUnfairLock<State>

    init(ftst: UInt8 = 1, fanModes: [UInt8] = [1, 1], fanTargets: [Int] = [3200, 3200]) {
        var infos: [String: SMCKeyInfo] = [
            "FNum": SMCKeyInfo(key: "FNum", dataSize: 1, dataType: SMCDataCodec.typeUInt8, dataAttributes: 0x80),
            "Ftst": SMCKeyInfo(key: "Ftst", dataSize: 1, dataType: SMCDataCodec.typeUInt8, dataAttributes: 0xD4),
        ]
        var vals: [String: [UInt8]] = [
            "FNum": [UInt8(fanModes.count)],
            "Ftst": [ftst],
        ]
        for idx in 0..<fanModes.count {
            let minBytes = (try? SMCDataCodec.encodeRPM(2317, for: "F\(idx)Mn", dataType: SMCDataCodec.typeFloat)) ?? [0, 0, 0, 0]
            let maxBytes = (try? SMCDataCodec.encodeRPM(6800, for: "F\(idx)Mx", dataType: SMCDataCodec.typeFloat)) ?? [0, 0, 0, 0]
            let tgBytes = (try? SMCDataCodec.encodeRPM(fanTargets[idx], for: "F\(idx)Tg", dataType: SMCDataCodec.typeFloat)) ?? [0, 0, 0, 0]
            infos["F\(idx)Ac"] = SMCKeyInfo(key: "F\(idx)Ac", dataSize: 4, dataType: SMCDataCodec.typeFloat, dataAttributes: 0x80)
            infos["F\(idx)Mn"] = SMCKeyInfo(key: "F\(idx)Mn", dataSize: 4, dataType: SMCDataCodec.typeFloat, dataAttributes: 0x80)
            infos["F\(idx)Mx"] = SMCKeyInfo(key: "F\(idx)Mx", dataSize: 4, dataType: SMCDataCodec.typeFloat, dataAttributes: 0x80)
            infos["F\(idx)Tg"] = SMCKeyInfo(key: "F\(idx)Tg", dataSize: 4, dataType: SMCDataCodec.typeFloat, dataAttributes: 0xD4)
            infos["F\(idx)Md"] = SMCKeyInfo(key: "F\(idx)Md", dataSize: 1, dataType: SMCDataCodec.typeUInt8, dataAttributes: 0xD4)
            vals["F\(idx)Ac"] = tgBytes
            vals["F\(idx)Mn"] = minBytes
            vals["F\(idx)Mx"] = maxBytes
            vals["F\(idx)Tg"] = tgBytes
            vals["F\(idx)Md"] = [fanModes[idx]]
        }
        self.state = OSAllocatedUnfairLock(initialState: State(keyInfos: infos, values: vals))
    }

    func keyInfo(for key: String) throws -> SMCKeyInfo {
        try state.withLock { s in
            guard let info = s.keyInfos[key] else { throw SMCError.keyNotFound(key) }
            return info
        }
    }

    func readRawBytes(for key: String) throws -> (info: SMCKeyInfo, bytes: [UInt8]) {
        try state.withLock { s in
            guard let info = s.keyInfos[key], let bytes = s.values[key] else {
                throw SMCError.keyNotFound(key)
            }
            s.readCounts[key, default: 0] += 1
            return (info, bytes)
        }
    }

    func writeRawBytes(_ bytes: [UInt8], for key: String) throws {
        try state.withLock { s in
            guard s.keyInfos[key] != nil else { throw SMCError.keyNotFound(key) }
            s.writeKeys.append(key)
            s.values[key] = bytes
            if key.hasSuffix("Tg") {
                s.values[key.replacingOccurrences(of: "Tg", with: "Ac")] = bytes
            }
        }
    }
}

// MARK: - Tests

@Suite("Helper Auth Prevention, LaunchDaemon Install & Apply Latency")
struct HelperAuthAndLatencyTests {
    @Test("Spurious-auth prevention: non-connected stale statuses always probe live helper before prompting")
    func spuriousAuthPreventedAcrossStaleStatuses() async throws {
        let staleStatuses: [HelperConnectionStatus] = [
            .notInstalled,
            .disconnected(reason: "正在连接后台服务"),
            .permissionDenied(reason: "临时权限校验失败"),
            .needsUpdate(installedVersion: "0.9.0", expectedVersion: MacFanCurveIdentifiers.helperVersion),
        ]

        for stale in staleStatuses {
            var probeCount = 0
            var installCount = 0
            var sleeps: [Int] = []

            let ready = try await HelperProvisioningCoordinator.ensureReady(
                currentStatus: { stale },
                recheckConnection: {
                    probeCount += 1
                    return .connected(version: MacFanCurveIdentifiers.helperVersion)
                },
                installHelper: { _ in
                    installCount += 1
                    return .installed
                },
                sleepMilliseconds: { sleeps.append($0) }
            )

            #expect(ready == true)
            #expect(probeCount == 1)
            #expect(installCount == 0)
            #expect(sleeps.isEmpty)
        }

        // Already connected fast path performs 0 probes and 0 installs.
        var connectedProbes = 0
        var connectedInstalls = 0
        let fastReady = try await HelperProvisioningCoordinator.ensureReady(
            currentStatus: { .connected(version: MacFanCurveIdentifiers.helperVersion) },
            recheckConnection: {
                connectedProbes += 1
                return .connected(version: MacFanCurveIdentifiers.helperVersion)
            },
            installHelper: { _ in
                connectedInstalls += 1
                return .installed
            },
            sleepMilliseconds: { _ in }
        )
        #expect(fastReady == true)
        #expect(connectedProbes == 0)
        #expect(connectedInstalls == 0)
    }

    @Test("Adaptive readiness polling connects at 40ms on fast startup and survives slower 1.5s+ syspolicyd scans")
    func adaptiveReadinessPollingAndUpgradePath() async throws {
        // 1. Fast fresh install: helper becomes ready on 1st post-install probe -> only 40ms sleep!
        var fastProbeIdx = 0
        var fastInstallFlags: [Bool] = []
        var fastSleeps: [Int] = []
        let fastReady = try await HelperProvisioningCoordinator.ensureReady(
            currentStatus: { .notInstalled },
            recheckConnection: {
                fastProbeIdx += 1
                return fastProbeIdx == 1 ? .notInstalled : .connected(version: MacFanCurveIdentifiers.helperVersion)
            },
            installHelper: { isUpgrade in
                fastInstallFlags.append(isUpgrade)
                return .installed
            },
            sleepMilliseconds: { fastSleeps.append($0) }
        )
        #expect(fastReady == true)
        #expect(fastInstallFlags == [false])
        #expect(fastSleeps == [40])

        // 2. Slow upgrade (e.g. 1.5s+ syspolicyd scan): stays patient beyond legacy 1.5s window and waits for new version
        var slowProbeIdx = 0
        var slowInstallFlags: [Bool] = []
        var slowSleeps: [Int] = []
        let slowReady = try await HelperProvisioningCoordinator.ensureReady(
            currentStatus: { .needsUpdate(installedVersion: "0.9.0", expectedVersion: MacFanCurveIdentifiers.helperVersion) },
            recheckConnection: {
                slowProbeIdx += 1
                if slowProbeIdx == 1 {
                    return .needsUpdate(installedVersion: "0.9.0", expectedVersion: MacFanCurveIdentifiers.helperVersion)
                }
                if slowProbeIdx <= 12 {
                    return .disconnected(reason: "启动中")
                }
                return .connected(version: MacFanCurveIdentifiers.helperVersion)
            },
            installHelper: { isUpgrade in
                slowInstallFlags.append(isUpgrade)
                return .installed
            },
            sleepMilliseconds: { slowSleeps.append($0) }
        )
        #expect(slowReady == true)
        #expect(slowInstallFlags == [true])
        #expect(slowSleeps.count == 12)
        #expect(slowSleeps.first == 40)
        #expect(slowSleeps.reduce(0, +) > 1500)

        // 3. Cancelled upgrade falls back to compatible older helper; cancelled fresh install exits quietly (false)
        let upgradeCancelled = try await HelperProvisioningCoordinator.ensureReady(
            currentStatus: { .needsUpdate(installedVersion: "0.9.0", expectedVersion: MacFanCurveIdentifiers.helperVersion) },
            recheckConnection: { .needsUpdate(installedVersion: "0.9.0", expectedVersion: MacFanCurveIdentifiers.helperVersion) },
            installHelper: { _ in .cancelled },
            sleepMilliseconds: { _ in }
        )
        #expect(upgradeCancelled == true)

        let freshCancelled = try await HelperProvisioningCoordinator.ensureReady(
            currentStatus: { .notInstalled },
            recheckConnection: { .notInstalled },
            installHelper: { _ in .cancelled },
            sleepMilliseconds: { _ in }
        )
        #expect(freshCancelled == false)

        // 4. Post-install daemon never comes up -> throws clear helperUnavailable timeout error
        do {
            _ = try await HelperProvisioningCoordinator.ensureReady(
                currentStatus: { .notInstalled },
                recheckConnection: { .disconnected(reason: "无响应") },
                installHelper: { _ in .installed },
                waitDelaysMs: [40, 60],
                sleepMilliseconds: { _ in }
            )
            Issue.record("Expected timeout error when helper never connects after install")
        } catch let error as FanControlError {
            if case .helperUnavailable = error {
                // Expected
            } else {
                Issue.record("Expected helperUnavailable, got \(error)")
            }
        }
    }

    @Test("LaunchDaemon plist includes ThrottleInterval=1 and install command omits destructive kickstart -k")
    func launchDaemonPlistAndInstallCommandAvoidThrottleStall() throws {
        #expect(MacFanCurveIdentifiers.helperVersion == "1.0.0")

        let xml = MacFanCurveIdentifiers.launchDaemonPlistContent()
        let parsed = try PropertyListSerialization.propertyList(from: Data(xml.utf8), options: [], format: nil)
        let dict = try #require(parsed as? [String: Any])
        #expect(dict["RunAtLoad"] as? Bool == true)
        #expect(dict["KeepAlive"] as? Bool == true)
        #expect(dict["ThrottleInterval"] as? Int == 1)

        let cmd = HelperLaunchDaemonCommandBuilder.installCommand(
            sourceBinaryPath: "/Applications/MacFanCurve.app/Contents/Library/HelperTools/org.macfancurve.helper",
            sourcePlistPath: "/tmp/test's path/org.macfancurve.helper.plist"
        )
        #expect(cmd.hasPrefix("set -e; "))
        #expect(cmd.contains("/bin/launchctl bootout 'system/org.macfancurve.helper'"))
        #expect(cmd.contains("/bin/launchctl bootstrap system '/Library/LaunchDaemons/org.macfancurve.helper.plist'"))
        #expect(!cmd.contains("kickstart -k"))
        #expect(!cmd.contains("kickstart"))
        #expect(cmd.contains("test'\"'\"'s path"))
    }

    @Test("LiveFanControlService.recheckHelperConnection is lightweight (0 SMC reads, no launch-restore trigger) and applyPreset reuses helper fans")
    func lightweightRecheckAndFastApplyTelemetryReuse() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macfancurve-lightweight-recheck-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let prefStore = PreferencesStore(directoryURL: dir)
        _ = try prefStore.update { prefs in
            prefs.restoreLastPresetOnLaunch = true
            prefs.lastActivePresetID = FanPreset.performanceSeedPresetID
        }
        let telemetry = CountingTelemetryProvider()
        let helper = LatencyHelperClientStub(installedOnDisk: true, reachable: true)
        let initialLanguage = MacFanCurveL10n.currentLanguage
        let service = MacFanCurveL10n.withLanguage(initialLanguage) {
            LiveFanControlService(
                telemetryProvider: telemetry,
                helperClient: helper,
                presetStore: PresetStore(directoryURL: dir, hardwareProfile: .mac15_6Default),
                preferencesStore: prefStore
            )
        }

        // Reset counters after init's one-time hardware probe.
        telemetry.resetReadCount()

        // 1. recheckHelperConnection transitions .disconnected -> .connected with ZERO SMC reads and ZERO write commands!
        #expect(await service.currentSnapshot.helperStatus == .disconnected(reason: MacFanCurveL10n.string("helper.status.connecting", language: initialLanguage)))
        await service.recheckHelperConnection()
        let afterRecheck = await service.currentSnapshot
        #expect(afterRecheck.helperStatus == .connected(version: MacFanCurveIdentifiers.helperVersion))
        #expect(afterRecheck.activeSelection == .preset(FanPreset.autoPresetID))
        #expect(telemetry.readCount == 0)
        #expect(helper.state.withLock { $0.commands } == [.ping])

        // 2. Repeated recheck with unchanged status does not bump snapshot.lastUpdated.
        let stampBefore = afterRecheck.lastUpdated
        await service.recheckHelperConnection()
        #expect(await service.currentSnapshot.lastUpdated == stampBefore)
        #expect(telemetry.readCount == 0)

        // 3. applyPreset reuses applied.fans returned by helper instead of running a full 40-sensor SMC sweep.
        try await service.applyPreset(id: FanPreset.lightSeedPresetID)
        let afterApply = await service.currentSnapshot
        let expectedRPM = FanCurvePoint.rpm(forPercent: FanCurveSpec.silentDefault.evaluateSpeedPercent(at: 48.0), minRPM: 2317, maxRPM: 6800)
        #expect(afterApply.activePresetID == FanPreset.lightSeedPresetID)
        #expect(afterApply.telemetry?.fans.first?.targetRPM == expectedRPM)
        #expect(telemetry.readCount == 0)
    }

    @Test("HelperCommandProcessor caches hardware fan ranges and SMCClient uses stepped 15.0s unlock policy with single-read fast paths")
    func helperRangeCacheAndSMCClientLatencyOptimizations() throws {
        // 1. HelperCommandProcessor caches fan hardware ranges so repeated setTarget/setFullBlast avoids extra readFans().
        let smcStub = CountingSMCController()
        let processor = HelperCommandProcessor(smcController: smcStub)

        let r1 = processor.handle(HelperRequest(command: .setTarget(spec: .linked(rpm: 3600), failsafeLeaseSeconds: 20)))
        #expect(r1.ok == true)
        let r2 = processor.handle(HelperRequest(command: .setTarget(spec: .linked(rpm: 4400), failsafeLeaseSeconds: 20)))
        #expect(r2.ok == true)
        let r3 = processor.handle(HelperRequest(command: .setFullBlast(failsafeLeaseSeconds: 20)))
        #expect(r3.ok == true)

        let counts = smcStub.state.withLock { ($0.readFansCalls, $0.setManualCalls) }
        #expect(counts.0 == 1) // Only readFans once on cold call; cached ranges reused on r2 and r3
        #expect(counts.1 == 3)

        // 2. Production SMC retry policy widens unlock window to 15.0s (30×100ms fast + 60×200ms stepped backoff).
        let prod = SMCRetryPolicy.production
        #expect(prod.manualUnlockFastSleeps == 30 && prod.manualUnlockFastDelayMicroseconds == 100_000)
        #expect(prod.manualUnlockSlowSleeps == 60 && prod.manualUnlockSlowDelayMicroseconds == 200_000)
        #expect(prod.totalManualUnlockBudgetSeconds == 15.0)
        #expect(prod.staleForceTestRetriggerThresholdMicroseconds == 3_000_000)
        #expect(prod.forceTestRetriggerDwellMicroseconds == 300_000)

        // 3. Warm Manual -> Manual fast path & setFullBlast do not perform redundant F0Md/F1Md reads.
        let transport = ReadCountingSMCTransport(ftst: 1, fanModes: [1, 1], fanTargets: [3200, 3200])
        let smc = LiveSMCProvider(transport: transport, retryPolicy: .production)
        let blastFans = try smc.setFullBlast()
        #expect(blastFans.count == 2)
        #expect(blastFans.allSatisfy { $0.targetRPM == 6800 && $0.isManual })

        // F0Md read twice total (initial + final readFansInternal); FNum is cached once discovered (1 read total).
        let (f0MdReads, fNumReads, writes) = transport.state.withLock {
            ($0.readCounts["F0Md"] ?? 0, $0.readCounts["FNum"] ?? 0, $0.writeKeys)
        }
        #expect(f0MdReads == 2)
        #expect(fNumReads == 1)
        #expect(writes == ["F0Tg", "F1Tg"])
    }
}
