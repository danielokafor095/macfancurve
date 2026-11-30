import MacFanCurveCore
import SwiftUI

/// macOS 15.7–26.x System Settings style General Settings view with natural in-scroll header,
/// external section titles, borderless-until-hover pickers, clean grouped cards, and
/// right-aligned footer push button.
struct PreferencesGeneralView: View {
    private static let fallbackShortVersion = "1.0.1"

    let viewModel: MacFanCurveViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var probeBox = ViewFrameProbeBox()

    private var startupTransitionAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.22)
    }

    private var expandRowTransition: AnyTransition {
        reduceMotion
            ? .identity
            : .asymmetric(
                insertion: .opacity.combined(with: .offset(y: -4)),
                removal: .opacity
            )
    }

    static func formattedAppVersion(infoDictionary: [String: Any]? = Bundle.main.infoDictionary) -> String {
        let shortVersion = (infoDictionary?["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let buildVersion = (infoDictionary?["CFBundleVersion"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if !shortVersion.isEmpty, !buildVersion.isEmpty, buildVersion != shortVersion {
            return MacFanCurveL10n.format("settings.footer.version_with_build", shortVersion, buildVersion)
        }
        if !shortVersion.isEmpty {
            return MacFanCurveL10n.format("settings.footer.version_only", shortVersion)
        }
        if !buildVersion.isEmpty {
            return MacFanCurveL10n.format("settings.footer.version_only", buildVersion)
        }
        return MacFanCurveL10n.format("settings.footer.version_only", fallbackShortVersion)
    }

    var body: some View {
        let _ = viewModel.languageRevision
        BentoDetailScrollContainer {
            BentoPageHeaderView(
                title: MacFanCurveL10n.string("settings.title"),
                subtitle: MacFanCurveL10n.string("settings.subtitle"),
                titleTag: "settings.title"
            )

            VStack(alignment: .leading, spacing: 14) {
                displayAndLanguageGroup
                startupGroup

                if viewModel.hasFans {
                    safetyCard
                    resetDefaultsActionRow
                }

                versionFooterRow
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(startupTransitionAnimation, value: viewModel.launchAtLoginState)
            .layoutTag("preset.card")
        }
        .background(ViewFrameProbe(box: probeBox))
    }

    // MARK: - Group 1: Display & Language

    private var displayAndLanguageGroup: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader(
                title: MacFanCurveL10n.string("settings.section.display_language"),
                tagIdentifier: "settings.section.display_language"
            )

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 12) {
                    Text(MacFanCurveL10n.string("settings.menubar.display"))
                        .font(SettingsTypography.rowLabel)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 12)

                    MacSettingsPopUpPicker(
                        options: viewModel.availableMenuBarDisplayModes,
                        titleForOption: { $0.localizedTitle },
                        selection: Binding(
                            get: { viewModel.effectiveMenuBarDisplayMode },
                            set: { mode in
                                viewModel.updatePreferences { $0.menuBarDisplayMode = mode }
                            }
                        ),
                        accessibilityLabel: MacFanCurveL10n.string("settings.menubar.display"),
                        layoutTagIdentifier: "settings.menuBarDisplayPicker.control"
                    )
                    .id("settings.menuBarDisplayPicker.\(viewModel.languageRevision)")
                }
                .padding(.vertical, 8)
                .frame(minHeight: 40)
                .layoutTag("settings.menuBarDisplayPicker", value: MacFanCurveL10n.string("settings.menubar.display"))

                BentoRowDivider()

                HStack(alignment: .center, spacing: 12) {
                    Text(MacFanCurveL10n.string("settings.language.display"))
                        .font(SettingsTypography.rowLabel)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 12)

                    MacSettingsPopUpPicker(
                        options: AppLanguagePreference.allCases,
                        titleForOption: { $0.localizedTitle },
                        selection: Binding(
                            get: { viewModel.preferences.languagePreference },
                            set: { preference in
                                viewModel.setLanguagePreference(preference)
                            }
                        ),
                        accessibilityLabel: MacFanCurveL10n.string("settings.language.display"),
                        layoutTagIdentifier: "settings.languagePicker.control"
                    )
                    .id("settings.languagePicker.\(viewModel.languageRevision)")
                }
                .padding(.vertical, 8)
                .frame(minHeight: 40)
                .layoutTag("settings.languagePicker", value: MacFanCurveL10n.string("settings.language.display"))
            }
            .padding(.horizontal, 14)
            .bentoCardChrome()
        }
    }

    // MARK: - Group 2: Startup

    private var startupGroup: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSectionHeader(
                title: MacFanCurveL10n.string("settings.section.startup"),
                tagIdentifier: "settings.section.startup"
            )

            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    BentoSwitchRow(
                        title: MacFanCurveL10n.string("settings.behavior.launch_at_login"),
                        isOn: Binding(
                            get: { viewModel.launchAtLoginState.isEnabled },
                            set: { enabled in
                                withAnimation(startupTransitionAnimation) {
                                    viewModel.toggleLaunchAtLogin(enabled)
                                }
                            }
                        ),
                        rowTag: "settings.launchAtLoginToggle",
                        rowTagValue: MacFanCurveL10n.string("settings.behavior.launch_at_login")
                    )

                    VStack(alignment: .leading, spacing: 0) {
                        if viewModel.launchAtLoginState == .requiresApproval {
                            HStack(spacing: 8) {
                                Text(MacFanCurveL10n.string("settings.behavior.login_approval_hint"))
                                    .font(SettingsTypography.rowCaption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button(MacFanCurveL10n.string("settings.behavior.open_system_settings")) {
                                    viewModel.openLoginItemsSettings()
                                }
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.capsule)
                                .controlSize(.small)
                                .focusEffectDisabled()
                                .focusable(false)
                            }
                            .padding(.top, 6)
                            .layoutTag("settings.loginApprovalHint")
                            .transition(expandRowTransition)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .clipped()
                }
                .padding(.vertical, 9)
                .frame(minHeight: 40)

                VStack(alignment: .leading, spacing: 0) {
                    if viewModel.launchAtLoginState.isEnabled {
                        VStack(alignment: .leading, spacing: 0) {
                            BentoRowDivider()

                            BentoSwitchRow(
                                title: MacFanCurveL10n.string("settings.behavior.hide_window_on_login"),
                                caption: MacFanCurveL10n.string("settings.behavior.hide_window_on_login_caption"),
                                isOn: Binding(
                                    get: { viewModel.preferences.hideWindowOnLoginLaunch },
                                    set: { enabled in
                                        viewModel.updatePreferences { $0.hideWindowOnLoginLaunch = enabled }
                                    }
                                ),
                                rowTag: "settings.hideWindowOnLoginToggle",
                                rowTagValue: MacFanCurveL10n.string("settings.behavior.hide_window_on_login"),
                                captionTag: "settings.hideWindowOnLoginCaption"
                            )
                            .padding(.vertical, 9)
                            .frame(minHeight: 40)
                        }
                        .transition(expandRowTransition)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .clipped()
            }
            .padding(.horizontal, 14)
            .clipped()
            .bentoCardChrome()
            .layoutTag("settings.card.startup")
        }
    }

    // MARK: - Group 3: Thermal Safety (Standalone Card)

    private var safetyCard: some View {
        BentoSwitchRow(
            title: MacFanCurveL10n.string("settings.behavior.restore_auto_on_quit"),
            isOn: Binding(
                get: { viewModel.preferences.restoreAutoOnQuit },
                set: { enabled in
                    viewModel.updatePreferences { $0.restoreAutoOnQuit = enabled }
                }
            ),
            rowTag: "settings.restoreAutoOnQuitToggle",
            rowTagValue: MacFanCurveL10n.string("settings.behavior.restore_auto_on_quit")
        )
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(minHeight: 40)
        .bentoCardChrome()
        .layoutTag("settings.card.safety")
    }

    // MARK: - Footer Push Action & Version

    private var resetDefaultsActionRow: some View {
        HStack {
            Spacer(minLength: 0)
            MacSettingsFooterPushButton(
                title: MacFanCurveL10n.string("settings.device.reset_defaults_button")
            ) {
                presentResetDefaultsConfirmation()
            }
            .layoutTag(
                "settings.resetDefaultsButton",
                value: MacFanCurveL10n.string("settings.device.reset_defaults_button")
            )
        }
    }

    private var versionFooterRow: some View {
        HStack {
            Spacer(minLength: 0)
            Text(Self.formattedAppVersion())
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
                .lineLimit(1)
                .layoutTag("settings.versionFooter", value: Self.formattedAppVersion())
            Spacer(minLength: 0)
        }
        .padding(.top, 2)
        .layoutTag("preset.footer")
    }

    private func presentResetDefaultsConfirmation() {
        ConfirmationAlertPresenter.presentSheet(
            title: MacFanCurveL10n.string("settings.reset_defaults.confirm_title"),
            message: MacFanCurveL10n.string("settings.reset_defaults.confirm_message"),
            confirmTitle: MacFanCurveL10n.string("settings.reset_defaults.confirm_button"),
            on: probeBox.hostWindow,
            onConfirm: {
                viewModel.resetPresetsToDefaults()
            }
        )
    }
}
