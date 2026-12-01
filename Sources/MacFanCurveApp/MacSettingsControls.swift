import AppKit
import SwiftUI

// MARK: - macOS System Settings Borderless-Until-Hover PopUp Picker

/// Native macOS 26 System Settings borderless-until-hover dropdown control:
/// completely transparent at rest with a circular `↕` indicator badge, revealing a subtle
/// rounded pill on hover, backed by a real transparent-cell `NSPopUpButton` for native `NSMenu`
/// popup behavior, checkmarks, zero focus ring, and synchronous headless menu inspection.
struct MacSettingsPopUpPicker<Value: Hashable>: View {
    let options: [Value]
    let titleForOption: (Value) -> String
    @Binding var selection: Value
    let accessibilityLabel: String
    var layoutTagIdentifier: String? = nil
    var controlSize: ControlSize = .regular

    @State private var isHovering = false
    @Environment(\.colorScheme) private var colorScheme

    private var selectedTitle: String {
        titleForOption(selection)
    }

    var body: some View {
        let isDark = colorScheme == .dark
        let isSmall = controlSize == .small
        let badgeSize: CGFloat = isSmall ? 16 : 18
        let chevronSize: CGFloat = isSmall ? 7.5 : 8.5
        let surfaceTint = isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.065)

        HStack(spacing: 6) {
            Text(selectedTitle)
                .font(isSmall ? .system(size: 12, weight: .regular) : SettingsTypography.rowValue)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            ZStack {
                Circle()
                    .fill(surfaceTint)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: chevronSize, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(width: badgeSize, height: badgeSize)
            .accessibilityHidden(true)
        }
        .padding(.leading, isSmall ? 7 : 8)
        .padding(.trailing, isSmall ? 4 : 5)
        .padding(.vertical, isSmall ? 3 : 4)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHovering ? surfaceTint : Color.clear)
        )
        .animation(.easeInOut(duration: 0.12), value: isHovering)
        .overlay(
            MacSettingsPopUpOverlay(
                options: options,
                titles: options.map(titleForOption),
                selection: $selection,
                accessibilityLabel: accessibilityLabel,
                onHoverChange: { hovering in
                    isHovering = hovering
                }
            )
        )
        .fixedSize()
        .optionalLayoutTag(layoutTagIdentifier, value: selectedTitle)
    }
}

private struct MacSettingsPopUpOverlay<Value: Hashable>: NSViewRepresentable {
    let options: [Value]
    let titles: [String]
    @Binding var selection: Value
    let accessibilityLabel: String
    let onHoverChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(options: options, selection: $selection)
    }

    func makeNSView(context: Context) -> HoverTrackingPopUpButton {
        let popUp = HoverTrackingPopUpButton(frame: .zero, pullsDown: false)
        popUp.isBordered = false
        popUp.focusRingType = .none
        popUp.refusesFirstResponder = true
        popUp.autoenablesItems = false
        if let popUpCell = popUp.cell as? NSPopUpButtonCell {
            popUpCell.altersStateOfSelectedItem = true
            popUpCell.usesItemFromMenu = true
        }
        popUp.target = context.coordinator
        popUp.action = #selector(Coordinator.handleSelectionChanged(_:))
        popUp.onHoverChange = onHoverChange
        syncPopUp(popUp)
        return popUp
    }

    func updateNSView(_ nsView: HoverTrackingPopUpButton, context: Context) {
        context.coordinator.options = options
        context.coordinator.selection = $selection
        nsView.onHoverChange = onHoverChange
        syncPopUp(nsView)
    }

    private func syncPopUp(_ popUp: HoverTrackingPopUpButton) {
        if popUp.accessibilityLabel() != accessibilityLabel {
            popUp.setAccessibilityLabel(accessibilityLabel)
        }
        let existingItems = popUp.menu?.items ?? []
        let existingTitles = existingItems.map(\.title)
        let rebuiltMenu = existingTitles != titles
            || existingItems.contains { $0.action == nil }
        if rebuiltMenu {
            if let popUpCell = popUp.cell as? NSPopUpButtonCell {
                popUpCell.altersStateOfSelectedItem = true
                popUpCell.usesItemFromMenu = true
            }
            popUp.removeAllItems()
            for (index, title) in titles.enumerated() {
                popUp.addItem(withTitle: title)
                popUp.lastItem?.tag = index
                popUp.lastItem?.isEnabled = true
            }
        }
        let selectedIndex = options.firstIndex(of: selection) ?? -1
        let needsSelectionSync = rebuiltMenu
            || popUp.expectedSelectedIndex != selectedIndex
            || popUp.indexOfSelectedItem != selectedIndex
        popUp.expectedSelectedIndex = selectedIndex
        if needsSelectionSync {
            popUp.applySelectedIndexState()
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var options: [Value]
        var selection: Binding<Value>

        init(options: [Value], selection: Binding<Value>) {
            self.options = options
            self.selection = selection
        }

        @objc func handleSelectionChanged(_ sender: NSPopUpButton) {
            let index = sender.indexOfSelectedItem
            guard options.indices.contains(index) else { return }
            if let popUp = sender as? HoverTrackingPopUpButton {
                popUp.expectedSelectedIndex = index
                popUp.applySelectedIndexState()
            }
            let next = options[index]
            if selection.wrappedValue != next {
                selection.wrappedValue = next
            }
        }
    }
}

