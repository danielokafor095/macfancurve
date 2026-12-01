import AppKit
import MacFanCurveCore
import SwiftUI

extension MenuAndWindowVerifier {
    // MARK: - 4. Fixed-Speed Linked Switch Module (Below Sliders) & Zero Percent Unit

    static func verifyFixedSpeedLinkedSwitchAndNoPercentUnit() async throws {
        let previousLang = MacFanCurveL10n.overrideLanguage
        defer { MacFanCurveL10n.overrideLanguage = previousLang }

        let cases: [(lang: String, dualTitle: String, multiTitle: String, dualLinkedCap: String, dualIndCap: String, multiLinkedCap: String, multiIndCap: String)] = [
            ("zh-Hans", "同步控制左右风扇", "同步控制全部 3 个风扇", "左右风扇保持相同目标转速", "可分别设置左右风扇的目标转速", "全部 3 个风扇保持相同目标转速", "可分别设置各个风扇的目标转速"),
            ("en", "Link Left & Right Fans", "Link All 3 Fans", "Both fans follow the same target RPM", "Set target RPM independently for each fan", "All 3 fans follow the same target RPM", "Set target RPM independently for each fan"),
        ]

        for c in cases {
            MacFanCurveL10n.overrideLanguage = c.lang
            let vm = await makeViewModel(scenario: .normal, extraPresets: 0)
            let fixed = try vm.service.presetStore.createPreset(
                name: "Fixed Switch Test",
                icon: "fanblades",
                mode: .custom(.linked(rpm: 4000))
            )
            vm.presets = vm.service.presetStore.presets
            vm.selectedDestination = .preset(fixed.id)

            let size = NSSize(width: 560, height: 520)
            let host = NSHostingView(
                rootView: PreferencesDetailRootView(viewModel: vm)
                    .frame(width: size.width, height: size.height)
                    .environment(\.locale, Locale(identifier: c.lang))
            )
            let win = makeOffscreenWindow(contentView: host, size: size)
            defer { win.orderOut(nil) }
            await settleLayout(host)

            let switchRect = try viewRect(tagged: "preset.linkedSwitch", in: host)
            let labelRect = try viewRect(tagged: "preset.linkedSwitch.label", in: host)
            let captionRect = try viewRect(tagged: "preset.linkedSwitch.caption", in: host)
            let toggleRect = try viewRect(tagged: "preset.linkedSwitch.toggle", in: host)
            let rpmRowRect = try viewRect(tagged: "preset.rpmRow", in: host)
            let scaleRect = try viewRect(tagged: "preset.rpmScale", in: host)
            let minScaleRect = try viewRect(tagged: "preset.rpmScale.min", in: host)
            let maxScaleRect = try viewRect(tagged: "preset.rpmScale.max", in: host)
            let cardRect = try viewRect(tagged: "preset.card", in: host).insetBy(dx: -2, dy: -2)
            let fixedCardRect = try viewRect(tagged: "fixed.card.speed", in: host).insetBy(dx: -2, dy: -2)
            let modeCardRect = try viewRect(tagged: "preset.modeCard", in: host)
            let modePickerRect = try viewRect(tagged: "preset.modePicker", in: host)

            try assertTrue(
                switchRect.width > 0 && switchRect.height > 0
                    && cardRect.contains(switchRect) && fixedCardRect.contains(switchRect),
                "fixed-switch(\(c.lang)): invalid or escaped preset.linkedSwitch frame \(switchRect)"
            )
            try assertTrue(
                modeCardRect.insetBy(dx: -2, dy: -2).contains(modePickerRect)
                    && findView(tagged: "preset.modeSwitcher", in: host) == nil,
                "fixed-switch(\(c.lang)): mode picker must live inside preset.modeCard without legacy modeSwitcher"
            )
            let modeAboveCard = host.isFlipped
                ? (modeCardRect.maxY <= fixedCardRect.minY + 4.0)
                : (modeCardRect.minY >= fixedCardRect.maxY - 4.0)
            try assertTrue(
                modeAboveCard,
                "fixed-switch(\(c.lang)): preset.modeCard must sit ABOVE fixed.card.speed"
            )
            let switchAboveRPMRow = host.isFlipped
                ? (switchRect.maxY <= rpmRowRect.minY + 1.0)
                : (switchRect.minY >= rpmRowRect.maxY - 1.0)
            try assertTrue(
                switchAboveRPMRow,
                "fixed-switch(\(c.lang)): preset.linkedSwitch must sit ABOVE preset.rpmRow (switch=\(switchRect), rpmRow=\(rpmRowRect))"
            )
            let captionBelowLabel = host.isFlipped
                ? (captionRect.minY >= labelRect.maxY - 1.0)
                : (captionRect.maxY <= labelRect.minY + 1.0)
            try assertTrue(
                abs(labelRect.minX - rpmRowRect.minX) <= 3.0
                    && abs(captionRect.minX - labelRect.minX) <= 2.0
                    && captionBelowLabel
                    && labelRect.maxX <= toggleRect.minX + 1.0
                    && abs(toggleRect.maxX - rpmRowRect.maxX) <= 4.0,
                "fixed-switch(\(c.lang)): expected left-aligned title+caption and right-aligned toggle (label=\(labelRect), caption=\(captionRect), toggle=\(toggleRect), rpmRow=\(rpmRowRect))"
            )
            try assertTrue(
                scaleRect.width > 0 && scaleRect.height > 0 && fixedCardRect.contains(scaleRect)
                    && minScaleRect.width > 0 && maxScaleRect.width > 0
                    && abs(minScaleRect.minX - rpmRowRect.minX) <= 2.0
                    && abs(maxScaleRect.maxX - rpmRowRect.maxX) <= 2.0
                    && minScaleRect.maxX < maxScaleRect.minX,
                "fixed-switch(\(c.lang)): slider min/max scale labels misaligned (min=\(minScaleRect), max=\(maxScaleRect), rpmRow=\(rpmRowRect))"
            )
            try assertTrue(
                findView(tagged: "preset.linkedCheckbox", in: host) == nil
                    && findView(tagged: "fixed.unitToggle", in: host) == nil
                    && findView(tagged: "preset.switcher.glass", in: host) == nil
                    && findView(tagged: "preset.switcher.sequoia", in: host) == nil,
                "fixed-switch(\(c.lang)): legacy checkbox, tab switcher, and % unit toggle must be absent"
            )
            try assertTrue(
                PresetCustomDetailView.linkedSwitchTitle(forFanCount: 2) == c.dualTitle
                    && PresetCustomDetailView.linkedSwitchTitle(forFanCount: 3) == c.multiTitle
                    && PresetCustomDetailView.linkedSwitchCaption(forFanCount: 2, isLinked: true) == c.dualLinkedCap
                    && PresetCustomDetailView.linkedSwitchCaption(forFanCount: 2, isLinked: false) == c.dualIndCap
                    && PresetCustomDetailView.linkedSwitchCaption(forFanCount: 3, isLinked: true) == c.multiLinkedCap
                    && PresetCustomDetailView.linkedSwitchCaption(forFanCount: 3, isLinked: false) == c.multiIndCap,
                "fixed-switch(\(c.lang)): localized switch titles/captions mismatch"
            )
            try assertTrue(
                renderedTagText("preset.linkedSwitch.label", in: host) == c.dualTitle
                    && renderedTagText("preset.linkedSwitch.caption", in: host) == c.dualLinkedCap,
                "fixed-switch(\(c.lang)): rendered linked switch title/caption mismatch"
            )
            try assertTrue(countTaggedViews("preset.rpmRow", in: host) == 1, "fixed-switch(\(c.lang)): linked state must render 1 RPM row")
            try assertTrue(countTaggedViews("preset.rpmScale", in: host) == 1, "fixed-switch(\(c.lang)): linked state must render 1 slider scale row")

            // Toggle switch off -> updates active draft to independent 2-fan sliders (NOT auto-saved to disk!) with updated caption!
            try triggerSwitch(tagged: "preset.linkedSwitch.toggle", labelNeedle: c.dualTitle, in: host)
            try assertTrue(!NSApp.isActive, "fixed-switch(\(c.lang)): toggling switch must never activate NSApp")
            let independentRows = await waitForTaggedCount("preset.rpmRow", expected: 2, in: host)
            if case .perFan = vm.draftForCustomPreset(fixed).fixedTargetSpec {
                // ok
            } else {
                throw verificationError("fixed-switch(\(c.lang)): toggling off switch must update draft to .perFan (got \(vm.draftForCustomPreset(fixed).fixedTargetSpec))")
            }
            try assertTrue(
                vm.hasUnsavedDraftChanges && vm.preset(for: fixed.id)?.mode == .custom(.linked(rpm: 4000)),
                "fixed-switch(\(c.lang)): switch toggle must mark draft dirty without auto-saving to disk"
            )
            try assertTrue(
                independentRows == 2 && countTaggedViews("preset.rpmScale", in: host) == 2,
                "fixed-switch(\(c.lang)): independent state must render 2 RPM rows + 2 scale rows, got rows=\(independentRows)"
            )
            try assertTrue(
                renderedTagText("preset.linkedSwitch.caption", in: host) == c.dualIndCap,
                "fixed-switch(\(c.lang)): independent caption did not update live"
            )
            let switchRectAfter = try viewRect(tagged: "preset.linkedSwitch", in: host)
            for rowView in findTaggedViews("preset.rpmRow", in: host) {
                let rRect = rowView.convert(rowView.bounds, to: host)
                let stillAbove = host.isFlipped
                    ? (switchRectAfter.maxY <= rRect.minY + 1.0)
                    : (switchRectAfter.minY >= rRect.maxY - 1.0)
                try assertTrue(stillAbove, "fixed-switch(\(c.lang)): switch must remain ABOVE all independent sliders")
            }

            // Cmd+Z undo must toggle switch back to linked 1-row state & clear unsaved dirty state!
            try assertTrue(vm.performSelectedPresetUndo(), "fixed-switch(\(c.lang)): switch toggle must be undoable")
            let restoredRows = await waitForTaggedCount("preset.rpmRow", expected: 1, in: host)
            try assertTrue(
                vm.draftForCustomPreset(fixed).fixedTargetSpec == .linked(rpm: 4000)
                    && !vm.hasUnsavedDraftChanges
                    && restoredRows == 1
                    && renderedTagText("preset.linkedSwitch.caption", in: host) == c.dualLinkedCap,
                "fixed-switch(\(c.lang)): undo must restore linked mode, single RPM row, clean draft & linked caption (got rows=\(restoredRows))"
            )
        }
        print("PASS [fixed-linked-switch]: switch ABOVE sliders, dynamic captions, 1<->2 slider transition, draft dirty guard & undo verified")
    }

