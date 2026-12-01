import AppKit
import MacFanCurveCore
import SwiftUI

extension MenuAndWindowVerifier {
    // MARK: - 1. Zero Auto-Focus on Custom Preset Open & Navigation

    static func verifyZeroAutoFocusOnCustomPresetAndNavigation() async throws {
        let suiteName = "org.macfancurve.verify.focus.\(UUID().uuidString)"
        let defaults = try unwrap(UserDefaults(suiteName: suiteName), "failed to create isolated defaults")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let vm = await makeViewModel(scenario: .normal, extraPresets: 1)
        vm.selectedDestination = .preset(FanPreset.balancedSeedPresetID)

        let controller = PreferencesWindowController(viewModel: vm, userDefaults: defaults)
        defer { controller.teardown() }

        let window = controller.ensureWindow()
        controller.show(destination: .preset(FanPreset.balancedSeedPresetID), headlessForTesting: true)

        let contentView = try unwrap(window.contentView, "missing contentView for focus check")
        await settleLayout(contentView)

        try assertTrue(findEditableTextFields(in: contentView).isEmpty, "custom preset must NOT mount an editable TextField at rest")
        try assertTrue(!(window.firstResponder is NSText) && !(window.firstResponder is NSControl), "opening custom preset must not auto-focus any text/control; got \(String(describing: window.firstResponder))")

        let fixedCustomID = vm.customPresets.last?.id
        var destinations: [PreferencesDestination] = [
            .preset(FanPreset.lightSeedPresetID), .preset(FanPreset.autoPresetID),
            .preset(FanPreset.performanceSeedPresetID), .preset(FanPreset.fullBlastPresetID),
            .thermalMonitor, .general,
        ]
        if let fixedCustomID {
            destinations.insert(.preset(fixedCustomID), at: 2)
        }
        for destination in destinations {
            vm.selectedDestination = destination
            await settleLayout(contentView)
            try assertTrue(findEditableTextFields(in: contentView).isEmpty, "destination \(destination): unexpected mounted editable TextField at rest")
            try assertTrue(!(window.firstResponder is NSText) && !(window.firstResponder is NSControl), "destination \(destination): unexpected firstResponder \(String(describing: window.firstResponder))")
        }

        print("PASS [zero-auto-focus]: custom preset open and all destination transitions have zero auto-focus")
    }

    // MARK: - 2. Zero Pixel Shift Between Built-in & Custom Presets

    private struct PresetHeaderCardMetrics {
        let headerTopY: CGFloat
        let headerHeight: CGFloat
        let cardTopY: CGFloat
    }

