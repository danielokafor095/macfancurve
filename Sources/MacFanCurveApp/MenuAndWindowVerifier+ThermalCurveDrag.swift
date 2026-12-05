import AppKit
import MacFanCurveCore
import Observation
import SwiftUI

extension MenuAndWindowVerifier {
    // MARK: - Thermal Curve Node Hit-Testing, Handle Geometry & Headless Pointer-Drag Verification

    static func verifyThermalCurveNodeDragAndHitTesting() async throws {
        try verifyHitTestPointIndexMath()
        try verifyCanvasDragStaticInvariants()
        try await verifyStandaloneCanvasHandleGeometryAndDrags()
        try await verifyCustomDetailEndToEndCurveDragAndUndo()
        try assertHeadless("thermal-curve-drag")
        print("PASS [thermal-curve-drag]: 28x28 handle geometry, nearest-node hit-testing, independent node 0..3 drags, empty-space no-op & PresetCustomDetailView undo/redo verified")
    }

    private static func verifyHitTestPointIndexMath() throws {
        let canvasSize = CGSize(width: 496, height: ThermalCurveCanvasView.canvasHeight)
        let metrics = ThermalCurveCanvasView.PlotMetrics(size: canvasSize)
        let balanced = FanCurveSpec.balancedDefault

        for (idx, pt) in balanced.points.enumerated() {
            let center = CGPoint(x: metrics.x(for: pt.temperatureC), y: metrics.y(for: pt.speedPercent))
            let hitCenter = ThermalCurveCanvasView.hitTestPointIndex(at: center, in: balanced, metrics: metrics)
            let hitEdge = ThermalCurveCanvasView.hitTestPointIndex(at: CGPoint(x: center.x + 12, y: center.y), in: balanced, metrics: metrics)
            let missOutside = ThermalCurveCanvasView.hitTestPointIndex(at: CGPoint(x: center.x, y: center.y + 18), in: balanced, metrics: metrics)
            try assertTrue(hitCenter == idx, "curve-hit: expected center hit \(idx), got \(String(describing: hitCenter))")
            try assertTrue(hitEdge == idx, "curve-hit: expected edge hit \(idx), got \(String(describing: hitEdge))")
            try assertTrue(missOutside == nil, "curve-hit: expected miss outside radius for \(idx), got \(String(describing: missOutside))")
        }

        let emptyHit = ThermalCurveCanvasView.hitTestPointIndex(
            at: CGPoint(x: metrics.x(for: 25), y: metrics.y(for: 80)),
            in: balanced,
            metrics: metrics
        )
        try assertTrue(emptyHit == nil, "curve-hit: empty plot space must return nil, got \(String(describing: emptyHit))")

        // Closely spaced 2°C-adjacent nodes (~11pt apart, overlapping 14pt hit circles) must pick nearest + preferred tie-break.
        let p0 = FanCurvePoint(temperatureC: 35, speedPercent: 0)
        let p1 = FanCurvePoint(temperatureC: 55, speedPercent: 30)
        let p2 = FanCurvePoint(temperatureC: 57, speedPercent: 32)
        let p3 = FanCurvePoint(temperatureC: 88, speedPercent: 100)
        let tightCurve = FanCurveSpec(points: [p0, p1, p2, p3])
        let c1 = CGPoint(x: metrics.x(for: p1.temperatureC), y: metrics.y(for: p1.speedPercent))
        let c2 = CGPoint(x: metrics.x(for: p2.temperatureC), y: metrics.y(for: p2.speedPercent))
        let mid = CGPoint(x: (c1.x + c2.x) * 0.5, y: (c1.y + c2.y) * 0.5)

        try assertTrue(
            ThermalCurveCanvasView.hitTestPointIndex(at: c1, in: tightCurve, metrics: metrics) == 1
                && ThermalCurveCanvasView.hitTestPointIndex(at: c2, in: tightCurve, metrics: metrics) == 2,
            "curve-hit: 2°C-adjacent nodes must hit their own center without later-node eclipse"
        )
        try assertTrue(
            ThermalCurveCanvasView.hitTestPointIndex(at: mid, in: tightCurve, metrics: metrics, preferredPointID: p1.id) == 1
                && ThermalCurveCanvasView.hitTestPointIndex(at: mid, in: tightCurve, metrics: metrics, preferredPointID: p2.id) == 2,
            "curve-hit: midpoint tie-break must respect preferredPointID"
        )
    }