    // MARK: - 5. Unified Sidebar Single-Click, Double-Click Activation & Bottom Navigation

    static func verifySidebarDoubleClickActivation() async throws {
        let suiteName = "org.macfancurve.verify.sidebar.dblclick.\(UUID().uuidString)"
        let defaults = try unwrap(UserDefaults(suiteName: suiteName), "failed to create defaults for sidebar double-click")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let vm = await makeViewModel(scenario: .auto, extraPresets: 1)
        try assertTrue(vm.snapshot.activePresetID == FanPreset.autoPresetID, "sidebar-dblclick: expected initial active Auto preset")

        let controller = PreferencesWindowController(viewModel: vm, userDefaults: defaults)
        defer { controller.teardown() }

        let window = controller.ensureWindow()
        presentHeadlessWindow(window)
        let contentView = try unwrap(window.contentView, "sidebar-dblclick: missing contentView")
        await settleLayout(contentView)

        let sidebarRoot = try unwrap(findView(tagged: "sidebar.root", in: contentView), "sidebar-dblclick: missing sidebar.root")
        try assertTrue(
            findFirstTableView(in: sidebarRoot) == nil,
            "sidebar-dblclick: unified sidebar must use ScrollView+SidebarInteractiveRow without NSTableView blue press flash"
        )

        // Verify unified neutral-gray visual tokens (hover == selected, pressed darker, no blue flash).
        for scheme in [ColorScheme.light, ColorScheme.dark] {
            let hoverFill = SidebarRowVisualStyle.fillColor(isSelected: false, isHovered: true, isPressed: false, isRestingCard: false, colorScheme: scheme)
            let selectedFill = SidebarRowVisualStyle.fillColor(isSelected: true, isHovered: false, isPressed: false, isRestingCard: false, colorScheme: scheme)
            let pressedFill = SidebarRowVisualStyle.fillColor(isSelected: false, isHovered: true, isPressed: true, isRestingCard: false, colorScheme: scheme)
            let idleFill = SidebarRowVisualStyle.fillColor(isSelected: false, isHovered: false, isPressed: false, isRestingCard: false, colorScheme: scheme)
            try assertTrue(
                hoverFill == selectedFill && pressedFill != selectedFill && idleFill == .clear,
                "sidebar-dblclick(\(scheme)): unified hover/selected/pressed visual tokens mismatch"
            )
        }

        // Single-click selection on Performance row must select immediately and NOT activate it.
        let perfRowTag = "\(PreferencesSidebarView.presetRowTagPrefix)\(FanPreset.performanceSeedPresetID.uuidString)"
        let perfRow = try findSidebarRowHandler(forTag: perfRowTag, in: contentView)
        perfRow.triggerSingleClickForTesting()
        await settleLayout(contentView)
        try assertTrue(
            vm.selectedDestination == .preset(FanPreset.performanceSeedPresetID) && perfRow.isRowSelected,
            "sidebar-dblclick: single-click must select Performance immediately; got \(String(describing: vm.selectedDestination))"
        )
        try assertTrue(
            vm.snapshot.activePresetID == FanPreset.autoPresetID,
            "sidebar-dblclick: single-click must NOT activate preset; active=\(String(describing: vm.snapshot.activePresetID))"
        )

        // Double-click on custom preset (Performance) -> activates immediately!
        perfRow.triggerDoubleClickForTesting()
        let perfActivated = await waitUntil { vm.snapshot.activePresetID == FanPreset.performanceSeedPresetID }
        try assertTrue(
            perfActivated,
            "sidebar-dblclick: double-click on custom preset '性能' must activate immediately; active=\(String(describing: vm.snapshot.activePresetID))"
        )

        // Double-click on built-in preset (Full Blast) -> activates immediately!
        let fullBlastTag = "\(PreferencesSidebarView.presetRowTagPrefix)\(FanPreset.fullBlastPresetID.uuidString)"
        let fullBlastRow = try findSidebarRowHandler(forTag: fullBlastTag, in: contentView)
        fullBlastRow.triggerDoubleClickForTesting()
        let fullBlastActivated = await waitUntil { vm.snapshot.activePresetID == FanPreset.fullBlastPresetID }
        try assertTrue(
            fullBlastActivated,
            "sidebar-dblclick: double-click on built-in preset '全速散热' must activate immediately; active=\(String(describing: vm.snapshot.activePresetID))"
        )

        // Top telemetry header must stay non-clickable; bottom-pinned Thermal Monitor (above General)
        // and General both use SidebarInteractiveRow (h >= 32pt), switch destinations, deselect preset
        // rows, and leave activePresetID untouched.
        let telemetryRect = try viewRect(tagged: "sidebar.telemetry.dualFan", in: contentView)
        let presetsRect = try viewRect(tagged: "sidebar.presetsList", in: contentView)
        let thermalRect = try viewRect(tagged: "sidebar.item.thermalMonitor", in: contentView)
        let generalRect = try viewRect(tagged: "sidebar.item.general", in: contentView)
        try assertNoInteractiveSidebarRow(overlapping: telemetryRect, in: contentView, context: "sidebar-dblclick-telemetry")
        let bottomOrderOK = contentView.isFlipped
            ? (thermalRect.minY >= presetsRect.maxY - 1.0 && thermalRect.maxY <= generalRect.minY + 1.0)
            : (thermalRect.maxY <= presetsRect.minY + 1.0 && thermalRect.minY >= generalRect.maxY - 1.0)
        try assertTrue(
            !telemetryRect.intersects(thermalRect) && bottomOrderOK && thermalRect.height >= 32.0 && generalRect.height >= 32.0,
            "sidebar-pinned: Thermal Monitor must sit directly above General below presetsList (h>=32pt); thermal=\(thermalRect), general=\(generalRect)"
        )
        let thermalRow = try findSidebarRowHandler(forTag: "sidebar.item.thermalMonitor", in: contentView)
        let generalRow = try findSidebarRowHandler(forTag: "sidebar.item.general", in: contentView)

        for (tag, handler, expectedDest) in [
            ("sidebar.item.thermalMonitor", thermalRow, PreferencesDestination.thermalMonitor),
            ("sidebar.item.general", generalRow, PreferencesDestination.general),
        ] {
            handler.triggerSingleClickForTesting()
            await settleLayout(contentView)
            try assertTrue(!NSApp.isActive, "sidebar-pinned: clicking '\(tag)' must never activate NSApp")
            try assertTrue(
                vm.selectedDestination == expectedDest && handler.isRowSelected,
                "sidebar-pinned: clicking '\(tag)' must select \(expectedDest), got \(String(describing: vm.selectedDestination))"
            )
            try assertTrue(
                !perfRow.isRowSelected && !fullBlastRow.isRowSelected,
                "sidebar-pinned: selecting '\(tag)' must deselect preset rows"
            )
            try assertTrue(
                vm.snapshot.activePresetID == FanPreset.fullBlastPresetID,
                "sidebar-pinned: clicking '\(tag)' must not change active preset"
            )
        }

        print("PASS [sidebar-double-click]: unified neutral-gray rows, non-clickable telemetry header, zero-delay single-click, double-click immediate activation & bottom Thermal Monitor/General navigation verified")
    }

