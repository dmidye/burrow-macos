// Draws Resources/AppIcon.icns: a white folder with a hare on a warm rounded square.
// Run: swift scripts/make-icon.swift  (from the repo root)
import AppKit

let orange = NSColor(srgbRed: 0.87, green: 0.42, blue: 0.16, alpha: 1)
let amber = NSColor(srgbRed: 0.98, green: 0.73, blue: 0.31, alpha: 1)

func drawSymbol(_ name: String, color: NSColor, pointSize: CGFloat, center: NSPoint) {
    let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
    guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
    else { fatalError("missing symbol \(name)") }
    let tinted = NSImage(size: symbol.size, flipped: false) { rect in
        symbol.draw(in: rect)
        color.set()
        rect.fill(using: .sourceAtop)
        return true
    }
    tinted.draw(in: NSRect(x: center.x - symbol.size.width / 2, y: center.y - symbol.size.height / 2,
                           width: symbol.size.width, height: symbol.size.height))
}

func render(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(pixels)
    let tile = NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
    let shape = NSBezierPath(roundedRect: tile, xRadius: tile.width * 0.225, yRadius: tile.width * 0.225)
    NSGradient(starting: amber, ending: orange)!.draw(in: shape, angle: -90)
    drawSymbol("folder.fill", color: .white, pointSize: s * 0.40, center: NSPoint(x: s / 2, y: s * 0.5))
    drawSymbol("hare.fill", color: orange, pointSize: s * 0.15, center: NSPoint(x: s / 2, y: s * 0.46))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Burrow.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try! render(size).write(to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    try! render(size * 2).write(to: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
try! render(1024).write(to: URL(fileURLWithPath: "Resources/AppIcon-1024.png"))
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"]
try! task.run()
task.waitUntilExit()
print(task.terminationStatus == 0 ? "wrote Resources/AppIcon.icns" : "iconutil failed")
