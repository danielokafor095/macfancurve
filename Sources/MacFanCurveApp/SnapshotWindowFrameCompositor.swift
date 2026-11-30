import AppKit
import MacFanCurveCore
import SwiftUI

/// Composites an offscreen 2× Retina `SnapshotWindowShell` capture into an authentic
/// macOS `⌘⇧4 → Space` framed window image (continuous rounded window clip, soft layered
/// ambient & grounding shadows on transparent padding, subtle inner top specular highlight,
/// and crisp outer hairline rim adapting cleanly to Light and Dark appearances).
@MainActor
enum SnapshotWindowFrameCompositor {
    static let horizontalPadding: CGFloat = 44
    static let topPadding: CGFloat = 38
    static let bottomPadding: CGFloat = 58

    static func makeRetinaBitmap(size: NSSize) throws -> NSBitmapImageRep {
        let scale = 2
        let pixelW = max(1, Int(size.width.rounded()) * scale)
        let pixelH = max(1, Int(size.height.rounded()) * scale)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelW,
            pixelsHigh: pixelH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw NSError(domain: "MacFanCurveSnapshot", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap"])
        }
        rep.size = size
        return rep
    }

    static func compositeFramedWindow(
        from contentRep: NSBitmapImageRep,
        windowSize: NSSize,
        darkMode: Bool,
        forceLegacyStyle: Bool,
        appearance: NSAppearance
    ) throws -> NSBitmapImageRep {
        guard let contentCGImage = contentRep.cgImage else {
            throw NSError(domain: "MacFanCurveSnapshot", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to extract CGImage"])
        }

        let cornerRadius: CGFloat = forceLegacyStyle ? 12 : 16
        let canvasSize = NSSize(
            width: windowSize.width + horizontalPadding * 2,
            height: windowSize.height + topPadding + bottomPadding
        )
        let windowRect = CGRect(
            x: horizontalPadding,
            y: bottomPadding,
            width: windowSize.width,
            height: windowSize.height
        )

        let framedRep = try makeRetinaBitmap(size: canvasSize)
        guard let nsContext = NSGraphicsContext(bitmapImageRep: framedRep) else {
            throw NSError(domain: "MacFanCurveSnapshot", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to create graphics context"])
        }

        let baseColor = resolvedOpaqueWindowBackgroundColor(darkMode: darkMode, appearance: appearance)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsContext
        defer { NSGraphicsContext.restoreGraphicsState() }

        let cg = nsContext.cgContext
        cg.setAllowsAntialiasing(true)
        cg.setShouldAntialias(true)
        cg.interpolationQuality = .high

        let windowPath = continuousRoundedRectPath(in: windowRect, cornerRadius: cornerRadius)
        let shadowCasterPath = continuousRoundedRectPath(
            in: windowRect.insetBy(dx: 0.5, dy: 0.5),
            cornerRadius: max(0, cornerRadius - 0.5)
        )

        // 1. Layered soft ambient + tight grounding macOS window shadows on transparent margins.
        let shadowLayers: [(offsetY: CGFloat, blur: CGFloat, opacity: CGFloat)] = darkMode
            ? [(-14, 34, 0.52), (-2, 6, 0.26)]
            : [(-14, 34, 0.24), (-2, 6, 0.10)]

        for layer in shadowLayers {
            cg.saveGState()
            let shadow = NSShadow()
            shadow.shadowOffset = NSSize(width: 0, height: layer.offsetY)
            shadow.shadowBlurRadius = layer.blur
            shadow.shadowColor = NSColor.black.withAlphaComponent(layer.opacity)
            shadow.set()
            cg.setFillColor(baseColor)
            cg.addPath(shadowCasterPath)
            cg.fillPath()
            cg.restoreGState()
        }

        // 2. Clipped native 2× window surface.
        cg.saveGState()
        cg.addPath(windowPath)
        cg.clip()
        cg.draw(contentCGImage, in: windowRect)
        cg.restoreGState()

        // 3. Subtle inner top specular highlight & bevel rim (adapting cleanly to Light / Dark).
        drawInnerHighlightRim(in: cg, windowRect: windowRect, windowPath: windowPath, cornerRadius: cornerRadius, darkMode: darkMode)

        // 4. Crisp 0.5pt–0.75pt outer rim defining the rounded window silhouette on Light & Dark pages.
        drawOuterBorderRim(in: cg, windowRect: windowRect, cornerRadius: cornerRadius, darkMode: darkMode)

        return framedRep
    }

    private static func resolvedOpaqueWindowBackgroundColor(darkMode: Bool, appearance: NSAppearance) -> CGColor {
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            resolved = NSColor.windowBackgroundColor.usingColorSpace(.deviceRGB)?.withAlphaComponent(1.0)
        }
        if let resolved {
            return resolved.cgColor
        }
        let gray: CGFloat = darkMode ? 0.14 : 0.95
        return CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [gray, gray, gray, 1.0])!
    }