    private static func verifyCanvasDragStaticInvariants() throws {
        let canvasFile = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("ThermalCurveCanvasView.swift")
        let source = try String(contentsOf: canvasFile, encoding: .utf8)
        guard let handleRange = source.range(of: "private func pointHandle("),
              let dragHandlerRange = source.range(of: "private func handleCanvasHover(")
        else {
            throw verificationError("curve-drag-static: expected pointHandle and handleCanvasHover in ThermalCurveCanvasView.swift")
        }
        let handleBody = String(source[handleRange.lowerBound..<dragHandlerRange.lowerBound])
        try assertTrue(
            !handleBody.contains(".position(") && !handleBody.contains(".gesture(") && !handleBody.contains(".onHover"),
            "curve-drag-static: pointHandle must position via .offset without post-.position .gesture/.onHover"
        )
    }

    private static func verifyStandaloneCanvasHandleGeometryAndDrags() async throws {
        let canvasSize = CGSize(width: 496, height: ThermalCurveCanvasView.canvasHeight)
        let metrics = ThermalCurveCanvasView.PlotMetrics(size: canvasSize)
        let state = ThermalCurveDragHarnessState(curve: .balancedDefault)

        let host = NSHostingView(
            rootView: ThermalCurveDragHarnessView(state: state)
                .frame(width: canvasSize.width, height: canvasSize.height)
        )
        let win = makeBorderlessOffscreenWindow(contentView: host, size: canvasSize)
        defer { win.orderOut(nil) }
        await settleLayout(host)

        let canvasView = try unwrap(findView(tagged: "curve.canvas", in: host), "curve-drag: missing curve.canvas")
        let canvasInWin = canvasView.convert(canvasView.bounds, to: nil)

        // (a) Verify exact 28x28 handle geometry, centered on each node, and pairwise disjoint.
        var handleRects: [NSRect] = []
        for (idx, pt) in state.curve.points.enumerated() {
            let ptView = try unwrap(findView(tagged: "curve.point.\(idx)", in: host), "curve-drag: missing curve.point.\(idx)")
            let rectInWin = ptView.convert(ptView.bounds, to: nil)
            let expectedWinCenter = canvasPointInWindow(
                CGPoint(x: metrics.x(for: pt.temperatureC), y: metrics.y(for: pt.speedPercent)),
                canvasInWin: canvasInWin
            )
            try assertTrue(
                abs(rectInWin.width - ThermalCurveCanvasView.handleSize) <= 1.0
                    && abs(rectInWin.height - ThermalCurveCanvasView.handleSize) <= 1.0,
                "curve-drag: handle #\(idx) expanded beyond 28x28: \(rectInWin)"
            )
            try assertTrue(
                abs(rectInWin.midX - expectedWinCenter.x) <= 1.5 && abs(rectInWin.midY - expectedWinCenter.y) <= 1.5,
                "curve-drag: handle #\(idx) misaligned (rect=\(rectInWin), expectedCenter=\(expectedWinCenter))"
            )
            handleRects.append(rectInWin)
        }
        for i in 0..<handleRects.count {
            for j in (i + 1)..<handleRects.count {
                try assertTrue(
                    !handleRects[i].intersects(handleRects[j]),
                    "curve-drag: handles #\(i) and #\(j) unexpectedly overlapped on balancedDefault"
                )
            }
        }

        // (b) Click-select (< 2pt) on nodes 0, 1, 2, 3 selects exact node without calling onChange/onCommit.
        let initialCurve = state.curve
        for (idx, pt) in initialCurve.points.enumerated() {
            let pos = CGPoint(x: metrics.x(for: pt.temperatureC), y: metrics.y(for: pt.speedPercent))
            await dispatchCanvasPointerGesture(in: win, canvasInWin: canvasInWin, from: pos, to: pos, host: host, move: false)
            try assertTrue(
                state.selectedPointID == pt.id && state.changeCount == 0 && state.commitCount == 0 && state.curve == initialCurve,
                "curve-drag: click-select node #\(idx) failed (selected=\(String(describing: state.selectedPointID)), changes=\(state.changeCount), commits=\(state.commitCount))"
            )
        }

        // (c) Independent drag of nodes 0, 1, 2, 3 mutates ONLY that node and leaves all others untouched.
        let dragCases: [(index: Int, targetTemp: Double, targetSpeed: Double)] = [
            (0, 40, 10),
            (1, 60, 42),
            (2, 72, 64),
            (3, 93, 92),
        ]
        for dragCase in dragCases {
            let before = state.curve
            state.resetCounts()
            let pt = before.points[dragCase.index]
            let start = CGPoint(x: metrics.x(for: pt.temperatureC), y: metrics.y(for: pt.speedPercent))
            let end = CGPoint(x: metrics.x(for: dragCase.targetTemp), y: metrics.y(for: dragCase.targetSpeed))
            await dispatchCanvasPointerGesture(in: win, canvasInWin: canvasInWin, from: start, to: end, host: host)

            let after = state.curve
            try assertTrue(
                state.selectedPointID == pt.id && state.changeCount >= 1 && state.commitCount == 1,
                "curve-drag: node #\(dragCase.index) drag counts/selection mismatch (changes=\(state.changeCount), commits=\(state.commitCount))"
            )
            try assertTrue(
                abs(after.points[dragCase.index].temperatureC - dragCase.targetTemp) <= 1.0
                    && abs(after.points[dragCase.index].speedPercent - dragCase.targetSpeed) <= 1.0,
                "curve-drag: node #\(dragCase.index) did not reach target (\(dragCase.targetTemp)°C, \(dragCase.targetSpeed)%), got \(after.points[dragCase.index])"
            )
            for other in after.points.indices where other != dragCase.index {
                try assertTrue(
                    after.points[other] == before.points[other],
                    "curve-drag: dragging node #\(dragCase.index) unexpectedly mutated node #\(other) (\(before.points[other]) -> \(after.points[other]))"
                )
            }
        }

        // (d) Monotonic clamping during live drag: dragging node 1 past node 2 must clamp strictly below node 2.
        let beforeClamp = state.curve
        state.resetCounts()
        let n1 = beforeClamp.points[1]
        await dispatchCanvasPointerGesture(
            in: win,
            canvasInWin: canvasInWin,
            from: CGPoint(x: metrics.x(for: n1.temperatureC), y: metrics.y(for: n1.speedPercent)),
            to: CGPoint(x: metrics.x(for: 90), y: metrics.y(for: 98)),
            host: host
        )
        let afterClamp = state.curve
        try assertTrue(
            afterClamp.points[1].temperatureC <= afterClamp.points[2].temperatureC - FanCurveSpec.minimumTemperatureGapC
                && afterClamp.points[1].speedPercent <= afterClamp.points[2].speedPercent
                && afterClamp.points[2] == beforeClamp.points[2]
                && afterClamp.points[3] == beforeClamp.points[3],
            "curve-drag: monotonic clamping failed during live drag (\(afterClamp.points))"
        )

        // (e) Empty-canvas drag sweeping across node 3 must fire neither onChange nor onCommit.
        let beforeEmpty = state.curve
        state.resetCounts()
        let lastPt = beforeEmpty.points[3]
        await dispatchCanvasPointerGesture(
            in: win,
            canvasInWin: canvasInWin,
            from: CGPoint(x: metrics.x(for: 25), y: metrics.y(for: 80)),
            to: CGPoint(x: metrics.x(for: lastPt.temperatureC), y: metrics.y(for: lastPt.speedPercent)),
            host: host
        )
        try assertTrue(
            state.changeCount == 0 && state.commitCount == 0 && state.curve == beforeEmpty,
            "curve-drag: empty-canvas drag unexpectedly mutated curve (changes=\(state.changeCount), commits=\(state.commitCount))"
        )
        try assertHeadless("standalone-curve-drag")
    }

