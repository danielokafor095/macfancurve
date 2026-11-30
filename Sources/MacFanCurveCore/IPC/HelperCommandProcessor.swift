import Foundation
import Darwin
import SMCKit
import os

/// Stateful, unit-testable command processor for `MacFanCurveHelper` handling:
/// - Strict hardware min/max RPM clamping
/// - Client heartbeat / disconnect failsafe lease expiration (auto-restores System Auto)
/// - Sleep/wake pre-sleep Auto restore and post-wake manual target re-apply
public final class HelperCommandProcessor: Sendable {
    private struct State: Sendable {
        var manualControlActive: Bool = false
        var activeManualTargets: [Int: Int]? = nil
        var activeLeaseDurationSeconds: Double? = nil
        var leaseExpiresAt: Date? = nil
        var leaseGeneration: UInt64 = 0
        var savedTargetsBeforeSleep: [Int: Int]? = nil
        var savedLeaseDurationBeforeSleep: Double? = nil
        var cachedFanRanges: [FanHardwareRange]? = nil
        var startedAt: Date
        var onLeaseStateChanged: (@Sendable () -> Void)? = nil
    }

    private let smcController: any SMCFanControlling
    /// Serializes SMC control transitions (`.setAuto`/`.setFullBlast`/`.setTarget`/failsafe/shutdown/sleep-wake)
    /// while keeping read-only `.ping`/`.getStatus`/`.heartbeat` and deadline queries completely lock-free.
    /// Strict lock hierarchy: `controlLock` -> `state` (always invoke `notifyLeaseStateChanged()` outside both).
    private let controlLock = NSLock()
    private let state: OSAllocatedUnfairLock<State>
    private let nowProvider: @Sendable () -> Date
    private let minimumLeaseSeconds: Double

    public convenience init(
        smcController: any SMCFanControlling,
        nowProvider: @escaping @Sendable () -> Date = Date.init
    ) {
        self.init(
            smcController: smcController,
            nowProvider: nowProvider,
            minimumLeaseSeconds: 3.0
        )
    }

    init(
        smcController: any SMCFanControlling,
        nowProvider: @escaping @Sendable () -> Date = Date.init,
        minimumLeaseSeconds: Double
    ) {
        self.smcController = smcController
        self.nowProvider = nowProvider
        self.minimumLeaseSeconds = max(0.01, minimumLeaseSeconds)
        self.state = OSAllocatedUnfairLock(initialState: State(startedAt: nowProvider()))
    }

    /// Returns the active failsafe lease deadline paired with the processor's current clock,
    /// or `nil` when in Auto mode or when failsafe lease expiration is disabled.
    public func currentFailsafeLeaseDeadline() -> (deadline: Date, now: Date)? {
        let now = nowProvider()
        return state.withLock { s in
            guard s.manualControlActive, let expires = s.leaseExpiresAt else { return nil }
            return (expires, now)
        }
    }

    func setLeaseStateChangeHandler(_ handler: (@Sendable () -> Void)?) {
        state.withLock { $0.onLeaseStateChanged = handler }
    }

