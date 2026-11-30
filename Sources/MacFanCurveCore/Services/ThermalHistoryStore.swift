import Foundation
import os

/// Thread-safe 24-hour rolling thermal history store with two-tier compaction and throttled atomic JSON persistence.
///
/// - **Recent window** (`now - 15 min ... now`): retains samples at `>= 10s` spacing while keeping the live tip fresh.
/// - **Archive window** (`now - 24h ... now - 15 min`): compacts completed `120s` (2-minute) buckets into exact arithmetic means.
/// - **Retention cutoff**: strictly drops samples older than `now - 24h` on load, record, and snapshot queries.
public final class ThermalHistoryStore: Sendable {
    public static let defaultFileName = "thermal-history.json"
    public static let defaultRetentionWindow: TimeInterval = 86_400
    public static let defaultRecentWindow: TimeInterval = 900
    public static let defaultRecentMinInterval: TimeInterval = 10
    public static let defaultArchiveBucketSeconds: TimeInterval = 120
    public static let defaultPersistInterval: TimeInterval = 300

    public static var defaultFileURL: URL {
        MacFanCurveIdentifiers.defaultApplicationSupportURL.appendingPathComponent(defaultFileName)
    }

    struct Policy: Sendable {
        let retentionWindow: TimeInterval
        let recentWindow: TimeInterval
        let recentMinInterval: TimeInterval
        let archiveBucketSeconds: TimeInterval
    }

    struct State: Sendable {
        var series: [SensorCategory: [ThermalHistoryPoint]]
        var bucketRevision: UInt64
        var cachedSnapshot: ThermalHistorySnapshot
        var lastPersistedAt: Date?
        var lastCompactedCutoff: TimeInterval?
        var isDirty: Bool
    }

    struct PersistedPayload: Codable {
        var version: Int = 1
        var series: [String: [ThermalHistoryPoint]]
    }

    public let fileURL: URL
    public let persistInterval: TimeInterval
    let policy: Policy
    let state: OSAllocatedUnfairLock<State>
    let ioLock = OSAllocatedUnfairLock()

    public var retentionWindow: TimeInterval { policy.retentionWindow }
    public var recentWindow: TimeInterval { policy.recentWindow }
    public var recentMinInterval: TimeInterval { policy.recentMinInterval }
    public var archiveBucketSeconds: TimeInterval { policy.archiveBucketSeconds }

    public init(
        fileURL: URL = ThermalHistoryStore.defaultFileURL,
        retentionWindow: TimeInterval = ThermalHistoryStore.defaultRetentionWindow,
        recentWindow: TimeInterval = ThermalHistoryStore.defaultRecentWindow,
        recentMinInterval: TimeInterval = ThermalHistoryStore.defaultRecentMinInterval,
        archiveBucketSeconds: TimeInterval = ThermalHistoryStore.defaultArchiveBucketSeconds,
        persistInterval: TimeInterval = ThermalHistoryStore.defaultPersistInterval,
        now: Date = Date()
    ) {
        let clampedRetention = max(60, retentionWindow)
        let resolvedPolicy = Policy(
            retentionWindow: clampedRetention,
            recentWindow: max(0, min(recentWindow, clampedRetention)),
            recentMinInterval: max(1, recentMinInterval),
            archiveBucketSeconds: max(10, archiveBucketSeconds)
        )
        self.fileURL = fileURL
        self.persistInterval = max(0, persistInterval)
        self.policy = resolvedPolicy

        let loaded = Self.loadFromDisk(fileURL: fileURL, now: now, policy: resolvedPolicy)
        let initialRevision: UInt64 = loaded.isEmpty ? 0 : 1
        let initialSnapshot = ThermalHistorySnapshot(series: loaded, bucketRevision: initialRevision)
        let initialCutoff = Self.compactableCutoffEpoch(now: now, policy: resolvedPolicy)
        self.state = OSAllocatedUnfairLock(
            initialState: State(
                series: loaded,
                bucketRevision: initialRevision,
                cachedSnapshot: initialSnapshot,
                lastPersistedAt: nil,
                lastCompactedCutoff: initialCutoff,
                isDirty: false
            )
        )
    }

