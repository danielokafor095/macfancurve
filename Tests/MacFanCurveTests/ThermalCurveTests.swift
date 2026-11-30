import Foundation
import Testing
import os
@testable import MacFanCurveCore
@testable import SMCKit

private final class CurveStubTelemetryProvider: SMCTelemetryProviding, Sendable {
    let snapshotLock: OSAllocatedUnfairLock<SMCHardwareSnapshot>

    init(cpuTempC: Double = 55.0, gpuTempC: Double = 46.0, leftRPM: Int = 2317, rightRPM: Int = 2317) {
        self.snapshotLock = OSAllocatedUnfairLock(
            initialState: Self.makeSnapshot(cpuTempC: cpuTempC, gpuTempC: gpuTempC, leftRPM: leftRPM, rightRPM: rightRPM, isManual: false)
        )
    }

    static func makeSnapshot(cpuTempC: Double, gpuTempC: Double, leftRPM: Int, rightRPM: Int, isManual: Bool) -> SMCHardwareSnapshot {
        SMCHardwareSnapshot(
            hardwareModel: "Mac15,6",
            fans: [
                SMCFanReading(index: 0, label: "Left side", actualRPM: leftRPM, minRPM: 2317, maxRPM: 6800, targetRPM: leftRPM, isManual: isManual),
                SMCFanReading(index: 1, label: "Right side", actualRPM: rightRPM, minRPM: 2317, maxRPM: 6800, targetRPM: rightRPM, isManual: isManual),
            ],
            temperatures: [
                SMCTemperatureReading(id: "TCMb", name: "SoC", kind: .soc, celsius: cpuTempC),
                SMCTemperatureReading(id: "Tp04", name: "P-Core 1", kind: .cpu, celsius: cpuTempC),
                SMCTemperatureReading(id: "Tg00", name: "GPU 1", kind: .gpu, celsius: gpuTempC),
            ],
            forceTestEnabled: isManual
        )
    }

    func setTemperatures(cpu: Double, gpu: Double? = nil) {
        snapshotLock.withLock { s in
            s = Self.makeSnapshot(cpuTempC: cpu, gpuTempC: gpu ?? (cpu - 6.0), leftRPM: s.fans[0].actualRPM, rightRPM: s.fans[1].actualRPM, isManual: s.forceTestEnabled ?? false)
        }
    }

    func syncObservedFans(targets: [Int: Int]?, isManual: Bool) {
        snapshotLock.withLock { s in
            let cpu = s.temperatures.first(where: { $0.kind == .cpu })?.celsius ?? 55.0
            let gpu = s.temperatures.first(where: { $0.kind == .gpu })?.celsius ?? 48.0
            s = Self.makeSnapshot(cpuTempC: cpu, gpuTempC: gpu, leftRPM: targets?[0] ?? 2317, rightRPM: targets?[1] ?? 2317, isManual: isManual)
        }
    }

    func hardwareModelIdentifier() -> String { "Mac15,6" }
    func readSnapshot() throws -> SMCHardwareSnapshot { snapshotLock.withLock { $0 } }
}

private struct EmptyCurveProcessInspector: ProcessInspecting {
    func runningProcesses() -> [RunningProcessSnapshot] { [] }
}

private final class CurveStubHelperClient: HelperIPCClientProtocol, Sendable {
    struct TargetGate: Sendable {
        var armed = false, entered = false, released = false
        var enteredWaiter: CheckedContinuation<Void, Never>?
        var releaseWaiter: CheckedContinuation<Void, Never>?
    }

    let telemetry: CurveStubTelemetryProvider
    let commandLock = OSAllocatedUnfairLock<[HelperCommand]>(initialState: [])
    let gateLock = OSAllocatedUnfairLock<TargetGate>(initialState: TargetGate())

    init(telemetry: CurveStubTelemetryProvider) { self.telemetry = telemetry }
    var commands: [HelperCommand] { commandLock.withLock { $0 } }
    func isHelperInstalledOnDisk() -> Bool { true }
    func armNextTargetResponseGate() { gateLock.withLock { $0 = TargetGate(armed: true) } }

    func waitUntilGatedTargetEntered() async {
        await withCheckedContinuation { c in
            if gateLock.withLock({ g in g.entered ? true : { g.enteredWaiter = c; return false }() }) { c.resume() }
        }
    }

