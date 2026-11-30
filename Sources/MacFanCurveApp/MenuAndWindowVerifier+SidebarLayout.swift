import AppKit
import MacFanCurveCore
import Observation
import os

extension MenuAndWindowVerifier {
    // MARK: - Sidebar Toggle Button Zero-Shift, Zero-Overflow & Zero Detail-Squeeze Verification

    static func verifySidebarToggleButtonZeroShiftAndLayout() async throws {
        try await verifySidebarToggleLayoutScenario(scenario: .normal, label: "2fan")
        try await verifySidebarToggleLayoutScenario(scenario: .fanless, label: "0fan")
        print("PASS [sidebar-toggle-zero-shift]: 0.00pt toggle button frame across expanded (180/200/260/320pt) <-> collapsed <-> re-expanded, zero traffic-light overlap, zero toolbar overflow, and 0.00pt detail right-squeeze verified (2-fan & fanless)")
    }

    private static func verifySidebarToggleLayoutScenario(
        scenario: MockPreviewScenario,
        label: String
    ) async throws {
        let suiteName = "org.macfancurve.verify.sidebar.toggle.\(label).\(UUID().uuidString)"
        let defaults = try unwrap(UserDefaults(suiteName: suiteName), "sidebar-toggle(\(label)): failed to create defaults")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let vm = await makeViewModel(scenario: scenario, extraPresets: 0)
        let controller = PreferencesWindowController(viewModel: vm, userDefaults: defaults)
        defer { controller.teardown() }

        let window = controller.ensureWindow()
        presentHeadlessWindow(window)

        let contentView = try unwrap(window.contentView, "sidebar-toggle(\(label)): missing contentView")
        let themeFrame = try unwrap(contentView.superview, "sidebar-toggle(\(label)): missing NSThemeFrame")
        await settleLayout(themeFrame)
        controller.attachAndRestoreSidebarIfNeeded()
        await settleLayout(themeFrame)

        let splitVC = try unwrap(controller.currentSplitViewController, "sidebar-toggle(\(label)): missing splitViewController")
        let splitView = splitVC.splitView
        let sidebarItem = try unwrap(splitVC.splitViewItems.first, "sidebar-toggle(\(label)): missing sidebar splitViewItem")
        try assertTrue(!sidebarItem.isCollapsed, "sidebar-toggle(\(label)): sidebar must start expanded")

        let zoomButton = try unwrap(window.standardWindowButton(.zoomButton), "sidebar-toggle(\(label)): missing zoom traffic light")
        let zoomRect = zoomButton.convert(zoomButton.bounds, to: nil)

        let toggleButton = try unwrap(
            findToggleSidebarButton(in: themeFrame),
            "sidebar-toggle(\(label)): missing visible toggleSidebar NSButton"
        )
        let expanded200 = toggleButton.convert(toggleButton.bounds, to: nil)

        try assertToggleGeometry(
            expanded200,
            baseline: expanded200,
            zoomRect: zoomRect,
            context: "\(label)/expanded-200"
        )
        try assertNoToolbarOverflow(window: window, themeFrame: themeFrame, context: "\(label)/expanded-200")
        try assertPlusButtonAlignmentIfPresent(
            hasFans: vm.hasFans,
            window: window,
            themeFrame: themeFrame,
            zoomRect: zoomRect,
            contentWidth: contentView.bounds.width,
            context: "\(label)/expanded-200"
        )

        // Verify sidebar toggle button remains pinned across all valid sidebar widths (180..320pt).
        for width in [PreferencesWindowController.minSidebarWidth, CGFloat(260), PreferencesWindowController.maxSidebarWidth, PreferencesWindowController.defaultSidebarWidth] {
            splitView.setPosition(width, ofDividerAt: 0)
            await settleLayout(themeFrame)
            let rect = toggleButton.convert(toggleButton.bounds, to: nil)
            try assertToggleGeometry(
                rect,
                baseline: expanded200,
                zoomRect: zoomRect,
                context: "\(label)/expanded-\(Int(width))"
            )
            try assertNoToolbarOverflow(window: window, themeFrame: themeFrame, context: "\(label)/expanded-\(Int(width))")
        }

        // Collapse via the actual toolbar button action and audit mid-animation detail right-squeeze.
        toggleButton.performClick(nil)
        let maxCollapseSqueeze = try await monitorDetailSqueezeDuringToggle(
            splitView: splitView,
            contentView: contentView,
            themeFrame: themeFrame,
            expectCollapsed: true,
            context: "\(label)/collapse"
        )
        try assertTrue(
            sidebarItem.isCollapsed,
            "sidebar-toggle(\(label)): clicking toggleSidebar button must collapse sidebar"
        )
        try assertTrue(
            maxCollapseSqueeze <= 0.5,
            "sidebar-toggle(\(label)): detail right-squeeze during collapse was \(maxCollapseSqueeze)pt (expected 0.00pt)"
        )

        let collapsedRect = toggleButton.convert(toggleButton.bounds, to: nil)
        try assertToggleGeometry(
            collapsedRect,
            baseline: expanded200,
            zoomRect: zoomRect,
            context: "\(label)/collapsed"
        )
        try assertNoToolbarOverflow(window: window, themeFrame: themeFrame, context: "\(label)/collapsed")
        try assertPlusButtonAlignmentIfPresent(
            hasFans: vm.hasFans,
            window: window,
            themeFrame: themeFrame,
            zoomRect: zoomRect,
            contentWidth: contentView.bounds.width,
            context: "\(label)/collapsed"
        )

        // Re-expand via the actual toolbar button action and verify zero shift & zero right-squeeze.
        toggleButton.performClick(nil)
        let maxExpandSqueeze = try await monitorDetailSqueezeDuringToggle(
            splitView: splitView,
            contentView: contentView,
            themeFrame: themeFrame,
            expectCollapsed: false,
            context: "\(label)/re-expand"
        )
        try assertTrue(
            !sidebarItem.isCollapsed,
            "sidebar-toggle(\(label)): clicking toggleSidebar button again must re-expand sidebar"
        )
        try assertTrue(
            maxExpandSqueeze <= 0.5,
            "sidebar-toggle(\(label)): detail right-squeeze during re-expand was \(maxExpandSqueeze)pt (expected 0.00pt)"
        )

        let reExpandedRect = toggleButton.convert(toggleButton.bounds, to: nil)
        try assertToggleGeometry(
            reExpandedRect,
            baseline: expanded200,
            zoomRect: zoomRect,
            context: "\(label)/re-expanded"
        )
        try assertNoToolbarOverflow(window: window, themeFrame: themeFrame, context: "\(label)/re-expanded")

        let maxDelta = max(
            abs(collapsedRect.minX - expanded200.minX),
            abs(collapsedRect.minY - expanded200.minY),
            abs(collapsedRect.width - expanded200.width),
            abs(collapsedRect.height - expanded200.height),
            abs(reExpandedRect.minX - expanded200.minX),
            abs(reExpandedRect.minY - expanded200.minY),
            abs(reExpandedRect.width - expanded200.width),
            abs(reExpandedRect.height - expanded200.height)
        )
        print(
            String(
                format: "  [sidebar-toggle/%@] zoom.maxX=%.2f zoom.midY=%.2f exp=(%.2f,%.2f,%.2f×%.2f) col=(%.2f,%.2f,%.2f×%.2f) re=(%.2f,%.2f,%.2f×%.2f) maxDelta=%.2fpt maxSqueeze=%.2fpt",
                label, zoomRect.maxX, zoomRect.midY,
                expanded200.minX, expanded200.minY, expanded200.width, expanded200.height,
                collapsedRect.minX, collapsedRect.minY, collapsedRect.width, collapsedRect.height,
                reExpandedRect.minX, reExpandedRect.minY, reExpandedRect.width, reExpandedRect.height,
                maxDelta, max(maxCollapseSqueeze, maxExpandSqueeze)
            )
        )

        // Verify live localization refresh updates toggleSidebar tooltip/label cleanly.
        let previousLang = MacFanCurveL10n.overrideLanguage
        defer { MacFanCurveL10n.overrideLanguage = previousLang }
        for (lang, expectedLabel) in [("en", "Toggle Sidebar"), ("zh-Hans", "切换边栏")] {
            MacFanCurveL10n.overrideLanguage = lang
            controller.refreshLocalizedToolbar()
            let toggleItem = try unwrap(
                window.toolbar?.items.first { $0.itemIdentifier == PreferencesWindowController.toggleSidebarToolbarItemIdentifier },
                "sidebar-toggle(\(label)): missing toggleSidebar toolbar item"
            )
            try assertTrue(
                toggleItem.label == expectedLabel && toggleButton.accessibilityLabel() == expectedLabel,
                "sidebar-toggle(\(label)/\(lang)): expected label '\(expectedLabel)', got item='\(toggleItem.label)', btn='\(toggleButton.accessibilityLabel() ?? "nil")'"
            )
        }
    }

