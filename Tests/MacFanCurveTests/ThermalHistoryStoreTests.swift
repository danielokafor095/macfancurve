import Foundation
import Testing
import os
@testable import MacFanCurveCore
@testable import SMCKit

private final class HistoryTestTelemetryProvider: SMCTelemetryProviding, Sendable {
    let tempLock: OSAllocatedUnfairLock<Double>
    let chip: AppleSiliconChipInfo
    let hasFans: Bool

    init(cpuTemp: Double = 54.0, hasFans: Bool = true, chip: AppleSiliconChipInfo? = nil) {
        self.tempLock = OSAllocatedUnfairLock(initialState: cpuTemp)
        self.hasFans = hasFans
        self.chip = chip ?? AppleSiliconChipInfo.parse(
            brandString: "Apple M3 Pro",
            modelIdentifier: "Mac15,6",
            cpuCoreTopologyLabel: "5P + 6E"
        )
    }

    func setTemp(_ value: Double) {
        tempLock.withLock { $0 = value }
    }

    func hardwareModelIdentifier() -> String { chip.modelIdentifier }
    func chipInfo() -> AppleSiliconChipInfo { chip }

    func readSnapshot() throws -> SMCHardwareSnapshot {
        let cpu = tempLock.withLock { $0 }
        let fans: [SMCFanReading] = hasFans
            ? [
                SMCFanReading(index: 0, label: "Left side", actualRPM: 2400, minRPM: 2317, maxRPM: 6800, targetRPM: 2400, isManual: false),
                SMCFanReading(index: 1, label: "Right side", actualRPM: 2400, minRPM: 2317, maxRPM: 6800, targetRPM: 2400, isManual: false),
            ]
            : []
        return SMCHardwareSnapshot(
            hardwareModel: chip.modelIdentifier,
            chipDisplayName: chip.chipDisplayName,
            fans: fans,
            temperatures: [
                SMCTemperatureReading(id: "Tp04", name: "性能核区传感器 1", kind: .cpu, celsius: cpu + 1.0),
                SMCTemperatureReading(id: "Te04", name: "能效核区传感器 1", kind: .cpu, celsius: cpu - 1.0),
                SMCTemperatureReading(id: "Tg00", name: "GPU 传感器 1", kind: .gpu, celsius: cpu - 9.0),
            ],
            forceTestEnabled: hasFans ? false : nil
        )
    }
}

private final class HistoryTestHelperClient: HelperIPCClientProtocol, Sendable {
    func isHelperInstalledOnDisk() -> Bool { false }
    func send(_ command: HelperCommand, timeoutSeconds: Double) async throws -> HelperResponse {
        throw FanControlError.helperNotInstalled
    }
    func sendSynchronously(_ command: HelperCommand, timeoutSeconds: Double) throws -> HelperResponse {
        throw FanControlError.helperNotInstalled
    }
}

@Suite("ThermalHistoryStore 24-Hour Retention, Compaction, Persistence & Service Wiring")
struct ThermalHistoryStoreTests {
    private func makeTempFileURL(_ prefix: String = "thermal-history") -> (dir: URL, file: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macfancurve-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        return (dir, dir.appendingPathComponent(ThermalHistoryStore.defaultFileName))
    }

    @Test("Records immediate first sample, tracks live tip without 2s explosion, and commits >=10s recent points")
    func immediateFirstSampleAndRecentResolution() {
        let (dir, file) = makeTempFileURL("recent")
        defer { try? FileManager.default.removeItem(at: dir) }

        let base = Date(timeIntervalSince1970: 1_700_000_040) // aligned to 120s
        let store = ThermalHistoryStore(fileURL: file, now: base)

        // Immediate first sample
        store.record(category: .cpu, celsius: 45.0, at: base)
        let first = store.points(for: .cpu, now: base)
        #expect(first.count == 1)
        #expect(first[0].timestamp == base)
        #expect(first[0].celsius == 45.0)

        // Pump 2-second ticks for 34 seconds
        for step in stride(from: 2, through: 34, by: 2) {
            let ts = base.addingTimeInterval(TimeInterval(step))
            store.record(category: .cpu, celsius: 45.0 + Double(step) * 0.1, at: ts)
        }

        let after34s = store.points(for: .cpu, now: base.addingTimeInterval(34))
        // Expect anchor 0s, committed 10s, 20s, 30s, plus live tip 34s -> 5 points (not 18!)
        #expect(after34s.count == 5)
        #expect(after34s.map { Int($0.timestamp.timeIntervalSince(base)) } == [0, 10, 20, 30, 34])
        #expect(abs((after34s.last?.celsius ?? 0) - 48.4) < 0.0001)
    }

