import AppKit
import CoreGraphics
import Foundation
import ImageIO

/// Builds an Apple HIG continuous squircle path (3 cubic Bézier segments per corner)
/// with G2 curvature continuity at all joins and exact 8-fold symmetry across all 4 corners.
func appleContinuousSquirclePath(in rect: CGRect, cornerRadius: CGFloat) -> CGPath {
    let minSide = min(rect.width, rect.height)
    guard cornerRadius > 0, minSide > 0 else { return CGPath(rect: rect, transform: nil) }

    // Continuous-corner ratios relative to nominal corner radius `r`.
    // Matches Apple's macOS squircle (<0.6px deviation at 1024px) with exact G1/G2 joins.
    let d: CGFloat = 1.52866495
    let a: CGFloat = 1.06273638, b: CGFloat = 0.83731042, c: CGFloat = 0.63149399
    let e: CGFloat = 0.07491140, f: CGFloat = 0.16906001, g: CGFloat = 0.37282401
    let r = min(cornerRadius, minSide / (2.0 * d))
    let path = CGMutablePath()

    // Counter-clockwise in Y-up CoreGraphics coords: (vertex, inDir, outDir)
    let corners: [(CGPoint, CGPoint, CGPoint)] = [
        (CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: 0, y: -1), CGPoint(x: -1, y: 0)),
        (CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: 1, y: 0),  CGPoint(x: 0, y: -1)),
        (CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: 0, y: 1),  CGPoint(x: 1, y: 0)),
        (CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: -1, y: 0), CGPoint(x: 0, y: 1))
    ]

    for (index, (vertex, inDir, outDir)) in corners.enumerated() {
        func pt(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
            CGPoint(
                x: vertex.x + outDir.x * (u * r) + inDir.x * (v * r),
                y: vertex.y + outDir.y * (u * r) + inDir.y * (v * r)
            )
        }
        let start = pt(0, d)
        if index == 0 { path.move(to: start) } else { path.addLine(to: start) }
        path.addCurve(to: pt(e, c), control1: pt(0, a), control2: pt(0, b))
        path.addCurve(to: pt(c, e), control1: pt(f, g), control2: pt(g, f))
        path.addCurve(to: pt(d, 0), control1: pt(b, 0), control2: pt(a, 0))
    }

    path.closeSubpath()
    return path
}

func loadSourceImage(at url: URL) -> CGImage {
    guard
        let src = CGImageSourceCreateWithURL(url as CFURL, nil),
        let img = CGImageSourceCreateImageAtIndex(src, 0, nil)
    else {
        fputs("Error: Unable to load source image at \(url.path)\n", stderr)
        exit(1)
    }
    return img
}

func renderIcon(source: CGImage, size: Int) -> CGImage {
    let s = CGFloat(size)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fputs("Error: Failed to create CGContext for size \(size)\n", stderr)
        exit(1)
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    ctx.clear(CGRect(x: 0, y: 0, width: s, height: s))

    // macOS HIG icon grid: 824 / 1024 = 0.8046875 inset card on transparent canvas
    let inset = s * 0.09765625
    let cardRect = CGRect(x: inset, y: inset, width: s - inset * 2.0, height: s - inset * 2.0)
    let cornerRadius = cardRect.width * 0.2237
    let squirclePath = appleContinuousSquirclePath(in: cardRect, cornerRadius: cornerRadius)

    // Subtle macOS ambient outer drop shadow behind squircle silhouette
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.016),
        blur: s * 0.032,
        color: CGColor(colorSpace: cs, components: [0, 0, 0, 0.34])!
    )
    ctx.addPath(squirclePath)
    ctx.setFillColor(CGColor(colorSpace: cs, components: [0.06, 0.07, 0.09, 1.0])!)
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to continuous squircle and draw aspect-filled artwork
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.clip()

    let imgW = CGFloat(source.width), imgH = CGFloat(source.height)
    let fillScale = max(cardRect.width / imgW, cardRect.height / imgH)
    let drawW = imgW * fillScale, drawH = imgH * fillScale
    let drawRect = CGRect(
        x: cardRect.midX - drawW * 0.5,
        y: cardRect.midY - drawH * 0.5,
        width: drawW,
        height: drawH
    )
    ctx.draw(source, in: drawRect)

    // Subtle macOS 26 glass inner-edge specular bevel (top-to-bottom linear gradient)
    let bevelWidth = max(1.0, s * 0.004)
    let bevelInset = bevelWidth * 0.5
    let bevelPath = appleContinuousSquirclePath(
        in: cardRect.insetBy(dx: bevelInset, dy: bevelInset),
        cornerRadius: max(0, cornerRadius - bevelInset)
    )
    ctx.saveGState()
    ctx.addPath(bevelPath)
    ctx.setLineWidth(bevelWidth)
    ctx.setLineJoin(.round)
    ctx.replacePathWithStrokedPath()
    ctx.clip()

    let bevelColors = [
        CGColor(colorSpace: cs, components: [1, 1, 1, 0.26])!,
        CGColor(colorSpace: cs, components: [1, 1, 1, 0.08])!,
        CGColor(colorSpace: cs, components: [1, 1, 1, 0.03])!
    ] as CFArray
    let bevelGrad = CGGradient(colorsSpace: cs, colors: bevelColors, locations: [0.0, 0.5, 1.0])!
    ctx.drawLinearGradient(
        bevelGrad,
        start: CGPoint(x: cardRect.midX, y: cardRect.maxY),
        end: CGPoint(x: cardRect.midX, y: cardRect.minY),
        options: []
    )
    ctx.restoreGState()
    ctx.restoreGState()

    guard let output = ctx.makeImage() else {
        fputs("Error: Failed to finalize CGImage for size \(size)\n", stderr)
        exit(1)
    }
    return output
}

