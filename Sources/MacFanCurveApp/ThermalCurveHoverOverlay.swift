import MacFanCurveCore
import Observation
import SwiftUI

/// Immutable evaluated sample on a `FanCurveSpec` used by both pointer hover and active node drag.
struct ThermalCurveHoverSample: Equatable {
    let temperatureC: Double
    let speedPercent: Double
    let targetRPM: Int
    let isAutoStop: Bool
    let snappedPointID: UUID?
    let plotPoint: CGPoint
    let isDragging: Bool

    var isSnappedToControlPoint: Bool {
        snappedPointID != nil || isDragging
    }

    /// Formats temperature cleanly (`46.5°C` while scrubbing, exact integer `55°C` when snapped to or dragging a node).
    var formattedTemperature: String {
        if isSnappedToControlPoint, abs(temperatureC - temperatureC.rounded()) < 0.05 {
            return "\(Int(temperatureC.rounded()))°C"
        }
        return MacFanCurveFormat.celsius(temperatureC, decimals: 1)
    }

    /// Localized floating readout text (`46.5°C · 2,845 RPM` or `32.5°C · 系统控制` / `System Control`).
    var tooltipText: String {
        let valueText = isAutoStop
            ? MacFanCurveL10n.string("fan.mode.auto")
            : MacFanCurveFormat.rpm(targetRPM)
        return "\(formattedTemperature) · \(valueText)"
    }
}

/// Resolved non-clipping floating tooltip geometry strictly inside the curve plot rectangle.
struct ThermalCurveHoverPlacement: Equatable {
    let origin: CGPoint
    let rect: CGRect
}

/// Pure, deterministic curve hover evaluation and edge-clamped tooltip layout math.
enum ThermalCurveHoverLogic {
    static let controlPointSnapRadius: CGFloat = 7.0
    static let edgePadding: CGFloat = 4.0
    static let crosshairGap: CGFloat = 12.0

    /// Evaluates a pointer location in canvas coordinates against the curve.
    /// Returns `nil` when outside `metrics.plotRect` and not within snap radius of a control point handle.
    static func sample(
        at location: CGPoint,
        curve: FanCurveSpec,
        metrics: ThermalCurveCanvasView.PlotMetrics,
        minRPM: Int,
        maxRPM: Int
    ) -> ThermalCurveHoverSample? {
        let activeCurve = curve.normalized()
        guard !activeCurve.points.isEmpty else { return nil }
        let plotRect = metrics.plotRect
        guard plotRect.width > 12, plotRect.height > 12 else { return nil }

        // Gently snap when hovering directly on a control point handle so exact configured coordinates show.
        var closestPoint: FanCurvePoint?
        var closestDistance = controlPointSnapRadius
        for point in activeCurve.points {
            let px = metrics.x(for: point.temperatureC)
            let py = metrics.y(for: point.speedPercent)
            let dist = hypot(location.x - px, location.y - py)
            if dist <= closestDistance {
                closestDistance = dist
                closestPoint = point
            }
        }
        if let snapped = closestPoint {
            return sampleForControlPoint(snapped, metrics: metrics, minRPM: minRPM, maxRPM: maxRPM, isDragging: false)
        }

        let isInsidePlotBounds = location.x >= plotRect.minX && location.x <= plotRect.maxX
            && location.y >= plotRect.minY && location.y <= plotRect.maxY
        guard isInsidePlotBounds else { return nil }

        let rawTemp = metrics.temperature(forX: location.x)
        let quantizedTemp = FanCurvePoint.clampTemperature((rawTemp * 10.0).rounded() / 10.0)
        return sample(
            atTemperatureC: quantizedTemp,
            curve: activeCurve,
            metrics: metrics,
            minRPM: minRPM,
            maxRPM: maxRPM
        )
    }

