import AppKit

func sizeBytes(_ count: Int) -> Data {
    var bigEndian = UInt32(count).bigEndian
    return withUnsafeBytes(of: &bigEndian) { Data($0) }
}

let destination = URL(fileURLWithPath: CommandLine.arguments[1])
let representations = [(16, "icp4"), (32, "icp5"), (64, "ic12"), (128, "ic07"), (256, "ic08"), (512, "ic09"), (1024, "ic10")]
var chunks = Data()
for (pixels, type) in representations {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                            bytesPerRow: 0, space: colorSpace,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let factor = CGFloat(pixels) / 1024
    context.scaleBy(x: factor, y: factor)
    let background = CGPath(roundedRect: CGRect(x: 104, y: 104, width: 816, height: 816),
                            cornerWidth: 188, cornerHeight: 188, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -19), blur: 45,
                      color: NSColor.black.withAlphaComponent(0.27).cgColor)
    context.addPath(background)
    context.setFillColor(NSColor(red: 0.18, green: 0.25, blue: 0.68, alpha: 1).cgColor)
    context.fillPath()
    context.restoreGState()
    context.addPath(background)
    context.clip()
    let gradient = CGGradient(colorsSpace: colorSpace, colors: [
        NSColor(red: 0.45, green: 0.61, blue: 0.99, alpha: 1).cgColor,
        NSColor(red: 0.19, green: 0.24, blue: 0.76, alpha: 1).cgColor
    ] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(gradient, start: CGPoint(x: 150, y: 940), end: CGPoint(x: 850, y: 80), options: [])
    context.setStrokeColor(NSColor.white.withAlphaComponent(0.41).cgColor)
    context.setLineWidth(28)
    context.addPath(CGPath(roundedRect: CGRect(x: 306, y: 274, width: 412, height: 412),
                           cornerWidth: 88, cornerHeight: 88, transform: nil))
    context.strokePath()
    context.setStrokeColor(NSColor.white.cgColor)
    context.setLineWidth(53)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.move(to: CGPoint(x: 512, y: 773))
    context.addLine(to: CGPoint(x: 512, y: 432))
    context.move(to: CGPoint(x: 412, y: 524))
    context.addLine(to: CGPoint(x: 512, y: 424))
    context.addLine(to: CGPoint(x: 612, y: 524))
    context.strokePath()
    let image = NSBitmapImageRep(cgImage: context.makeImage()!)
    let png = image.representation(using: .png, properties: [:])!
    chunks.append(contentsOf: type.utf8)
    chunks.append(sizeBytes(png.count + 8))
    chunks.append(png)
}
var icon = Data("icns".utf8)
icon.append(sizeBytes(chunks.count + 8))
icon.append(chunks)
try icon.write(to: destination, options: .atomic)
