import AppKit
import MacFanCurveCore
import SwiftUI

/// Root wrapper for `PreferencesWindowController` panes that reactively propagates
/// `viewModel.resolvedLocale` and observes `viewModel.languageRevision` for live language switching.
struct PreferencesHostedPane<Content: View>: View {
    let viewModel: MacFanCurveViewModel
    let colorScheme: ColorScheme?
    let forceLegacyStyle: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        let _ = viewModel.languageRevision
        Group {
            if let colorScheme {
                content().environment(\.colorScheme, colorScheme)
            } else {
                content()
            }
        }
        .environment(\.locale, viewModel.resolvedLocale)
        .environment(\.macFanCurveForceLegacySequoiaStyle, forceLegacyStyle)
    }
}

extension PreferencesWindowController {
    // MARK: - Persistence Helpers

    static func clampedSidebarWidth(_ width: CGFloat) -> CGFloat {
        min(max(width, minSidebarWidth), maxSidebarWidth)
    }

    static func loadSidebarWidth(from defaults: UserDefaults = .standard) -> CGFloat {
        guard defaults.object(forKey: sidebarWidthDefaultsKey) != nil else {
            return defaultSidebarWidth
        }
        let stored = CGFloat(defaults.double(forKey: sidebarWidthDefaultsKey))
        guard stored.isFinite && stored > 0 else {
            return defaultSidebarWidth
        }
        return clampedSidebarWidth(stored)
    }

    static func saveSidebarWidth(_ width: CGFloat, to defaults: UserDefaults = .standard) {
        guard width.isFinite && width >= minSidebarWidth - 1 else { return }
        let clamped = clampedSidebarWidth(width)
        defaults.set(Double(clamped.rounded(.toNearestOrAwayFromZero)), forKey: sidebarWidthDefaultsKey)
    }

    /// Clamps both width (`>= 780pt`) and height (`>= 560pt`) to `minSize` while allowing arbitrary expansion.
    static func clampedWindowSize(_ size: NSSize) -> NSSize {
        let width = (size.width.isFinite && size.width > 0)
            ? max(size.width.rounded(.toNearestOrAwayFromZero), minSize.width)
            : defaultSize.width
        let height = (size.height.isFinite && size.height > 0)
            ? max(size.height.rounded(.toNearestOrAwayFromZero), minSize.height)
            : defaultSize.height
        return NSSize(width: width, height: height)
    }

    static func loadWindowSize(from defaults: UserDefaults = .standard) -> NSSize {
        let hasWidth = defaults.object(forKey: windowWidthDefaultsKey) != nil
        let hasHeight = defaults.object(forKey: windowHeightDefaultsKey) != nil
        guard hasWidth || hasHeight else {
            return defaultSize
        }
        let width = hasWidth ? CGFloat(defaults.double(forKey: windowWidthDefaultsKey)) : defaultSize.width
        let height = hasHeight ? CGFloat(defaults.double(forKey: windowHeightDefaultsKey)) : defaultSize.height
        return clampedWindowSize(NSSize(width: width, height: height))
    }

    static func saveWindowSize(_ size: NSSize, to defaults: UserDefaults = .standard) {
        guard size.width.isFinite && size.width > 0 && size.height.isFinite && size.height > 0 else { return }
        let clamped = clampedWindowSize(size)
        defaults.set(Double(clamped.width), forKey: windowWidthDefaultsKey)
        defaults.set(Double(clamped.height), forKey: windowHeightDefaultsKey)
    }

    // MARK: - Fixed-Geometry Sidebar Toggle & Live Toolbar Localization

