#!/usr/bin/env swift
import AppKit
import Foundation

// Deterministically generates BSync's pure-black & pure-white retro crescent handset AppIcon.icns
// and optionally writes a 1024x1024 preview PNG + prints the matching Android 108x108 VectorDrawable pathData.
// Usage: swift generate_icon.swift <output-icns-path> [optional-preview-png-path]

let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("Usage: generate_icon.swift <output.icns> [preview.png]\n", stderr)
    exit(1)
}

let outputIcnsURL = URL(fileURLWithPath: args[1])
let previewPngURL = args.count >= 3 ? URL(fileURLWithPath: args[2]) : nil

func svgPoint(_ u: CGFloat, _ v: CGFloat, scaleHandset: CGFloat = 1.24) -> CGPoint {
    // Rotate (u, v) by +45 degrees in SVG space (+Y down), centered at (54, 54).
    let su = u * scaleHandset
    let sv = v * scaleHandset
    let c: CGFloat = 0.7071067811865476
    let svgX = 54.0 + (su * c - sv * c)
    let svgY = 54.0 + (su * c + sv * c)
    return CGPoint(x: svgX, y: svgY)
}

func makeHandsetPath(in rect: CGRect) -> CGPath {
    let scale = min(rect.width, rect.height) / 108.0
    let originX = rect.minX
    let originY = rect.minY

    func pt(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
        let s = svgPoint(u, v)
        return CGPoint(
            x: originX + s.x * scale,
            y: originY + (108.0 - s.y) * scale
        )
    }

    let path = CGMutablePath()
    path.move(to: pt(-24.5, -2.5))
    path.addCurve(to: pt(-13.0, -10.5), control1: pt(-24.0, -8.5), control2: pt(-19.5, -11.0))
    path.addCurve(to: pt(-11.5, -1.5), control1: pt(-10.0, -10.2), control2: pt(-9.5, -4.5))
    path.addCurve(to: pt(11.5, -1.5), control1: pt(-7.0, 4.2), control2: pt(7.0, 4.2))
    path.addCurve(to: pt(13.0, -10.5), control1: pt(9.5, -4.5), control2: pt(10.0, -10.2))
    path.addCurve(to: pt(24.5, -2.5), control1: pt(19.5, -11.0), control2: pt(24.0, -8.5))
    path.addCurve(to: pt(19.5, 9.5), control1: pt(25.2, 3.5), control2: pt(23.5, 7.5))
    path.addCurve(to: pt(-19.5, 9.5), control1: pt(10.5, 14.5), control2: pt(-10.5, 14.5))
    path.addCurve(to: pt(-24.5, -2.5), control1: pt(-23.5, 7.5), control2: pt(-25.2, 3.5))
    path.closeSubpath()
    return path
}

func renderIconPNG(pixelSize: Int) -> Data? {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        return nil
    }

    let size = CGFloat(pixelSize)
    let fullRect = CGRect(x: 0, y: 0, width: size, height: size)
    ctx.clear(fullRect)

    // macOS squircle-proportioned rounded-square inset (~80.5% canvas, 22.37% corner radius)
    let inset = size * 0.0975
    let iconRect = fullRect.insetBy(dx: inset, dy: inset)
    let cornerRadius = iconRect.width * 0.2237
    let bgPath = CGPath(
        roundedRect: iconRect,
        cornerWidth: cornerRadius,
        cornerHeight: cornerRadius,
        transform: nil
    )

    // Pure OLED black (#000000) background
    ctx.addPath(bgPath)
    ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
    ctx.fillPath()

    // Subtle dark border (#2C2C2E) so the pure-black tile separates on dark desktops
    ctx.addPath(bgPath)
    ctx.setStrokeColor(CGColor(red: 0.173, green: 0.173, blue: 0.180, alpha: 1))
    ctx.setLineWidth(max(1.0, size * 0.004))
    ctx.strokePath()

    // Pure white (#FFFFFF) retro crescent handset
    ctx.addPath(makeHandsetPath(in: iconRect))
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fillPath()

    guard let cgImage = ctx.makeImage() else { return nil }
    let rep = NSBitmapImageRep(cgImage: cgImage)
    rep.size = NSSize(width: pixelSize, height: pixelSize)
    return rep.representation(using: .png, properties: [:])
}

