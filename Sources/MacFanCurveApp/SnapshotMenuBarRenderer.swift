import AppKit
import MacFanCurveCore
import SwiftUI

/// Offscreen deterministic 2× Retina renderer for bilingual Light & Dark menu bar showcase screenshots.
/// Extracts the live status bar symbol/title and dropdown `NSMenu` items directly from `StatusBarController`
/// and `MacFanCurveViewModel`, then composites them inside a clean notched macOS desktop corner card
/// using `SnapshotWindowFrameCompositor` so style, shadows, and typography match the Preferences captures.
@MainActor
enum SnapshotMenuBarRenderer {
    struct MenuBarSnapshotSpec {
        let filename: String
        let darkMode: Bool
        let language: String
    }

    struct ExtractedMenuItem: Identifiable {
        let id: Int
        let isSeparator: Bool
        let title: String
        let isEnabled: Bool
        let isChecked: Bool
        let keyEquivalent: String
    }

    struct ExtractedMenuBarState {
        let symbolName: String
        let statusTitle: String
        let statusFont: NSFont
        let items: [ExtractedMenuItem]
        let clockText: String
    }

    static let showcaseSize = NSSize(width: 446, height: 316)
    static let menuBarHeight: CGFloat = 32
    static let notchWidth: CGFloat = 70
    static let notchCornerRadius: CGFloat = 10

    static let defaultSpecs: [MenuBarSnapshotSpec] = [
        MenuBarSnapshotSpec(filename: "29-menubar-zh-light.png", darkMode: false, language: "zh-Hans"),
        MenuBarSnapshotSpec(filename: "30-menubar-zh-dark.png", darkMode: true, language: "zh-Hans"),
        MenuBarSnapshotSpec(filename: "31-menubar-en-light.png", darkMode: false, language: "en"),
        MenuBarSnapshotSpec(filename: "32-menubar-en-dark.png", darkMode: true, language: "en"),
    ]

    static func renderMenuBarSnapshots(to outputDirectory: URL) async throws -> [URL] {
        var urls: [URL] = []
        for spec in defaultSpecs {
            let fileURL = outputDirectory.appendingPathComponent(spec.filename)
            try await renderSingleMenuBarSnapshot(spec: spec, to: fileURL)
            urls.append(fileURL)
        }
        return urls
    }

    private static func renderSingleMenuBarSnapshot(
        spec: MenuBarSnapshotSpec,
        to fileURL: URL
    ) async throws {
        let previousLanguage = MacFanCurveL10n.overrideLanguage
        MacFanCurveL10n.overrideLanguage = spec.language
        defer { MacFanCurveL10n.overrideLanguage = previousLanguage }

        let state = await captureProductionStatusBarState(language: spec.language)
        let appearance = NSAppearance(named: spec.darkMode ? .darkAqua : .aqua)!
        let colorScheme: ColorScheme = spec.darkMode ? .dark : .light
        let size = showcaseSize

        let view = SnapshotMenuBarShowcaseView(
            state: state,
            darkMode: spec.darkMode
        )
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, colorScheme)
        .environment(\.locale, Locale(identifier: spec.language))
        .environment(\.controlActiveState, .key)

