import AppKit
import MacFanCurveCore
import SwiftUI

/// Root detail destination router hosted inside `PreferencesWindowController`'s native
/// `NSSplitViewController` detail column across macOS 15.7–26.x.
struct PreferencesDetailRootView: View {
    @Bindable var viewModel: MacFanCurveViewModel

    var body: some View {
        let _ = viewModel.languageRevision
        detailContent
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clearWindowFocusOnChange(of: viewModel.selectedDestination)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch viewModel.selectedDestination {
        case .general:
            PreferencesGeneralView(viewModel: viewModel)
        case .thermalMonitor:
            ThermalMonitorView(viewModel: viewModel)
        case .preset(let id):
            if viewModel.hasFans {
                if let preset = viewModel.preset(for: id) {
                    if preset.isBuiltIn {
                        PresetBuiltInDetailView(viewModel: viewModel, preset: preset)
                            .id(preset.id)
                    } else {
                        PresetCustomDetailView(viewModel: viewModel, preset: preset)
                            .id(preset.id)
                    }
                } else if let auto = viewModel.autoPreset {
                    PresetBuiltInDetailView(viewModel: viewModel, preset: auto)
                }
            } else {
                ThermalMonitorView(viewModel: viewModel)
            }
        case nil:
            if viewModel.hasFans, let auto = viewModel.autoPreset {
                PresetBuiltInDetailView(viewModel: viewModel, preset: auto)
            } else {
                ThermalMonitorView(viewModel: viewModel)
            }
        }
    }
}

/// Standalone SwiftUI composition wrapper retained for preview and direct SwiftUI hosting.
struct PreferencesView: View {
    @Bindable var viewModel: MacFanCurveViewModel
    let initialSidebarWidth: CGFloat

    init(
        viewModel: MacFanCurveViewModel,
        initialSidebarWidth: CGFloat = PreferencesWindowController.defaultSidebarWidth
    ) {
        self.viewModel = viewModel
        self.initialSidebarWidth = initialSidebarWidth
    }

    var body: some View {
        let _ = viewModel.languageRevision
        HStack(spacing: 0) {
            PreferencesSidebarView(viewModel: viewModel)
                .frame(width: initialSidebarWidth)
            PreferencesDetailRootView(viewModel: viewModel)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.locale, viewModel.resolvedLocale)
    }
}

// MARK: - Native AppKit Split View Controller & Bounds-Enforcing Preferences Window

final class PreferencesSplitViewController: NSSplitViewController {
    var onSidebarToggleStart: (() -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        splitView.dividerStyle = .thin
    }

    @IBAction override func toggleSidebar(_ sender: Any?) {
        onSidebarToggleStart?()
        super.toggleSidebar(sender)
    }
}

/// `NSWindow` subclass enforcing minimum content bounds (`>= 780 × 560`) while keeping both
/// width and height freely resizable upward and handling `Cmd+N` without hidden focusable controls.
final class PreferencesWindow: NSWindow {
    private let enforcedContentMinSize: NSSize
    private let enforcedContentMaxSize: NSSize
    private var isUpdatingSizeConstraints = false
    private var isInitialized = false
    var onCreateNewPreset: (() -> Void)?
    var onSavePresetDraft: (() -> Bool)?
    var onUndoPresetEdit: (() -> Bool)?
    var onRedoPresetEdit: (() -> Bool)?
    var canUndoPresetEdit: (() -> Bool)?
    var canRedoPresetEdit: (() -> Bool)?

    var isTextFieldEditorActive: Bool {
        if let textView = firstResponder as? NSTextView {
            return textView.isFieldEditor
        }
        return firstResponder is NSText
    }

    init(
        contentRect: NSRect,
        styleMask: NSWindow.StyleMask,
        backing: NSWindow.BackingStoreType,
        defer flag: Bool,
        enforcedContentMinSize: NSSize,
        enforcedContentMaxSize: NSSize
    ) {
        self.enforcedContentMinSize = enforcedContentMinSize
        self.enforcedContentMaxSize = enforcedContentMaxSize
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
        self.isInitialized = true
        applyEnforcedContentMinSize(enforcedContentMinSize)
        applyEnforcedContentMaxSize(enforcedContentMaxSize)
    }

