import AppKit
import MacFanCurveCore
import SwiftUI

/// macOS System Settings style thermal curve editor combining `调速曲线` and `控制节点`
/// inside ONE unified elevated card (two clean internal sections separated by a hairline),
/// followed by a dedicated compact Settings card for low-temp auto-stop handoff.
/// Reads ONLY low-frequency curve/profile config; live telemetry is strictly isolated to `CurveLiveReadoutPill`.
struct ThermalCurveEditorView: View {
    let curve: FanCurveSpec
    let hardwareProfile: HardwareProfile
    let liveTelemetry: MacFanCurveLiveTelemetry
    let isPresetActive: Bool
    @Binding var selectedPointID: UUID?
    var initiallyEditingField: CurvePointEditField? = nil
    let onChange: (FanCurveSpec) -> Void
    let onCommit: (FanCurveSpec) -> Void

    @State private var probeBox = ViewFrameProbeBox()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale

    private var isDark: Bool { colorScheme == .dark }
    private var normalizedCurve: FanCurveSpec { curve.normalized() }
    private var minRPM: Int { hardwareProfile.commonMinRPM }
    private var maxRPM: Int { hardwareProfile.commonMaxRPM }

    var body: some View {
        let _ = locale
        let activeCurve = normalizedCurve

        VStack(alignment: .leading, spacing: BentoMetrics.cardSpacing) {
            unifiedCurveAndPointsCard(curve: activeCurve)
            autoStopCard(curve: activeCurve)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ViewFrameProbe(box: probeBox))
        .layoutTag("curve.editor")
    }

    // MARK: - Unified Card: Section A (Curve Graph) + Section B (Control Points)

    private func unifiedCurveAndPointsCard(curve: FanCurveSpec) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // Section A: Sensor Source + Live Readout + Curve Canvas
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    Text(MacFanCurveL10n.string("curve.sensor.label"))
                        .font(SettingsTypography.rowLabel)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    sensorPicker(curve: curve)

                    Spacer(minLength: 8)

