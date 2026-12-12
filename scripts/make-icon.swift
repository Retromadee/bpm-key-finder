// Renders the app icon: a violet rounded square with a white note over an amber waveform.
import Cocoa
let out = CommandLine.arguments[1]
let set = out + "/AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: set, withIntermediateDirectories: true)
func symbol(_ name: String, _ size: CGFloat, _ color: NSColor, weight: NSFont.Weight = .bold) -> NSImage? {
    NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: weight).applying(.init(paletteColors: [color])))
}
func png(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px), inset = s * 0.1, r = NSRect(x: inset, y: inset, width: s - 2*inset, height: s - 2*inset)
    let path = NSBezierPath(roundedRect: r, xRadius: r.width * 0.225, yRadius: r.width * 0.225)
    NSGradient(starting: NSColor(red: 0.47, green: 0.36, blue: 0.95, alpha: 1),
               ending: NSColor(red: 0.22, green: 0.14, blue: 0.55, alpha: 1))!.draw(in: path, angle: -90)
    if let wave = symbol("waveform", s * 0.42, NSColor(red: 1, green: 0.66, blue: 0.2, alpha: 0.95), weight: .semibold) {
        let w = wave.size
        wave.draw(in: NSRect(x: (s - w.width) / 2, y: s * 0.2, width: w.width, height: w.height))
    }
    if let note = symbol("music.note", s * 0.36, .white) {
        let n = note.size
        note.draw(in: NSRect(x: (s - n.width) / 2, y: s * 0.44, width: n.width, height: n.height))
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
for base in [16, 32, 128, 256, 512] {
    try! png(base).write(to: URL(fileURLWithPath: "\(set)/icon_\(base)x\(base).png"))
    try! png(base * 2).write(to: URL(fileURLWithPath: "\(set)/icon_\(base)x\(base)@2x.png"))
}