    @Test("Strictly enforces 24-hour rolling cutoff on record, snapshot query, and disk load")
    func twentyFourHourCutoffPruning() {
        let (dir, file) = makeTempFileURL("cutoff")
        defer { try? FileManager.default.removeItem(at: dir) }

        let start = Date(timeIntervalSince1970: 1_700_000_040)
        let store = ThermalHistoryStore(fileURL: file, now: start)

        store.record(category: .cpu, celsius: 40.0, at: start) // will be 24h + 10m old
        store.record(category: .cpu, celsius: 50.0, at: start.addingTimeInterval(900)) // 23h 55m old at T+24h10m
        store.record(category: .cpu, celsius: 60.0, at: start.addingTimeInterval(86_400 + 600)) // now = T + 24h10m

        let queryNow = start.addingTimeInterval(86_400 + 600)
        let points = store.points(for: .cpu, now: queryNow)
        #expect(points.count == 2)
        #expect(points.allSatisfy { $0.timestamp >= queryNow.addingTimeInterval(-86_400) })
        #expect(abs(points[0].celsius - 50.0) < 0.001)
        #expect(abs(points[1].celsius - 60.0) < 0.001)

        // Flush and advance 25 hours -> reloading from disk prunes everything older than 24h
        store.flushSynchronously(now: queryNow)
        let futureReload = ThermalHistoryStore(fileURL: file, now: queryNow.addingTimeInterval(86_401))
        #expect(futureReload.snapshot(now: queryNow.addingTimeInterval(86_401)).isEmpty)
    }

    @Test("Compacts 15m..24h history into exact 120s arithmetic-mean buckets with bounded 24h ceiling")
    func twoTierCompactionAndExactBucketMeans() {
        let (dir, file) = makeTempFileURL("compact")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Aligned base so 120s bucket boundaries are exact multiples of 120.
        let t0 = Date(timeIntervalSince1970: 1_700_000_040)
        let store = ThermalHistoryStore(fileURL: file, persistInterval: 3600, now: t0)

        // Record 4 samples inside the exact same 120s bucket [t0, t0 + 120): 40, 44, 48, 52 -> mean = 46.0
        store.record(category: .gpu, celsius: 40.0, at: t0.addingTimeInterval(0))
        store.record(category: .gpu, celsius: 44.0, at: t0.addingTimeInterval(30))
        store.record(category: .gpu, celsius: 48.0, at: t0.addingTimeInterval(60))
        store.record(category: .gpu, celsius: 52.0, at: t0.addingTimeInterval(90))

        // Advance 30 minutes so [t0, t0 + 120) is strictly in archive zone (< now - 900)
        let tLater = t0.addingTimeInterval(1800)
        store.record(category: .gpu, celsius: 60.0, at: tLater)

        let gpuPoints = store.points(for: .gpu, now: tLater)
        #expect(gpuPoints.count == 2)
        #expect(abs(gpuPoints[0].celsius - 46.0) < 0.0001)
        #expect(abs(gpuPoints[1].celsius - 60.0) < 0.0001)

        // Stress-test a full 25-hour continuous stream at 10-second intervals (9,001 samples!)
        let stressStore = ThermalHistoryStore(fileURL: dir.appendingPathComponent("stress.json"), persistInterval: 99_999, now: t0)
        let totalSeconds = 25 * 3600
        for offset in stride(from: 0, through: totalSeconds, by: 10) {
            let ts = t0.addingTimeInterval(TimeInterval(offset))
            let temp = 42.0 + 10.0 * sin(Double(offset) / 3600.0)
            stressStore.record(category: .cpu, celsius: temp, at: ts)
        }

        let endNow = t0.addingTimeInterval(TimeInterval(totalSeconds))
        let cpuPoints = stressStore.points(for: .cpu, now: endNow)
        // Full 24h ceiling: ~712 archive 120s buckets + ~90..102 recent 10s points <= 820
        #expect(cpuPoints.count >= 750 && cpuPoints.count <= 820)
        #expect(cpuPoints.allSatisfy { $0.timestamp >= endNow.addingTimeInterval(-86_400) })
        // Monotonically increasing timestamps
        for idx in 1..<cpuPoints.count {
            #expect(cpuPoints[idx].timestamp > cpuPoints[idx - 1].timestamp)
        }
    }

