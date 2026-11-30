import AppKit
import MacFanCurveCore
import SwiftUI

/// Identifies a specific curve node field to open in inline editing mode (used by automated precision tests).
enum CurvePointEditField: Equatable {
    case temperature(Int)
    case rpm(Int)
}

/// Pure controllable-range bounds and integer parsing logic for curve node manual keyboard inputs.
enum CurveNodeInputLogic {
    static func tempRange(at index: Int, in curve: FanCurveSpec) -> ClosedRange<Int> {
        let points = curve.normalized().points
        guard points.indices.contains(index) else {
            return Int(FanCurvePoint.minTemperatureC)...Int(FanCurvePoint.maxTemperatureC)
        }
        let lower = index == 0
            ? Int(FanCurvePoint.minTemperatureC)
            : Int(points[index - 1].temperatureC.rounded()) + Int(FanCurveSpec.minimumTemperatureGapC)
        let upper = index == points.count - 1
            ? Int(FanCurvePoint.maxTemperatureC)
            : Int(points[index + 1].temperatureC.rounded()) - Int(FanCurveSpec.minimumTemperatureGapC)
        return min(lower, upper)...max(lower, upper)
    }

    static func rpmRange(at index: Int, in curve: FanCurveSpec, minRPM: Int, maxRPM: Int) -> ClosedRange<Int> {
        let points = curve.normalized().points
        let hwMin = min(minRPM, maxRPM)
        let hwMax = max(minRPM, maxRPM)
        guard points.indices.contains(index) else {
            return hwMin...hwMax
        }
        let lower = index == 0
            ? hwMin
            : FanCurvePoint.rpm(forPercent: points[index - 1].speedPercent, minRPM: hwMin, maxRPM: hwMax)
        let upper = index == points.count - 1
            ? hwMax
            : FanCurvePoint.rpm(forPercent: points[index + 1].speedPercent, minRPM: hwMin, maxRPM: hwMax)
        return min(lower, upper)...max(lower, upper)
    }

    static func resolveIntegerCommit(rawText: String, previousValue: Int, range: ClosedRange<Int>) -> Int {
        let fallback = min(max(previousValue, range.lowerBound), range.upperBound)
        let digits = rawText.filter(\.isNumber)
        guard let parsed = Int(digits) else { return fallback }
        return min(max(parsed, range.lowerBound), range.upperBound)
    }
}

/// Compact curve node row (`#1`–`#8`) with `-` / `+` steppers, zero-jitter click-to-edit numeric
/// temperature (`°C`) and speed (`RPM`) inputs strictly clamped to controllable neighbor/hardware bounds,
/// and a delete button triggering confirmation.
struct CurvePointRowView: View {
    let point: FanCurvePoint
    let index: Int
    let curve: FanCurveSpec
    let minRPM: Int
    let maxRPM: Int
    let isSelected: Bool
    var initiallyEditingField: CurvePointEditField? = nil
    let onSelect: () -> Void
    let onAdjustTemp: (Double) -> Void
    let onCommitTemp: (Int) -> Void
    let onAdjustRPM: (Int) -> Void
    let onCommitRPM: (Int) -> Void
    let onRequestRemove: () -> Void

    @State private var isHovering = false
    @State private var isEditingTemp: Bool
    @State private var isEditingRPM: Bool
    @Environment(\.colorScheme) private var colorScheme

