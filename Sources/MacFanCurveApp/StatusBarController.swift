import AppKit
import MacFanCurveCore

/// Ultra-clean native macOS `NSStatusItem` + `NSMenu` controller.
/// Zero service/helper clutter: adapts cleanly to 0-fan (MacBook Air), 1-fan, 2-fan, and 3+-fan Apple Silicon Macs,
/// and automatically steps down display width when colliding with a MacBook camera notch without altering preferences.
@MainActor
final class StatusBarController: NSObject {
    static var fanlessNoteMenuTitle: String { MacFanCurveL10n.string("menubar.fanless_note") }
    static let statusBarFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    static let spinningFanSymbols = ["fan.fill", "fanblades.fill", "gauge.medium"]
    static let idleFanSymbols = ["fan", "fanblades", "gauge.medium"]
    static let fanlessSymbols = ["thermometer.medium", "thermometer"]

    private static let symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
    private static let settleCheckDelayMs = 150
    private static let initialAttachCheckDelaysMs = [500, 500]

    let viewModel: MacFanCurveViewModel
    private let statusItem: NSStatusItem
    private let menu: NSMenu
    private let symbolImageLoader: (String) -> NSImage?

    private var notchFitPolicy: MenuBarNotchFitPolicy
    private var symbolImageCache: [String: NSImage] = [:]
    private var missingSymbolNames: Set<String> = []
    private var lastSymbolName: String?
    private var lastTitleText: String?
    private var lastLength: CGFloat?
    private var hasRenderedInitialDisplay = false
    private var hasSeenPlacedWindow = false
    private(set) var buttonMutationCount = 0
    var isMenuOpen = false
    weak var liveFanMenuItem: NSMenuItem?
    weak var liveTempMenuItem: NSMenuItem?

    private weak var observedWindow: NSWindow?
    nonisolated(unsafe) private var screenParametersObserver: NSObjectProtocol?
    nonisolated(unsafe) private var windowMoveObserver: NSObjectProtocol?
    nonisolated(unsafe) private var windowScreenObserver: NSObjectProtocol?
    private var notchFitSettleTask: Task<Void, Never>?
    private var initialAttachCheckTask: Task<Void, Never>?

    var currentStatusItem: NSStatusItem {
        statusItem
    }

    var currentSymbolName: String? {
        lastSymbolName
    }

    var currentRenderedDisplayMode: MenuBarDisplayMode {
        notchFitPolicy.renderedMode
    }

    var isNotchDegraded: Bool {
        notchFitPolicy.isDegraded
    }

    init(
        viewModel: MacFanCurveViewModel,
        symbolImageLoader: @escaping (String) -> NSImage? = {
            NSImage(systemSymbolName: $0, accessibilityDescription: "MacFanCurve")
        }
    ) {
        self.viewModel = viewModel
        self.symbolImageLoader = symbolImageLoader
        let policy = MenuBarNotchFitPolicy(
            effectiveMode: viewModel.effectiveMenuBarDisplayMode,
            hasFans: viewModel.hasFans
        )
        self.notchFitPolicy = policy
        let initialTitle = viewModel.menuBarTitleText(for: policy.renderedMode)
        let initialLength = (initialTitle?.isEmpty == false)
            ? NSStatusItem.variableLength
            : NSStatusItem.squareLength
        self.statusItem = NSStatusBar.system.statusItem(withLength: initialLength)
        self.menu = NSMenu()
        super.init()

        menu.autoenablesItems = false
        menu.delegate = self

        statusItem.isVisible = true
        if let button = statusItem.button {
            button.font = Self.statusBarFont
        }
        statusItem.menu = menu

        registerScreenParametersObserver()
        attachWindowObserversIfNeeded()

        viewModel.onStatusBarNeedsRefresh = { [weak self] in
            self?.updateStatusItemDisplay()
        }
        updateStatusItemDisplay(scheduleFitCheck: true)
        scheduleInitialAttachFitChecks()
    }