    @Test("Throttles disk persistence to 60s, supports flushSynchronously(), and recovers silently from corrupt/missing JSON")
    func persistenceThrottleFlushAndCorruptResilience() throws {
        let (dir, file) = makeTempFileURL("persist")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Missing file initializes cleanly to empty without crashing
        let base = Date(timeIntervalSince1970: 1_700_000_040)
        let store = ThermalHistoryStore(fileURL: file, persistInterval: 60, now: base)
        #expect(store.snapshot(now: base).isEmpty)

        // First record persists immediately
        store.record(category: .cpu, celsius: 48.0, at: base)
        #expect(FileManager.default.fileExists(atPath: file.path))

        // Record at +20s is throttled (< 60s), so disk reload still sees only 1 point
        store.record(category: .cpu, celsius: 52.0, at: base.addingTimeInterval(20))
        let reloadWhileThrottled = ThermalHistoryStore(fileURL: file, now: base.addingTimeInterval(20))
        #expect(reloadWhileThrottled.points(for: .cpu, now: base.addingTimeInterval(20)).count == 1)

        // flushSynchronously() persists immediately regardless of throttle window
        store.flushSynchronously(now: base.addingTimeInterval(20))
        let reloadAfterFlush = ThermalHistoryStore(fileURL: file, now: base.addingTimeInterval(20))
        let flushedPoints = reloadAfterFlush.points(for: .cpu, now: base.addingTimeInterval(20))
        #expect(flushedPoints.count == 2)
        #expect(abs(flushedPoints[1].celsius - 52.0) < 0.0001)

        // Invalid readings are ignored
        store.record(categoryTemperatures: [.cpu: .nan, .gpu: 0, .storage: -10, .battery: 150], at: base.addingTimeInterval(30))
        #expect(store.points(for: .gpu, now: base.addingTimeInterval(30)).isEmpty)

        // Corrupt JSON file recovers silently to empty without throwing/crashing
        let corruptURL = dir.appendingPathComponent("corrupt-history.json")
        try Data("{ invalid json !!!".utf8).write(to: corruptURL)
        let recovered = ThermalHistoryStore(fileURL: corruptURL, now: base)
        #expect(recovered.snapshot(now: base).isEmpty)
        recovered.record(category: .battery, celsius: 31.5, at: base)
        recovered.flushSynchronously(now: base)
        let reloadedRecovered = ThermalHistoryStore(fileURL: corruptURL, now: base)
        #expect(reloadedRecovered.points(for: .battery, now: base).count == 1)
    }

    @Test("LiveFanControlService wires cpuCoreTopologyLabel, records telemetry history, and flushes on quit even when fanless")
    func liveServiceHistoryAndTopologyWiring() async {
        let (dir, _) = makeTempFileURL("live-wiring")
        defer { try? FileManager.default.removeItem(at: dir) }

        let airChip = AppleSiliconChipInfo.parse(
            brandString: "Apple M3",
            modelIdentifier: "Mac15,12",
            cpuCoreTopologyLabel: "4P + 4E"
        )
        let provider = HistoryTestTelemetryProvider(cpuTemp: 51.0, hasFans: false, chip: airChip)
        let service = LiveFanControlService(
            telemetryProvider: provider,
            helperClient: HistoryTestHelperClient(),
            storageDirectoryURL: dir
        )

        let profile = await service.hardwareProfile
        #expect(profile.cpuCoreTopologyLabel == "4P + 4E")
        #expect(service.initialSnapshot.telemetry?.cpuCoreTopologyLabel == "4P + 4E")
        #expect(service.initialSnapshot.thermalHistory[.cpu]?.count == 1)
        #expect(abs((service.initialSnapshot.thermalHistory[.cpu]?.first?.celsius ?? 0) - 51.0) < 0.001)

        // Subsequent poll updates history
        provider.setTemp(55.0)
        await service.refreshNow()
        let updated = await service.currentSnapshot
        #expect((updated.thermalHistory[.cpu]?.count ?? 0) >= 1)
        #expect(abs((updated.thermalHistory[.cpu]?.last?.celsius ?? 0) - 55.0) < 0.001)

        // Synchronous termination flush persists thermal-history.json even for 0-fan read-only MacBook Air
        service.handleAppWillTerminateSynchronously()
        let historyFile = dir.appendingPathComponent(ThermalHistoryStore.defaultFileName)
        #expect(FileManager.default.fileExists(atPath: historyFile.path))
        let reloaded = ThermalHistoryStore(fileURL: historyFile)
        #expect((reloaded.points(for: .cpu).last?.celsius ?? 0) > 50.0)
    }

