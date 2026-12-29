import AppKit

let svg = URL(fileURLWithPath: "assets/graze.svg")
let image = NSImage(contentsOf: svg)!
let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for dim in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = dim * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px,
            pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 1 ? "" : "@2x"
        let path = dir.appendingPathComponent("icon_\(dim)x\(dim)\(suffix).png")
        try bitmap.representation(using: .png, properties: [:])!.write(to: path)
    }
}
