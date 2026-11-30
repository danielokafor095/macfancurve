import AppKit
import MacFanCurveCore
import SwiftUI

// MARK: - Shared Detail Layout Constants

/// Pixel-locked geometry shared by `PresetBuiltInDetailView` and `PresetCustomDetailView` so
/// switching between built-in and custom presets produces 0.0pt header, subtitle, action, or card shift.
enum PresetDetailLayout {
    static let horizontalPadding: CGFloat = 24
    static let topPadding: CGFloat = 14
    static let bottomPadding: CGFloat = 20
    static let sectionSpacing: CGFloat = 16
    static let headerSpacing: CGFloat = 3
    static let titleHeight: CGFloat = 30
    static let subtitleHeight: CGFloat = 18
    static let headerHeight: CGFloat = 51 // titleHeight (30) + headerSpacing (3) + subtitleHeight (18)
    static let actionHeight: CGFloat = 34
    static let actionMinWidth: CGFloat = 92
    static let rpmHeaderRowHeight: CGFloat = 28
}

// MARK: - Shared Header

enum PresetDetailTitleMode {
    case staticTitle(String)
    case editableTitle(
        text: String,
        placeholder: String = MacFanCurveL10n.string("preset.name.placeholder"),
        onCommit: (String) -> Void
    )
}

/// Unified `51pt` page header shared by `ThermalMonitorView` and `PreferencesGeneralView`
/// guaranteeing 0.00pt vertical/horizontal jump against built-in and custom preset pages.
struct BentoPageHeaderView<Trailing: View>: View {
    let title: String
    let subtitle: String
    var titleTag: String? = nil
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.locale) private var locale

    init(
        title: String,
        subtitle: String,
        titleTag: String? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.titleTag = titleTag
        self.trailing = trailing
    }

    var body: some View {
        let _ = locale
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: PresetDetailLayout.headerSpacing) {
                Text(title)
                    .font(.title2.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(height: PresetDetailLayout.titleHeight, alignment: .leading)
                    .optionalLayoutTag(titleTag, value: title)

                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(height: PresetDetailLayout.subtitleHeight, alignment: .leading)
                    .layoutTag("preset.header.subtitle", value: subtitle)
            }

            Spacer(minLength: 12)

            trailing()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: PresetDetailLayout.headerHeight, alignment: .center)
        .layoutTag("preset.header")
    }
}

extension BentoPageHeaderView where Trailing == EmptyView {
    init(title: String, subtitle: String, titleTag: String? = nil) {
        self.init(title: title, subtitle: subtitle, titleTag: titleTag, trailing: { EmptyView() })
    }
}

