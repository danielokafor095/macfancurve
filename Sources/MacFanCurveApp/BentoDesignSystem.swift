import MacFanCurveCore
import SwiftUI

// MARK: - macOS System Settings Typography & Metrics (macOS 15.7–26.x Light & Dark Adaptive)

/// Standardized macOS System Settings typography tokens shared across all detail pages.
enum SettingsTypography {
    static let sectionTitle: Font = .system(size: 13, weight: .semibold)
    static let rowLabel: Font = .system(size: 13, weight: .regular)
    static let rowCaption: Font = .system(size: 11, weight: .regular)
    static let rowValue: Font = .system(size: 13, weight: .regular)
}

/// Centralized spacing, corner radii, and row metrics for macOS System Settings cards.
enum SettingsMetrics {
    static let cardCornerRadius: CGFloat = 12
    static let cardHorizontalPadding: CGFloat = 14
    static let rowMinHeight: CGFloat = 40
    static let rowVerticalPadding: CGFloat = 10
    static let groupSpacing: CGFloat = 14
    static let sectionTitleBottomSpacing: CGFloat = 7
}

/// Centralized spacing, corner radii, and chrome metrics shared across every detail page
/// (`PresetBuiltInDetailView`, `PresetCustomDetailView`, `ThermalMonitorView`, `PreferencesGeneralView`).
enum BentoMetrics {
    static let cardCornerRadius: CGFloat = SettingsMetrics.cardCornerRadius
    static let cardSpacing: CGFloat = SettingsMetrics.groupSpacing
    static let cardHorizontalPadding: CGFloat = SettingsMetrics.cardHorizontalPadding
    static let cardTopPadding: CGFloat = 12
    static let cardBottomPadding: CGFloat = 12
    static let cardHeaderBottomGap: CGFloat = 10
    static let iconBadgeSize: CGFloat = 24
    static let rowMinHeight: CGFloat = SettingsMetrics.rowMinHeight
    static let rowVerticalPadding: CGFloat = SettingsMetrics.rowVerticalPadding
    static let groupSpacing: CGFloat = SettingsMetrics.groupSpacing
    static let sectionTitleBottomSpacing: CGFloat = SettingsMetrics.sectionTitleBottomSpacing
}

// MARK: - Unified macOS Settings / Bento Card Chrome

struct BentoOverviewCardChrome: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: BentoMetrics.cardCornerRadius, style: .continuous)
        content
            .clipShape(shape)
            .background(
                shape
                    .fill(isDark ? Color.white.opacity(0.055) : Color.white.opacity(0.96))
                    .shadow(
                        color: isDark ? .clear : Color.black.opacity(0.035),
                        radius: 3,
                        x: 0,
                        y: 1
                    )
            )
            .overlay(
                shape
                    .strokeBorder(
                        isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.065),
                        lineWidth: 0.5
                    )
            )
    }
}

extension View {
    func bentoCardChrome() -> some View {
        modifier(BentoOverviewCardChrome())
    }

    @ViewBuilder
    func optionalLayoutTag(_ identifier: String?, value: String? = nil) -> some View {
        if let identifier {
            layoutTag(identifier, value: value)
        } else {
            self
        }
    }
}

// MARK: - External Section Header & Shared Primitives

/// External macOS System Settings section header placed ABOVE a card (plain text, zero icon).
struct SettingsSectionHeader: View {
    let title: String
    var tagIdentifier: String? = nil

    var body: some View {
        Text(title)
            .font(SettingsTypography.sectionTitle)
            .foregroundStyle(.primary)
            .lineLimit(1)
            .padding(.leading, 8)
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .optionalLayoutTag(tagIdentifier, value: title)
    }
}

/// Tinted circular icon badge (`24×24`) retained for Thermal Monitor category cards.
struct BentoIconBadge: View {
    let systemImage: String
    let tint: Color
    var size: CGFloat = BentoMetrics.iconBadgeSize

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            Circle()
                .fill(tint.opacity(colorScheme == .dark ? 0.18 : 0.12))
            Image(systemName: systemImage)
                .font(.system(size: size * 0.48, weight: .semibold))
                .foregroundStyle(tint)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Card header row with tinted icon badge + semibold title + optional muted badge + trailing slot.
struct BentoCardHeader<Trailing: View>: View {
    let systemImage: String
    let tint: Color
    let title: String
    var badgeText: String? = nil
    var titleTag: String? = nil
    @ViewBuilder let trailing: () -> Trailing

    init(
        systemImage: String,
        tint: Color,
        title: String,
        badgeText: String? = nil,
        titleTag: String? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.systemImage = systemImage
        self.tint = tint
        self.title = title
        self.badgeText = badgeText
        self.titleTag = titleTag
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .center, spacing: 9) {
            BentoIconBadge(systemImage: systemImage, tint: tint)

            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .layoutPriority(1)
                .optionalLayoutTag(titleTag, value: title)

            if let badgeText, !badgeText.isEmpty {
                Text(badgeText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            trailing()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension BentoCardHeader where Trailing == EmptyView {
    init(
        systemImage: String,
        tint: Color,
        title: String,
        badgeText: String? = nil,
        titleTag: String? = nil
    ) {
        self.init(
            systemImage: systemImage,
            tint: tint,
            title: title,
            badgeText: badgeText,
            titleTag: titleTag,
            trailing: { EmptyView() }
        )
    }
}

/// Hairline `0.5pt` divider separating rows inside Settings & Bento cards.
struct BentoRowDivider: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06))
            .frame(height: 0.5)
    }
}

/// Unified switch row matching macOS System Settings (`13pt .regular` label, `11pt .regular .secondary` caption,
/// right-aligned `.small` native switch with zero focus ring).
struct BentoSwitchRow: View {
    let title: String
    var caption: String? = nil
    @Binding var isOn: Bool
    var rowTag: String? = nil
    var rowTagValue: String? = nil
    var labelTag: String? = nil
    var captionTag: String? = nil
    var toggleTag: String? = nil

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(SettingsTypography.rowLabel)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
                    .optionalLayoutTag(labelTag, value: title)

                if let caption, !caption.isEmpty {
                    Text(caption)
                        .font(SettingsTypography.rowCaption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                        .optionalLayoutTag(captionTag, value: caption)
                }
            }

            Spacer(minLength: 8)

            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .focusEffectDisabled()
                .optionalLayoutTag(toggleTag)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .optionalLayoutTag(rowTag, value: rowTagValue)
    }
}

/// Calm capsule telemetry/status pill shared by Built-in Core Temp, Curve live readout, and Monitor peak pills.
struct BentoMetricPill<Content: View>: View {
    var tint: Color? = nil
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let fill: Color = if let tint {
            tint.opacity(isDark ? 0.16 : 0.12)
        } else {
            isDark ? Color.white.opacity(0.07) : Color.black.opacity(0.05)
        }

        content()
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(Capsule().fill(fill))
    }
}

// MARK: - Unified Detail Page Scroll Container

/// Shared detail page scroll container keeping `PresetDetailLayout` padding, natural in-scroll
/// page headers, and overlay scrollbars identical across all 4 detail pages (`0.00pt` parity).
struct BentoDetailScrollContainer<Content: View>: View {
    var sectionSpacing: CGFloat = PresetDetailLayout.sectionSpacing
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: sectionSpacing) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, PresetDetailLayout.horizontalPadding)
            .padding(.top, PresetDetailLayout.topPadding)
            .padding(.bottom, PresetDetailLayout.bottomPadding)
            .stableOverlayScrollView()
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.automatic)
        .focusEffectDisabled()
    }
}