    deinit {
        if let observer = screenParametersObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = windowMoveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = windowScreenObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func teardown() {
        notchFitSettleTask?.cancel()
        notchFitSettleTask = nil
        initialAttachCheckTask?.cancel()
        initialAttachCheckTask = nil

        if let observer = screenParametersObserver {
            NotificationCenter.default.removeObserver(observer)
            screenParametersObserver = nil
        }
        removeWindowObservers()
        observedWindow = nil

        statusItem.menu = nil
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    // MARK: - Live Status Bar Display

    func updateStatusItemDisplay(scheduleFitCheck: Bool = false) {
        guard let button = statusItem.button else { return }

        attachWindowObserversIfNeeded()

        let configChanged = notchFitPolicy.updateConfiguration(
            effectiveMode: viewModel.effectiveMenuBarDisplayMode,
            hasFans: viewModel.hasFans
        )

        let candidates: [String]
        if !viewModel.hasFans {
            candidates = Self.fanlessSymbols
        } else {
            let isSpinning = (viewModel.snapshot.telemetry?.maxActualRPM ?? 0) > 0
            candidates = isSpinning ? Self.spinningFanSymbols : Self.idleFanSymbols
        }

        let resolvedSymbol = resolveSymbol(candidates: candidates)
        let rawTitle = viewModel.menuBarTitleText(for: notchFitPolicy.renderedMode)
        let normalizedTitle: String? = (rawTitle?.isEmpty == false) ? rawTitle : nil

        let targetLength: CGFloat
        if resolvedSymbol == nil || normalizedTitle != nil {
            targetLength = NSStatusItem.variableLength
        } else {
            targetLength = NSStatusItem.squareLength
        }

        let symbolKey = resolvedSymbol?.name
        let fallbackTitle = (resolvedSymbol == nil && normalizedTitle == nil)
            ? MacFanCurveL10n.string("sidebar.telemetry.fan")
            : nil
        let effectiveTitleKey = normalizedTitle ?? fallbackTitle
        let didMutateButton: Bool
        if hasRenderedInitialDisplay,
           symbolKey == lastSymbolName,
           effectiveTitleKey == lastTitleText,
           targetLength == lastLength,
           statusItem.isVisible
        {
            didMutateButton = false
        } else {
            // Pure native AppKit button properties only (NEVER assign button.attributedTitle,
            // which causes layout collapse / invisible status items on macOS 15.7 Sequoia).
            if let resolvedSymbol {
                button.image = resolvedSymbol.image
                if let titleText = normalizedTitle {
                    button.font = Self.statusBarFont
                    button.title = " \(titleText)"
                    button.imagePosition = .imageLeading
                    statusItem.length = NSStatusItem.variableLength
                } else {
                    button.title = ""
                    button.imagePosition = .imageOnly
                    statusItem.length = NSStatusItem.squareLength
                }
            } else {
                button.image = nil
                button.font = Self.statusBarFont
                button.title = effectiveTitleKey ?? MacFanCurveL10n.string("sidebar.telemetry.fan")
                button.imagePosition = .noImage
                statusItem.length = NSStatusItem.variableLength
            }

            statusItem.isVisible = true
            button.needsLayout = true
            button.needsDisplay = true

            lastSymbolName = symbolKey
            lastTitleText = effectiveTitleKey
            lastLength = targetLength
            hasRenderedInitialDisplay = true
            buttonMutationCount += 1
            didMutateButton = true
        }

        let nextToolTip = viewModel.transientError
        if button.toolTip != nextToolTip {
            button.toolTip = nextToolTip
        }
        if configChanged || didMutateButton || scheduleFitCheck {
            scheduleNotchFitCheck()
        }
        if isMenuOpen {
            refreshOpenMenuTelemetryItems()
        }
    }

    // MARK: - Notch Collision Evaluation & Observation

    @discardableResult
    func evaluateNotchFit() -> MenuBarNotchFitDecision {
        attachWindowObserversIfNeeded()
        guard let window = statusItem.button?.window,
              let screen = window.screen
        else {
            return .ignoredUnplaced
        }
        return evaluateNotchFit(
            windowFrame: window.frame,
            auxRightArea: Self.normalizedAuxiliaryTopRightArea(for: screen)
        )
    }

    @discardableResult
    func evaluateNotchFit(windowFrame: CGRect, auxRightArea: CGRect?) -> MenuBarNotchFitDecision {
        let decision = notchFitPolicy.evaluate(windowFrame: windowFrame, auxRightArea: auxRightArea)
        if decision != .ignoredUnplaced {
            hasSeenPlacedWindow = true
            initialAttachCheckTask?.cancel()
            initialAttachCheckTask = nil
        }

        switch decision {
        case .degraded, .recovered:
            updateStatusItemDisplay(scheduleFitCheck: true)
        case .ignoredUnplaced, .unchanged, .clampedAtMinimum:
            break
        }
        return decision
    }

    static func normalizedAuxiliaryTopRightArea(for screen: NSScreen?) -> CGRect? {
        MenuBarNotchFitPolicy.normalizedAuxiliaryRightArea(screen?.auxiliaryTopRightArea)
    }

    private func registerScreenParametersObserver() {
        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleScreenOrWindowLayoutChanged()
            }
        }
    }