    /// Evaluates piecewise-linear fan curve speed and visual Y-coordinate at an exact temperature (`20...100°C`).
    static func sample(
        atTemperatureC temperatureC: Double,
        curve: FanCurveSpec,
        metrics: ThermalCurveCanvasView.PlotMetrics,
        minRPM: Int,
        maxRPM: Int
    ) -> ThermalCurveHoverSample? {
        let activeCurve = curve.normalized()
        guard let firstPoint = activeCurve.points.first else { return nil }
        let clampedTemp = FanCurvePoint.clampTemperature(temperatureC)
        let isAutoStop = activeCurve.allowAutoStopBelowMinTemp && clampedTemp < firstPoint.temperatureC
        let speedPercent = isAutoStop ? 0.0 : activeCurve.evaluateSpeedPercent(at: clampedTemp)
        let targetRPM = isAutoStop ? 0 : FanCurvePoint.rpm(forPercent: speedPercent, minRPM: minRPM, maxRPM: maxRPM)
        let plotPoint = CGPoint(
            x: metrics.x(for: clampedTemp),
            y: metrics.y(for: isAutoStop ? 0.0 : speedPercent)
        )
        return ThermalCurveHoverSample(
            temperatureC: clampedTemp,
            speedPercent: speedPercent,
            targetRPM: targetRPM,
            isAutoStop: isAutoStop,
            snappedPointID: nil,
            plotPoint: plotPoint,
            isDragging: false
        )
    }

    /// Builds a sample locked to an exact control point (for handle hover snapping or active drag).
    static func sampleForControlPoint(
        _ point: FanCurvePoint,
        metrics: ThermalCurveCanvasView.PlotMetrics,
        minRPM: Int,
        maxRPM: Int,
        isDragging: Bool
    ) -> ThermalCurveHoverSample {
        let targetRPM = FanCurvePoint.rpm(forPercent: point.speedPercent, minRPM: minRPM, maxRPM: maxRPM)
        let plotPoint = CGPoint(x: metrics.x(for: point.temperatureC), y: metrics.y(for: point.speedPercent))
        return ThermalCurveHoverSample(
            temperatureC: point.temperatureC,
            speedPercent: point.speedPercent,
            targetRPM: targetRPM,
            isAutoStop: false,
            snappedPointID: point.id,
            plotPoint: plotPoint,
            isDragging: isDragging
        )
    }

    /// Resolves the single active overlay sample (active drag always supersedes hover to guarantee zero duplicates).
    static func activeSample(
        dragPoint: FanCurvePoint?,
        hoverLocation: CGPoint?,
        curve: FanCurveSpec,
        metrics: ThermalCurveCanvasView.PlotMetrics,
        minRPM: Int,
        maxRPM: Int
    ) -> ThermalCurveHoverSample? {
        if let dragPoint {
            return sampleForControlPoint(dragPoint, metrics: metrics, minRPM: minRPM, maxRPM: maxRPM, isDragging: true)
        }
        guard let hoverLocation else { return nil }
        return sample(at: hoverLocation, curve: curve, metrics: metrics, minRPM: minRPM, maxRPM: maxRPM)
    }