                    CurveLiveReadoutPill(
                        curve: curve,
                        minRPM: minRPM,
                        maxRPM: maxRPM,
                        isPresetActive: isPresetActive,
                        liveTelemetry: liveTelemetry
                    )
                }

                ThermalCurveCanvasView(
                    curve: curve,
                    minRPM: minRPM,
                    maxRPM: maxRPM,
                    selectedPointID: $selectedPointID,
                    onChange: onChange,
                    onCommit: onCommit
                )
            }
            .layoutTag("curve.section.graph")

            BentoRowDivider()

            // Section B: Control Points Header + Airy Hairline Rows
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 6) {
                    Text(MacFanCurveL10n.string("preset.card.points_title"))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(MacFanCurveL10n.format("curve.points.count_format", curve.points.count, FanCurveSpec.maxPointCount))
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    addPointButton(curve: curve)
                }

                VStack(spacing: 0) {
                    ForEach(Array(curve.points.enumerated()), id: \.element.id) { index, point in
                        if index > 0 {
                            BentoRowDivider()
                        }
                        CurvePointRowView(
                            point: point,
                            index: index,
                            curve: curve,
                            minRPM: minRPM,
                            maxRPM: maxRPM,
                            isSelected: selectedPointID == point.id,
                            initiallyEditingField: initiallyEditingField,
                            onSelect: { selectedPointID = point.id },
                            onAdjustTemp: { adjustTemperature(in: curve, at: index, delta: $0) },
                            onCommitTemp: { commitTemperature(in: curve, at: index, temperatureC: $0) },
                            onAdjustRPM: { adjustRPM(in: curve, at: index, deltaRPM: $0) },
                            onCommitRPM: { commitRPM(in: curve, at: index, targetRPM: $0) },
                            onRequestRemove: { presentRemovePointConfirmation(in: curve, at: index) }
                        )
                    }
                }
            }
            .layoutTag("curve.points")
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .bentoCardChrome()
        .layoutTag("curve.card.unified")
    }

    private func sensorPicker(curve: FanCurveSpec) -> some View {
        MacSettingsPopUpPicker(
            options: ThermalCurveSource.allCases,
            titleForOption: { $0.localizedTitle },
            selection: Binding(
                get: { curve.sensorSource },
                set: { nextSource in
                    var updated = curve
                    updated.sensorSource = nextSource
                    onCommit(updated)
                }
            ),
            accessibilityLabel: MacFanCurveL10n.string("curve.sensor.a11y_label"),
            layoutTagIdentifier: "curve.sensorPicker",
            controlSize: .small
        )
        .id("curve.sensorPicker.\(MacFanCurveL10n.currentLanguage)")
    }

    private func addPointButton(curve: FanCurveSpec) -> some View {
        Button { addCurvePoint(to: curve) } label: {
            HStack(spacing: 4) {
                Image(systemName: "plus").font(.system(size: 10, weight: .semibold))
                Text(MacFanCurveL10n.string("curve.points.add")).font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(curve.canAddPoint ? Color.accentColor : Color.secondary.opacity(0.5))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(curve.canAddPoint ? Color.accentColor.opacity(isDark ? 0.16 : 0.10) : Color.primary.opacity(0.04))
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        curve.canAddPoint ? Color.accentColor.opacity(isDark ? 0.30 : 0.20) : Color.primary.opacity(0.06),
                        lineWidth: 0.5
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!curve.canAddPoint)
        .focusEffectDisabled()
        .focusable(false)
        .help(MacFanCurveL10n.string("curve.points.add_help"))
        .layoutTag("curve.addPoint")
    }

    // MARK: - Compact Settings Card: Low-Temp Auto Control (No Icon, No Card Header)

    private func autoStopCard(curve: FanCurveSpec) -> some View {
        let startTemp = Int((curve.points.first?.temperatureC ?? 45).rounded())
        let resumeTemp = min(100, Int(((curve.points.first?.temperatureC ?? 45) + curve.hysteresisC).rounded()))
        let captionText = curve.allowAutoStopBelowMinTemp
            ? MacFanCurveL10n.format("curve.auto_stop.caption_format", startTemp, resumeTemp)
            : MacFanCurveL10n.string("curve.auto_stop.caption_disabled")

        return BentoSwitchRow(
            title: MacFanCurveL10n.string("curve.auto_stop.toggle_title"),
            caption: captionText,
            isOn: Binding(
                get: { curve.allowAutoStopBelowMinTemp },
                set: { next in
                    var updated = curve
                    updated.allowAutoStopBelowMinTemp = next
                    onCommit(updated)
                }
            ),
            labelTag: "curve.autoStopTitle",
            captionTag: "curve.autoStopCaption",
            toggleTag: "curve.autoStopToggle"
        )
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 40)
        .bentoCardChrome()
        .layoutTag("curve.card.autoStop")
    }

    // MARK: - Point Mutation & Confirmation Actions

    static func deletePointConfirmationStrings(
        point: FanCurvePoint,
        index: Int,
        minRPM: Int,
        maxRPM: Int
    ) -> (title: String, message: String, confirmTitle: String) {
        let tempInt = Int(point.temperatureC.rounded())
        let rpmVal = FanCurvePoint.rpm(forPercent: point.speedPercent, minRPM: minRPM, maxRPM: maxRPM)
        return (
            title: MacFanCurveL10n.format("curve.points.delete_confirm_title", index + 1),
            message: MacFanCurveL10n.format("curve.points.delete_confirm_message", tempInt, MacFanCurveFormat.rpmNumber(rpmVal)),
            confirmTitle: MacFanCurveL10n.string("curve.points.delete_confirm_button")
        )
    }

    private func presentRemovePointConfirmation(in curve: FanCurveSpec, at index: Int) {
        guard curve.canRemovePoint, curve.points.indices.contains(index) else { return }
        let point = curve.points[index]
        let copy = Self.deletePointConfirmationStrings(point: point, index: index, minRPM: minRPM, maxRPM: maxRPM)
        ConfirmationAlertPresenter.presentSheet(
            title: copy.title,
            message: copy.message,
            confirmTitle: copy.confirmTitle,
            isDestructive: true,
            on: probeBox.hostWindow,
            onConfirm: {
                removeCurvePoint(from: curve, at: index)
            }
        )
    }

    private func addCurvePoint(to curve: FanCurveSpec) {
        guard let result = curve.addingMidpoint() else { return }
        selectedPointID = result.insertedPointID
        onCommit(result.spec)
    }

    private func removeCurvePoint(from curve: FanCurveSpec, at index: Int) {
        guard curve.canRemovePoint, curve.points.indices.contains(index) else { return }
        let removedID = curve.points[index].id
        var next = curve
        next.points.remove(at: index)
        let normalized = next.normalized()
        if selectedPointID == removedID {
            selectedPointID = normalized.points[min(index, normalized.points.count - 1)].id
        }
        onCommit(normalized)
    }

    private func adjustTemperature(in curve: FanCurveSpec, at index: Int, delta: Double) {
        guard curve.points.indices.contains(index) else { return }
        let mult: Double = NSEvent.modifierFlags.contains(.shift) ? 5.0 : 1.0
        let proposed = Int((curve.points[index].temperatureC + delta * mult).rounded())
        commitTemperature(in: curve, at: index, temperatureC: proposed)
    }

    private func commitTemperature(in curve: FanCurveSpec, at index: Int, temperatureC: Int) {
        guard curve.points.indices.contains(index) else { return }
        let range = CurveNodeInputLogic.tempRange(at: index, in: curve)
        let clamped = min(max(temperatureC, range.lowerBound), range.upperBound)
        var next = curve
        next.points[index].temperatureC = Double(clamped)
        selectedPointID = next.points[index].id
        onCommit(next.normalized())
    }

    private func adjustRPM(in curve: FanCurveSpec, at index: Int, deltaRPM: Int) {
        guard curve.points.indices.contains(index) else { return }
        let fine = NSEvent.modifierFlags.contains(.option) || NSEvent.modifierFlags.contains(.shift)
        let step = fine ? (deltaRPM > 0 ? 50 : -50) : deltaRPM
        let currentRPM = FanCurvePoint.rpm(forPercent: curve.points[index].speedPercent, minRPM: minRPM, maxRPM: maxRPM)
        commitRPM(in: curve, at: index, targetRPM: currentRPM + step)
    }

    private func commitRPM(in curve: FanCurveSpec, at index: Int, targetRPM: Int) {
        guard curve.points.indices.contains(index) else { return }
        let range = CurveNodeInputLogic.rpmRange(at: index, in: curve, minRPM: minRPM, maxRPM: maxRPM)
        let clampedRPM = min(max(targetRPM, range.lowerBound), range.upperBound)
        let minPct = index > 0 ? curve.points[index - 1].speedPercent : FanCurvePoint.minSpeedPercent
        let maxPct = index < curve.points.count - 1 ? curve.points[index + 1].speedPercent : FanCurvePoint.maxSpeedPercent
        let convertedPct = FanCurvePoint.percent(forRPM: clampedRPM, minRPM: minRPM, maxRPM: maxRPM)
        var next = curve
        next.points[index].speedPercent = min(max(convertedPct, minPct), maxPct)
        selectedPointID = next.points[index].id
        onCommit(next.normalized())
    }
}