    override var contentMinSize: NSSize {
        get { super.contentMinSize }
        set { applyEnforcedContentMinSize(newValue) }
    }

    override var minSize: NSSize {
        get { super.minSize }
        set {
            guard !isUpdatingSizeConstraints else { super.minSize = newValue; return }
            applyEnforcedContentMinSize(newValue)
        }
    }

    override var contentMaxSize: NSSize {
        get { super.contentMaxSize }
        set { applyEnforcedContentMaxSize(newValue) }
    }

    override var maxSize: NSSize {
        get { super.maxSize }
        set {
            guard !isUpdatingSizeConstraints else { super.maxSize = newValue; return }
            applyEnforcedContentMaxSize(newValue)
        }
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(clampedFrameRect(frameRect), display: flag)
    }

    override func setFrame(_ frameRect: NSRect, display displayFlag: Bool, animate animateFlag: Bool) {
        super.setFrame(clampedFrameRect(frameRect), display: displayFlag, animate: animateFlag)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased()

        // Allow Cmd+S even while an inline text field editor is active by committing edits first.
        if flags == .command, key == "s", let onSavePresetDraft {
            OutsideClickMonitorCenter.shared.commitAllActiveEditors()
            if isTextFieldEditorActive {
                endEditing(for: nil)
                makeFirstResponder(nil)
            }
            if onSavePresetDraft() {
                return true
            }
        }

        if !isTextFieldEditorActive {
            if let onCreateNewPreset, flags == .command, key == "n" {
                onCreateNewPreset()
                return true
            }
            if flags == .command, key == "z", let onUndoPresetEdit, onUndoPresetEdit() {
                return true
            }
            if flags == [.command, .shift], key == "z", let onRedoPresetEdit, onRedoPresetEdit() {
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    @objc func undo(_ sender: Any?) {
        if isTextFieldEditorActive {
            firstResponder?.undoManager?.undo()
            return
        }
        _ = onUndoPresetEdit?()
    }

    @objc func redo(_ sender: Any?) {
        if isTextFieldEditorActive {
            firstResponder?.undoManager?.redo()
            return
        }
        _ = onRedoPresetEdit?()
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(undo(_:)) {
            if isTextFieldEditorActive {
                return firstResponder?.undoManager?.canUndo ?? false
            }
            return canUndoPresetEdit?() ?? false
        }
        if menuItem.action == #selector(redo(_:)) {
            if isTextFieldEditorActive {
                return firstResponder?.undoManager?.canRedo ?? false
            }
            return canRedoPresetEdit?() ?? false
        }
        return super.validateMenuItem(menuItem)
    }

    private func clampedFrameRect(_ frameRect: NSRect) -> NSRect {
        guard isInitialized else { return frameRect }
        let minFrameSize = self.frameRect(forContentRect: NSRect(origin: .zero, size: enforcedContentMinSize)).size
        var adjusted = frameRect
        adjusted.size.width = max(frameRect.size.width, minFrameSize.width)
        adjusted.size.height = max(frameRect.size.height, minFrameSize.height)
        return adjusted
    }

    private func applyEnforcedContentMinSize(_ proposed: NSSize) {
        guard !isUpdatingSizeConstraints else { return }
        isUpdatingSizeConstraints = true
        defer { isUpdatingSizeConstraints = false }
        let proposedWidth = proposed.width.isFinite ? proposed.width : enforcedContentMinSize.width
        let proposedHeight = proposed.height.isFinite ? proposed.height : enforcedContentMinSize.height
        super.contentMinSize = NSSize(
            width: max(proposedWidth, enforcedContentMinSize.width),
            height: max(proposedHeight, enforcedContentMinSize.height)
        )
    }

    private func applyEnforcedContentMaxSize(_ proposed: NSSize) {
        guard !isUpdatingSizeConstraints else { return }
        isUpdatingSizeConstraints = true
        defer { isUpdatingSizeConstraints = false }
        super.contentMaxSize = enforcedContentMaxSize
    }
}
