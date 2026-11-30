import AppKit
import MacFanCurveCore
import SwiftUI

/// Pure parsing and clamping rules for inline RPM editing, shared by UI and automated verification.
enum InlineRPMEditorLogic {
    static func sanitizeInput(_ raw: String, maxLength: Int = 5) -> String {
        String(raw.filter(\.isNumber).prefix(maxLength))
    }

    static func resolveCommit(rawText: String, previousRPM: Int, minRPM: Int, maxRPM: Int) -> Int {
        let clampedFallback = min(max(previousRPM, minRPM), maxRPM)
        let digits = rawText.filter(\.isNumber)
        guard let parsed = Int(digits) else {
            return clampedFallback
        }
        return min(max(parsed, minRPM), maxRPM)
    }
}

/// Click-to-edit inline speed readout (`4,650 RPM`) placed at the top-right above each slider.
/// Displays crisp tabular figures at rest; clicking edits digits in place inside an exact
/// fixed `28pt` height (0.0pt shift); Return or clicking anywhere outside commits & blurs; Escape cancels.
struct InlineEditableRPMView: View {
    let rpm: Int
    let minRPM: Int
    let maxRPM: Int
    let onCommit: (Int) -> Void

    @State private var isEditing: Bool
    @State private var draftText: String
    @State private var isHovering = false
    @State private var editorID = UUID()
    @State private var probeBox = ViewFrameProbeBox()
    @FocusState private var isFieldFocused: Bool

    init(
        rpm: Int,
        minRPM: Int,
        maxRPM: Int,
        initiallyEditing: Bool = false,
        onCommit: @escaping (Int) -> Void
    ) {
        self.rpm = rpm
        self.minRPM = minRPM
        self.maxRPM = maxRPM
        self.onCommit = onCommit
        _isEditing = State(initialValue: initiallyEditing)
        _draftText = State(initialValue: "\(rpm)")
    }

    var body: some View {
        Group {
            if isEditing {
                editingField
            } else {
                displayButton
            }
        }
        .frame(height: PresetDetailLayout.rpmHeaderRowHeight, alignment: .center)
        .onAppear {
            if isEditing {
                registerOutsideClickMonitor()
            }
        }
        .onChange(of: rpm) { _, next in
            if !isEditing {
                draftText = "\(next)"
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

    private var displayButton: some View {
        Button {
            beginEditing()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(MacFanCurveFormat.rpmNumber(rpm))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.primary)
                    .monospacedDigit()
                    .contentTransition(.identity)
                Text("RPM")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            .padding(.horizontal, 8)
            .frame(height: PresetDetailLayout.rpmHeaderRowHeight, alignment: .center)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHovering ? Color.primary.opacity(0.08) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        isHovering ? Color.primary.opacity(0.14) : Color.clear,
                        lineWidth: 0.5
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .focusable(false)
        .padding(.trailing, -8)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHovering = hovering
            }
        }
        .pointerStyle(.horizontalText)
        .help(MacFanCurveL10n.string("preset.target_rpm.edit_help"))
        .accessibilityLabel(MacFanCurveL10n.format("preset.target_rpm.a11y_label", MacFanCurveFormat.rpm(rpm)))
        .accessibilityHint(MacFanCurveL10n.string("preset.target_rpm.a11y_hint"))
    }

    private var editingField: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            TextField("", text: $draftText)
                .textFieldStyle(.plain)
                .focusEffectDisabled()
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 52)
                .focused($isFieldFocused)
                .onChange(of: draftText) { _, next in
                    let sanitized = InlineRPMEditorLogic.sanitizeInput(next, maxLength: 5)
                    if sanitized != next {
                        draftText = sanitized
                    }
                }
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