    private func attachWindowObserversIfNeeded() {
        let currentWindow = statusItem.button?.window
        guard currentWindow !== observedWindow else { return }

        removeWindowObservers()
        observedWindow = currentWindow
        guard let currentWindow else { return }

        windowMoveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: currentWindow,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleScreenOrWindowLayoutChanged()
            }
        }
        windowScreenObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeScreenNotification,
            object: currentWindow,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleScreenOrWindowLayoutChanged()
            }
        }
    }

    private func removeWindowObservers() {
        if let observer = windowMoveObserver {
            NotificationCenter.default.removeObserver(observer)
            windowMoveObserver = nil
        }
        if let observer = windowScreenObserver {
            NotificationCenter.default.removeObserver(observer)
            windowScreenObserver = nil
        }
    }

    private func handleScreenOrWindowLayoutChanged() {
        attachWindowObserversIfNeeded()
        scheduleNotchFitCheck()
    }

    private func scheduleNotchFitCheck(delayMs: Int = settleCheckDelayMs) {
        notchFitSettleTask?.cancel()
        notchFitSettleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self else { return }
            self.notchFitSettleTask = nil
            _ = self.evaluateNotchFit()
        }
    }

    private func scheduleInitialAttachFitChecks() {
        initialAttachCheckTask?.cancel()
        initialAttachCheckTask = Task { @MainActor [weak self] in
            for delayMs in Self.initialAttachCheckDelaysMs {
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled, let self else { return }
                if self.hasSeenPlacedWindow {
                    self.initialAttachCheckTask = nil
                    return
                }
                if self.notchFitSettleTask != nil {
                    continue
                }
                _ = self.evaluateNotchFit()
                if self.hasSeenPlacedWindow {
                    self.initialAttachCheckTask = nil
                    return
                }
            }
            self?.initialAttachCheckTask = nil
        }
    }

    // MARK: - Diagnostics

    func debugDiagnosticsReport(elapsedLabel: String) -> String {
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let chip = viewModel.chipDisplayName
        let model = viewModel.hardwareProfile.modelIdentifier
        let configuredMode = viewModel.preferences.menuBarDisplayMode.rawValue
        let effectiveMode = viewModel.effectiveMenuBarDisplayMode.rawValue
        let renderedMode = notchFitPolicy.renderedMode.rawValue
        let notchDegraded = notchFitPolicy.isDegraded
        let lengthLabel: String
        if statusItem.length == NSStatusItem.squareLength {
            lengthLabel = "squareLength(\(statusItem.length))"
        } else if statusItem.length == NSStatusItem.variableLength {
            lengthLabel = "variableLength(\(statusItem.length))"
        } else {
            lengthLabel = "\(statusItem.length)"
        }

        let button = statusItem.button
        let hasImage = button?.image != nil
        let imageSize = button?.image.map { NSStringFromSize($0.size) } ?? "nil"
        let buttonTitle = button.map { String(reflecting: $0.title) } ?? "nil"
        let imagePosRaw = button.map { "\($0.imagePosition.rawValue)" } ?? "nil"
        let buttonFrame = button.map { NSStringFromRect($0.frame) } ?? "nil"
        let window = button?.window
        let windowFrame = window.map { NSStringFromRect($0.frame) } ?? "nil"
        let windowVisible = window.map { "\($0.isVisible)" } ?? "nil"
        let screen = window?.screen
        let screenFrame = screen.map { NSStringFromRect($0.frame) } ?? "nil"
        let auxRight = Self.normalizedAuxiliaryTopRightArea(for: screen)
        let auxRightSummary = auxRight.map { NSStringFromRect($0) } ?? "none"
        let clearanceSummary: String
        if let window,
           let auxRight,
           MenuBarNotchFitPolicy.isPlacedInMenuBar(windowFrame: window.frame, auxRightArea: auxRight)
        {
            let clearance = MenuBarNotchFitPolicy.availableClearance(windowFrame: window.frame, auxRightArea: auxRight)
            clearanceSummary = String(format: "%.1fpt", clearance)
        } else {
            clearanceSummary = "n/a"
        }

        let statusItemDefaults = UserDefaults.standard.dictionaryRepresentation()
            .filter { $0.key.hasPrefix("NSStatusItem") }
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
        let defaultsSummary = statusItemDefaults.isEmpty ? "<none>" : statusItemDefaults.joined(separator: ", ")

        return """
        [debug-statusbar t=\(elapsedLabel)]
          macOS=\(osVersion) | chip=\(chip) (\(model)) | hasFans=\(viewModel.hasFans) (fanCount=\(viewModel.fanCount))
          menuBarDisplayMode: configured=\(configuredMode), effective=\(effectiveMode), rendered=\(renderedMode), notchDegraded=\(notchDegraded)
          statusItem: isVisible=\(statusItem.isVisible), length=\(lengthLabel), symbol=\(lastSymbolName ?? "nil"), mutations=\(buttonMutationCount)
          button: image!=nil=\(hasImage), image.size=\(imageSize), title=\(buttonTitle), imagePosition.rawValue=\(imagePosRaw), frame=\(buttonFrame)
          window: frame=\(windowFrame), isVisible=\(windowVisible), screen.frame=\(screenFrame), auxRight=\(auxRightSummary), availableClearance=\(clearanceSummary)
          UserDefaults(NSStatusItem*): \(defaultsSummary)
        """
    }

    private func resolveSymbol(candidates: [String]) -> (name: String, image: NSImage)? {
        for name in candidates {
            if let cached = symbolImageCache[name] {
                return (name, cached)
            }
            if missingSymbolNames.contains(name) {
                continue
            }
            if let raw = symbolImageLoader(name) {
                let configured = raw.withSymbolConfiguration(Self.symbolConfiguration) ?? raw
                configured.isTemplate = true
                symbolImageCache[name] = configured
                return (name, configured)
            }
            missingSymbolNames.insert(name)
        }
        return nil
    }
}