        let hosting = NSHostingView(rootView: view)
        hosting.appearance = appearance
        hosting.frame = NSRect(origin: .zero, size: size)

        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size),
            styleMask: [.borderless],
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
        try? await Task.sleep(for: .milliseconds(80))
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
            forceLegacyStyle: false,
            appearance: appearance
        )

        // Repaint the pure matte-black camera notch on top of the inner specular highlight rim
        // so the top/left edges of the hardware notch stay crisp matte black without a pale gray hairline.
        paintCleanNotchOverlay(onto: framedRep, windowSize: size)

        guard let pngData = framedRep.representation(using: .png, properties: [:]) else {
            throw NSError(
                domain: "MacFanCurveSnapshot",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "Failed to encode menu bar snapshot PNG"]
            )
        }
        try pngData.write(to: fileURL, options: [.atomic])
    }

    private static func paintCleanNotchOverlay(onto framedRep: NSBitmapImageRep, windowSize: NSSize) {
        guard let nsContext = NSGraphicsContext(bitmapImageRep: framedRep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsContext
        defer { NSGraphicsContext.restoreGraphicsState() }

        let cg = nsContext.cgContext
        cg.setAllowsAntialiasing(true)
        cg.setShouldAntialias(true)

        let windowRect = CGRect(
            x: SnapshotWindowFrameCompositor.horizontalPadding,
            y: SnapshotWindowFrameCompositor.bottomPadding,
            width: windowSize.width,
            height: windowSize.height
        )
        let windowClip = RoundedRectangle(cornerRadius: 16, style: .continuous)
            .path(in: windowRect)
            .cgPath

        // In CoreGraphics Y-up coords, the top-left of windowRect is (minX, maxY).
        let notchRect = CGRect(
            x: windowRect.minX,
            y: windowRect.maxY - menuBarHeight,
            width: notchWidth,
            height: menuBarHeight
        )
        let r = notchCornerRadius
        let notchPath = CGMutablePath()
        notchPath.move(to: CGPoint(x: notchRect.minX, y: notchRect.maxY))
        notchPath.addLine(to: CGPoint(x: notchRect.maxX, y: notchRect.maxY))
        notchPath.addLine(to: CGPoint(x: notchRect.maxX, y: notchRect.minY + r))
        notchPath.addQuadCurve(
            to: CGPoint(x: notchRect.maxX - r, y: notchRect.minY),
            control: CGPoint(x: notchRect.maxX, y: notchRect.minY)
        )
        notchPath.addLine(to: CGPoint(x: notchRect.minX, y: notchRect.minY))
        notchPath.closeSubpath()

        cg.saveGState()
        cg.addPath(windowClip)
        cg.clip()
        cg.addPath(notchPath)
        cg.setFillColor(CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [0.03, 0.035, 0.045, 1.0])!)
        cg.fillPath()
        cg.restoreGState()
    }

    private static func captureProductionStatusBarState(language: String) async -> ExtractedMenuBarState {
        let mock = MockFanControlService(scenario: .normal, enableLiveJitter: false)
        let profile = await mock.hardwareProfile
        _ = try? mock.presetStore.createPreset(
            name: language == "en" ? "Render Fixed" : "固定渲染",
            icon: "fanblades",
            mode: .custom(.linked(rpm: 4650))
        )

        let initial = await mock.currentSnapshot
        let vm = MacFanCurveViewModel(
            service: mock,
            initialSnapshot: initial,
            initialHardwareProfile: profile,
            isDemoMode: true
        )
        // Showcase the notch-friendly compact RPM + Temperature status bar readout (`4,409 · 63°C`)
        vm.preferences.menuBarDisplayMode = .rpmAndTemperature

        let statusBar = StatusBarController(viewModel: vm)
        defer { statusBar.teardown() }

        let menu = NSMenu()
        statusBar.populateMenu(menu)

        let buttonTitle = (statusBar.currentStatusItem.button?.title ?? "")
            .trimmingCharacters(in: .whitespaces)
        let symbolName = statusBar.currentSymbolName ?? StatusBarController.spinningFanSymbols[0]

        let extractedItems: [ExtractedMenuItem] = menu.items.enumerated().map { idx, item in
            ExtractedMenuItem(
                id: idx,
                isSeparator: item.isSeparatorItem,
                title: item.title,
                isEnabled: item.isEnabled,
                isChecked: item.state == .on,
                keyEquivalent: item.keyEquivalent
            )
        }

        return ExtractedMenuBarState(
            symbolName: symbolName,
            statusTitle: buttonTitle,
            statusFont: StatusBarController.statusBarFont,
            items: extractedItems,
            clockText: language == "en" ? "9:41" : "09:41"
        )
    }
}

private struct SnapshotMenuBarShowcaseView: View {
    let state: SnapshotMenuBarRenderer.ExtractedMenuBarState
    let darkMode: Bool

    private var menuBarHeight: CGFloat { SnapshotMenuBarRenderer.menuBarHeight }
    private var notchWidth: CGFloat { SnapshotMenuBarRenderer.notchWidth }
    private let statusItemLeadingOffset: CGFloat = 85
    private let menuWidth: CGFloat = 252

    var body: some View {
        ZStack(alignment: .topLeading) {
            desktopBackdrop

            // Authentic macOS top menu bar with MacBook Pro camera notch extending from top-left
            topMenuBar

            // Floating native NSMenu dropdown anchored directly below the active status item
            dropdownMenuCard
                .padding(.top, menuBarHeight + 5)
                .padding(.leading, statusItemLeadingOffset)
        }
    }

