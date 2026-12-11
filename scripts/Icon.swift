// Original Qingyu artwork. Run scripts/make-icon.sh to refresh the app icon.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

private let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

private func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: rgb, components: [red, green, blue, alpha])!
}

private func gradient(_ ctx: CGContext, _ colors: [CGColor], _ start: CGPoint, _ end: CGPoint) {
    let fill = CGGradient(colorsSpace: rgb, colors: colors as CFArray, locations: nil)!
    ctx.drawLinearGradient(fill, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

private func ribbon(_ ctx: CGContext, _ path: CGPath, _ colors: [CGColor], _ y1: CGFloat, _ y2: CGFloat) {
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    gradient(ctx, colors, CGPoint(x: 490, y: y1), CGPoint(x: 565, y: y2))
    ctx.restoreGState()
}

private func draw(size: Int) throws -> Data {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                        bytesPerRow: 0, space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    let tile = CGPath(roundedRect: CGRect(x: 93, y: 98, width: 838, height: 838),
                      cornerWidth: 191, cornerHeight: 191, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -7), blur: 14, color: color(0.02, 0.08, 0.19, 0.33))
    ctx.addPath(tile)
    ctx.setFillColor(color(0.05, 0.25, 0.48))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.addPath(tile)
    ctx.clip()
    gradient(ctx, [color(0.10, 0.78, 0.78), color(0.02, 0.44, 0.65), color(0.05, 0.20, 0.44)],
             CGPoint(x: 180, y: 940), CGPoint(x: 800, y: 110))

    // Broad, translucent strata in the water stay legible at small icon sizes.
    let current = CGMutablePath()
    current.move(to: CGPoint(x: 0, y: 325))
    current.addCurve(to: CGPoint(x: 1024, y: 486), control1: CGPoint(x: 340, y: 495), control2: CGPoint(x: 703, y: 188))
    current.addLine(to: CGPoint(x: 1024, y: 0))
    current.addLine(to: .zero)
    current.closeSubpath()
    ribbon(ctx, current, [color(0.28, 0.85, 0.85, 0.29), color(0.15, 0.53, 0.91, 0.05)], 452, 150)

    let island = CGMutablePath()
    island.move(to: CGPoint(x: 219, y: 475))
    island.addCurve(to: CGPoint(x: 457, y: 584), control1: CGPoint(x: 281, y: 495), control2: CGPoint(x: 377, y: 503))
    island.addCurve(to: CGPoint(x: 576, y: 684), control1: CGPoint(x: 511, y: 640), control2: CGPoint(x: 543, y: 684))
    island.addCurve(to: CGPoint(x: 731, y: 535), control1: CGPoint(x: 631, y: 684), control2: CGPoint(x: 648, y: 570))
    island.addCurve(to: CGPoint(x: 805, y: 503), control1: CGPoint(x: 756, y: 523), control2: CGPoint(x: 784, y: 514))
    island.addQuadCurve(to: CGPoint(x: 784, y: 480), control: CGPoint(x: 833, y: 489))
    island.addCurve(to: CGPoint(x: 514, y: 461), control1: CGPoint(x: 690, y: 453), control2: CGPoint(x: 610, y: 469))
    island.addCurve(to: CGPoint(x: 265, y: 443), control1: CGPoint(x: 428, y: 453), control2: CGPoint(x: 336, y: 435))
    island.addQuadCurve(to: CGPoint(x: 219, y: 475), control: CGPoint(x: 194, y: 447))
    island.closeSubpath()
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -9), blur: 13, color: color(0.01, 0.24, 0.42, 0.35))
    ctx.setFillColor(color(0.63, 0.91, 0.90))
    ctx.addPath(island)
    ctx.fillPath()
    ctx.restoreGState()
    ribbon(ctx, island, [color(0.99, 1, 0.96), color(0.76, 0.99, 0.90), color(0.42, 0.85, 0.88)], 679, 438)

    let reflection = CGMutablePath()
    reflection.move(to: CGPoint(x: 302, y: 384))
    reflection.addCurve(to: CGPoint(x: 720, y: 413), control1: CGPoint(x: 437, y: 387), control2: CGPoint(x: 586, y: 428))
    reflection.addQuadCurve(to: CGPoint(x: 711, y: 399), control: CGPoint(x: 742, y: 408))
    reflection.addCurve(to: CGPoint(x: 321, y: 360), control1: CGPoint(x: 543, y: 389), control2: CGPoint(x: 469, y: 345))
    reflection.addQuadCurve(to: CGPoint(x: 302, y: 384), control: CGPoint(x: 261, y: 366))
    reflection.closeSubpath()
    ribbon(ctx, reflection, [color(0.77, 1, 0.98, 0.92), color(0.54, 0.93, 0.95, 0.68)], 412, 354)

    ctx.addPath(tile)
    ctx.setLineWidth(7)
    ctx.setStrokeColor(color(0.88, 1, 1, 0.28))
    ctx.strokePath()
    let bytes = NSMutableData()
    guard let image = ctx.makeImage(),
          let output = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil) else {
        throw CocoaError(.fileWriteUnknown)
    }
    CGImageDestinationAddImage(output, image, nil)
    if !CGImageDestinationFinalize(output) { throw CocoaError(.fileWriteUnknown) }
    return bytes as Data
}

private func chunk(_ tag: String, payload: Data) -> Data {
    var result = Data(tag.utf8)
    var length = UInt32(8 + payload.count).bigEndian
    withUnsafeBytes(of: &length) { result.append(contentsOf: $0) }
    result.append(payload)
    return result
}

// Each ICNS representation stores a PNG with its native size and scale tag.
let formats = [("icp4", 16), ("ic11", 32), ("icp5", 32), ("ic12", 64),
               ("ic07", 128), ("ic13", 256), ("ic08", 256), ("ic14", 512),
               ("ic09", 512), ("ic10", 1024)]
var representations = Data()
for (tag, pixels) in formats {
    representations.append(chunk(tag, payload: try draw(size: pixels)))
}
try chunk("icns", payload: representations).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