    @Test("MockFanControlService seeds 24-hour diurnal history ending at live averageCelsius and appends ticks")
    func mockService24HourHistoryAndTicks() async throws {
        for scenario in [MockPreviewScenario.normal, .fanless, .singleFan, .thermalWarning] {
            let mock = MockFanControlService(scenario: scenario)
            let snap = await mock.currentSnapshot
            let profile = await mock.hardwareProfile
            let groups = snap.telemetry?.thermal.sensorGroups ?? []

            #expect(profile.cpuCoreTopologyLabel != nil)
            #expect(snap.telemetry?.cpuCoreTopologyLabel == profile.cpuCoreTopologyLabel)
            #expect(!groups.isEmpty)

            for group in groups {
                let series = snap.thermalHistory[group.category] ?? []
                #expect(series.count == 121)
                let firstTs = series.first!.timestamp
                let lastTs = series.last!.timestamp
                #expect(abs(lastTs.timeIntervalSince(firstTs) - 86_400) < 1.0)
                #expect(abs(series.last!.celsius - group.averageCelsius) < 0.0001)
                let temps = series.map(\.celsius)
                #expect((temps.max() ?? 0) - (temps.min() ?? 0) > 0.5)
            }
        }

        // Mock refreshNow() appends a fresh live point while keeping the strict 24-hour rolling cutoff
        let mock = MockFanControlService(scenario: .normal)
        let beforeSeries = await mock.currentSnapshot.thermalHistory[.cpu] ?? []
        let beforeFirst = try #require(beforeSeries.first)
        let beforeLast = try #require(beforeSeries.last)
        try? await Task.sleep(for: .milliseconds(25))
        await mock.refreshNow()
        let afterSnap = await mock.currentSnapshot
        let afterSeries = afterSnap.thermalHistory[.cpu] ?? []
        let afterFirst = try #require(afterSeries.first)
        let afterLast = try #require(afterSeries.last)
        #expect(afterLast.timestamp > beforeLast.timestamp)
        #expect(afterFirst.timestamp > beforeFirst.timestamp)
        #expect(afterSeries.count == beforeSeries.count)
        #expect(afterSeries.allSatisfy { $0.timestamp >= afterSnap.lastUpdated.addingTimeInterval(-86_400) })
    }

