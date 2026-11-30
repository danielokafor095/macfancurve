import AppKit
import MacFanCurveCore
import SwiftUI

// MARK: - Shared Outside-Click Monitor Center

/// Coordinates a single lightweight local mouse-down event monitor only while at least one inline
/// editor (`InlineEditableNameView` or `InlineEditableRPMView`) is active.
/// Clicking anywhere outside an active editor's window frame commits and blurs it while letting
/// the mouse event pass through untouched to the clicked control.
@MainActor
final class OutsideClickMonitorCenter {
    static let shared = OutsideClickMonitorCenter()

    private struct Registration {
        let probeBox: ViewFrameProbeBox
        let onOutsideClick: @MainActor () -> Void
    }

    private var registrations: [UUID: Registration] = [:]
    nonisolated(unsafe) private var localMonitor: Any?

    private init() {}

    deinit {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
    }

    var activeRegistrationCount: Int {
        registrations.count
    }

    func register(
        id: UUID,
        probeBox: ViewFrameProbeBox,
        onOutsideClick: @escaping @MainActor () -> Void
    ) {
        registrations[id] = Registration(probeBox: probeBox, onOutsideClick: onOutsideClick)
        installMonitorIfNeeded()
    }

    func unregister(id: UUID) {
        registrations.removeValue(forKey: id)
        removeMonitorIfIdle()
    }

    func dispatchForTesting(_ event: NSEvent) {
        handleMouseDown(window: event.window, locationInWindow: event.locationInWindow)
    }

    /// Commits all currently open inline editors (e.g. before `⌘S`, toolbar Save, sidebar switch, or window close).
    func commitAllActiveEditors() {
        let snapshot = Array(registrations)
        for (_, entry) in snapshot {
            entry.onOutsideClick()
            if let anchorWindow = entry.probeBox.hostWindow, anchorWindow.firstResponder !== anchorWindow {
                anchorWindow.makeFirstResponder(nil)
            }
        }
    }

    private func installMonitorIfNeeded() {
        guard localMonitor == nil, !registrations.isEmpty else { return }
        localMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            let eventWindow = event.window
            let location = event.locationInWindow
            MainActor.assumeIsolated {
                self?.handleMouseDown(window: eventWindow, locationInWindow: location)
            }
            return event
        }
    }

    private func removeMonitorIfIdle() {
        guard registrations.isEmpty, let monitor = localMonitor else { return }
        localMonitor = nil
        DispatchQueue.main.async {
            NSEvent.removeMonitor(monitor)
        }
    }

    private func handleMouseDown(window eventWindow: NSWindow?, locationInWindow: NSPoint) {
        let snapshot = Array(registrations)
        for (_, entry) in snapshot {
            guard let anchorView = entry.probeBox.view,
                  let anchorWindow = anchorView.window
            else {
                continue
            }

            if eventWindow === anchorWindow {
                let rectInWindow = anchorView.convert(anchorView.bounds, to: nil)
                if rectInWindow.contains(locationInWindow) {
                    continue
                }
            }

            entry.onOutsideClick()
            if anchorWindow.firstResponder !== anchorWindow {
                anchorWindow.makeFirstResponder(nil)
            }
        }
    }
}

// MARK: - Pass-Through Frame Probe & Layout Tagging

/// Holds a weak reference to the backing `NSView` of a SwiftUI element for accurate window-space
/// hit-testing and targeted first-responder resignation.
@MainActor
final class ViewFrameProbeBox {
    weak var view: NSView?

    var hostWindow: NSWindow? {
        view?.window
    }

    func resignWindowFocus() {
        guard let window = view?.window else { return }
        if window.firstResponder !== window {
            window.makeFirstResponder(nil)
        }
    }
}

final class PassThroughProbeNSView: NSView {
    var observedText: String?

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

/// Transparent pass-through view recording its `NSView` reference in `box` without intercepting events.
struct ViewFrameProbe: NSViewRepresentable {
    let box: ViewFrameProbeBox
    var layoutIdentifier: String?

    func makeNSView(context: Context) -> NSView {
        let view = PassThroughProbeNSView(frame: .zero)
        if let layoutIdentifier {
            view.identifier = NSUserInterfaceItemIdentifier(layoutIdentifier)
        }
        box.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let layoutIdentifier {
            nsView.identifier = NSUserInterfaceItemIdentifier(layoutIdentifier)
        }
        box.view = nsView
    }
}

extension View {
    /// Ensures the enclosing AppKit `NSScrollView` uses overlay scrollers without a horizontal
    /// scroller track so vertical expand/collapse never shifts content horizontally by `15pt`.
    func stableOverlayScrollView() -> some View {
        background(ScrollViewOverlayScrollerEnforcer())
    }

