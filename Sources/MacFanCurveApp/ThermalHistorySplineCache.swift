import MacFanCurveCore
import Foundation
import SwiftUI

/// Quantizes `ThermalHistoryLineChart` timestamps onto the 10-second recent bucket grid so
/// sub-10s 2s telemetry ticks reuse identical spline coordinates and cubic Bézier `Path`s.
enum ThermalHistoryChartQuantizer {
    static let bucketSeconds: TimeInterval = 10

    static func quantizedBucketIndex(for date: Date) -> Int64 {
        Int64(floor(date.timeIntervalSince1970 / bucketSeconds))
    }

    static func quantizedReferenceBucketIndex(
        referenceDate: Date,
        latestPointTimestamp: Date?
    ) -> Int64 {
        let raw = max(referenceDate, latestPointTimestamp ?? referenceDate)
        return quantizedBucketIndex(for: raw)
    }

    /// Anchors `windowEnd` to the end of the current 10-second bucket so all 2s ticks within
    /// `[bucketStart, bucketStart + 10s)` share an identical x-axis coordinate window without clipping.
    static func quantizedWindowEndDate(
        referenceDate: Date,
        latestPointTimestamp: Date?
    ) -> Date {
        let bucketIdx = quantizedReferenceBucketIndex(
            referenceDate: referenceDate,
            latestPointTimestamp: latestPointTimestamp
        )
        return Date(timeIntervalSince1970: Double(bucketIdx + 1) * bucketSeconds)
    }

    static func committedLastBucketIndex(points: [ThermalHistoryPoint]) -> Int64? {
        guard let last = points.last else { return nil }
        return quantizedBucketIndex(for: last.timestamp)
    }
}

/// Cache key capturing the history/bucket inputs that determine `ThermalHistoryChartModel`.
/// Identical across 2s live-tip updates within the same 10s bucket.
struct ThermalHistorySplineModelKey: Equatable {
    let bucketRevision: UInt64
    let pointCount: Int
    let firstTimestampEpoch: TimeInterval?
    let committedLastBucketIndex: Int64?
    let quantizedReferenceBucketIndex: Int64
    let languageCode: String

    init(
        points: [ThermalHistoryPoint],
        referenceDate: Date,
        bucketRevision: UInt64,
        languageCode: String = MacFanCurveL10n.currentLanguage
    ) {
        self.bucketRevision = bucketRevision
        self.pointCount = points.count
        self.firstTimestampEpoch = points.first?.timestamp.timeIntervalSince1970
        self.committedLastBucketIndex = ThermalHistoryChartQuantizer.committedLastBucketIndex(points: points)
        self.quantizedReferenceBucketIndex = ThermalHistoryChartQuantizer.quantizedReferenceBucketIndex(
            referenceDate: referenceDate,
            latestPointTimestamp: points.last?.timestamp
        )
        self.languageCode = languageCode
    }
}

/// Cache key capturing both the bucket model inputs and canvas pixel dimensions for spline `Path` geometry.
struct ThermalHistorySplineGeometryKey: Equatable {
    let modelKey: ThermalHistorySplineModelKey
    let canvasWidthHalfPt: Int
    let canvasHeightHalfPt: Int
    let yMin: Double
    let yMax: Double

    init(
        modelKey: ThermalHistorySplineModelKey,
        size: CGSize,
        yMin: Double,
        yMax: Double
    ) {
        self.modelKey = modelKey
        self.canvasWidthHalfPt = Int((size.width * 2).rounded())
        self.canvasHeightHalfPt = Int((size.height * 2).rounded())
        self.yMin = yMin
        self.yMax = yMax
    }
}

/// Render key used by `Equatable` `ThermalHistorySplineLayer` to skip SwiftUI Path diffs when
/// neither geometry nor visual styling changed.
struct ThermalHistorySplineRenderKey: Equatable {
    let geometryKey: ThermalHistorySplineGeometryKey
    let isDark: Bool
    let thermalLevel: ThermalLevel
    let category: SensorCategory
}

struct ThermalHistorySplinePaths {
    let area: Path
    let line: Path
    let soloDots: Path

    static let empty = ThermalHistorySplinePaths(area: Path(), line: Path(), soloDots: Path())
}