    func releaseGatedTarget() {
        gateLock.withLock { g -> CheckedContinuation<Void, Never>? in
            g.released = true
            let w = g.releaseWaiter; g.releaseWaiter = nil; return w
        }?.resume()
    }

    func send(_ command: HelperCommand, timeoutSeconds: Double) async throws -> HelperResponse {
        let response = try sendSynchronously(command, timeoutSeconds: timeoutSeconds)
        if case .setTarget = command, gateLock.withLock({ g in guard g.armed else { return false }; g.armed = false; g.entered = true; return true }) {
            gateLock.withLock { g -> CheckedContinuation<Void, Never>? in let w = g.enteredWaiter; g.enteredWaiter = nil; return w }?.resume()
            await withCheckedContinuation { c in
                if gateLock.withLock({ g in g.released ? true : { g.releaseWaiter = c; return false }() }) { c.resume() }
            }
        }
        return response
    }

    func sendSynchronously(_ command: HelperCommand, timeoutSeconds: Double) throws -> HelperResponse {
        commandLock.withLock { $0.append(command) }
        let info = HelperDaemonInfo(helperVersion: MacFanCurveIdentifiers.helperVersion, protocolVersion: MacFanCurveIdentifiers.helperProtocolVersion, pid: 777, uptimeSeconds: 30, manualControlActive: true, failsafeLeaseRemainingSeconds: 20)
        let reqID = UUID()
        switch command {
        case .ping, .heartbeat:
            return .success(requestID: reqID, payload: .pong(info))
        case .getStatus:
            return .success(requestID: reqID, payload: .status(info: info, fans: []))
        case .setAuto:
            telemetry.syncObservedFans(targets: nil, isManual: false)
            return .success(requestID: reqID, payload: .applied(AppliedFanState(fans: [], manualControlActive: false)))
        case .setFullBlast:
            telemetry.syncObservedFans(targets: [0: 6800, 1: 6800], isManual: true)
            return .success(requestID: reqID, payload: .applied(AppliedFanState(fans: [], manualControlActive: true, clampedTargets: [0: 6800, 1: 6800])))
        case .setTarget(let spec, _):
            let resolved = spec.resolvedPerFanTargets(for: HardwareProfile.mac15_6Default.fanRanges)
            telemetry.syncObservedFans(targets: resolved, isManual: true)
            let fans = HardwareProfile.mac15_6Default.fanRanges.map { r in
                let rpm = resolved[r.index] ?? r.minRPM
                return FanInfo(index: r.index, rawLabel: r.rawLabel, actualRPM: rpm, minRPM: r.minRPM, maxRPM: r.maxRPM, targetRPM: rpm, mode: .manual, fanCount: 2)
            }
            return .success(requestID: reqID, payload: .applied(AppliedFanState(fans: fans, manualControlActive: true, clampedTargets: resolved)))
        }
    }
}

@Suite("Thermal Curve Models, Controller & Service Integration")
struct ThermalCurveTests {
    @Test("FanCurveSpec.normalized enforces sorting, clamping, >=2°C gap, monotonicity, 2...8 points, and hysteresis")
    func curveNormalization() throws {
        var p1 = FanCurvePoint(temperatureC: 80, speedPercent: 60); p1.temperatureC = 140; p1.speedPercent = 120
        var p2 = FanCurvePoint(temperatureC: 30, speedPercent: 50); p2.temperatureC = 5; p2.speedPercent = 50
        let p3 = FanCurvePoint(temperatureC: 21, speedPercent: 25)

        let norm = FanCurveSpec(sensorSource: .gpuAverage, points: [p1, p2, p3], displayUnit: .rpm, allowAutoStopBelowMinTemp: true, hysteresisC: 12.0).normalized()
        #expect(norm.hysteresisC == FanCurveSpec.maxHysteresisC)
        #expect(norm.points.map(\.temperatureC) == [20.0, 22.0, 100.0])
        #expect(norm.points.map(\.speedPercent) == [50.0, 50.0, 100.0])
        #expect(norm.normalized() == norm)

        let upperCluster = FanCurveSpec(
            points: [
                FanCurvePoint(temperatureC: 100, speedPercent: 10),
                FanCurvePoint(temperatureC: 100, speedPercent: 40),
                FanCurvePoint(temperatureC: 100, speedPercent: 70),
                FanCurvePoint(temperatureC: 100, speedPercent: 100),
            ],
            hysteresisC: 0.1
        ).normalized()
        #expect(upperCluster.points.map(\.temperatureC) == [94.0, 96.0, 98.0, 100.0])
        #expect(upperCluster.hysteresisC == FanCurveSpec.minHysteresisC)

        #expect(FanCurveSpec(points: []).normalized().points.count >= FanCurveSpec.minPointCount)
        let onePoint = FanCurveSpec(points: [FanCurvePoint(temperatureC: 60, speedPercent: 40)]).normalized()
        #expect(onePoint.points.count == 2 && onePoint.points[1].temperatureC - onePoint.points[0].temperatureC >= 2.0)

        let tenPoints = (0..<10).map { FanCurvePoint(temperatureC: Double(25 + $0 * 8), speedPercent: Double($0 * 11)) }
        let capped = FanCurveSpec(points: tenPoints).normalized()
        #expect(capped.points.count == FanCurveSpec.maxPointCount)
        #expect(capped.points.first?.temperatureC == 25.0 && capped.points.last?.temperatureC == 97.0)

        var growing = FanCurveSpec.balancedDefault
        while growing.canAddPoint {
            growing = try #require(growing.addingMidpoint()).spec
        }
        #expect(growing.points.count == FanCurveSpec.maxPointCount && growing.addingMidpoint() == nil)
    }

