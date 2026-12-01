import AppKit
import MacFanCurveCore
import Observation
import os
import SwiftUI

extension MenuAndWindowVerifier {
    // MARK: - v1.2.11 Non-Blocking Installer, Focus-Safe Errors, Handoff UX & Zero-Leak RollingNumericText

    static func verifyV1211Improvements() async throws {
        try await verifyRollingNumericTextModelAndHosting()
        try await verifyWindowActiveVisibilityGating()
        try await verifySystemHandoffProgressFeedback()
        try await verifyNonFocusStealingErrorPolicyAndMenuIndicator()
        try await verifyHelperInstallerAndSourceRegressions()
        print("PASS [v1211]: non-blocking osascript installer, focus-safe errors, 1.5s handoff feedback, window visibility gating, and zero-leak RollingNumericText verified")
    }

    // MARK: - 1. RollingNumericText Model, Zero-Hosting & ThermalLayerAudit Parity

    private static func verifyRollingNumericTextModelAndHosting() async throws {
        try assertTrue(
            !RollingNumericTextConfig.defaultDisabled(arguments: ["MacFanCurve"])
                && RollingNumericTextConfig.defaultDisabled(arguments: ["MacFanCurve", "--render-snapshots", "/tmp"]),
            "v1211-rolling: RollingNumericTextConfig must auto-disable only for --render-snapshots"
        )
        try assertTrue(
            !RollingNumericText.shouldAnimate(isAnimated: true, reduceMotion: false, hasAppeared: false, globallyDisabled: false)
                && !RollingNumericText.shouldAnimate(isAnimated: false, reduceMotion: false, hasAppeared: true, globallyDisabled: false)
                && !RollingNumericText.shouldAnimate(isAnimated: true, reduceMotion: true, hasAppeared: true, globallyDisabled: false)
                && !RollingNumericText.shouldAnimate(isAnimated: true, reduceMotion: false, hasAppeared: true, globallyDisabled: true)
                && RollingNumericText.shouldAnimate(isAnimated: true, reduceMotion: false, hasAppeared: true, globallyDisabled: false),
            "v1211-rolling: shouldAnimate gate mismatch across visibility/reduceMotion/firstAppear/snapshot flags"
        )

        var state = RollingNumericTransitionState(text: "43.2°C", numericValue: 43.2)
        try assertTrue(!state.hasActiveRoll, "v1211-rolling: initial state must NOT animate on first load")
        func digitSlots(_ s: RollingNumericTransitionState) -> [(cur: Character, prev: Character?, dir: RollingNumericDirection)] {
            s.slots.compactMap { if case .digit(let c, let p, let d, _) = $0.kind { (c, p, d) } else { nil } }
        }

        // Upward motion geometry: old digit exits upward (-travel), new digit enters from below (+travel -> 0).
        let startUp = RollingNumericDirection.up.verticalOffsets(travel: 12, settled: false)
        let endUp = RollingNumericDirection.up.verticalOffsets(travel: 12, settled: true)
        try assertTrue(
            startUp.outgoingY == 0 && startUp.incomingY == 12 && endUp.outgoingY == -12 && endUp.incomingY == 0,
            "v1211-rolling: upward verticalOffsets mismatch: start=\(startUp), end=\(endUp)"
        )

        // Increase 43.2°C -> 45.8°C: only '3'->'5' and '2'->'8' roll UP; '4', '.', and '°C' stay static.
        let upChanged = state.transition(to: "45.8°C", numericValue: 45.8)
        try assertTrue(upChanged && state.hasActiveRoll, "v1211-rolling: 43.2 -> 45.8 must trigger roll")
        let upDigits = digitSlots(state)
        try assertTrue(
            upDigits.count == 3 && upDigits[0].cur == "4" && upDigits[0].prev == nil
                && upDigits[1].cur == "5" && upDigits[1].prev == "3" && upDigits[1].dir == .up
                && upDigits[2].cur == "8" && upDigits[2].prev == "2" && upDigits[2].dir == .up,
            "v1211-rolling: 43.2 -> 45.8 slot diff mismatch: \(upDigits)"
        )

        // Decrease 45.8°C -> 42.1°C: BOTH increasing and decreasing transitions must roll UP.
        let genAfterUp = state.generation
        let decChanged = state.transition(to: "42.1°C", numericValue: 42.1)
        try assertTrue(decChanged && state.generation > genAfterUp, "v1211-rolling: 45.8 -> 42.1 must advance generation")
        let decDigits = digitSlots(state)
        try assertTrue(
            decDigits.count == 3 && decDigits[0].cur == "4" && decDigits[0].prev == nil
                && decDigits[1].cur == "2" && decDigits[1].prev == "5" && decDigits[1].dir == .up
                && decDigits[2].cur == "1" && decDigits[2].prev == "8" && decDigits[2].dir == .up,
            "v1211-rolling: 45.8 -> 42.1 must still roll upward: \(decDigits)"
        )

        // Right-aligned comma / order-of-magnitude growth & shrink (always rolling UP).
        var rpmState = RollingNumericTransitionState(text: "980", numericValue: 980)
        _ = rpmState.transition(to: "1,020", numericValue: 1020)
        let rpmDigits = digitSlots(rpmState)
        try assertTrue(
            rpmDigits.count == 4 && rpmDigits[0].cur == "1" && rpmDigits[0].prev == nil
                && rpmDigits[1].cur == "0" && rpmDigits[1].prev == "9" && rpmDigits[1].dir == .up
                && rpmDigits[2].cur == "2" && rpmDigits[2].prev == "8" && rpmDigits[2].dir == .up
                && rpmDigits[3].cur == "0" && rpmDigits[3].prev == nil,
            "v1211-rolling: right-aligned 980 -> 1,020 diff mismatch: \(rpmDigits)"
        )
        _ = rpmState.transition(to: "980", numericValue: 980)
        let rpmDownDigits = digitSlots(rpmState)
        try assertTrue(
            rpmDownDigits.count == 3 && rpmDownDigits[0].cur == "9" && rpmDownDigits[0].prev == "0" && rpmDownDigits[0].dir == .up
                && rpmDownDigits[1].cur == "8" && rpmDownDigits[1].prev == "2" && rpmDownDigits[1].dir == .up
                && rpmDownDigits[2].cur == "0" && rpmDownDigits[2].prev == nil,
            "v1211-rolling: right-aligned 1,020 -> 980 must roll upward: \(rpmDownDigits)"
        )
        rpmState.settleCompletedRolls()
        try assertTrue(!rpmState.hasActiveRoll, "v1211-rolling: settleCompletedRolls must clear active rolls")

        // Hosted height parity & zero nested NSHostingView audit (26pt & 12pt).
        let comparisonView = VStack(alignment: .leading, spacing: 8) {
            Text("43.2°C")
                .font(.system(size: 26, weight: .semibold))
                .monospacedDigit()
                .layoutTag("v1211.static26")
            RollingNumericText(text: "43.2°C", numericValue: 43.2, isAnimated: true)
                .font(.system(size: 26, weight: .semibold))
                .layoutTag("v1211.rolling26.animated")
            RollingNumericText(text: "43.2°C", numericValue: 43.2, isAnimated: false)
                .font(.system(size: 26, weight: .semibold))
                .layoutTag("v1211.rolling26.static")
            Text("2,450")
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .layoutTag("v1211.static12")
            RollingNumericText(text: "2,450", numericValue: 2450, isAnimated: true)
                .font(.system(size: 12, weight: .semibold))
                .layoutTag("v1211.rolling12.animated")
        }
        .padding(12)
        .frame(width: 240, height: 220, alignment: .topLeading)

        let host = NSHostingView(rootView: comparisonView)
        let win = makeOffscreenWindow(contentView: host, size: NSSize(width: 240, height: 220))
        defer { win.orderOut(nil) }
        await settleLayout(host)

        let static26 = try viewRect(tagged: "v1211.static26", in: host)
        let roll26Anim = try viewRect(tagged: "v1211.rolling26.animated", in: host)
        let roll26Static = try viewRect(tagged: "v1211.rolling26.static", in: host)
        let static12 = try viewRect(tagged: "v1211.static12", in: host)
        let roll12Anim = try viewRect(tagged: "v1211.rolling12.animated", in: host)

        try assertTrue(
            abs(roll26Anim.height - static26.height) <= 0.5
                && abs(roll26Static.height - static26.height) <= 0.5
                && abs(roll12Anim.height - static12.height) <= 0.5,
            "v1211-rolling: intrinsic height mismatch vs static Text (26pt: \(roll26Anim.height)/\(roll26Static.height) vs \(static26.height); 12pt: \(roll12Anim.height) vs \(static12.height))"
        )
        try assertNoNestedHostingViews(inside: host, context: "v1211-rolling-standalone")

        // Verify ThermalMonitorView + ThermalLayerAudit while isPreferencesWindowActivelyVisible == true.
        let vm = await makeViewModel(scenario: .normal, extraPresets: 0)
        vm.setPreferencesWindowActivelyVisible(true)
        defer { vm.setPreferencesWindowActivelyVisible(false) }

        let groups = vm.thermal?.sensorGroups ?? []
        let thermalSize = NSSize(width: 580, height: 1400)
        let thermalHost = NSHostingView(
            rootView: ThermalMonitorView(viewModel: vm).frame(width: thermalSize.width, height: thermalSize.height)
        )
        let thermalWin = makeOffscreenWindow(contentView: thermalHost, size: thermalSize)
        defer { thermalWin.orderOut(nil) }
        await settleLayout(thermalHost)
        try await pumpThermalUpdatesAndAssertContained(
            vm: vm, groups: groups, in: thermalHost, cycles: 4, expectCPUExpanded: true
        )
        try assertNoNestedHostingViews(inside: thermalHost, context: "v1211-rolling-thermal")
    }

