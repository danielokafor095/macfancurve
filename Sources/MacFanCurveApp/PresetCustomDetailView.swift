import AppKit
import MacFanCurveCore
import SwiftUI

/// Inline direct editor for a custom fan speed configuration supporting both BIOS-style
/// dynamic Thermal Curves (`温控曲线`) and Fixed Speed (`固定转速`) strictly in RPM.
/// All edits mutate the ViewModel's in-memory `CustomPresetDraft` (preserving Curve & Fixed
/// drafts independently across mode switches) until explicitly saved or applied.
struct PresetCustomDetailView: View {
    let viewModel: MacFanCurveViewModel
    let preset: FanPreset
    let initiallyEditingRPM: Bool
    let initiallyEditingCurveField: CurvePointEditField?

    @State private var selectedCurvePointID: UUID?
    @State private var probeBox = ViewFrameProbeBox()
    @Environment(\.locale) private var locale

    init(
        viewModel: MacFanCurveViewModel,
        preset: FanPreset,
        initiallyEditingRPM: Bool = false,
        initiallyEditingCurveField: CurvePointEditField? = nil
    ) {
        self.viewModel = viewModel
        self.preset = preset
        self.initiallyEditingRPM = initiallyEditingRPM
        self.initiallyEditingCurveField = initiallyEditingCurveField

        let initialDraft = viewModel.draftForCustomPreset(preset)
        let initialSelectedPointID: UUID? = switch initiallyEditingCurveField {
        case .temperature(let idx), .rpm(let idx):
            initialDraft.curveSpec.points.indices.contains(idx) ? initialDraft.curveSpec.points[idx].id : nil
        case nil:
            nil
        }
        _selectedCurvePointID = State(initialValue: initialSelectedPointID)
    }

    private var profile: HardwareProfile { viewModel.hardwareProfile }
    private var hasMultipleFans: Bool { profile.hasMultipleFans }
    private var currentPreset: FanPreset { viewModel.preset(for: preset.id) ?? preset }
    private var draft: CustomPresetDraft { viewModel.draftForCustomPreset(currentPreset) }
    private var isCurveMode: Bool { draft.isCurveMode }
    private var curveSpec: FanCurveSpec { draft.curveSpec.normalized() }
    private var isActive: Bool { viewModel.activePresetID == preset.id }

    private var hasUnsavedChanges: Bool {
        viewModel.activeCustomDraft?.presetID == currentPreset.id
            && viewModel.activeCustomDraft?.isDirty(comparedTo: currentPreset) == true
    }

    private var displayedTitle: String {
        if hasUnsavedChanges {
            return draft.name
        }
        return currentPreset.localizedDisplayName
    }

    private var isLinked: Bool {
        guard hasMultipleFans else { return true }
        switch draft.fixedTargetSpec {
        case .linked: return true
        case .perFan: return false
        }
    }

    private var linkedRPM: Int {
        switch draft.fixedTargetSpec {
        case .linked(let rpm):
            return min(max(rpm, profile.commonMinRPM), profile.commonMaxRPM)
        case .perFan(let map):
            let primaryIndex = profile.fanRanges.first?.index ?? 0
            let raw = map[primaryIndex] ?? profile.commonMinRPM
            return min(max(raw, profile.commonMinRPM), profile.commonMaxRPM)
        }
    }

    private func perFanRPM(for range: FanHardwareRange) -> Int {
        switch draft.fixedTargetSpec {
        case .linked(let rpm):
            return range.clamp(rpm)
        case .perFan(let map):
            return range.clamp(map[range.index] ?? linkedRPM)
        }
    }

    static func linkedSwitchTitle(forFanCount fanCount: Int) -> String {
        fanCount == 2
            ? MacFanCurveL10n.string("preset.fixed.link_dual_checkbox")
            : MacFanCurveL10n.format("preset.fixed.link_multi_checkbox", fanCount)
    }