    private static func verifyCustomDetailEndToEndCurveDragAndUndo() async throws {
        let vm = await makeViewModel(scenario: .normal, extraPresets: 0)
        let balanced = try unwrap(vm.preset(for: FanPreset.balancedSeedPresetID), "curve-e2e: missing balanced preset")
        let originalCurve = try unwrap(balanced.mode.curveSpec?.normalized(), "curve-e2e: missing balanced curve")
        vm.selectedDestination = .preset(balanced.id)

        let editorSize = NSSize(width: 560, height: 880)
        let host = NSHostingView(
            rootView: PresetCustomDetailView(viewModel: vm, preset: balanced)
                .frame(width: editorSize.width, height: editorSize.height)
        )
        let win = makeBorderlessOffscreenWindow(contentView: host, size: editorSize)
        defer { win.orderOut(nil) }
        await settleLayout(host)

        let canvasView = try unwrap(findView(tagged: "curve.canvas", in: host), "curve-e2e: missing curve.canvas")
        let canvasInWin = canvasView.convert(canvasView.bounds, to: nil)
        let metrics = ThermalCurveCanvasView.PlotMetrics(size: canvasInWin.size)

        // Drag node 0 inside ScrollView-wrapped PresetCustomDetailView.
        let pt0View = try unwrap(findView(tagged: "curve.point.0", in: host), "curve-e2e: missing curve.point.0")
        let pt0Rect = pt0View.convert(pt0View.bounds, to: nil)
        try assertTrue(
            abs(pt0Rect.width - ThermalCurveCanvasView.handleSize) <= 1.0
                && abs(pt0Rect.height - ThermalCurveCanvasView.handleSize) <= 1.0,
            "curve-e2e: curve.point.0 inside PresetCustomDetailView must be 28x28 (got \(pt0Rect))"
        )
        let start0 = CGPoint(x: metrics.x(for: originalCurve.points[0].temperatureC), y: metrics.y(for: originalCurve.points[0].speedPercent))
        let end0 = CGPoint(x: metrics.x(for: 41), y: metrics.y(for: 12))
        await dispatchCanvasPointerGesture(in: win, canvasInWin: canvasInWin, from: start0, to: end0, host: host)

        let afterDrag0 = vm.draftForCustomPreset(balanced).curveSpec.normalized()
        try assertTrue(
            vm.hasUnsavedDraftChanges
                && vm.preset(for: balanced.id)?.mode == .curve(originalCurve)
                && abs(afterDrag0.points[0].temperatureC - 41) <= 1.0
                && abs(afterDrag0.points[0].speedPercent - 12) <= 1.0
                && afterDrag0.points[3] == originalCurve.points[3],
            "curve-e2e: node 0 drag did not update draft cleanly without touching node 3 or disk (got \(afterDrag0.points))"
        )

        // Drag node 1 as a second distinct undoable operation.
        let start1 = CGPoint(x: metrics.x(for: afterDrag0.points[1].temperatureC), y: metrics.y(for: afterDrag0.points[1].speedPercent))
        let end1 = CGPoint(x: metrics.x(for: 61), y: metrics.y(for: 44))
        await dispatchCanvasPointerGesture(in: win, canvasInWin: canvasInWin, from: start1, to: end1, host: host)

        let afterDrag1 = vm.draftForCustomPreset(balanced).curveSpec.normalized()
        try assertTrue(
            abs(afterDrag1.points[1].temperatureC - 61) <= 1.0
                && abs(afterDrag1.points[1].speedPercent - 44) <= 1.0
                && afterDrag1.points[0] == afterDrag0.points[0]
                && afterDrag1.points[3] == originalCurve.points[3],
            "curve-e2e: node 1 drag did not update draft independently (got \(afterDrag1.points))"
        )

        // Single undo reverts node 1 drag atomically; second undo reverts node 0 drag & clears dirty state; redo restores node 0.
        try assertTrue(vm.performSelectedPresetUndo(), "curve-e2e: first undo failed")
        try assertTrue(
            vm.draftForCustomPreset(balanced).curveSpec.normalized() == afterDrag0 && vm.hasUnsavedDraftChanges,
            "curve-e2e: first undo must restore post-node-0 draft"
        )
        try assertTrue(vm.performSelectedPresetUndo(), "curve-e2e: second undo failed")
        try assertTrue(
            vm.draftForCustomPreset(balanced).curveSpec.normalized() == originalCurve && !vm.hasUnsavedDraftChanges,
            "curve-e2e: second undo must restore original curve and clear dirty state"
        )
        try assertTrue(vm.performSelectedPresetRedo(), "curve-e2e: redo failed")
        try assertTrue(
            vm.draftForCustomPreset(balanced).curveSpec.normalized() == afterDrag0 && vm.hasUnsavedDraftChanges,
            "curve-e2e: redo must restore node 0 drag"
        )
        try assertHeadless("e2e-curve-drag-undo")
    }

