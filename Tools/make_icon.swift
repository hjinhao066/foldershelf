// Draws AppIcon.icns: a folder drawer dropping out of the menu bar.
// Usage: swift Tools/make_icon.swift AppIcon.icns
import AppKit

func rgb(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: a)
}
func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    c.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    func shadow(_ y: CGFloat, _ blur: CGFloat, _ a: CGFloat) {
        c.setShadow(offset: CGSize(width: 0, height: y * CGFloat(px) / 1024), blur: blur * CGFloat(px) / 1024, color: rgb(0, a).cgColor)
    }
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    c.saveGState(); shadow(-12, 24, 0.35); rgb(0x1B2A6B).setFill(); tile.fill(); c.restoreGState()
    c.saveGState()
    tile.addClip()
    NSGradient(colors: [rgb(0x0E1330), rgb(0x1C2F86), rgb(0x3F6BFF)], atLocations: [0, 0.45, 1], colorSpace: .sRGB)!
        .draw(in: tile.bounds, angle: -90)
    // Menu bar
    rgb(0xFFFFFF, 0.16).setFill(); NSRect(x: 100, y: 812, width: 824, height: 112).fill()
    rgb(0xFFFFFF, 0.75).setFill()
    for x in [690, 756, 822] as [CGFloat] { NSBezierPath(ovalIn: NSRect(x: x - 14, y: 850, width: 34, height: 34)).fill() }
    // Drawer: glass sheet hanging from the bar
    let sheet = NSBezierPath()
    let l: CGFloat = 226, r: CGFloat = 798, top: CGFloat = 812, bottom: CGFloat = 236, k: CGFloat = 92
    sheet.move(to: NSPoint(x: l, y: top)); sheet.line(to: NSPoint(x: l, y: bottom + k))
    sheet.appendArc(from: NSPoint(x: l, y: bottom), to: NSPoint(x: l + k, y: bottom), radius: k)
    sheet.line(to: NSPoint(x: r - k, y: bottom))
    sheet.appendArc(from: NSPoint(x: r, y: bottom), to: NSPoint(x: r, y: bottom + k), radius: k)
    sheet.line(to: NSPoint(x: r, y: top)); sheet.close()
    c.saveGState(); shadow(-22, 50, 0.45); rgb(0xC9D8FF).setFill(); sheet.fill(); c.restoreGState()
    NSGradient(starting: rgb(0xFFFFFF), ending: rgb(0xCFDCFF))!.draw(in: sheet, angle: -90)
    // Folder on it
    let back = NSBezierPath(roundedRect: NSRect(x: 342, y: 372, width: 340, height: 296), xRadius: 44, yRadius: 44)
    back.append(NSBezierPath(roundedRect: NSRect(x: 342, y: 600, width: 168, height: 108), xRadius: 40, yRadius: 40))
    rgb(0x2A55E8).setFill(); back.fill()
    let front = NSBezierPath(roundedRect: NSRect(x: 342, y: 372, width: 340, height: 240), xRadius: 44, yRadius: 44)
    c.saveGState(); shadow(10, 18, 0.25); rgb(0x4C7DFF).setFill(); front.fill(); c.restoreGState()
    NSGradient(starting: rgb(0x6C97FF), ending: rgb(0x3A68F5))!.draw(in: front, angle: -90)
    c.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
let out = URL(fileURLWithPath: CommandLine.arguments[1])
let set = FileManager.default.temporaryDirectory.appendingPathComponent("FolderTop-\(ProcessInfo.processInfo.processIdentifier).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for s in [16, 32, 128, 256, 512] {
    try draw(s).write(to: set.appendingPathComponent("icon_\(s)x\(s).png"))
    try draw(s * 2).write(to: set.appendingPathComponent("icon_\(s)x\(s)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", out.path]
try p.run(); p.waitUntilExit()
exit(p.terminationStatus)