    /// Monotonic revision incremented only when a 10s/120s history bucket is appended, compacted, pruned, or reset.
    public var currentBucketRevision: UInt64 {
        state.withLock { $0.bucketRevision }
    }

    /// Records the arithmetic-mean temperature of each `ThermalSensorGroup` at `timestamp`.
    public func record(groups: [ThermalSensorGroup], at timestamp: Date = Date()) {
        guard !groups.isEmpty else { return }
        var values: [SensorCategory: Double] = [:]
        values.reserveCapacity(groups.count)
        for group in groups where !group.sensors.isEmpty {
            values[group.category] = group.averageCelsius
        }
        record(categoryTemperatures: values, at: timestamp)
    }

    /// Records the arithmetic-mean temperature of each `ThermalSensorGroup` and returns the updated
    /// 24-hour pruned/compacted snapshot under a single lock acquisition.
    @discardableResult
    public func recordAndSnapshot(
        groups: [ThermalSensorGroup],
        at timestamp: Date = Date()
    ) -> [SensorCategory: [ThermalHistoryPoint]] {
        recordAndHistorySnapshot(groups: groups, at: timestamp, reuseCachedSnapshotIfBucketUnchanged: false).series
    }

    /// Records the arithmetic-mean temperature of each `ThermalSensorGroup` and returns a `ThermalHistorySnapshot`.
    /// When `reuseCachedSnapshotIfBucketUnchanged` is `true` (e.g. Preferences window closed), sub-10s in-place
    /// live-tip mutations avoid cloning the 6 series arrays and return the cached snapshot until a bucket changes.
    @discardableResult
    public func recordAndHistorySnapshot(
        groups: [ThermalSensorGroup],
        at timestamp: Date = Date(),
        reuseCachedSnapshotIfBucketUnchanged: Bool = false
    ) -> ThermalHistorySnapshot {
        var values: [SensorCategory: Double] = [:]
        values.reserveCapacity(groups.count)
        for group in groups where !group.sensors.isEmpty {
            values[group.category] = group.averageCelsius
        }
        return recordAndHistorySnapshot(
            categoryTemperatures: values,
            at: timestamp,
            reuseCachedSnapshotIfBucketUnchanged: reuseCachedSnapshotIfBucketUnchanged
        )
    }

    /// Records a single category temperature sample at `timestamp`.
    public func record(category: SensorCategory, celsius: Double, at timestamp: Date = Date()) {
        record(categoryTemperatures: [category: celsius], at: timestamp)
    }

    /// Records category temperatures at `timestamp`, enforcing 24-hour retention, two-tier compaction,
    /// and throttled atomic JSON persistence (at most once per `persistInterval`).
    public func record(categoryTemperatures: [SensorCategory: Double], at timestamp: Date = Date()) {
        let validEntries = categoryTemperatures.filter { Self.isValidCelsius($0.value) }
        guard !validEntries.isEmpty else { return }
        _ = recordAndHistorySnapshotValidated(
            validEntries,
            at: timestamp,
            reuseCachedSnapshotIfBucketUnchanged: true
        )
    }

    /// Records category temperatures at `timestamp` and returns the pruned/compacted snapshot in a single pass.
    @discardableResult
    public func recordAndSnapshot(
        categoryTemperatures: [SensorCategory: Double],
        at timestamp: Date = Date()
    ) -> [SensorCategory: [ThermalHistoryPoint]] {
        recordAndHistorySnapshot(
            categoryTemperatures: categoryTemperatures,
            at: timestamp,
            reuseCachedSnapshotIfBucketUnchanged: false
        ).series
    }

    /// Records category temperatures at `timestamp` and returns a `ThermalHistorySnapshot` with `bucketRevision`.
    @discardableResult
    public func recordAndHistorySnapshot(
        categoryTemperatures: [SensorCategory: Double],
        at timestamp: Date = Date(),
        reuseCachedSnapshotIfBucketUnchanged: Bool = false
    ) -> ThermalHistorySnapshot {
        let validEntries = categoryTemperatures.filter { Self.isValidCelsius($0.value) }
        return recordAndHistorySnapshotValidated(
            validEntries,
            at: timestamp,
            reuseCachedSnapshotIfBucketUnchanged: reuseCachedSnapshotIfBucketUnchanged
        )
    }

