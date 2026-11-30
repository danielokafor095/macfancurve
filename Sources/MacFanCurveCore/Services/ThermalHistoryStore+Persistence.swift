import Foundation

extension ThermalHistoryStore {
    // MARK: - Two-Tier Archive Compaction

    static func pruneAndCompactAll(
        _ series: inout [SensorCategory: [ThermalHistoryPoint]],
        now: Date,
        policy: Policy,
        ensureSorted: Bool = false
    ) {
        for category in Array(series.keys) {
            let compacted = pruneAndCompact(series[category] ?? [], now: now, policy: policy, ensureSorted: ensureSorted)
            if compacted.isEmpty { series.removeValue(forKey: category) } else { series[category] = compacted }
        }
    }

    static func pruneAndCompact(
        _ points: [ThermalHistoryPoint],
        now: Date,
        policy: Policy,
        ensureSorted: Bool
    ) -> [ThermalHistoryPoint] {
        guard !points.isEmpty else { return [] }

        let retentionCutoff = now.addingTimeInterval(-policy.retentionWindow)
        var retained = points.filter { $0.timestamp >= retentionCutoff && isValidCelsius($0.celsius) }
        guard !retained.isEmpty else { return [] }
        if ensureSorted { retained.sort { $0.timestamp < $1.timestamp } }

        // Only compact buckets whose entire span ended before `now - recentWindow` so each 120s
        // bucket is compacted once into its exact unweighted arithmetic mean with zero drift.
        let compactableCutoff = Date(timeIntervalSince1970: compactableCutoffEpoch(now: now, policy: policy))

        var archive: [ThermalHistoryPoint] = []
        var recent: [ThermalHistoryPoint] = []
        archive.reserveCapacity(min(retained.count, 720))
        recent.reserveCapacity(min(retained.count, 128))
        for point in retained {
            if point.timestamp < compactableCutoff { archive.append(point) } else { recent.append(point) }
        }

        return compactIntoBuckets(archive, bucketSeconds: policy.archiveBucketSeconds)
            + thinRecentSeries(recent, minInterval: policy.recentMinInterval)
    }

    private static func compactIntoBuckets(
        _ points: [ThermalHistoryPoint],
        bucketSeconds: TimeInterval
    ) -> [ThermalHistoryPoint] {
        guard !points.isEmpty else { return [] }
        var result: [ThermalHistoryPoint] = []
        result.reserveCapacity(min(points.count, 720))

        var currentBucket = Int64(floor(points[0].timestamp.timeIntervalSince1970 / bucketSeconds))
        var sumTemp = 0.0
        var sumEpoch = 0.0
        var count = 0

        func flushBucket() {
            guard count > 0 else { return }
            let bucketStart = Double(currentBucket) * bucketSeconds
            let meanEpoch = min(max(sumEpoch / Double(count), bucketStart), bucketStart + bucketSeconds - 0.001)
            result.append(ThermalHistoryPoint(timestamp: Date(timeIntervalSince1970: meanEpoch), celsius: sumTemp / Double(count)))
        }

        for point in points {
            let idx = Int64(floor(point.timestamp.timeIntervalSince1970 / bucketSeconds))
            if idx != currentBucket {
                flushBucket()
                currentBucket = idx
                sumTemp = point.celsius
                sumEpoch = point.timestamp.timeIntervalSince1970
                count = 1
            } else {
                sumTemp += point.celsius
                sumEpoch += point.timestamp.timeIntervalSince1970
                count += 1
            }
        }
        flushBucket()
        return result
    }

    private static func thinRecentSeries(_ points: [ThermalHistoryPoint], minInterval: TimeInterval) -> [ThermalHistoryPoint] {
        guard points.count > 2 else { return points }
        var result: [ThermalHistoryPoint] = [points[0]]
        result.reserveCapacity(min(points.count, 110))
        for index in 1..<(points.count - 1) {
            if let committed = result.last, points[index].timestamp.timeIntervalSince(committed.timestamp) >= minInterval {
                result.append(points[index])
            }
        }
        if let tip = points.last {
            if let last = result.last, tip.timestamp == last.timestamp {
                result[result.count - 1] = tip
            } else {
                result.append(tip)
            }
        }
        return result
    }

    // MARK: - Persistence

    func persistAtomically(_ series: [SensorCategory: [ThermalHistoryPoint]]) {
        let encodedSeries = Dictionary(uniqueKeysWithValues: series.compactMap { category, points in
            points.isEmpty ? nil : (category.rawValue, points)
        })
        let payload = PersistedPayload(series: encodedSeries)
        ioLock.withLock {
            do {
                try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                let data = try Self.makeEncoder().encode(payload)
                try data.write(to: fileURL, options: [.atomic])
            } catch {
                // Persistence failure must never disrupt live telemetry or app termination.
            }
        }
    }

    static func loadFromDisk(fileURL: URL, now: Date, policy: Policy) -> [SensorCategory: [ThermalHistoryPoint]] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [:] }
        do {
            let payload = try makeDecoder().decode(PersistedPayload.self, from: Data(contentsOf: fileURL))
            var loaded: [SensorCategory: [ThermalHistoryPoint]] = [:]
            for (rawCategory, points) in payload.series {
                if let category = SensorCategory(rawValue: rawCategory) {
                    loaded[category] = points
                }
            }
            pruneAndCompactAll(&loaded, now: now, policy: policy, ensureSorted: true)
            return loaded
        } catch {
            // Corrupt or unreadable history file recovers silently to empty state.
            return [:]
        }
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}
