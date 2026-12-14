import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let directory = root.appendingPathComponent("build/app-icon")
let iconset = directory.appendingPathComponent("InfinityNotch.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
let input = root.appendingPathComponent("Sources/GauntletArt/receive-set.png")
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
context.interpolationQuality = .high
func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r/255, green: g/255, blue: b/255, alpha: a)
}
func gradient(_ colors: [CGColor], _ stops:[CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: srgb, colors: colors as CFArray, locations: stops)!
}
func fill(_ path: CGPath, _ paint: CGColor) {
    context.addPath(path); context.setFillColor(paint); context.fillPath()
}
func linear(_ colors: [CGColor], _ stops: [CGFloat], _ start: CGPoint, _ end: CGPoint) {
    context.drawLinearGradient(gradient(colors,stops), start: start, end: end, options: [.drawsBeforeStartLocation,.drawsAfterEndLocation])
}
func glow(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ colors: [CGColor], _ stops:[CGFloat]) {
    context.saveGState(); context.translateBy(x: x, y: y); context.scaleBy(x: rx, y: ry)
    context.drawRadialGradient(gradient(colors,stops), startCenter:.zero, startRadius: 0, endCenter:.zero, endRadius: 1, options: [])
    context.restoreGState()
}
func tile(_ inset: CGFloat) -> CGPath {
    let r=CGRect(x:inset,y:inset,width:1024-2*inset,height:1024-2*inset)
    let radius=round(r.width*0.227), p=CGMutablePath()
    let centers=[(r.maxX-radius,r.maxY-radius),(r.minX+radius,r.maxY-radius),
                 (r.minX+radius,r.minY+radius),(r.maxX-radius,r.minY+radius)]
    for (corner,center) in centers.enumerated() {
        for i in 0...48 {
            let angle=Double(corner)*Double.pi/2+Double(i)*Double.pi/96
            func curve(_ v: Double) -> CGFloat { (v < 0 ? -1 : 1)*pow(abs(v),0.81) }
            let point=CGPoint(x:center.0+radius*curve(cos(angle)), y:center.1+radius*curve(sin(angle)))
            if corner==0 && i==0 {p.move(to:point)} else {p.addLine(to:point)}
        }
    }
    p.closeSubpath();return p
}
let edge=tile(76), face=tile(84)
context.saveGState()
context.setShadow(offset: CGSize(width:0,height:-10),blur:15,color:color(10,10,16,0.38))
fill(edge,color(16,18,24));context.restoreGState()
context.saveGState();context.addPath(edge);context.clip()
linear([color(127,131,144),color(51,56,69),color(14,17,23),color(66,60,62),color(26,26,33)],
       [0,0.18,0.52,0.84,1],CGPoint(x:346,y:954),CGPoint(x:683,y:65))
context.restoreGState()
context.saveGState();context.addPath(face);context.clip()
linear([color(50,57,71),color(26,31,41),color(13,17,25),color(23,25,35)],
       [0,.init(0.32),.init(0.72),1],CGPoint(x:120,y:910),CGPoint(x:892,y:100))
glow(528,472,383,436,[color(107,76,68,.init(0.56)),color(87,57,61,0.20),color(66,50,65,0)],[0,0.55,1])
glow(794,865,340,271,[color(78,83,126,0.54),color(70,68,99,0.17),color(42,43,65,0)],[0,0.5,1])
glow(255,179,463,196,[color(75,65,85,0.38),color(35,37,56,0)],[0,1])
// The camera cutout is a recess in the top edge of the tile.
let notch=CGMutablePath()
notch.move(to:CGPoint(x:392,y:954));notch.addLine(to:CGPoint(x:392,y:938))
notch.addQuadCurve(to:CGPoint(x:403,y:927),control:CGPoint(x:401,y:938))
notch.addQuadCurve(to:CGPoint(x:424,y:907),control:CGPoint(x:407,y:907))
notch.addLine(to:CGPoint(x:600,y:907))
notch.addQuadCurve(to:CGPoint(x:621,y:927),control:CGPoint(x:618,y:907))
notch.addQuadCurve(to:CGPoint(x:632,y:938),control:CGPoint(x:624,y:938))
notch.addLine(to:CGPoint(x:632,y:954));notch.closeSubpath()
context.saveGState();context.setShadow(offset:CGSize(width:0,height:-2),blur:2,color:color(161,161,180,0.36))
fill(notch,color(11,13,19));context.restoreGState()
// Preserve the entire baked camera frame, including all five fingertips.
let source = CGImageSourceCreateWithURL(input as CFURL, nil)!
let glove = CGImageSourceCreateImageAtIndex(source, 0, nil)!
context.setShadow(offset: CGSize(width: 4, height: -11), blur: 16, color: color(0,0,0,0.60))
context.draw(glove, in: CGRect(x: 91, y: 113, width: 804, height: 804))
context.restoreGState()
let artwork = context.makeImage()!

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let file = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(file, image, nil)
    guard CGImageDestinationFinalize(file) else { throw CocoaError(.fileWriteUnknown) }
}
try writePNG(artwork, to: directory.appendingPathComponent("InfinityNotch.png"))
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let side = size * scale
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.interpolationQuality = .high
        ctx.draw(artwork, in: CGRect(x: 0, y: 0, width: side, height: side))
        let suffix = scale == 1 ? "" : "@2x"
        try writePNG(ctx.makeImage()!, to: iconset.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
let pack = Process()
pack.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
pack.arguments = ["-c", "icns", iconset.path, "-o", root.appendingPathComponent("Sources/GauntletArt/InfinityNotch.icns").path]
try pack.run()
pack.waitUntilExit()
exit(pack.terminationStatus)