/// Deterministic coordinate & segmentation model for 24-hour temperature history charts.
struct ThermalHistoryChartModel {
    static let horizontalInset: CGFloat = 3.5
    static let topInset: CGFloat = 4.5
    static let bottomInset: CGFloat = 4.5
    static let maxWindowSeconds: TimeInterval = 86_400
    static let minWindowSeconds: TimeInterval = 60
    static let sleepGapThresholdSeconds: TimeInterval = 900

    let validPoints: [ThermalHistoryPoint]
    let segments: [[ThermalHistoryPoint]]
    let windowStart: Date
    let windowEnd: Date
    let rawMin: Double
    let rawMax: Double
    let yMin: Double
    let yMax: Double
    let leftAxisLabel: String

    var isColdStart: Bool { validPoints.count < 2 }
    var maxTempLabel: String { "\(Int(yMax.rounded()))°C" }
    var minTempLabel: String { "\(Int(yMin.rounded()))°C" }

    init(points: [ThermalHistoryPoint], currentCelsius: Double, referenceDate: Date) {
        var filtered: [ThermalHistoryPoint] = []
        filtered.reserveCapacity(points.count)
        var isAlreadySorted = true
        var previousTimestamp: Date?
        for point in points where point.celsius.isFinite && point.celsius > 0 && point.celsius < 135 {
            if let prev = previousTimestamp, point.timestamp < prev { isAlreadySorted = false }
            previousTimestamp = point.timestamp
            filtered.append(point)
        }
        if !isAlreadySorted { filtered.sort { $0.timestamp < $1.timestamp } }

        let effectiveNow = ThermalHistoryChartQuantizer.quantizedWindowEndDate(
            referenceDate: referenceDate,
            latestPointTimestamp: filtered.last?.timestamp
        )
        let cutoff = effectiveNow.addingTimeInterval(-Self.maxWindowSeconds)
        let upperBound = effectiveNow.addingTimeInterval(60)
        let allWithinWindow = (filtered.first.map { $0.timestamp >= cutoff } ?? true)
            && (filtered.last.map { $0.timestamp <= upperBound } ?? true)
        let windowed = allWithinWindow
            ? filtered
            : filtered.filter { $0.timestamp >= cutoff && $0.timestamp <= upperBound }
        self.validPoints = windowed
        self.windowEnd = effectiveNow

        if windowed.count >= 2, let oldest = windowed.first?.timestamp {
            let observedSpan = max(0, effectiveNow.timeIntervalSince(oldest))
            if observedSpan >= Self.maxWindowSeconds - 1800 {
                self.windowStart = effectiveNow.addingTimeInterval(-Self.maxWindowSeconds)
                self.leftAxisLabel = MacFanCurveL10n.string("thermal.chart.24h_ago")
            } else {
                self.windowStart = effectiveNow.addingTimeInterval(-max(observedSpan, Self.minWindowSeconds))
                self.leftAxisLabel = Self.formatElapsedSpan(observedSpan)
            }
        } else {
            self.windowStart = effectiveNow.addingTimeInterval(-Self.minWindowSeconds)
            self.leftAxisLabel = MacFanCurveL10n.string("thermal.chart.just_now")
        }

        var built: [[ThermalHistoryPoint]] = []
        var computedMin = Double.infinity
        var computedMax = -Double.infinity
        for point in windowed {
            computedMin = min(computedMin, point.celsius)
            computedMax = max(computedMax, point.celsius)
            if let prev = built.last?.last?.timestamp,
               point.timestamp.timeIntervalSince(prev) <= Self.sleepGapThresholdSeconds
            {
                built[built.count - 1].append(point)
            } else {
                built.append([point])
            }
        }
        self.segments = built
        if currentCelsius.isFinite && currentCelsius > 0 && currentCelsius < 135 {
            computedMin = min(computedMin, currentCelsius)
            computedMax = max(computedMax, currentCelsius)
        }
        self.rawMin = computedMin
        self.rawMax = computedMax
        let bounds = Self.computeYBounds(rawMin: computedMin, rawMax: computedMax)
        self.yMin = bounds.min
        self.yMax = bounds.max
    }

