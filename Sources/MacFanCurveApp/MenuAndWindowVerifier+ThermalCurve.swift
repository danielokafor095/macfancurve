import AppKit
import MacFanCurveCore
import SwiftUI

extension MenuAndWindowVerifier {
    // MARK: - BIOS PWM Dynamic Thermal Curve Editor (Unified Card, Mode Dropdown & L10n Parity)

    static func verifyThermalCurveEditorAndTransitions() async throws {
        let previousLang = MacFanCurveL10n.overrideLanguage
        defer { MacFanCurveL10n.overrideLanguage = previousLang }

        // 1. Verify default 5 presets, sidebar/menu formatting, unified curve+points card, auto-stop copy & zero leaked keys.
        let localeChecks: [(
            lang: String,
            expectedOrder: [String],
            expectedSidebarCurve: String,
            expectedBalancedMenu: String,
            expectedAutoStopTitle: String,
            expectedAutoStopDisabled: String,
            expectedModeLabel: String
        )] = [
            (
                "zh-Hans",
                ["系统控制", "静音", "均衡", "性能", "全速散热"],
                "温控 · CPU",
                "均衡（温控 · CPU）",
                "低于起始节点温度时，交回系统控制",
                "关闭时将保持起始节点设定的转速运行",
                "调控模式"
            ),
            (
                "en",
                ["System Control", "Silent", "Balanced", "Performance", "Full Blast"],
                "Curve · CPU",
                "Balanced (Curve · CPU)",
                "Hand off to system below start temperature",
                "When off, fans hold the start point's target RPM",
                "Control Mode"
            ),
        ]
        let keyPrefixes = ["app.", "menubar.", "format.", "fan.", "preset.", "curve.", "sidebar.", "thermal.", "sensor.", "settings.", "helper.", "error.", "conflict."]

        for check in localeChecks {
            MacFanCurveL10n.overrideLanguage = check.lang
            let vm = await makeViewModel(scenario: .normal, extraPresets: 0)
            let orderedNames = vm.menuOrderedPresets.map(\.localizedDisplayName)
            try assertTrue(
                orderedNames == check.expectedOrder,
                "curve(\(check.lang)): expected 5 default presets \(check.expectedOrder), got \(orderedNames)"
            )

            let silent = try unwrap(vm.preset(for: FanPreset.lightSeedPresetID), "curve(\(check.lang)): missing silent preset")
            let balanced = try unwrap(vm.preset(for: FanPreset.balancedSeedPresetID), "curve(\(check.lang)): missing balanced preset")
            let perf = try unwrap(vm.preset(for: FanPreset.performanceSeedPresetID), "curve(\(check.lang)): missing performance preset")
            try assertTrue(
                silent.mode.curveSpec?.allowAutoStopBelowMinTemp == true
                    && balanced.mode.isCurve
                    && perf.mode.isCurve,
                "curve(\(check.lang)): Silent/Balanced/Performance starters must be dynamic curves with Silent auto-stop enabled"
            )
            try assertTrue(
                MacFanCurveFormat.presetSidebarSummary(balanced.mode) == check.expectedSidebarCurve,
                "curve(\(check.lang)): sidebar summary mismatch: got '\(MacFanCurveFormat.presetSidebarSummary(balanced.mode))'"
            )
            try assertTrue(
                MacFanCurveFormat.presetMenuTitle(balanced) == check.expectedBalancedMenu,
                "curve(\(check.lang)): menu title mismatch: got '\(MacFanCurveFormat.presetMenuTitle(balanced))'"
            )

            let editorSize = NSSize(width: 560, height: 880)
            let host = NSHostingView(
                rootView: PresetCustomDetailView(viewModel: vm, preset: balanced)
                    .frame(width: editorSize.width, height: editorSize.height)
                    .environment(\.locale, Locale(identifier: check.lang))
            )
            let win = makeOffscreenWindow(contentView: host, size: editorSize)
            defer { win.orderOut(nil) }
            await settleLayout(host)

            let cardRect = try viewRect(tagged: "preset.card", in: host).insetBy(dx: -2, dy: -2)
            let modeCardRect = try viewRect(tagged: "preset.modeCard", in: host).insetBy(dx: -2, dy: -2)
            let modePickerRect = try viewRect(tagged: "preset.modePicker", in: host)
            let unifiedCardRect = try viewRect(tagged: "curve.card.unified", in: host).insetBy(dx: -2, dy: -2)
            let graphSectionRect = try viewRect(tagged: "curve.section.graph", in: host)
            let pointsSectionRect = try viewRect(tagged: "curve.points", in: host)
            let autoStopCardRect = try viewRect(tagged: "curve.card.autoStop", in: host).insetBy(dx: -2, dy: -2)
            let canvasRect = try viewRect(tagged: "curve.canvas", in: host)

            try assertTrue(
                modeCardRect.contains(modePickerRect)
                    && findView(tagged: "preset.modeSwitcher", in: host) == nil,
                "curve(\(check.lang)): mode picker must live inside preset.modeCard with legacy modeSwitcher removed"
            )
            try assertTrue(
                renderedTagText("preset.modeLabel", in: host) == check.expectedModeLabel,
                "curve(\(check.lang)): mode label expected '\(check.expectedModeLabel)'"
            )
            try assertTrue(
                canvasRect.width >= 300 && abs(canvasRect.height - ThermalCurveCanvasView.canvasHeight) <= 1.5,
                "curve(\(check.lang)): invalid curve.canvas frame \(canvasRect)"
            )
            // Verify Curve + Points live inside ONE unified card (`curve.card.unified`)!
            try assertTrue(
                cardRect.contains(canvasRect)
                    && unifiedCardRect.contains(canvasRect)
                    && unifiedCardRect.contains(graphSectionRect)
                    && unifiedCardRect.contains(pointsSectionRect),
                "curve(\(check.lang)): curve.canvas and curve.points must both live inside ONE unified card curve.card.unified"
            )
            let stackedCleanly = host.isFlipped
                ? (modeCardRect.maxY <= unifiedCardRect.minY + 4.0
                    && graphSectionRect.maxY <= pointsSectionRect.minY + 2.0
                    && unifiedCardRect.maxY <= autoStopCardRect.minY + 4.0)
                : (modeCardRect.minY >= unifiedCardRect.maxY - 4.0
                    && graphSectionRect.minY >= pointsSectionRect.maxY - 2.0
                    && unifiedCardRect.minY >= autoStopCardRect.maxY - 4.0)
            try assertTrue(
                stackedCleanly,
                "curve(\(check.lang)): mode card, unified curve+points card, and auto-stop card must stack cleanly"
            )

            // Verify auto-stop OFF copy on Balanced preset.
            try assertTrue(
                renderedTagText("curve.autoStopTitle", in: host) == check.expectedAutoStopTitle
                    && renderedTagText("curve.autoStopCaption", in: host) == check.expectedAutoStopDisabled,
                "curve(\(check.lang)): auto-stop OFF title/caption mismatch"
            )

            // Verify auto-stop ON copy on Silent preset.
            let silentHost = NSHostingView(
                rootView: PresetCustomDetailView(viewModel: vm, preset: silent)
                    .frame(width: editorSize.width, height: editorSize.height)
                    .environment(\.locale, Locale(identifier: check.lang))
            )
            let silentWin = makeOffscreenWindow(contentView: silentHost, size: editorSize)
            defer { silentWin.orderOut(nil) }
            await settleLayout(silentHost)
            let silentStart = Int((silent.mode.curveSpec?.points.first?.temperatureC ?? 45).rounded())
            let silentResume = min(100, Int(((silent.mode.curveSpec?.points.first?.temperatureC ?? 45) + (silent.mode.curveSpec?.hysteresisC ?? 3)).rounded()))
            let expectedOnCaption = MacFanCurveL10n.format("curve.auto_stop.caption_format", silentStart, silentResume)
            try assertTrue(
                renderedTagText("curve.autoStopTitle", in: silentHost) == check.expectedAutoStopTitle
                    && renderedTagText("curve.autoStopCaption", in: silentHost) == expectedOnCaption,
                "curve(\(check.lang)): auto-stop ON caption mismatch (expected '\(expectedOnCaption)')"
            )

            // Zero `%` unit toggles anywhere in curve editor.
            try assertTrue(
                findView(tagged: "curve.unitToggle", in: host) == nil
                    && findView(tagged: "fixed.unitToggle", in: host) == nil,
                "curve(\(check.lang)): % unit toggle must be completely absent"
            )

            for requiredTag in ["preset.modePicker", "curve.editor", "curve.sensorPicker", "curve.liveBadge", "curve.addPoint", "curve.autoStopToggle"] {
                let rect = try viewRect(tagged: requiredTag, in: host)
                try assertTrue(rect.width > 0 && rect.height > 0, "curve(\(check.lang)): zero-size frame for '\(requiredTag)'")
                try assertTrue(cardRect.contains(rect), "curve(\(check.lang)): '\(requiredTag)' escaped preset.card")
            }
            try assertTrue(
                unifiedCardRect.contains(try viewRect(tagged: "curve.sensorPicker", in: host))
                    && unifiedCardRect.contains(try viewRect(tagged: "curve.liveBadge", in: host))
                    && unifiedCardRect.contains(try viewRect(tagged: "curve.addPoint", in: host))
                    && autoStopCardRect.contains(try viewRect(tagged: "curve.autoStopToggle", in: host)),
                "curve(\(check.lang)): controls escaped their dedicated Settings cards"
            )

            let canvasBounds = canvasRect.insetBy(dx: -16, dy: -16)
            for idx in 0..<4 {
                let ptRect = try viewRect(tagged: "curve.point.\(idx)", in: host)
                try assertTrue(
                    abs(ptRect.width - ThermalCurveCanvasView.handleSize) <= 1.0
                        && abs(ptRect.height - ThermalCurveCanvasView.handleSize) <= 1.0,
                    "curve(\(check.lang)): curve.point.\(idx) must match \(Int(ThermalCurveCanvasView.handleSize))x\(Int(ThermalCurveCanvasView.handleSize)) handle bounds (got \(ptRect))"
                )
                try assertTrue(canvasBounds.contains(ptRect), "curve(\(check.lang)): curve.point.\(idx) escaped curve.canvas")

                let rowRect = try viewRect(tagged: "curve.pointRow.\(idx)", in: host)
                let tempInputRect = try viewRect(tagged: "curve.pointTempInput.\(idx)", in: host)
                let rpmInputRect = try viewRect(tagged: "curve.pointRPMInput.\(idx)", in: host)
                try assertTrue(rowRect.width > 0 && rowRect.height > 0, "curve(\(check.lang)): zero-size point row #\(idx)")
                try assertTrue(
                    unifiedCardRect.contains(rowRect) && unifiedCardRect.contains(tempInputRect) && unifiedCardRect.contains(rpmInputRect),
                    "curve(\(check.lang)): curve.pointRow.\(idx) or inputs escaped curve.card.unified"
                )
            }

            try assertTrue(
                findEditableTextFields(in: host).isEmpty
                    && !(win.firstResponder is NSText)
                    && !(win.firstResponder is NSControl),
                "curve(\(check.lang)): BIOS curve editor must have zero auto-focus rings"
            )

            let rendered = collectAccessibilityAndTextStrings(in: host)
                + ThermalCurveSource.allCases.map(\.localizedTitle)
                + ThermalCurveSource.allCases.map(\.compactLabel)
                + [
                    MacFanCurveL10n.string("preset.fixed.link_dual_checkbox"),
                    MacFanCurveL10n.format("preset.fixed.link_multi_checkbox", 3),
                    MacFanCurveL10n.string("preset.linked_switch.caption_dual_linked"),
                    MacFanCurveL10n.format("preset.linked_switch.caption_multi_linked_format", 3),
                    MacFanCurveL10n.string("preset.linked_switch.caption_dual_independent"),
                    MacFanCurveL10n.string("preset.linked_switch.caption_multi_independent"),
                    MacFanCurveL10n.string("sidebar.preset.double_click_help"),
                    MacFanCurveL10n.format("curve.points.delete_confirm_title", 2),
                    MacFanCurveL10n.format("curve.points.delete_confirm_message", 55, "3,662"),
                    MacFanCurveL10n.string("curve.points.delete_confirm_button"),
                    MacFanCurveL10n.format("curve.points.temp_input_a11y", 2, 37, 73),
                    MacFanCurveL10n.format("curve.points.temp_input_help", 37, 73),
                    MacFanCurveL10n.format("curve.points.rpm_input_a11y", 2, "2,317", "5,455"),
                    MacFanCurveL10n.format("curve.points.rpm_input_help", "2,317", "5,455"),
                ]
            let sampleRPMText = MacFanCurveFormat.curveRPM(
                balanced.mode.curveSpec?.points[1].speedPercent ?? 30,
                minRPM: vm.hardwareProfile.commonMinRPM,
                maxRPM: vm.hardwareProfile.commonMaxRPM
            )
            let yAxisMaxTick = MacFanCurveFormat.compactRPMTick(vm.hardwareProfile.commonMaxRPM)
            try assertTrue(
                sampleRPMText.hasSuffix(" RPM") && !sampleRPMText.contains("%") && yAxisMaxTick.hasSuffix("k"),
                "curve(\(check.lang)): RPM-only formatters mismatch: sample='\(sampleRPMText)', tick='\(yAxisMaxTick)'"
            )
            try assertTrue(
                !rendered.contains { $0 == "%" || $0.hasSuffix("%") },
                "curve(\(check.lang)): BIOS curve UI must not display % speed units: \(rendered.filter { $0.contains("%") })"
            )
            for text in rendered {
                for prefix in keyPrefixes {
                    try assertTrue(!text.hasPrefix(prefix), "curve(\(check.lang)): missing localization key leaked: '\(text)'")
                }
            }
        }

        // 2. Verify drag math, monotonic bounds, and tooltip containment.
        MacFanCurveL10n.overrideLanguage = "zh-Hans"
        let metrics = ThermalCurveCanvasView.PlotMetrics(size: CGSize(width: 496, height: ThermalCurveCanvasView.canvasHeight))
        let draggedCrossing = ThermalCurveCanvasView.updatedCurve(
            .balancedDefault,
            draggingIndex: 1,
            to: CGPoint(x: metrics.x(for: 95), y: metrics.y(for: 98)),
            metrics: metrics
        )
        try assertTrue(
            draggedCrossing.points[1].temperatureC <= draggedCrossing.points[2].temperatureC - FanCurveSpec.minimumTemperatureGapC
                && draggedCrossing.points[1].speedPercent <= draggedCrossing.points[2].speedPercent,
            "curve-drag: point #2 must clamp strictly below point #3 without crossing"
        )
        let tipSize = CGSize(width: 112, height: 22)
        for samplePt in [
            CGPoint(x: metrics.plotRect.minX, y: metrics.plotRect.minY),
            CGPoint(x: metrics.plotRect.maxX, y: metrics.plotRect.minY),
            CGPoint(x: metrics.plotRect.midX, y: metrics.plotRect.midY),
            CGPoint(x: metrics.plotRect.maxX, y: metrics.plotRect.maxY),
        ] {
            let origin = ThermalCurveCanvasView.tooltipOrigin(for: samplePt, in: metrics.plotRect, tooltipSize: tipSize)
            let tipRect = CGRect(origin: origin, size: tipSize)
            try assertTrue(
                metrics.plotRect.insetBy(dx: -0.5, dy: -0.5).contains(tipRect),
                "curve-drag: tooltip \(tipRect) escaped plotRect \(metrics.plotRect)"
            )
        }

        // 3. Verify createNewCustomPreset defaults to curve, point CRUD, auto-stop toggle, and Curve <-> Fixed transitions.
        let vm = await makeViewModel(scenario: .normal, extraPresets: 0)
        let created = try unwrap(vm.createNewCustomPreset(), "curve-crud: createNewCustomPreset returned nil")
        try assertTrue(
            created.mode == .curve(.balancedDefault),
            "curve-crud: newly created preset must default to balanced dynamic curve"
        )

        var workingCurve = try unwrap(created.mode.curveSpec, "missing created curve spec")
        while workingCurve.canAddPoint {
            let inserted = try unwrap(workingCurve.addingMidpoint(), "addingMidpoint returned nil before maxPointCount")
            workingCurve = inserted.spec
        }
        try assertTrue(
            workingCurve.points.count == FanCurveSpec.maxPointCount && !workingCurve.canAddPoint,
            "curve-crud: expected max \(FanCurveSpec.maxPointCount) points, got \(workingCurve.points.count)"
        )

        workingCurve.allowAutoStopBelowMinTemp = true
        vm.updateCustomPreset(id: created.id, mode: .curve(workingCurve), syncHardwareIfActive: true)
        let savedCurve = try unwrap(vm.preset(for: created.id)?.mode.curveSpec, "saved curve missing")
        try assertTrue(
            savedCurve.allowAutoStopBelowMinTemp && savedCurve.points.count == 8,
            "curve-crud: auto-stop/8-point mutation did not persist"
        )

        var reducedCurve = savedCurve
        while reducedCurve.points.count > FanCurveSpec.minPointCount {
            reducedCurve.points.removeLast()
        }
        try assertTrue(!reducedCurve.canRemovePoint, "curve-crud: 2-point curve must disallow further removal")

        let evalTemp = vm.thermal.flatMap { reducedCurve.sensorSource.temperature(from: $0) } ?? 55.0
        let fixedRPM = FanCurvePoint.rpm(
            forPercent: reducedCurve.evaluateSpeedPercent(at: evalTemp),
            minRPM: vm.hardwareProfile.commonMinRPM,
            maxRPM: vm.hardwareProfile.commonMaxRPM
        )
        vm.updateCustomPreset(id: created.id, mode: .custom(.linked(rpm: fixedRPM)), syncHardwareIfActive: true)
        try assertTrue(
            vm.preset(for: created.id)?.mode == .custom(.linked(rpm: fixedRPM)),
            "curve-mode-switch: Curve -> Fixed Speed did not persist"
        )

        let backToCurve = FanCurveSpec.fromFixedRPM(fixedRPM, profile: vm.hardwareProfile, displayUnit: .rpm)
        vm.updateCustomPreset(id: created.id, mode: .curve(backToCurve), syncHardwareIfActive: true)
        let restoredCurve = try unwrap(vm.preset(for: created.id)?.mode.curveSpec, "Fixed -> Curve did not persist")
        try assertTrue(
            restoredCurve.points.count == 4,
            "curve-mode-switch: Fixed -> Curve must produce 4-point curve"
        )

        vm.deletePreset(try unwrap(vm.preset(for: created.id), "missing created preset for cleanup"))
        try await verifyThermalCurveHoverOverlay()
        try await verifyThermalCurveNodeDragAndHitTesting()
        print("PASS [thermal-curve-ui]: unified curve+points card, borderless mode/sensor pickers, auto-stop copy, hover tooltip, drag clamping & zh-Hans/en parity verified")
    }