    static func linkedSwitchCaption(forFanCount fanCount: Int, isLinked: Bool) -> String {
        if fanCount == 2 {
            return isLinked
                ? MacFanCurveL10n.string("preset.linked_switch.caption_dual_linked")
                : MacFanCurveL10n.string("preset.linked_switch.caption_dual_independent")
        }
        return isLinked
            ? MacFanCurveL10n.format("preset.linked_switch.caption_multi_linked_format", fanCount)
            : MacFanCurveL10n.string("preset.linked_switch.caption_multi_independent")
    }

    private var subtitleText: String {
        if isCurveMode {
            return MacFanCurveL10n.curveSubtitle(for: curveSpec.sensorSource)
        }
        if !hasMultipleFans {
            return MacFanCurveL10n.string("preset.custom.subtitle.single")
        }
        if profile.fanCount == 2 {
            return isLinked
                ? MacFanCurveL10n.string("preset.custom.subtitle.dual_linked")
                : MacFanCurveL10n.string("preset.custom.subtitle.dual_independent")
        }
        return isLinked
            ? MacFanCurveL10n.string("preset.custom.subtitle.multi_linked")
            : MacFanCurveL10n.string("preset.custom.subtitle.multi_independent")
    }

    private var isCompactMultiFanLayout: Bool {
        !isCurveMode && !isLinked && profile.fanCount >= 3
    }