    @Test("Piecewise-linear evaluation and % <-> RPM conversions across M3 Pro, Mac mini, and Mac Studio ranges")
    func interpolationAndRPMConversions() {
        let balanced = FanCurveSpec.balancedDefault
        #expect(balanced.evaluateSpeedPercent(at: 20.0) == 0.0)
        #expect(balanced.evaluateSpeedPercent(at: 35.0) == 0.0)
        #expect(abs(balanced.evaluateSpeedPercent(at: 45.0) - 15.0) < 0.001)
        #expect(abs(balanced.evaluateSpeedPercent(at: 55.0) - 30.0) < 0.001)
        #expect(abs(balanced.evaluateSpeedPercent(at: 65.0) - 50.0) < 0.001)
        #expect(abs(balanced.evaluateSpeedPercent(at: 75.0) - 70.0) < 0.001)
        #expect(abs(balanced.evaluateSpeedPercent(at: 81.5) - 85.0) < 0.001)
        #expect(balanced.evaluateSpeedPercent(at: 88.0) == 100.0)
        #expect(balanced.evaluateSpeedPercent(at: 105.0) == 100.0)

        #expect(FanCurvePoint.rpm(forPercent: 0, minRPM: 2317, maxRPM: 6800) == 2317)
        #expect(FanCurvePoint.rpm(forPercent: 50, minRPM: 2317, maxRPM: 6800) == 4559)
        #expect(FanCurvePoint.rpm(forPercent: 100, minRPM: 2317, maxRPM: 6800) == 6800)
        #expect(abs(FanCurvePoint.percent(forRPM: 4559, minRPM: 2317, maxRPM: 6800) - 50.0) < 0.1)

        #expect(balanced.targetRPMs(forSpeedPercent: 50.0, ranges: HardwareProfile.macMiniM4SingleFan.fanRanges) == [0: 3300])
        #expect(abs(FanCurvePoint.percent(forRPM: 3300, minRPM: 1700, maxRPM: 4900) - 50.0) < 0.001)
        #expect(balanced.targetRPMs(forSpeedPercent: 100.0, ranges: HardwareProfile.macStudioM2MaxDualFan.fanRanges) == [0: 3500, 1: 3500])
        #expect(FanCurvePoint.rpm(forPercent: 0, minRPM: 1325, maxRPM: 3500) == 1325)

        let mixed = [FanHardwareRange(index: 0, minRPM: 1000, maxRPM: 3000), FanHardwareRange(index: 1, minRPM: 2000, maxRPM: 6000)]
        #expect(balanced.targetRPMs(forSpeedPercent: 50.0, ranges: mixed) == [0: 2000, 1: 4000])

        let seeded = FanCurveSpec.fromFixedRPM(4559, profile: .mac15_6Default)
        #expect(abs(seeded.evaluateSpeedPercent(at: 55.0) - 50.0) <= 1.0)
    }