    func wouldChangeYBounds(for currentCelsius: Double) -> Bool {
        guard currentCelsius.isFinite && currentCelsius > 0 && currentCelsius < 135 else {
            return false
        }
        if rawMin <= rawMax, currentCelsius >= rawMin, currentCelsius <= rawMax {
            return false
        }
        let nextMin = min(rawMin, currentCelsius)
        let nextMax = max(rawMax, currentCelsius)
        let nextBounds = Self.computeYBounds(rawMin: nextMin, rawMax: nextMax)
        return nextBounds.min != yMin || nextBounds.max != yMax
    }

    private static func computeYBounds(rawMin: Double, rawMax: Double) -> (min: Double, max: Double) {
        guard rawMin <= rawMax else { return (25, 45) }
        let span = rawMax - rawMin
        let (paddedMin, paddedMax): (Double, Double) = span < 8.0
            ? ((rawMin + rawMax) * 0.5 - 4.0, (rawMin + rawMax) * 0.5 + 4.0)
            : (rawMin - max(1.5, span * 0.14), rawMax + max(1.5, span * 0.14))
        let resolvedMin = max(0, floor(paddedMin))
        return (resolvedMin, max(resolvedMin + 4, ceil(paddedMax)))
    }

    func xPosition(for timestamp: Date, width: CGFloat) -> CGFloat {
        let t = min(max(timestamp.timeIntervalSince(windowStart) / max(1.0, windowEnd.timeIntervalSince(windowStart)), 0), 1)
        return Self.horizontalInset + CGFloat(t) * max(1, width - Self.horizontalInset * 2)
    }

    func yPosition(for celsius: Double, height: CGFloat) -> CGFloat {
        let t = min(max((celsius - yMin) / max(1, yMax - yMin), 0), 1)
        return (height - Self.bottomInset) - CGFloat(t) * max(1, height - Self.topInset - Self.bottomInset)
    }

    func nearestPoint(to x: CGFloat, width: CGFloat) -> ThermalHistoryPoint? {
        guard !validPoints.isEmpty else { return nil }
        if validPoints.count == 1 { return validPoints[0] }
        let t = min(max(Double((x - Self.horizontalInset) / max(1, width - Self.horizontalInset * 2)), 0), 1)
        let targetDate = windowStart.addingTimeInterval(t * max(1.0, windowEnd.timeIntervalSince(windowStart)))

        var low = 0
        var high = validPoints.count - 1
        while low < high {
            let mid = (low + high) / 2
            if validPoints[mid].timestamp < targetDate { low = mid + 1 } else { high = mid }
        }
        if low == 0 { return validPoints[0] }
        let before = validPoints[low - 1]
        let after = validPoints[low]
        return abs(before.timestamp.timeIntervalSince(targetDate)) <= abs(after.timestamp.timeIntervalSince(targetDate)) ? before : after
    }

    private static func formatElapsedSpan(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return MacFanCurveL10n.string("thermal.chart.just_now") }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return MacFanCurveL10n.format("thermal.chart.minutes_ago", max(1, minutes)) }
        return MacFanCurveL10n.format("thermal.chart.hours_ago", min(24, max(1, Int((seconds / 3600).rounded()))))
    }
}

/// Stateful per-chart memoization cache storing the last built `ThermalHistoryChartModel` and
/// Fritsch-Carlson cubic spline `Path`s so sub-10s 2s ticks and 60fps hover movements perform
/// zero spline recomputation.
@MainActor
final class ThermalHistorySplineCache {
    private(set) var lastModelKey: ThermalHistorySplineModelKey?
    private(set) var cachedModel: ThermalHistoryChartModel?
    private(set) var lastGeometryKey: ThermalHistorySplineGeometryKey?
    private(set) var cachedPaths: ThermalHistorySplinePaths = .empty
    private(set) var modelRebuildCount: Int = 0
    private(set) var pathRebuildCount: Int = 0