    /// Handles one typed `HelperRequest` after peer security validation has passed.
    public func handle(_ request: HelperRequest) -> HelperResponse {
        guard request.protocolVersion == MacFanCurveIdentifiers.helperProtocolVersion else {
            return .failure(
                requestID: request.id,
                code: .protocolVersionMismatch,
                message: MacFanCurveL10n.format(
                    "helper.ipc.protocol_mismatch",
                    fallback: "Incompatible protocol version (client %d, helper %d)",
                    request.protocolVersion,
                    MacFanCurveIdentifiers.helperProtocolVersion
                )
            )
        }

        let now = nowProvider()

        switch request.command {
        case .ping:
            return .success(requestID: request.id, payload: .pong(daemonInfo(now: now)))

        case .getStatus:
            do {
                let rawFans = try smcController.readFans()
                let fanCount = rawFans.count
                let fans = rawFans.map { FanInfo(smcReading: $0, fanCount: fanCount) }
                cacheFanRanges(from: rawFans)
                return .success(requestID: request.id, payload: .status(info: daemonInfo(now: now), fans: fans))
            } catch {
                return .failure(requestID: request.id, code: .smcFailure, message: error.localizedDescription)
            }

        case .setAuto:
            let response: HelperResponse = controlLock.withLock {
                do {
                    let rawFans = try smcController.setAutoMode()
                    let fanCount = rawFans.count
                    let fans = rawFans.map { FanInfo(smcReading: $0, fanCount: fanCount) }
                    cacheFanRanges(from: rawFans)
                    state.withLock { s in
                        s.manualControlActive = false
                        s.activeManualTargets = nil
                        s.activeLeaseDurationSeconds = nil
                        s.leaseExpiresAt = nil
                        s.leaseGeneration &+= 1
                        s.savedTargetsBeforeSleep = nil
                        s.savedLeaseDurationBeforeSleep = nil
                    }
                    return .success(
                        requestID: request.id,
                        payload: .applied(AppliedFanState(fans: fans, manualControlActive: false, clampedTargets: nil))
                    )
                } catch {
                    return .failure(requestID: request.id, code: .smcFailure, message: error.localizedDescription)
                }
            }
            if response.ok {
                notifyLeaseStateChanged()
            }
            return response

        case .setFullBlast(let leaseSeconds):
            let response: HelperResponse = controlLock.withLock {
                do {
                    let appliedRaw: [SMCFanReading]
                    let maxTargets: [Int: Int]
                    if let ranges = state.withLock({ $0.cachedFanRanges }), !ranges.isEmpty {
                        maxTargets = Dictionary(uniqueKeysWithValues: ranges.map { ($0.index, $0.maxRPM) })
                        appliedRaw = try smcController.setManualTargets(maxTargets)
                    } else {
                        appliedRaw = try smcController.setFullBlast()
                        guard !appliedRaw.isEmpty else {
                            return .failure(
                                requestID: request.id,
                                code: .smcFailure,
                                message: MacFanCurveL10n.string("helper.ipc.no_fans", fallback: "This Mac has no built-in fans to control")
                            )
                        }
                        maxTargets = Dictionary(uniqueKeysWithValues: appliedRaw.map { ($0.index, $0.maxRPM) })
                    }
                    cacheFanRanges(from: appliedRaw)
                    let applied = appliedRaw.map { FanInfo(smcReading: $0, fanCount: appliedRaw.count) }
                    recordManualStateLocked(targets: maxTargets, leaseSeconds: leaseSeconds, now: nowProvider())
                    return .success(
                        requestID: request.id,
                        payload: .applied(AppliedFanState(fans: applied, manualControlActive: true, clampedTargets: maxTargets))
                    )
                } catch {
                    return .failure(requestID: request.id, code: .smcFailure, message: error.localizedDescription)
                }
            }
            if response.ok {
                notifyLeaseStateChanged()
            }
            return response

        case .setTarget(let spec, let leaseSeconds):
            let response: HelperResponse = controlLock.withLock {
                do {
                    let ranges: [FanHardwareRange]
                    if let cached = state.withLock({ $0.cachedFanRanges }), !cached.isEmpty {
                        ranges = cached
                    } else {
                        let currentFans = try smcController.readFans()
                        guard !currentFans.isEmpty else {
                            return .failure(
                                requestID: request.id,
                                code: .smcFailure,
                                message: MacFanCurveL10n.string("helper.ipc.no_fans", fallback: "This Mac has no built-in fans to control")
                            )
                        }
                        ranges = Self.makeHardwareRanges(from: currentFans)
                        state.withLock { $0.cachedFanRanges = ranges }
                    }
                    let clampedTargets = spec.resolvedPerFanTargets(for: ranges)
                    let appliedRaw = try smcController.setManualTargets(clampedTargets)
                    cacheFanRanges(from: appliedRaw)
                    let applied = appliedRaw.map { FanInfo(smcReading: $0, fanCount: appliedRaw.count) }
                    recordManualStateLocked(targets: clampedTargets, leaseSeconds: leaseSeconds, now: nowProvider())
                    return .success(
                        requestID: request.id,
                        payload: .applied(AppliedFanState(fans: applied, manualControlActive: true, clampedTargets: clampedTargets))
                    )
                } catch {
                    return .failure(requestID: request.id, code: .smcFailure, message: error.localizedDescription)
                }
            }
            if response.ok {
                notifyLeaseStateChanged()
            }
            return response

        case .heartbeat(let leaseSeconds):
            let updatedLease = state.withLock { s -> Bool in
                guard s.manualControlActive else { return false }
                let sanitized = sanitizeLease(leaseSeconds)
                s.activeLeaseDurationSeconds = sanitized
                s.leaseExpiresAt = sanitized.map { now.addingTimeInterval($0) }
                s.leaseGeneration &+= 1
                return true
            }
            if updatedLease {
                notifyLeaseStateChanged()
            }
            return .success(requestID: request.id, payload: .pong(daemonInfo(now: now)))
        }
    }

    /// Checks whether a manual control heartbeat lease has expired; if so, restores System Auto immediately.
    @discardableResult
    public func checkFailsafeLeaseExpiration() -> Bool {
        let didRestore: Bool = controlLock.withLock {
            let now = nowProvider()
            let shouldRestore: Bool = state.withLock { s in
                guard s.manualControlActive, let expires = s.leaseExpiresAt, now >= expires else { return false }
                s.manualControlActive = false
                s.activeManualTargets = nil
                s.activeLeaseDurationSeconds = nil
                s.leaseExpiresAt = nil
                s.leaseGeneration &+= 1
                return true
            }
            guard shouldRestore else { return false }
            _ = try? smcController.setAutoMode()
            return true
        }
        if didRestore {
            notifyLeaseStateChanged()
        }
        return didRestore
    }