    // MARK: - Headless Offscreen Borderless Window & Synthetic NSEvent Helpers

    private static func makeBorderlessOffscreenWindow(contentView: NSView, size: NSSize) -> NSWindow {
        contentView.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = contentView
        presentHeadlessWindow(window)
        return window
    }

    private static func canvasPointInWindow(_ point: CGPoint, canvasInWin: NSRect) -> NSPoint {
        NSPoint(x: canvasInWin.minX + point.x, y: canvasInWin.maxY - point.y)
    }

    private static func dispatchCanvasPointerGesture(
        in window: NSWindow,
        canvasInWin: NSRect,
        from start: CGPoint,
        to end: CGPoint,
        host: NSView,
        move: Bool = true
    ) async {
        let p0 = canvasPointInWindow(start, canvasInWin: canvasInWin)
        let pMid = canvasPointInWindow(CGPoint(x: (start.x + end.x) * 0.5, y: (start.y + end.y) * 0.5), canvasInWin: canvasInWin)
        let p1 = canvasPointInWindow(end, canvasInWin: canvasInWin)
        let ts = ProcessInfo.processInfo.systemUptime
        let wn = window.windowNumber

        if let down = NSEvent.mouseEvent(with: .leftMouseDown, location: p0, modifierFlags: [], timestamp: ts, windowNumber: wn, context: nil, eventNumber: 1, clickCount: 1, pressure: 1) {
            window.sendEvent(down)
        }
        if move {
            if let drag1 = NSEvent.mouseEvent(with: .leftMouseDragged, location: pMid, modifierFlags: [], timestamp: ts + 0.01, windowNumber: wn, context: nil, eventNumber: 2, clickCount: 1, pressure: 1) {
                window.sendEvent(drag1)
            }
            if let drag2 = NSEvent.mouseEvent(with: .leftMouseDragged, location: p1, modifierFlags: [], timestamp: ts + 0.02, windowNumber: wn, context: nil, eventNumber: 3, clickCount: 1, pressure: 1) {
                window.sendEvent(drag2)
            }
        }
        if let up = NSEvent.mouseEvent(with: .leftMouseUp, location: move ? p1 : p0, modifierFlags: [], timestamp: ts + 0.03, windowNumber: wn, context: nil, eventNumber: 4, clickCount: 1, pressure: 0) {
            window.sendEvent(up)
        }
        try? await Task.sleep(for: .milliseconds(35))
        host.layoutSubtreeIfNeeded()
    }
}

@MainActor
@Observable
private final class ThermalCurveDragHarnessState {
    var curve: FanCurveSpec
    var selectedPointID: UUID?
    var changeCount = 0
    var commitCount = 0

    init(curve: FanCurveSpec) {
        self.curve = curve.normalized()
    }

    func resetCounts() {
        changeCount = 0
        commitCount = 0
    }
}

private struct ThermalCurveDragHarnessView: View {
    @Bindable var state: ThermalCurveDragHarnessState

    var body: some View {
        ThermalCurveCanvasView(
            curve: state.curve,
            minRPM: 1800,
            maxRPM: 6200,
            selectedPointID: $state.selectedPointID,
            onChange: { updated in
                state.curve = updated
                state.changeCount += 1
            },
            onCommit: { updated in
                state.curve = updated
                state.commitCount += 1
            }
        )
    }
}
