import AppKit
import MacFanCurveCore
import SwiftUI

/// Translucent left sidebar displaying a non-clickable live telemetry card, cooling profiles (on
/// fan-equipped Macs), and bottom-pinned Thermal Monitor + General navigation (or flat below telemetry
/// on fanless Macs) with 100% unified neutral-gray hover/press/selected feedback across macOS 15.7–26.x.
struct PreferencesSidebarView: View {
    static var presetsSectionTitle: String { MacFanCurveL10n.string("sidebar.section.presets") }
    static var generalItemTitle: String { MacFanCurveL10n.string("sidebar.item.settings") }
    static var thermalMonitorItemTitle: String { MacFanCurveL10n.string("sidebar.item.thermal_monitor") }
    static let presetRowTagPrefix = "sidebar.presetRow."

    @Bindable var viewModel: MacFanCurveViewModel
    @State private var probeBox = ViewFrameProbeBox()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale

    var body: some View {
        let _ = (viewModel.languageRevision, locale)
        VStack(spacing: 0) {
            SidebarTelemetrySummaryView(
                liveTelemetry: viewModel.liveTelemetry,
                fanCount: viewModel.fanCount,
                isWindowActivelyVisible: viewModel.isPreferencesWindowActivelyVisible,
                languageRevision: viewModel.languageRevision
            )
            .padding(.horizontal, 12)
            .padding(.top, 4)
            .padding(.bottom, 8)

            if viewModel.hasFans {
                presetsScrollList
                pinnedBottomNavigation
            } else {
                fanlessNavigationSection
            }
        }
        .background(ViewFrameProbe(box: probeBox))
        .layoutTag("sidebar.root")
    }

    // MARK: - Unified Presets Scroll List (Zero Blue Press Flash)

    private var presetsScrollList: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.presetsSectionTitle)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.leading, 10)
                    .padding(.top, 4)
                    .padding(.bottom, 5)
                    .layoutTag("sidebar.section.presets", value: Self.presetsSectionTitle)

                ForEach(viewModel.builtInPresets) { preset in
                    sidebarPresetRow(preset)
                        .contextMenu {
                            Button(MacFanCurveL10n.string("preset.action.apply_now")) {
                                viewModel.activatePreset(preset)
                            }
                        }
                }

                ForEach(viewModel.customPresets) { preset in
                    sidebarPresetRow(preset)
                        .contextMenu {
                            Button(MacFanCurveL10n.string("preset.action.apply_now")) {
                                viewModel.activatePreset(preset)
                            }
                            Divider()
                            Button(MacFanCurveL10n.string("preset.action.duplicate")) {
                                OutsideClickMonitorCenter.shared.commitAllActiveEditors()
                                viewModel.requestDuplicatePreset(preset, animated: true)
                            }
                            Button(MacFanCurveL10n.string("preset.action.delete"), role: .destructive) {
                                presentDeleteConfirmation(for: preset)
                            }
                        }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
            .stableOverlayScrollView()
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.automatic)
        .focusEffectDisabled()
        .layoutTag("sidebar.presetsList")
    }

    // MARK: - Bottom-Pinned Navigation (Fan-Equipped)

    private var pinnedBottomNavigation: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08))
                .frame(height: 0.5)
                .padding(.horizontal, 12)

            VStack(spacing: 2) {
                thermalMonitorNavigationRow
                generalNavigationRow
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .layoutTag("sidebar.pinnedFooter")
    }

    // MARK: - Fanless Navigation Section (MacBook Air)

    private var fanlessNavigationSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            thermalMonitorNavigationRow
            generalNavigationRow
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 10)
        .padding(.top, 2)
    }

    private var thermalMonitorNavigationRow: some View {
        sidebarNavigationRow(
            title: Self.thermalMonitorItemTitle,
            systemImage: "thermometer.medium",
            destination: .thermalMonitor,
            layoutIdentifier: "sidebar.item.thermalMonitor"
        )
    }

    private var generalNavigationRow: some View {
        sidebarNavigationRow(
            title: Self.generalItemTitle,
            systemImage: "gearshape",
            destination: .general,
            layoutIdentifier: "sidebar.item.general"
        )
    }

    private func sidebarNavigationRow(
        title: String,
        systemImage: String,
        destination: PreferencesDestination,
        layoutIdentifier: String
    ) -> some View {
        let isSelected = viewModel.selectedDestination == destination
        return SidebarInteractiveRow(
            isSelected: isSelected,
            cornerRadius: 8,
            isRestingCard: false,
            layoutIdentifier: layoutIdentifier,
            tagValue: title,
            accessibilityLabel: title,
            onSingleClick: {
                OutsideClickMonitorCenter.shared.commitAllActiveEditors()
                viewModel.requestSelectDestination(destination)
            }
        ) {
            HStack(spacing: 9) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .frame(width: 18, alignment: .center)
                Text(title)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        }
    }

    private func presentDeleteConfirmation(for preset: FanPreset) {
        ConfirmationAlertPresenter.presentSheet(
            title: MacFanCurveL10n.format("preset.delete.confirm_title", preset.localizedDisplayName),
            message: MacFanCurveL10n.string("preset.delete.confirm_message"),
            confirmTitle: MacFanCurveL10n.string("preset.delete.confirm_button"),
            on: probeBox.hostWindow,
            onConfirm: { withAnimation(.snappy(duration: 0.22)) { viewModel.deletePreset(preset) } }
        )
    }

    // MARK: - Sidebar Preset Row

    private func sidebarPresetRow(_ preset: FanPreset) -> some View {
        let isSelected = viewModel.selectedDestination == .preset(preset.id)
        let isActive = viewModel.activePresetID == preset.id
        let hasUnsaved = viewModel.activeCustomDraft?.presetID == preset.id && viewModel.hasUnsavedDraftChanges
        let summary = MacFanCurveFormat.presetSidebarSummary(preset.mode)
        let rowTag = "\(Self.presetRowTagPrefix)\(preset.id.uuidString)"

        return SidebarInteractiveRow(
            isSelected: isSelected,
            cornerRadius: 8,
            isRestingCard: false,
            layoutIdentifier: rowTag,
            tagValue: "\(preset.localizedDisplayName)|\(summary)",
            accessibilityLabel: preset.localizedDisplayName,
            onSingleClick: {
                OutsideClickMonitorCenter.shared.commitAllActiveEditors()
                viewModel.requestSelectDestination(.preset(preset.id))
            },
            onDoubleClick: {
                guard probeBox.hostWindow?.attachedSheet == nil,
                      let current = viewModel.preset(for: preset.id)
                else { return }
                viewModel.activatePreset(current)
            }
        ) {
            HStack(spacing: 9) {
                Image(systemName: MacFanCurveFormat.sidebarSymbol(for: preset))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .frame(width: 18, alignment: .center)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(preset.localizedDisplayName)
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if hasUnsaved {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 5, height: 5)
                                .accessibilityLabel(MacFanCurveL10n.string("preset.unsaved.badge"))
                        }
                    }
                    Text(summary)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .contentTransition(.identity)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if isActive {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 7, height: 7)
                        .accessibilityLabel(MacFanCurveL10n.string("preset.status.active"))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .help(MacFanCurveL10n.string("sidebar.preset.double_click_help"))
    }
}