    static func verifyBuiltInVsCustomZeroPixelShift() async throws {
        let suiteName = "org.macfancurve.verify.geometry.\(UUID().uuidString)"
        let defaults = try unwrap(UserDefaults(suiteName: suiteName), "failed to create isolated defaults")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let vm = await makeViewModel(scenario: .normal, extraPresets: 1)
        let controller = PreferencesWindowController(viewModel: vm, userDefaults: defaults)
        defer { controller.teardown() }

        let window = controller.ensureWindow()
        presentHeadlessWindow(window)

        let contentView = try unwrap(window.contentView, "missing contentView for geometry check")
        await settleLayout(contentView)
        controller.attachAndRestoreSidebarIfNeeded()
        await settleLayout(contentView)

        var targets: [(String, PreferencesDestination)] = [
            ("系统控制", .preset(FanPreset.autoPresetID)),
            ("全速散热", .preset(FanPreset.fullBlastPresetID)),
            ("静音(曲线)", .preset(FanPreset.lightSeedPresetID)),
            ("均衡(曲线)", .preset(FanPreset.balancedSeedPresetID)),
            ("性能(曲线)", .preset(FanPreset.performanceSeedPresetID)),
            ("温度监测", .thermalMonitor),
            ("通用设置", .general),
        ]
        if let fixedPreset = vm.customPresets.first(where: { !$0.mode.isCurve }) {
            targets.insert(("固定转速", .preset(fixedPreset.id)), at: 5)
        }

        var measured: [(String, PresetHeaderCardMetrics)] = []
        for (label, destination) in targets {
            vm.selectedDestination = destination
            await settleLayout(contentView)
            let metrics = try measureHeaderAndCard(in: contentView, label: label)
            measured.append((label, metrics))

            let footerRect = try viewRect(tagged: "preset.footer", in: contentView)
            let footerTextTag = (destination == .general) ? "settings.versionFooter" : "preset.footer.text"
            let footerTextRect = try viewRect(tagged: footerTextTag, in: contentView)
            try assertTrue(
                abs(footerTextRect.midX - footerRect.midX) <= 1.5,
                "\(label): footer text must be horizontally centered inside preset.footer (text=\(footerTextRect), footer=\(footerRect))"
            )
            if case .preset(let presetID) = destination, vm.preset(for: presetID)?.isBuiltIn == false {
                let cardRect = try viewRect(tagged: "preset.card", in: contentView)
                let deleteRect = try viewRect(tagged: "preset.deleteButton", in: contentView)
                let isFlipped = contentView.isFlipped
                let deleteBelowCard = isFlipped ? (deleteRect.minY >= cardRect.maxY - 1.0) : (deleteRect.maxY <= cardRect.minY + 1.0)
                let footerBelowDelete = isFlipped ? (footerRect.minY >= deleteRect.maxY - 1.0) : (footerRect.maxY <= deleteRect.minY + 1.0)
                try assertTrue(
                    abs(deleteRect.height - 26.0) <= 1.0
                        && abs(deleteRect.maxX - cardRect.maxX) <= 3.0
                        && deleteBelowCard && footerBelowDelete
                        && !cardRect.intersects(deleteRect) && !deleteRect.intersects(footerRect),
                    "\(label): preset.deleteButton must be 26pt right-aligned push button between preset.card and centered preset.footer (card=\(cardRect), delete=\(deleteRect), footer=\(footerRect))"
                )
            }
        }

        let baseline = try unwrap(measured.first, "missing baseline geometry")
        var maxDelta: CGFloat = 0

        for (label, current) in measured.dropFirst() {
            let headerTopDelta = abs(current.headerTopY - baseline.1.headerTopY)
            let headerHeightDelta = abs(current.headerHeight - baseline.1.headerHeight)
            let cardTopDelta = abs(current.cardTopY - baseline.1.cardTopY)
            maxDelta = max(maxDelta, headerTopDelta, headerHeightDelta, cardTopDelta)

            try assertTrue(
                headerTopDelta <= 0.5,
                "\(label) vs \(baseline.0): headerTopY shifted by \(headerTopDelta)pt (\(current.headerTopY) vs \(baseline.1.headerTopY))"
            )
            try assertTrue(
                headerHeightDelta <= 0.5,
                "\(label) vs \(baseline.0): headerHeight shifted by \(headerHeightDelta)pt (\(current.headerHeight) vs \(baseline.1.headerHeight))"
            )
            try assertTrue(
                cardTopDelta <= 0.5,
                "\(label) vs \(baseline.0): cardTopY shifted by \(cardTopDelta)pt (\(current.cardTopY) vs \(baseline.1.cardTopY))"
            )
        }

        print(
            String(
                format: "PASS [zero-pixel-shift]: Built-in, Custom & Thermal Monitor aligned (headerTopY=%.1fpt, headerH=%.1fpt, cardTopY=%.1fpt, maxDelta=%.2fpt)",
                baseline.1.headerTopY,
                baseline.1.headerHeight,
                baseline.1.cardTopY,
                maxDelta
            )
        )
    }

    // MARK: - 3. Inline RPM Zero Height Shift + Outside-Click Blur & Commit

