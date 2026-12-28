// Turns Resources/AppIcon.png into a macOS icon set with the standard shape and margins.
// Usage: swift scripts/make-icon.swift <artwork.png> <folder.iconset>
import AppKit

let arguments = CommandLine.arguments
guard arguments.count == 3, let art = NSImage(contentsOfFile: arguments[1]) else { fatalError("Usage: make-icon.swift <artwork.png> <folder.iconset>") }
let folder = URL(filePath: arguments[2])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func draw(_ pixels: Int) -> Data {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: image)!
    context.imageInterpolation = .high
    NSGraphicsContext.current = context
    // Apple's grid: an 824-point shape on a 1024-point canvas.
    let unit = CGFloat(pixels) / 1024
    let shape = CGRect(x: 100 * unit, y: 100 * unit, width: 824 * unit, height: 824 * unit)
    let outline = NSBezierPath(roundedRect: shape, xRadius: 186 * unit, yRadius: 186 * unit)
    if pixels >= 128 {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = .black.withAlphaComponent(0.35)
        shadow.shadowBlurRadius = 24 * unit
        shadow.shadowOffset = CGSize(width: 0, height: -12 * unit)
        shadow.set()
        NSColor.black.setFill()
        outline.fill()
        NSGraphicsContext.restoreGraphicsState()
    }
    outline.addClip()
    // Move in a little at small sizes, so the hand stays readable.
    let crop: CGFloat = pixels <= 32 ? 0.94 : 1.0
    let side = art.size.width * crop, middle = CGPoint(x: art.size.width / 2, y: art.size.height / 2)
    art.draw(in: shape, from: CGRect(x: middle.x - side / 2, y: middle.y - side / 2, width: side, height: side), operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    return image.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: folder.appending(path: "icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: folder.appending(path: "icon_\(size)x\(size)@2x.png"))
}