    // MARK: - Interaction Helpers

    static func waitUntil(
        timeout: Duration = .seconds(2),
        poll: Duration = .milliseconds(20),
        _ predicate: @MainActor () async -> Bool
    ) async -> Bool {
        if await predicate() { return true }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !Task.isCancelled && ContinuousClock.now < deadline {
            do {
                try await Task.sleep(for: poll)
            } catch {
                return false
            }
            if await predicate() { return true }
        }
        guard !Task.isCancelled else { return false }
        return await predicate()
    }

    private static func waitForTaggedCount(_ identifier: String, expected: Int, in root: NSView) async -> Int {
        for _ in 0..<16 {
            root.layoutSubtreeIfNeeded()
            let current = countTaggedViews(identifier, in: root)
            if current == expected { return current }
            try? await Task.sleep(for: .milliseconds(50))
        }
        root.layoutSubtreeIfNeeded()
        return countTaggedViews(identifier, in: root)
    }

    private static func countTaggedViews(_ identifier: String, in root: NSView) -> Int {
        findTaggedViews(identifier, in: root).count
    }

    private static func findTaggedViews(_ identifier: String, in root: NSView) -> [NSView] {
        var result: [NSView] = root.identifier?.rawValue == identifier ? [root] : []
        for subview in root.subviews { result.append(contentsOf: findTaggedViews(identifier, in: subview)) }
        return result
    }