    private static func drawInnerHighlightRim(
        in cg: CGContext,
        windowRect: CGRect,
        windowPath: CGPath,
        cornerRadius: CGFloat,
        darkMode: Bool
    ) {
        cg.saveGState()
        cg.addPath(windowPath)
        cg.clip()

        let innerRimPath = continuousRoundedRectPath(
            in: windowRect.insetBy(dx: 0.75, dy: 0.75),
            cornerRadius: max(0, cornerRadius - 0.75)
        )
        cg.addPath(innerRimPath)
        cg.setLineWidth(1.0)
        cg.replacePathWithStrokedPath()
        cg.clip()

        let rgbSpace = CGColorSpaceCreateDeviceRGB()
        let highlightColors: [CGColor] = darkMode
            ? [
                CGColor(colorSpace: rgbSpace, components: [1, 1, 1, 0.28])!,
                CGColor(colorSpace: rgbSpace, components: [1, 1, 1, 0.15])!,
                CGColor(colorSpace: rgbSpace, components: [1, 1, 1, 0.11])!,
            ]
            : [
                CGColor(colorSpace: rgbSpace, components: [1, 1, 1, 0.80])!,
                CGColor(colorSpace: rgbSpace, components: [1, 1, 1, 0.30])!,
                CGColor(colorSpace: rgbSpace, components: [1, 1, 1, 0.12])!,
            ]
        let locations: [CGFloat] = [0.0, 0.14, 1.0]
        if let gradient = CGGradient(colorsSpace: rgbSpace, colors: highlightColors as CFArray, locations: locations) {
            cg.drawLinearGradient(
                gradient,
                start: CGPoint(x: windowRect.midX, y: windowRect.maxY),
                end: CGPoint(x: windowRect.midX, y: windowRect.minY),
                options: []
            )
        }
        cg.restoreGState()
    }

    private static func drawOuterBorderRim(
        in cg: CGContext,
        windowRect: CGRect,
        cornerRadius: CGFloat,
        darkMode: Bool
    ) {
        cg.saveGState()
        let rgbSpace = CGColorSpaceCreateDeviceRGB()
        let outerRimInset: CGFloat = darkMode ? 0.375 : 0.25
        let outerRimPath = continuousRoundedRectPath(
            in: windowRect.insetBy(dx: outerRimInset, dy: outerRimInset),
            cornerRadius: max(0, cornerRadius - outerRimInset)
        )
        cg.addPath(outerRimPath)
        cg.setLineWidth(darkMode ? 0.75 : 0.5)
        cg.setStrokeColor(CGColor(colorSpace: rgbSpace, components: [0, 0, 0, darkMode ? 0.58 : 0.15])!)
        cg.strokePath()
        cg.restoreGState()
    }

    private static func continuousRoundedRectPath(in rect: CGRect, cornerRadius: CGFloat) -> CGPath {
        RoundedRectangle(cornerRadius: max(0, cornerRadius), style: .continuous)
            .path(in: rect)
            .cgPath
    }
}

/// Renders the exact production sidebar and detail views inside two-column Preferences geometry
/// with native active macOS window chrome (traffic lights, sidebar toggle, and detail toolbar)
/// for deterministic 2× snapshot exports across macOS 15.7–26.x and 0/1/2/3-fan topologies.
struct SnapshotWindowShell: View {
    let viewModel: MacFanCurveViewModel
    let darkMode: Bool
    var forceLegacyStyle: Bool = false
    var initiallyEditingCurveField: CurvePointEditField? = nil