    func resolveModel(
        points: [ThermalHistoryPoint],
        currentCelsius: Double,
        referenceDate: Date,
        bucketRevision: UInt64,
        languageCode: String = MacFanCurveL10n.currentLanguage
    ) -> (model: ThermalHistoryChartModel, modelKey: ThermalHistorySplineModelKey) {
        let key = ThermalHistorySplineModelKey(
            points: points,
            referenceDate: referenceDate,
            bucketRevision: bucketRevision,
            languageCode: languageCode
        )
        if lastModelKey == key,
           let cached = cachedModel,
           !cached.wouldChangeYBounds(for: currentCelsius)
        {
            return (cached, key)
        }
        let rebuilt = ThermalHistoryChartModel(
            points: points,
            currentCelsius: currentCelsius,
            referenceDate: referenceDate
        )
        lastModelKey = key
        cachedModel = rebuilt
        modelRebuildCount += 1
        return (rebuilt, key)
    }

    func resolvePaths(
        model: ThermalHistoryChartModel,
        modelKey: ThermalHistorySplineModelKey,
        size: CGSize
    ) -> (paths: ThermalHistorySplinePaths, geometryKey: ThermalHistorySplineGeometryKey) {
        let geomKey = ThermalHistorySplineGeometryKey(
            modelKey: modelKey,
            size: size,
            yMin: model.yMin,
            yMax: model.yMax
        )
        if lastGeometryKey == geomKey {
            return (cachedPaths, geomKey)
        }
        let rebuilt = model.isColdStart ? .empty : Self.buildPlotPaths(model: model, size: size)
        lastGeometryKey = geomKey
        cachedPaths = rebuilt
        pathRebuildCount += 1
        return (rebuilt, geomKey)
    }

    static func buildPlotPaths(model: ThermalHistoryChartModel, size: CGSize) -> ThermalHistorySplinePaths {
        let bottomY = size.height - ThermalHistoryChartModel.bottomInset
        var area = Path()
        var line = Path()
        var soloDots = Path()
        for segment in model.segments {
            let cgPoints = segment.map {
                CGPoint(
                    x: model.xPosition(for: $0.timestamp, width: size.width),
                    y: model.yPosition(for: $0.celsius, height: size.height)
                )
            }
            if cgPoints.count >= 2 {
                let segLine = monotoneCubicPath(through: cgPoints)
                line.addPath(segLine)
                var segFill = segLine
                segFill.addLine(to: CGPoint(x: cgPoints.last!.x, y: bottomY))
                segFill.addLine(to: CGPoint(x: cgPoints.first!.x, y: bottomY))
                segFill.closeSubpath()
                area.addPath(segFill)
            } else if let solo = cgPoints.first {
                soloDots.addEllipse(in: CGRect(x: solo.x - 2.2, y: solo.y - 2.2, width: 4.4, height: 4.4))
            }
        }
        return ThermalHistorySplinePaths(area: area, line: line, soloDots: soloDots)
    }

    /// Monotone Cubic Hermite Spline (Fritsch-Carlson, zero overshoot).
    static func monotoneCubicPath(through points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        let n = points.count
        if n == 2 { path.addLine(to: points[1]); return path }

        var dx = [CGFloat](repeating: 0, count: n - 1)
        var slope = [CGFloat](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            dx[i] = max(0.0001, points[i + 1].x - points[i].x)
            slope[i] = (points[i + 1].y - points[i].y) / dx[i]
        }

        var tangent = [CGFloat](repeating: 0, count: n)
        tangent[0] = slope[0]
        tangent[n - 1] = slope[n - 2]
        for i in 1..<(n - 1) {
            tangent[i] = (slope[i - 1] * slope[i] <= 0) ? 0 : (slope[i - 1] + slope[i]) * 0.5
        }
        for i in 0..<(n - 1) {
            if abs(slope[i]) < 1e-6 {
                tangent[i] = 0
                tangent[i + 1] = 0
            } else {
                let a = tangent[i] / slope[i]
                let b = tangent[i + 1] / slope[i]
                let normSq = a * a + b * b
                if normSq > 9.0 {
                    let tau = 3.0 / sqrt(normSq)
                    tangent[i] = tau * a * slope[i]
                    tangent[i + 1] = tau * b * slope[i]
                }
            }
        }
        for i in 0..<(n - 1) {
            let step = dx[i] / 3.0
            path.addCurve(
                to: points[i + 1],
                control1: CGPoint(x: points[i].x + step, y: points[i].y + tangent[i] * step),
                control2: CGPoint(x: points[i + 1].x - step, y: points[i + 1].y - tangent[i + 1] * step)
            )
        }
        return path
    }
}
