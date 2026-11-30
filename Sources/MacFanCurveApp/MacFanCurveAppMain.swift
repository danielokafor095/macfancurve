import AppKit
import MacFanCurveCore
import SwiftUI

/// CLI launch options supporting normal production mode, `--demo-mode`,
/// `--preview-state <state>`, `--appearance <light|dark>`, `--legacy-style`,
/// `--open-window`, `--debug-statusbar`, `--debug-sensors`, `--render-snapshots <dir>`, and `--verify-menu`.
struct LaunchOptions {
    var demoMode: Bool = false
    var previewState: MockPreviewScenario?
    var appearance: NSAppearance?
    var forceLegacyStyle: Bool = false
    var openStandaloneWindow: Bool = false
    var debugStatusBar: Bool = false
    var debugSensors: Bool = false
    var renderSnapshotsDirectory: URL?
    var verifyMenu: Bool = false

    static func parse(_ args: [String] = CommandLine.arguments) -> LaunchOptions {
        var options = LaunchOptions()
        var idx = 1
        while idx < args.count {
            let arg = args[idx]
            switch arg {
            case "--demo-mode":
                options.demoMode = true
            case "--open-window":
                options.openStandaloneWindow = true
            case "--debug-statusbar":
                options.debugStatusBar = true
            case "--debug-sensors":
                options.debugSensors = true
            case "--legacy-style", "--macos15-style":
                options.forceLegacyStyle = true
            case "--verify-menu":
                options.verifyMenu = true
                options.demoMode = true
            case "--preview-state":
                if idx + 1 < args.count {
                    options.previewState = MockPreviewScenario(rawValue: args[idx + 1])
                    options.demoMode = true
                    idx += 1
                }
            case "--appearance":
                if idx + 1 < args.count {
                    let mode = args[idx + 1].lowercased()
                    if mode == "dark" {
                        options.appearance = NSAppearance(named: .darkAqua)
                    } else if mode == "light" {
                        options.appearance = NSAppearance(named: .aqua)
                    }
                    idx += 1
                }
            case "--render-snapshots":
                if idx + 1 < args.count {
                    options.renderSnapshotsDirectory = URL(fileURLWithPath: args[idx + 1], isDirectory: true)
                    options.demoMode = true
                    idx += 1
                }
            default:
                break
            }
            idx += 1
        }
        return options
    }
}

@MainActor
final class MacFanCurveAppDelegate: NSObject, NSApplicationDelegate {
    private let options: LaunchOptions
    private var viewModel: MacFanCurveViewModel?
    private var statusBarController: StatusBarController?
    private var preferencesWindowController: PreferencesWindowController?
    private var debugStatusBarTask: Task<Void, Never>?

