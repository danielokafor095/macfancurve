import AppKit
import MacFanCurveCore
import SwiftUI

/// Hosts MacFanCurve's standalone macOS 15.7–26.x two-column Preferences window using a native AppKit
/// `NSSplitViewController` directly as `window.contentViewController`.
///
/// Hosting `NSSplitViewController` directly with `collapseBehavior = .preferResizingSiblingsWithFixedSplitView`
/// eliminates macOS 26 `NavigationSplitView`'s width-expansion bug during sidebar expand/collapse
/// (where `NSSplitView` temporarily expanded to `windowWidth + sidebarWidth`, clipping the sidebar left,
/// squeezing the detail pane off the right edge, and overflowing the toolbar into `»`).
@MainActor
final class PreferencesWindowController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    static let defaultSize = NSSize(width: 780, height: 560)
    static let minSize = defaultSize
    static let maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

    static let sidebarWidthDefaultsKey = "MacFanCurve.preferencesSidebarWidth"
    static let windowWidthDefaultsKey = "MacFanCurve.preferencesWindowWidth"
    static let windowHeightDefaultsKey = "MacFanCurve.preferencesWindowHeight"
    static let defaultSidebarWidth: CGFloat = 200
    static let minSidebarWidth: CGFloat = 180
    static let maxSidebarWidth: CGFloat = 320

    private static let toolbarIdentifier = NSToolbar.Identifier("org.macfancurve.preferences.toolbar")
    static let toggleSidebarToolbarItemIdentifier = NSToolbarItem.Identifier("org.macfancurve.toolbar.toggleSidebar")
    static let savePresetToolbarItemIdentifier = NSToolbarItem.Identifier("org.macfancurve.toolbar.savePreset")
    static let newPresetToolbarItemIdentifier = NSToolbarItem.Identifier("org.macfancurve.toolbar.newPreset")

    let viewModel: MacFanCurveViewModel
    private let forcedAppearance: NSAppearance?
    private let forceLegacyStyle: Bool
    let manageActivationPolicyDynamically: Bool
    private let userDefaults: UserDefaults

    var window: PreferencesWindow?
    var splitViewController: PreferencesSplitViewController?
    private var hasCenteredOnce = false
    var lastWindowFrameOrigin: NSPoint?
    var hasBoundDraftStateHandler = false
    var isHeadlessTestMode = false
    weak var observedSplitView: NSSplitView?
    nonisolated(unsafe) var splitViewObserver: NSObjectProtocol?
    private var isApplyingRestoredSidebarWidth = false
    private var isAnimatingSidebarToggle = false
    var sidebarToggleResetTask: Task<Void, Never>?
    var hasAppliedInitialSidebarWidth = false
    var hasUserResizedSidebar = false
    private var isConfiguringWindow = false
    private var lastKnownWindowSize = defaultSize

    init(
        viewModel: MacFanCurveViewModel,
        forcedAppearance: NSAppearance? = nil,
        forceLegacyStyle: Bool = false,
        manageActivationPolicyDynamically: Bool = false,
        userDefaults: UserDefaults = .standard
    ) {
        self.viewModel = viewModel
        self.forcedAppearance = forcedAppearance
        self.forceLegacyStyle = forceLegacyStyle
        self.manageActivationPolicyDynamically = manageActivationPolicyDynamically
        self.userDefaults = userDefaults
        super.init()
    }

    deinit {
        if let observer = splitViewObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Public API

    var isVisible: Bool {
        window?.isVisible ?? false
    }

    var activeWindow: NSWindow? {
        window
    }

    var currentSplitView: NSSplitView? {
        splitViewController?.splitView ?? observedSplitView
    }

    var currentSplitViewController: NSSplitViewController? {
        splitViewController
    }

    var currentSidebarWidth: CGFloat? {
        guard let splitView = currentSplitView,
              let sidebar = splitView.arrangedSubviews.first ?? splitView.subviews.first,
              !(splitViewController?.splitViewItems.first?.isCollapsed ?? false),
              !splitView.isSubviewCollapsed(sidebar),
              !sidebar.isHidden
        else {
            return nil
        }
        return sidebar.frame.width
    }

    func show(destination: PreferencesDestination? = nil, headlessForTesting: Bool = false) {
        let shouldGuardVisibleDestinationSwitch = !headlessForTesting
            && (window?.isVisible == true)
            && destination != nil
            && destination != viewModel.selectedDestination
            && viewModel.hasUnsavedDraftChanges

        if !shouldGuardVisibleDestinationSwitch {
            if let destination {
                viewModel.selectedDestination = destination
            } else if viewModel.selectedDestination == nil {
                viewModel.selectedDestination = viewModel.resolvedDefaultDestination
            }
        }

        let targetWindow = ensureWindow()
        viewModel.setPreferencesWindowVisible(true)
        viewModel.refreshLaunchAtLoginState()
        refreshLocalizedToolbar()
        refreshSaveToolbarItem()
        isHeadlessTestMode = headlessForTesting
        if headlessForTesting {
            targetWindow.alphaValue = 0
            targetWindow.ignoresMouseEvents = true
            targetWindow.setFrameOrigin(NSPoint(x: -4000, y: -4000))
            targetWindow.orderBack(nil)
        } else {
            if manageActivationPolicyDynamically, NSApp.activationPolicy() != .regular {
                NSApp.setActivationPolicy(.regular)
            }
            if lastWindowFrameOrigin == nil, !hasCenteredOnce {
                targetWindow.center()
                hasCenteredOnce = true
            }

            targetWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        refreshWindowActiveVisibility(for: targetWindow)
        attachAndRestoreSidebarIfNeeded()
        clearFocusIfNotEditing(scheduleDelayedPass: true)
        if shouldGuardVisibleDestinationSwitch, let destination {
            viewModel.requestSelectDestination(destination)
        }
    }

    func clearFocus() {
        window?.makeFirstResponder(nil)
    }

    private func clearFocusIfNotEditing(scheduleDelayedPass: Bool = false) {
        guard OutsideClickMonitorCenter.shared.activeRegistrationCount == 0 else { return }
        window?.makeFirstResponder(nil)
        DispatchQueue.main.async { [weak self] in
            guard let self, OutsideClickMonitorCenter.shared.activeRegistrationCount == 0 else { return }
            self.window?.makeFirstResponder(nil)
        }
        if scheduleDelayedPass {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(60))
                guard let self, OutsideClickMonitorCenter.shared.activeRegistrationCount == 0 else { return }
                self.window?.makeFirstResponder(nil)
            }
        }
    }

    func close() {
        window?.close()
    }

    func teardown() {
        viewModel.setPreferencesWindowVisible(false)
        viewModel.setPreferencesWindowActivelyVisible(false)
        teardownWindowForBackgroundIdle(orderOutWindow: true)
    }

    @discardableResult
    func ensureWindow() -> NSWindow {
        if let existing = window {
            return existing
        }

        let initialWindowSize = Self.loadWindowSize(from: userDefaults)

        let colorScheme: ColorScheme? = {
            guard let forcedAppearance else { return nil }
            return forcedAppearance.name == .darkAqua ? .dark : .light
        }()

        let vm = viewModel
        let sidebarRoot = PreferencesHostedPane(
            viewModel: vm,
            colorScheme: colorScheme,
            forceLegacyStyle: forceLegacyStyle
        ) {
            PreferencesSidebarView(viewModel: vm)
        }

        let detailRoot = PreferencesHostedPane(
            viewModel: vm,
            colorScheme: colorScheme,
            forceLegacyStyle: forceLegacyStyle
        ) {
            PreferencesDetailRootView(viewModel: vm)
        }

        let sidebarHosting = NSHostingController(rootView: sidebarRoot)
        sidebarHosting.sizingOptions = []
        let detailHosting = NSHostingController(rootView: detailRoot)
        detailHosting.sizingOptions = []

        let splitController = PreferencesSplitViewController()
        splitController.onSidebarToggleStart = { [weak self] in
            self?.beginSidebarToggleAnimationGuard()
        }

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarHosting)
        sidebarItem.minimumThickness = Self.minSidebarWidth
        sidebarItem.maximumThickness = Self.maxSidebarWidth
        sidebarItem.canCollapse = true
        sidebarItem.allowsFullHeightLayout = true
        sidebarItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        sidebarItem.holdingPriority = .init(260)

        let detailItem = NSSplitViewItem(viewController: detailHosting)
        detailItem.minimumThickness = Self.minSize.width - Self.maxSidebarWidth
        detailItem.allowsFullHeightLayout = true
        detailItem.holdingPriority = .init(250)

        splitController.addSplitViewItem(sidebarItem)
        splitController.addSplitViewItem(detailItem)

        isConfiguringWindow = true
        defer { isConfiguringWindow = false }

        let created = PreferencesWindow(
            contentRect: NSRect(origin: .zero, size: initialWindowSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false,
            enforcedContentMinSize: Self.minSize,
            enforcedContentMaxSize: Self.maxSize
        )
        created.title = "MacFanCurve"
        created.titlebarAppearsTransparent = true
        created.titleVisibility = .hidden
        created.toolbarStyle = .unified
        created.isReleasedWhenClosed = false
        created.initialFirstResponder = nil
        created.collectionBehavior = [.moveToActiveSpace]
        created.appearance = forcedAppearance
        created.delegate = self
        configureDraftAndShortcutCallbacks(on: created)
        created.contentViewController = splitController
        self.splitViewController = splitController

        let toolbar = NSToolbar(identifier: Self.toolbarIdentifier)
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        created.toolbar = toolbar

        created.setContentSize(initialWindowSize)
        created.contentMinSize = Self.minSize
        created.contentMaxSize = Self.maxSize
        restoreSavedWindowOriginIfNeeded(on: created)

        self.window = created
        self.lastKnownWindowSize = initialWindowSize
        self.hasAppliedInitialSidebarWidth = false
        self.hasUserResizedSidebar = false

        refreshSaveToolbarItem()
        attachAndRestoreSidebarIfNeeded()
        return created
    }

    // MARK: - NSToolbarDelegate

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        if viewModel.hasFans {
            return [
                Self.toggleSidebarToolbarItemIdentifier,
                .sidebarTrackingSeparator,
                .flexibleSpace,
                Self.savePresetToolbarItemIdentifier,
                Self.newPresetToolbarItemIdentifier,
            ]
        }
        return [Self.toggleSidebarToolbarItemIdentifier, .sidebarTrackingSeparator]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        if itemIdentifier == Self.toggleSidebarToolbarItemIdentifier {
            return makeToggleSidebarToolbarItem()
        }
        if itemIdentifier == Self.savePresetToolbarItemIdentifier, viewModel.hasFans {
            return makeSavePresetToolbarItem()
        }
        guard itemIdentifier == Self.newPresetToolbarItemIdentifier, viewModel.hasFans else {
            return nil
        }
        let label = MacFanCurveL10n.string("preset.action.new")
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = label
        item.paletteLabel = label
        item.toolTip = MacFanCurveL10n.string("preset.action.new_help")
        item.image = NSImage(systemSymbolName: "plus", accessibilityDescription: label)
        item.isBordered = true
        item.autovalidates = false
        item.target = self
        item.action = #selector(handleNewPresetToolbarAction(_:))
        return item
    }

    @objc func handleSavePresetToolbarAction(_ sender: Any?) {
        performSavePresetDraftAction()
    }

    @objc private func handleNewPresetToolbarAction(_ sender: Any?) {
        performCreateNewPresetAction()
    }

    // MARK: - Sidebar Width Restoration & Observation

    func attachAndRestoreSidebarIfNeeded() {
        enforceWindowSizingBounds()
        guard let splitView = currentSplitView,
              splitView.arrangedSubviews.count >= 2
        else {
            return
        }
        window?.contentView?.layoutSubtreeIfNeeded()

        if observedSplitView !== splitView {
            if let observer = splitViewObserver {
                NotificationCenter.default.removeObserver(observer)
                splitViewObserver = nil
            }
            observedSplitView = splitView
            splitViewObserver = NotificationCenter.default.addObserver(
                forName: NSSplitView.didResizeSubviewsNotification,
                object: splitView,
                queue: .main
            ) { [weak self, weak splitView] _ in
                Task { @MainActor [weak self, weak splitView] in
                    guard let self, let splitView else { return }
                    self.handleSplitViewDidResize(splitView)
                }
            }
        }

        if !hasAppliedInitialSidebarWidth {
            let savedWidth = Self.loadSidebarWidth(from: userDefaults)
            applyRestoredSidebarWidth(savedWidth, to: splitView)
            hasAppliedInitialSidebarWidth = true

            Task { @MainActor [weak self, weak splitView] in
                try? await Task.sleep(for: .milliseconds(45))
                guard let self else { return }
                self.enforceWindowSizingBounds()
                guard let splitView, !self.hasUserResizedSidebar, !self.isAnimatingSidebarToggle else { return }
                if let current = self.currentSidebarWidth, abs(current - savedWidth) > 1.0 {
                    self.applyRestoredSidebarWidth(savedWidth, to: splitView)
                }
            }
        }
    }

    private func beginSidebarToggleAnimationGuard() {
        sidebarToggleResetTask?.cancel()
        isAnimatingSidebarToggle = true
        sidebarToggleResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(360))
            guard !Task.isCancelled else { return }
            self?.isAnimatingSidebarToggle = false
        }
    }

    private func applyRestoredSidebarWidth(_ width: CGFloat, to splitView: NSSplitView) {
        let clamped = Self.clampedSidebarWidth(width)
        isApplyingRestoredSidebarWidth = true
        splitView.setPosition(clamped, ofDividerAt: 0)
        splitView.layoutSubtreeIfNeeded()
        isApplyingRestoredSidebarWidth = false
    }

    private func handleSplitViewDidResize(_ splitView: NSSplitView) {
        guard !isApplyingRestoredSidebarWidth,
              !isAnimatingSidebarToggle,
              hasAppliedInitialSidebarWidth
        else { return }
        guard !(splitViewController?.splitViewItems.first?.isCollapsed ?? false) else { return }
        guard let sidebar = splitView.arrangedSubviews.first ?? splitView.subviews.first else { return }
        guard !splitView.isSubviewCollapsed(sidebar), !sidebar.isHidden else { return }

        let width = sidebar.frame.width
        guard width >= Self.minSidebarWidth - 1.0 else { return }

        hasUserResizedSidebar = true
        Self.saveSidebarWidth(width, to: userDefaults)
    }

    private func enforceWindowSizingBounds() {
        guard let window else { return }
        if window.contentMinSize != Self.minSize {
            window.contentMinSize = Self.minSize
        }
        if window.contentMaxSize.width < 10_000 || window.contentMaxSize.height < 10_000 {
            window.contentMaxSize = Self.maxSize
        }
        let minFrameSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: Self.minSize)).size
        if window.frame.width < minFrameSize.width - 0.5 || window.frame.height < minFrameSize.height - 0.5 {
            var frame = window.frame
            frame.size.width = max(frame.size.width, minFrameSize.width)
            frame.size.height = max(frame.size.height, minFrameSize.height)
            window.setFrame(frame, display: true)
        }
    }

    // MARK: - NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        enforceWindowSizingBounds()
        clearFocusIfNotEditing(scheduleDelayedPass: false)
    }

    func windowDidUpdate(_ notification: Notification) {
        enforceWindowSizingBounds()
        if observedSplitView == nil {
            attachAndRestoreSidebarIfNeeded()
        }
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        let minFrameSize = sender.frameRect(forContentRect: NSRect(origin: .zero, size: Self.minSize)).size
        return NSSize(
            width: max(frameSize.width, minFrameSize.width),
            height: max(frameSize.height, minFrameSize.height)
        )
    }

    func windowDidResize(_ notification: Notification) {
        guard !isConfiguringWindow, let window, !window.inLiveResize else { return }
        let currentSize = window.contentView?.bounds.size ?? window.frame.size
        guard abs(currentSize.width - lastKnownWindowSize.width) >= 1.0
                || abs(currentSize.height - lastKnownWindowSize.height) >= 1.0
        else {
            return
        }
        persistCurrentWindowSize(for: window)
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let window else { return }
        persistCurrentWindowSize(for: window)
    }

    func persistCurrentWindowSize(for window: NSWindow) {
        let currentSize = Self.clampedWindowSize(window.contentView?.bounds.size ?? window.frame.size)
        lastKnownWindowSize = currentSize
        Self.saveWindowSize(currentSize, to: userDefaults)
    }
}