private final class TransparentPopUpButtonCell: NSPopUpButtonCell {
    override func drawBezel(withFrame frame: NSRect, in controlView: NSView) {}
    override func drawTitle(_ title: NSAttributedString, withFrame frame: NSRect, in controlView: NSView) -> NSRect { .zero }
    override func drawImage(_ image: NSImage, withFrame frame: NSRect, in controlView: NSView) {}
    override func drawBorderAndBackground(withFrame cellFrame: NSRect, in controlView: NSView) {}
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {}
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {}
    override func drawFocusRingMask(withFrame cellFrame: NSRect, in controlView: NSView) {}
}

final class HoverTrackingPopUpButton: NSPopUpButton {
    var onHoverChange: ((Bool) -> Void)?
    var expectedSelectedIndex: Int = -1
    private var hoverTrackingArea: NSTrackingArea?

    override class var cellClass: AnyClass? {
        get { TransparentPopUpButtonCell.self }
        set {}
    }

    override init(frame buttonFrame: NSRect, pullsDown flag: Bool) {
        super.init(frame: buttonFrame, pullsDown: flag)
        if !(cell is TransparentPopUpButtonCell) {
            cell = TransparentPopUpButtonCell(textCell: "", pullsDown: flag)
        }
        isBordered = false
        focusRingType = .none
        refusesFirstResponder = true
        if let popUpCell = cell as? NSPopUpButtonCell {
            popUpCell.altersStateOfSelectedItem = true
            popUpCell.usesItemFromMenu = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { false }

    func applySelectedIndexState() {
        if let popUpCell = cell as? NSPopUpButtonCell {
            popUpCell.altersStateOfSelectedItem = true
            popUpCell.usesItemFromMenu = true
        }
        let items = menu?.items ?? []
        guard items.indices.contains(expectedSelectedIndex) else {
            select(nil)
            for item in items {
                item.state = .off
            }
            return
        }
        selectItem(at: expectedSelectedIndex)
        for (idx, item) in items.enumerated() {
            item.state = (idx == expectedSelectedIndex) ? .on : .off
            item.isEnabled = true
        }
        synchronizeTitleAndSelectedItem()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHoverChange?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHoverChange?(false)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        applySelectedIndexState()
        super.mouseDown(with: event)
        if let window {
            let localPoint = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            onHoverChange?(bounds.contains(localPoint))
        } else {
            onHoverChange?(false)
        }
    }
}

// MARK: - macOS System Settings Footer Push Button

/// Compact rounded macOS System Settings footer push button (e.g. `恢复默认配置` / `删除配置`).
struct MacSettingsFooterPushButton: View {
    let title: String
    var role: ButtonRole? = nil
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            Text(title)
                .font(SettingsTypography.rowLabel)
                .foregroundStyle(role == .destructive ? Color.red : Color.primary)
                .lineLimit(1)
        }
        .buttonStyle(MacSettingsFooterPushButtonStyle())
        .focusEffectDisabled()
        .focusable(false)
    }
}

private struct MacSettingsFooterPushButtonStyle: ButtonStyle {
    @State private var isHovering = false
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let isDark = colorScheme == .dark
        let isDestructive = configuration.role == .destructive
        let isInteractive = configuration.isPressed || isHovering
        let shape = RoundedRectangle(cornerRadius: 6.5, style: .continuous)

        let fillColor: Color = if isDestructive && isInteractive {
            if isDark {
                Color.red.opacity(configuration.isPressed ? 0.24 : 0.16)
            } else {
                Color.red.opacity(configuration.isPressed ? 0.14 : 0.08)
            }
        } else if isDark {
            Color.white.opacity(configuration.isPressed ? 0.20 : (isHovering ? 0.16 : 0.12))
        } else {
            configuration.isPressed ? Color.black.opacity(0.06) : (isHovering ? Color(white: 0.985) : Color.white)
        }

        let borderColor: Color = if isDestructive && isInteractive {
            Color.red.opacity(isDark ? 0.34 : 0.24)
        } else {
            isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.14)
        }

        configuration.label
            .padding(.horizontal, 12)
            .frame(height: 26)
            .background(
                shape
                    .fill(fillColor)
                    .shadow(
                        color: isDark ? .clear : Color.black.opacity(0.07),
                        radius: 1,
                        x: 0,
                        y: 0.5
                    )
            )
            .overlay(shape.strokeBorder(borderColor, lineWidth: 0.5))
            .contentShape(shape)
            .onHover { hovering in
                isHovering = hovering
            }
            .animation(.easeInOut(duration: 0.11), value: isHovering)
    }
}