    @Test("ThermalCurveSource computes category averages, reports availability, and falls back safely to primaryTempC")
    func thermalCurveSources() {
        let desktopThermal = ThermalSnapshot.from(sensors: [
            ThermalSensorReading(id: "Tp04", name: "CPU 1", category: .cpu, celsius: 60.0),
            ThermalSensorReading(id: "Tp0C", name: "CPU 2", category: .cpu, celsius: 64.0),
            ThermalSensorReading(id: "Tg00", name: "GPU 1", category: .gpu, celsius: 72.0),
            ThermalSensorReading(id: "TH0a", name: "SSD A", category: .storage, celsius: 36.0),
            ThermalSensorReading(id: "TH0b", name: "SSD B", category: .storage, celsius: 40.0),
            ThermalSensorReading(id: "TaLP", name: "Intake", category: .ambient, celsius: 28.0),
            ThermalSensorReading(id: "Ts0P", name: "Palm", category: .ambient, celsius: 32.0),
        ])

        #expect(ThermalCurveSource.cpuAverage.available(in: desktopThermal) == true)
        #expect(ThermalCurveSource.cpuAverage.temperature(from: desktopThermal) == 62.0)
        #expect(ThermalCurveSource.gpuAverage.temperature(from: desktopThermal) == 72.0)
        #expect(ThermalCurveSource.cpuOrGpuMax.temperature(from: desktopThermal) == 72.0)
        #expect(ThermalCurveSource.hottestCore.temperature(from: desktopThermal) == 72.0)
        #expect(ThermalCurveSource.storageAverage.temperature(from: desktopThermal) == 38.0)
        #expect(ThermalCurveSource.ambientAverage.temperature(from: desktopThermal) == 30.0)
        #expect(ThermalCurveSource.batteryAverage.available(in: desktopThermal) == false)
        #expect(ThermalCurveSource.batteryAverage.temperature(from: desktopThermal) == 62.0)
        #expect(ThermalCurveSource.cpuAverage.available(in: nil) == false)

        MacFanCurveL10n.withLanguage("zh-Hans") {
            #expect(ThermalCurveSource.cpuAverage.localizedTitle == "CPU 平均")
            #expect(FanCurveSpec.balancedDefault.summaryText == "温控 · CPU")
        }
        MacFanCurveL10n.withLanguage("en") {
            #expect(ThermalCurveSource.cpuAverage.localizedTitle == "CPU Average")
            #expect(FanCurveSpec.balancedDefault.summaryText == "Curve · CPU")
        }
    }

    @Test("ThermalCurveController applies asymmetric EMA smoothing (alphaRise=0.50, alphaFall=0.25)")
    func asymmetricEMASmoothing() {
        var controller = ThermalCurveController()
        let ranges = HardwareProfile.mac15_6Default.fanRanges
        let curve = FanCurveSpec.balancedDefault

        let d0 = controller.evaluate(spec: curve, thermal: ThermalSnapshot(cpuTempC: 50.0), ranges: ranges, isInitialApply: true)
        #expect(d0.runtimeStatus.smoothedTemperatureC == 50.0)

        let d1 = controller.evaluate(spec: curve, thermal: ThermalSnapshot(cpuTempC: 70.0), ranges: ranges)
        #expect(d1.runtimeStatus.smoothedTemperatureC == 60.0)

        let d2 = controller.evaluate(spec: curve, thermal: ThermalSnapshot(cpuTempC: 40.0), ranges: ranges)
        #expect(d2.runtimeStatus.smoothedTemperatureC == 55.0)
    }

