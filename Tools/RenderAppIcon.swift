import AppKit

@main
struct RenderAppIcon {
    @MainActor static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let battery = BatteryAppearance.charging.icon(percentage: 80)
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let pixels = points * scale
                let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                              isPlanar: false, colorSpaceName: .deviceRGB,
                                              bytesPerRow: 0, bitsPerPixel: 0)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
                let side = CGFloat(pixels)
                let tile = NSRect(x: side * 0.08, y: side * 0.08, width: side * 0.84, height: side * 0.84)
                NSColor.black.setFill()
                NSBezierPath(roundedRect: tile, xRadius: side * 0.185, yRadius: side * 0.185).fill()
                // Let the glyph occupy a little more space on the smallest Finder icons.
                let width = side * (pixels <= 32 ? 0.56 : 0.46)
                let height = width * battery.size.height / battery.size.width
                battery.draw(in: NSRect(x: (side - width) / 2, y: (side - height) / 2,
                                        width: width, height: height),
                             from: .zero, operation: .sourceOver, fraction: 1)
                NSGraphicsContext.restoreGraphicsState()

                let suffix = scale == 2 ? "@2x" : ""
                let file = directory.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
                try bitmap.representation(using: .png, properties: [:])!.write(to: file)
            }
        }
    }
}