    private func recordAndHistorySnapshotValidated(
        _ validEntries: [SensorCategory: Double],
        at timestamp: Date,
        reuseCachedSnapshotIfBucketUnchanged: Bool
    ) -> ThermalHistorySnapshot {
        let (emittedSnapshot, snapshotToPersist): (ThermalHistorySnapshot, [SensorCategory: [ThermalHistoryPoint]]?) = state.withLock { s in
            var hadOutOfOrderInsert = false
            var didMutateBuckets = false
            if !validEntries.isEmpty {
                for (category, celsius) in validEntries {
                    if let last = s.series[category]?.last, timestamp < last.timestamp {
                        hadOutOfOrderInsert = true
                    }
                    // Mutate in-place via Dictionary._modify so unique buffers avoid CoW array copies on sub-10s ticks.
                    if Self.insertSample(
                        ThermalHistoryPoint(timestamp: timestamp, celsius: celsius),
                        into: &s.series[category, default: []],
                        recentMinInterval: policy.recentMinInterval
                    ) {
                        didMutateBuckets = true
                    }
                }
                s.isDirty = true
            }

            if Self.pruneAndCompactIfNeeded(
                &s,
                now: timestamp,
                policy: policy,
                insertedTimestamp: validEntries.isEmpty ? nil : timestamp,
                hadOutOfOrderInsert: hadOutOfOrderInsert
            ) {
                didMutateBuckets = true
            }

            if didMutateBuckets {
                s.bucketRevision &+= 1
            }

            var toPersist: [SensorCategory: [ThermalHistoryPoint]]?
            if !validEntries.isEmpty {
                let shouldPersist = s.lastPersistedAt.map { timestamp.timeIntervalSince($0) >= persistInterval } ?? true
                if shouldPersist {
                    s.lastPersistedAt = timestamp
                    s.isDirty = false
                    toPersist = s.series
                }
            }

            let emitted: ThermalHistorySnapshot
            if reuseCachedSnapshotIfBucketUnchanged && !didMutateBuckets {
                emitted = s.cachedSnapshot
            } else {
                emitted = ThermalHistorySnapshot(series: s.series, bucketRevision: s.bucketRevision)
                s.cachedSnapshot = emitted
            }
            return (emitted, toPersist)
        }

        if let snapshotToPersist {
            persistAtomically(snapshotToPersist)
        }
        return emittedSnapshot
    }

    /// Returns a strictly 24-hour pruned, compacted history dictionary keyed by `SensorCategory`.
    public func snapshot(now: Date = Date()) -> [SensorCategory: [ThermalHistoryPoint]] {
        historySnapshot(now: now).series
    }

    /// Returns a strictly 24-hour pruned, compacted `ThermalHistorySnapshot` paired with `bucketRevision`.
    public func historySnapshot(now: Date = Date()) -> ThermalHistorySnapshot {
        state.withLock { s in
            if Self.pruneAndCompactIfNeeded(&s, now: now, policy: policy, insertedTimestamp: nil, hadOutOfOrderInsert: false) {
                s.bucketRevision &+= 1
            }
            let fresh = ThermalHistorySnapshot(series: s.series, bucketRevision: s.bucketRevision)
            s.cachedSnapshot = fresh
            return fresh
        }
    }

    /// Returns the 24-hour pruned history series for a single category.
    public func points(for category: SensorCategory, now: Date = Date()) -> [ThermalHistoryPoint] {
        snapshot(now: now)[category] ?? []
    }

    /// Clears all in-memory history series and advances `bucketRevision`.
    public func reset(now: Date = Date()) {
        state.withLock { s in
            s.series.removeAll()
            s.bucketRevision &+= 1
            s.cachedSnapshot = ThermalHistorySnapshot(series: [:], bucketRevision: s.bucketRevision)
            s.lastCompactedCutoff = Self.compactableCutoffEpoch(now: now, policy: policy)
            s.isDirty = true
        }
    }

    /// Flushes any pending history changes immediately to disk (e.g. before system sleep).
    public func flushNow(now: Date = Date()) {
        flushSynchronously(now: now)
    }