    // MARK: - 2. Strict Window Active Visibility Gating

    private static func verifyWindowActiveVisibilityGating() async throws {
        try assertTrue(
            PreferencesWindowController.computeWindowActivelyVisible(isVisible: true, isMiniaturized: false, occlusionState: .visible)
                && !PreferencesWindowController.computeWindowActivelyVisible(isVisible: false, isMiniaturized: false, occlusionState: .visible)
                && !PreferencesWindowController.computeWindowActivelyVisible(isVisible: true, isMiniaturized: true, occlusionState: .visible)
                && !PreferencesWindowController.computeWindowActivelyVisible(isVisible: true, isMiniaturized: false, occlusionState: []),
            "v1211-visibility: computeWindowActivelyVisible truth table failed"
        )

        let vm = await makeViewModel(scenario: .normal, extraPresets: 0)
        try assertTrue(!vm.isPreferencesWindowActivelyVisible, "v1211-visibility: must start false")

        let observedChange = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = vm.isPreferencesWindowActivelyVisible
        } onChange: {
            observedChange.withLock { $0 = true }
        }
        vm.setPreferencesWindowActivelyVisible(false)
        try assertTrue(!observedChange.withLock { $0 }, "v1211-visibility: no-op setter must not trigger observation")
        vm.setPreferencesWindowActivelyVisible(true)
        try assertTrue(observedChange.withLock { $0 } && vm.isPreferencesWindowActivelyVisible, "v1211-visibility: true flip must notify @Observable")

