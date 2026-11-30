import MacFanCurveCore
import SwiftUI

/// Environment flag allowing explicit preview and automated verification of the macOS 15.7 Sequoia
/// fallback visual style while running on macOS 26.
private struct MacFanCurveForceLegacySequoiaStyleKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var macFanCurveForceLegacySequoiaStyle: Bool {
        get { self[MacFanCurveForceLegacySequoiaStyleKey.self] }
        set { self[MacFanCurveForceLegacySequoiaStyleKey.self] = newValue }
    }
}

/// Calm emergency banner displayed ONLY while thermal safety override is actively engaged.
struct ThermalOverrideBanner: View {
    let onRestoreAuto: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        HStack(spacing: 10) {
            Image(systemName: "thermometer.high")
                .foregroundStyle(.orange)
            Text(MacFanCurveL10n.string("thermal.override.banner"))
                .font(SettingsTypography.rowLabel)
                .foregroundStyle(.primary)
            Spacer()
            Button(MacFanCurveL10n.string("thermal.override.restore_auto"), action: onRestoreAuto)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .focusEffectDisabled()
                .focusable(false)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.orange.opacity(0.12))
        )
    }
}
