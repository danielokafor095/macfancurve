import MacFanCurveCore
import SwiftUI

private struct ThermalChartForcedHoverXKey: EnvironmentKey {
    static let defaultValue: [SensorCategory: CGFloat] = [:]
}

extension EnvironmentValues {
    var thermalChartForcedHoverX: [SensorCategory: CGFloat] {
        get { self[ThermalChartForcedHoverXKey.self] }
        set { self[ThermalChartForcedHoverXKey.self] = newValue }
    }
}

/// Deterministic 24-hour historical temperature line chart rendered with pure SwiftUI vector `Path` layers.
/// Separates heavy Fritsch-Carlson cubic spline `Path` geometry (memoized per 10s bucket / canvas size)
/// from the lightweight 2s live tip indicator dot and mouse-following hover crosshair/tooltip overlay.
struct ThermalHistoryLineChart: View {
    static let plotHeight: CGFloat = 60
    static let xAxisHeight: CGFloat = 14
    static let axisSpacing: CGFloat = 4
    static let totalHeight: CGFloat = plotHeight + axisSpacing + xAxisHeight // 78pt
    static let yAxisWidth: CGFloat = 34

    struct TooltipPlacement: Equatable {
        let origin: CGPoint
        let rect: CGRect
    }

    let points: [ThermalHistoryPoint]
    let currentCelsius: Double
    let category: SensorCategory
    let referenceDate: Date
    var forcedHoverX: CGFloat? = nil
    var bucketRevision: UInt64 = 0

