// Renders Retroamp's original app icon and writes Resources/AppIcon.icns.
// Usage: swift scripts/make-icon.swift
import AppKit
import Foundation

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let lime = NSColor(srgbRed: 0.62, green: 1.0, blue: 0.24, alpha: 1)

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = CGFloat(px) / 1024
    ctx.scaleBy(x: s, y: s)

    // macOS icon grid: 824pt body centred in 1024 canvas.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bodyPath = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.45).cgColor)
    NSColor(white: 0.18, alpha: 1).setFill(); bodyPath.fill()
    ctx.restoreGState()

    // Brushed gunmetal case.
    NSGradient(colors: [NSColor(white: 0.46, alpha: 1), NSColor(white: 0.24, alpha: 1), NSColor(white: 0.12, alpha: 1)])!
        .draw(in: bodyPath, angle: -90)
    ctx.saveGState(); bodyPath.addClip()
    for i in stride(from: 110, to: 924, by: 6) {
        NSColor(white: 1, alpha: i % 12 == 2 ? 0.035 : 0.015).setFill()
        NSRect(x: 100, y: CGFloat(i), width: 824, height: 2).fill()
    }
    ctx.restoreGState()
    NSColor(white: 1, alpha: 0.28).setStroke()
    let rim = NSBezierPath(roundedRect: body.insetBy(dx: 5, dy: 5), xRadius: 180, yRadius: 180); rim.lineWidth = 6; rim.stroke()

    // Recessed LCD.
    let lcd = CGRect(x: 178, y: 300, width: 668, height: 520)
    let bezel = NSBezierPath(roundedRect: lcd.insetBy(dx: -14, dy: -14), xRadius: 58, yRadius: 58)
    NSGradient(starting: NSColor(white: 0.05, alpha: 1), ending: NSColor(white: 0.55, alpha: 1))!.draw(in: bezel, angle: -90)
    let screen = NSBezierPath(roundedRect: lcd, xRadius: 46, yRadius: 46)
    NSGradient(starting: NSColor(srgbRed: 0.02, green: 0.07, blue: 0.03, alpha: 1),
               ending: NSColor(srgbRed: 0.0, green: 0.02, blue: 0.01, alpha: 1))!.draw(in: screen, angle: -90)

    ctx.saveGState(); screen.addClip()
    // Faint grid.
    NSColor(srgbRed: 0.3, green: 0.8, blue: 0.2, alpha: 0.07).setFill()
    for y in stride(from: lcd.minY + 30, to: lcd.maxY, by: 34) { NSRect(x: lcd.minX, y: y, width: lcd.width, height: 2).fill() }
    // Spectrum bars made of segments, peaking warm at the top.
    let heights = [0.42, 0.68, 0.88, 0.74, 0.55, 0.80, 0.62, 0.40, 0.30]
    let barW: CGFloat = 52, gap: CGFloat = 18
    let total = CGFloat(heights.count) * barW + CGFloat(heights.count - 1) * gap
    let startX = lcd.midX - total / 2
    let base = lcd.minY + 52, maxH: CGFloat = 400, segH: CGFloat = 22, segGap: CGFloat = 8
    for (i, h) in heights.enumerated() {
        let x = startX + CGFloat(i) * (barW + gap)
        let segments = Int((maxH * h) / (segH + segGap))
        for j in 0..<segments {
            let frac = CGFloat(j) / (maxH / (segH + segGap))
            let color = frac > 0.78 ? NSColor(srgbRed: 1, green: 0.55, blue: 0.15, alpha: 1)
                : frac > 0.6 ? NSColor(srgbRed: 0.93, green: 0.95, blue: 0.25, alpha: 1) : lime
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 18, color: color.withAlphaComponent(0.7).cgColor)
            color.setFill()
            NSBezierPath(roundedRect: CGRect(x: x, y: base + CGFloat(j) * (segH + segGap), width: barW, height: segH), xRadius: 4, yRadius: 4).fill()
            ctx.restoreGState()
        }
        // Peak cap.
        lime.withAlphaComponent(0.85).setFill()
        NSRect(x: x, y: base + CGFloat(segments) * (segH + segGap) + 14, width: barW, height: 8).fill()
    }
    // Glass reflection.
    NSGradient(starting: NSColor(white: 1, alpha: 0.13), ending: NSColor(white: 1, alpha: 0))!
        .draw(in: NSBezierPath(rect: CGRect(x: lcd.minX, y: lcd.midY + 60, width: lcd.width, height: lcd.height / 2)), angle: -90)
    ctx.restoreGState()

    // Play button pill on the lower plate.
    let pill = CGRect(x: 412, y: 160, width: 200, height: 96)
    let pillPath = NSBezierPath(roundedRect: pill, xRadius: 48, yRadius: 48)
    NSGradient(starting: NSColor(white: 0.55, alpha: 1), ending: NSColor(white: 0.16, alpha: 1))!.draw(in: pillPath, angle: -90)
    NSColor(white: 0, alpha: 0.6).setStroke(); pillPath.lineWidth = 4; pillPath.stroke()
    let tri = NSBezierPath()
    tri.move(to: CGPoint(x: 490, y: 180)); tri.line(to: CGPoint(x: 490, y: 236)); tri.line(to: CGPoint(x: 542, y: 208)); tri.close()
    ctx.saveGState(); ctx.setShadow(offset: .zero, blur: 14, color: lime.cgColor); lime.setFill(); tri.fill(); ctx.restoreGState()
    // Small speaker grilles either side.
    NSColor(white: 0, alpha: 0.5).setFill()
    for side in [CGFloat(208), 660] { for k in 0..<4 { NSBezierPath(roundedRect: CGRect(x: side + CGFloat(k) * 40, y: 196, width: 18, height: 24), xRadius: 6, yRadius: 6).fill() } }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("Retroamp-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try render(size).write(to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    try render(size * 2).write(to: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let output = root.appendingPathComponent("Resources/AppIcon.icns")
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try task.run(); task.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
guard task.terminationStatus == 0 else { fatalError("iconutil failed") }
print("Wrote \(output.path)")
