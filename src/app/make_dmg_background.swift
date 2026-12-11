// Draws the DMG window background (660x440 points) at 1x and 2x (rotation-app requirement 10.2).
// Text stays in the top 400 points: Finder may show its path bar (a global Finder setting) over the bottom.
// Usage: swift make_dmg_background.swift <out 1x.png> <out 2x.png>
// Layout must match dmg_settings.py: app icon centre (165, 185), Applications centre (495, 185), from the top-left.
import AppKit

let width = 660.0, height = 440.0

func render(scale: Double, to path: String) {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: width, height: height)  // draw in points; the rep holds scale x pixels
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    defer { NSGraphicsContext.restoreGraphicsState() }

    // AppKit draws from the bottom-left; y(top) converts a top-left y.
    func y(_ top: Double) -> Double { height - top }

    // 1. soft background
    NSGradient(starting: NSColor(calibratedRed: 1.0, green: 0.985, blue: 0.965, alpha: 1),
               ending: NSColor(calibratedRed: 0.95, green: 0.955, blue: 0.97, alpha: 1))!
        .draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: -90)

    // 2. centred text helper
    func text(_ s: String, top: Double, size: Double, weight: NSFont.Weight, color: NSColor) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight),
                                                    .foregroundColor: color, .paragraphStyle: style]
        let h = size * 1.5
        (s as NSString).draw(in: NSRect(x: 0, y: y(top) - h, width: width, height: h), withAttributes: attrs)
    }
    text("AWS 액세스 키 교체", top: 26, size: 22, weight: .semibold, color: NSColor(white: 0.15, alpha: 1))

    // 3. arrow from the app to Applications (between the two icons)
    let orange = NSColor(calibratedRed: 0.95, green: 0.52, blue: 0.12, alpha: 1)
    let line = NSBezierPath()
    line.move(to: NSPoint(x: 252, y: y(185)))
    line.line(to: NSPoint(x: 398, y: y(185)))
    line.lineWidth = 5
    line.lineCapStyle = .round
    orange.setStroke()
    line.stroke()
    let head = NSBezierPath()
    head.move(to: NSPoint(x: 410, y: y(185)))
    head.line(to: NSPoint(x: 392, y: y(185) + 13))
    head.line(to: NSPoint(x: 392, y: y(185) - 13))
    head.close()
    orange.setFill()
    head.fill()

    // 4. instructions (icon labels sit around y 265, so the text starts below them)
    text("앱을 Applications 폴더로 끌어다 놓으세요", top: 296, size: 15, weight: .medium, color: NSColor(white: 0.25, alpha: 1))
    text("처음 열 때 막히면   시스템 설정  >  개인정보 보호 및 보안  >  [그래도 열기]", top: 336, size: 12,
         weight: .regular, color: NSColor(white: 0.45, alpha: 1))
    text("Apple silicon Mac, macOS 14 이상 · Xcode Command Line Tools와 AWS CLI v2 필요", top: 360, size: 11,
         weight: .regular, color: NSColor(white: 0.55, alpha: 1))

    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

render(scale: 1, to: CommandLine.arguments[1])
render(scale: 2, to: CommandLine.arguments[2])
