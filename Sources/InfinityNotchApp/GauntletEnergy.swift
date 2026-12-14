import AppKit
import SceneKit
import InfinityCore

/// The six socket channels join around Mind, then continue along the fluted cuff.
/// All coordinates are on the dorsal side of the articulated model.
final class GauntletEnergy {
    let node = SCNNode()
    private struct Channel {
        let material: SCNMaterial
        let start, end: Float
    }
    private var channels: [Channel] = []

    init(sockets: [String: Point3]) {
        func trace(_ stone: Stone, _ points: [Point3], _ start: Float, _ end: Float, _ width: Float) {
            let material = SCNMaterial()
            material.lightingModel = .constant
            material.diffuse.contents = Self.textures[stone]
            material.diffuse.wrapS = .clamp
            material.diffuse.wrapT = .clamp
            material.blendMode = .alpha
            material.writesToDepthBuffer = false
            material.isDoubleSided = true
            let mesh = Self.ribbon(points, halfWidth: width)
            mesh.materials = [material]
            let strip = SCNNode(geometry: mesh)
            strip.renderingOrder = 3
            strip.castsShadow = false
            node.addChildNode(strip)
            channels.append(Channel(material: material, start: start, end: end))
        }
        for (i, stone) in [Stone.soul,.reality,.space,.power,.time].enumerated() {
            guard let socket = sockets[stone.rawValue] else { continue }
            let sign: Float = socket.x < 0 ? -1 : 1
            let from = socket + Point3(0, -0.04, 0.10)
            let joint = stone == .time ? Point3(1.04,0.28,0.49) :
                Point3(socket.x*0.96, socket.y-0.32, 0.65)
            let line = [from, joint, Point3(socket.x*0.74,0.43,0.69),
                        Point3(socket.x*0.58,0.19,0.74), Point3(sign*0.24,0.02,0.80),
                        Point3(sign*0.21,-0.16,0.82)]
            trace(stone,line,0.015*Float(i),0.53+0.012*Float(i),0.100)
        }
        // Two halves of the golden central setting energize the wrist together.
        for sign: Float in [-1,1] {
            trace(.mind,[Point3(sign*0.20,0.07,0.84),Point3(sign*0.34,-0.13,0.83),
                         Point3(sign*0.25,-0.41,0.82),Point3(0,-0.58,0.74)],0.30,0.65,0.073)
        }
        for (i, stone) in [Stone.space,.mind,.power].enumerated() {
            let sign = Float(i-1)
            let line = [Point3(sign*0.19,-0.39,0.80),Point3(sign*0.39,-0.65,0.69),
                        Point3(sign*0.54,-0.90,0.64),Point3(sign*0.37,-1.23,0.66),
                        Point3(sign*0.22,-1.50,0.53),Point3(sign*0.48,-1.78,0.52),
                        Point3(sign*0.57,-1.98,0.49),Point3(sign*0.42,-2.25,0.60),
                        Point3(sign*0.64,-2.50,0.62),Point3(sign*0.78,-2.82,0.68),
                        Point3(sign*0.33,-3.08,0.67)]
            trace(stone,line,0.40+Float(i)*0.025,0.98,0.122)
        }
    }

    func show(_ progress: Double?) {
        node.isHidden = progress == nil
        guard let progress else { return }
        for channel in channels {
            let phase = (Float(progress)-channel.start)/(channel.end-channel.start)
            let head = -0.23 + 2.03*phase
            channel.material.diffuse.contentsTransform = SCNMatrix4MakeTranslation(CGFloat(0.76-head),0,0)
        }
    }

    /// A narrow hot filament inside a softer colored tail. Translating this texture
    /// moves light across fixed armor geometry without rebuilding it on each frame.
    private static let textures: [Stone: CGImage] = {
        var result: [Stone: CGImage] = [:]
        let w = 128, h = 32
        for stone in Stone.allCases {
            let color = NSColor(stone.tint).usingColorSpace(.sRGB)!
            let rgb = [color.redComponent, color.greenComponent, color.blueComponent].map(Double.init)
            var pixels = [UInt8](repeating: 0, count: w*h*4)
            for y in 0..<h {
                let v = abs(Double(y)*2/Double(h-1)-1)
                for x in 1..<(w-1) {
                    let u = Double(x)/Double(w-1)
                    let beam = u < 0.76 ? pow(u/0.76,1.5) : pow(max(0,(1-u)/0.24),3)
                    let thread = exp(-v*v*64)
                    let a = beam*(0.58*exp(-v*v*4.8)+0.42*thread)
                    let hot = 0.61*thread*beam*beam
                    let j = (y*w+x)*4
                    for c in 0..<3 {
                        pixels[j+c] = UInt8(255*a*(rgb[c]*(1-hot)+hot))
                    }
                    pixels[j+3] = UInt8(255*a)
                }
            }
            let provider = CGDataProvider(data: Data(pixels) as CFData)!
            result[stone] = CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:w*4,
                                    space:CGColorSpace(name:CGColorSpace.sRGB)!,
                                    bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),
                                    provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent)
        }
        return result
    }()

    private static func ribbon(_ path: [Point3], halfWidth: Float) -> SCNGeometry {
        var points = [Point3]()
        for i in 0..<(path.count-1) {
            let a = path[max(0,i-1)], b = path[i], c = path[i+1], d = path[min(path.count-1,i+2)]
            let tangentA = (c-a) * Float(0.5)
            let tangentB = (d-b) * Float(0.5)
            for j in 0..<8 {
                let t = Float(j)/8, t2 = t*t, t3 = t*t*t
                let start = b * (2*t3-3*t2+1)
                let end = c * (3*t2-2*t3)
                let curve = tangentA * (t3-2*t2+t) + tangentB * (t3-t2)
                points.append(start + end + curve)
            }
        }
        points.append(path.last!)
        var distance = [Float](repeating: 0,count: points.count)
        for i in 1..<points.count { distance[i] = distance[i-1]+simd_distance(points[i],points[i-1]) }
        var verts: [SCNVector3] = [], uv: [CGPoint] = [], faces: [Int32] = []
        for i in points.indices {
            let tangent = points[min(points.count-1,i+1)]-points[max(0,i-1)]
            let normal = simd_normalize(Point3(-tangent.y,tangent.x,0))*halfWidth
            let u = CGFloat(distance[i]/distance.last!)
            for (v, point) in [points[i]-normal, points[i]+normal].enumerated() {
                verts.append(SCNVector3(point)); uv.append(CGPoint(x:u,y:CGFloat(v)))
            }
            if i>0 {
                let k = Int32(i*2)
                faces += [k-2,k-1,k,k,k-1,k+1]
            }
        }
        return SCNGeometry(sources:[SCNGeometrySource(vertices:verts),SCNGeometrySource(textureCoordinates:uv)],
                           elements:[SCNGeometryElement(indices:faces,primitiveType:.triangles)])
    }
}