    @Test("recordAndSnapshot matches record + snapshot identically across recent ticks, 120s compaction, 24h cutoff, and backdated inserts")
    func recordAndSnapshotMatchesRecordPlusSnapshotSemantics() {
        let (dirA, fileA) = makeTempFileURL("ras-combined")
        let (dirB, fileB) = makeTempFileURL("ras-split")
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let base = Date(timeIntervalSince1970: 1_700_000_040) // aligned to 120s
        let combined = ThermalHistoryStore(fileURL: fileA, persistInterval: 3600, now: base)
        let split = ThermalHistoryStore(fileURL: fileB, persistInterval: 3600, now: base)

        func makeGroups(cpu: Double, gpu: Double) -> [ThermalSensorGroup] {
            let thermal = ThermalSnapshot.from(sensors: [
                ThermalSensorReading(id: "Tp04", name: "CPU 1", category: .cpu, celsius: cpu + 1.0),
                ThermalSensorReading(id: "Te04", name: "CPU 2", category: .cpu, celsius: cpu - 1.0),
                ThermalSensorReading(id: "Tg00", name: "GPU 1", category: .gpu, celsius: gpu),
            ])
            return thermal.sensorGroups
        }

        // 1. Pump 2-second ticks for 20 minutes (crosses 15m recentWindow and multiple 120s archive boundaries)
        for step in stride(from: 0, through: 1200, by: 2) {
            let ts = base.addingTimeInterval(TimeInterval(step))
            let groups = makeGroups(cpu: 45.0 + Double(step % 30) * 0.25, gpu: 38.0 + Double(step % 20) * 0.2)
            let snapA = combined.recordAndSnapshot(groups: groups, at: ts)
            split.record(groups: groups, at: ts)
            let snapB = split.snapshot(now: ts)
            #expect(snapA == snapB)
        }

        // 2. Empty groups still return pruned snapshot cleanly
        let emptyTime = base.addingTimeInterval(1204)
        #expect(combined.recordAndSnapshot(groups: [], at: emptyTime) == split.snapshot(now: emptyTime))

        // 3. Out-of-order backdated insert inside archive window compacts identically
        let backdated = base.addingTimeInterval(40)
        let backGroups = makeGroups(cpu: 62.0, gpu: 51.0)
        let snapBackA = combined.recordAndSnapshot(groups: backGroups, at: backdated)
        split.record(groups: backGroups, at: backdated)
        let snapBackB = split.snapshot(now: backdated)
        #expect(snapBackA == snapBackB)

        // 4. Advance past 24h retention cutoff -> oldest points drop identically
        let past24h = base.addingTimeInterval(86_400 + 300)
        let lateGroups = makeGroups(cpu: 55.0, gpu: 42.0)
        let snapLateA = combined.recordAndSnapshot(groups: lateGroups, at: past24h)
        split.record(groups: lateGroups, at: past24h)
        let snapLateB = split.snapshot(now: past24h)
        #expect(snapLateA == snapLateB)
        #expect(snapLateA[.cpu]?.allSatisfy { $0.timestamp >= past24h.addingTimeInterval(-86_400) } == true)
    }

    @Test("Default persistInterval is 300s, throttles intermediate writes, and flushNow() persists immediately")
    func defaultPersistInterval300sAndFlushNow() {
        let (dir, file) = makeTempFileURL("persist-300s")
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(ThermalHistoryStore.defaultPersistInterval == 300)

        let base = Date(timeIntervalSince1970: 1_700_000_040)
        let store = ThermalHistoryStore(fileURL: file, now: base)
        #expect(store.persistInterval == 300)

        // First write persists immediately
        store.record(category: .cpu, celsius: 44.0, at: base)
        #expect(ThermalHistoryStore(fileURL: file, now: base).points(for: .cpu, now: base).count == 1)

        // Records at +60s and +240s stay throttled under the 300s default interval
        store.record(category: .cpu, celsius: 47.0, at: base.addingTimeInterval(60))
        store.record(category: .cpu, celsius: 49.0, at: base.addingTimeInterval(240))
        #expect(ThermalHistoryStore(fileURL: file, now: base.addingTimeInterval(240)).points(for: .cpu, now: base.addingTimeInterval(240)).count == 1)

        // Reaching +300s persists automatically
        store.record(category: .cpu, celsius: 52.0, at: base.addingTimeInterval(300))
        let at300 = ThermalHistoryStore(fileURL: file, now: base.addingTimeInterval(300)).points(for: .cpu, now: base.addingTimeInterval(300))
        #expect(at300.count == 4)

        // Additional record inside next 300s window is throttled until flushNow() is invoked
        store.record(category: .cpu, celsius: 56.0, at: base.addingTimeInterval(330))
        #expect(ThermalHistoryStore(fileURL: file, now: base.addingTimeInterval(330)).points(for: .cpu, now: base.addingTimeInterval(330)).count == 4)
        store.flushNow(now: base.addingTimeInterval(330))
        let afterFlush = ThermalHistoryStore(fileURL: file, now: base.addingTimeInterval(330)).points(for: .cpu, now: base.addingTimeInterval(330))
        #expect(afterFlush.count == 5)
        #expect(abs((afterFlush.last?.celsius ?? 0) - 56.0) < 0.001)
    }