    /// Computes a non-clipping, non-dot-obscuring tooltip rect strictly contained within `plotRect`.
    static func computeTooltipPlacement(
        point: CGPoint,
        in plotRect: CGRect,
        tooltipSize: CGSize
    ) -> ThermalCurveHoverPlacement {
        let pillW = max(1, tooltipSize.width)
        let pillH = max(1, tooltipSize.height)
        let minX = plotRect.minX + edgePadding
        let maxX = max(minX, plotRect.maxX - pillW - edgePadding)
        let minY = plotRect.minY + edgePadding
        let maxY = max(minY, plotRect.maxY - pillH - edgePadding)

        let leftCandidate = point.x - crosshairGap - pillW
        let rightCandidate = point.x + crosshairGap
        let fitsLeft = leftCandidate >= minX
        let fitsRight = rightCandidate <= maxX

        let placedBesideCrosshair: Bool
        let preferredX: CGFloat
        if point.x > plotRect.midX {
            if fitsLeft {
                preferredX = leftCandidate
                placedBesideCrosshair = true
            } else if fitsRight {
                preferredX = rightCandidate
                placedBesideCrosshair = true
            } else {
                preferredX = point.x - pillW * 0.5
                placedBesideCrosshair = false
            }
        } else {
            if fitsRight {
                preferredX = rightCandidate
                placedBesideCrosshair = true
            } else if fitsLeft {
                preferredX = leftCandidate
                placedBesideCrosshair = true
            } else {
                preferredX = point.x - pillW * 0.5
                placedBesideCrosshair = false
            }
        }

        let clampedX = min(max(minX, preferredX), maxX)
        let preferredY: CGFloat
        if placedBesideCrosshair {
            preferredY = point.y - pillH * 0.5
        } else {
            let aboveY = point.y - crosshairGap - pillH
            preferredY = aboveY >= minY ? aboveY : point.y + crosshairGap
        }
        let clampedY = min(max(minY, preferredY), maxY)
        let origin = CGPoint(x: clampedX, y: clampedY)
        return ThermalCurveHoverPlacement(origin: origin, rect: CGRect(origin: origin, size: CGSize(width: pillW, height: pillH)))
    }
}

/// Isolated high-frequency hover state so 60fps cursor tracking updates ONLY the lightweight crosshair/dot
/// and floating tooltip layers without ever invalidating `ThermalCurveCanvasView` or `CurvePlotLayersView`.
@MainActor
@Observable
final class ThermalCurveHoverState {
    var hoverLocation: CGPoint?
    var isHoveringContinuously = false
    var hoverSessionID = 0

    func updateHover(location: CGPoint?, reduceMotion: Bool) {
        guard let location else {
            clear(reduceMotion: reduceMotion)
            return
        }
        if hoverLocation == nil {
            hoverSessionID &+= 1
            isHoveringContinuously = false
            if reduceMotion {
                hoverLocation = location
            } else {
                withAnimation(.easeOut(duration: 0.12)) {
                    hoverLocation = location
                }
            }
        } else {
            isHoveringContinuously = true
            hoverLocation = location
        }
    }

    func clear(reduceMotion: Bool) {
        guard hoverLocation != nil || isHoveringContinuously else { return }
        isHoveringContinuously = false
        if reduceMotion {
            hoverLocation = nil
        } else {
            withAnimation(.easeOut(duration: 0.12)) {
                hoverLocation = nil
            }
        }
    }

    func clearImmediately() {
        isHoveringContinuously = false
        hoverLocation = nil
    }

    func restoreAfterDrag(location: CGPoint?) {
        isHoveringContinuously = false
        hoverLocation = location
    }
}

/// Vertical guide hairline and highlighted curve dot rendered behind control-point handles.
struct ThermalCurveHoverGuideLayer: View {
    let curve: FanCurveSpec
    let metrics: ThermalCurveCanvasView.PlotMetrics
    let minRPM: Int
    let maxRPM: Int
    let isDark: Bool
    let activeDragPoint: FanCurvePoint?
    let forcedHoverLocation: CGPoint?
    let hoverState: ThermalCurveHoverState

    private var dotBackdropColor: Color {
        isDark ? Color(red: 0.14, green: 0.15, blue: 0.17) : Color.white
    }

