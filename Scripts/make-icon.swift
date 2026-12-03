// Draws the app icon (orange rounded square with a white ✳) as PNGs for an .iconset.
// Usage: swift Scripts/make-icon.swift <output.iconset>   (then: iconutil -c icns <output.iconset>)
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    // macOS icon grid: the shape fills ~80% of the canvas, corner radius ~22% of the shape.
    let side = s * 0.805
    let shape = NSRect(x: (s - side) / 2, y: (s - side) / 2, width: side, height: side)
    NSColor(srgbRed: 0.851, green: 0.467, blue: 0.341, alpha: 1).setFill()  // #D97757
    NSBezierPath(roundedRect: shape, xRadius: side * 0.225, yRadius: side * 0.225).fill()
    let glyph = NSAttributedString(string: "✳", attributes: [
        .font: NSFont.systemFont(ofSize: side * 0.62, weight: .bold),
        .foregroundColor: NSColor.white,
    ])
    let g = glyph.size()
    glyph.draw(at: NSPoint(x: (s - g.width) / 2, y: (s - g.height) / 2))
    NSGraphicsContext.current = nil
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try render(base).write(to: out.appendingPathComponent("icon_\(base)x\(base).png"))
    try render(base * 2).write(to: out.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
