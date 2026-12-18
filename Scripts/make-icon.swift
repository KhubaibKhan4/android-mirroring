// Draws the app icon and writes an .iconset folder. Usage: swift make-icon.swift <out.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func draw(size: CGFloat) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let inset = size * 0.1
    let rect = NSRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
    let path = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
    NSGradient(colors: [NSColor(red: 0.24, green: 0.86, blue: 0.52, alpha: 1),
                        NSColor(red: 0.04, green: 0.45, blue: 0.30, alpha: 1)])!.draw(in: path, angle: -60)

    // A phone, drawn by hand: white body, green screen, a "mirror" glint across it.
    let phoneH = rect.height * 0.62, phoneW = phoneH * 0.52
    let phone = NSRect(x: (size - phoneW) / 2, y: (size - phoneH) / 2, width: phoneW, height: phoneH)
    NSColor(white: 0, alpha: 0.18).setFill()
    NSBezierPath(roundedRect: phone.offsetBy(dx: 0, dy: -size * 0.012), xRadius: phoneW * 0.2, yRadius: phoneW * 0.2).fill()
    NSColor.white.setFill()
    NSBezierPath(roundedRect: phone, xRadius: phoneW * 0.2, yRadius: phoneW * 0.2).fill()
    let bezel = phoneW * 0.09
    let screen = phone.insetBy(dx: bezel, dy: bezel)
    let screenPath = NSBezierPath(roundedRect: screen, xRadius: phoneW * 0.12, yRadius: phoneW * 0.12)
    NSGradient(colors: [NSColor(red: 0.10, green: 0.62, blue: 0.40, alpha: 1),
                        NSColor(red: 0.03, green: 0.30, blue: 0.20, alpha: 1)])!.draw(in: screenPath, angle: -90)
    NSGraphicsContext.saveGraphicsState()
    screenPath.addClip()
    let glint = NSBezierPath()
    glint.move(to: NSPoint(x: screen.minX, y: screen.midY - screen.height * 0.05))
    glint.line(to: NSPoint(x: screen.maxX, y: screen.maxY - screen.height * 0.2))
    glint.line(to: NSPoint(x: screen.maxX, y: screen.maxY))
    glint.line(to: NSPoint(x: screen.minX, y: screen.maxY))
    glint.close()
    NSColor(white: 1, alpha: 0.16).setFill()
    glint.fill()
    NSGraphicsContext.restoreGraphicsState()
    // Front camera.
    let dot = phoneW * 0.07
    NSColor(white: 0.05, alpha: 0.9).setFill()
    NSBezierPath(ovalIn: NSRect(x: phone.midX - dot / 2, y: screen.maxY - dot * 2.1, width: dot, height: dot)).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try! draw(size: CGFloat(base * scale)).write(to: out.appendingPathComponent(name))
    }
}