    private static func triggerSwitch(tagged identifier: String, labelNeedle: String, in root: NSView) throws {
        let probe = try unwrap(findView(tagged: identifier, in: root), "missing switch view '\(identifier)'")
        let rectInWin = probe.convert(probe.bounds, to: nil)
        if let control = findToggleControlIntersecting(rectInWin, in: root) {
            if let sw = control as? NSSwitch {
                let previousState = sw.state
                if sw.accessibilityPerformPress(), sw.state != previousState {
                    return
                }
                sw.state = (previousState == .on ? .off : .on)
                _ = sw.sendAction(sw.action, to: sw.target)
                return
            }
            if control.accessibilityPerformPress() { return }
            if let cell = control.cell, cell.accessibilityPerformPress() { return }
        }
        try triggerAccessibilityButton(identifier: identifier, labelNeedle: labelNeedle, in: root)
    }

    private static func triggerAccessibilityButton(identifier: String, labelNeedle: String, in root: NSView) throws {
        var visited = Set<ObjectIdentifier>()
        func walkAX(_ element: NSAccessibilityProtocol) -> Bool {
            let obj: AnyObject = element
            guard visited.insert(ObjectIdentifier(obj)).inserted else {
                return false
            }
            let axID = element.accessibilityIdentifier()
            let text = [element.accessibilityLabel(), element.accessibilityTitle(), element.accessibilityHelp()]
                .compactMap { $0 }.joined(separator: " ")
            if (axID == identifier || text.contains(labelNeedle)), element.accessibilityPerformPress() {
                return true
            }
            for case let child as NSAccessibilityProtocol in (element.accessibilityChildren() ?? []) where walkAX(child) {
                return true
            }
            return false
        }
        func walkViews(_ view: NSView) -> Bool {
            if walkAX(view) { return true }
            return view.subviews.contains(where: walkViews)
        }
        try assertTrue(
            walkViews(root),
            "headless-trigger: failed to find pressable accessibility control matching id='\(identifier)' or '\(labelNeedle)'"
        )
    }

    private static func findToggleControlIntersecting(_ rectInWindow: NSRect, in root: NSView) -> NSControl? {
        if let sw = root as? NSSwitch,
           !sw.isHiddenOrHasHiddenAncestor,
           sw.convert(sw.bounds, to: nil).intersects(rectInWindow)
        {
            return sw
        }
        if let button = root as? NSButton,
           !(button is NSPopUpButton),
           button.menu == nil,
           !button.isHiddenOrHasHiddenAncestor,
           button.convert(button.bounds, to: nil).intersects(rectInWindow)
        {
            return button
        }
        for subview in root.subviews {
            if let found = findToggleControlIntersecting(rectInWindow, in: subview) { return found }
        }
        return nil
    }

    private static func findFirstTableView(in root: NSView) -> NSTableView? {
        if let table = root as? NSTableView { return table }
        for subview in root.subviews {
            if let found = findFirstTableView(in: subview) { return found }
        }
        return nil
    }
}