    init(
        point: FanCurvePoint,
        index: Int,
        curve: FanCurveSpec,
        minRPM: Int,
        maxRPM: Int,
        isSelected: Bool,
        initiallyEditingField: CurvePointEditField? = nil,
        onSelect: @escaping () -> Void,
        onAdjustTemp: @escaping (Double) -> Void,
        onCommitTemp: @escaping (Int) -> Void,
        onAdjustRPM: @escaping (Int) -> Void,
        onCommitRPM: @escaping (Int) -> Void,
        onRequestRemove: @escaping () -> Void
    ) {
        self.point = point
        self.index = index
        self.curve = curve
        self.minRPM = minRPM
        self.maxRPM = maxRPM
        self.isSelected = isSelected
        self.initiallyEditingField = initiallyEditingField
        self.onSelect = onSelect
        self.onAdjustTemp = onAdjustTemp
        self.onCommitTemp = onCommitTemp
        self.onAdjustRPM = onAdjustRPM
        self.onCommitRPM = onCommitRPM
        self.onRequestRemove = onRequestRemove
        _isEditingTemp = State(initialValue: initiallyEditingField == .temperature(index))
        _isEditingRPM = State(initialValue: initiallyEditingField == .rpm(index))
    }

    private var isDark: Bool { colorScheme == .dark }
    private var currentTempInt: Int { Int(point.temperatureC.rounded()) }
    private var currentRPM: Int { FanCurvePoint.rpm(forPercent: point.speedPercent, minRPM: minRPM, maxRPM: maxRPM) }
    private var tempRange: ClosedRange<Int> { CurveNodeInputLogic.tempRange(at: index, in: curve) }
    private var rpmRange: ClosedRange<Int> { CurveNodeInputLogic.rpmRange(at: index, in: curve, minRPM: minRPM, maxRPM: maxRPM) }

