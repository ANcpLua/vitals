// Zeichnet das Symbol von Notruf.app: ein weißes Blaulicht auf Rot. Aufruf: swift icon.swift ORDNER.iconset
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let side = CGFloat(points * scale)
        let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(side), pixelsHigh: Int(side), bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: picture)
        let ground = NSRect(x: 0, y: 0, width: side, height: side).insetBy(dx: side * 0.09, dy: side * 0.09)
        NSColor(srgbRed: 0.78, green: 0.07, blue: 0.09, alpha: 1).setFill()
        NSBezierPath(roundedRect: ground, xRadius: side * 0.18, yRadius: side * 0.18).fill()
        let look = NSImage.SymbolConfiguration(pointSize: side * 0.5, weight: .semibold).applying(.init(paletteColors: [.white]))
        let light = NSImage(systemSymbolName: "light.beacon.max.fill", accessibilityDescription: nil)!.withSymbolConfiguration(look)!
        light.draw(in: NSRect(x: (side - light.size.width) / 2, y: (side - light.size.height) / 2, width: light.size.width, height: light.size.height))
        let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
        try picture.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
    }
}
