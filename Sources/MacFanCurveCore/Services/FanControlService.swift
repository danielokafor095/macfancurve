import Foundation
import os

/// Primary backend contract consumed by `MacFanCurveApp` views and controllers.
public protocol FanControlService: Sendable {
    var presetStore: PresetStore { get }
    var preferencesStore: PreferencesStore { get }

    var currentSnapshot: MacFanCurveSnapshot { get async }
    var hardwareProfile: HardwareProfile { get async }

    func snapshotStream() -> AsyncStream<MacFanCurveSnapshot>
    func startMonitoring() async
    func stopMonitoring() async
    func refreshNow() async

    func applyPreset(_ preset: FanPreset) async throws
    func applyPreset(id: UUID) async throws
    func applyCustomTarget(_ target: FanTargetSpec) async throws
    func restoreAuto() async throws
    func applyFullBlast() async throws
    func dismissThermalOverrideAndRestoreAuto() async throws

    func recheckHelperConnection() async
    func updatePreferences(_ preferences: AppPreferences) async throws
    func setPreferencesWindowVisible(_ visible: Bool) async
    func flushHistoryNow() async

    /// Best-effort synchronous Auto restore intended for `NSApplicationDelegate.applicationWillTerminate(_:)`.
    func handleAppWillTerminateSynchronously()
}

public extension FanControlService {
    func setPreferencesWindowVisible(_ visible: Bool) async {}
    func flushHistoryNow() async {}
}

/// Thread-safe multicast `AsyncStream` broadcaster for `MacFanCurveSnapshot` updates.
public final class AsyncSnapshotBroadcaster: Sendable {
    private struct State: Sendable {
        var latest: MacFanCurveSnapshot
        var continuations: [UUID: AsyncStream<MacFanCurveSnapshot>.Continuation] = [:]
    }

    private let state: OSAllocatedUnfairLock<State>

    public init(initial: MacFanCurveSnapshot) {
        self.state = OSAllocatedUnfairLock(initialState: State(latest: initial))
    }

    public var latest: MacFanCurveSnapshot {
        state.withLock { $0.latest }
    }

    public func publish(_ snapshot: MacFanCurveSnapshot) {
        let targets: [AsyncStream<MacFanCurveSnapshot>.Continuation] = state.withLock { s in
            s.latest = snapshot
            return Array(s.continuations.values)
        }
        for continuation in targets {
            continuation.yield(snapshot)
        }
    }

    public func makeStream() -> AsyncStream<MacFanCurveSnapshot> {
        let token = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let current = state.withLock { s -> MacFanCurveSnapshot in
                s.continuations[token] = continuation
                return s.latest
            }
            continuation.yield(current)

            continuation.onTermination = { [weak self] _ in
                self?.state.withLock { s in
                    _ = s.continuations.removeValue(forKey: token)
                }
            }
        }
    }

    public func finishAll() {
        let targets: [AsyncStream<MacFanCurveSnapshot>.Continuation] = state.withLock { s in
            let all = Array(s.continuations.values)
            s.continuations.removeAll()
            return all
        }
        for continuation in targets {
            continuation.finish()
        }
    }
}