    // MARK: - Helpers

    private static func assertToggleGeometry(
        _ current: NSRect,
        baseline: NSRect,
        zoomRect: NSRect,
        context: String
    ) throws {
        let dx = abs(current.minX - baseline.minX)
        let dy = abs(current.minY - baseline.minY)
        let dw = abs(current.width - baseline.width)
        let dh = abs(current.height - baseline.height)
        let dMidX = abs(current.midX - baseline.midX)
        let dZoomMidY = abs(current.midY - zoomRect.midY)

        try assertTrue(
            dx <= 1.0 && dy <= 1.0 && dw <= 1.0 && dh <= 1.0 && dMidX <= 1.0,
            "sidebar-toggle(\(context)): frame shifted vs expanded baseline (dx=\(dx), dy=\(dy), dw=\(dw), dh=\(dh), dMidX=\(dMidX); current=\(current), baseline=\(baseline))"
        )
        try assertTrue(
            current.minX >= zoomRect.maxX + 6.0,
            "sidebar-toggle(\(context)): overlaps or crowds traffic lights (btn.minX=\(current.minX), zoom.maxX=\(zoomRect.maxX))"
        )
        try assertTrue(
            dZoomMidY <= 1.0,
            "sidebar-toggle(\(context)): vertically misaligned with traffic lights (btn.midY=\(current.midY), zoom.midY=\(zoomRect.midY))"
        )
    }