        let suiteName = "org.macfancurve.verify.v1211.vis.\(UUID().uuidString)"
        let defaults = try unwrap(UserDefaults(suiteName: suiteName), "v1211-visibility: failed to create defaults")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = PreferencesWindowController(viewModel: vm, userDefaults: defaults)
        defer { controller.teardown() }

        for selector in [
            #selector(NSWindowDelegate.windowWillMiniaturize(_:)),
            #selector(NSWindowDelegate.windowDidMiniaturize(_:)),
            #selector(NSWindowDelegate.windowDidDeminiaturize(_:)),
            #selector(NSWindowDelegate.windowDidChangeOcclusionState(_:)),
            #selector(NSWindowDelegate.windowWillClose(_:)),
        ] {
            try assertTrue(
                controller.responds(to: selector),
                "v1211-visibility: PreferencesWindowController must respond to \(selector)"
            )
        }

        controller.show(destination: .thermalMonitor, headlessForTesting: true)
        let window = try unwrap(controller.activeWindow, "v1211-visibility: missing window")
        vm.setPreferencesWindowActivelyVisible(true)
        controller.windowWillMiniaturize(Notification(name: NSWindow.willMiniaturizeNotification, object: window))
        try assertTrue(!vm.isPreferencesWindowActivelyVisible, "v1211-visibility: windowWillMiniaturize must disable animation immediately")