    /// Clears stray AppKit first responder on the hosting window whenever `trigger` changes,
    /// ensuring destination switches never leave unwanted default focus rings or active field editors.
    func clearWindowFocusOnChange<T: Equatable>(of trigger: T) -> some View {
        modifier(WindowFocusResetModifier(trigger: trigger))
    }
}

private final class ScrollViewScrollerObserverNSView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        configureEnclosingScrollView()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        configureEnclosingScrollView()
    }

    func configureEnclosingScrollView() {
        var cursor: NSView? = superview
        while let current = cursor {
            if let scrollView = current as? NSScrollView {
                if scrollView.scrollerStyle != .overlay {
                    scrollView.scrollerStyle = .overlay
                }
                if !scrollView.autohidesScrollers {
                    scrollView.autohidesScrollers = true
                }
                if scrollView.hasHorizontalScroller {
                    scrollView.hasHorizontalScroller = false
                }
                break
            }
            cursor = current.superview
        }
    }
}

private struct ScrollViewOverlayScrollerEnforcer: NSViewRepresentable {
    func makeNSView(context: Context) -> ScrollViewScrollerObserverNSView {
        ScrollViewScrollerObserverNSView(frame: .zero)
    }

    func updateNSView(_ nsView: ScrollViewScrollerObserverNSView, context: Context) {
        nsView.configureEnclosingScrollView()
    }
}

private struct WindowFocusResetModifier<T: Equatable>: ViewModifier {
    let trigger: T
    @State private var probeBox = ViewFrameProbeBox()

    func body(content: Content) -> some View {
        content
            .background(ViewFrameProbe(box: probeBox))
            .onAppear {
                clearStrayFocus()
            }
            .onChange(of: trigger) { _, _ in
                clearStrayFocus()
            }
    }

    private func clearStrayFocus() {
        let targetWindow = probeBox.hostWindow ?? NSApp.keyWindow
        targetWindow?.makeFirstResponder(nil)
        DispatchQueue.main.async {
            guard OutsideClickMonitorCenter.shared.activeRegistrationCount == 0 else { return }
            let resolvedWindow = probeBox.hostWindow ?? NSApp.keyWindow
            resolvedWindow?.makeFirstResponder(nil)
        }
    }
}

// MARK: - Native AppKit Sheet Confirmation Presenter (Zero Default Focus)

/// Presents native macOS 26 `NSAlert` confirmation sheets with empty key equivalents, no default
/// button styling, and no initial focus ring on either `取消` or the destructive action button.
@MainActor
enum ConfirmationAlertPresenter {
    static func makeAlert(
        title: String,
        message: String,
        confirmTitle: String,
        cancelTitle: String = MacFanCurveL10n.string("app.alert.cancel"),
        isDestructive: Bool = true,
        appearance: NSAppearance? = nil
    ) -> NSAlert {
        let alert = NSAlert()
        if let appearance {
            alert.window.appearance = appearance
        }
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message

        let confirmButton = alert.addButton(withTitle: confirmTitle)
        confirmButton.hasDestructiveAction = isDestructive
        confirmButton.keyEquivalent = ""
        confirmButton.focusRingType = .none

        let cancelButton = alert.addButton(withTitle: cancelTitle)
        cancelButton.keyEquivalent = ""
        cancelButton.focusRingType = .none

        alert.layout()
        clearAlertDefaultFocus(alert)
        return alert
    }

    static func clearAlertDefaultFocus(_ alert: NSAlert, preserveEscapeKeyEquivalent: Bool = false) {
        for button in alert.buttons {
            if !(preserveEscapeKeyEquivalent && button.keyEquivalent == "\u{1b}") {
                button.keyEquivalent = ""
            }
            button.focusRingType = .none
        }
        alert.window.defaultButtonCell = nil
        alert.window.initialFirstResponder = nil
        alert.window.makeFirstResponder(nil)
    }

    static func makeUnsavedChangesAlert(
        title: String,
        message: String,
        saveTitle: String,
        discardTitle: String,
        cancelTitle: String,
        appearance: NSAppearance? = nil
    ) -> NSAlert {
        let alert = NSAlert()
        if let appearance {
            alert.window.appearance = appearance
        }
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message

        // Apple HIG 3-button order: Save (first), Cancel (second, Escape), Don't Save (third, destructive).
        let saveButton = alert.addButton(withTitle: saveTitle)
        saveButton.keyEquivalent = ""
        saveButton.focusRingType = .none

        let cancelButton = alert.addButton(withTitle: cancelTitle)
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.focusRingType = .none

        let discardButton = alert.addButton(withTitle: discardTitle)
        discardButton.hasDestructiveAction = true
        discardButton.keyEquivalent = ""
        discardButton.focusRingType = .none

        alert.layout()
        clearAlertDefaultFocus(alert, preserveEscapeKeyEquivalent: true)
        return alert
    }

