// Dessine l'icône de l'app : swift scripts/icon.swift <fichier.png>
import AppKit

let side = 1024
let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0, 0.3))
context.addPath(tile); context.setFillColor(color(0x1B7CF2)); context.fillPath()
context.restoreGState()
context.saveGState()
context.addPath(tile); context.clip()
let gradient = CGGradient(colorsSpace: nil, colors: [color(0x5AB8FF), color(0x0A5FE0)] as CFArray, locations: [0, 1])!
context.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
context.restoreGState()
// Anneau de stockage : une piste, une part occupée, une part à récupérer.
let center = CGPoint(x: 512, y: 512)
context.setLineWidth(92); context.setLineCap(.round)
func arc(_ from: CGFloat, _ to: CGFloat, _ stroke: CGColor) {
    context.addArc(center: center, radius: 232, startAngle: from * .pi / 180, endAngle: to * .pi / 180, clockwise: true)
    context.setStrokeColor(stroke); context.strokePath()
}
arc(90, -270, color(0xFFFFFF, 0.25))
arc(90, -120, color(0xFFFFFF))
context.setFillColor(color(0xFFFFFF))
// Étincelle centrale : « propre ».
let spark = CGMutablePath()
let (r, k): (CGFloat, CGFloat) = (112, 20)
spark.move(to: CGPoint(x: 512, y: 512 + r))
for (dx, dy) in [(1.0, 0.0), (0.0, -1.0), (-1.0, 0.0), (0.0, 1.0)] as [(CGFloat, CGFloat)] {
    let previous = spark.currentPoint
    let control = CGPoint(x: 512 + (dx + (previous.x - 512) / r) * k, y: 512 + (dy + (previous.y - 512) / r) * k)
    spark.addQuadCurve(to: CGPoint(x: 512 + dx * r, y: 512 + dy * r), control: control)
}
context.addPath(spark); context.fillPath()
let image = NSBitmapImageRep(cgImage: context.makeImage()!)
try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
