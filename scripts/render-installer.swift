// Run from the project root: swift scripts/render-installer.swift <temporary output directory>
// Copy the resulting Background.tiff into Resources/Installer after inspecting the preview.
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let canvas = NSSize(width: 564, height: 324)

func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func text(_ value: String, _ point: NSPoint, size: CGFloat, weight: NSFont.Weight, ink: NSColor) {
    (value as NSString).draw(at: point, withAttributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: ink
    ])
}

func drawBackground() {
    let bounds = NSRect(origin: .zero, size: canvas)
    NSGradient(starting: color(0xFAF8F4), ending: color(0xDDE9EB))!.draw(in: bounds, angle: 14)

    // A continuous stack of translucent tape edges crosses the canvas.
    // The shallow section behind the native file names works in either Finder appearance.
    for i in 0..<20 {
        let t = CGFloat(i) / 19
        let path = NSBezierPath()
        path.move(to: NSPoint(x: -4, y: 158 + 73 * t))
        path.curve(to: NSPoint(x: 304, y: 168 + t * 48),
                   controlPoint1: NSPoint(x: 88, y: 130 + 85 * t),
                   controlPoint2: NSPoint(x: 207, y: 161 + 54 * t))
        path.curve(to: NSPoint(x: 568, y: 105 + t * 112),
                   controlPoint1: NSPoint(x: 411, y: 179 + t * 47),
                   controlPoint2: NSPoint(x: 478, y: 138 + t * 91))
        path.line(to: NSPoint(x: 568, y: 328))
        path.line(to: NSPoint(x: -4, y: 328))
        path.close()
        color(0x5D777D, 0.055).setFill()
        path.fill()
    }
    // Feather the tape into blue-black ink at the bottom; the file labels sit near the midpoint.
    let labelGround = color(0x647980)
    let ink = NSGradient(colors: [color(0x576C74, 0), labelGround, labelGround, color(0x193A4A, 0.87)],
                         atLocations: [0, 0.38, 0.60, 1], colorSpace: .sRGB)!
    ink.draw(from: NSPoint(x: 0, y: 174), to: NSPoint(x: 0, y: 324), options: [.drawsAfterEndingLocation])

    text("Sift 설치", NSPoint(x: 36, y: 23), size: 34, weight: .semibold, ink: color(0x203943))
    text("Sift를 오른쪽 응용 프로그램 폴더로 드래그하세요.", NSPoint(x: 38, y: 77),
         size: 14, weight: .regular, ink: color(0x435A63))

    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 259, y: 186))
    arrow.line(to: NSPoint(x: 304, y: 186))
    arrow.move(to: NSPoint(x: 295, y: 177))
    arrow.line(to: NSPoint(x: 304, y: 186))
    arrow.line(to: NSPoint(x: 295, y: 195))
    arrow.lineWidth = 2
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    color(0x324F5D).setStroke()
    arrow.stroke()
}

// Render a design proof with real system artwork. Finder supplies live icons and localized labels on the DMG.
func drawProofIcons() {
    let items = [(151.0, "Resources/Brand/Sift.icns", "Sift"),
                 (413.0, "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/ApplicationsFolderIcon.icns", "응용 프로그램")]
    for (x, file, label) in items {
        NSImage(contentsOfFile: file)!.draw(in: NSRect(x: x - 48, y: 138, width: 96, height: 96),
                                            from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.white]
        let size = (label as NSString).size(withAttributes: attributes)
        (label as NSString).draw(at: NSPoint(x: x - size.width / 2, y: 237), withAttributes: attributes)
    }
}

func render(scale: Int, proof: Bool) -> NSBitmapImageRep {
    let width = Int(canvas.width) * scale, height = Int(canvas.height) * scale
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    drawBackground()
    if proof { drawProofIcons() }
    NSGraphicsContext.restoreGraphicsState()
    let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
    bitmap.size = canvas
    return bitmap
}

let artwork = [render(scale: 1, proof: false), render(scale: 2, proof: false)]
let tiff = NSBitmapImageRep.tiffRepresentationOfImageReps(in: artwork, using: .lzw, factor: 1)!
try tiff.write(to: output.appendingPathComponent("Background.tiff"))
let proof = render(scale: 2, proof: true).representation(using: .png, properties: [:])!
try proof.write(to: output.appendingPathComponent("preview.png"))
