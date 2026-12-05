import MacFanCurveCore
import SwiftUI

/// Interactive BIOS-style multi-point PWM fan curve canvas (`20°C–100°C` × `minRPM–maxRPM`).
/// Renders Light/Dark adaptive recessed instrument chrome, soft vertical gradient fill,
/// optional cool auto-stop zone, draggable control point handles, and isolated hover/drag floating tooltip.
struct ThermalCurveCanvasView: View {
    static let canvasHeight: CGFloat = 210
    static let handleSize: CGFloat = 28
    static let handleHitRadius: CGFloat = 14
    static let dragActivationDistance: CGFloat = 2.0
    static let xAxisTicks: [Double] = [20, 40, 60, 80, 100]
    static let yAxisTicks: [Double] = [0, 25, 50, 75, 100]

    private enum DragSession: Equatable {
        case emptyCanvas, pressed(pointID: UUID), dragging(pointID: UUID)

        var pointID: UUID? {
            if case .pressed(let id) = self { return id }
            if case .dragging(let id) = self { return id }
            return nil
        }

        var draggingPointID: UUID? {
            if case .dragging(let id) = self { return id }
            return nil
        }
    }

    let curve: FanCurveSpec
    let minRPM: Int
    let maxRPM: Int
    @Binding var selectedPointID: UUID?
    let onChange: (FanCurveSpec) -> Void
    let onCommit: (FanCurveSpec) -> Void
    var forcedHoverLocation: CGPoint? = nil