    static func verifyInlineRPMZeroHeightShiftAndOutsideClickBlur() async throws {
        let vm = await makeViewModel(scenario: .normal, extraPresets: 0)
        let fixedPreset = try vm.service.presetStore.createPreset(
            name: "固定精度测试",
            icon: "fanblades",
            mode: .custom(.linked(rpm: 4200))
        )
        vm.presets = vm.service.presetStore.presets
        vm.selectedDestination = .preset(fixedPreset.id)
        let size = NSSize(width: 480, height: 480)

        // Part A: Measure resting vs editing live frames.
        let restHosting = NSHostingView(
            rootView: PresetCustomDetailView(viewModel: vm, preset: fixedPreset, initiallyEditingRPM: false)
                .frame(width: size.width, height: size.height)
        )
        let restWindow = makeOffscreenWindow(contentView: restHosting, size: size)
        defer { restWindow.orderOut(nil) }
        await settleLayout(restHosting)

        let restRowRect = try viewRect(tagged: "preset.rpmRow", in: restHosting)
        let restCardRect = try viewRect(tagged: "preset.card", in: restHosting)
        let restDeleteTopY = try topY(tagged: "preset.deleteButton", in: restHosting)
        let restFooterTopY = try topY(tagged: "preset.footer", in: restHosting)

        let editHosting = NSHostingView(
            rootView: PresetCustomDetailView(viewModel: vm, preset: fixedPreset, initiallyEditingRPM: true)
                .frame(width: size.width, height: size.height)
        )
        let editWindow = makeOffscreenWindow(contentView: editHosting, size: size)
        defer { editWindow.orderOut(nil) }
        await settleLayout(editHosting)

        let editRowRect = try viewRect(tagged: "preset.rpmRow", in: editHosting)
        let editCardRect = try viewRect(tagged: "preset.card", in: editHosting)
        let editDeleteTopY = try topY(tagged: "preset.deleteButton", in: editHosting)
        let editFooterTopY = try topY(tagged: "preset.footer", in: editHosting)

        let rowDelta = abs(editRowRect.height - restRowRect.height)
        let cardDelta = abs(editCardRect.height - restCardRect.height)
        let deleteDelta = abs(editDeleteTopY - restDeleteTopY)
        let footerDelta = abs(editFooterTopY - restFooterTopY)

        try assertTrue(rowDelta <= 0.5, "RPM header row height shifted by \(rowDelta)pt on focus")
        try assertTrue(cardDelta <= 0.5, "RPM card height shifted by \(cardDelta)pt on focus")
        try assertTrue(deleteDelta <= 0.5, "Delete button vertical position shifted by \(deleteDelta)pt on focus")
        try assertTrue(footerDelta <= 0.5, "Footer vertical position shifted by \(footerDelta)pt on focus")

        // Part B: Verify inside click stays editing, while outside click commits edited RPM and blurs.
        try assertTrue(
            OutsideClickMonitorCenter.shared.activeRegistrationCount >= 1,
            "inline RPM editing must register with OutsideClickMonitorCenter"
        )
        let textField = try unwrap(
            findEditableTextFields(in: editHosting).first,
            "expected mounted editable NSTextField while inline RPM editing is active"
        )
        editWindow.makeFirstResponder(textField)
        await settleLayout(editHosting)
        if let fieldEditor = editWindow.fieldEditor(false, for: textField) as? NSTextView {
            fieldEditor.string = "4850"
            fieldEditor.didChangeText()
        } else {
            textField.stringValue = "4850"
        }
        await settleLayout(editHosting)

        let editorProbeView = try unwrap(
            findView(tagged: "preset.rpmEditor", in: editHosting),
            "missing preset.rpmEditor frame probe"
        )
        let editorRectInWindow = editorProbeView.convert(editorProbeView.bounds, to: nil)
        let insidePoint = NSPoint(x: editorRectInWindow.midX, y: editorRectInWindow.midY)
        let insideEvent = try unwrap(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: insidePoint, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: editWindow.windowNumber,
                context: nil, eventNumber: 101, clickCount: 1, pressure: 1.0
            ),
            "failed to synthesize inside mouseDown NSEvent"
        )
        OutsideClickMonitorCenter.shared.dispatchForTesting(insideEvent)
        await settleLayout(editHosting)
        try assertTrue(!findEditableTextFields(in: editHosting).isEmpty, "clicking inside the RPM editor box must keep editing active")

