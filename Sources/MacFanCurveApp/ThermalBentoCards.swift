import MacFanCurveCore
import SwiftUI

// MARK: - Thermal Recessed Tray & Inner Tile Chrome (Light & Dark Adaptive)

struct BentoExpandedTrayChrome: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let fillColor: Color = colorScheme == .dark
            ? Color.black.opacity(0.22)
            : Color(red: 0.949, green: 0.957, blue: 0.969)
        let borderColor: Color = colorScheme == .dark
            ? Color.white.opacity(0.07)
            : Color.black.opacity(0.055)

        content
            .clipShape(shape)
            .background(shape.fill(fillColor))
            .overlay(shape.strokeBorder(borderColor, lineWidth: 0.5))
    }
}

struct BentoInnerTileChrome: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10.5, style: .continuous)
        let fillColor: Color = colorScheme == .dark
            ? Color.white.opacity(0.075)
            : Color.white
        let borderColor: Color = colorScheme == .dark
            ? Color.white.opacity(0.11)
            : Color.black.opacity(0.06)

        content
            .clipShape(shape)
            .background(
                shape
                    .fill(fillColor)
                    .shadow(
                        color: colorScheme == .dark ? .clear : Color.black.opacity(0.045),
                        radius: 3,
                        x: 0,
                        y: 1
                    )
            )
            .overlay(shape.strokeBorder(borderColor, lineWidth: 0.5))
    }
}

// MARK: - Unified Category Hero Card + 24h Chart + Collapsible Recessed Bento Tray

struct BentoSensorGroupCard: View {
    let categoryState: ThermalCategoryLiveState
    let headerDetailText: String?
    let isExpanded: Bool
    var isWindowActivelyVisible: Bool = false
    let languageRevision: Int
    let onToggleExpanded: () -> Void

    private var category: SensorCategory { categoryState.category }

    private var bottomPadding: CGFloat {
        if !categoryState.isCollapsible { return 14 }
        return isExpanded ? 16 : 6
    }