    // MARK: - Interactive Curve Hover Tooltip (Evaluation, Edge Clamping, Hosted Render & Invariants)

    private static func verifyThermalCurveHoverOverlay() async throws {
        let minRPM = 1800, maxRPM = 6200
        let canvasSize = CGSize(width: 496, height: ThermalCurveCanvasView.canvasHeight)
        let metrics = ThermalCurveCanvasView.PlotMetrics(size: canvasSize)

        // 1. Piecewise-linear evaluation before first point (auto-stop OFF & ON), between points, on nodes, and above last point.
        MacFanCurveL10n.overrideLanguage = "zh-Hans"
        let belowNoStop = try unwrap(
            ThermalCurveHoverLogic.sample(atTemperatureC: 22.5, curve: .performanceDefault, metrics: metrics, minRPM: minRPM, maxRPM: maxRPM),
            "curve-hover: missing sample below first point (auto-stop OFF)"
        )
        let perfBaseRPM = FanCurvePoint.rpm(forPercent: 20.0, minRPM: minRPM, maxRPM: maxRPM)
        try assertTrue(
            !belowNoStop.isAutoStop && abs(belowNoStop.speedPercent - 20.0) < 0.01 && belowNoStop.targetRPM == perfBaseRPM
                && abs(belowNoStop.plotPoint.y - metrics.y(for: 20.0)) < 0.01
                && belowNoStop.tooltipText == "22.5°C · \(MacFanCurveFormat.rpm(perfBaseRPM))",
            "curve-hover: below-start auto-stop OFF mismatch: \(belowNoStop)"
        )

        let customAutoStop = FanCurveSpec(
            sensorSource: .cpuAverage,
            points: [FanCurvePoint(temperatureC: 45, speedPercent: 25), FanCurvePoint(temperatureC: 85, speedPercent: 80)],
            displayUnit: .rpm,
            allowAutoStopBelowMinTemp: true
        )
        for (lang, expectedSystemLabel) in [("zh-Hans", "系统控制"), ("en", "System Control")] {
            MacFanCurveL10n.overrideLanguage = lang
            let belowStop = try unwrap(
                ThermalCurveHoverLogic.sample(atTemperatureC: 32.5, curve: customAutoStop, metrics: metrics, minRPM: minRPM, maxRPM: maxRPM),
                "curve-hover(\(lang)): missing auto-stop sample"
            )
            try assertTrue(
                belowStop.isAutoStop && belowStop.targetRPM == 0 && abs(belowStop.plotPoint.y - metrics.y(for: 0.0)) < 0.01
                    && belowStop.tooltipText == "32.5°C · \(expectedSystemLabel)",
                "curve-hover(\(lang)): auto-stop sample mismatch: \(belowStop.tooltipText)"
            )
        }

        let atStart = try unwrap(
            ThermalCurveHoverLogic.sample(atTemperatureC: 45.0, curve: customAutoStop, metrics: metrics, minRPM: minRPM, maxRPM: maxRPM),
            "curve-hover: missing exact start-temp sample"
        )
        let startRPM = FanCurvePoint.rpm(forPercent: 25.0, minRPM: minRPM, maxRPM: maxRPM)
        try assertTrue(
            !atStart.isAutoStop && abs(atStart.speedPercent - 25.0) < 0.01 && atStart.targetRPM == startRPM
                && abs(atStart.plotPoint.y - metrics.y(for: 25.0)) < 0.01,
            "curve-hover: exact start temperature must evaluate active curve, not auto-stop"
        )

        let midRamp = try unwrap(
            ThermalCurveHoverLogic.sample(atTemperatureC: 65.0, curve: .balancedDefault, metrics: metrics, minRPM: minRPM, maxRPM: maxRPM),
            "curve-hover: missing mid-ramp sample"
        )
        try assertTrue(!midRamp.isAutoStop && abs(midRamp.speedPercent - 50.0) < 0.01 && midRamp.targetRPM == 4000, "curve-hover: midpoint 65°C mismatch: \(midRamp)")

        let node1 = FanCurveSpec.balancedDefault.points[1] // 55°C, 30%
        let nearNode1 = CGPoint(x: metrics.x(for: node1.temperatureC) + 3.0, y: metrics.y(for: node1.speedPercent) - 2.0)
        let snapped = try unwrap(
            ThermalCurveHoverLogic.sample(at: nearNode1, curve: .balancedDefault, metrics: metrics, minRPM: minRPM, maxRPM: maxRPM),
            "curve-hover: missing snapped node sample"
        )
        let node1RPM = FanCurvePoint.rpm(forPercent: node1.speedPercent, minRPM: minRPM, maxRPM: maxRPM)
        try assertTrue(
            snapped.snappedPointID == node1.id && snapped.temperatureC == 55.0 && snapped.targetRPM == node1RPM
                && snapped.tooltipText == "55°C · \(MacFanCurveFormat.rpm(node1RPM))",
            "curve-hover: control-point snap mismatch: \(snapped.tooltipText)"
        )

        let aboveLast = try unwrap(
            ThermalCurveHoverLogic.sample(atTemperatureC: 95.0, curve: customAutoStop, metrics: metrics, minRPM: minRPM, maxRPM: maxRPM),
            "curve-hover: missing above-last sample"
        )
        try assertTrue(
            abs(aboveLast.speedPercent - 80.0) < 0.01 && aboveLast.targetRPM == FanCurvePoint.rpm(forPercent: 80.0, minRPM: minRPM, maxRPM: maxRPM),
            "curve-hover: above-last flat clamp mismatch: \(aboveLast)"
        )
        try assertTrue(
            ThermalCurveHoverLogic.sample(at: CGPoint(x: metrics.plotRect.maxX, y: metrics.plotRect.maxY), curve: .balancedDefault, metrics: metrics, minRPM: minRPM, maxRPM: maxRPM)?.temperatureC == 100.0
                && ThermalCurveHoverLogic.sample(at: CGPoint(x: 10, y: 100), curve: .balancedDefault, metrics: metrics, minRPM: minRPM, maxRPM: maxRPM) == nil
                && ThermalCurveHoverLogic.sample(at: CGPoint(x: 200, y: 205), curve: .balancedDefault, metrics: metrics, minRPM: minRPM, maxRPM: maxRPM) == nil,
            "curve-hover: inclusive maxX/maxY edge must evaluate 100°C while pointers outside plotRect return nil"
        )

        let dragSample = try unwrap(
            ThermalCurveHoverLogic.activeSample(
                dragPoint: node1, hoverLocation: CGPoint(x: metrics.x(for: 80), y: metrics.plotRect.midY),
                curve: .balancedDefault, metrics: metrics, minRPM: minRPM, maxRPM: maxRPM
            ),
            "curve-hover: activeSample with dragPoint returned nil"
        )
        try assertTrue(
            dragSample.isDragging && dragSample.snappedPointID == node1.id && dragSample.temperatureC == node1.temperatureC,
            "curve-hover: active drag must supersede independent hover sample"
        )

        // 2. Edge clamping at 20°C, 100°C, minRPM, maxRPM, and mid-plot flip.
        let pillSize = CGSize(width: 124, height: 22)
        for samplePt in [
            CGPoint(x: metrics.x(for: 20), y: metrics.y(for: 0)),
            CGPoint(x: metrics.x(for: 20), y: metrics.y(for: 100)),
            CGPoint(x: metrics.x(for: 100), y: metrics.y(for: 0)),
            CGPoint(x: metrics.x(for: 100), y: metrics.y(for: 100)),
            CGPoint(x: metrics.plotRect.midX - 1, y: metrics.plotRect.midY),
            CGPoint(x: metrics.plotRect.midX + 1, y: metrics.plotRect.midY),
        ] {
            let rect = ThermalCurveHoverLogic.computeTooltipPlacement(point: samplePt, in: metrics.plotRect, tooltipSize: pillSize).rect
            try assertTrue(
                rect.minX >= metrics.plotRect.minX + 3.9 && rect.maxX <= metrics.plotRect.maxX - 3.9
                    && rect.minY >= metrics.plotRect.minY + 3.9 && rect.maxY <= metrics.plotRect.maxY - 3.9,
                "curve-hover: tooltip \(rect) clipped plotRect \(metrics.plotRect) at \(samplePt)"
            )
            try assertTrue(
                !rect.intersects(CGRect(x: samplePt.x - 4.2, y: samplePt.y - 4.2, width: 8.4, height: 8.4)),
                "curve-hover: tooltip \(rect) obscured hovered dot at \(samplePt)"
            )
        }

        // 3. Hover state enter/exit cleanup.
        let hoverState = ThermalCurveHoverState()
        hoverState.updateHover(location: CGPoint(x: metrics.plotRect.midX, y: metrics.plotRect.midY), reduceMotion: true)
        try assertTrue(hoverState.hoverLocation != nil && hoverState.hoverSessionID == 1, "curve-hover: enter state mismatch")
        hoverState.clear(reduceMotion: true)
        try assertTrue(hoverState.hoverLocation == nil && !hoverState.isHoveringContinuously, "curve-hover: exit cleanup mismatch")

        // 4. Hosted SwiftUI rendering & containment across normal edges and localized auto-stop zone.
        let hostedChecks: [(curve: FanCurveSpec, lang: String, tempC: Double, expectedSubstring: String)] = [
            (.balancedDefault, "zh-Hans", 20.0, "20.0°C"),
            (.balancedDefault, "zh-Hans", 65.0, "65.0°C · 4,000 RPM"),
            (.balancedDefault, "zh-Hans", 100.0, "100.0°C"),
            (.silentDefault, "zh-Hans", 32.5, "32.5°C · 系统控制"),
            (.silentDefault, "en", 32.5, "32.5°C · System Control"),
        ]
        for check in hostedChecks {
            MacFanCurveL10n.overrideLanguage = check.lang
            let forcedPoint = CGPoint(x: metrics.x(for: check.tempC), y: metrics.plotRect.midY)
            let host = NSHostingView(
                rootView: ThermalCurveCanvasView(
                    curve: check.curve, minRPM: minRPM, maxRPM: maxRPM, selectedPointID: .constant(nil),
                    onChange: { _ in }, onCommit: { _ in }, forcedHoverLocation: forcedPoint
                )
                .frame(width: canvasSize.width, height: canvasSize.height)
                .environment(\.locale, Locale(identifier: check.lang))
            )
            let win = makeOffscreenWindow(contentView: host, size: NSSize(width: canvasSize.width, height: canvasSize.height))
            defer { win.orderOut(nil) }
            await settleLayout(host)

            let canvasRect = try viewRect(tagged: "curve.canvas", in: host)
            let tipRect = try viewRect(tagged: "curve.hoverTooltip", in: host)
            let tipText = try renderedTagText("curve.hoverTooltip", in: host)
            try assertTrue(
                tipRect.width > 0 && tipRect.height > 0 && canvasRect.insetBy(dx: -1, dy: -1).contains(tipRect),
                "curve-hover(\(check.lang)@\(check.tempC)): tooltip \(tipRect) escaped canvas \(canvasRect)"
            )
            try assertTrue(
                tipText.contains(check.expectedSubstring),
                "curve-hover(\(check.lang)@\(check.tempC)): expected '\(check.expectedSubstring)', got '\(tipText)'"
            )
        }

        // 5. Static performance invariants & v1.0.3 fallback version.
        let appDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let bannedCanvas = "Canv" + "as(", bannedNumeric = "contentTransition(" + ".numericText"
        for filename in ["ThermalCurveCanvasView.swift", "ThermalCurveHoverOverlay.swift"] {
            let source = try String(contentsOf: appDir.appendingPathComponent(filename), encoding: .utf8)
            try assertTrue(!source.contains(bannedCanvas) && !source.contains(bannedNumeric), "curve-hover: banned API in \(filename)")
        }
        try assertTrue(
            PreferencesGeneralView.formattedAppVersion(infoDictionary: [:]).contains("1.0.3"),
            "curve-hover: fallbackShortVersion must match 1.0.3"
        )
    }
}