        vm.setPreferencesWindowActivelyVisible(true)
        controller.windowDidChangeOcclusionState(Notification(name: NSWindow.didChangeOcclusionStateNotification, object: window))
        let expectedFromWindow = PreferencesWindowController.computeWindowActivelyVisible(
            isVisible: window.isVisible,
            isMiniaturized: window.isMiniaturized,
            occlusionState: window.occlusionState
        )
        try assertTrue(
            vm.isPreferencesWindowActivelyVisible == expectedFromWindow,
            "v1211-visibility: windowDidChangeOcclusionState did not sync to live window state"
        )

        vm.setPreferencesWindowActivelyVisible(true)
        controller.teardown()
        try assertTrue(!vm.isPreferencesWindowActivelyVisible, "v1211-visibility: teardown must reset active visibility to false")
    }

    // MARK: - 3. Delayed System Handoff Feedback (> 1.5s)

    private static func verifySystemHandoffProgressFeedback() async throws {
        let baseMock = MockFanControlService(scenario: .normal, enableLiveJitter: false)
        let delayedService = DelayedApplyFanControlService(wrapping: baseMock)
        let initial = await delayedService.currentSnapshot
        let profile = await delayedService.hardwareProfile
        let vm = MacFanCurveViewModel(service: delayedService, initialSnapshot: initial, initialHardwareProfile: profile, isDemoMode: true)
        defer { vm.stop() }

        try assertTrue(
            vm.handoffFeedbackDelay == .milliseconds(1_500),
            "v1211-handoff: default handoffFeedbackDelay must be 1500ms, got \(vm.handoffFeedbackDelay)"
        )
        try assertTrue(!vm.isApplyingCommand && !vm.isWaitingForSystemHandoff, "v1211-handoff: must start idle")

        let targetPreset = try unwrap(vm.fullBlastPreset, "v1211-handoff: missing fullBlast preset")

        // Fast apply (< delay): must never flip isWaitingForSystemHandoff even after waiting past delay.
        vm.handoffFeedbackDelay = .milliseconds(400)
        delayedService.setApplyDelay(milliseconds: 0)
        await vm.activatePresetAsync(targetPreset)
        try assertTrue(!vm.isApplyingCommand && !vm.isWaitingForSystemHandoff, "v1211-handoff: fast apply must end cleanly without handoff flag")
        try? await Task.sleep(for: .milliseconds(450))
        try assertTrue(!vm.isWaitingForSystemHandoff, "v1211-handoff: cancelled handoff task must NOT fire after fast apply completed")

        // Slow apply (> delay): starts false, flips true after delay, resets immediately upon completion.
        vm.handoffFeedbackDelay = .milliseconds(500)
        delayedService.setApplyDelay(milliseconds: 1_600)
        let applyTask = Task { @MainActor in
            await vm.activatePresetAsync(targetPreset)
        }
        let enteredApplying = await waitUntil { vm.isApplyingCommand }
        try assertTrue(
            enteredApplying && vm.isApplyingCommand && !vm.isWaitingForSystemHandoff,
            "v1211-handoff: slow apply before threshold must keep isWaitingForSystemHandoff == false"
        )
        let handoffShown = await waitUntil(timeout: .seconds(2)) { vm.isWaitingForSystemHandoff }
        try assertTrue(
            handoffShown && vm.isApplyingCommand && vm.isWaitingForSystemHandoff,
            "v1211-handoff: slow apply past threshold must flip isWaitingForSystemHandoff == true"
        )
        await applyTask.value
        try assertTrue(
            !vm.isApplyingCommand && !vm.isWaitingForSystemHandoff,
            "v1211-handoff: completion must immediately reset both isApplyingCommand and isWaitingForSystemHandoff"
        )

        // Verify PresetDetailHeaderView renders localized handoff text in both zh-Hans and en.
        let prevLang = MacFanCurveL10n.overrideLanguage
        defer { MacFanCurveL10n.overrideLanguage = prevLang }
        for (lang, expectedGeneric, expectedHandoff) in [
            ("zh-Hans", "应用中…", "等待系统释放控制权…"),
            ("en", "Applying…", "Waiting for system handoff…"),
        ] {
            MacFanCurveL10n.overrideLanguage = lang
            try assertTrue(
                MacFanCurveL10n.presetApplyingWaitingHandoff == expectedHandoff,
                "v1211-handoff(\(lang)): expected '\(expectedHandoff)', got '\(MacFanCurveL10n.presetApplyingWaitingHandoff)'"
            )
            for (waiting, expectedLabel) in [(false, expectedGeneric), (true, expectedHandoff)] {
                let headerHost = NSHostingView(
                    rootView: PresetDetailHeaderView(
                        titleMode: .staticTitle("Test"),
                        subtitle: "Subtitle",
                        isActive: false,
                        isApplyingCommand: true,
                        isWaitingForSystemHandoff: waiting,
                        onApply: {}
                    )
                    .frame(width: 520, height: 64)
                )
                let headerWin = makeOffscreenWindow(contentView: headerHost, size: NSSize(width: 520, height: 64))
                defer { headerWin.orderOut(nil) }
                await settleLayout(headerHost)

                let observed = (findTaggedView("preset.action.applyingLabel", in: headerHost) as? PassThroughProbeNSView)?.observedText
                try assertTrue(
                    observed == expectedLabel,
                    "v1211-handoff(\(lang), waiting=\(waiting)): expected '\(expectedLabel)', got '\(String(describing: observed))'"
                )
            }
        }
    }

    // MARK: - 4. Non-Focus-Stealing Error Policy & Passive Menu Indicator

    private static func verifyNonFocusStealingErrorPolicyAndMenuIndicator() async throws {
        typealias Action = MacFanCurveAppDelegate.ControlErrorPresentationAction
        let presetDest = PreferencesDestination.preset(FanPreset.autoPresetID)

        try assertTrue(
            MacFanCurveAppDelegate.resolveControlErrorPresentation(isAppActive: false, isPreferencesWindowVisible: false, isPreferencesWindowMiniaturized: false, hasAttachedSheet: false, selectedDestination: nil) == Action.passiveStatusBarOnly
                && MacFanCurveAppDelegate.resolveControlErrorPresentation(isAppActive: false, isPreferencesWindowVisible: true, isPreferencesWindowMiniaturized: false, hasAttachedSheet: false, selectedDestination: .general) == Action.passiveStatusBarOnly
                && MacFanCurveAppDelegate.resolveControlErrorPresentation(isAppActive: true, isPreferencesWindowVisible: true, isPreferencesWindowMiniaturized: false, hasAttachedSheet: false, selectedDestination: presetDest) == Action.inlineInPreferences
                && MacFanCurveAppDelegate.resolveControlErrorPresentation(isAppActive: true, isPreferencesWindowVisible: true, isPreferencesWindowMiniaturized: false, hasAttachedSheet: false, selectedDestination: .general) == Action.windowSheet
                && MacFanCurveAppDelegate.resolveControlErrorPresentation(isAppActive: true, isPreferencesWindowVisible: true, isPreferencesWindowMiniaturized: false, hasAttachedSheet: false, selectedDestination: .thermalMonitor) == Action.windowSheet
                && MacFanCurveAppDelegate.resolveControlErrorPresentation(isAppActive: true, isPreferencesWindowVisible: true, isPreferencesWindowMiniaturized: false, hasAttachedSheet: true, selectedDestination: .general) == Action.passiveStatusBarOnly
                && MacFanCurveAppDelegate.resolveControlErrorPresentation(isAppActive: true, isPreferencesWindowVisible: true, isPreferencesWindowMiniaturized: true, hasAttachedSheet: false, selectedDestination: .general) == Action.passiveStatusBarOnly,
            "v1211-error-policy: ControlErrorPresentationAction decision matrix mismatch"
        )

        let vm = await makeViewModel(scenario: .normal, extraPresets: 0)
        let statusBar = StatusBarController(viewModel: vm)
        defer { statusBar.teardown() }

        let sampleError = "SMC 暂时被其他软件锁定，请稍后再试"
        vm.transientError = sampleError
        statusBar.updateStatusItemDisplay()
        try assertTrue(
            statusBar.currentStatusItem.button?.toolTip == sampleError,
            "v1211-error-policy: status bar tooltip should reflect passive transientError"
        )
        let menuWithErr = NSMenu()
        statusBar.menuNeedsUpdate(menuWithErr)
        try assertTrue(
            menuWithErr.items.contains { !$0.isEnabled && $0.toolTip == sampleError },
            "v1211-error-policy: menu should show passive disabled error indicator when transientError is set"
        )

        vm.transientError = nil
        statusBar.updateStatusItemDisplay()
        let menuClean = NSMenu()
        statusBar.menuNeedsUpdate(menuClean)
        try assertTrue(
            statusBar.currentStatusItem.button?.toolTip == nil
                && !menuClean.items.contains { $0.toolTip == sampleError },
            "v1211-error-policy: clearing transientError must remove tooltip and menu error line"
        )
    }

    // MARK: - 5. HelperInstaller Out-of-Process osascript & Static Source Regression Guard

    private static func verifyHelperInstallerAndSourceRegressions() async throws {
        try assertTrue(
            HelperInstaller.osascriptExecutableURL.path == "/usr/bin/osascript"
                && HelperInstaller.osascriptArguments == ["-"],
            "v1211-installer: expected /usr/bin/osascript - configuration"
        )
        let script = HelperInstaller.buildPrivilegedAppleScript(
            shellCommand: "echo \"hello\\world\"\nexit 0",
            prompt: "Install \"MacFanCurve\" Helper"
        )
        try assertTrue(
            script.contains("do shell script \"echo \\\"hello\\\\world\\\"\\nexit 0\"")
                && script.contains("with prompt \"Install \\\"MacFanCurve\\\" Helper\"")
                && script.contains("with administrator privileges"),
            "v1211-installer: unexpected escaped AppleScript source: \(script)"
        )
        try assertTrue(
            HelperInstaller.parseOSAScriptFailure(terminationStatus: 1, stderr: "execution error: User canceled. (-128)\n") == .cancelled
                && HelperInstaller.parseOSAScriptFailure(terminationStatus: 1, stderr: "execution error: 用户已取消。 (-128)\n") == .cancelled
                && HelperInstaller.parseOSAScriptFailure(terminationStatus: 1, stderr: "execution error: Permission denied (1)") == .authorizationFailed("Permission denied (1)"),
            "v1211-installer: osascript failure parsing mismatch"
        )

        // Headless non-privileged out-of-process /usr/bin/osascript - round-trip (zero admin auth prompt).
        let output = try await HelperInstaller.runOSAScriptProcess(scriptSource: "return \"macfancurve-ok\"\n")
        try assertTrue(
            output.trimmingCharacters(in: .whitespacesAndNewlines) == "macfancurve-ok",
            "v1211-installer: unexpected osascript stdout '\(output)'"
        )
        do {
            _ = try await HelperInstaller.runOSAScriptProcess(scriptSource: "error \"User canceled.\" number -128\n")
            throw verificationError("v1211-installer: -128 error script must throw HelperInstallError.cancelled")
        } catch HelperInstallError.cancelled {}

        // Pre-cancelled Task must skip spawning subprocess and return .cancelled immediately.
        let preCancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await HelperInstaller.runOSAScriptProcess(
                executableURL: URL(fileURLWithPath: "/nonexistent/macfancurve-must-not-spawn"),
                arguments: [],
                scriptSource: "return \"never\"\n"
            )
        }
        do {
            _ = try await preCancelled.value
            throw verificationError("v1211-installer: pre-cancelled Task must throw HelperInstallError.cancelled")
        } catch HelperInstallError.cancelled {}

        // Mid-flight Task cancellation must terminate running osascript and map SIGTERM -> .cancelled.
        let midFlight = Task {
            try await HelperInstaller.runOSAScriptProcess(scriptSource: "delay 5\n")
        }
        defer { midFlight.cancel() }
        try? await Task.sleep(for: .milliseconds(250))
        midFlight.cancel()
        do {
            _ = try await midFlight.value
            throw verificationError("v1211-installer: mid-flight cancelled osascript must throw HelperInstallError.cancelled")
        } catch HelperInstallError.cancelled {}

        // Static source scan across Sources/MacFanCurveApp/ for banned APIs.
        let appDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        if let files = try? FileManager.default.contentsOfDirectory(at: appDir, includingPropertiesForKeys: nil) {
            let bannedAppleScript = "NS" + "AppleScript"
            let bannedNumericTransition = "contentTransition(" + ".numericText"
            let rollingForbidden = [".scaleEffect(", ".blur(", "Canvas(", "NSHostingView"]

            for fileURL in files where fileURL.pathExtension == "swift" {
                let text = try String(contentsOf: fileURL, encoding: .utf8)
                try assertTrue(
                    !text.contains(bannedAppleScript),
                    "v1211-regression: found banned \(bannedAppleScript) in \(fileURL.lastPathComponent)"
                )
                try assertTrue(
                    !text.contains(bannedNumericTransition),
                    "v1211-regression: found banned \(bannedNumericTransition) in \(fileURL.lastPathComponent)"
                )
                if fileURL.lastPathComponent == "RollingNumericText.swift" {
                    for token in rollingForbidden {
                        try assertTrue(
                            !text.contains(token),
                            "v1211-regression: RollingNumericText.swift must NOT contain '\(token)'"
                        )
                    }
                }
            }
        }
    }

    private static func assertNoNestedHostingViews(inside root: NSView, context: String) throws {
        func walk(_ view: NSView) throws {
            for sub in view.subviews {
                let name = String(describing: type(of: sub))
                try assertTrue(!name.contains("NSHostingView"), "\(context): unexpected nested NSHostingView '\(name)'")
                try walk(sub)
            }
        }
        try walk(root)
    }
}