    /// Matches macOS 26's 36×36 circular Liquid Glass toolbar platter (identical to the trailing `+` button)
    /// and macOS 15.7 Sequoia's 34×28 native toolbar button so AppKit never resizes or shifts the button
    /// when toggling between unplattered expanded sidebar chrome and the collapsed glass platter.
    static var toggleSidebarButtonSize: CGSize {
        if #available(macOS 26.0, *) {
            return CGSize(width: 36, height: 36)
        }
        return CGSize(width: 34, height: 28)
    }

    func makeToggleSidebarToolbarItem() -> NSToolbarItem {
        let label = MacFanCurveL10n.string("sidebar.action.toggle")
        let help = MacFanCurveL10n.string("sidebar.action.toggle_help")
        let image = NSImage(systemSymbolName: "sidebar.leading", accessibilityDescription: label) ?? NSImage()

        let button = NSButton(
            image: image,
            target: currentSplitViewController,
            action: #selector(NSSplitViewController.toggleSidebar(_:))
        )
        button.bezelStyle = .toolbar
        button.focusRingType = .none
        button.toolTip = help
        button.setAccessibilityLabel(label)
        button.translatesAutoresizingMaskIntoConstraints = false
        let size = Self.toggleSidebarButtonSize
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: size.width),
            button.heightAnchor.constraint(equalToConstant: size.height),
        ])

        let item = NSToolbarItem(itemIdentifier: Self.toggleSidebarToolbarItemIdentifier)
        item.label = label
        item.paletteLabel = label
        item.toolTip = help
        item.view = button
        item.autovalidates = false
        return item
    }

    private static let saveButtonWidthConstraintID = "org.macfancurve.toolbar.saveButton.width"

    func configureDraftAndShortcutCallbacks(on created: PreferencesWindow) {
        created.onCreateNewPreset = viewModel.hasFans ? { [weak self] in
            self?.performCreateNewPresetAction()
        } : nil
        created.onSavePresetDraft = viewModel.hasFans ? { [weak self] in
            guard let self, self.viewModel.isEditingCustomPreset else { return false }
            if self.viewModel.hasUnsavedDraftChanges {
                return self.viewModel.saveActiveDraft()
            }
            return true
        } : nil
        created.onUndoPresetEdit = { [weak viewModel] in viewModel?.performSelectedPresetUndo() ?? false }
        created.onRedoPresetEdit = { [weak viewModel] in viewModel?.performSelectedPresetRedo() ?? false }
        created.canUndoPresetEdit = { [weak viewModel] in viewModel?.canUndoSelectedPreset ?? false }
        created.canRedoPresetEdit = { [weak viewModel] in viewModel?.canRedoSelectedPreset ?? false }

        if !hasBoundDraftStateHandler {
            hasBoundDraftStateHandler = true
            let existingDraftHandler = viewModel.onDraftStateChanged
            viewModel.onDraftStateChanged = { [weak self] in
                existingDraftHandler?()
                self?.refreshSaveToolbarItem()
            }
        }
        if viewModel.onConfirmUnsavedNavigation == nil {
            viewModel.onConfirmUnsavedNavigation = { [weak self] presetName, onSave, onDiscard in
                self?.presentUnsavedChangesPrompt(
                    presetName: presetName,
                    onSave: onSave,
                    onDiscard: onDiscard
                )
            }
        }
    }

    func performSavePresetDraftAction() {
        guard viewModel.hasFans else { return }
        OutsideClickMonitorCenter.shared.commitAllActiveEditors()
        window?.makeFirstResponder(nil)
        _ = viewModel.saveActiveDraft()
    }

    func performCreateNewPresetAction() {
        guard viewModel.hasFans else { return }
        OutsideClickMonitorCenter.shared.commitAllActiveEditors()
        window?.makeFirstResponder(nil)
        viewModel.requestCreateNewPreset(animated: true)
    }

    func shouldAllowWindowClose(_ sender: NSWindow) -> Bool {
        guard !isHeadlessTestMode else { return true }
        guard sender.attachedSheet == nil else { return false }
        OutsideClickMonitorCenter.shared.commitAllActiveEditors()
        sender.makeFirstResponder(nil)
        guard viewModel.hasUnsavedDraftChanges else { return true }

        let presetName = viewModel.activeDraftDisplayNameForPrompt()
        let handler = viewModel.onConfirmUnsavedNavigation ?? { [weak self] name, onSave, onDiscard in
            self?.presentUnsavedChangesPrompt(presetName: name, onSave: onSave, onDiscard: onDiscard)
        }
        handler(
            presetName,
            { [weak self, weak sender] in
                _ = self?.viewModel.saveActiveDraft()
                sender?.close()
            },
            { [weak self, weak sender] in
                self?.viewModel.discardActiveDraft()
                sender?.close()
            }
        )
        return false
    }

    func presentUnsavedChangesPrompt(
        presetName: String,
        onSave: @escaping @MainActor () -> Void,
        onDiscard: @escaping @MainActor () -> Void
    ) {
        guard window?.attachedSheet == nil else { return }
        OutsideClickMonitorCenter.shared.commitAllActiveEditors()
        window?.makeFirstResponder(nil)
        ConfirmationAlertPresenter.presentUnsavedChangesSheet(
            title: MacFanCurveL10n.string("preset.unsaved.title"),
            message: MacFanCurveL10n.format("preset.unsaved.message", presetName),
            saveTitle: MacFanCurveL10n.string("preset.unsaved.save"),
            discardTitle: MacFanCurveL10n.string("preset.unsaved.discard"),
            cancelTitle: MacFanCurveL10n.string("preset.unsaved.cancel"),
            on: window,
            onSave: onSave,
            onDiscard: onDiscard
        )
    }

    func makeSavePresetToolbarItem() -> NSToolbarItem {
        let label = MacFanCurveL10n.string("preset.action.save")
        let help = MacFanCurveL10n.string("preset.action.save_help")
        let button = NSButton(
            title: label,
            target: self,
            action: #selector(handleSavePresetToolbarAction(_:))
        )
        button.bezelStyle = .toolbar
        button.focusRingType = .none
        button.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        button.toolTip = help
        button.setAccessibilityLabel(label)
        button.identifier = NSUserInterfaceItemIdentifier("toolbar.savePresetButton")
        button.translatesAutoresizingMaskIntoConstraints = false

        let height = Self.toggleSidebarButtonSize.height
        let widthConstraint = button.widthAnchor.constraint(equalToConstant: Self.saveToolbarButtonWidth(for: label))
        widthConstraint.identifier = Self.saveButtonWidthConstraintID
        NSLayoutConstraint.activate([
            widthConstraint,
            button.heightAnchor.constraint(equalToConstant: height),
        ])

        let shouldShowSave = viewModel.hasFans && viewModel.isEditingCustomPreset
        let item = NSToolbarItem(itemIdentifier: Self.savePresetToolbarItemIdentifier)
        item.label = label
        item.paletteLabel = label
        item.toolTip = help
        item.view = button
        item.autovalidates = false
        item.isHidden = !shouldShowSave
        applySaveToolbarButtonAppearance(
            item: item,
            button: button,
            title: label,
            isDirty: shouldShowSave && viewModel.hasUnsavedDraftChanges
        )
        return item
    }

    func refreshSaveToolbarItem() {
        guard let toolbar = window?.toolbar,
              let item = toolbar.items.first(where: { $0.itemIdentifier == Self.savePresetToolbarItemIdentifier }),
              let button = item.view as? NSButton
        else {
            return
        }
        let shouldShowSave = viewModel.hasFans && viewModel.isEditingCustomPreset
        item.isHidden = !shouldShowSave
        let label = MacFanCurveL10n.string("preset.action.save")
        let help = MacFanCurveL10n.string("preset.action.save_help")
        item.label = label
        item.paletteLabel = label
        item.toolTip = help
        button.toolTip = help
        button.setAccessibilityLabel(label)
        if let widthConstraint = button.constraints.first(where: { $0.identifier == Self.saveButtonWidthConstraintID }) {
            widthConstraint.constant = Self.saveToolbarButtonWidth(for: label)
        }
        applySaveToolbarButtonAppearance(
            item: item,
            button: button,
            title: label,
            isDirty: shouldShowSave && viewModel.hasUnsavedDraftChanges
        )
    }

    private static func saveToolbarButtonWidth(for title: String) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let textWidth = ceil((title as NSString).size(withAttributes: [.font: font]).width)
        return max(textWidth + 24, 54)
    }

    private func applySaveToolbarButtonAppearance(
        item: NSToolbarItem,
        button: NSButton,
        title: String,
        isDirty: Bool
    ) {
        item.isEnabled = isDirty
        button.isEnabled = isDirty
        button.title = title
        let font = NSFont.systemFont(ofSize: 13, weight: isDirty ? .semibold : .medium)
        let color: NSColor = isDirty ? .controlAccentColor : .tertiaryLabelColor
        button.contentTintColor = isDirty ? .controlAccentColor : nil
        button.attributedTitle = NSAttributedString(
            string: title,
            attributes: [.font: font, .foregroundColor: color]
        )
    }

    func refreshLocalizedToolbar() {
        guard let toolbar = window?.toolbar else { return }
        let newLabel = MacFanCurveL10n.string("preset.action.new")
        let newHelp = MacFanCurveL10n.string("preset.action.new_help")
        let sidebarLabel = MacFanCurveL10n.string("sidebar.action.toggle")
        let sidebarHelp = MacFanCurveL10n.string("sidebar.action.toggle_help")
        for item in toolbar.items {
            if item.itemIdentifier == Self.newPresetToolbarItemIdentifier {
                item.label = newLabel
                item.paletteLabel = newLabel
                item.toolTip = newHelp
                item.image = NSImage(systemSymbolName: "plus", accessibilityDescription: newLabel)
            } else if item.itemIdentifier == Self.toggleSidebarToolbarItemIdentifier {
                item.label = sidebarLabel
                item.paletteLabel = sidebarLabel
                item.toolTip = sidebarHelp
                if let button = item.view as? NSButton {
                    button.toolTip = sidebarHelp
                    button.setAccessibilityLabel(sidebarLabel)
                    if let symbol = NSImage(systemSymbolName: "sidebar.leading", accessibilityDescription: sidebarLabel) {
                        button.image = symbol
                    }
                }
            }
        }
        refreshSaveToolbarItem()
    }

    // MARK: - Active Window Visibility & Occlusion Gating (NSWindowDelegate)

    static func computeWindowActivelyVisible(
        isVisible: Bool,
        isMiniaturized: Bool,
        occlusionState: NSWindow.OcclusionState
    ) -> Bool {
        isVisible && !isMiniaturized && occlusionState.contains(.visible)
    }

    func refreshWindowActiveVisibility(for targetWindow: NSWindow? = nil) {
        guard let target = targetWindow ?? window else {
            viewModel.setPreferencesWindowActivelyVisible(false)
            return
        }
        let activelyVisible = Self.computeWindowActivelyVisible(
            isVisible: target.isVisible,
            isMiniaturized: target.isMiniaturized,
            occlusionState: target.occlusionState
        )
        viewModel.setPreferencesWindowActivelyVisible(activelyVisible)
    }

    @objc func windowWillMiniaturize(_ notification: Notification) {
        viewModel.setPreferencesWindowActivelyVisible(false)
    }

    @objc func windowDidMiniaturize(_ notification: Notification) {
        viewModel.setPreferencesWindowVisible(false)
        viewModel.setPreferencesWindowActivelyVisible(false)
    }

    @objc func windowDidDeminiaturize(_ notification: Notification) {
        viewModel.setPreferencesWindowVisible(true)
        refreshWindowActiveVisibility(for: (notification.object as? NSWindow) ?? window)
    }

    @objc func windowDidChangeOcclusionState(_ notification: Notification) {
        refreshWindowActiveVisibility(for: (notification.object as? NSWindow) ?? window)
    }

    @objc func windowShouldClose(_ sender: NSWindow) -> Bool {
        shouldAllowWindowClose(sender)
    }

    @objc func windowWillClose(_ notification: Notification) {
        if isHeadlessTestMode {
            viewModel.setPreferencesWindowVisible(false)
            viewModel.setPreferencesWindowActivelyVisible(false)
            return
        }
        let closingWindow = (notification.object as? NSWindow) ?? window
        handleWindowCloseForBackgroundIdle(
            closingWindow: closingWindow,
            manageActivationPolicy: manageActivationPolicyDynamically
        )
    }

    // MARK: - Background Idle Window Teardown & Origin Restoration

    func restoreSavedWindowOriginIfNeeded(on created: NSWindow) {
        guard let savedOrigin = lastWindowFrameOrigin else { return }
        let restoredFrame = NSRect(origin: savedOrigin, size: created.frame.size)
        let onAnyScreen = NSScreen.screens.isEmpty
            || NSScreen.screens.contains { $0.visibleFrame.intersects(restoredFrame) }
        if onAnyScreen {
            created.setFrameOrigin(savedOrigin)
        } else {
            created.center()
        }
    }

    func handleWindowCloseForBackgroundIdle(
        closingWindow: NSWindow?,
        manageActivationPolicy: Bool
    ) {
        if let closingWindow, let active = window, closingWindow !== active {
            return
        }
        if let closingWindow {
            persistCurrentWindowSize(for: closingWindow)
            lastWindowFrameOrigin = closingWindow.frame.origin
        }
        viewModel.setPreferencesWindowVisible(false)
        viewModel.setPreferencesWindowActivelyVisible(false)
        teardownWindowForBackgroundIdle(orderOutWindow: false)
        if manageActivationPolicy, NSApp.activationPolicy() != .accessory {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    func teardownWindowForBackgroundIdle(orderOutWindow: Bool) {
        sidebarToggleResetTask?.cancel()
        sidebarToggleResetTask = nil
        if let observer = splitViewObserver {
            NotificationCenter.default.removeObserver(observer)
            splitViewObserver = nil
        }
        observedSplitView = nil
        splitViewController?.onSidebarToggleStart = nil
        if let currentWindow = window {
            currentWindow.onCreateNewPreset = nil
            currentWindow.onSavePresetDraft = nil
            currentWindow.onUndoPresetEdit = nil
            currentWindow.onRedoPresetEdit = nil
            currentWindow.canUndoPresetEdit = nil
            currentWindow.canRedoPresetEdit = nil
            currentWindow.delegate = nil
            currentWindow.toolbar?.delegate = nil
            currentWindow.contentViewController = nil
            if orderOutWindow {
                currentWindow.orderOut(nil)
            }
        }
        splitViewController = nil
        window = nil
        hasAppliedInitialSidebarWidth = false
        hasUserResizedSidebar = false
    }
}