    init(options: LaunchOptions) {
        self.options = options
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let launchedAsLoginItem = Self.detectLaunchedAsLoginItem()

        if options.verifyMenu {
            LayoutTagProbeConfig.isEnabled = true
            NSApp.setActivationPolicy(.accessory)
            Task { @MainActor in
                do {
                    try await MenuAndWindowVerifier.runAllChecks()
                    NSApp.terminate(nil)
                } catch {
                    fputs("Menu & window verification failed: \(error.localizedDescription)\n", stderr)
                    exit(1)
                }
            }
            return
        }

        if let outputDir = options.renderSnapshotsDirectory {
            LayoutTagProbeConfig.isEnabled = true
            RollingNumericTextConfig.disableAnimations = true
            NSApp.setActivationPolicy(.accessory)
            Task { @MainActor in
                do {
                    let urls = try await SnapshotRenderer.renderAllSnapshots(to: outputDir)
                    for url in urls {
                        print("Rendered: \(url.path)")
                    }
                    NSApp.terminate(nil)
                } catch {
                    fputs("Snapshot rendering failed: \(error.localizedDescription)\n", stderr)
                    exit(1)
                }
            }
            return
        }

        var preloadedPreferencesStore: PreferencesStore?
        if !options.demoMode {
            let store = PreferencesStore()
            MacFanCurveL10n.overrideLanguage = store.preferences.languagePreference.overrideLanguageCode
            preloadedPreferencesStore = store

            if let unsupported = validateRuntimeEnvironment() {
                presentUnsupportedEnvironmentAlert(title: unsupported.title, message: unsupported.message)
                NSApp.terminate(nil)
                return
            }
        }

        Self.installStandardMenuShortcuts()

        let service: any FanControlService
        let initialSnapshot: MacFanCurveSnapshot
        if options.demoMode {
            let scenario = options.previewState ?? .normal
            let mockService = MockFanControlService(
                scenario: scenario,
                enableLiveJitter: !options.openStandaloneWindow
            )
            service = mockService
            initialSnapshot = mockService.initialSnapshot
        } else {
            let liveService = LiveFanControlService(preferencesStore: preloadedPreferencesStore)
            service = liveService
            initialSnapshot = liveService.initialSnapshot
        }

        let vm = MacFanCurveViewModel(
            service: service,
            initialSnapshot: initialSnapshot,
            isDemoMode: options.demoMode
        )
        let prefsController = PreferencesWindowController(
            viewModel: vm,
            forcedAppearance: options.appearance,
            forceLegacyStyle: options.forceLegacyStyle,
            manageActivationPolicyDynamically: !options.openStandaloneWindow && !options.demoMode
        )
        vm.onOpenPreferences = { [weak prefsController] destination in
            prefsController?.show(destination: destination)
        }
        vm.onPresentErrorAlert = { [weak self] message in
            self?.presentControlErrorAlertIfNeeded(message)
        }
        vm.onLanguageDidChange = { [weak prefsController] in
            Self.installStandardMenuShortcuts()
            prefsController?.refreshLocalizedToolbar()
        }

        self.viewModel = vm
        self.preferencesWindowController = prefsController
        vm.start()

        if options.openStandaloneWindow {
            NSApp.setActivationPolicy(.regular)
            prefsController.show()
        } else {
            // Do NOT call redundant NSApp.setActivationPolicy(.accessory) here:
            // Info.plist already declares LSUIElement = true, avoiding macOS 15 LaunchServices/WindowServer churn.
            let controller = StatusBarController(viewModel: vm)
            self.statusBarController = controller
            if options.debugStatusBar {
                startStatusBarDiagnostics(controller: controller)
            }
            if AppLaunchWindowPolicy.shouldOpenMainWindowOnLaunch(
                openStandaloneWindow: options.openStandaloneWindow,
                demoMode: options.demoMode,
                debugStatusBar: options.debugStatusBar,
                launchedAsLoginItem: launchedAsLoginItem,
                hideWindowOnLoginLaunch: vm.preferences.hideWindowOnLoginLaunch
            ) {
                prefsController.show()
            }
        }
    }