/// Shared detail header rendered identically by both built-in (`系统控制`/`全速散热`) and custom preset views.
struct PresetDetailHeaderView: View {
    let titleMode: PresetDetailTitleMode
    let subtitle: String
    let isActive: Bool
    let isApplyingCommand: Bool
    var isWaitingForSystemHandoff: Bool = false
    var hasUnsavedChanges: Bool = false
    let onApply: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: PresetDetailLayout.headerSpacing) {
                HStack(alignment: .center, spacing: 8) {
                    titleSlot

                    if hasUnsavedChanges {
                        unsavedBadge
                    }
                }
                .frame(height: PresetDetailLayout.titleHeight, alignment: .leading)

                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(height: PresetDetailLayout.subtitleHeight, alignment: .leading)
                    .layoutTag("preset.header.subtitle", value: subtitle)
            }

            Spacer(minLength: 12)

            actionSlot
                .frame(height: PresetDetailLayout.actionHeight, alignment: .center)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: PresetDetailLayout.headerHeight, alignment: .center)
        .layoutTag("preset.header")
        .animation(.snappy(duration: 0.2), value: isActive)
        .animation(.easeInOut(duration: 0.16), value: hasUnsavedChanges)
        .animation(.easeInOut(duration: 0.16), value: isWaitingForSystemHandoff)
    }

    private var unsavedBadge: some View {
        let isDark = colorScheme == .dark
        let label = MacFanCurveL10n.string("preset.unsaved.badge")

        return HStack(spacing: 4) {
            Circle()
                .fill(Color.orange)
                .frame(width: 5.5, height: 5.5)
                .accessibilityHidden(true)
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isDark ? Color.orange.opacity(0.95) : Color.orange)
                .lineLimit(1)
        }
        .padding(.horizontal, 7.5)
        .padding(.vertical, 2.5)
        .background(Capsule().fill(Color.orange.opacity(isDark ? 0.18 : 0.11)))
        .overlay(Capsule().strokeBorder(Color.orange.opacity(isDark ? 0.30 : 0.22), lineWidth: 0.5))
        .fixedSize()
        .layoutPriority(1)
        .layoutTag("preset.unsavedBadge", value: label)
        .transition(.opacity.combined(with: .scale(scale: 0.94)))
    }

    @ViewBuilder
    private var titleSlot: some View {
        switch titleMode {
        case .staticTitle(let title):
            Text(title)
                .font(.title2.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutTag("preset.header.title", value: title)
        case .editableTitle(let text, let placeholder, let onCommit):
            InlineEditableNameView(
                name: text,
                placeholder: placeholder,
                onCommit: onCommit
            )
        }
    }

    @ViewBuilder
    private var actionSlot: some View {
        if isActive {
            ActiveStatusPill()
        } else {
            Button(action: onApply) {
                if isApplyingCommand {
                    let applyingLabel = isWaitingForSystemHandoff
                        ? MacFanCurveL10n.presetApplyingWaitingHandoff
                        : MacFanCurveL10n.string("preset.action.applying")
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.mini)
                            .environment(\.colorScheme, .dark)
                            .frame(width: 12, height: 12)
                        Text(applyingLabel)
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutTag("preset.action.applyingLabel", value: applyingLabel)
                    }
                } else {
                    Text(MacFanCurveL10n.string("preset.action.apply_now"))
                        .font(.callout.weight(.medium))
                }
            }
            .buttonStyle(PrimaryCapsuleActionButtonStyle(isDisabled: isApplyingCommand))
            .focusEffectDisabled()
            .focusable(false)
            .disabled(isApplyingCommand)
        }
    }
}

/// Primary accent capsule button locked to the exact `PresetDetailLayout.actionMinWidth × actionHeight`
/// dimensions of `ActiveStatusPill` so active/inactive switches produce 0.0pt size or position delta.
private struct PrimaryCapsuleActionButtonStyle: ButtonStyle {
    let isDisabled: Bool
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .frame(
                minWidth: PresetDetailLayout.actionMinWidth,
                minHeight: PresetDetailLayout.actionHeight,
                maxHeight: PresetDetailLayout.actionHeight
            )
            .background(
                Capsule()
                    .fill(Color.accentColor)
                    .overlay(
                        Capsule()
                            .fill(Color.white.opacity(configuration.isPressed ? 0.16 : (isHovering ? 0.08 : 0)))
                    )
            )
            .opacity(isDisabled ? 0.55 : (configuration.isPressed ? 0.90 : 1.0))
            .contentShape(Capsule())
            .onHover { hovering in
                isHovering = hovering
            }
            .animation(.easeInOut(duration: 0.12), value: isHovering)
    }
}

/// Calm active status capsule locked to `PresetDetailLayout.actionHeight` (34pt) to align cleanly
/// with the `立即应用` primary action button across all preset transitions.
struct ActiveStatusPill: View {
    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        HStack(spacing: 6) {
            Circle()
                .fill(Color.green)
                .frame(width: 7, height: 7)
            Text(MacFanCurveL10n.string("preset.status.active"))
                .font(.callout.weight(.medium))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 14)
        .frame(
            minWidth: PresetDetailLayout.actionMinWidth,
            minHeight: PresetDetailLayout.actionHeight,
            maxHeight: PresetDetailLayout.actionHeight
        )
        .background(
            Capsule()
                .fill(Color.green.opacity(0.14))
        )
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Click-to-Edit Inline Preset Name (Zero Auto-Focus)

/// Calm click-to-edit preset title: renders plain `Text` at rest (never auto-focused by AppKit)
/// with subtle hover affordance and mounts a focused `TextField` only after an explicit click.
/// Commits on Return or clicking anywhere outside; cancels on Escape. Locked to `30pt` exact height.
struct InlineEditableNameView: View {
    let name: String
    let placeholder: String
    let onCommit: (String) -> Void