func appendUInt32BE(_ value: UInt32, to data: inout Data) {
    var be = value.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

func buildICNS(chunks: [(fourCC: String, png: Data)]) -> Data {
    var body = Data()
    for (fourCC, png) in chunks {
        precondition(fourCC.utf8.count == 4)
        body.append(contentsOf: fourCC.utf8)
        appendUInt32BE(UInt32(8 + png.count), to: &body)
        body.append(png)
    }

    var icns = Data()
    icns.append(contentsOf: "icns".utf8)
    appendUInt32BE(UInt32(8 + body.count), to: &icns)
    icns.append(body)
    return icns
}

let icnsChunksSpec: [(fourCC: String, pixels: Int)] = [
    ("icp4", 16),
    ("icp5", 32),
    ("icp6", 64),
    ("ic07", 128),
    ("ic08", 256),
    ("ic09", 512),
    ("ic10", 1024),
    ("ic11", 32),   // 16x16@2x
    ("ic12", 64),   // 32x32@2x
    ("ic13", 256),  // 128x128@2x
    ("ic14", 512)   // 256x256@2x
]

var renderedBySize: [Int: Data] = [:]
for size in Set(icnsChunksSpec.map(\.pixels)) {
    guard let png = renderIconPNG(pixelSize: size) else {
        fputs("Failed to render \(size)px PNG\n", stderr)
        exit(1)
    }
    renderedBySize[size] = png
}

if let previewPngURL, let png1024 = renderedBySize[1024] {
    try FileManager.default.createDirectory(
        at: previewPngURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try png1024.write(to: previewPngURL)
}

let chunks = icnsChunksSpec.map { ($0.fourCC, renderedBySize[$0.pixels]!) }
let icnsData = buildICNS(chunks: chunks)

try FileManager.default.createDirectory(
    at: outputIcnsURL.deletingLastPathComponent(),
    withIntermediateDirectories: true
)
try icnsData.write(to: outputIcnsURL)

// Print Android 108x108 VectorDrawable pathData (scaled slightly to 0.96 inside safe zone)
func fmt(_ p: CGPoint) -> String {
    String(format: "%.2f,%.2f", p.x, p.y)
}
let s: CGFloat = 0.96
let m = svgPoint(-24.5, -2.5, scaleHandset: s)
let segs: [(CGPoint, CGPoint, CGPoint)] = [
    (svgPoint(-24.0, -8.5, scaleHandset: s), svgPoint(-19.5, -11.0, scaleHandset: s), svgPoint(-13.0, -10.5, scaleHandset: s)),
    (svgPoint(-10.0, -10.2, scaleHandset: s), svgPoint(-9.5, -4.5, scaleHandset: s), svgPoint(-11.5, -1.5, scaleHandset: s)),
    (svgPoint(-7.0, 4.2, scaleHandset: s), svgPoint(7.0, 4.2, scaleHandset: s), svgPoint(11.5, -1.5, scaleHandset: s)),
    (svgPoint(9.5, -4.5, scaleHandset: s), svgPoint(10.0, -10.2, scaleHandset: s), svgPoint(13.0, -10.5, scaleHandset: s)),
    (svgPoint(19.5, -11.0, scaleHandset: s), svgPoint(24.0, -8.5, scaleHandset: s), svgPoint(24.5, -2.5, scaleHandset: s)),
    (svgPoint(25.2, 3.5, scaleHandset: s), svgPoint(23.5, 7.5, scaleHandset: s), svgPoint(19.5, 9.5, scaleHandset: s)),
    (svgPoint(10.5, 14.5, scaleHandset: s), svgPoint(-10.5, 14.5, scaleHandset: s), svgPoint(-19.5, 9.5, scaleHandset: s)),
    (svgPoint(-23.5, 7.5, scaleHandset: s), svgPoint(-25.2, 3.5, scaleHandset: s), svgPoint(-24.5, -2.5, scaleHandset: s))
]
let pathData = "M\(fmt(m)) " + segs.map { "C\(fmt($0.0)) \(fmt($0.1)) \(fmt($0.2))" }.joined(separator: " ") + " Z"

print("Generated \(outputIcnsURL.path) (\(icnsData.count) bytes)")
print("ANDROID_PATH_DATA=\(pathData)")