    @Test("ThermalCurveController auto-stop hysteresis prevents Auto<->Manual thrashing at threshold")
    func autoStopHysteresis() {
        var controller = ThermalCurveController()
        let ranges = HardwareProfile.mac15_6Default.fanRanges
        let silent = FanCurveSpec.silentDefault // firstTemp = 45°C, hysteresis = 2°C

        let d0 = controller.evaluate(spec: silent, thermal: ThermalSnapshot(cpuTempC: 42.0), ranges: ranges, isInitialApply: true)
        #expect(d0.action == .setAuto && d0.runtimeStatus.isAutoStopped && d0.runtimeStatus.targetRPMByFan.isEmpty)

        // Inside hysteresis band (46.5 < 47) -> .hold in System Auto
        let d1 = controller.evaluate(spec: silent, thermal: ThermalSnapshot(cpuTempC: 46.5), ranges: ranges)
        #expect(d1.action == .hold && d1.runtimeStatus.isAutoStopped)

        // Crosses 47°C -> re-engages manual curve
        let d2 = controller.evaluate(spec: silent, thermal: ThermalSnapshot(cpuTempC: 47.0), ranges: ranges)
        if case .setManual(let targets) = d2.action {
            #expect(targets[0] != nil)
        } else {
            Issue.record("Expected .setManual on exiting auto-stop hysteresis band")
        }
        #expect(d2.runtimeStatus.isAutoStopped == false)

        // Small dip to 44°C (smoothed > 43°C) -> stays in manual
        let d3 = controller.evaluate(spec: silent, thermal: ThermalSnapshot(cpuTempC: 44.0), ranges: ranges)
        #expect(d3.runtimeStatus.isAutoStopped == false && d3.action != .setAuto)

        // Sustained cooling -> transitions cleanly back to System Auto once smoothed <= 43°C
        var returnedToAuto = false
        for _ in 0..<8 {
            let decision = controller.evaluate(spec: silent, thermal: ThermalSnapshot(cpuTempC: 36.0), ranges: ranges)
            if decision.action == .setAuto {
                returnedToAuto = true
                #expect(decision.runtimeStatus.isAutoStopped)
                break
            }
        }
        #expect(returnedToAuto)
    }

    @Test("ThermalCurveController suppresses redundant writes within 60 RPM deadband and writes boundaries immediately")
    func deadbandAntiHuntingAndBoundaryWrites() {
        var controller = ThermalCurveController()
        let ranges = HardwareProfile.mac15_6Default.fanRanges
        let balanced = FanCurveSpec.balancedDefault

        let d0 = controller.evaluate(spec: balanced, thermal: ThermalSnapshot(cpuTempC: 60.0), ranges: ranges, isInitialApply: true)
        guard case .setManual(let initialTargets) = d0.action, let baseRPM = initialTargets[0] else {
            Issue.record("Expected initial .setManual"); return
        }

        // Tiny bump (~27 RPM < 60 RPM) -> .hold
        #expect(controller.evaluate(spec: balanced, thermal: ThermalSnapshot(cpuTempC: 60.6), ranges: ranges).action == .hold)

        // Larger jump (>= 60 RPM) -> .setManual
        let d2 = controller.evaluate(spec: balanced, thermal: ThermalSnapshot(cpuTempC: 63.0), ranges: ranges)
        if case .setManual(let stepped) = d2.action {
            #expect((stepped[0] ?? 0) - baseRPM >= 60)
        } else {
            Issue.record("Expected .setManual once RPM change crosses 60 RPM deadband")
        }

        // Immediate boundary write even when delta < 60 RPM, followed by .hold once at boundary
        _ = controller.evaluate(spec: balanced, thermal: ThermalSnapshot(cpuTempC: 87.7), ranges: ranges, isInitialApply: true)
        #expect(controller.evaluate(spec: balanced, thermal: ThermalSnapshot(cpuTempC: 90.0), ranges: ranges).action == .setManual([0: 6800, 1: 6800]))
        #expect(controller.evaluate(spec: balanced, thermal: ThermalSnapshot(cpuTempC: 92.0), ranges: ranges).action == .hold)
    }

    @Test("LiveFanControlService steps curve dynamically and enforces 95°C ThermalSafetyWatchdog priority over curve mode")
    func liveServiceCurveSteppingAndWatchdogPriority() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macfancurve-curve-live-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let telemetry = CurveStubTelemetryProvider(cpuTempC: 55.0)
        let helper = CurveStubHelperClient(telemetry: telemetry)
        let presetStore = PresetStore(directoryURL: dir, hardwareProfile: .mac15_6Default)
        let service = LiveFanControlService(
            telemetryProvider: telemetry,
            helperClient: helper,
            presetStore: presetStore,
            preferencesStore: PreferencesStore(directoryURL: dir),
            watchdog: ThermalSafetyWatchdog(minimumHoldSeconds: 0),
            conflictDetector: ConflictDetector(processInspector: EmptyCurveProcessInspector())
        )

        let conservativeCurve = FanCurveSpec(
            sensorSource: .cpuAverage,
            points: [
                FanCurvePoint(temperatureC: 35, speedPercent: 0),
                FanCurvePoint(temperatureC: 55, speedPercent: 20),
                FanCurvePoint(temperatureC: 75, speedPercent: 40),
                FanCurvePoint(temperatureC: 100, speedPercent: 40),
            ],
            allowAutoStopBelowMinTemp: false
        )
        let preset = try presetStore.createPreset(name: "Low Cap Curve", icon: "wind", mode: .curve(conservativeCurve))

