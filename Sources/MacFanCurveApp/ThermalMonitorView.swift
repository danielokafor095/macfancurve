import MacFanCurveCore
import SwiftUI

/// Unified native macOS 15.7–26.x Bento thermal sensor monitor shown on both fan-equipped
/// and 0-fan Apple Silicon Macs.
/// Keeps the page header, override banner, and footer free of 2s telemetry subscriptions while
/// delegating per-category live readouts to isolated `ThermalCategoryLiveState` leaf views.
struct ThermalMonitorView: View {
    static var passiveCoolingNote: String { MacFanCurveL10n.string("thermal.subtitle.passive") }
    static var activeCoolingNote: String { MacFanCurveL10n.string("thermal.subtitle.active") }

    let viewModel: MacFanCurveViewModel

    init(viewModel: MacFanCurveViewModel) {
        self.viewModel = viewModel
    }

    private var subtitleText: String { viewModel.hasFans ? Self.activeCoolingNote : Self.passiveCoolingNote }

    private var footerText: String {
        let topology = MacFanCurveFormat.chipTopologySummary(profile: viewModel.hardwareProfile)
        return viewModel.hasFans
            ? MacFanCurveL10n.format("thermal.footer.smc_live", topology)
            : MacFanCurveL10n.format("thermal.footer.passive", topology)
    }

    var body: some View {
        let _ = viewModel.languageRevision
        BentoDetailScrollContainer {
            headerRow

            if viewModel.hasFans, viewModel.isThermalOverrideActive {
                ThermalOverrideBanner {
                    viewModel.dismissThermalOverride()
                }
            }

            ThermalMonitorCardsSection(
                viewModel: viewModel,
                liveTelemetry: viewModel.liveTelemetry
            )
            footerRow
        }
    }

    // MARK: - Header (0.00pt Parity with Preset & Settings Views)

    private var headerRow: some View {
        BentoPageHeaderView(
            title: MacFanCurveL10n.string("thermal.title"),
            subtitle: subtitleText,
            titleTag: "thermal.title"
        ) {
            HStack(spacing: 6) {
                Circle().fill(Color.green).frame(width: 7, height: 7).accessibilityHidden(true)
                Text(MacFanCurveL10n.string("thermal.status.monitoring")).font(.callout.weight(.medium)).foregroundStyle(.primary)
            }
            .padding(.horizontal, 14)
            .frame(
                minWidth: PresetDetailLayout.actionMinWidth,
                minHeight: PresetDetailLayout.actionHeight,
                maxHeight: PresetDetailLayout.actionHeight
            )
            .background(Capsule().fill(Color.green.opacity(0.14)))
            .layoutTag("thermal.status", value: MacFanCurveL10n.string("thermal.status.monitoring"))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(MacFanCurveL10n.string("thermal.status.monitoring"))
        }
    }

    // MARK: - Footer

    private var footerRow: some View {
        let text = footerText
        return HStack(alignment: .center) {
            Spacer(minLength: 0)
            Text(text)
                .font(SettingsTypography.rowCaption)
                .foregroundStyle(.tertiary)
                .monospacedDigit()
                .lineLimit(1)
                .layoutTag("preset.footer.text", value: text)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .frame(minHeight: 20)
        .padding(.top, 2)
        .layoutTag("preset.footer")
    }

    // MARK: - Shared Category & Semantic Color Helpers

    static func symbolName(for category: SensorCategory) -> String {
        switch category {
        case .cpu: return "cpu"
        case .gpu: return "square.stack.3d.up"
        case .storage: return "internaldrive"
        case .battery: return "battery.100"
        case .ambient: return "thermometer.medium"
        case .soc: return "memorychip"
        case .other: return "gauge.medium"
        }
    }

    static func categoryTint(for category: SensorCategory) -> Color {
        switch category {
        case .cpu: return .blue
        case .gpu: return .indigo
        case .storage: return .teal
        case .battery: return .green
        case .ambient: return .cyan
        case .soc: return .purple
        case .other: return .gray
        }
    }

    static func thermalColor(for level: ThermalLevel, defaultColor: Color = .primary) -> Color {
        switch level {
        case .hot: return .red
        case .warm: return .orange
        case .cool, .normal: return defaultColor
        }
    }

    static func statusDotColor(for level: ThermalLevel) -> Color {
        switch level {
        case .hot: return .red
        case .warm: return .orange
        case .cool, .normal: return Color.green.opacity(0.75)
        }
    }
}

/// Subscribes ONLY to structural category presence (`hasThermalSnapshot`, `sensorCategories`) and
/// expansion toggles, avoiding `ForEach` rebuilds across 2s temperature ticks.
private struct ThermalMonitorCardsSection: View {
    let viewModel: MacFanCurveViewModel
    let liveTelemetry: MacFanCurveLiveTelemetry

    var body: some View {
        let _ = viewModel.languageRevision
        if !liveTelemetry.hasThermalSnapshot {
            statusPlaceholderCard(MacFanCurveL10n.string("thermal.placeholder.reading"))
                .layoutTag("preset.card")
        } else if liveTelemetry.sensorCategories.isEmpty {
            statusPlaceholderCard(MacFanCurveL10n.string("thermal.placeholder.empty"))
                .layoutTag("preset.card")
        } else {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(liveTelemetry.sensorCategories.enumerated()), id: \.element) { index, category in
                    if let categoryState = liveTelemetry.categoryState(for: category) {
                        BentoSensorGroupCard(
                            categoryState: categoryState,
                            headerDetailText: viewModel.thermalCardHeaderDetail(for: category),
                            isExpanded: viewModel.expandedThermalCategories.contains(category),
                            isWindowActivelyVisible: viewModel.isPreferencesWindowActivelyVisible,
                            languageRevision: viewModel.languageRevision,
                            onToggleExpanded: { toggleExpanded(for: category) }
                        )
                        .layoutTag("thermal.group.\(category.rawValue)")
                        .optionalLayoutTag(index == 0 ? "preset.card" : nil)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func toggleExpanded(for category: SensorCategory) {
        withAnimation(.easeInOut(duration: 0.24)) {
            if viewModel.expandedThermalCategories.contains(category) {
                viewModel.expandedThermalCategories.remove(category)
            } else {
                viewModel.expandedThermalCategories.insert(category)
            }
        }
    }

    private func statusPlaceholderCard(_ message: String) -> some View {
        HStack {
            Text(message)
                .font(SettingsTypography.rowLabel)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.vertical, 15)
        .modifier(BentoOverviewCardChrome())
    }
}
