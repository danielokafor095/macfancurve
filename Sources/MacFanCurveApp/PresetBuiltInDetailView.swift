import MacFanCurveCore
import SwiftUI

/// Calm macOS 15.7–26.x System Settings style detail view for built-in configurations (`系统控制` and `全速散热`).
/// Reads ONLY low-frequency configuration state so 2s telemetry ticks produce 0 invalidations on the
/// page header, override banner, or footer; live fan meters are isolated inside `BuiltInLiveFanMetersCard`.
struct PresetBuiltInDetailView: View {
    let viewModel: MacFanCurveViewModel
    let preset: FanPreset

    private var profile: HardwareProfile {
        viewModel.hardwareProfile
    }

    private var isActive: Bool {
        viewModel.activePresetID == preset.id
    }

    private var subtitleText: String {
        switch preset.mode {
        case .auto:
            return MacFanCurveL10n.string("preset.auto.subtitle")
        case .fullBlast:
            return MacFanCurveL10n.string("preset.fullBlast.subtitle")
        case .custom, .curve:
            return ""
        }
    }

    var body: some View {
        let _ = viewModel.languageRevision
        BentoDetailScrollContainer {
            PresetDetailHeaderView(
                titleMode: .staticTitle(preset.localizedDisplayName),
                subtitle: subtitleText,
                isActive: isActive,
                isApplyingCommand: viewModel.isApplyingCommand,
                isWaitingForSystemHandoff: viewModel.isWaitingForSystemHandoff,
                onApply: { viewModel.activatePreset(preset) }
            )

            if viewModel.isThermalOverrideActive {
                ThermalOverrideBanner {
                    viewModel.dismissThermalOverride()
                }
            }

            BuiltInLiveFanMetersCard(
                liveTelemetry: viewModel.liveTelemetry,
                languageRevision: viewModel.languageRevision
            )
            footerRow
        }
    }

    // MARK: - Footer

    private var footerRow: some View {
        HStack(alignment: .center) {
            Spacer(minLength: 0)

            if let error = viewModel.transientError {
                Text(error)
                    .font(SettingsTypography.rowCaption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .layoutTag("preset.footer.text", value: error)
            } else {
                let safeRangeText = MacFanCurveL10n.format(
                    "preset.footer.safe_range",
                    viewModel.chipDisplayName,
                    MacFanCurveFormat.rpmNumber(profile.commonMinRPM),
                    MacFanCurveFormat.rpmNumber(profile.commonMaxRPM)
                )
                Text(safeRangeText)
                    .font(SettingsTypography.rowCaption)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .layoutTag("preset.footer.text", value: safeRangeText)
            }

            Spacer(minLength: 0)
        }
        .frame(minHeight: 20)
        .padding(.top, 2)
        .layoutTag("preset.footer")
    }
}

/// Isolated live fan meters card subscribing exclusively to `MacFanCurveLiveTelemetry`.
private struct BuiltInLiveFanMetersCard: View {
    let liveTelemetry: MacFanCurveLiveTelemetry
    let languageRevision: Int
    @Environment(\.locale) private var locale

    var body: some View {
        let _ = (languageRevision, locale)
        let thermal = liveTelemetry.thermal
        let fans = liveTelemetry.fans

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                Text(MacFanCurveL10n.string("preset.builtin.live_status"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .layoutTag("preset.builtin.liveStatusTitle", value: MacFanCurveL10n.string("preset.builtin.live_status"))

                Spacer(minLength: 8)

                BentoMetricPill {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(MacFanCurveL10n.string("preset.builtin.core_temp"))
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                        Text(MacFanCurveFormat.coreTempSummary(thermal))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(coreTempColor(for: thermal?.level ?? .normal))
                            .monospacedDigit()
                            .contentTransition(.identity)
                    }
                }
            }

            BentoRowDivider()

            if fans.isEmpty {
                Text(MacFanCurveL10n.string("preset.builtin.reading_fans"))
                    .font(SettingsTypography.rowLabel)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                VStack(spacing: 12) {
                    ForEach(Array(fans.enumerated()), id: \.element.id) { idx, fan in
                        if idx > 0 {
                            BentoRowDivider()
                        }
                        fanMeterRow(fan)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 14)
        .bentoCardChrome()
        .layoutTag("preset.card")
    }

    private func fanMeterRow(_ fan: FanInfo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(fan.name)
                    .font(SettingsTypography.rowLabel)
                    .foregroundStyle(.primary)

                Spacer()

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(MacFanCurveFormat.rpmNumber(fan.actualRPM))
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                        .monospacedDigit()
                        .contentTransition(.identity)
                    Text("RPM")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }

            fanSpeedBar(fraction: fan.speedFraction)
        }
    }

    private func fanSpeedBar(fraction: Double) -> some View {
        let clamped = min(max(fraction, 0), 1)
        let fillColor: Color = clamped >= 0.85 ? .orange : .accentColor

        return GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.09))
                Capsule()
                    .fill(fillColor)
                    .frame(width: max(6, proxy.size.width * clamped))
            }
        }
        .frame(height: 6)
    }

    private func coreTempColor(for level: ThermalLevel) -> Color {
        switch level {
        case .hot:
            return .red
        case .warm:
            return .orange
        case .cool, .normal:
            return .primary
        }
    }
}