    var body: some View {
        let _ = (viewModel.languageRevision, locale)
        BentoDetailScrollContainer {
            PresetDetailHeaderView(
                titleMode: .editableTitle(
                    text: displayedTitle,
                    onCommit: { trimmed in
                        guard trimmed != displayedTitle else { return }
                        viewModel.mutateActiveDraft(for: currentPreset, recordUndo: true) { next in
                            next.name = trimmed
                        }
                    }
                ),
                subtitle: subtitleText,
                isActive: isActive,
                isApplyingCommand: viewModel.isApplyingCommand,
                isWaitingForSystemHandoff: viewModel.isWaitingForSystemHandoff,
                hasUnsavedChanges: hasUnsavedChanges,
                onApply: applyCurrentConfig
            )

            if viewModel.isThermalOverrideActive {
                ThermalOverrideBanner {
                    viewModel.dismissThermalOverride()
                }
            }

            configurationModules

            VStack(alignment: .leading, spacing: SettingsMetrics.groupSpacing) {
                deletePresetActionRow
                footerRow
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(ViewFrameProbe(box: probeBox))
        .onAppear {
            viewModel.ensureActiveDraft(for: currentPreset)
        }
        .onChange(of: preset.id) { _, _ in
            viewModel.ensureActiveDraft(for: currentPreset)
        }
        .onChange(of: curveSpec.points.map(\.id)) { _, ids in
            if let selectedID = selectedCurvePointID, !ids.contains(selectedID) {
                selectedCurvePointID = nil
            }
        }
    }

    // MARK: - Unified macOS System Settings Configuration Stack

    private var configurationModules: some View {
        VStack(alignment: .leading, spacing: BentoMetrics.cardSpacing) {
            modePickerCard

            if isCurveMode {
                ThermalCurveEditorView(
                    curve: curveSpec,
                    hardwareProfile: profile,
                    liveTelemetry: viewModel.liveTelemetry,
                    isPresetActive: isActive,
                    selectedPointID: $selectedCurvePointID,
                    initiallyEditingField: initiallyEditingCurveField,
                    onChange: { updated in
                        handleCurveDragChange(updated)
                    },
                    onCommit: { updated in
                        handleCurveCommit(updated)
                    }
                )
            } else {
                fixedSpeedCard
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .layoutTag("preset.card")
    }

    // MARK: - Card 1: Control Mode Dropdown Card

    private var modePickerCard: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(MacFanCurveL10n.string("preset.mode.label"))
                .font(SettingsTypography.rowLabel)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .layoutTag("preset.modeLabel", value: MacFanCurveL10n.string("preset.mode.label"))

            Spacer(minLength: 12)

            MacSettingsPopUpPicker(
                options: [true, false],
                titleForOption: { isCurve in
                    isCurve
                        ? MacFanCurveL10n.string("preset.mode.curve")
                        : MacFanCurveL10n.string("preset.mode.fixed")
                },
                selection: Binding(
                    get: { isCurveMode },
                    set: { nextIsCurve in
                        switchPresetMode(toCurve: nextIsCurve)
                    }
                ),
                accessibilityLabel: MacFanCurveL10n.string("preset.mode.a11y_label"),
                layoutTagIdentifier: "preset.modePicker"
            )
            .id("preset.modePicker.\(viewModel.languageRevision)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minHeight: 40)
        .bentoCardChrome()
        .layoutTag("preset.modeCard")
    }

    // MARK: - Fixed Speed Settings Card (Switch ABOVE Sliders, Zero Card Header)

    private var fixedSpeedCard: some View {
        VStack(alignment: .leading, spacing: isCompactMultiFanLayout ? 8 : 12) {
            if hasMultipleFans {
                LinkedFansSwitchRow(
                    title: Self.linkedSwitchTitle(forFanCount: profile.fanCount),
                    caption: Self.linkedSwitchCaption(forFanCount: profile.fanCount, isLinked: isLinked),
                    isLinked: Binding(
                        get: { isLinked },
                        set: { next in
                            withAnimation(.snappy(duration: 0.2)) {
                                switchFixedControlMode(linked: next)
                            }
                        }
                    )
                )

                BentoRowDivider()
            }

            if isLinked || !hasMultipleFans {
                LinkedSpeedControlView(
                    rpm: linkedRPM,
                    minRPM: profile.commonMinRPM,
                    maxRPM: profile.commonMaxRPM,
                    initiallyEditingRPM: initiallyEditingRPM,
                    onSlide: { handleLinkedRPMSlide($0) },
                    onSlideEnd: { commitPendingSliderDrag() },
                    onCommitRPM: { handleLinkedRPMCommit($0) }
                )
            } else {
                VStack(alignment: .leading, spacing: isCompactMultiFanLayout ? 7 : 12) {
                    ForEach(Array(profile.fanRanges.enumerated()), id: \.element.index) { offset, range in
                        if offset > 0 {
                            BentoRowDivider()
                        }
                        IndependentFanRowView(
                            range: range,
                            rpm: perFanRPM(for: range),
                            initiallyEditingRPM: initiallyEditingRPM && offset == 0,
                            compact: isCompactMultiFanLayout,
                            onSlide: { handlePerFanRPMSlide($0, for: range) },
                            onSlideEnd: { commitPendingSliderDrag() },
                            onCommitRPM: { handlePerFanRPMCommit($0, for: range) }
                        )
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, isCompactMultiFanLayout ? 10 : 12)
        .bentoCardChrome()
        .layoutTag("fixed.card.speed")
    }

    // MARK: - Footer Push Action & Safe Range

    private var deletePresetActionRow: some View {
        let deleteTitle = MacFanCurveL10n.string("preset.action.delete_preset")
        return HStack {
            Spacer(minLength: 0)
            MacSettingsFooterPushButton(
                title: deleteTitle,
                role: .destructive
            ) {
                presentDeleteConfirmation()
            }
            .layoutTag("preset.deleteButton", value: deleteTitle)
        }
    }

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

    private func presentDeleteConfirmation() {
        ConfirmationAlertPresenter.presentSheet(
            title: MacFanCurveL10n.format("preset.delete.confirm_title", displayedTitle),
            message: MacFanCurveL10n.string("preset.delete.confirm_message"),
            confirmTitle: MacFanCurveL10n.string("preset.delete.confirm_button"),
            on: probeBox.hostWindow,
            onConfirm: {
                withAnimation(.snappy(duration: 0.22)) {
                    viewModel.deletePreset(currentPreset)
                }
            }
        )
    }

    // MARK: - Non-Destructive Draft Mutations

    private func switchPresetMode(toCurve nextIsCurve: Bool) {
        guard nextIsCurve != isCurveMode else { return }
        NSApp.keyWindow?.makeFirstResponder(nil)
        viewModel.mutateActiveDraft(for: currentPreset, recordUndo: true) { next in
            next.isCurveMode = nextIsCurve
        }
    }

    private func handleCurveDragChange(_ updated: FanCurveSpec) {
        let normalized = updated.normalized()
        viewModel.mutateActiveDraft(for: currentPreset, recordUndo: false) { next in
            next.curveSpec = normalized
        }
    }

    private func handleCurveCommit(_ updated: FanCurveSpec) {
        let normalized = updated.normalized()
        viewModel.mutateActiveDraft(for: currentPreset, recordUndo: true) { next in
            next.curveSpec = normalized
        }
    }

    private func switchFixedControlMode(linked: Bool) {
        viewModel.mutateActiveDraft(for: currentPreset, recordUndo: true) { next in
            if linked || !hasMultipleFans {
                let targetRPM: Int = switch next.fixedTargetSpec {
                case .linked(let rpm):
                    min(max(rpm, profile.commonMinRPM), profile.commonMaxRPM)
                case .perFan(let map):
                    min(
                        max(map[profile.fanRanges.first?.index ?? 0] ?? profile.commonMinRPM, profile.commonMinRPM),
                        profile.commonMaxRPM
                    )
                }
                next.fixedTargetSpec = .linked(rpm: targetRPM)
            } else {
                var map: [Int: Int] = [:]
                let seedRPM: Int = switch next.fixedTargetSpec {
                case .linked(let rpm): rpm
                case .perFan(let existing): existing[profile.fanRanges.first?.index ?? 0] ?? profile.commonMinRPM
                }
                for range in profile.fanRanges {
                    if case .perFan(let existing) = next.fixedTargetSpec, let value = existing[range.index] {
                        map[range.index] = range.clamp(value)
                    } else {
                        map[range.index] = range.clamp(seedRPM)
                    }
                }
                next.fixedTargetSpec = .perFan(map)
            }
        }
    }

    private func handleLinkedRPMSlide(_ value: Int) {
        let clamped = min(max(value, profile.commonMinRPM), profile.commonMaxRPM)
        viewModel.mutateActiveDraft(for: currentPreset, recordUndo: false) { next in
            next.fixedTargetSpec = .linked(rpm: clamped)
        }
    }

    private func handleLinkedRPMCommit(_ value: Int) {
        let clamped = min(max(value, profile.commonMinRPM), profile.commonMaxRPM)
        viewModel.mutateActiveDraft(for: currentPreset, recordUndo: true) { next in
            next.fixedTargetSpec = .linked(rpm: clamped)
        }
    }

    private func handlePerFanRPMSlide(_ value: Int, for range: FanHardwareRange) {
        let clamped = range.clamp(value)
        viewModel.mutateActiveDraft(for: currentPreset, recordUndo: false) { next in
            var map = resolvedPerFanMap(from: next.fixedTargetSpec)
            map[range.index] = clamped
            next.fixedTargetSpec = .perFan(map)
        }
    }

    private func handlePerFanRPMCommit(_ value: Int, for range: FanHardwareRange) {
        let clamped = range.clamp(value)
        viewModel.mutateActiveDraft(for: currentPreset, recordUndo: true) { next in
            var map = resolvedPerFanMap(from: next.fixedTargetSpec)
            map[range.index] = clamped
            next.fixedTargetSpec = .perFan(map)
        }
    }

    private func commitPendingSliderDrag() {
        viewModel.mutateActiveDraft(for: currentPreset, recordUndo: true) { _ in }
    }

    private func resolvedPerFanMap(from spec: FanTargetSpec) -> [Int: Int] {
        switch spec {
        case .perFan(let existing):
            var map: [Int: Int] = [:]
            for range in profile.fanRanges {
                map[range.index] = range.clamp(existing[range.index] ?? range.minRPM)
            }
            return map
        case .linked(let rpm):
            return Dictionary(uniqueKeysWithValues: profile.fanRanges.map { ($0.index, $0.clamp(rpm)) })
        }
    }

    private func applyCurrentConfig() {
        OutsideClickMonitorCenter.shared.commitAllActiveEditors()
        NSApp.keyWindow?.makeFirstResponder(nil)
        if hasUnsavedChanges {
            _ = viewModel.saveActiveDraft(andActivate: true)
        } else {
            viewModel.activatePreset(currentPreset)
        }
    }
}