    @State private var isEditing = false
    @State private var draftName: String
    @State private var isHovering = false
    @State private var editorID = UUID()
    @State private var probeBox = ViewFrameProbeBox()
    @FocusState private var isFieldFocused: Bool
    @Environment(\.locale) private var locale

    init(
        name: String,
        placeholder: String = MacFanCurveL10n.string("preset.name.placeholder"),
        onCommit: @escaping (String) -> Void
    ) {
        self.name = name
        self.placeholder = placeholder
        self.onCommit = onCommit
        _draftName = State(initialValue: name)
    }

    var body: some View {
        let _ = locale
        Group {
            if isEditing {
                editingField
            } else {
                restingLabel
            }
        }
        .frame(height: PresetDetailLayout.titleHeight, alignment: .leading)
        .onChange(of: name) { _, next in
            if !isEditing {
                draftName = next
            }
        }
        .onChange(of: isFieldFocused) { previous, current in
            if previous && !current, isEditing {
                commitEditing()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            guard isEditing, let window = note.object as? NSWindow, window === probeBox.hostWindow else {
                return
            }
            commitEditing()
        }
        .onDisappear {
            OutsideClickMonitorCenter.shared.unregister(id: editorID)
        }
    }

    private var restingLabel: some View {
        Text(name)
            .font(.title2.weight(.semibold))
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 6)
            .frame(height: PresetDetailLayout.titleHeight, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHovering ? Color.primary.opacity(0.06) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        isHovering ? Color.primary.opacity(0.10) : Color.clear,
                        lineWidth: 0.5
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .padding(.leading, -6)
            .layoutTag("preset.header.title", value: name)
            .onHover { hovering in
                withAnimation(.easeInOut(duration: 0.14)) {
                    isHovering = hovering
                }
            }
            .pointerStyle(.horizontalText)
            .help(MacFanCurveL10n.string("preset.name.edit_help"))
            .onTapGesture {
                beginEditing()
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(name)
            .accessibilityHint(MacFanCurveL10n.string("preset.name.edit_help"))
            .accessibilityAction {
                beginEditing()
            }
    }

    private var editingField: some View {
        TextField(placeholder, text: $draftName)
            .font(.title2.weight(.semibold))
            .textFieldStyle(.plain)
            .focusEffectDisabled()
            .focused($isFieldFocused)
            .padding(.horizontal, 6)
            .frame(maxWidth: 260, minHeight: PresetDetailLayout.titleHeight, maxHeight: PresetDetailLayout.titleHeight, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.80), lineWidth: 1.5)
            )
            .shadow(color: Color.accentColor.opacity(0.14), radius: 3, x: 0, y: 0)
            .background(ViewFrameProbe(box: probeBox, layoutIdentifier: "preset.nameEditor"))
            .padding(.leading, -6)
            .onSubmit {
                commitEditing()
            }
            .onKeyPress(.escape) {
                cancelEditing()
                return .handled
            }
            .onExitCommand {
                cancelEditing()
            }
    }

    private func beginEditing() {
        draftName = name
        isHovering = false
        isEditing = true
        registerOutsideClickMonitor()
        isFieldFocused = true
        DispatchQueue.main.async {
            guard isEditing else { return }
            isFieldFocused = true
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
        }
    }

    private func commitEditing() {
        guard isEditing else { return }
        OutsideClickMonitorCenter.shared.unregister(id: editorID)
        let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        isEditing = false
        isFieldFocused = false
        if !trimmed.isEmpty {
            draftName = trimmed
            if trimmed != name {
                onCommit(trimmed)
            }
        } else {
            draftName = name
        }
        resignWindowFocusSafely()
    }

    private func cancelEditing() {
        guard isEditing else { return }
        OutsideClickMonitorCenter.shared.unregister(id: editorID)
        isEditing = false
        isFieldFocused = false
        draftName = name
        resignWindowFocusSafely()
    }

    private func registerOutsideClickMonitor() {
        OutsideClickMonitorCenter.shared.register(id: editorID, probeBox: probeBox) {
            commitEditing()
        }
    }

    private func resignWindowFocusSafely() {
        probeBox.resignWindowFocus()
        DispatchQueue.main.async {
            guard OutsideClickMonitorCenter.shared.activeRegistrationCount == 0 else { return }
            probeBox.resignWindowFocus()
        }
    }
}