    var body: some View {
        HStack(spacing: 0) {
            sidebarColumn

            VStack(spacing: 0) {
                detailToolbarRow
                detailView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var detailToolbarRow: some View {
        HStack(spacing: 8) {
            Spacer()
            if viewModel.hasFans {
                if viewModel.isEditingCustomPreset {
                    let isDirty = viewModel.hasUnsavedDraftChanges
                    Text(MacFanCurveL10n.string("preset.action.save"))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(isDirty ? Color.accentColor : Color.secondary.opacity(0.55))
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(
                            Capsule()
                                .fill(
                                    isDirty
                                        ? Color.accentColor.opacity(darkMode ? 0.18 : 0.11)
                                        : (darkMode ? Color.white.opacity(0.06) : Color.black.opacity(0.035))
                                )
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(
                                    isDirty
                                        ? Color.accentColor.opacity(0.32)
                                        : Color.primary.opacity(0.07),
                                    lineWidth: 0.5
                                )
                        )
                }

                Image(systemName: "plus")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 28, height: 28)
                    .background(
                        Circle()
                            .fill(darkMode ? Color.white.opacity(0.09) : Color.black.opacity(0.05))
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
            } else {
                Color.clear.frame(width: 28, height: 28)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 4)
    }

    @ViewBuilder
    private var sidebarColumn: some View {
        let sidebarContent = VStack(spacing: 0) {
            HStack(spacing: 8) {
                trafficLight(
                    fill: Color(red: 1.0, green: 95.0 / 255.0, blue: 87.0 / 255.0),
                    stroke: Color(red: 224.0 / 255.0, green: 68.0 / 255.0, blue: 62.0 / 255.0)
                )
                trafficLight(
                    fill: Color(red: 254.0 / 255.0, green: 188.0 / 255.0, blue: 46.0 / 255.0),
                    stroke: Color(red: 222.0 / 255.0, green: 161.0 / 255.0, blue: 35.0 / 255.0)
                )
                trafficLight(
                    fill: Color(red: 40.0 / 255.0, green: 200.0 / 255.0, blue: 64.0 / 255.0),
                    stroke: Color(red: 26.0 / 255.0, green: 171.0 / 255.0, blue: 41.0 / 255.0)
                )
                Spacer()
                Image(systemName: "sidebar.leading")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 24)
            }
            .padding(.leading, forceLegacyStyle ? 18 : 12)
            .padding(.trailing, forceLegacyStyle ? 12 : 10)
            .padding(.top, forceLegacyStyle ? 16 : 8)
            .padding(.bottom, 6)

            PreferencesSidebarView(viewModel: viewModel)
        }
        .frame(width: PreferencesWindowController.defaultSidebarWidth)

        if forceLegacyStyle {
            sidebarContent
                .background(darkMode ? Color.white.opacity(0.055) : Color.black.opacity(0.032))
                .overlay(alignment: .trailing) {
                    Rectangle()
                        .fill(Color.primary.opacity(darkMode ? 0.12 : 0.09))
                        .frame(width: 0.5)
                }
        } else {
            sidebarContent
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(darkMode ? Color.white.opacity(0.06) : Color.black.opacity(0.032))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.primary.opacity(darkMode ? 0.11 : 0.08), lineWidth: 0.5)
                )
                .padding(.leading, 8)
                .padding(.vertical, 8)
        }
    }

    private func trafficLight(fill: Color, stroke: Color) -> some View {
        Circle()
            .fill(fill)
            .overlay(Circle().strokeBorder(stroke, lineWidth: 0.5))
            .frame(width: 12, height: 12)
    }

    @ViewBuilder
    private var detailView: some View {
        switch viewModel.selectedDestination {
        case .general:
            PreferencesGeneralView(viewModel: viewModel)
        case .thermalMonitor:
            ThermalMonitorView(viewModel: viewModel)
        case .preset(let id):
            if viewModel.hasFans, let preset = viewModel.preset(for: id) {
                if preset.isBuiltIn {
                    PresetBuiltInDetailView(viewModel: viewModel, preset: preset)
                } else {
                    PresetCustomDetailView(
                        viewModel: viewModel,
                        preset: preset,
                        initiallyEditingCurveField: initiallyEditingCurveField
                    )
                }
            } else if !viewModel.hasFans {
                ThermalMonitorView(viewModel: viewModel)
            }
        case nil:
            if !viewModel.hasFans {
                ThermalMonitorView(viewModel: viewModel)
            }
        }
    }
}