/// Isolated live readout pill subscribing exclusively to `MacFanCurveLiveTelemetry` so 2s sensor updates
/// never invalidate `ThermalCurveEditorView`, `ThermalCurveCanvasView`, `CurvePointRowView`, or pickers.
private struct CurveLiveReadoutPill: View {
    let curve: FanCurveSpec
    let minRPM: Int
    let maxRPM: Int
    let isPresetActive: Bool
    let liveTelemetry: MacFanCurveLiveTelemetry

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale

    private var isDark: Bool { colorScheme == .dark }

    private var liveTempC: Double? {
        if let thermal = liveTelemetry.thermal, let temp = curve.sensorSource.temperature(from: thermal) {
            return temp
        }
        if isPresetActive, liveTelemetry.activeCurveStatus?.sensorSource == curve.sensorSource {
            return liveTelemetry.activeCurveStatus?.currentTemperatureC
        }
        return nil
    }

    private var isAutoStoppedNow: Bool {
        guard curve.allowAutoStopBelowMinTemp else { return false }
        if isPresetActive, let status = liveTelemetry.activeCurveStatus, status.sensorSource == curve.sensorSource {
            return status.isAutoStopped
        }
        guard let liveTempC, let firstTemp = curve.points.first?.temperatureC else { return false }
        return liveTempC < firstTemp
    }

    var body: some View {
        let _ = locale
        let tempC = liveTempC
        let autoStopped = isAutoStoppedNow

        let dotColor: Color = {
            if autoStopped { return .green }
            guard let tempC else { return .secondary }
            return tempC >= 85 ? .red : (tempC >= 72 ? .orange : .accentColor)
        }()

        let readoutText: String = {
            guard let tempC else { return MacFanCurveL10n.string("curve.live.reading") }
            let tempStr = MacFanCurveFormat.celsius(tempC, decimals: 1)
            if autoStopped {
                return "\(tempStr) → \(MacFanCurveL10n.string("curve.live.auto_stop"))"
            }
            let pct = curve.evaluateSpeedPercent(at: tempC)
            let speedStr = MacFanCurveFormat.curveRPM(pct, minRPM: minRPM, maxRPM: maxRPM)
            return "\(tempStr) → \(speedStr)"
        }()

        BentoMetricPill(tint: autoStopped ? .green : nil) {
            HStack(spacing: 5) {
                Circle().fill(dotColor).frame(width: 5.5, height: 5.5).accessibilityHidden(true)
                Text(readoutText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(autoStopped ? (isDark ? Color.mint : Color.green.opacity(0.90)) : .secondary)
                    .monospacedDigit()
                    .contentTransition(.identity)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .truncationMode(.tail)
            }
        }
        .layoutTag("curve.liveBadge", value: readoutText)
    }
}
