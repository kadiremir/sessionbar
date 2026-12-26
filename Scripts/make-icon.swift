// Draws the app icon (indigo rounded square with a white eight-ray spark) as PNGs for an
// .iconset. Usage: swift Scripts/make-icon.swift <output.iconset>
//           then: iconutil -c icns <output.iconset> -o Resources/AppIcon.icns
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
    NSColor(srgbRed: 0.345, green: 0.337, blue: 0.839, alpha: 1).setFill()  // #5856D6, as in the panel
    NSBezierPath(roundedRect: shape, xRadius: side * 0.225, yRadius: side * 0.225).fill()
    // The same spark as the menu bar glyph (see PanelView.swift), scaled from its 18 pt grid.
    let unit = side * 0.62 / 14
    let rays = NSBezierPath()
    rays.lineWidth = 1.9 * unit
    rays.lineCapStyle = .round
    for k in 0..<8 {
        let a = CGFloat(k) * .pi / 4
        let outer: CGFloat = (k % 2 == 0 ? 7 : 5.4) * unit
        rays.move(to: NSPoint(x: s / 2 + cos(a) * 1.9 * unit, y: s / 2 + sin(a) * 1.9 * unit))
        rays.line(to: NSPoint(x: s / 2 + cos(a) * outer, y: s / 2 + sin(a) * outer))
    }
    NSColor.white.setStroke()
    rays.stroke()
    NSGraphicsContext.current = nil
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try render(base).write(to: out.appendingPathComponent("icon_\(base)x\(base).png"))
    try render(base * 2).write(to: out.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