    var body: some View {
        let rowBg: Color = isSelected
            ? Color.accentColor.opacity(isDark ? 0.14 : 0.075)
            : (isHovering ? Color.primary.opacity(isDark ? 0.04 : 0.025) : .clear)

        HStack(spacing: 10) {
            Text(MacFanCurveL10n.format("curve.points.node_badge", index + 1))
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                .monospacedDigit()
                .frame(width: 24, alignment: .leading)

            stepperCapsule(
                isFocused: isEditingTemp,
                capsuleTag: "curve.pointTempCapsule.\(index)",
                canDecrement: currentTempInt > tempRange.lowerBound,
                canIncrement: currentTempInt < tempRange.upperBound,
                decrementA11y: MacFanCurveL10n.format("curve.points.temp_decrease_a11y", index + 1),
                incrementA11y: MacFanCurveL10n.format("curve.points.temp_increase_a11y", index + 1),
                onDecrement: { onAdjustTemp(-1) },
                onIncrement: { onAdjustTemp(1) }
            ) {
                InlineCurveNumericEditor(
                    value: currentTempInt,
                    range: tempRange,
                    formattedDisplay: "\(currentTempInt)°C",
                    unitSuffix: "°C",
                    maxDigits: 3,
                    slotWidth: 50,
                    fieldWidth: 26,
                    tag: "curve.pointTempInput.\(index)",
                    helpText: MacFanCurveL10n.format("curve.points.temp_input_help", tempRange.lowerBound, tempRange.upperBound),
                    a11yLabel: MacFanCurveL10n.format("curve.points.temp_input_a11y", index + 1, tempRange.lowerBound, tempRange.upperBound),
                    isEditing: $isEditingTemp,
                    onBeginEdit: onSelect,
                    onCommit: onCommitTemp
                )
            }

            Image(systemName: "arrow.right")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.tertiary)
                .frame(width: 14, alignment: .center)
                .accessibilityHidden(true)

            stepperCapsule(
                isFocused: isEditingRPM,
                capsuleTag: "curve.pointRPMCapsule.\(index)",
                canDecrement: currentRPM > rpmRange.lowerBound,
                canIncrement: currentRPM < rpmRange.upperBound,
                decrementA11y: MacFanCurveL10n.format("curve.points.speed_decrease_a11y", index + 1),
                incrementA11y: MacFanCurveL10n.format("curve.points.speed_increase_a11y", index + 1),
                onDecrement: { onAdjustRPM(-100) },
                onIncrement: { onAdjustRPM(100) }
            ) {
                InlineCurveNumericEditor(
                    value: currentRPM,
                    range: rpmRange,
                    formattedDisplay: MacFanCurveFormat.rpm(currentRPM),
                    unitSuffix: "RPM",
                    maxDigits: 5,
                    slotWidth: 82,
                    fieldWidth: 42,
                    tag: "curve.pointRPMInput.\(index)",
                    helpText: MacFanCurveL10n.format(
                        "curve.points.rpm_input_help",
                        MacFanCurveFormat.rpmNumber(rpmRange.lowerBound),
                        MacFanCurveFormat.rpmNumber(rpmRange.upperBound)
                    ),
                    a11yLabel: MacFanCurveL10n.format(
                        "curve.points.rpm_input_a11y",
                        index + 1,
                        MacFanCurveFormat.rpmNumber(rpmRange.lowerBound),
                        MacFanCurveFormat.rpmNumber(rpmRange.upperBound)
                    ),
                    isEditing: $isEditingRPM,
                    onBeginEdit: onSelect,
                    onCommit: onCommitRPM
                )
            }

            Spacer(minLength: 6)

            Button(action: onRequestRemove) {
                Image(systemName: "minus.circle")
                    .font(.system(size: 13.5))
                    .foregroundStyle(curve.canRemovePoint ? Color.secondary : Color.secondary.opacity(0.28))
                    .frame(width: 24, height: 24)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!curve.canRemovePoint)
            .focusEffectDisabled()
            .focusable(false)
            .help(MacFanCurveL10n.string("curve.points.remove_help"))
            .accessibilityLabel(MacFanCurveL10n.format("curve.points.remove_a11y", index + 1))
            .layoutTag("curve.pointRow.delete.\(index)")
        }
        .padding(.horizontal, 6)
        .frame(height: 34)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(rowBg)
        )
        .padding(.horizontal, -6)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { isHovering = $0 }
        .layoutTag("curve.pointRow.\(index)")
    }

    private func stepperCapsule<Content: View>(
        isFocused: Bool,
        capsuleTag: String,
        canDecrement: Bool,
        canIncrement: Bool,
        decrementA11y: String,
        incrementA11y: String,
        onDecrement: @escaping () -> Void,
        onIncrement: @escaping () -> Void,
        @ViewBuilder valueContent: () -> Content
    ) -> some View {
        let restingBg: Color = isDark ? Color.white.opacity(0.075) : Color.black.opacity(0.035)
        let capsuleBg: Color = isFocused ? Color(nsColor: .textBackgroundColor) : restingBg
        let restingBorder: Color = isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.085)
        let capsuleBorder: Color = isFocused ? Color.accentColor.opacity(0.90) : restingBorder
        let borderWidth: CGFloat = isFocused ? 1.5 : 0.5
        let activeFg: Color = Color.primary.opacity(0.84)
        let disabledFg: Color = Color.primary.opacity(isDark ? 0.24 : 0.22)
        let capsuleShape = RoundedRectangle(cornerRadius: 6, style: .continuous)

        return HStack(spacing: 0) {
            Button(action: onDecrement) {
                Image(systemName: "minus").font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(canDecrement ? activeFg : disabledFg)
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(!canDecrement).focusEffectDisabled().focusable(false)
            .accessibilityLabel(decrementA11y)

            valueContent()

            Button(action: onIncrement) {
                Image(systemName: "plus").font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(canIncrement ? activeFg : disabledFg)
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(!canIncrement).focusEffectDisabled().focusable(false)
            .accessibilityLabel(incrementA11y)
        }
        .frame(height: 22)
        .background(
            capsuleShape
                .fill(capsuleBg)
                .shadow(
                    color: isFocused ? Color.accentColor.opacity(0.22) : .clear,
                    radius: 3,
                    x: 0,
                    y: 0
                )
        )
        .overlay(capsuleShape.strokeBorder(capsuleBorder, lineWidth: borderWidth))
        .layoutTag(capsuleTag)
    }
}