    var body: some View {
        let _ = languageRevision
        let cardTitle = category.groupTitle

        VStack(alignment: .leading, spacing: 0) {
            headerRow(title: cardTitle)

            VStack(alignment: .leading, spacing: 10) {
                ThermalCardLiveMetricsRow(
                    categoryState: categoryState,
                    isWindowActivelyVisible: isWindowActivelyVisible,
                    languageRevision: languageRevision
                )
                ThermalCardLiveChartLeaf(
                    categoryState: categoryState,
                    languageRevision: languageRevision
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 10)

            if categoryState.isCollapsible {
                CenteredExpandChevronButton(
                    isExpanded: isExpanded,
                    category: category,
                    title: cardTitle,
                    action: onToggleExpanded
                )
                .padding(.top, 2)

                VStack(alignment: .leading, spacing: 0) {
                    if isExpanded {
                        ThermalExpandedSensorTrayLeaf(
                            categoryState: categoryState,
                            languageRevision: languageRevision
                        )
                        .padding(.top, 6)
                        .transition(
                            .asymmetric(
                                insertion: .opacity.combined(with: .offset(y: -4)),
                                removal: .opacity
                            )
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .clipped()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.top, 15)
        .padding(.bottom, bottomPadding)
        .modifier(BentoOverviewCardChrome())
    }

    // MARK: - Row 1: Category Badge + Title + Trailing Context

    private var headerDetailTag: String {
        switch category {
        case .cpu: return "thermal.chipTopology"
        case .gpu: return "thermal.gpuInfo"
        case .storage: return "thermal.ssdInfo"
        default: return "thermal.headerDetail.\(category.rawValue)"
        }
    }

    private func headerRow(title: String) -> some View {
        let tint = ThermalMonitorView.categoryTint(for: category)

        return BentoCardHeader(
            systemImage: ThermalMonitorView.symbolName(for: category),
            tint: tint,
            title: title,
            titleTag: "thermal.headerTitle.\(category.rawValue)"
        ) {
            if let headerDetailText, !headerDetailText.isEmpty {
                Text(headerDetailText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(category == .storage ? .middle : .tail)
                    .layoutTag(headerDetailTag, value: headerDetailText)
            }
        }
    }
}

// MARK: - Isolated Per-Card Live Telemetry Leaf Views

private struct ThermalCardLiveMetricsRow: View {
    let categoryState: ThermalCategoryLiveState
    let isWindowActivelyVisible: Bool
    let languageRevision: Int
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale

    var body: some View {
        let _ = (languageRevision, locale)
        let averageCelsius = categoryState.averageCelsius
        let maxCelsius = categoryState.maxCelsius
        let avgText = MacFanCurveFormat.celsius(averageCelsius, decimals: 1)
        let averageColor = ThermalMonitorView.thermalColor(for: ThermalLevel.from(celsius: averageCelsius))
        let pillFill = colorScheme == .dark ? Color.white.opacity(0.07) : Color.primary.opacity(0.055)
        let maxColor = ThermalMonitorView.thermalColor(
            for: ThermalLevel.from(celsius: maxCelsius),
            defaultColor: .primary.opacity(0.86)
        )

        HStack(alignment: .firstTextBaseline, spacing: 12) {
            RollingNumericText(
                text: avgText,
                numericValue: averageCelsius,
                isAnimated: isWindowActivelyVisible
            )
            .font(.system(size: 26, weight: .semibold))
            .foregroundStyle(averageColor)
            .fixedSize(horizontal: true, vertical: false)
            .frame(height: 32, alignment: .leading)
            .layoutTag("thermal.avg.\(categoryState.category.rawValue)", value: avgText)

            Spacer(minLength: 8)

            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(MacFanCurveL10n.string("thermal.card.max"))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Text(MacFanCurveFormat.celsius(maxCelsius, decimals: 1))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(maxColor)
                    .monospacedDigit()
                    .contentTransition(.identity)
                    .animation(nil, value: maxCelsius)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(pillFill))
            .layoutTag("thermal.max.\(categoryState.category.rawValue)")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
    }
}

private struct ThermalCardLiveChartLeaf: View {
    let categoryState: ThermalCategoryLiveState
    let languageRevision: Int
    @Environment(\.locale) private var locale

    var body: some View {
        let _ = (languageRevision, locale)
        ThermalHistoryLineChart(
            points: categoryState.historyPoints,
            currentCelsius: categoryState.averageCelsius,
            category: categoryState.category,
            referenceDate: categoryState.referenceDate,
            bucketRevision: categoryState.historyBucketRevision
        )
    }
}

private struct ThermalExpandedSensorTrayLeaf: View {
    let categoryState: ThermalCategoryLiveState
    let languageRevision: Int
    @Environment(\.locale) private var locale

    var body: some View {
        let _ = (languageRevision, locale)
        let group = categoryState.group
        let subgroups = group.subgroups

        Group {
            if !subgroups.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(subgroups.enumerated()), id: \.element.id) { index, subgroup in
                        if index > 0 {
                            BentoRowDivider()
                        }

                        VStack(alignment: .leading, spacing: 7) {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(Self.subgroupAccentColor(for: subgroup.id))
                                    .frame(width: 5.5, height: 5.5)
                                    .accessibilityHidden(true)
                                Text(subgroup.title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 2)
                            .layoutTag("thermal.subgroup.\(subgroup.id)", value: subgroup.title)

                            BentoSensorGrid(sensors: subgroup.sensors)
                        }
                    }
                }
            } else {
                BentoSensorGrid(sensors: group.sensors)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(BentoExpandedTrayChrome())
        .layoutTag("thermal.groupBody.\(group.category.rawValue)")
    }

    private static func subgroupAccentColor(for subgroupID: String) -> Color {
        switch subgroupID {
        case "performance": return Color.blue.opacity(0.80)
        case "efficiency": return Color.teal.opacity(0.80)
        default: return Color.secondary.opacity(0.60)
        }
    }
}

// MARK: - Deterministic Eager 3-Column Sensor Grid (Zero Lazy Re-Measurement Jumps)

private struct BentoSensorGrid: View {
    private static let columnCount = 3

    let sensors: [ThermalSensorReading]

    private var rows: [[ThermalSensorReading?]] {
        guard !sensors.isEmpty else { return [] }
        var result: [[ThermalSensorReading?]] = []
        var index = 0
        while index < sensors.count {
            var row: [ThermalSensorReading?] = []
            row.reserveCapacity(Self.columnCount)
            for offset in 0..<Self.columnCount {
                let target = index + offset
                row.append(target < sensors.count ? sensors[target] : nil)
            }
            result.append(row)
            index += Self.columnCount
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 10) {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, item in
                        if let sensor = item {
                            BentoSensorTile(sensor: sensor)
                        } else {
                            Color.clear
                                .frame(maxWidth: .infinity)
                                .frame(height: 1)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Centered Expand Chevron Button

private struct CenteredExpandChevronButton: View {
    let isExpanded: Bool
    let category: SensorCategory
    let title: String
    let action: () -> Void

    @State private var isHovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        HStack {
            Spacer(minLength: 0)

            Button(action: action) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isHovering ? .primary : .secondary)
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    .frame(width: 56, height: 22)
                    .background(
                        Capsule()
                            .fill(
                                isHovering
                                    ? (colorScheme == .dark ? Color.white.opacity(0.09) : Color.primary.opacity(0.06))
                                    : Color.clear
                            )
                    )
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .focusable(false)
            .accessibilityLabel(MacFanCurveL10n.thermalCardToggleA11y(isExpanded: isExpanded, groupTitle: title))
            .accessibilityValue(MacFanCurveL10n.string(isExpanded ? "thermal.card.expanded_value" : "thermal.card.collapsed_value"))
            .help(MacFanCurveL10n.string(isExpanded ? "thermal.card.collapse_help" : "thermal.card.expand_help"))
            .onHover { hovering in
                withAnimation(.easeInOut(duration: 0.14)) {
                    isHovering = hovering
                }
            }
            .layoutTag("thermal.toggle.\(category.rawValue)")

            Spacer(minLength: 0)
        }
    }
}

// MARK: - Preserved Elevated Bento Inner Sensor Sub-Card

struct BentoSensorTile: View {
    let sensor: ThermalSensorReading

    var body: some View {
        let level = ThermalLevel.from(celsius: sensor.celsius)
        let tempColor = ThermalMonitorView.thermalColor(for: level)
        let dotColor = ThermalMonitorView.statusDotColor(for: level)

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                Text(sensor.name)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Circle()
                    .fill(dotColor)
                    .frame(width: 5.5, height: 5.5)
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(MacFanCurveFormat.celsius(sensor.celsius, decimals: 1))
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(tempColor)
                    .monospacedDigit()
                    .contentTransition(.identity)
                    .animation(nil, value: sensor.celsius)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text(sensor.id)
                    .font(.system(size: 10, weight: .regular, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(BentoInnerTileChrome())
        .layoutTag("thermal.sensor.\(sensor.id)")
        .accessibilityElement(children: .combine)
        .accessibilityLabel(MacFanCurveL10n.format("thermal.tile.a11y_label", sensor.name, MacFanCurveFormat.celsius(sensor.celsius, decimals: 1)))
    }
}