private final class DelayedApplyFanControlService: FanControlService, @unchecked Sendable {
    private let base: MockFanControlService
    private let delayLock = OSAllocatedUnfairLock<Int>(initialState: 0)

    init(wrapping base: MockFanControlService) {
        self.base = base
    }

    func setApplyDelay(milliseconds: Int) {
        delayLock.withLock { $0 = milliseconds }
    }

    var presetStore: PresetStore { base.presetStore }
    var preferencesStore: PreferencesStore { base.preferencesStore }
    var currentSnapshot: MacFanCurveSnapshot { get async { await base.currentSnapshot } }
    var hardwareProfile: HardwareProfile { get async { await base.hardwareProfile } }
    func snapshotStream() -> AsyncStream<MacFanCurveSnapshot> { base.snapshotStream() }
    func startMonitoring() async { await base.startMonitoring() }
    func stopMonitoring() async { await base.stopMonitoring() }
    func refreshNow() async { await base.refreshNow() }
    func setPreferencesWindowVisible(_ visible: Bool) async { await base.setPreferencesWindowVisible(visible) }
    func flushHistoryNow() async { await base.flushHistoryNow() }
    func applyPreset(id: UUID) async throws { try await base.applyPreset(id: id) }
    func applyCustomTarget(_ target: FanTargetSpec) async throws { try await base.applyCustomTarget(target) }
    func restoreAuto() async throws { try await base.restoreAuto() }
    func applyFullBlast() async throws { try await base.applyFullBlast() }
    func dismissThermalOverrideAndRestoreAuto() async throws { try await base.dismissThermalOverrideAndRestoreAuto() }
    func recheckHelperConnection() async { await base.recheckHelperConnection() }
    func updatePreferences(_ preferences: AppPreferences) async throws { try await base.updatePreferences(preferences) }
    func handleAppWillTerminateSynchronously() { base.handleAppWillTerminateSynchronously() }

    func applyPreset(_ preset: FanPreset) async throws {
        let delayMs = delayLock.withLock { $0 }
        if delayMs > 0 {
            try? await Task.sleep(for: .milliseconds(delayMs))
        }
        try await base.applyPreset(preset)
    }
}