    /// Synchronously prunes and persists the latest history atomically to disk (safe for `applicationWillTerminate`).
    public func flushSynchronously(now: Date = Date()) {
        let toPersist: [SensorCategory: [ThermalHistoryPoint]]? = state.withLock { s in
            if Self.pruneAndCompactIfNeeded(&s, now: now, policy: policy, insertedTimestamp: nil, hadOutOfOrderInsert: false) {
                s.bucketRevision &+= 1
                s.cachedSnapshot = ThermalHistorySnapshot(series: s.series, bucketRevision: s.bucketRevision)
            }
            guard s.isDirty || !s.series.isEmpty else { return nil }
            s.lastPersistedAt = now
            s.isDirty = false
            return s.series
        }

        if let toPersist {
            persistAtomically(toPersist)
        }
    }

    // MARK: - Two-Tier Compaction & Pruning

    static func isValidCelsius(_ value: Double) -> Bool {
        value.isFinite && value > 0 && value < 135
    }

    /// Inserts `sample` into `points`, returning `true` when a new point/bucket was appended or inserted out-of-order,
    /// and `false` when only the live tip was updated in-place within the current `recentMinInterval` window.
    @discardableResult
    static func insertSample(
        _ sample: ThermalHistoryPoint,
        into points: inout [ThermalHistoryPoint],
        recentMinInterval: TimeInterval
    ) -> Bool {
        guard let last = points.last else { points.append(sample); return true }
        if sample.timestamp < last.timestamp {
            let idx = points.firstIndex { $0.timestamp >= sample.timestamp } ?? points.count
            if idx < points.count, points[idx].timestamp == sample.timestamp { points[idx] = sample } else { points.insert(sample, at: idx) }
            return true
        }
        if sample.timestamp == last.timestamp || (points.count >= 2 && last.timestamp.timeIntervalSince(points[points.count - 2].timestamp) < recentMinInterval) {
            points[points.count - 1] = sample
            return false
        }
        points.append(sample)
        return true
    }

    static func compactableCutoffEpoch(now: Date, policy: Policy) -> TimeInterval {
        let recentBoundary = now.timeIntervalSince1970 - policy.recentWindow
        return floor(recentBoundary / policy.archiveBucketSeconds) * policy.archiveBucketSeconds
    }

    /// Skips full-array compaction on routine ticks when no retention cutoff expired, no 120s archive
    /// bucket boundary rolled over, and no out-of-order/archive-backdated sample was inserted.
    /// Returns `true` if any category series was structurally modified by pruning or compaction.
    @discardableResult
    static func pruneAndCompactIfNeeded(
        _ state: inout State,
        now: Date,
        policy: Policy,
        insertedTimestamp: Date?,
        hadOutOfOrderInsert: Bool
    ) -> Bool {
        let cutoffEpoch = compactableCutoffEpoch(now: now, policy: policy)
        let cutoffDate = Date(timeIntervalSince1970: cutoffEpoch)
        let retentionCutoff = now.addingTimeInterval(-policy.retentionWindow)
        let cutoffChanged = state.lastCompactedCutoff != cutoffEpoch
        let insertedIntoArchive = insertedTimestamp.map { $0 < cutoffDate } ?? false

        if hadOutOfOrderInsert || insertedIntoArchive {
            let previous = state.series
            pruneAndCompactAll(&state.series, now: now, policy: policy)
            state.lastCompactedCutoff = cutoffEpoch
            return state.series != previous
        }

        var didMutate = false
        for category in Array(state.series.keys) {
            guard let points = state.series[category], let oldest = points.first?.timestamp else {
                if state.series.removeValue(forKey: category) != nil {
                    didMutate = true
                }
                continue
            }
            let needsRetentionPrune = oldest < retentionCutoff
            let needsArchiveCompact = cutoffChanged && oldest < cutoffDate
            if needsRetentionPrune || needsArchiveCompact {
                let compacted = pruneAndCompact(points, now: now, policy: policy, ensureSorted: false)
                if compacted != points {
                    didMutate = true
                }
                if compacted.isEmpty { state.series.removeValue(forKey: category) } else { state.series[category] = compacted }
            }
        }
        state.lastCompactedCutoff = cutoffEpoch
        return didMutate
    }
}
