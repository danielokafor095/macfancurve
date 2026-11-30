import AppKit
import MacFanCurveCore
import SwiftUI

extension MenuAndWindowVerifier {
    static let rapidAuditSequence: [Double] = [43.1, 44.8, 41.2, 47.6]

    static func applySyntheticThermalDelta(vm: MacFanCurveViewModel, step: Int, targetCPUCelsius: Double? = nil) {
        guard let base = vm.snapshot.telemetry else { return }
        let currentCPUAvg = base.thermal.sensorGroups.first(where: { $0.category == .cpu })?.averageCelsius ?? 45.0
        let delta = targetCPUCelsius.map { $0 - currentCPUAvg } ?? (Double((step % 2 == 0 ? 1 : -1) * ((step % 5) + 1)) * 1.3)
        let shifted = base.thermal.sensors.map {
            ThermalSensorReading(id: $0.id, name: $0.name, category: $0.category, celsius: max(22.0, min(94.0, $0.celsius + delta)))
        }
        let nextThermal = ThermalSnapshot.from(sensors: shifted)
        let now = Date().addingTimeInterval(Double(step) * 2)
        let nextTelemetry = TelemetrySnapshot(
            timestamp: now, hardwareModel: base.hardwareModel, chipDisplayName: base.chipDisplayName,
            cpuCoreTopologyLabel: base.cpuCoreTopologyLabel, fans: base.fans, thermal: nextThermal, forceTestEnabled: base.forceTestEnabled
        )
        var nextHistory = vm.snapshot.thermalHistory
        for group in nextThermal.sensorGroups {
            nextHistory[group.category, default: []].append(ThermalHistoryPoint(timestamp: now, celsius: group.averageCelsius))
        }
        vm.applyIncomingSnapshot(
            MacFanCurveSnapshot(telemetry: nextTelemetry, thermalHistory: nextHistory, helperStatus: vm.snapshot.helperStatus, activeSelection: vm.snapshot.activeSelection, lastUpdated: now),
            profile: vm.hardwareProfile
        )
    }

    static func pumpThermalUpdatesAndAssertContained(
        vm: MacFanCurveViewModel, groups: [ThermalSensorGroup], in root: NSView, cycles: Int, expectCPUExpanded: Bool
    ) async throws {
        for step in 1...cycles {
            applySyntheticThermalDelta(vm: vm, step: step, targetCPUCelsius: rapidAuditSequence[(step - 1) % rapidAuditSequence.count])
            root.layoutSubtreeIfNeeded()
            try assertThermalFramesStrictlyContained(groups: groups, in: root, cpuExpanded: expectCPUExpanded)
            try? await Task.sleep(for: .milliseconds(35))
        }
    }

    static func assertThermalFramesStrictlyContained(groups: [ThermalSensorGroup], in root: NSView, cpuExpanded: Bool) throws {
        for group in groups {
            let key = group.category.rawValue
            let card = try unwrap(findTaggedView("thermal.group.\(key)", in: root), "missing thermal.group.\(key)")
            let bounds = card.convert(card.bounds, to: root).insetBy(dx: -2.0, dy: -2.0)
            for tag in ["thermal.avg.\(key)", "thermal.chart.\(key)", "thermal.max.\(key)"] {
                let sub = try unwrap(findTaggedView(tag, in: root), "missing \(tag)")
                try assertTrue(bounds.contains(sub.convert(sub.bounds, to: root)), "anti-overflow: '\(tag)' escaped '\(key)' card")
            }
            let avgView = try unwrap(
                findTaggedView("thermal.avg.\(key)", in: root) as? PassThroughProbeNSView,
                "thermal-avg: 'thermal.avg.\(key)' must render via lightweight direct Text (PassThroughProbeNSView), never a nested NSHostingView"
            )
            try assertDirectThermalAverageView(avgView, card: card, key: key)
            if !group.isCollapsible, let single = group.sensors.first {
                try assertTrue(
                    findTaggedView("thermal.sensor.\(single.id)", in: root) == nil,
                    "single-sensor '\(key)' must NOT render raw sensor ID '\(single.id)'"
                )
            }
            if cpuExpanded, group.category == .cpu {
                let tray = try unwrap(findTaggedView("thermal.groupBody.cpu", in: root), "missing thermal.groupBody.cpu")
                let trayBounds = tray.convert(tray.bounds, to: root).insetBy(dx: -2.0, dy: -2.0)
                for sensor in group.sensors {
                    let tile = try unwrap(findTaggedView("thermal.sensor.\(sensor.id)", in: root), "missing thermal.sensor.\(sensor.id)")
                    let tileRect = tile.convert(tile.bounds, to: root)
                    try assertTrue(trayBounds.contains(tileRect) && bounds.contains(tileRect), "anti-overflow: tile '\(sensor.id)' escaped CPU card")
                }
            }
        }
    }