    @discardableResult
    static func presentSheet(
        title: String,
        message: String,
        confirmTitle: String,
        cancelTitle: String = MacFanCurveL10n.string("app.alert.cancel"),
        isDestructive: Bool = true,
        on parentWindow: NSWindow? = nil,
        onConfirm: @escaping @MainActor () -> Void,
        onCancel: (@MainActor () -> Void)? = nil
    ) -> NSAlert {
        let resolvedParent = resolveParentWindow(parentWindow)
        resolvedParent?.makeFirstResponder(nil)

        let alert = makeAlert(
            title: title,
            message: message,
            confirmTitle: confirmTitle,
            cancelTitle: cancelTitle,
            isDestructive: isDestructive,
            appearance: resolvedParent?.effectiveAppearance ?? resolvedParent?.appearance
        )

        guard let targetWindow = resolvedParent else {
            let response = alert.runModal()
            if response == .alertFirstButtonReturn { onConfirm() } else { onCancel?() }
            return alert
        }

        attachSheet(alert, to: targetWindow, preserveEscapeKeyEquivalent: false) { response in
            if response == .alertFirstButtonReturn { onConfirm() } else { onCancel?() }
        }
        return alert
    }

    @discardableResult
    static func presentUnsavedChangesSheet(
        title: String = MacFanCurveL10n.string("preset.unsaved.title"),
        message: String,
        saveTitle: String = MacFanCurveL10n.string("preset.unsaved.save"),
        discardTitle: String = MacFanCurveL10n.string("preset.unsaved.discard"),
        cancelTitle: String = MacFanCurveL10n.string("preset.unsaved.cancel"),
        on parentWindow: NSWindow? = nil,
        onSave: @escaping @MainActor () -> Void,
        onDiscard: @escaping @MainActor () -> Void,
        onCancel: (@MainActor () -> Void)? = nil
    ) -> NSAlert {
        let resolvedParent = resolveParentWindow(parentWindow)
        resolvedParent?.makeFirstResponder(nil)

        let alert = makeUnsavedChangesAlert(
            title: title,
            message: message,
            saveTitle: saveTitle,
            discardTitle: discardTitle,
            cancelTitle: cancelTitle,
            appearance: resolvedParent?.effectiveAppearance ?? resolvedParent?.appearance
        )

        guard let targetWindow = resolvedParent else {
            let response = alert.runModal()
            handleUnsavedResponse(response, onSave: onSave, onDiscard: onDiscard, onCancel: onCancel)
            return alert
        }

        attachSheet(alert, to: targetWindow, preserveEscapeKeyEquivalent: true) { response in
            handleUnsavedResponse(response, onSave: onSave, onDiscard: onDiscard, onCancel: onCancel)
        }
        return alert
    }

    private static func resolveParentWindow(_ parentWindow: NSWindow?) -> NSWindow? {
        parentWindow
            ?? NSApp.keyWindow
            ?? NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) })
    }

    private static func handleUnsavedResponse(
        _ response: NSApplication.ModalResponse,
        onSave: @MainActor () -> Void,
        onDiscard: @MainActor () -> Void,
        onCancel: (@MainActor () -> Void)?
    ) {
        switch response {
        case .alertFirstButtonReturn: onSave()
        case .alertThirdButtonReturn: onDiscard()
        default: onCancel?()
        }
    }

    private static func attachSheet(
        _ alert: NSAlert,
        to targetWindow: NSWindow,
        preserveEscapeKeyEquivalent: Bool,
        completion: @escaping @MainActor (NSApplication.ModalResponse) -> Void
    ) {
        alert.window.appearance = targetWindow.appearance

        final class SheetMonitorBox {
            var keyObserver: NSObjectProtocol?
            var escapeMonitor: Any?
            func cleanup() {
                if let observer = keyObserver { NotificationCenter.default.removeObserver(observer); keyObserver = nil }
                if let monitor = escapeMonitor { NSEvent.removeMonitor(monitor); escapeMonitor = nil }
            }
        }

        let monitorBox = SheetMonitorBox()
        monitorBox.keyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: alert.window,
            queue: .main
        ) { [weak alert] _ in
            MainActor.assumeIsolated {
                guard let alert else { return }
                Self.clearAlertDefaultFocus(alert, preserveEscapeKeyEquivalent: preserveEscapeKeyEquivalent)
            }
        }
        monitorBox.escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak alert, weak targetWindow] event in
            guard event.keyCode == 53, let alert, event.window === alert.window, let targetWindow else { return event }
            MainActor.assumeIsolated { targetWindow.endSheet(alert.window, returnCode: .alertSecondButtonReturn) }
            return nil
        }

        alert.beginSheetModal(for: targetWindow) { response in
            MainActor.assumeIsolated {
                monitorBox.cleanup()
                targetWindow.makeFirstResponder(nil)
                completion(response)
            }
        }

        clearAlertDefaultFocus(alert, preserveEscapeKeyEquivalent: preserveEscapeKeyEquivalent)
        DispatchQueue.main.async { Self.clearAlertDefaultFocus(alert, preserveEscapeKeyEquivalent: preserveEscapeKeyEquivalent) }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(45))
            Self.clearAlertDefaultFocus(alert, preserveEscapeKeyEquivalent: preserveEscapeKeyEquivalent)
        }
    }
}