    /// Invoked on daemon `SIGTERM`/`SIGINT` shutdown so fans are never stranded in manual mode.
    public func restoreAutoOnShutdown() {
        controlLock.withLock {
            _ = try? smcController.setAutoMode()
            state.withLock { s in
                s.manualControlActive = false
                s.activeManualTargets = nil
                s.activeLeaseDurationSeconds = nil
                s.leaseExpiresAt = nil
                s.leaseGeneration &+= 1
                s.savedTargetsBeforeSleep = nil
                s.savedLeaseDurationBeforeSleep = nil
            }
        }
        notifyLeaseStateChanged()
    }

    /// Invoked on `kIOMessageSystemWillSleep` before `IOAllowPowerChange`.
    public func handleSystemWillSleep() {
        let didRestore: Bool = controlLock.withLock {
            let shouldRestore: Bool = state.withLock { s in
                guard s.manualControlActive, let targets = s.activeManualTargets else { return false }
                s.savedTargetsBeforeSleep = targets
                s.savedLeaseDurationBeforeSleep = s.activeLeaseDurationSeconds
                // Pause active lease while asleep so waking after > leaseDuration does not trip failsafe.
                s.manualControlActive = false
                s.activeManualTargets = nil
                s.activeLeaseDurationSeconds = nil
                s.leaseExpiresAt = nil
                s.leaseGeneration &+= 1
                return true
            }
            if shouldRestore {
                _ = try? smcController.setAutoMode()
            }
            return shouldRestore
        }
        if didRestore {
            notifyLeaseStateChanged()
        }
    }

    /// Invoked ~2.5s after `kIOMessageSystemHasPoweredOn` to restore active manual targets if still requested.
    public func handleSystemHasPoweredOn() {
        let didRestore: Bool = controlLock.withLock {
            let targetsToRestore: (targets: [Int: Int], lease: Double?)? = state.withLock { s in
                guard let saved = s.savedTargetsBeforeSleep else { return nil }
                let lease = s.savedLeaseDurationBeforeSleep
                s.savedTargetsBeforeSleep = nil
                s.savedLeaseDurationBeforeSleep = nil
                return (saved, lease)
            }
            guard let restore = targetsToRestore else { return false }
            guard (try? smcController.setManualTargets(restore.targets)) != nil else { return false }
            recordManualStateLocked(targets: restore.targets, leaseSeconds: restore.lease, now: nowProvider())
            return true
        }
        if didRestore {
            notifyLeaseStateChanged()
        }
    }

    private func cacheFanRanges(from rawFans: [SMCFanReading]) {
        guard !rawFans.isEmpty else { return }
        let ranges = Self.makeHardwareRanges(from: rawFans)
        state.withLock { $0.cachedFanRanges = ranges }
    }

    private static func makeHardwareRanges(from rawFans: [SMCFanReading]) -> [FanHardwareRange] {
        let fanCount = rawFans.count
        return rawFans.map {
            FanHardwareRange(index: $0.index, rawLabel: $0.label, minRPM: $0.minRPM, maxRPM: $0.maxRPM, fanCount: fanCount)
        }
    }

    private func recordManualStateLocked(targets: [Int: Int], leaseSeconds: Double?, now: Date) {
        let sanitized = sanitizeLease(leaseSeconds)
        state.withLock { s in
            s.manualControlActive = true
            s.activeManualTargets = targets
            s.activeLeaseDurationSeconds = sanitized
            s.leaseExpiresAt = sanitized.map { now.addingTimeInterval($0) }
            s.leaseGeneration &+= 1
            // Any explicit manual update supersedes pending post-wake restoration.
            s.savedTargetsBeforeSleep = nil
            s.savedLeaseDurationBeforeSleep = nil
        }
    }

    private func notifyLeaseStateChanged() {
        let handler = state.withLock { $0.onLeaseStateChanged }
        handler?()
    }

    private func sanitizeLease(_ leaseSeconds: Double?) -> Double? {
        guard let leaseSeconds else { return nil }
        return min(max(leaseSeconds, minimumLeaseSeconds), 300.0)
    }

    private func daemonInfo(now: Date) -> HelperDaemonInfo {
        state.withLock { s in
            let remaining = s.leaseExpiresAt.map { max(0, $0.timeIntervalSince(now)) }
            return HelperDaemonInfo(
                helperVersion: MacFanCurveIdentifiers.helperVersion,
                protocolVersion: MacFanCurveIdentifiers.helperProtocolVersion,
                pid: getpid(),
                uptimeSeconds: max(0, now.timeIntervalSince(s.startedAt)),
                manualControlActive: s.manualControlActive,
                failsafeLeaseRemainingSeconds: remaining
            )
        }
    }
}