    private static func assertDirectThermalAverageView(_ avgView: PassThroughProbeNSView, card: NSView, key: String) throws {
        try assertTrue(
            abs(avgView.bounds.height - 32.0) <= 1.0 && avgView.bounds.width > 0,
            "thermal-avg(\(key)): direct average Text must stay 32pt tall (bounds=\(avgView.bounds))"
        )
        let observed = avgView.observedText ?? ""
        try assertTrue(
            observed.hasSuffix("°C") && observed.count >= 4,
            "thermal-avg(\(key)): expected formatted Celsius readout, got '\(observed)'"
        )
        func assertNoNestedHostingViews(in view: NSView) throws {
            for sub in view.subviews {
                let className = String(describing: type(of: sub))
                try assertTrue(
                    !className.contains("NSHostingView"),
                    "thermal-avg(\(key)): card must NOT embed nested NSHostingView '\(className)'"
                )
                try assertNoNestedHostingViews(in: sub)
            }
        }
        try assertNoNestedHostingViews(in: card)

        if let avgLayer = avgView.layer, let cardLayer = card.layer {
            let avgPres = avgLayer.presentation() ?? avgLayer
            let cardPres = cardLayer.presentation() ?? cardLayer
            let liveInCard = avgPres.convert(avgPres.bounds, to: cardPres)
            try assertTrue(
                liveInCard.origin.x.isFinite && liveInCard.origin.y.isFinite
                    && cardPres.bounds.insetBy(dx: -2.0, dy: -2.0).contains(liveInCard),
                "thermal-avg(\(key)): presentation layer escaped card (\(liveInCard) vs \(cardPres.bounds))"
            )
        }
    }

    // MARK: - GPU & SSD Thermal Card Header Metadata Verification (v1.3.3)

