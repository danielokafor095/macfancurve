import AppKit
import MacFanCurveCore
import SwiftUI

/// Offscreen deterministic 2x PNG renderer (`--render-snapshots <dir>`) capturing bilingual Light & Dark
/// showcase screenshots (BIOS PWM thermal curves, Thermal Monitor, General Settings),
/// fixed-speed custom presets, macOS 26 & 15.7 fallback, and 0/1/2/3-fan Apple Silicon topologies.
@MainActor
enum SnapshotRenderer {
    enum Target {
        case builtInAuto
        case balancedCurveActive
        case silentCurveAutoStop
        case fixedCustomLinked
        case fixedCustomMinRPM
        case fixedCustomIndependent
        case singleFanCurve
        case fanlessMonitor
        case dualFanMonitor
        case tripleFanIndependent
        case general
    }

    struct SnapshotSpec {
        let filename: String
        var scenario: MockPreviewScenario = .normal
        let darkMode: Bool
        var forceLegacyStyle: Bool = false
        let target: Target
        var expandedCategories: Set<SensorCategory> = [.cpu]
        var language: String = "zh-Hans"
        var forcedChartHoverX: [SensorCategory: CGFloat] = [:]
        var windowSize: NSSize? = nil
        var initiallyEditingCurveField: CurvePointEditField? = nil
    }

    static func renderAllSnapshots(to outputDirectory: URL) async throws -> [URL] {
        let previousDisableAnimations = RollingNumericTextConfig.disableAnimations
        RollingNumericTextConfig.disableAnimations = true
        defer { RollingNumericTextConfig.disableAnimations = previousDisableAnimations }

        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let curveFullSize = NSSize(width: 780, height: 830)
        let specs: [SnapshotSpec] = [
            SnapshotSpec(filename: "01-curve-balanced-light.png", darkMode: false, target: .balancedCurveActive, windowSize: curveFullSize),
            SnapshotSpec(filename: "02-curve-silent-autostop-dark.png", darkMode: true, target: .silentCurveAutoStop, windowSize: curveFullSize),
            SnapshotSpec(filename: "03-curve-balanced-en-light.png", darkMode: false, target: .balancedCurveActive, language: "en", windowSize: curveFullSize),
            SnapshotSpec(filename: "04-curve-balanced-default-height-light.png", darkMode: false, target: .balancedCurveActive),
            SnapshotSpec(filename: "05-fixed-custom-linked-light.png", darkMode: false, target: .fixedCustomLinked),
            SnapshotSpec(filename: "06-fixed-custom-independent-en-light.png", darkMode: false, target: .fixedCustomIndependent, language: "en"),
            SnapshotSpec(filename: "07-fixed-macos15-fallback-dark.png", darkMode: true, forceLegacyStyle: true, target: .fixedCustomLinked),
            SnapshotSpec(filename: "08-1fan-macmini-curve-light.png", scenario: .singleFan, darkMode: false, target: .singleFanCurve, windowSize: curveFullSize),
            SnapshotSpec(filename: "09-0fan-macbookair-monitor-light.png", scenario: .fanless, darkMode: false, target: .fanlessMonitor),
            SnapshotSpec(filename: "10-3fan-macpro-independent-dark.png", scenario: .tripleFan, darkMode: true, target: .tripleFanIndependent),
            SnapshotSpec(filename: "11-builtin-auto-light.png", scenario: .auto, darkMode: false, target: .builtInAuto),
            SnapshotSpec(filename: "12-general-light.png", darkMode: false, target: .general),
            SnapshotSpec(filename: "13-2fan-thermal-monitor-light.png", darkMode: false, target: .dualFanMonitor, expandedCategories: [.cpu]),
            SnapshotSpec(filename: "14-2fan-thermal-monitor-dark.png", darkMode: true, target: .dualFanMonitor, expandedCategories: [.cpu]),
            SnapshotSpec(filename: "15-curve-node-focus-dark.png", darkMode: true, target: .balancedCurveActive, language: "en", windowSize: curveFullSize, initiallyEditingCurveField: .temperature(0)),
            SnapshotSpec(filename: "16-curve-node-focus-light.png", darkMode: false, target: .balancedCurveActive, windowSize: curveFullSize, initiallyEditingCurveField: .rpm(1)),
            SnapshotSpec(filename: "17-thermal-monitor-soc-dark.png", darkMode: true, target: .dualFanMonitor, expandedCategories: [], windowSize: NSSize(width: 780, height: 1460)),
            SnapshotSpec(filename: "18-fixed-minrpm-en-dark.png", darkMode: true, target: .fixedCustomMinRPM, language: "en"),
            SnapshotSpec(filename: "19-curve-balanced-en-dark.png", darkMode: true, target: .balancedCurveActive, language: "en", windowSize: curveFullSize),
            SnapshotSpec(filename: "20-curve-balanced-zh-dark.png", darkMode: true, target: .balancedCurveActive, language: "zh-Hans", windowSize: curveFullSize),
            SnapshotSpec(filename: "21-2fan-thermal-monitor-en-light.png", darkMode: false, target: .dualFanMonitor, expandedCategories: [.cpu], language: "en"),
            SnapshotSpec(filename: "22-2fan-thermal-monitor-en-dark.png", darkMode: true, target: .dualFanMonitor, expandedCategories: [.cpu], language: "en"),
            SnapshotSpec(filename: "23-general-en-light.png", darkMode: false, target: .general, language: "en"),
            SnapshotSpec(filename: "24-general-en-dark.png", darkMode: true, target: .general, language: "en"),
            SnapshotSpec(filename: "25-general-zh-dark.png", darkMode: true, target: .general, language: "zh-Hans"),
            SnapshotSpec(filename: "26-fixed-independent-zh-light.png", darkMode: false, target: .fixedCustomIndependent, language: "zh-Hans"),
            SnapshotSpec(filename: "27-fixed-independent-zh-dark.png", darkMode: true, target: .fixedCustomIndependent, language: "zh-Hans"),
            SnapshotSpec(filename: "28-fixed-independent-en-dark.png", darkMode: true, target: .fixedCustomIndependent, language: "en"),
        ]

        var urls: [URL] = []
        for spec in specs {
            let fileURL = outputDirectory.appendingPathComponent(spec.filename)
            try await renderSingleSnapshot(spec: spec, to: fileURL)
            urls.append(fileURL)
        }
        let menuBarURLs = try await SnapshotMenuBarRenderer.renderMenuBarSnapshots(to: outputDirectory)
        urls.append(contentsOf: menuBarURLs)
        return urls
    }