            Text("RPM")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        .padding(.horizontal, 8)
        .frame(height: PresetDetailLayout.rpmHeaderRowHeight, alignment: .center)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.85), lineWidth: 1.5)
        )
        .shadow(color: Color.accentColor.opacity(0.18), radius: 3, x: 0, y: 0)
        .background(ViewFrameProbe(box: probeBox, layoutIdentifier: "preset.rpmEditor"))
        .padding(.trailing, -8)
    }

    private func beginEditing() {
        draftText = "\(rpm)"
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
        let resolved = InlineRPMEditorLogic.resolveCommit(
            rawText: draftText,
            previousRPM: rpm,
            minRPM: minRPM,
            maxRPM: maxRPM
        )
        isEditing = false
        isFieldFocused = false
        draftText = "\(resolved)"
        if resolved != rpm {
            onCommit(resolved)
        }
        resignWindowFocusSafely()
    }

    private func cancelEditing() {
        guard isEditing else { return }
        OutsideClickMonitorCenter.shared.unregister(id: editorID)
        isEditing = false
        isFieldFocused = false
        draftText = "\(rpm)"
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

/// Multi-fan sync toggle module placed ABOVE the RPM slider(s) inside the Fixed Speed Bento card,
/// sharing `BentoSwitchRow` grammar with Curve auto-stop and General Settings.
struct LinkedFansSwitchRow: View {
    let title: String
    let caption: String
    @Binding var isLinked: Bool

    var body: some View {
        BentoSwitchRow(
            title: title,
            caption: caption,
            isOn: $isLinked,
            rowTag: "preset.linkedSwitch",
            labelTag: "preset.linkedSwitch.label",
            captionTag: "preset.linkedSwitch.caption",
            toggleTag: "preset.linkedSwitch.toggle"
        )
    }
}

/// Hardware-aligned RPM slider with understated min/max scale labels pinned directly beneath track endpoints.
private struct RPMSliderWithScaleView: View {
    let rpm: Int
    let minRPM: Int
    let maxRPM: Int
    let onSlide: (Int) -> Void
    let onSlideEnd: () -> Void

    private var safeMaxRPM: Int { max(minRPM + 100, maxRPM) }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Slider(
                value: Binding(
                    get: { Double(min(max(rpm, minRPM), safeMaxRPM)) },
                    set: { onSlide(LinkedSpeedControlView.snapRPM($0, minRPM: minRPM, maxRPM: maxRPM)) }
                ),
                in: Double(minRPM)...Double(safeMaxRPM),
                onEditingChanged: { editing in
                    if !editing { onSlideEnd() }
                }
            )
            .labelsHidden()
            .focusEffectDisabled()

            HStack {
                Text(MacFanCurveFormat.rpm(minRPM))
                    .layoutTag("preset.rpmScale.min")
                Spacer(minLength: 8)
                Text(MacFanCurveFormat.rpm(maxRPM))
                    .layoutTag("preset.rpmScale.max")
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.tertiary)
            .monospacedDigit()
            .lineLimit(1)
            .layoutTag("preset.rpmScale")
        }
    }
}

/// Clean linked fan speed control: unified fixed-height header row (`目标转速` + inline editable RPM)
/// above a hardware-bounded slider with aligned min/max RPM scale labels.
struct LinkedSpeedControlView: View {
    let rpm: Int
    let minRPM: Int
    let maxRPM: Int
    var initiallyEditingRPM: Bool = false
    let onSlide: (Int) -> Void
    let onSlideEnd: () -> Void
    let onCommitRPM: (Int) -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Text(MacFanCurveL10n.string("preset.target_rpm.label"))
                    .font(SettingsTypography.rowLabel)
                    .foregroundStyle(.primary)

                Spacer()

                InlineEditableRPMView(
                    rpm: rpm,
                    minRPM: minRPM,
                    maxRPM: maxRPM,
                    initiallyEditing: initiallyEditingRPM,
                    onCommit: onCommitRPM
                )
            }
            .frame(height: PresetDetailLayout.rpmHeaderRowHeight)
            .layoutTag("preset.rpmRow")

            RPMSliderWithScaleView(
                rpm: rpm,
                minRPM: minRPM,
                maxRPM: maxRPM,
                onSlide: onSlide,
                onSlideEnd: onSlideEnd
            )
        }
    }

    static func snapRPM(_ value: Double, minRPM: Int, maxRPM: Int) -> Int {
        let raw = Int(value.rounded())
        if raw <= minRPM + 25 { return minRPM }
        if raw >= maxRPM - 25 { return maxRPM }
        let snapped = Int((Double(raw) / 50.0).rounded()) * 50
        return min(max(snapped, minRPM), maxRPM)
    }
}

/// Clean independent per-fan speed control: fixed-height fan title + inline editable RPM
/// above a hardware-bounded slider with aligned min/max RPM scale labels.
struct IndependentFanRowView: View {
    let range: FanHardwareRange
    let rpm: Int
    var initiallyEditingRPM: Bool = false
    var compact: Bool = false
    let onSlide: (Int) -> Void
    let onSlideEnd: () -> Void
    let onCommitRPM: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 3 : 10) {
            HStack(alignment: .center) {
                Text(range.name)
                    .font(SettingsTypography.rowLabel)
                    .foregroundStyle(.primary)

                Spacer()

                InlineEditableRPMView(
                    rpm: rpm,
                    minRPM: range.minRPM,
                    maxRPM: range.maxRPM,
                    initiallyEditing: initiallyEditingRPM,
                    onCommit: onCommitRPM
                )
            }
            .frame(height: PresetDetailLayout.rpmHeaderRowHeight)
            .layoutTag("preset.rpmRow")

            RPMSliderWithScaleView(
                rpm: rpm,
                minRPM: range.minRPM,
                maxRPM: range.maxRPM,
                onSlide: onSlide,
                onSlideEnd: onSlideEnd
            )
        }
    }
}