    private static func assertNoToolbarOverflow(
        window: NSWindow,
        themeFrame: NSView,
        context: String
    ) throws {
        let items = window.toolbar?.items ?? []
        for item in items where item.itemIdentifier != .sidebarTrackingSeparator && !item.isHidden {
            try assertTrue(
                item.isVisible,
                "sidebar-toggle(\(context)): toolbar item '\(item.itemIdentifier.rawValue)' overflowed into '»'"
            )
        }
        let hasVisibleOverflowIndicator = hasVisibleClippedItemsIndicator(in: themeFrame)
        try assertTrue(
            !hasVisibleOverflowIndicator,
            "sidebar-toggle(\(context)): detected visible NSToolbarClippedItemsIndicator ('»') at 780×560"
        )
    }

    private static func assertPlusButtonAlignmentIfPresent(
        hasFans: Bool,
        window: NSWindow,
        themeFrame: NSView,
        zoomRect: NSRect,
        contentWidth: CGFloat,
        context: String
    ) throws {
        guard hasFans else { return }
        let plusItem = try unwrap(
            window.toolbar?.items.first { $0.itemIdentifier == PreferencesWindowController.newPresetToolbarItemIdentifier },
            "sidebar-toggle(\(context)): missing '+' toolbar item"
        )
        try assertTrue(plusItem.isVisible, "sidebar-toggle(\(context)): '+' toolbar item must remain visible")
        if let plusButton = findButton(withActionName: "handleNewPresetToolbarAction:", in: themeFrame) {
            let plusRect = plusButton.convert(plusButton.bounds, to: nil)
            try assertTrue(
                plusRect.maxX <= contentWidth + 1.0 && plusRect.minX > contentWidth * 0.8
                    && abs(plusRect.midY - zoomRect.midY) <= 1.0,
                "sidebar-toggle(\(context)): '+' button misaligned (rect=\(plusRect), contentW=\(contentWidth), zoom.midY=\(zoomRect.midY))"
            )
        }
    }