    @Test("bucketRevision advances only on append/compaction/prune/reset, not on sub-10s in-place live tip updates, and supports closed-window snapshot reuse")
    func bucketRevisionSemanticsAndClosedWindowSnapshotReuse() {
        let (dir, file) = makeTempFileURL("bucket-rev")
        defer { try? FileManager.default.removeItem(at: dir) }

        let base = Date(timeIntervalSince1970: 1_700_000_040)
        let store = ThermalHistoryStore(fileURL: file, persistInterval: 3600, now: base)
        #expect(store.currentBucketRevision == 0)

        // Initial append (0 -> 1) and second point establishing live tip (1 -> 2)
        let s0 = store.recordAndHistorySnapshot(categoryTemperatures: [.cpu: 45.0], at: base)
        #expect(s0.bucketRevision == 1)
        let s2 = store.recordAndHistorySnapshot(categoryTemperatures: [.cpu: 46.0], at: base.addingTimeInterval(2))
        #expect(s2.bucketRevision == 2)

        // Sub-10s in-place live tip updates at +4s, +6s, +8s, +10s MUST NOT increment bucketRevision.
        // With reuseCachedSnapshotIfBucketUnchanged == true, the cached snapshot is returned while internal tip still updates.
        let s4 = store.recordAndHistorySnapshot(
            categoryTemperatures: [.cpu: 47.0],
            at: base.addingTimeInterval(4),
            reuseCachedSnapshotIfBucketUnchanged: true
        )
        #expect(s4.bucketRevision == 2)
        #expect(s4 == s2)

        let s8 = store.recordAndHistorySnapshot(
            categoryTemperatures: [.cpu: 49.5],
            at: base.addingTimeInterval(8),
            reuseCachedSnapshotIfBucketUnchanged: true
        )
        #expect(s8.bucketRevision == 2)
        #expect(s8 == s2)

        // Window opens -> fresh historySnapshot exposes the latest recorded 49.5°C tip without changing bucketRevision
        let freshOnOpen = store.historySnapshot(now: base.addingTimeInterval(8))
        #expect(freshOnOpen.bucketRevision == 2)
        #expect(abs((freshOnOpen[.cpu]?.last?.celsius ?? 0) - 49.5) < 0.001)

        // Same-timestamp overwrite does not increment bucketRevision
        let s8Same = store.recordAndHistorySnapshot(categoryTemperatures: [.cpu: 50.0], at: base.addingTimeInterval(8))
        #expect(s8Same.bucketRevision == 2)

        // +10s updates tip in-place (distance from anchor 0s reaches 10s), then +12s commits 10s bucket and appends -> rev 3!
        let s10 = store.recordAndHistorySnapshot(categoryTemperatures: [.cpu: 51.0], at: base.addingTimeInterval(10))
        #expect(s10.bucketRevision == 2)
        let s12 = store.recordAndHistorySnapshot(
            categoryTemperatures: [.cpu: 52.0],
            at: base.addingTimeInterval(12),
            reuseCachedSnapshotIfBucketUnchanged: true
        )
        #expect(s12.bucketRevision == 3)
        #expect(s12[.cpu]?.count == 3)

        // Archive 120s compaction increments bucketRevision
        let beforeCompactRev = store.currentBucketRevision
        let compacted = store.historySnapshot(now: base.addingTimeInterval(1800))
        #expect(compacted.bucketRevision == beforeCompactRev + 1)
        #expect(compacted[.cpu]?.count == 1)

        // 24-hour retention pruning increments bucketRevision
        let beforePruneRev = store.currentBucketRevision
        let pruned = store.historySnapshot(now: base.addingTimeInterval(86_400 + 2000))
        #expect(pruned.bucketRevision == beforePruneRev + 1)
        #expect(pruned.isEmpty)

        // reset() increments bucketRevision cleanly
        let beforeResetRev = store.currentBucketRevision
        store.reset(now: base.addingTimeInterval(86_400 + 2010))
        #expect(store.currentBucketRevision == beforeResetRev + 1)
    }
}