    @State private var dragSession: DragSession?
    @State private var hoveringPointID: UUID?
    @State private var hoverState = ThermalCurveHoverState()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isDark: Bool { colorScheme == .dark }
    private var normalizedCurve: FanCurveSpec { curve.normalized() }
    private var surfaceFill: Color { isDark ? Color.black.opacity(0.24) : Color(red: 0.953, green: 0.961, blue: 0.973) }
    private var surfaceBorder: Color { isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.075) }
    private var handleInnerRingColor: Color { isDark ? Color(red: 0.14, green: 0.15, blue: 0.17) : Color.white }

    var body: some View {
        let _ = locale
        let activeCurve = normalizedCurve
        let points = activeCurve.points

        GeometryReader { proxy in
            let metrics = PlotMetrics(size: proxy.size)
            let activeDragPoint = dragSession?.draggingPointID.flatMap { id in points.first(where: { $0.id == id }) }

            ZStack(alignment: .topLeading) {
                CurvePlotLayersView(curve: activeCurve, metrics: metrics, isDark: isDark)
                    .equatable()
                    .allowsHitTesting(false)
                yAxisLabels(metrics: metrics).allowsHitTesting(false)
                xAxisLabels(metrics: metrics).allowsHitTesting(false)

                if activeCurve.allowAutoStopBelowMinTemp, let firstPoint = points.first {
                    let zoneWidth = metrics.x(for: firstPoint.temperatureC) - metrics.plotRect.minX
                    if zoneWidth >= 56 {
                        autoStopZoneCaption
                            .frame(maxWidth: max(0, zoneWidth - 6))
                            .position(x: metrics.plotRect.minX + zoneWidth * 0.5, y: metrics.plotRect.minY + 13)
                            .allowsHitTesting(false)
                    }
                }

                ThermalCurveHoverGuideLayer(
                    curve: activeCurve, metrics: metrics, minRPM: minRPM, maxRPM: maxRPM,
                    isDark: isDark, activeDragPoint: activeDragPoint,
                    forcedHoverLocation: forcedHoverLocation, hoverState: hoverState
                )

                ForEach(Array(points.enumerated()), id: \.element.id) { index, point in
                    pointHandle(point: point, index: index, metrics: metrics)
                }

                ThermalCurveHoverTooltipLayer(
                    curve: activeCurve, metrics: metrics, minRPM: minRPM, maxRPM: maxRPM,
                    isDark: isDark, activeDragPoint: activeDragPoint,
                    forcedHoverLocation: forcedHoverLocation, hoverState: hoverState
                )
            }
            .frame(width: metrics.canvasSize.width, height: metrics.canvasSize.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .local) { phase in
                handleCanvasHover(phase, curve: activeCurve, metrics: metrics)
            }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { handleCanvasDragChanged($0, curve: activeCurve, metrics: metrics) }
                    .onEnded { handleCanvasDragEnded($0, curve: activeCurve, metrics: metrics) }
            )
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.canvasHeight)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(surfaceFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(surfaceBorder, lineWidth: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .layoutTag("curve.canvas")
        .accessibilityElement(children: .contain)
        .accessibilityLabel(MacFanCurveL10n.string("curve.canvas.a11y_label"))
        .onChange(of: points.map(\.id)) { _, ids in
            if let activeID = dragSession?.pointID, !ids.contains(activeID) { dragSession = nil }
            if let hoveredID = hoveringPointID, !ids.contains(hoveredID) { hoveringPointID = nil }
        }
        .onDisappear { dragSession = nil; hoveringPointID = nil }
    }

    // MARK: - Interactive Draggable Control Point Handle

    private func pointHandle(point: FanCurvePoint, index: Int, metrics: PlotMetrics) -> some View {
        let isDragging = dragSession?.draggingPointID == point.id
        let isSelected = selectedPointID == point.id || isDragging
        let isHovered = hoveringPointID == point.id
        let pos = CGPoint(x: metrics.x(for: point.temperatureC), y: metrics.y(for: point.speedPercent))
        let speedLabel = MacFanCurveFormat.curveRPM(point.speedPercent, minRPM: minRPM, maxRPM: maxRPM)

        return ZStack {
            if isSelected || isHovered {
                Circle()
                    .fill(Color.accentColor.opacity(isDragging ? 0.28 : (isSelected ? 0.20 : 0.14)))
                    .frame(width: isDragging ? 24 : 21, height: isDragging ? 24 : 21)
            }
            Circle()
                .fill(Color.accentColor)
                .frame(width: 13, height: 13)
                .overlay(Circle().strokeBorder(handleInnerRingColor, lineWidth: 2))
                .shadow(color: Color.black.opacity(isDark ? 0.40 : 0.18), radius: 2.5, x: 0, y: 1)
                .scaleEffect(isDragging ? 1.12 : 1.0)
        }
        .frame(width: Self.handleSize, height: Self.handleSize)
        .allowsHitTesting(false)
        .layoutTag("curve.point.\(index)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(MacFanCurveL10n.format("curve.canvas.point_a11y", index + 1, Int(point.temperatureC.rounded()), speedLabel))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { selectedPointID = point.id }
        .offset(x: pos.x - Self.handleSize * 0.5, y: pos.y - Self.handleSize * 0.5)
        .zIndex(isDragging ? 2 : (isSelected ? 1 : 0))
    }

    private func handleCanvasHover(_ phase: HoverPhase, curve: FanCurveSpec, metrics: PlotMetrics) {
        guard dragSession?.draggingPointID == nil else { return }
        switch phase {
        case .active(let location):
            let nextHoveredID = Self.hitTestPointIndex(at: location, in: curve, metrics: metrics, preferredPointID: selectedPointID)
                .map { curve.points[$0].id }
            if hoveringPointID != nextHoveredID { hoveringPointID = nextHoveredID }
            let activeSample = ThermalCurveHoverLogic.sample(at: location, curve: curve, metrics: metrics, minRPM: minRPM, maxRPM: maxRPM)
            hoverState.updateHover(location: activeSample != nil ? location : nil, reduceMotion: reduceMotion)
        case .ended:
            if hoveringPointID != nil { hoveringPointID = nil }
            hoverState.clear(reduceMotion: reduceMotion)
        }
    }

    private func handleCanvasDragChanged(_ value: DragGesture.Value, curve: FanCurveSpec, metrics: PlotMetrics) {
        let points = curve.points
        if dragSession == nil {
            guard let hitIndex = Self.hitTestPointIndex(at: value.startLocation, in: curve, metrics: metrics, preferredPointID: selectedPointID) else {
                dragSession = .emptyCanvas
                return
            }
            let hitID = points[hitIndex].id
            selectedPointID = hitID
            dragSession = .pressed(pointID: hitID)
        }
        switch dragSession {
        case .emptyCanvas, .none:
            return
        case .pressed(let pointID):
            guard hypot(value.translation.width, value.translation.height) >= Self.dragActivationDistance else { return }
            hoverState.clearImmediately()
            dragSession = .dragging(pointID: pointID)
            guard let index = points.firstIndex(where: { $0.id == pointID }) else { return }
            onChange(Self.updatedCurve(curve, draggingIndex: index, to: value.location, metrics: metrics))
        case .dragging(let pointID):
            guard let index = points.firstIndex(where: { $0.id == pointID }) else { return }
            onChange(Self.updatedCurve(curve, draggingIndex: index, to: value.location, metrics: metrics))
        }
    }

    private func handleCanvasDragEnded(_ value: DragGesture.Value, curve: FanCurveSpec, metrics: PlotMetrics) {
        let endedSession = dragSession
        dragSession = nil
        guard case .dragging(let pointID) = endedSession,
              let index = curve.points.firstIndex(where: { $0.id == pointID }) else { return }
        let updated = Self.updatedCurve(curve, draggingIndex: index, to: value.location, metrics: metrics)
        onCommit(updated)
        let nextHoveredID = Self.hitTestPointIndex(at: value.location, in: updated, metrics: metrics, preferredPointID: pointID)
            .map { updated.points[$0].id }
        if hoveringPointID != nextHoveredID { hoveringPointID = nextHoveredID }
        let releaseSample = ThermalCurveHoverLogic.sample(at: value.location, curve: updated, metrics: metrics, minRPM: minRPM, maxRPM: maxRPM)
        hoverState.restoreAfterDrag(location: releaseSample != nil ? value.location : nil)
    }

    // MARK: - Axis Labels & Overlays

    private func yAxisLabels(metrics: PlotMetrics) -> some View {
        ForEach(Self.yAxisTicks, id: \.self) { tick in
            let label = MacFanCurveFormat.compactRPMTick(FanCurvePoint.rpm(forPercent: tick, minRPM: minRPM, maxRPM: maxRPM))
            Text(label)
                .font(.system(size: 9.5)).foregroundStyle(.tertiary).monospacedDigit().lineLimit(1)
                .frame(width: PlotMetrics.leftInset - 8, alignment: .trailing)
                .position(x: (PlotMetrics.leftInset - 8) * 0.5 + 2, y: metrics.y(for: tick))
        }
    }

    private func xAxisLabels(metrics: PlotMetrics) -> some View {
        ForEach(Self.xAxisTicks, id: \.self) { tick in
            Text("\(Int(tick))°")
                .font(.system(size: 9.5)).foregroundStyle(.tertiary).monospacedDigit().lineLimit(1)
                .position(x: metrics.x(for: tick), y: metrics.plotRect.maxY + 12)
        }
    }

    private var autoStopZoneCaption: some View {
        let label = MacFanCurveL10n.string("curve.canvas.auto_stop_zone")
        return Text(label)
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(isDark ? Color.mint.opacity(0.85) : Color.green.opacity(0.88))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .truncationMode(.tail)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.mint.opacity(isDark ? 0.14 : 0.12)))
            .layoutTag("curve.autoStopZone", value: label)
    }

    // MARK: - Deterministic Hit-Testing, Drag Math & Tooltip Placement

    static func hitTestPointIndex(
        at location: CGPoint,
        in curve: FanCurveSpec,
        metrics: PlotMetrics,
        hitRadius: CGFloat = handleHitRadius,
        preferredPointID: UUID? = nil
    ) -> Int? {
        let points = curve.normalized().points
        var bestIndex: Int?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for (index, point) in points.enumerated() {
            let distance = hypot(location.x - metrics.x(for: point.temperatureC), location.y - metrics.y(for: point.speedPercent))
            guard distance <= hitRadius else { continue }
            if bestIndex == nil || distance < bestDistance - 0.5 {
                bestDistance = distance; bestIndex = index
            } else if abs(distance - bestDistance) <= 0.5 {
                let isPreferred = preferredPointID == point.id
                let bestIsPreferred = bestIndex.map { points[$0].id == preferredPointID } ?? false
                if isPreferred || (!bestIsPreferred && distance < bestDistance) {
                    bestDistance = distance; bestIndex = index
                }
            }
        }
        return bestIndex
    }

    static func updatedCurve(_ curve: FanCurveSpec, draggingIndex index: Int, to location: CGPoint, metrics: PlotMetrics) -> FanCurveSpec {
        var next = curve.normalized()
        guard next.points.indices.contains(index) else { return next }
        let minTemp = index > 0 ? next.points[index - 1].temperatureC + FanCurveSpec.minimumTemperatureGapC : FanCurvePoint.minTemperatureC
        let maxTemp = index < next.points.count - 1 ? next.points[index + 1].temperatureC - FanCurveSpec.minimumTemperatureGapC : FanCurvePoint.maxTemperatureC
        let minSpeed = index > 0 ? next.points[index - 1].speedPercent : FanCurvePoint.minSpeedPercent
        let maxSpeed = index < next.points.count - 1 ? next.points[index + 1].speedPercent : FanCurvePoint.maxSpeedPercent
        next.points[index].temperatureC = min(max(metrics.temperature(forX: location.x).rounded(), minTemp), maxTemp)
        next.points[index].speedPercent = min(max(metrics.speedPercent(forY: location.y).rounded(), minSpeed), maxSpeed)
        return next
    }

    static func tooltipOrigin(for point: CGPoint, in plotRect: CGRect, tooltipSize: CGSize) -> CGPoint {
        let pad: CGFloat = 4, gap: CGFloat = 14
        let minX = plotRect.minX + pad, maxX = max(minX, plotRect.maxX - tooltipSize.width - pad)
        let clampedX = min(max(point.x - tooltipSize.width * 0.5, minX), maxX)
        let minY = plotRect.minY + pad, maxY = max(minY, plotRect.maxY - tooltipSize.height - pad)
        let aboveY = point.y - gap - tooltipSize.height
        return CGPoint(x: clampedX, y: min(max(aboveY >= minY ? aboveY : point.y + gap, minY), maxY))
    }

    struct PlotMetrics: Equatable {
        static let leftInset: CGFloat = 42
        static let rightInset: CGFloat = 14
        static let topInset: CGFloat = 14
        static let bottomInset: CGFloat = 24

        let canvasSize: CGSize
        let plotRect: CGRect

        init(size: CGSize) {
            self.canvasSize = size
            self.plotRect = CGRect(
                x: Self.leftInset,
                y: Self.topInset,
                width: max(1, size.width - Self.leftInset - Self.rightInset),
                height: max(1, size.height - Self.topInset - Self.bottomInset)
            )
        }

        func x(for temperatureC: Double) -> CGFloat {
            let span = FanCurvePoint.maxTemperatureC - FanCurvePoint.minTemperatureC
            let ratio = (FanCurvePoint.clampTemperature(temperatureC) - FanCurvePoint.minTemperatureC) / span
            return plotRect.minX + CGFloat(ratio) * plotRect.width
        }

        func y(for speedPercent: Double) -> CGFloat {
            plotRect.maxY - CGFloat(FanCurvePoint.clampSpeedPercent(speedPercent) / 100.0) * plotRect.height
        }

        func temperature(forX xPos: CGFloat) -> Double {
            let ratio = Double((xPos - plotRect.minX) / max(1, plotRect.width))
            let span = FanCurvePoint.maxTemperatureC - FanCurvePoint.minTemperatureC
            return FanCurvePoint.clampTemperature(FanCurvePoint.minTemperatureC + ratio * span)
        }

        func speedPercent(forY yPos: CGFloat) -> Double {
            FanCurvePoint.clampSpeedPercent(Double((plotRect.maxY - yPos) / max(1, plotRect.height)) * 100.0)
        }
    }
}