        try await service.applyPreset(preset)
        let snap1 = await service.currentSnapshot
        let initialRPM = try #require(snap1.activeCurveStatus?.primaryTargetRPM)
        #expect(snap1.activePresetID == preset.id && snap1.activeCurveStatus?.targetSpeedPercent == 20.0)

        // Heating dynamically steps target RPM upward with zero false drift conflicts
        telemetry.setTemperatures(cpu: 75.0)
        await service.refreshNow()
        let snap2 = await service.currentSnapshot
        #expect(snap2.isThermalOverrideActive == false && snap2.conflicts.isEmpty)
        #expect((snap2.activeCurveStatus?.primaryTargetRPM ?? 0) > initialRPM)

        // 96.5°C -> Watchdog takes priority over conservative curve and issues Full Blast
        telemetry.setTemperatures(cpu: 96.5)
        await service.refreshNow()
        let hotSnap = await service.currentSnapshot
        #expect(hotSnap.isThermalOverrideActive && hotSnap.activeCurveStatus == nil)
        if case .setFullBlast = helper.commands.last {} else { Issue.record("Expected watchdog .setFullBlast") }

        let beforeCount = helper.commands.count
        await service.refreshNow()
        #expect(!helper.commands.dropFirst(beforeCount).contains { if case .setTarget = $0 { return true }; return false })

        // Cooling to 84°C -> Watchdog recovers curve cleanly
        telemetry.setTemperatures(cpu: 84.0)
        await service.refreshNow()
        let recovered = await service.currentSnapshot
        #expect(recovered.isThermalOverrideActive == false && recovered.activePresetID == preset.id && recovered.activeCurveStatus != nil)

        // Silent starter auto-stop below 45°C -> .setAuto, then re-engages manual above 47°C
        telemetry.setTemperatures(cpu: 40.0)
        await service.refreshNow()
        try await service.applyPreset(id: FanPreset.lightSeedPresetID)
        let autoStopped = await service.currentSnapshot
        #expect(autoStopped.activeCurveStatus?.isAutoStopped == true && helper.commands.last == .setAuto)

