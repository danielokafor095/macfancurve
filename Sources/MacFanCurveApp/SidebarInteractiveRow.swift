import AppKit
import SwiftUI

// MARK: - Unified Sidebar Interactive Row Engine (Zero Blue Flash, Zero Single-Click Delay)

@MainActor
protocol SidebarRowInteractionHandling: AnyObject {
    var rowTagIdentifier: String { get }
    var isRowSelected: Bool { get }
    func triggerSingleClickForTesting()
    func triggerDoubleClickForTesting()
}

/// Legacy compatibility protocol retained until all verifiers migrate to `SidebarRowInteractionHandling`.
@MainActor
protocol SidebarDoubleClickActionHandling: AnyObject {
    func handleDoubleClickForTesting(atRow row: Int)
}

enum SidebarRowVisualStyle {
    static func fillColor(
        isSelected: Bool,
        isHovered: Bool,
        isPressed: Bool,
        isRestingCard: Bool,
        colorScheme: ColorScheme
    ) -> Color {
        let isDark = colorScheme == .dark
        if isPressed {
            return isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.12)
        }
        if isSelected || isHovered {
            return isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.065)
        }
        if isRestingCard {
            return isDark ? Color.white.opacity(0.055) : Color.black.opacity(0.038)
        }
        return Color.clear
    }
}

struct SidebarInteractiveRow<Content: View>: View {
    let isSelected: Bool
    let cornerRadius: CGFloat
    let isRestingCard: Bool
    let layoutIdentifier: String
    let tagValue: String
    let accessibilityLabel: String
    let onSingleClick: () -> Void
    var onDoubleClick: (() -> Void)? = nil
    @ViewBuilder let content: () -> Content

    @State private var isHovered = false
    @State private var isPressed = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let fill = SidebarRowVisualStyle.fillColor(
            isSelected: isSelected,
            isHovered: isHovered,
            isPressed: isPressed,
            isRestingCard: isRestingCard,
            colorScheme: colorScheme
        )
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        content()
            .background(shape.fill(fill))
            .contentShape(shape)
            .animation(.easeInOut(duration: 0.11), value: isHovered)
            .animation(.easeInOut(duration: 0.08), value: isPressed)
            .overlay(
                SidebarRowMouseTracker(
                    layoutIdentifier: layoutIdentifier,
                    accessibilityLabel: accessibilityLabel,
                    isSelected: isSelected,
                    onHoverChange: { isHovered = $0 },
                    onPressChange: { isPressed = $0 },
                    onSingleClick: onSingleClick,
                    onDoubleClick: onDoubleClick
                )
            )
            .layoutTag(layoutIdentifier, value: tagValue)
    }
}

private struct SidebarRowMouseTracker: NSViewRepresentable {
    let layoutIdentifier: String
    let accessibilityLabel: String
    let isSelected: Bool
    let onHoverChange: (Bool) -> Void
    let onPressChange: (Bool) -> Void
    let onSingleClick: () -> Void
    let onDoubleClick: (() -> Void)?

    func makeNSView(context: Context) -> SidebarInteractiveRowNSView {
        let view = SidebarInteractiveRowNSView(frame: .zero)
        applyConfiguration(to: view)
        return view
    }

    func updateNSView(_ nsView: SidebarInteractiveRowNSView, context: Context) {
        applyConfiguration(to: nsView)
    }

    private func applyConfiguration(to view: SidebarInteractiveRowNSView) {
        view.rowTagIdentifier = layoutIdentifier
        view.identifier = NSUserInterfaceItemIdentifier("sidebar.hit.\(layoutIdentifier)")
        view.accessibilityLabelText = accessibilityLabel
        view.isRowSelected = isSelected
        view.onHoverChange = onHoverChange
        view.onPressChange = onPressChange
        view.onSingleClick = onSingleClick
        view.onDoubleClick = onDoubleClick
    }
}

final class SidebarInteractiveRowNSView: NSView, SidebarRowInteractionHandling {
    var rowTagIdentifier: String = ""
    var accessibilityLabelText: String = ""
    var isRowSelected: Bool = false
    var onHoverChange: ((Bool) -> Void)?
    var onPressChange: ((Bool) -> Void)?
    var onSingleClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?

    private var hoverTrackingArea: NSTrackingArea?

    override var acceptsFirstResponder: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard bounds.contains(convert(point, from: superview)) else { return nil }
        if let currentEvent = NSApp.currentEvent,
           currentEvent.type == .rightMouseDown
            || (currentEvent.type == .leftMouseDown && currentEvent.modifierFlags.contains(.control))
        {
            return nil
        }
        return self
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
        onPressChange?(false)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            super.mouseDown(with: event)
            return
        }
        onPressChange?(true)
        if event.clickCount >= 2 {
            if window?.attachedSheet == nil {
                onDoubleClick?()
            }
        } else {
            onSingleClick?()
        }
    }

    override func mouseUp(with event: NSEvent) {
        onPressChange?(false)
        let localPoint = convert(event.locationInWindow, from: nil)
        onHoverChange?(bounds.contains(localPoint))
    }

    // MARK: - Accessibility & Headless Testing Hooks

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { accessibilityLabelText }
    override func accessibilityIdentifier() -> String { rowTagIdentifier }
    override func isAccessibilitySelected() -> Bool { isRowSelected }

    override func accessibilityPerformPress() -> Bool {
        onSingleClick?()
        return true
    }

    func triggerSingleClickForTesting() {
        onSingleClick?()
    }

    func triggerDoubleClickForTesting() {
        guard window?.attachedSheet == nil else { return }
        onDoubleClick?()
    }
}