// MARK: - Isolated Live Telemetry Leaf Subview

/// Dedicated leaf view subscribing ONLY to `MacFanCurveLiveTelemetry` so 2s temperature/RPM ticks
/// never invalidate static sidebar preset rows, navigation items, or scroll views.
private struct SidebarTelemetrySummaryView: View {
    let liveTelemetry: MacFanCurveLiveTelemetry
    let fanCount: Int
    let isWindowActivelyVisible: Bool
    let languageRevision: Int
    @Environment(\.locale) private var locale

    var body: some View {
        let _ = (languageRevision, locale)
        let coreTemp = liveTelemetry.thermal?.primaryTempC
        let thermalLevel = liveTelemetry.thermal?.level ?? .normal
        let fans = liveTelemetry.fans

        Group {
            switch fanCount {
            case 0:
                HStack(spacing: 8) {
                    Text(MacFanCurveL10n.string("sidebar.telemetry.core_temp"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    RollingNumericText(
                        text: MacFanCurveFormat.celsius(coreTemp, decimals: 0),
                        numericValue: coreTemp,
                        isAnimated: isWindowActivelyVisible
                    )
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tempColor(for: thermalLevel))
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 12)
                .layoutTag("sidebar.telemetry.fanless")

            case 1:
                let fanRPM = fans.first?.actualRPM
                telemetryMetricStrip([
                    (MacFanCurveL10n.string("sidebar.telemetry.fan"), fanRPM.map(MacFanCurveFormat.rpmNumber) ?? "--", fanRPM.map(Double.init), .primary),
                    (MacFanCurveL10n.string("sidebar.telemetry.core"), MacFanCurveFormat.celsius(coreTemp, decimals: 0), coreTemp, tempColor(for: thermalLevel)),
                ])
                .layoutTag("sidebar.telemetry.singleFan")

            case 2:
                let leftRPM = fans.first(where: { $0.index == 0 })?.actualRPM
                let rightRPM = fans.first(where: { $0.index == 1 })?.actualRPM
                telemetryMetricStrip([
                    (MacFanCurveL10n.string("sidebar.telemetry.left_fan"), leftRPM.map(MacFanCurveFormat.rpmNumber) ?? "--", leftRPM.map(Double.init), .primary),
                    (MacFanCurveL10n.string("sidebar.telemetry.right_fan"), rightRPM.map(MacFanCurveFormat.rpmNumber) ?? "--", rightRPM.map(Double.init), .primary),
                    (MacFanCurveL10n.string("sidebar.telemetry.core"), MacFanCurveFormat.celsius(coreTemp, decimals: 0), coreTemp, tempColor(for: thermalLevel)),
                ])
                .layoutTag("sidebar.telemetry.dualFan")

            default:
                let maxRPM = fans.map(\.actualRPM).max()
                telemetryMetricStrip([
                    (MacFanCurveL10n.string("sidebar.telemetry.max_rpm"), maxRPM.map(MacFanCurveFormat.rpmNumber) ?? "--", maxRPM.map(Double.init), .primary),
                    (MacFanCurveL10n.string("sidebar.telemetry.core"), MacFanCurveFormat.celsius(coreTemp, decimals: 0), coreTemp, tempColor(for: thermalLevel)),
                ])
                .layoutTag("sidebar.telemetry.multiFan")
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.quaternary.opacity(0.55))
        )
    }

    private func telemetryMetricStrip(_ items: [(label: String, value: String, numericValue: Double?, color: Color)]) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                VStack(spacing: 2) {
                    Text(item.label)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    RollingNumericText(
                        text: item.value,
                        numericValue: item.numericValue,
                        isAnimated: isWindowActivelyVisible
                    )
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(item.color)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
    }

    private func tempColor(for level: ThermalLevel) -> Color {
        switch level {
        case .hot: .red
        case .warm: .orange
        case .cool, .normal: .primary
        }
    }
}