func encodePNG(_ image: CGImage, size: Int) -> Data {
    let rep = NSBitmapImageRep(cgImage: image)
    rep.size = NSSize(width: size, height: size)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        fputs("Error: NSBitmapImageRep PNG encoding failed for size \(size)\n", stderr)
        exit(1)
    }
    return data
}

func printUsageAndExit() -> Never {
    fputs("Usage: swift scripts/generate-icon.swift <output_iconset_dir> [source_image_path] [--export-png <path> <size>]...\n", stderr)
    exit(1)
}

let defaultSourceURL = URL(fileURLWithPath: #filePath)
    .standardizedFileURL
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("Resources/AppIconSource.jpg")

var positional: [String] = []
var sourceOverride: String?
var pngExports: [(url: URL, size: Int)] = []

let args = Array(CommandLine.arguments.dropFirst())
var idx = 0
while idx < args.count {
    switch args[idx] {
    case "--export-png":
        guard idx + 2 < args.count, let px = Int(args[idx + 2]), px > 0 else { printUsageAndExit() }
        pngExports.append((URL(fileURLWithPath: args[idx + 1]), px))
        idx += 3
    case "--source":
        guard idx + 1 < args.count else { printUsageAndExit() }
        sourceOverride = args[idx + 1]
        idx += 2
    case let opt where opt.hasPrefix("-"):
        fputs("Error: Unknown option '\(opt)'\n", stderr)
        printUsageAndExit()
    default:
        positional.append(args[idx])
        idx += 1
    }
}

guard positional.count <= 2 else { printUsageAndExit() }
let iconsetDir = positional.first.map { URL(fileURLWithPath: $0) }
let sourceURL = sourceOverride.map { URL(fileURLWithPath: $0) }
    ?? (positional.count == 2 ? URL(fileURLWithPath: positional[1]) : defaultSourceURL)
guard iconsetDir != nil || !pngExports.isEmpty else { printUsageAndExit() }

let sourceImage = loadSourceImage(at: sourceURL)
var pngCache: [Int: Data] = [:]
func cachedPNG(size: Int) -> Data {
    if let cached = pngCache[size] { return cached }
    let data = encodePNG(renderIcon(source: sourceImage, size: size), size: size)
    pngCache[size] = data
    return data
}

let iconsetSpecs: [(String, Int)] = [
    ("icon_16x16.png", 16),       ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),       ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),    ("icon_512x512@2x.png", 1024)
]

if let outDir = iconsetDir {
    try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    for (filename, px) in iconsetSpecs {
        try cachedPNG(size: px).write(to: outDir.appendingPathComponent(filename))
    }
    print("Generated iconset in \(outDir.path)")
}

for export in pngExports {
    try FileManager.default.createDirectory(at: export.url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try cachedPNG(size: export.size).write(to: export.url)
    print("Exported \(export.size)x\(export.size) PNG to \(export.url.path)")
}