    static func verifyThermalHardwareMetadataHeaders() async throws {
        let previousLang = MacFanCurveL10n.overrideLanguage
        defer { MacFanCurveL10n.overrideLanguage = previousLang }

        // 1. Formatter edge cases: full metadata, partial fallbacks, and clean nil omission.
        let fullProfile = HardwareProfile.mac15_6Default
        for (lang, expectedCPU, expectedGPU, expectedCoreToken) in [
            ("zh-Hans", "Apple M3 Pro · 11 核（5 性能 + 6 能效）", "Apple M3 Pro · 14 核", "核"),
            ("en", "Apple M3 Pro · 11-Core (5P + 6E)", "Apple M3 Pro · 14-Core", "-Core"),
        ] {
            MacFanCurveL10n.overrideLanguage = lang
            let cpuFull = MacFanCurveFormat.chipNameWithCoreTopology(profile: fullProfile)
            try assertTrue(
                cpuFull == expectedCPU,
                "hw-meta(\(lang)): expected CPU '\(expectedCPU)', got '\(cpuFull)'"
            )
            let gpuFull = MacFanCurveFormat.gpuHeaderDetail(profile: fullProfile)
            try assertTrue(
                gpuFull == expectedGPU && (gpuFull?.contains(expectedCoreToken) == true),
                "hw-meta(\(lang)): expected GPU '\(expectedGPU)', got '\(String(describing: gpuFull))'"
            )
            try assertTrue(
                MacFanCurveFormat.ssdHeaderDetail(profile: fullProfile) == "APPLE SSD AP0512Z · 500 GB",
                "hw-meta(\(lang)): SSD full detail mismatch"
            )

            let gpuModelOnly = HardwareProfile(modelIdentifier: "Mac15,6", chipDisplayName: "M3 Pro", gpuModelName: "Apple M3 Pro", fanRanges: [])
            try assertTrue(
                MacFanCurveFormat.gpuHeaderDetail(profile: gpuModelOnly) == "Apple M3 Pro",
                "hw-meta(\(lang)): GPU model-only fallback mismatch"
            )

            let gpuCoresOnly = HardwareProfile(modelIdentifier: "Mac15,6", chipDisplayName: "M3 Pro", gpuCoreCount: 14, fanRanges: [])
            try assertTrue(
                MacFanCurveFormat.gpuHeaderDetail(profile: gpuCoresOnly) == expectedGPU,
                "hw-meta(\(lang)): GPU cores-only fallback must reuse formatted chip name"
            )

            let gpuAbsent = HardwareProfile(modelIdentifier: "Mac15,6", chipDisplayName: "M3 Pro", fanRanges: [])
            try assertTrue(
                MacFanCurveFormat.gpuHeaderDetail(profile: gpuAbsent) == nil,
                "hw-meta(\(lang)): absent GPU metadata must omit label (nil)"
            )

            let ssdModelOnly = HardwareProfile(modelIdentifier: "Mac15,6", chipDisplayName: "M3 Pro", ssdModelName: "APPLE SSD AP0512Z", fanRanges: [])
            try assertTrue(
                MacFanCurveFormat.ssdHeaderDetail(profile: ssdModelOnly) == "APPLE SSD AP0512Z",
                "hw-meta(\(lang)): SSD model-only fallback mismatch"
            )

            let ssdCapOnly = HardwareProfile(modelIdentifier: "Mac15,6", chipDisplayName: "M3 Pro", ssdCapacityBytes: 1_000_555_581_440, fanRanges: [])
            try assertTrue(
                MacFanCurveFormat.ssdHeaderDetail(profile: ssdCapOnly) == "1 TB",
                "hw-meta(\(lang)): SSD capacity-only fallback mismatch"
            )

            let ssdAbsent = HardwareProfile(modelIdentifier: "Mac15,6", chipDisplayName: "M3 Pro", ssdModelName: "  ", ssdCapacityBytes: 0, fanRanges: [])
            try assertTrue(
                MacFanCurveFormat.ssdHeaderDetail(profile: ssdAbsent) == nil,
                "hw-meta(\(lang)): absent/blank SSD metadata must omit label (nil)"
            )
        }

        // 2. Hosted rendering in both zh-Hans & en across standard (580pt) and narrow (400pt) widths.
        for (lang, expectedCPU, expectedGPU) in [
            ("zh-Hans", "Apple M3 Pro · 11 核（5 性能 + 6 能效）", "Apple M3 Pro · 14 核"),
            ("en", "Apple M3 Pro · 11-Core (5P + 6E)", "Apple M3 Pro · 14-Core"),
        ] {
            MacFanCurveL10n.overrideLanguage = lang
            let vm = await makeViewModel(scenario: .normal, extraPresets: 0)
            vm.expandedThermalCategories = []
            for otherCategory in [SensorCategory.battery, .ambient, .soc, .other] {
                try assertTrue(
                    vm.thermalCardHeaderDetail(for: otherCategory) == nil,
                    "hw-meta(\(lang)): category '\(otherCategory.rawValue)' must omit trailing header detail"
                )
            }

            for hostWidth in [CGFloat(580), CGFloat(400)] {
                let hostSize = NSSize(width: hostWidth, height: 1500)
                let host = NSHostingView(
                    rootView: ThermalMonitorView(viewModel: vm)
                        .frame(width: hostSize.width, height: hostSize.height)
                        .environment(\.locale, Locale(identifier: lang))
                )
                let win = makeOffscreenWindow(contentView: host, size: hostSize)
                defer { win.orderOut(nil) }
                await settleLayout(host)

                let checks: [(category: SensorCategory, tag: String, expectedText: String)] = [
                    (.cpu, "thermal.chipTopology", expectedCPU),
                    (.gpu, "thermal.gpuInfo", expectedGPU),
                    (.storage, "thermal.ssdInfo", "APPLE SSD AP0512Z · 500 GB"),
                ]
                var cpuDetailHeight: CGFloat?
                for check in checks {
                    let key = check.category.rawValue
                    let actualText = try renderedTagText(check.tag, in: host)
                    try assertTrue(
                        actualText == check.expectedText,
                        "hw-meta(\(lang)@\(Int(hostWidth))): '\(check.tag)' expected '\(check.expectedText)', got '\(actualText)'"
                    )
                    let cardRect = try viewRect(tagged: "thermal.group.\(key)", in: host)
                    let titleRect = try viewRect(tagged: "thermal.headerTitle.\(key)", in: host)
                    let detailRect = try viewRect(tagged: check.tag, in: host)
                    try assertTrue(
                        cardRect.insetBy(dx: -1.0, dy: -1.0).contains(detailRect),
                        "hw-meta(\(lang)@\(Int(hostWidth))): '\(check.tag)' escaped card bounds"
                    )
                    try assertTrue(
                        detailRect.width > 20 && detailRect.height > 8 && detailRect.height <= 22.0,
                        "hw-meta(\(lang)@\(Int(hostWidth))): '\(check.tag)' must stay single-line (rect=\(detailRect))"
                    )
                    if let baselineH = cpuDetailHeight {
                        try assertTrue(
                            abs(detailRect.height - baselineH) <= 1.0,
                            "hw-meta(\(lang)@\(Int(hostWidth))): '\(check.tag)' height \(detailRect.height) diverged from CPU \(baselineH)"
                        )
                    } else {
                        cpuDetailHeight = detailRect.height
                    }
                    try assertTrue(
                        !titleRect.intersects(detailRect) && titleRect.maxX <= detailRect.minX - 6.0,
                        "hw-meta(\(lang)@\(Int(hostWidth))): '\(check.tag)' overlapped left title (title=\(titleRect), detail=\(detailRect))"
                    )
                    try assertTrue(
                        abs(detailRect.midY - titleRect.midY) <= 4.0,
                        "hw-meta(\(lang)@\(Int(hostWidth))): '\(check.tag)' vertically misaligned with title (title=\(titleRect), detail=\(detailRect))"
                    )
                }

                for untouched in ["battery", "ambient", "soc"] {
                    try assertTrue(
                        findView(tagged: "thermal.headerDetail.\(untouched)", in: host) == nil,
                        "hw-meta(\(lang)@\(Int(hostWidth))): unexpected header detail on '\(untouched)'"
                    )
                }
            }
        }

        // 3. Static metadata preservation across incoming snapshots omitting GPU/SSD fields + live language switch.
        MacFanCurveL10n.overrideLanguage = "zh-Hans"
        let liveVM = await makeViewModel(scenario: .normal, extraPresets: 0)
        liveVM.expandedThermalCategories = []
        let bareProfile = HardwareProfile(
            modelIdentifier: liveVM.hardwareProfile.modelIdentifier,
            chipDisplayName: liveVM.hardwareProfile.chipDisplayName,
            cpuCoreTopologyLabel: nil,
            fanRanges: liveVM.hardwareProfile.fanRanges
        )
        let beforeProfile = liveVM.hardwareProfile
        liveVM.applyIncomingSnapshot(liveVM.snapshot, profile: bareProfile)
        try assertTrue(
            liveVM.hardwareProfile == beforeProfile
                && liveVM.hardwareProfile.cpuPerformanceCoreCount == 5
                && liveVM.hardwareProfile.cpuEfficiencyCoreCount == 6
                && liveVM.hardwareProfile.cpuTotalCoreCount == 11
                && liveVM.chipDisplayWithCoreTopology == "Apple M3 Pro · 11 核（5 性能 + 6 能效）"
                && liveVM.gpuDisplayWithCoreCount == "Apple M3 Pro · 14 核"
                && liveVM.ssdDisplayWithCapacity == "APPLE SSD AP0512Z · 500 GB",
            "hw-meta: applyIncomingSnapshot must preserve static CPU core counts/topology, GPU, and SSD metadata when omitted by telemetry"
        )

        let switchSize = NSSize(width: 580, height: 1500)
        let switchHost = NSHostingView(rootView: ThermalMonitorView(viewModel: liveVM).frame(width: switchSize.width, height: switchSize.height))
        let switchWin = makeOffscreenWindow(contentView: switchHost, size: switchSize)
        defer { switchWin.orderOut(nil) }
        await settleLayout(switchHost)
        try assertTrue(
            try renderedTagText("thermal.chipTopology", in: switchHost) == "Apple M3 Pro · 11 核（5 性能 + 6 能效）"
                && renderedTagText("thermal.gpuInfo", in: switchHost) == "Apple M3 Pro · 14 核",
            "hw-meta: initial zh-Hans CPU/GPU header label mismatch"
        )
        liveVM.setLanguagePreference(.english)
        try? await Task.sleep(for: .milliseconds(70))
        await settleLayout(switchHost)
        try assertTrue(
            try renderedTagText("thermal.chipTopology", in: switchHost) == "Apple M3 Pro · 11-Core (5P + 6E)"
                && renderedTagText("thermal.gpuInfo", in: switchHost) == "Apple M3 Pro · 14-Core",
            "hw-meta: live language switch failed to update CPU/GPU header labels"
        )

        // 4. Graceful omission when GPU & SSD metadata are absent on HardwareProfile.
        let mock = MockFanControlService(scenario: .normal, enableLiveJitter: false)
        let initial = await mock.currentSnapshot
        let strippedProfile = HardwareProfile(
            modelIdentifier: "Mac15,6",
            chipDisplayName: "M3 Pro",
            cpuCoreTopologyLabel: "5P + 6E",
            fanRanges: HardwareProfile.mac15_6Default.fanRanges
        )
        let absentVM = MacFanCurveViewModel(service: mock, initialSnapshot: initial, initialHardwareProfile: strippedProfile, isDemoMode: true)
        absentVM.expandedThermalCategories = []
        let absentHost = NSHostingView(rootView: ThermalMonitorView(viewModel: absentVM).frame(width: switchSize.width, height: switchSize.height))
        let absentWin = makeOffscreenWindow(contentView: absentHost, size: switchSize)
        defer { absentWin.orderOut(nil) }
        await settleLayout(absentHost)
        try assertTrue(
            findView(tagged: "thermal.chipTopology", in: absentHost) != nil
                && findView(tagged: "thermal.gpuInfo", in: absentHost) == nil
                && findView(tagged: "thermal.ssdInfo", in: absentHost) == nil,
            "hw-meta: absent GPU/SSD metadata must cleanly omit GPU & SSD header labels while keeping CPU label"
        )
    }
}