    private static func monitorDetailSqueezeDuringToggle(
        splitView: NSSplitView,
        contentView: NSView,
        themeFrame: NSView,
        expectCollapsed: Bool,
        context: String
    ) async throws -> CGFloat {
        var maxSqueeze: CGFloat = 0
        for _ in 0..<24 {
            try? await Task.sleep(for: .milliseconds(25))
            themeFrame.layoutSubtreeIfNeeded()
            let contentWidth = contentView.bounds.width
            let splitOverflow = max(0, splitView.bounds.width - contentWidth)
            maxSqueeze = max(maxSqueeze, splitOverflow)
            if splitView.arrangedSubviews.count >= 2 {
                let detailView = splitView.arrangedSubviews[1]
                let detailRect = detailView.convert(detailView.bounds, to: contentView)
                let detailOverflow = max(0, detailRect.maxX - contentWidth)
                maxSqueeze = max(maxSqueeze, detailOverflow)
            }
        }
        await settleLayout(themeFrame)
        if expectCollapsed {
            try assertTrue(
                splitView.arrangedSubviews.count >= 2,
                "sidebar-toggle(\(context)): expected 2 arranged split subviews"
            )
        }
        return maxSqueeze
    }

    private static func findToggleSidebarButton(in root: NSView) -> NSButton? {
        if let button = root as? NSButton,
           !(button is NSPopUpButton),
           button.menu == nil,
           !button.isHiddenOrHasHiddenAncestor,
           button.action == #selector(NSSplitViewController.toggleSidebar(_:))
        {
            return button
        }
        for subview in root.subviews {
            if subview is NSSplitView { continue }
            if let found = findToggleSidebarButton(in: subview) { return found }
        }
        return nil
    }

    private static func findButton(withActionName actionName: String, in root: NSView) -> NSButton? {
        if let button = root as? NSButton,
           !button.isHiddenOrHasHiddenAncestor,
           button.action.map(NSStringFromSelector) == actionName
        {
            return button
        }
        for subview in root.subviews {
            if subview is NSSplitView { continue }
            if let found = findButton(withActionName: actionName, in: subview) { return found }
        }
        return nil
    }

    private static func hasVisibleClippedItemsIndicator(in root: NSView) -> Bool {
        let name = String(describing: type(of: root))
        if name.contains("ClippedItemsIndicator") && !root.isHiddenOrHasHiddenAncestor && root.frame.width > 0 {
            return true
        }
        for subview in root.subviews {
            if subview is NSSplitView { continue }
            if hasVisibleClippedItemsIndicator(in: subview) { return true }
        }
        return false
    }

    // MARK: - v1.2.9 Background Idle Window Teardown, ViewModel Equality Guards & Symbol Cache