// MARK: - Equatable Pure Vector Path Curve Plot (Zero Metal Canvas Scratch Pool)

private struct CurvePlotLayersView: View, Equatable {
    let curve: FanCurveSpec
    let metrics: ThermalCurveCanvasView.PlotMetrics
    let isDark: Bool

    var body: some View {
        let plotRect = metrics.plotRect
        if plotRect.width <= 12 || plotRect.height <= 12 {
            Color.clear
        } else {
            let accent = Color.accentColor
            let gridColor = Color.primary.opacity(isDark ? 0.08 : 0.065)
            let baselineColor = Color.primary.opacity(isDark ? 0.14 : 0.11)
            let autoStopFill = Color.mint.opacity(isDark ? 0.08 : 0.065)
            let autoStopLine = Color.mint.opacity(isDark ? 0.48 : 0.45)
            let fillTopOpacity: Double = isDark ? 0.24 : 0.18
            let canvasH = max(1, metrics.canvasSize.height)
            let gradientStart = UnitPoint(x: 0.5, y: plotRect.minY / canvasH)
            let gradientEnd = UnitPoint(x: 0.5, y: plotRect.maxY / canvasH)

            let paths = buildPaths(plotRect: plotRect)

            ZStack(alignment: .topLeading) {
                if let zoneRect = paths.autoStopZoneRect {
                    Path(zoneRect).fill(autoStopFill)
                    paths.autoStopBoundary.stroke(
                        autoStopLine,
                        style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [3.5, 3.5])
                    )
                }

                paths.hGrid.stroke(gridColor, lineWidth: 0.5)
                paths.baseline.stroke(baselineColor, lineWidth: 0.75)
                paths.vSolid.stroke(gridColor, lineWidth: 0.5)
                paths.vDashed.stroke(gridColor, style: StrokeStyle(lineWidth: 0.5, dash: [2.5, 3]))

                if !paths.coolTail.isEmpty {
                    paths.coolTail.stroke(
                        autoStopLine.opacity(0.85),
                        style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [4, 3])
                    )
                }

                if !paths.areaPath.isEmpty {
                    paths.areaPath.fill(
                        LinearGradient(
                            colors: [accent.opacity(fillTopOpacity), accent.opacity(0.0)],
                            startPoint: gradientStart,
                            endPoint: gradientEnd
                        )
                    )
                }

                if !paths.activeLine.isEmpty {
                    paths.activeLine.stroke(
                        accent,
                        style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
                    )
                }
            }
            .frame(width: metrics.canvasSize.width, height: metrics.canvasSize.height, alignment: .topLeading)
        }
    }

    private struct BuiltPaths {
        var autoStopZoneRect: CGRect?
        var autoStopBoundary = Path()
        var hGrid = Path()
        var baseline = Path()
        var vSolid = Path()
        var vDashed = Path()
        var coolTail = Path()
        var activeLine = Path()
        var areaPath = Path()
    }

    private func buildPaths(plotRect: CGRect) -> BuiltPaths {
        var result = BuiltPaths()

        if curve.allowAutoStopBelowMinTemp, let first = curve.points.first {
            let boundaryX = metrics.x(for: first.temperatureC)
            if boundaryX > plotRect.minX + 1 {
                result.autoStopZoneRect = CGRect(
                    x: plotRect.minX,
                    y: plotRect.minY,
                    width: boundaryX - plotRect.minX,
                    height: plotRect.height
                )
                result.autoStopBoundary.move(to: CGPoint(x: boundaryX, y: plotRect.minY))
                result.autoStopBoundary.addLine(to: CGPoint(x: boundaryX, y: plotRect.maxY))
            }
        }

        for yTick in ThermalCurveCanvasView.yAxisTicks {
            let y = metrics.y(for: yTick)
            if yTick == 0 {
                result.baseline.move(to: CGPoint(x: plotRect.minX, y: y))
                result.baseline.addLine(to: CGPoint(x: plotRect.maxX, y: y))
            } else {
                result.hGrid.move(to: CGPoint(x: plotRect.minX, y: y))
                result.hGrid.addLine(to: CGPoint(x: plotRect.maxX, y: y))
            }
        }
        for xTick in ThermalCurveCanvasView.xAxisTicks {
            let x = metrics.x(for: xTick)
            if xTick == 20 || xTick == 100 {
                result.vSolid.move(to: CGPoint(x: x, y: plotRect.minY))
                result.vSolid.addLine(to: CGPoint(x: x, y: plotRect.maxY))
            } else {
                result.vDashed.move(to: CGPoint(x: x, y: plotRect.minY))
                result.vDashed.addLine(to: CGPoint(x: x, y: plotRect.maxY))
            }
        }

        guard !curve.points.isEmpty, let last = curve.points.last else { return result }
        let nodeCGPoints = curve.points.map {
            CGPoint(x: metrics.x(for: $0.temperatureC), y: metrics.y(for: $0.speedPercent))
        }

        if curve.allowAutoStopBelowMinTemp {
            if nodeCGPoints[0].x > plotRect.minX + 0.5 {
                let zeroY = metrics.y(for: 0)
                result.coolTail.move(to: CGPoint(x: plotRect.minX, y: zeroY))
                result.coolTail.addLine(to: CGPoint(x: nodeCGPoints[0].x, y: zeroY))
            }
            result.activeLine.move(to: nodeCGPoints[0])
        } else {
            result.activeLine.move(to: CGPoint(x: plotRect.minX, y: nodeCGPoints[0].y))
            result.activeLine.addLine(to: nodeCGPoints[0])
        }
        for pt in nodeCGPoints.dropFirst() {
            result.activeLine.addLine(to: pt)
        }
        result.activeLine.addLine(to: CGPoint(x: plotRect.maxX, y: metrics.y(for: last.speedPercent)))

        result.areaPath = result.activeLine
        result.areaPath.addLine(to: CGPoint(x: plotRect.maxX, y: plotRect.maxY))
        result.areaPath.addLine(
            to: CGPoint(x: curve.allowAutoStopBelowMinTemp ? nodeCGPoints[0].x : plotRect.minX, y: plotRect.maxY)
        )
        result.areaPath.closeSubpath()
        return result
    }
}