    private static func renderSingleSnapshot(spec: SnapshotSpec, to fileURL: URL) async throws {
        let previousLanguage = MacFanCurveL10n.overrideLanguage
        MacFanCurveL10n.overrideLanguage = spec.language
        defer { MacFanCurveL10n.overrideLanguage = previousLanguage }

        let mock = MockFanControlService(scenario: spec.scenario, enableLiveJitter: false)
        let profile = await mock.hardwareProfile
        var tripleIndependentID: UUID?
        var fixedCustomID: UUID?
        var fixedMinRPMID: UUID?
        var fixedIndependentID: UUID?

        if spec.target == .tripleFanIndependent {
            let created = try? mock.presetStore.createPreset(
                name: spec.language == "en" ? "Triple Independent" : "三风道独立",
                icon: "wind",
                mode: .custom(.perFan([0: 1450, 1: 1850, 2: 2300]))
            )
            tripleIndependentID = created?.id
        } else if spec.scenario == .normal || spec.scenario == .auto {
            let fixed = try? mock.presetStore.createPreset(
                name: spec.language == "en" ? "Render Fixed" : "固定渲染",
                icon: "fanblades",
                mode: .custom(.linked(rpm: 4650))
            )
            fixedCustomID = fixed?.id
            if spec.target == .fixedCustomMinRPM {
                let minPreset = try? mock.presetStore.createPreset(
                    name: spec.language == "en" ? "Quiet Fixed" : "最低定速",
                    icon: "fanblades",
                    mode: .custom(.linked(rpm: profile.commonMinRPM))
                )
                fixedMinRPMID = minPreset?.id
            }
            if spec.target == .fixedCustomIndependent {
                let independent = try? mock.presetStore.createPreset(
                    name: spec.language == "en" ? "Dual Split Fixed" : "左右独立定速",
                    icon: "fanblades",
                    mode: .custom(.perFan([0: 3200, 1: 4100]))
                )
                fixedIndependentID = independent?.id
            }
        }

        if spec.target == .silentCurveAutoStop, let silent = mock.presetStore.preset(id: FanPreset.lightSeedPresetID) {
            try? await mock.applyPreset(silent)
        }

        let initial = await mock.currentSnapshot
        let vm = MacFanCurveViewModel(
            service: mock,
            initialSnapshot: initial,
            initialHardwareProfile: profile,
            isDemoMode: true
        )
        vm.expandedThermalCategories = spec.expandedCategories

        switch spec.target {
        case .builtInAuto:
            vm.selectedDestination = .preset(FanPreset.autoPresetID)
        case .balancedCurveActive, .singleFanCurve:
            vm.selectedDestination = .preset(FanPreset.balancedSeedPresetID)
        case .silentCurveAutoStop:
            vm.selectedDestination = .preset(FanPreset.lightSeedPresetID)
        case .fixedCustomLinked:
            vm.selectedDestination = .preset(fixedCustomID ?? FanPreset.balancedSeedPresetID)
        case .fixedCustomMinRPM:
            vm.selectedDestination = .preset(fixedMinRPMID ?? fixedCustomID ?? FanPreset.balancedSeedPresetID)
        case .fixedCustomIndependent:
            vm.selectedDestination = .preset(fixedIndependentID ?? fixedCustomID ?? FanPreset.balancedSeedPresetID)
        case .fanlessMonitor, .dualFanMonitor:
            vm.selectedDestination = .thermalMonitor
        case .tripleFanIndependent:
            vm.selectedDestination = .preset(tripleIndependentID ?? FanPreset.balancedSeedPresetID)
        case .general:
            vm.selectedDestination = .general
        }

        let appearance = NSAppearance(named: spec.darkMode ? .darkAqua : .aqua)!
        let colorScheme: ColorScheme = spec.darkMode ? .dark : .light
        let size = spec.windowSize ?? PreferencesWindowController.defaultSize

        let previewShell = SnapshotWindowShell(
            viewModel: vm,
            darkMode: spec.darkMode,
            forceLegacyStyle: spec.forceLegacyStyle,
            initiallyEditingCurveField: spec.initiallyEditingCurveField
        )
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, colorScheme)
        .environment(\.locale, Locale(identifier: spec.language))
        .environment(\.controlActiveState, .key)
        .environment(\.macFanCurveForceLegacySequoiaStyle, spec.forceLegacyStyle)
        .environment(\.thermalChartForcedHoverX, spec.forcedChartHoverX)

        let hosting = NSHostingView(rootView: previewShell)
        hosting.appearance = appearance
        hosting.frame = NSRect(origin: .zero, size: size)

        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.appearance = appearance
        window.contentView = hosting
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        try? await Task.sleep(for: .milliseconds(120))
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()

        let contentRep = try SnapshotWindowFrameCompositor.makeRetinaBitmap(size: size)
        appearance.performAsCurrentDrawingAppearance {
            hosting.cacheDisplay(in: hosting.bounds, to: contentRep)
        }

        let framedRep = try SnapshotWindowFrameCompositor.compositeFramedWindow(
            from: contentRep,
            windowSize: size,
            darkMode: spec.darkMode,
            forceLegacyStyle: spec.forceLegacyStyle,
            appearance: appearance
        )

        guard let pngData = framedRep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "MacFanCurveSnapshot", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
        }

        try pngData.write(to: fileURL, options: [.atomic])
    }
}