    @State private var hoverX: CGFloat?
    @State private var isHoveringContinuously = false
    @State private var hoverSessionID = 0
    @State private var tooltipSize = CGSize(width: 92, height: 21.5)
    @State private var splineCache = ThermalHistorySplineCache()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.thermalChartForcedHoverX) private var environmentForcedHoverX

    private static let hoverTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private var activeForcedHoverX: CGFloat? {
        forcedHoverX ?? environmentForcedHoverX[category]
    }

    private var effectiveHoverX: CGFloat? {
        activeForcedHoverX ?? hoverX
    }

    private var thermalLevel: ThermalLevel {
        ThermalLevel.from(celsius: currentCelsius)
    }

    private var lineColor: Color {
        switch thermalLevel {
        case .hot: return .red
        case .warm: return .orange
        case .cool, .normal: return ThermalMonitorView.categoryTint(for: category)
        }
    }

    private var cardSurfaceColor: Color {
        colorScheme == .dark ? Color(red: 0.16, green: 0.16, blue: 0.17) : Color.white
    }

    var body: some View {
        let _ = locale
        let resolvedModel = splineCache.resolveModel(
            points: points,
            currentCelsius: currentCelsius,
            referenceDate: referenceDate,
            bucketRevision: bucketRevision
        )
        let model = resolvedModel.model
        let modelKey = resolvedModel.modelKey

        HStack(alignment: .top, spacing: 6) {
            GeometryReader { proxy in
                let width = max(1, proxy.size.width)
                let plotSize = CGSize(width: width, height: Self.plotHeight)
                let hovered = model.isColdStart ? nil : effectiveHoverX.flatMap { model.nearestPoint(to: $0, width: width) }

                VStack(alignment: .leading, spacing: Self.axisSpacing) {
                    ZStack(alignment: .topLeading) {
                        plotVectorLayers(
                            model: model,
                            modelKey: modelKey,
                            hoveredPoint: hovered,
                            size: plotSize
                        )
                        .frame(width: width, height: Self.plotHeight)
                        .clipped()
                        .animation(nil, value: effectiveHoverX)

                        if let hovered {
                            let px = model.xPosition(for: hovered.timestamp, width: width)
                            let py = model.yPosition(for: hovered.celsius, height: Self.plotHeight)
                            let placement = Self.computeTooltipPlacement(
                                pointX: px, pointY: py, plotWidth: width, plotHeight: Self.plotHeight, pillSize: tooltipSize
                            )
                            let offsetAnimation: Animation? = (!reduceMotion && isHoveringContinuously && activeForcedHoverX == nil)
                                ? .interactiveSpring(response: 0.18, dampingFraction: 0.86)
                                : nil

                            hoverTooltipCard(for: hovered)
                                .onGeometryChange(for: CGSize.self) { $0.size } action: { measured in
                                    if abs(measured.width - tooltipSize.width) > 0.5 || abs(measured.height - tooltipSize.height) > 0.5 {
                                        tooltipSize = measured
                                    }
                                }
                                .offset(x: placement.origin.x, y: placement.origin.y)
                                .animation(offsetAnimation, value: placement.origin)
                                .allowsHitTesting(false)
                                .layoutTag("thermal.chartTooltip.\(category.rawValue)")
                                .id(hoverSessionID)
                                .transition(.opacity)
                        }
                    }
                    .frame(width: width, height: Self.plotHeight)
                    .contentShape(Rectangle())
                    .onContinuousHover(coordinateSpace: .local) { phase in
                        switch phase {
                        case .active(let location):
                            if hoverX == nil {
                                hoverSessionID &+= 1
                                isHoveringContinuously = false
                                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { hoverX = location.x }
                            } else {
                                isHoveringContinuously = true
                                hoverX = location.x
                            }
                        case .ended:
                            isHoveringContinuously = false
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { hoverX = nil }
                        }
                    }

                    bottomAxisRow(model: model)
                        .frame(width: width, height: Self.xAxisHeight)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: Self.totalHeight)

            trailingYAxis(model: model)
                .frame(width: Self.yAxisWidth, height: Self.plotHeight, alignment: .trailing)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Self.totalHeight)
        .layoutTag("thermal.chart.\(category.rawValue)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary(for: model))
    }

    // MARK: - Floating Semi-Transparent Rounded-Rectangle Hover Tooltip

    private func hoverTooltipCard(for point: ThermalHistoryPoint) -> some View {
        let isDark = colorScheme == .dark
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

        return Text("\(Self.hoverTimeFormatter.string(from: point.timestamp)) · \(MacFanCurveFormat.celsius(point.celsius, decimals: 1))")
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

    /// Computes a non-clipping, non-dot-obscuring tooltip origin inside the chart plot area.
    static func computeTooltipPlacement(
        pointX: CGFloat,
        pointY: CGFloat,
        plotWidth: CGFloat,
        plotHeight: CGFloat,
        pillSize: CGSize
    ) -> TooltipPlacement {
        let edgePadding: CGFloat = 4
        let crosshairGap: CGFloat = 8
        let pillW = max(1, pillSize.width)
        let pillH = max(1, pillSize.height)
        let maxX = max(edgePadding, plotWidth - pillW - edgePadding)
        let maxY = max(edgePadding, plotHeight - pillH - edgePadding)

        let leftCandidate = pointX - crosshairGap - pillW
        let rightCandidate = pointX + crosshairGap
        let preferredX: CGFloat = if pointX > plotWidth * 0.5 {
            leftCandidate >= edgePadding ? leftCandidate : (rightCandidate + pillW <= plotWidth - edgePadding ? rightCandidate : pointX - pillW * 0.5)
        } else {
            rightCandidate + pillW <= plotWidth - edgePadding ? rightCandidate : (leftCandidate >= edgePadding ? leftCandidate : pointX - pillW * 0.5)
        }
        let clampedX = min(max(edgePadding, preferredX), maxX)
        let preferredY: CGFloat = pointY >= plotHeight * 0.5 ? edgePadding : maxY
        let clampedY = min(max(edgePadding, preferredY), maxY)
        let origin = CGPoint(x: clampedX, y: clampedY)
        return TooltipPlacement(origin: origin, rect: CGRect(origin: origin, size: CGSize(width: pillW, height: pillH)))
    }

    // MARK: - Memoized Spline Layer + Lightweight Live Tip / Crosshair Overlay

    @ViewBuilder
    private func plotVectorLayers(
        model: ThermalHistoryChartModel,
        modelKey: ThermalHistorySplineModelKey,
        hoveredPoint: ThermalHistoryPoint?,
        size: CGSize
    ) -> some View {
        if size.width <= 4 || size.height <= 4 {
            Color.clear
        } else {
            let strokeColor = lineColor
            let isDark = colorScheme == .dark
            let crosshairColor = Color.primary.opacity(isDark ? 0.28 : 0.22)
            let topY = ThermalHistoryChartModel.topInset
            let bottomY = size.height - ThermalHistoryChartModel.bottomInset

            ZStack(alignment: .topLeading) {
                if model.isColdStart {
                    let guideColor = Color.primary.opacity(isDark ? 0.08 : 0.06)
                    let midY = (topY + bottomY) * 0.5
                    Path { p in
                        for y in [topY, midY, bottomY] {
                            p.move(to: CGPoint(x: 0, y: y))
                            p.addLine(to: CGPoint(x: size.width, y: y))
                        }
                    }
                    .stroke(guideColor, lineWidth: 0.5)

                    let y = model.yPosition(for: currentCelsius, height: size.height)
                    Path { p in
                        p.move(to: CGPoint(x: ThermalHistoryChartModel.horizontalInset, y: y))
                        p.addLine(to: CGPoint(x: size.width - ThermalHistoryChartModel.horizontalInset, y: y))
                    }
                    .stroke(strokeColor.opacity(0.42), style: StrokeStyle(lineWidth: 1.25, lineCap: .round, dash: [3, 3]))
                    liveTipView(at: CGPoint(x: size.width - ThermalHistoryChartModel.horizontalInset, y: y), color: strokeColor)
                } else {
                    let resolvedPaths = splineCache.resolvePaths(model: model, modelKey: modelKey, size: size)
                    let renderKey = ThermalHistorySplineRenderKey(
                        geometryKey: resolvedPaths.geometryKey,
                        isDark: isDark,
                        thermalLevel: thermalLevel,
                        category: category
                    )
                    ThermalHistorySplineLayer(
                        renderKey: renderKey,
                        paths: resolvedPaths.paths,
                        strokeColor: strokeColor,
                        size: size
                    )
                    .equatable()

                    if let hoveredPoint {
                        let px = model.xPosition(for: hoveredPoint.timestamp, width: size.width)
                        let py = model.yPosition(for: hoveredPoint.celsius, height: size.height)
                        Path { p in p.move(to: CGPoint(x: px, y: topY)); p.addLine(to: CGPoint(x: px, y: bottomY)) }
                            .stroke(crosshairColor, lineWidth: 0.75)
                        Path(ellipseIn: CGRect(x: px - 4.2, y: py - 4.2, width: 8.4, height: 8.4)).fill(cardSurfaceColor)
                        Path(ellipseIn: CGRect(x: px - 2.6, y: py - 2.6, width: 5.2, height: 5.2)).fill(strokeColor)
                    } else if let latest = model.validPoints.last {
                        let tipTimestamp = max(referenceDate, latest.timestamp)
                        let tipCelsius = (currentCelsius.isFinite && currentCelsius > 0 && currentCelsius < 135)
                            ? currentCelsius
                            : latest.celsius
                        let tip = CGPoint(
                            x: model.xPosition(for: tipTimestamp, width: size.width),
                            y: model.yPosition(for: tipCelsius, height: size.height)
                        )
                        liveTipView(at: tip, color: strokeColor)
                    }
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
    }

    @ViewBuilder
    private func liveTipView(at point: CGPoint, color: Color) -> some View {
        Path(ellipseIn: CGRect(x: point.x - 4.8, y: point.y - 4.8, width: 9.6, height: 9.6)).fill(color.opacity(0.18))
        Path(ellipseIn: CGRect(x: point.x - 2.3, y: point.y - 2.3, width: 4.6, height: 4.6)).fill(color)
    }

    // MARK: - X & Y Axes

    private func bottomAxisRow(model: ThermalHistoryChartModel) -> some View {
        ZStack {
            HStack(spacing: 4) {
                Text(model.leftAxisLabel)
                    .font(.system(size: 9.5)).foregroundStyle(.tertiary).monospacedDigit().lineLimit(1)
                Spacer(minLength: 4)
                Text(MacFanCurveL10n.string("thermal.chart.now"))
                    .font(.system(size: 9.5)).foregroundStyle(.tertiary).lineLimit(1)
            }
            if model.isColdStart {
                Text(MacFanCurveL10n.string("thermal.chart.recording_24h"))
                    .font(.system(size: 9.5)).foregroundStyle(.tertiary).lineLimit(1)
            }
        }
    }

    private func trailingYAxis(model: ThermalHistoryChartModel) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(model.maxTempLabel)
                .font(.system(size: 9.5)).foregroundStyle(.tertiary).monospacedDigit()
                .contentTransition(.identity).lineLimit(1).minimumScaleFactor(0.85)
            Spacer(minLength: 0)
            Text(model.minTempLabel)
                .font(.system(size: 9.5)).foregroundStyle(.tertiary).monospacedDigit()
                .contentTransition(.identity).lineLimit(1).minimumScaleFactor(0.85)
        }
        .padding(.vertical, 1)
    }

    private func accessibilitySummary(for model: ThermalHistoryChartModel) -> String {
        model.isColdStart
            ? MacFanCurveL10n.format("thermal.chart.a11y_cold_start", MacFanCurveFormat.celsius(currentCelsius, decimals: 1))
            : MacFanCurveL10n.format("thermal.chart.a11y_range", model.minTempLabel, model.maxTempLabel)
    }
}

/// Equatable static vector spline layer comparing only `ThermalHistorySplineRenderKey` so SwiftUI
/// skips re-evaluating or re-rasterizing the 368-point cubic Bézier `Path` across 2s live ticks and hover.
private struct ThermalHistorySplineLayer: View, Equatable {
    let renderKey: ThermalHistorySplineRenderKey
    let paths: ThermalHistorySplinePaths
    let strokeColor: Color
    let size: CGSize

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.renderKey == rhs.renderKey
    }

    var body: some View {
        let isDark = renderKey.isDark
        let guideColor = Color.primary.opacity(isDark ? 0.08 : 0.06)
        let fillTopOpacity: Double = isDark ? 0.22 : 0.16
        let topY = ThermalHistoryChartModel.topInset
        let bottomY = size.height - ThermalHistoryChartModel.bottomInset
        let midY = (topY + bottomY) * 0.5
        let guidePath = Path { p in
            for y in [topY, midY, bottomY] {
                p.move(to: CGPoint(x: 0, y: y))
                p.addLine(to: CGPoint(x: size.width, y: y))
            }
        }

        ZStack(alignment: .topLeading) {
            guidePath.stroke(guideColor, lineWidth: 0.5)

            if !paths.area.isEmpty {
                paths.area.fill(LinearGradient(
                    colors: [strokeColor.opacity(fillTopOpacity), strokeColor.opacity(0.0)],
                    startPoint: UnitPoint(x: 0.5, y: topY / size.height),
                    endPoint: UnitPoint(x: 0.5, y: bottomY / size.height)
                ))
            }
            if !paths.line.isEmpty {
                paths.line.stroke(strokeColor, style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
            }
            if !paths.soloDots.isEmpty {
                paths.soloDots.fill(strokeColor)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
}