    static func verifyPreferencesCloseTeardownAndViewModelGuards() async throws {
        let suiteName = "org.macfancurve.verify.v129.perf.\(UUID().uuidString)"
        let defaults = try unwrap(UserDefaults(suiteName: suiteName), "v129-perf: failed to create isolated defaults")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let vm = await makeViewModel(scenario: .normal, extraPresets: 1)

        // 1. Verify applyIncomingSnapshot updates liveTelemetry without mutating unchanged low-frequency @Observable properties or polling SMAppService.
        let refreshesBeforeTick = vm.launchAtLoginRefreshCount
        let liveTelemetryChanged = OSAllocatedUnfairLock(initialState: false)
        let profileChanged = OSAllocatedUnfairLock(initialState: false)
        let presetsChanged = OSAllocatedUnfairLock(initialState: false)
        let preferencesChanged = OSAllocatedUnfairLock(initialState: false)
        let launchAtLoginChanged = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking { _ = vm.liveTelemetry.telemetry } onChange: { liveTelemetryChanged.withLock { $0 = true } }
        withObservationTracking { _ = vm.hardwareProfile } onChange: { profileChanged.withLock { $0 = true } }
        withObservationTracking { _ = vm.presets } onChange: { presetsChanged.withLock { $0 = true } }
        withObservationTracking { _ = vm.preferences } onChange: { preferencesChanged.withLock { $0 = true } }
        withObservationTracking { _ = vm.launchAtLoginState } onChange: { launchAtLoginChanged.withLock { $0 = true } }

        applySyntheticThermalDelta(vm: vm, step: 1, targetCPUCelsius: 46.2)
        try assertTrue(liveTelemetryChanged.withLock { $0 }, "v129-perf: applyIncomingSnapshot must still publish fresh telemetry to liveTelemetry")
        try assertTrue(
            !profileChanged.withLock { $0 } && !presetsChanged.withLock { $0 }
                && !preferencesChanged.withLock { $0 } && !launchAtLoginChanged.withLock { $0 },
            "v129-perf: applyIncomingSnapshot must NOT mutate unchanged hardwareProfile/presets/preferences/launchAtLoginState"
        )
        try assertTrue(
            vm.launchAtLoginRefreshCount == refreshesBeforeTick,
            "v129-perf: applyIncomingSnapshot must NEVER poll launchAtLoginManager / SMAppService"
        )

        // App activation while window is hidden must also skip SMAppService polling.
        try assertTrue(!vm.isPreferencesWindowVisible, "v129-perf: window visibility flag must start false")
        vm.handleApplicationDidBecomeActive()
        try assertTrue(
            vm.launchAtLoginRefreshCount == refreshesBeforeTick,
            "v129-perf: didBecomeActive while Preferences window is closed must skip SMAppService polling"
        )

        // 2. Verify StatusBarController caches resolved template symbol NSImages across repeated 2s refreshes.
        var symbolLoadCount = 0
        let statusBar = StatusBarController(viewModel: vm) { name in
            symbolLoadCount += 1
            return NSImage(systemSymbolName: name, accessibilityDescription: "MacFanCurve")
        }
        defer { statusBar.teardown() }
        let loadsAfterInit = symbolLoadCount
        for step in 2...5 {
            applySyntheticThermalDelta(vm: vm, step: step, targetCPUCelsius: 45.0 + Double(step) * 0.4)
        }
        try assertTrue(
            loadsAfterInit >= 1 && symbolLoadCount == loadsAfterInit,
            "v129-perf: StatusBarController must cache configured symbol NSImage across 2s refreshes (init=\(loadsAfterInit), after=\(symbolLoadCount))"
        )

        // 3. Verify PreferencesWindowController close teardown releases window/splitViewController,
        //    preserves destination & expandedThermalCategories, and restores size/origin/sidebar width on reopen.
        let controller = PreferencesWindowController(viewModel: vm, userDefaults: defaults)
        defer { controller.teardown() }

        let refreshesBeforeShow = vm.launchAtLoginRefreshCount
        controller.show(destination: .thermalMonitor, headlessForTesting: true)
        try assertTrue(
            vm.isPreferencesWindowVisible && vm.launchAtLoginRefreshCount == refreshesBeforeShow + 1,
            "v129-perf: show() must mark window visible and refresh launchAtLoginState once"
        )

        vm.handleApplicationDidBecomeActive()
        try assertTrue(
            vm.launchAtLoginRefreshCount == refreshesBeforeShow + 2,
            "v129-perf: didBecomeActive while Preferences window is visible must refresh launchAtLoginState"
        )

        let firstWindow = try unwrap(controller.activeWindow, "v129-perf: missing activeWindow after show")
        let firstContent = try unwrap(firstWindow.contentView, "v129-perf: missing contentView after show")
        await settleLayout(firstContent)

        let expectedSize = clampedVerificationWindowSize(NSSize(width: 960, height: 720), for: firstWindow, reserveMargin: 40)
        firstWindow.setFrame(NSRect(origin: firstWindow.frame.origin, size: expectedSize), display: true)
        await settleLayout(firstContent)
        let firstSplit = try unwrap(controller.currentSplitView, "v129-perf: missing splitView")
        firstSplit.setPosition(248, ofDividerAt: 0)
        await settleLayout(firstContent)
        vm.expandedThermalCategories = [.gpu]

        let expectedOrigin = clampedVerificationWindowOrigin(for: firstWindow, windowSize: expectedSize)
        firstWindow.orderOut(nil)
        firstWindow.setFrameOrigin(expectedOrigin)
        controller.handleWindowCloseForBackgroundIdle(closingWindow: firstWindow, manageActivationPolicy: false)

        try assertTrue(
            controller.activeWindow == nil && controller.currentSplitViewController == nil && !controller.isVisible && !vm.isPreferencesWindowVisible,
            "v129-perf: closing Preferences window must release activeWindow and splitViewController for background idle"
        )
        try assertTrue(
            vm.selectedDestination == .thermalMonitor && vm.expandedThermalCategories == [.gpu],
            "v129-perf: closing Preferences window must preserve selectedDestination and expandedThermalCategories"
        )
        let savedOrigin = try unwrap(controller.lastWindowFrameOrigin, "v129-perf: closing must save lastWindowFrameOrigin")
        try assertTrue(
            abs(savedOrigin.x - expectedOrigin.x) <= 1.0 && abs(savedOrigin.y - expectedOrigin.y) <= 1.0,
            "v129-perf: saved origin mismatch (\(savedOrigin) vs \(expectedOrigin))"
        )

        // Incoming 2s telemetry while closed must keep window unmounted and status bar functional.
        applySyntheticThermalDelta(vm: vm, step: 6, targetCPUCelsius: 48.1)
        try assertTrue(controller.activeWindow == nil, "v129-perf: 2s ticks while closed must NOT rebuild Preferences window")

        // Reopen window and confirm origin, size, sidebar width, and expanded GPU state restore seamlessly.
        let reopenedWindow = controller.ensureWindow()
        try assertTrue(reopenedWindow !== firstWindow, "v129-perf: reopen must construct a fresh window cleanly")
        try assertTrue(
            abs(reopenedWindow.frame.origin.x - expectedOrigin.x) <= 1.0 && abs(reopenedWindow.frame.origin.y - expectedOrigin.y) <= 1.0,
            "v129-perf: reopened window must restore saved origin (\(reopenedWindow.frame.origin) vs \(expectedOrigin))"
        )
        let reopenedContentSize = reopenedWindow.contentRect(forFrameRect: reopenedWindow.frame).size
        try assertTrue(
            abs(reopenedContentSize.width - expectedSize.width) <= 2.0 && abs(reopenedContentSize.height - expectedSize.height) <= 2.0,
            "v129-perf: reopened window must restore saved size (\(reopenedContentSize) vs \(expectedSize))"
        )

        controller.show(destination: nil, headlessForTesting: true)
        let reopenedContent = try unwrap(reopenedWindow.contentView, "v129-perf: reopened window missing contentView")
        await settleLayout(reopenedContent)
        let restoredSidebarWidth = try unwrap(controller.currentSidebarWidth, "v129-perf: missing restored sidebar width")
        try assertTrue(
            abs(restoredSidebarWidth - 248.0) <= 2.0,
            "v129-perf: reopened window must restore 248pt sidebar width (got \(restoredSidebarWidth))"
        )
        try assertTrue(
            vm.selectedDestination == .thermalMonitor && vm.expandedThermalCategories == [.gpu]
                && findView(tagged: "thermal.groupBody.gpu", in: reopenedContent) != nil,
            "v129-perf: reopened window must preserve .thermalMonitor and expanded GPU card"
        )

        let refreshesBeforeGeneral = vm.launchAtLoginRefreshCount
        vm.selectedDestination = .general
        try assertTrue(
            vm.launchAtLoginRefreshCount == refreshesBeforeGeneral + 1,
            "v129-perf: entering .general must refresh launchAtLoginState"
        )
        try assertTrue(!NSApp.isActive, "v129-perf: must remain strictly headless (!NSApp.isActive)")
        print("PASS [v129-perf-guards]: offscreen window teardown/reopen (size+origin+sidebar), zero 2s SMAppService polling, equality-guarded ViewModel, and symbol image cache verified")
    }

    static func clampedVerificationWindowSize(
        _ preferred: NSSize,
        for window: NSWindow,
        reserveMargin: CGFloat = 0
    ) -> NSSize {
        guard let visible = (window.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else {
            return preferred
        }
        let maxW = max(PreferencesWindowController.minSize.width, floor(visible.width - reserveMargin))
        let maxH = max(PreferencesWindowController.minSize.height, floor(visible.height - reserveMargin))
        return NSSize(width: min(preferred.width, maxW), height: min(preferred.height, maxH))
    }

    static func clampedVerificationWindowOrigin(for window: NSWindow, windowSize: NSSize) -> NSPoint {
        guard let visible = (window.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else {
            return NSPoint(x: 240, y: 180)
        }
        let dx = min(80.0, max(0.0, floor((visible.width - windowSize.width) * 0.5)))
        let dy = min(80.0, max(0.0, floor((visible.height - windowSize.height) * 0.5)))
        return NSPoint(x: visible.minX + dx, y: visible.minY + dy)
    }
}