        telemetry.setTemperatures(cpu: 52.0)
        await service.refreshNow()
        let resumed = await service.currentSnapshot
        #expect(resumed.activeCurveStatus?.isAutoStopped == false)
        if case .setTarget = helper.commands.last {} else { Issue.record("Expected manual re-engagement above hysteresis") }
    }

    @Test("PresetStore decodes legacy v1.1.x .custom presets alongside new .curve presets and normalizes curves")
    func backwardCompatibleJSONAndStoreNormalization() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macfancurve-curve-compat-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let legacyJSON = """
        [
          {"createdAt":"2026-01-01T00:00:00Z","icon":"a.circle","id":"00000000-0000-4000-8000-000000000001","isBuiltIn":true,"mode":{"auto":{}},"name":"System Auto","sortOrder":0,"updatedAt":"2026-01-01T00:00:00Z"},
          {"createdAt":"2026-01-01T00:00:00Z","icon":"wind","id":"00000000-0000-4000-8000-000000000099","isBuiltIn":false,"mode":{"custom":{"_0":{"linked":{"rpm":3600}}}},"name":"Legacy Fixed","sortOrder":1,"updatedAt":"2026-01-01T00:00:00Z"},
          {"createdAt":"2026-01-01T00:00:00Z","icon":"bolt.fill","id":"00000000-0000-4000-8000-000000000002","isBuiltIn":true,"mode":{"fullBlast":{}},"name":"Full Blast","sortOrder":2,"updatedAt":"2026-01-01T00:00:00Z"}
        ]
        """
        try Data(legacyJSON.utf8).write(to: dir.appendingPathComponent(MacFanCurveIdentifiers.presetsFileName))

        let store = PresetStore(directoryURL: dir, hardwareProfile: .mac15_6Default)
        let legacyID = UUID(uuidString: "00000000-0000-4000-8000-000000000099")!
        #expect(store.preset(id: legacyID)?.mode == .custom(.linked(rpm: 3600)))

        let rawCurve = FanCurveSpec(
            sensorSource: .cpuOrGpuMax,
            points: [FanCurvePoint(temperatureC: 85, speedPercent: 90), FanCurvePoint(temperatureC: 40, speedPercent: 30), FanCurvePoint(temperatureC: 41, speedPercent: 20)],
            displayUnit: .rpm, allowAutoStopBelowMinTemp: true, hysteresisC: 9.0
        )
        let created = try store.createPreset(name: "BIOS Curve", icon: "flame", mode: .curve(rawCurve))
        let storedCurve = try #require(created.mode.curveSpec)
        #expect(storedCurve.points.map(\.temperatureC) == [40.0, 42.0, 85.0])
        #expect(storedCurve.points.map(\.speedPercent) == [30.0, 30.0, 90.0])
        #expect(storedCurve.hysteresisC == FanCurveSpec.maxHysteresisC)

        let duplicated = try store.duplicatePreset(id: created.id, newName: "BIOS Curve Copy")
        #expect(duplicated.mode == .curve(storedCurve))

        let reloaded = PresetStore(directoryURL: dir, hardwareProfile: .mac15_6Default)
        #expect(reloaded.preset(id: legacyID)?.mode == .custom(.linked(rpm: 3600)))
        #expect(reloaded.preset(id: created.id)?.mode == .curve(storedCurve))
    }

    @Test("MockFanControlService publishes live activeCurveStatus on scenarios, applyPreset, and ticks")
    func mockServiceCurveIntegration() async throws {
        let mock = MockFanControlService(scenario: .normal)
        let initial = await mock.currentSnapshot
        #expect(initial.activePresetID == FanPreset.balancedSeedPresetID)
        #expect(initial.activeCurveStatus != nil && initial.activeCurveStatus?.isAutoStopped == false)

        try await mock.applyPreset(id: FanPreset.performanceSeedPresetID)
        let perfSnap = await mock.currentSnapshot
        #expect(perfSnap.activePresetID == FanPreset.performanceSeedPresetID)
        #expect((perfSnap.activeCurveStatus?.targetSpeedPercent ?? 0) > (initial.activeCurveStatus?.targetSpeedPercent ?? 0))

        await mock.refreshNow()
        #expect((await mock.currentSnapshot).activeCurveStatus != nil)

        try await mock.restoreAuto()
        #expect((await mock.currentSnapshot).activeCurveStatus == nil)
    }

    @Test("Concurrent restoreAuto during an in-flight curve step write is never overwritten by stale curve state")
    func concurrentRestoreAutoSupersedesInFlightCurveStep() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macfancurve-curve-race-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let telemetry = CurveStubTelemetryProvider(cpuTempC: 55.0)
        let helper = CurveStubHelperClient(telemetry: telemetry)
        let presetStore = PresetStore(directoryURL: dir, hardwareProfile: .mac15_6Default)
        let service = LiveFanControlService(
            telemetryProvider: telemetry,
            helperClient: helper,
            presetStore: presetStore,
            preferencesStore: PreferencesStore(directoryURL: dir),
            watchdog: ThermalSafetyWatchdog(minimumHoldSeconds: 0),
            conflictDetector: ConflictDetector(processInspector: EmptyCurveProcessInspector())
        )

        try await service.applyPreset(id: FanPreset.balancedSeedPresetID)
        #expect((await service.currentSnapshot).activeCurveStatus != nil)

        // Raise temperature so next poll issues an async curve .setTarget write, then pause it in-flight.
        telemetry.setTemperatures(cpu: 76.0)
        helper.armNextTargetResponseGate()
        let pollTask = Task { await service.refreshNow() }
        await helper.waitUntilGatedTargetEntered()

        // User switches to System Auto while the earlier curve write is suspended.
        try await service.restoreAuto()
        helper.releaseGatedTarget()
        await pollTask.value

        let afterRace = await service.currentSnapshot
        #expect(afterRace.activePresetID == FanPreset.autoPresetID)
        #expect(afterRace.activeCurveStatus == nil)
        #expect(await service.expectedManualTargets == nil)

        // Subsequent poll must remain cleanly in System Auto with zero false SMC drift conflicts.
        await service.refreshNow()
        let afterNextPoll = await service.currentSnapshot
        #expect(afterNextPoll.activePresetID == FanPreset.autoPresetID)
        #expect(afterNextPoll.activeCurveStatus == nil)
        #expect(afterNextPoll.conflicts.isEmpty)
    }
}