    private var desktopBackdrop: some View {
        ZStack {
            LinearGradient(
                colors: darkMode
                    ? [
                        Color(red: 0.085, green: 0.112, blue: 0.168),
                        Color(red: 0.118, green: 0.162, blue: 0.245),
                        Color(red: 0.075, green: 0.098, blue: 0.145),
                    ]
                    : [
                        Color(red: 0.825, green: 0.875, blue: 0.942),
                        Color(red: 0.892, green: 0.922, blue: 0.962),
                        Color(red: 0.805, green: 0.855, blue: 0.925),
                    ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            RadialGradient(
                colors: darkMode
                    ? [Color(red: 0.18, green: 0.36, blue: 0.62).opacity(0.32), .clear]
                    : [Color(red: 0.56, green: 0.74, blue: 0.98).opacity(0.30), .clear],
                center: UnitPoint(x: 0.84, y: 0.18),
                startRadius: 10,
                endRadius: 310
            )

            RadialGradient(
                colors: darkMode
                    ? [Color(red: 0.24, green: 0.18, blue: 0.44).opacity(0.22), .clear]
                    : [Color.white.opacity(0.50), .clear],
                center: UnitPoint(x: 0.20, y: 0.82),
                startRadius: 10,
                endRadius: 280
            )
        }
    }

    private var topMenuBar: some View {
        ZStack(alignment: .leading) {
            Rectangle()
                .fill(
                    darkMode
                        ? Color(red: 0.11, green: 0.13, blue: 0.17).opacity(0.76)
                        : Color.white.opacity(0.76)
                )
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(darkMode ? Color.white.opacity(0.11) : Color.black.opacity(0.08))
                        .frame(height: 0.5)
                }

            // Active MacFanCurve status item anchored right of the notch + standard system icons on right
            HStack(spacing: 0) {
                activeStatusItemPill
                    .padding(.leading, statusItemLeadingOffset)

                Spacer(minLength: 10)

                HStack(spacing: 12) {
                    Image(systemName: "wifi")
                        .font(.system(size: 12, weight: .medium))
                    Image(systemName: "battery.100percent")
                        .font(.system(size: 14, weight: .regular))
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5, weight: .medium))
                    Image(systemName: "switch.2")
                        .font(.system(size: 12, weight: .medium))
                    Text(state.clockText)
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                }
                .foregroundStyle(Color(nsColor: .labelColor).opacity(0.88))
                .padding(.trailing, 14)
            }
        }
        .frame(height: menuBarHeight)
    }

    private var activeStatusItemPill: some View {
        HStack(spacing: 5) {
            Image(systemName: state.symbolName)
                .font(.system(size: 12.5, weight: .medium))
            Text(state.statusTitle)
                .font(Font(state.statusFont))
                .lineLimit(1)
        }
        .foregroundStyle(Color(nsColor: .labelColor))
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(darkMode ? Color.white.opacity(0.20) : Color.black.opacity(0.12))
        )
    }

    private var dropdownMenuCard: some View {
        let menuShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(state.items) { item in
                if item.isSeparator {
                    Rectangle()
                        .fill(Color.primary.opacity(darkMode ? 0.14 : 0.10))
                        .frame(height: 1)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 4)
                } else {
                    menuRow(item)
                }
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 5)
        .frame(width: menuWidth, alignment: .leading)
        .background(
            menuShape
                .fill(
                    darkMode
                        ? Color(red: 0.145, green: 0.155, blue: 0.180).opacity(0.94)
                        : Color(red: 0.980, green: 0.985, blue: 0.992).opacity(0.95)
                )
        )
        .overlay(
            menuShape
                .strokeBorder(
                    darkMode ? Color.white.opacity(0.16) : Color.black.opacity(0.10),
                    lineWidth: 0.5
                )
        )
        .shadow(
            color: Color.black.opacity(darkMode ? 0.50 : 0.18),
            radius: 16,
            x: 0,
            y: 9
        )
        .shadow(
            color: Color.black.opacity(darkMode ? 0.28 : 0.08),
            radius: 3,
            x: 0,
            y: 1
        )
    }

    private func menuRow(_ item: SnapshotMenuBarRenderer.ExtractedMenuItem) -> some View {
        let fontSize: CGFloat = item.isEnabled ? 13 : 12
        let rowHeight: CGFloat = item.isEnabled ? 22 : 20
        let rowFont = Font(NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .regular))

        return HStack(spacing: 0) {
            Group {
                if item.isChecked {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color(nsColor: .labelColor))
                } else {
                    Color.clear
                }
            }
            .frame(width: 15, alignment: .leading)

            Text(item.title)
                .font(rowFont)
                .foregroundStyle(
                    item.isEnabled
                        ? Color(nsColor: .labelColor)
                        : Color(nsColor: .secondaryLabelColor)
                )
                .lineLimit(1)

            Spacer(minLength: 12)

            if !item.keyEquivalent.isEmpty {
                Text("⌘\(item.keyEquivalent.uppercased())")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: rowHeight)
    }
}