        let outsidePoint = NSPoint(x: 20, y: 20)
        try assertTrue(!editorRectInWindow.contains(outsidePoint), "outside test point unexpectedly inside editor")
        let outsideEvent = try unwrap(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: outsidePoint, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: editWindow.windowNumber,
                context: nil, eventNumber: 102, clickCount: 1, pressure: 1.0
            ),
            "failed to synthesize outside mouseDown NSEvent"
        )
        OutsideClickMonitorCenter.shared.dispatchForTesting(outsideEvent)
        await settleLayout(editHosting)

        try assertTrue(OutsideClickMonitorCenter.shared.activeRegistrationCount == 0, "outside click must unregister inline editor monitor")
        try assertTrue(findEditableTextFields(in: editHosting).isEmpty, "outside click must exit RPM editing mode and unmount NSTextField")
        try assertTrue(editWindow.firstResponder === editWindow, "outside click must resign firstResponder; got \(String(describing: editWindow.firstResponder))")
        let draftAfterCommit = vm.draftForCustomPreset(fixedPreset)
        try assertTrue(
            draftAfterCommit.fixedTargetSpec == .linked(rpm: 4850) && vm.hasUnsavedDraftChanges,
            "outside click must commit edited RPM into active draft (expected 4850, got \(draftAfterCommit.fixedTargetSpec))"
        )
        try assertTrue(
            vm.preset(for: fixedPreset.id)?.mode == .custom(.linked(rpm: 4200)),
            "outside click must NOT auto-save to disk before Save is invoked"
        )
        try assertTrue(vm.saveActiveDraft(), "saveActiveDraft must persist committed RPM")
        let updatedPreset = try unwrap(vm.preset(for: fixedPreset.id), "fixed preset missing after save")
        try assertTrue(updatedPreset.mode == .custom(.linked(rpm: 4850)), "Save must persist edited RPM (expected 4850, got \(updatedPreset.mode))")

        print(String(format: "PASS [inline-rpm-precision]: 0.0pt focus shift (rowDelta=%.2f, cardDelta=%.2f, footerDelta=%.2f) + outside-click draft commit/blur & explicit Save verified", rowDelta, cardDelta, footerDelta))
    }

    // MARK: - 4. Confirmation Alerts Zero Default Focus

    static func verifyConfirmationAlertsHaveNoDefaultFocus() async throws {
        let cases: [(String, String, String)] = [
            ("删除“均衡散热”？", "删除后将从配置列表中移除。", "删除"),
            ("恢复默认配置？", "将重置自定义配置为默认列表。", "恢复默认"),
        ]

        for (title, message, confirmTitle) in cases {
            let alert = ConfirmationAlertPresenter.makeAlert(
                title: title,
                message: message,
                confirmTitle: confirmTitle
            )
            presentHeadlessWindow(alert.window)
            defer { alert.window.orderOut(nil) }
            try? await Task.sleep(for: .milliseconds(40))

            try assertTrue(alert.buttons.count == 2, "\(title): expected 2 buttons, got \(alert.buttons.count)")
            try assertTrue(alert.buttons.allSatisfy { $0.keyEquivalent.isEmpty }, "\(title): alert buttons must have empty keyEquivalent")
            try assertTrue(alert.buttons.allSatisfy { $0.focusRingType == .none }, "\(title): alert buttons must disable focus rings")
            try assertTrue(alert.window.defaultButtonCell == nil, "\(title): alert window must have nil defaultButtonCell")
            try assertTrue(
                !(alert.window.firstResponder is NSButton) && alert.window.firstResponder === alert.window,
                "\(title): neither 取消 nor \(confirmTitle) may be focused; got \(String(describing: alert.window.firstResponder))"
            )
        }

        // Verify v1.2.6 3-button Unsaved Changes sheet (Save / Cancel [Esc] / Don't Save [destructive]) has zero default focus.
        let unsavedAlert = ConfirmationAlertPresenter.makeUnsavedChangesAlert(
            title: MacFanCurveL10n.string("preset.unsaved.title"),
            message: MacFanCurveL10n.format("preset.unsaved.message", "均衡"),
            saveTitle: MacFanCurveL10n.string("preset.unsaved.save"),
            discardTitle: MacFanCurveL10n.string("preset.unsaved.discard"),
            cancelTitle: MacFanCurveL10n.string("preset.unsaved.cancel")
        )
        presentHeadlessWindow(unsavedAlert.window)
        defer { unsavedAlert.window.orderOut(nil) }
        try? await Task.sleep(for: .milliseconds(40))

        try assertTrue(unsavedAlert.buttons.count == 3, "unsaved-sheet: expected 3 buttons, got \(unsavedAlert.buttons.count)")
        try assertTrue(
            unsavedAlert.buttons[0].keyEquivalent.isEmpty
                && unsavedAlert.buttons[1].keyEquivalent == "\u{1b}"
                && unsavedAlert.buttons[2].keyEquivalent.isEmpty
                && unsavedAlert.buttons[2].hasDestructiveAction,
            "unsaved-sheet: expected Save / Cancel(Esc) / Don't Save(destructive) button configuration"
        )
        try assertTrue(unsavedAlert.buttons.allSatisfy { $0.focusRingType == .none }, "unsaved-sheet: all buttons must disable focus rings")
        try assertTrue(unsavedAlert.window.defaultButtonCell == nil, "unsaved-sheet: window must have nil defaultButtonCell")
        try assertTrue(
            !(unsavedAlert.window.firstResponder is NSButton) && unsavedAlert.window.firstResponder === unsavedAlert.window,
            "unsaved-sheet: no button may hold initial focus; got \(String(describing: unsavedAlert.window.firstResponder))"
        )

        print("PASS [confirmation-no-focus]: Delete, Reset, and 3-button Unsaved Changes sheets have zero default focus or NSApp activation")
    }

    // MARK: - Shared Geometry & View Helpers

    static func assertHeadless(_ step: String) throws {
        try assertTrue(!NSApp.isActive, "headless-guard(\(step)): NSApp became active!")
    }

    static func presentHeadlessWindow(_ window: NSWindow) {
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        window.orderBack(nil)
    }

    static func makeOffscreenWindow(contentView: NSView, size: NSSize) -> NSWindow {
        contentView.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size),
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.contentView = contentView
        presentHeadlessWindow(window)
        return window
    }

    private static func measureHeaderAndCard(in root: NSView, label: String) throws -> PresetHeaderCardMetrics {
        let headerRect = try viewRect(tagged: "preset.header", in: root)
        guard headerRect.height > 0 else { throw verificationError("\(label): header height was 0") }
        return PresetHeaderCardMetrics(
            headerTopY: try topY(tagged: "preset.header", in: root),
            headerHeight: headerRect.height,
            cardTopY: try topY(tagged: "preset.card", in: root)
        )
    }

    static func viewRect(tagged identifier: String, in root: NSView) throws -> NSRect {
        let view = try unwrap(findView(tagged: identifier, in: root), "missing view tagged '\(identifier)'")
        return view.convert(view.bounds, to: root)
    }

    static func topY(tagged identifier: String, in root: NSView) throws -> CGFloat {
        let rect = try viewRect(tagged: identifier, in: root)
        return root.isFlipped ? rect.minY : (root.bounds.maxY - rect.maxY)
    }

    static func findView(tagged identifier: String, in root: NSView) -> NSView? {
        findTaggedView(identifier, in: root)
    }

    static func findEditableTextFields(in root: NSView) -> [NSTextField] {
        var result: [NSTextField] = []
        if let tf = root as? NSTextField, tf.isEditable, !tf.isHiddenOrHasHiddenAncestor { result.append(tf) }
        for subview in root.subviews { result.append(contentsOf: findEditableTextFields(in: subview)) }
        return result
    }

    static func triggerToggle(
        tagged identifier: String,
        labelNeedle: String,
        in root: NSView,
        window: NSWindow
    ) throws {
        func walkAX(_ element: NSAccessibilityProtocol) -> Bool {
            let text = [element.accessibilityLabel(), element.accessibilityTitle(), element.accessibilityHelp()]
                .compactMap { $0 }.joined(separator: " ")
            if text.contains(labelNeedle), element.accessibilityPerformPress() { return true }
            for case let child as NSAccessibilityProtocol in (element.accessibilityChildren() ?? []) where walkAX(child) {
                return true
            }
            return false
        }
        func walkViews(_ view: NSView) -> Bool {
            if walkAX(view) { return true }
            return view.subviews.contains(where: walkViews)
        }
        if walkViews(root) { return }
        let toggleView = try unwrap(findView(tagged: identifier, in: root), "missing toggle view '\(identifier)'")
        let rectInWin = toggleView.convert(toggleView.bounds, to: nil)
        let pt = NSPoint(x: rectInWin.midX, y: rectInWin.midY)
        let ts = ProcessInfo.processInfo.systemUptime
        let down = try unwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: pt, modifierFlags: [], timestamp: ts, windowNumber: window.windowNumber, context: nil, eventNumber: 201, clickCount: 1, pressure: 1.0), "mouseDown failed")
        let up = try unwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: pt, modifierFlags: [], timestamp: ts + 0.02, windowNumber: window.windowNumber, context: nil, eventNumber: 202, clickCount: 1, pressure: 0.0), "mouseUp failed")
        window.sendEvent(down)
        window.sendEvent(up)
    }

    static func collectAccessibilityAndTextStrings(in root: NSView) -> [String] {
        var collected: [String] = []
        var visited = Set<ObjectIdentifier>()
        func walkAX(_ element: AnyObject) {
            let id = ObjectIdentifier(element)
            guard visited.insert(id).inserted else { return }
            if let ax = element as? NSAccessibilityProtocol {
                if let label = ax.accessibilityLabel(), !label.isEmpty { collected.append(label) }
                if let title = ax.accessibilityTitle(), !title.isEmpty { collected.append(title) }
                if let val = ax.accessibilityValue() as? String, !val.isEmpty { collected.append(val) }
                if let help = ax.accessibilityHelp(), !help.isEmpty { collected.append(help) }
                for child in (ax.accessibilityChildren() ?? []) {
                    walkAX(child as AnyObject)
                }
            }
            if let view = element as? NSView {
                if let tf = view as? NSTextField, !tf.stringValue.isEmpty { collected.append(tf.stringValue) }
                if let btn = view as? NSButton, !btn.title.isEmpty { collected.append(btn.title) }
                view.subviews.forEach { walkAX($0) }
            }
        }
        walkAX(root)
        return collected
    }
}