    var body: some View {
        let effectiveLocation = forcedHoverLocation ?? hoverState.hoverLocation
        let sample = ThermalCurveHoverLogic.activeSample(
            dragPoint: activeDragPoint,
            hoverLocation: effectiveLocation,
            curve: curve,
            metrics: metrics,
            minRPM: minRPM,
            maxRPM: maxRPM
        )

        ZStack(alignment: .topLeading) {
            if let sample {
                let px = sample.plotPoint.x
                let py = sample.plotPoint.y
                let plotRect = metrics.plotRect
                let crosshairColor = Color.primary.opacity(isDark ? 0.28 : 0.22)
                let dotColor: Color = sample.isAutoStop
                    ? (isDark ? Color.mint.opacity(0.85) : Color.green.opacity(0.80))
                    : Color.accentColor

                Path { p in
                    p.move(to: CGPoint(x: px, y: plotRect.minY))
                    p.addLine(to: CGPoint(x: px, y: plotRect.maxY))
                }
                .stroke(crosshairColor, lineWidth: 0.75)

                if !sample.isSnappedToControlPoint {
                    Path(ellipseIn: CGRect(x: px - 4.2, y: py - 4.2, width: 8.4, height: 8.4))
                        .fill(dotBackdropColor)
                    Path(ellipseIn: CGRect(x: px - 2.6, y: py - 2.6, width: 5.2, height: 5.2))
                        .fill(dotColor)
                }
            }
        }
        .frame(width: metrics.canvasSize.width, height: metrics.canvasSize.height, alignment: .topLeading)
        .animation(nil, value: sample?.plotPoint)
        .allowsHitTesting(false)
    }
}

/// Floating semi-transparent hover/drag tooltip matching `ThermalHistoryLineChart`'s exact visual chrome.
struct ThermalCurveHoverTooltipLayer: View {
    let curve: FanCurveSpec
    let metrics: ThermalCurveCanvasView.PlotMetrics
    let minRPM: Int
    let maxRPM: Int
    let isDark: Bool
    let activeDragPoint: FanCurvePoint?
    let forcedHoverLocation: CGPoint?
    let hoverState: ThermalCurveHoverState

    @State private var tooltipSize = CGSize(width: 118, height: 22)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        let effectiveLocation = forcedHoverLocation ?? hoverState.hoverLocation
        let sample = ThermalCurveHoverLogic.activeSample(
            dragPoint: activeDragPoint,
            hoverLocation: effectiveLocation,
            curve: curve,
            metrics: metrics,
            minRPM: minRPM,
            maxRPM: maxRPM
        )

        ZStack(alignment: .topLeading) {
            if let sample {
                let placement = ThermalCurveHoverLogic.computeTooltipPlacement(
                    point: sample.plotPoint,
                    in: metrics.plotRect,
                    tooltipSize: tooltipSize
                )
                let shouldSpring = !reduceMotion
                    && !sample.isDragging
                    && forcedHoverLocation == nil
                    && hoverState.isHoveringContinuously
                let offsetAnimation: Animation? = shouldSpring
                    ? .interactiveSpring(response: 0.18, dampingFraction: 0.86)
                    : nil

                hoverTooltipCard(text: sample.tooltipText)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { measured in
                        if abs(measured.width - tooltipSize.width) > 0.5 || abs(measured.height - tooltipSize.height) > 0.5 {
                            tooltipSize = measured
                        }
                    }
                    .layoutTag(sample.isDragging ? "curve.dragReadout" : "curve.hoverTooltip", value: sample.tooltipText)
                    .offset(x: placement.origin.x, y: placement.origin.y)
                    .animation(offsetAnimation, value: placement.origin)
                    .id(hoverState.hoverSessionID)
                    .transition(.opacity)
            }
        }
        .frame(width: metrics.canvasSize.width, height: metrics.canvasSize.height, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    private func hoverTooltipCard(text: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let fillGradient = LinearGradient(
            colors: isDark
                ? [Color(red: 0.19, green: 0.20, blue: 0.23).opacity(0.72), Color(red: 0.14, green: 0.15, blue: 0.18).opacity(0.64)]
                : [Color.white.opacity(0.72), Color.white.opacity(0.62)],
            startPoint: .top,
            endPoint: .bottom
        )
        let borderColor: Color = isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.11)
        let shadowColor: Color = Color.black.opacity(isDark ? 0.34 : 0.09)

        return Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.primary)
            .monospacedDigit()
            .contentTransition(.identity)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(
                shape
                    .fill(fillGradient)
                    .shadow(color: shadowColor, radius: 3.5, x: 0, y: 1.5)
            )
            .overlay(shape.strokeBorder(borderColor, lineWidth: 0.5))
    }
}