/// Zero-jitter inline numeric editor embedded inside a curve point stepper capsule (`22pt` exact height).
/// Renders plain text at rest with subtle hover affordance (zero auto-focus); clicking mounts a digits-only
/// `TextField` flush inside the outer stepper capsule (which carries the macOS focus border & glow) that
/// commits & clamps into `range` on Return or outside-click, and cancels cleanly on Escape.
private struct InlineCurveNumericEditor: View {
    let value: Int
    let range: ClosedRange<Int>
    let formattedDisplay: String
    let unitSuffix: String
    let maxDigits: Int
    let slotWidth: CGFloat
    let fieldWidth: CGFloat
    let tag: String
    let helpText: String
    let a11yLabel: String
    let onBeginEdit: () -> Void
    let onCommit: (Int) -> Void

    @Binding var isEditing: Bool
    @State private var draftText: String
    @State private var isHovering = false
    @State private var editorID = UUID()
    @State private var probeBox = ViewFrameProbeBox()
    @FocusState private var isFieldFocused: Bool

    init(
        value: Int,
        range: ClosedRange<Int>,
        formattedDisplay: String,
        unitSuffix: String,
        maxDigits: Int,
        slotWidth: CGFloat,
        fieldWidth: CGFloat,
        tag: String,
        helpText: String,
        a11yLabel: String,
        isEditing: Binding<Bool>,
        onBeginEdit: @escaping () -> Void,
        onCommit: @escaping (Int) -> Void
    ) {
        self.value = value
        self.range = range
        self.formattedDisplay = formattedDisplay
        self.unitSuffix = unitSuffix
        self.maxDigits = maxDigits
        self.slotWidth = slotWidth
        self.fieldWidth = fieldWidth
        self.tag = tag
        self.helpText = helpText
        self.a11yLabel = a11yLabel
        self.onBeginEdit = onBeginEdit
        self.onCommit = onCommit
        _isEditing = isEditing
        _draftText = State(initialValue: "\(value)")
    }

    var body: some View {
        Group {
            if isEditing {
                editingField
            } else {
                restingButton
            }
        }
        .frame(width: slotWidth, height: 22, alignment: .center)
        .layoutTag(tag)
        .onAppear {
            if isEditing {
                registerOutsideClickMonitor()
            }
        }
        .onChange(of: value) { _, next in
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

    private var restingButton: some View {
        Button {
            beginEditing()
        } label: {
            Text(formattedDisplay)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.primary)
                .monospacedDigit()
                .contentTransition(.identity)
                .lineLimit(1)
                .frame(width: slotWidth, height: 22, alignment: .center)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isHovering ? Color.primary.opacity(0.08) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .focusable(false)
        .onHover { isHovering = $0 }
        .pointerStyle(.horizontalText)
        .help(helpText)
        .accessibilityLabel(a11yLabel)
    }

    private var editingField: some View {
        HStack(spacing: unitSuffix == "°C" ? 1 : 2) {
            TextField("", text: $draftText)
                .textFieldStyle(.plain)
                .focusEffectDisabled()
                .font(.system(size: 11.5, weight: .medium))
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: fieldWidth)
                .focused($isFieldFocused)
                .onChange(of: draftText) { _, next in
                    let sanitized = InlineRPMEditorLogic.sanitizeInput(next, maxLength: maxDigits)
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

            Text(unitSuffix)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        .frame(width: slotWidth, height: 22, alignment: .center)
        .background(ViewFrameProbe(box: probeBox, layoutIdentifier: "\(tag).editor"))
    }

    private func beginEditing() {
        onBeginEdit()
        draftText = "\(value)"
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
        let resolved = CurveNodeInputLogic.resolveIntegerCommit(
            rawText: draftText,
            previousValue: value,
            range: range
        )
        isEditing = false
        isFieldFocused = false
        draftText = "\(resolved)"
        if resolved != value {
            onCommit(resolved)
        }
        resignWindowFocusSafely()
    }

    private func cancelEditing() {
        guard isEditing else { return }
        OutsideClickMonitorCenter.shared.unregister(id: editorID)
        isEditing = false
        isFieldFocused = false
        draftText = "\(value)"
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