    private static func detectLaunchedAsLoginItem() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == AEEventID(kAEOpenApplication)
        else {
            return false
        }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            == DescType(keyAELaunchedAsLogInItem)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        preferencesWindowController?.show()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        options.openStandaloneWindow
    }

    func applicationWillTerminate(_ notification: Notification) {
        debugStatusBarTask?.cancel()
        debugStatusBarTask = nil
        statusBarController?.teardown()
        viewModel?.stop()
        viewModel?.handleWillTerminate()
    }

    private func startStatusBarDiagnostics(controller: StatusBarController) {
        emitStatusBarDiagnostics(controller: controller, elapsedLabel: "0.0s")
        debugStatusBarTask?.cancel()
        debugStatusBarTask = Task { @MainActor [weak self, weak controller] in
            let checkpoints: [(delayMs: Int, label: String)] = [
                (500, "0.5s"),
                (1000, "1.5s"),
                (1500, "3.0s"),
            ]
            for checkpoint in checkpoints {
                try? await Task.sleep(for: .milliseconds(checkpoint.delayMs))
                guard !Task.isCancelled, let self, let controller else { return }
                self.emitStatusBarDiagnostics(controller: controller, elapsedLabel: checkpoint.label)
            }
        }
    }

    private func emitStatusBarDiagnostics(controller: StatusBarController, elapsedLabel: String) {
        print(controller.debugDiagnosticsReport(elapsedLabel: elapsedLabel))
        fflush(stdout)
    }

    // MARK: - Runtime Hardware & OS Guard

    private func validateRuntimeEnvironment() -> (title: String, message: String)? {
        let minOS = OperatingSystemVersion(majorVersion: 15, minorVersion: 7, patchVersion: 0)
        if !ProcessInfo.processInfo.isOperatingSystemAtLeast(minOS) {
            return (
                title: MacFanCurveL10n.string("app.unsupported_os.title"),
                message: MacFanCurveL10n.string("app.unsupported_os.message")
            )
        }

        let chipInfo = AppleSiliconChipInfo.current()
        if !chipInfo.isSupportedAppleSilicon {
            return (
                title: MacFanCurveL10n.string("app.unsupported_mac.title"),
                message: chipInfo.unsupportedReason ?? MacFanCurveL10n.string("app.unsupported_mac.message_fallback")
            )
        }

        return nil
    }

    private func presentUnsupportedEnvironmentAlert(title: String, message: String) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: MacFanCurveL10n.string("app.alert.quit"))
        _ = alert.runModal()
    }

    // MARK: - Non-Intrusive Error Presentation & Standard Menu Shortcuts

    enum ControlErrorPresentationAction: Equatable {
        case inlineInPreferences
        case windowSheet
        case passiveStatusBarOnly
    }

    static func resolveControlErrorPresentation(
        isAppActive: Bool,
        isPreferencesWindowVisible: Bool,
        isPreferencesWindowMiniaturized: Bool,
        hasAttachedSheet: Bool,
        selectedDestination: PreferencesDestination?
    ) -> ControlErrorPresentationAction {
        guard isPreferencesWindowVisible, !isPreferencesWindowMiniaturized else {
            return .passiveStatusBarOnly
        }
        if case .preset = selectedDestination {
            return .inlineInPreferences
        }
        if isAppActive, !hasAttachedSheet {
            return .windowSheet
        }
        return .passiveStatusBarOnly
    }

    private func presentControlErrorAlertIfNeeded(_ message: String) {
        if viewModel?.transientError != message {
            viewModel?.transientError = message
        }
        statusBarController?.updateStatusItemDisplay()

        let window = preferencesWindowController?.activeWindow
        let action = Self.resolveControlErrorPresentation(
            isAppActive: NSApp.isActive,
            isPreferencesWindowVisible: preferencesWindowController?.isVisible == true,
            isPreferencesWindowMiniaturized: window?.isMiniaturized ?? false,
            hasAttachedSheet: window?.attachedSheet != nil,
            selectedDestination: viewModel?.selectedDestination
        )

        switch action {
        case .inlineInPreferences, .passiveStatusBarOnly:
            return
        case .windowSheet:
            guard let window else { return }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = MacFanCurveL10n.string("app.alert.apply_failed.title")
            alert.informativeText = message
            alert.addButton(withTitle: MacFanCurveL10n.string("app.alert.ok"))
            alert.beginSheetModal(for: window, completionHandler: nil)
        }
    }

    /// Provides standard Cmd+C/V/X/A/Z, Cmd+W, and Cmd+Q handling inside the Preferences window
    /// while preserving `LSUIElement` accessory behavior when no window is focused.
    static func installStandardMenuShortcuts() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "MacFanCurve")
        appMenu.addItem(withTitle: MacFanCurveL10n.string("app.menu.quit_macfancurve"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: MacFanCurveL10n.string("app.menu.edit"))
        editMenu.addItem(withTitle: MacFanCurveL10n.string("app.menu.undo"), action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: MacFanCurveL10n.string("app.menu.redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: MacFanCurveL10n.string("app.menu.cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: MacFanCurveL10n.string("app.menu.copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: MacFanCurveL10n.string("app.menu.paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: MacFanCurveL10n.string("app.menu.select_all"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: MacFanCurveL10n.string("app.menu.window"))
        windowMenu.addItem(withTitle: MacFanCurveL10n.string("app.menu.close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: MacFanCurveL10n.string("app.menu.minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }
}

@main
enum MacFanCurveAppLauncher {
    @MainActor
    static func main() {
        let options = LaunchOptions.parse()
        if options.debugSensors {
            exit(DebugSensorsCLI.run())
        }
        let app = NSApplication.shared
        let delegate = MacFanCurveAppDelegate(options: options)
        app.delegate = delegate
        app.run()
    }
}

/// Lightweight rootless CLI diagnostics (`--debug-sensors`) printing live AppleSMC fan/sensor telemetry and exiting immediately.
enum DebugSensorsCLI {
    static func run() -> Int32 {
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let chip = AppleSiliconChipInfo.current()
        print("=== MacFanCurve Sensor Diagnostics (--debug-sensors) ===")
        print("macOS:   \(osVersion)")
        print("Model:   \(chip.modelIdentifier)")
        print("Chip:    \(chip.chipDisplayName) (\(chip.cpuBrandString.isEmpty ? "unknown" : chip.cpuBrandString))")

        do {
            let snapshot = try LiveFanControlService.readLiveTelemetrySnapshot()
            print("Fans:    \(snapshot.fans.count)")
            for fan in snapshot.fans {
                print(
                    String(
                        format: "  [%d] %-10@ actual=%4d RPM  target=%4d RPM  range=%d..%d RPM  mode=%@",
                        fan.index,
                        fan.name,
                        fan.actualRPM,
                        fan.targetRPM,
                        fan.minRPM,
                        fan.maxRPM,
                        fan.mode.rawValue
                    )
                )
            }

            let thermal = snapshot.thermal
            let orderedCategories: [(SensorCategory, String)] = [
                (.cpu, "CPU (.cpu)"),
                (.gpu, "GPU (.gpu)"),
                (.soc, "SoC Fallback (.soc)"),
                (.battery, "Battery (.battery)"),
                (.storage, "Storage (.storage)"),
                (.ambient, "Ambient (.ambient)"),
            ]

            print("\nDiscovered Thermal Sensors (\(thermal.sensors.count) total):")
            for (category, label) in orderedCategories {
                let items = thermal.sensors.filter { $0.category == category }
                guard !items.isEmpty else { continue }
                print("  \(label) [n=\(items.count)]:")
                for sensor in items {
                    print(String(format: "    %-6@  %6.2f°C  (%@)", sensor.id, sensor.celsius, sensor.name))
                }
            }

            func fmt(_ value: Double?) -> String {
                value.map { String(format: "%.2f°C", $0) } ?? "--"
            }

            print("\nAggregated Thermal Summary:")
            print("  primaryTempC (核心平均温度):       \(fmt(thermal.primaryTempC))")
            print("  cpuTempC     (CPU 核心均值):       \(fmt(thermal.cpuTempC))")
            print("  gpuTempC     (GPU 核心均值):       \(fmt(thermal.gpuTempC))")
            print("  socTempC     (SoC 展示/兜底):      \(fmt(thermal.socTempC))")
            print("  maxTempC     (真实最高单核/保护):  \(fmt(thermal.maxTempC))")
            fflush(stdout)
            return 0
        } catch {
            fputs("Sensor diagnostics failed: \(error.localizedDescription)\n", stderr)
            fflush(stderr)
            return 1
        }
    }
}
