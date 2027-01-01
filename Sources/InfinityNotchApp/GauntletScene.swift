import AppKit
import SceneKit
import simd
import InfinityCore

typealias Point3 = SIMD3<Float>

private struct RigMaterial: Decodable {
    let name: String
    let color: Point3
    let metal, roughness: CGFloat
}

private struct MeshPart: Decodable {
    struct Element: Decodable { let material, offset, count: Int }
    let offset, count: Int
    let elements: [Element]
}

private struct RigPose: Decodable {
    let joints: [String: [Point3]]
    let anchors: [String: Point3]
    let tip: Point3
}

private struct RigFile: Decodable {
    let parts: [String: MeshPart]
    let poses: [String: RigPose]
    let lengths: [String: Float]
    let pads: [String: [Point3]]?
    let materials: [RigMaterial]
}

private struct GauntletMesh {
    let geometries: [String: SCNGeometry]
    let poses: [String: RigPose]
    let rotations: [String: [String: simd_quatf]]
    let lengths: [String: Float]
    let pads: [String: [Point3]]
    let studio: URL

    static let shared: Self? = load()

    private static func load() -> Self? {
        guard MTLCreateSystemDefaultDevice() != nil,
              let root = Bundle.main.resourceURL?.appendingPathComponent("GauntletArt"),
              let index = try? Data(contentsOf: root.appendingPathComponent("rig.json")),
              let rig = try? JSONDecoder().decode(RigFile.self, from: index),
              let bytes = try? Data(contentsOf: root.appendingPathComponent("rig.bin"), options: .mappedIfSafe)
        else { return nil }
        let studio = root.appendingPathComponent("studio.hdr")
        let jointNames = (0..<15).map { String(format: "joint%02d", $0) }
        let required = Set(["armor", "thumbSetting"] + jointNames + Stone.allCases.map { "gem-" + $0.rawValue })
        guard FileManager.default.fileExists(atPath: studio.path), Set(rig.parts.keys) == required,
              jointNames.allSatisfy({ (rig.lengths[$0] ?? 0) > 0 }),
              ["rest","receive","hold","release"].allSatisfy({ name in
                  guard let pose = rig.poses[name] else { return false }
                  return Stone.allCases.allSatisfy { pose.anchors[$0.rawValue] != nil }
                      && jointNames.allSatisfy { [2,3].contains(pose.joints[$0]?.count ?? 0) }
              }) else { return nil }
        // Preserve nail orientation through flexion and thumb opposition. Early
        // rigs contain a direction only; their meshes retain the shortest-arc rotation.
        func basis(_ joint: [Point3]) -> simd_quatf {
            simd_quatf(simd_float3x3(columns: (joint[2],joint[1],simd_cross(joint[2],joint[1]))))
        }
        let neutral = rig.poses["rest"]!.joints
        let rotations = rig.poses.filter { ["rest","receive","hold","release"].contains($0.key) }.mapValues { pose in
            Dictionary(uniqueKeysWithValues: jointNames.map { name in
                let rest = neutral[name]!, joint = pose.joints[name]!
                let q = rest.count == 3 && joint.count == 3 ? basis(joint) * basis(rest).inverse :
                    simd_quatf(from: rest[1], to: joint[1])
                return (name, q.normalized)
            })
        }
        let materials = rig.materials.map { m -> SCNMaterial in
            let material = SCNMaterial()
            material.name = m.name
            let rgb = m.color
            func srgb(_ v: Float) -> CGFloat {
                CGFloat(v <= 0.0031308 ? v*12.92 : 1.055*pow(v,1/2.4)-0.055)
            }
            let linear = NSColor(srgbRed: srgb(rgb.x), green: srgb(rgb.y), blue: srgb(rgb.z), alpha: 1)
            material.lightingModel = .physicallyBased
            material.diffuse.contents = linear
            material.metalness.contents = m.metal
            material.roughness.contents = m.roughness
            material.isDoubleSided = true
            if m.metal > 0.7 {
                material.normal.contents = root.appendingPathComponent("brushed-normal.png")
                material.normal.intensity = 0.14
                material.roughness.contents = root.appendingPathComponent("brushed-rough.png")
                material.roughness.intensity = m.roughness/0.38
                for channel in [material.roughness,material.normal] {
                    channel.wrapS = .repeat
                    channel.wrapT = .repeat
                    channel.mipFilter = .linear
                }
            }
            if Stone.allCases.contains(where: { m.name.hasPrefix($0.rawValue) }) {
                material.metalness.contents = 0.23
                material.roughness.contents = 0.12
                material.emission.contents = linear
                material.emission.intensity = 0.055
                material.clearCoat.contents = 0.73
                material.clearCoatRoughness.contents = 0.09
            }
            return material
        }
        var geometries: [String: SCNGeometry] = [:]
        for (name, part) in rig.parts {
            guard part.offset >= 0, part.count > 0, part.count <= (bytes.count-part.offset)/32 else { return nil }
            let vertexData = bytes.subdata(in: part.offset..<(part.offset+part.count*32))
            func source(_ semantic: SCNGeometrySource.Semantic, offset: Int) -> SCNGeometrySource {
                SCNGeometrySource(data: vertexData, semantic: semantic, vectorCount: part.count,
                                  usesFloatComponents: true, componentsPerVector: semantic == .texcoord ? 2 : 3, bytesPerComponent: 4,
                                  dataOffset: offset, dataStride: 32)
            }
            var elements: [SCNGeometryElement] = []
            var slots: [SCNMaterial] = []
            for e in part.elements {
                guard materials.indices.contains(e.material), e.offset >= 0, e.count > 0, e.count % 3 == 0,
                      e.count <= (bytes.count-e.offset)/4 else { return nil }
                let indices = bytes.subdata(in: e.offset..<(e.offset+e.count*4))
                elements.append(SCNGeometryElement(data: indices, primitiveType: .triangles, primitiveCount: e.count/3, bytesPerIndex: 4))
                slots.append(materials[e.material])
            }
            let geo = SCNGeometry(sources: [source(.vertex, offset: 0), source(.normal, offset: 12),source(.texcoord, offset: 24)], elements: elements)
            geo.materials = slots
            geometries[name] = geo
        }
        return Self(geometries: geometries, poses: rig.poses, rotations: rotations, lengths: rig.lengths,
                    pads: rig.pads ?? [:], studio: studio)
    }
}

struct HandSample {
    let frame: SnapFrame?
    let participants: [Stone]
    let states: [Stone: StoneState]
    var yaw: Float = 0
    var pitch: Float = 0
    var reduced = false
    var emerges = false
    var time: TimeInterval = 0
    var showsConduction = true
}

/// Meshes and materials are immutable and shared. A window owns its joint transforms and lights.
final class GauntletScene {
    static var available: Bool { GauntletMesh.shared != nil }
    let scene = SCNScene()
    let camera = SCNNode()
    private let hand = SCNNode()
    private let armor = SCNNode()
    private static let fingers = (0..<5).map { finger in
        (0..<3).map { String(format: "joint%02d", finger * 3 + $0) }
    }
    private static let closingDelays: [Float] = [0, 0.035, 0.06, 0.10, 0.16]
    private static let wrist = Point3(0, -1.4, 0)
    private static let restWrist: Point3 = {
        let node = SCNNode()
        node.simdEulerAngles = openWristAngles
        return node.simdOrientation.act(wrist)
    }()
    // Face the dorsal plate toward the viewer until the fingers start to close.
    private static let openWristAngles = Point3(0.06, -0.12, -0.07)
    private static let contactWristAngles = Point3(0.27, -1.00, -0.13)
    private static let releasedWristAngles = contactWristAngles + Point3(-0.12,0.12,-0.10)
    private let flare = SCNNode()
    private let reflectedLight = SCNNode()
    private var energy: GauntletEnergy?
    private var sparks: [SCNNode] = []
    private var dust: [Stone: [SCNNode]] = [:]

    // 한 창에서 스톤당 최대 12개만 만든 뒤 같은 노드를 재사용한다.
    private func scatter(_ effect: StoneDissolve, at anchor: Point3, stone: Stone) {
        if dust[stone] == nil {
            dust[stone] = (0..<StoneDissolve.count).map { i in
                let shape = SCNSphere(radius: 1)
                shape.segmentCount = 6
                let material = SCNMaterial()
                material.lightingModel = .constant
                material.diffuse.contents = i % 4 == 0 ? NSColor.white : NSColor(stone.tint)
                material.writesToDepthBuffer = false
                shape.firstMaterial = material
                let node = SCNNode(geometry: shape)
                node.castsShadow = false
                node.renderingOrder = 5
                hand.addChildNode(node)
                return node
            }
        }
        for (node, grain) in zip(dust[stone] ?? [], effect.grains) {
            node.isHidden = false
            node.simdPosition = anchor + Point3(Float(grain.x), Float(grain.y), 0.24 + Float(effect.progress)*0.44)
            node.simdScale = Point3(repeating: Float(grain.size))
            node.opacity = CGFloat(grain.alpha)
        }
    }
    private var nodes: [String: SCNNode] = [:]
    private let mesh: GauntletMesh

    init?() {
        guard let mesh = GauntletMesh.shared else { return nil }
        self.mesh = mesh
        scene.rootNode.addChildNode(hand)
        hand.addChildNode(armor)
        scene.background.contents = NSColor.clear
        scene.lightingEnvironment.contents = mesh.studio
        scene.lightingEnvironment.intensity = 0.84
        for (name, geometry) in mesh.geometries {
            let node = SCNNode(geometry: geometry)
            if name.hasPrefix("gem-"), let shell = geometry.copy() as? SCNGeometry {
                // The pavilion and an offset cut core are visible through the polished outer facets.
                shell.materials = geometry.materials.compactMap { original in
                    guard let glass = original.copy() as? SCNMaterial else { return nil }
                    glass.transparency = 0.53
                    glass.transparencyMode = .dualLayer
                    glass.writesToDepthBuffer = false
                    glass.clearCoat.contents = 1.0
                    glass.clearCoatRoughness.contents = 0.065
                    return glass
                }
                node.geometry = shell
                node.renderingOrder = 4
                let core = SCNNode(geometry: geometry)
                core.simdScale = Point3(0.82,0.80,0.74)
                core.simdEulerAngles.z = 0.24
                node.addChildNode(core)
            }
            node.name = name
            (name.hasPrefix("gem-") ? hand : armor).addChildNode(node)
            nodes[name] = node
        }
        camera.camera = SCNCamera()
        camera.camera?.wantsHDR = true
        camera.camera?.wantsExposureAdaptation = false
        camera.camera?.exposureOffset = -0.04
        camera.camera?.whitePoint = 1.65
        camera.camera?.fieldOfView = 34
        camera.camera?.projectionDirection = .vertical
        camera.camera?.zNear = 0.1
        camera.camera?.zFar = 60
        camera.simdPosition = Point3(0, 0, 13)
        scene.rootNode.addChildNode(camera)
        light(.directional, at: Point3(-4,6,8), color: NSColor(red: 1,green: 0.92,blue: 0.77,alpha: 1),
              intensity: 640, shadows: true)
        light(.directional, at: Point3(4,2,-1), color: NSColor(red: 0.65,green: 0.80,blue: 1,alpha: 1), intensity: 460)
        light(.omni, at: Point3(-3,-3,3), color: NSColor(red: 1,green: 0.57,blue: 0.26,alpha: 1), intensity: 45)
        let bounce = SCNLight()
        bounce.type = .omni
        bounce.intensity = 0
        bounce.attenuationStartDistance = 0.35
        bounce.attenuationEndDistance = 2.2
        bounce.attenuationFalloffExponent = 2
        reflectedLight.light = bounce
        hand.addChildNode(reflectedLight)
        hand.addChildNode(flare)
        for i in 0..<22 {
            let geometry = SCNSphere(radius: i == 0 ? 0.12 : 0.021 + CGFloat(i%3)*0.009)
            geometry.segmentCount = 8
            let material = SCNMaterial()
            material.lightingModel = .constant
            material.diffuse.contents = i%3 == 0 ? NSColor.white : NSColor(red: 1,green: 0.73,blue: 0.32,alpha: 1)
            geometry.firstMaterial = material
            let node = SCNNode(geometry: geometry)
            flare.addChildNode(node)
            sparks.append(node)
        }
        flare.isHidden = true
    }

    private func light(_ type: SCNLight.LightType, at p: Point3, color: NSColor, intensity: CGFloat, shadows: Bool = false) {
        let node = SCNNode()
        let lamp = SCNLight()
        lamp.type = type
        lamp.color = color
        lamp.intensity = intensity
        lamp.castsShadow = shadows
        if shadows {
            lamp.shadowMode = .forward
            lamp.orthographicScale = 4.5
            lamp.shadowMapSize = CGSize(width: 1024,height: 1024)
            lamp.shadowRadius = 3
            lamp.shadowBias = 0.025
            lamp.shadowColor = NSColor.black.withAlphaComponent(0.52)
        }
        node.light = lamp
        node.simdPosition = p
        node.look(at: SCNVector3Zero)
        scene.rootNode.addChildNode(node)
    }

    /// Offline authoring of the tiny rail icons uses exactly the crystal geometry and studio
    /// from the live action. Only the camera framing changes.
    func isolateCrystal(_ stone: Stone, angle: Float) {
        energy?.show(nil)
        for (name,node) in nodes { node.isHidden = name != "gem-"+stone.rawValue }
        guard let gem = nodes["gem-"+stone.rawValue] else { return }
        hand.simdTransform = matrix_identity_float4x4
        gem.simdPosition = .zero
        gem.simdEulerAngles = Point3(-0.22,angle,-0.19)
        let box = gem.boundingBox
        let diameter = max(Float(box.max.x-box.min.x),Float(box.max.y-box.min.y),Float(box.max.z-box.min.z))
        gem.simdScale = Point3(repeating: 5.65/diameter)
        flare.isHidden = true
        reflectedLight.light?.intensity = 0
    }

    /// Measure the drawn joint transforms, including the terminal plate of each finger.
    /// Only called by the isolated visual capture.
    func measureArticulation() -> (hingeGap: Float, padDistance: Float, padNormalDot: Float, tipDistance: Float, wrist: Point3) {
        let rest = mesh.poses["rest"]!
        var maxGap: Float = 0
        var tips: [Point3] = []
        for chain in Self.fingers {
            var previous: Point3?
            for name in chain {
                let node = nodes[name]!
                let base = node.simdConvertPosition(.zero, to: hand)
                if let previous { maxGap = max(maxGap, simd_distance(base, previous)) }
                let tip = rest.joints[name]![1] * mesh.lengths[name]!
                previous = node.simdConvertPosition(tip, to: hand)
            }
            tips.append(previous!)
        }
        let tipDistance = simd_distance(tips[2], tips[4])
        func pad(_ name: String) -> (center: Point3, normal: Point3)? {
            guard let pair = mesh.pads[name], pair.count == 2, let node = nodes[name] else { return nil }
            return (node.simdConvertPosition(pair[0], to: hand), simd_normalize(node.simdConvertVector(pair[1], to: hand)))
        }
        let wrist = hand.simdConvertPosition(Self.wrist, to: scene.rootNode)
        guard let middle = pad("joint08"), let thumb = pad("joint14") else {
            return (maxGap,tipDistance,0,tipDistance,wrist)
        }
        return (maxGap,simd_distance(middle.center,thumb.center),simd_dot(middle.normal,thumb.normal),tipDistance,wrist)
    }

    /// Distance between each visible crystal and the center of its machined seat in hand space.
    func mountedOffsets() -> [Float] {
        let rest = mesh.poses["rest"]!
        return Stone.allCases.compactMap { stone in
            guard let gem = nodes["gem-" + stone.rawValue], !gem.isHidden else { return nil }
            let seat = stone == .time ? nodes["thumbSetting"]!.simdPosition : rest.anchors[stone.rawValue]!
            return simd_distance(gem.simdPosition, seat)
        }
    }

    func update(_ sample: HandSample) {
        let phase = sample.frame?.phase
        let p = Float(sample.frame?.progress ?? 1)
        let grip = Float(sample.frame?.gripProgress ?? 1)
        let t = p*p*(3-2*p)
        let blend: (String,String,Float)
        switch phase {
        case .gather: blend = ("rest","receive",t)
        case .receive, .hold: blend = ("receive","hold",grip)
        case .failed, .attention: blend = ("hold","hold",0)
        case .release: blend = ("hold","release",t)
        case .flash: blend = ("release","release",0)
        case .returning: blend = ("release","rest",t)
        default: blend = ("rest","rest",0)
        }
        let (a,b,k) = blend
        guard let start = mesh.poses[a], let end = mesh.poses[b], let rest = mesh.poses["rest"] else { return }
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        defer { SCNTransaction.commit() }
        func ease(_ value: Float) -> Float {
            let u = min(1, max(0, value))
            return u*u*(3-2*u)
        }
        var thumbSocket = rest.anchors[Stone.time.rawValue]!
        for (finger, chain) in Self.fingers.enumerated() {
            // Little and ring fingers brace first. The thumb arrives as the middle pad rolls over.
            let delay = Self.closingDelays[finger]
            let weight = phase == .receive || phase == .hold ? ease((grip-delay)/(1-delay)) : k
            var hinge = rest.joints[chain[0]]![0]
            for name in chain {
                let neutral = rest.joints[name]![1]
                let from = mesh.rotations[a]![name]!
                let to = mesh.rotations[b]![name]!
                let rotation = simd_slerp(from, to, weight)
                let node = nodes[name]!
                node.simdPosition = hinge
                node.simdOrientation = rotation
                hinge += rotation.act(neutral) * mesh.lengths[name]!
                if name == "joint12" {
                    let restHinge = rest.joints["joint13"]![0]
                    thumbSocket += (hinge - restHinge) * 0.66
                }
            }
        }
        var wristAngles = Self.openWristAngles
        var shift = Point3.zero
        var visibility: Float = 1
        if !sample.reduced {
            switch phase {
            case .gather, .receive, .hold:
                let prep = phase == .gather ? 0.49*p : 0.49+0.51*p
                let turn = phase == .gather ? 0 : ease(grip)
                wristAngles += (Self.contactWristAngles - Self.openWristAngles) * turn
                if sample.emerges {
                    let entry = ease(prep/0.66)
                    shift = Point3(-0.10, 0.50, -0.42)*(1-entry)
                    visibility = ease(prep/0.29)
                }
            case .release:
                // Fingers break contact first. The wrist follows with a small recoil.
                let follow = ease((p-0.23)/0.77)
                wristAngles = Self.contactWristAngles + Point3(-0.12,0.12,-0.10)*follow
            case .flash: wristAngles = Self.releasedWristAngles
            case .returning:
                let released = Self.releasedWristAngles
                wristAngles = released + (Self.openWristAngles-released)*t
            default: break
            }
        }
        armor.opacity = CGFloat(visibility)
        hand.simdEulerAngles = wristAngles + Point3(sample.pitch,sample.yaw,0)
        hand.simdScale = Point3(repeating: 1)
        let pivot = sample.emerges ? Self.restWrist - hand.simdOrientation.act(Self.wrist) : .zero
        hand.simdPosition = Point3(-0.16,0.13,0) + shift + pivot
        for group in dust.values { for node in group { node.isHidden = true } }
        for (index, stone) in Stone.allCases.enumerated() {
            let name = stone.rawValue
            guard let s = start.anchors[name], let e = end.anchors[name], let gem = nodes["gem-"+name] else { continue }
            let anchor = stone == .time ? thumbSocket : s+(e-s)*k
            if stone == .time { nodes["thumbSetting"]?.simdPosition = anchor }
            let selected = sample.participants.contains(stone)
            guard let travel = gauntletTravel(state: sample.states[stone] ?? .dormant,
                                              participates: selected, frame: sample.frame, stagger: Double(index)*0.068) else {
                gem.isHidden = true
                continue
            }
            let effect = sample.frame?.dissolve
            gem.opacity = CGFloat(effect?.opacity ?? 1)
            gem.isHidden = gem.opacity == 0
            if travel == 1, !sample.reduced, let effect, !effect.grains.isEmpty {
                scatter(effect, at: anchor, stone: stone)
            }
            let amount = Float(travel)
            let side: Float = index < 3 ? -1 : 1
            let home = Point3(side*(2.05+Float(index%3)*0.08), Float(1-index%3)*1.25, 1.1)
            // Loose crystals fly in world space. Resolve the socket through the rotating wrist.
            let target = hand.simdConvertPosition(anchor, to: scene.rootNode)
            let world = home+(target-home)*amount + Point3(0,0.62,1.45)*sin(.pi*amount)
            gem.simdPosition = hand.simdConvertPosition(world, from: scene.rootNode)
            let spin = sample.reduced ? 0 : (1-amount)
            let orbit = Float(sample.time.truncatingRemainder(dividingBy: 12)) * (.pi/6)
            let drift: Float = phase == nil ? sin(orbit+Float(index))*0.85 : 0
            gem.simdEulerAngles = Point3((0.64+0.34*drift)*spin,(2.4+Float(index)*0.37+drift)*spin,-0.45*side*spin)
            // Within the gesture the crystals must leave the pinch silhouette readable.
            let looseScale: Float = phase == nil ? 1.2 : 0.12
            gem.simdScale = Point3(repeating: 1+looseScale*(1-amount))
        }
        reflectedLight.light?.intensity = 0
        let surge = sample.reduced || !sample.showsConduction ? nil : sample.frame?.energyProgress
        if let surge, let anchors = mesh.poses["receive"]?.anchors {
            if energy == nil {
                let effect = GauntletEnergy(sockets: anchors)
                hand.addChildNode(effect.node)
                energy = effect
            }
            energy?.show(surge)
            let q = Float(surge)
            reflectedLight.simdPosition = Point3(0,1.0-3.95*q,1.03)
            reflectedLight.light?.color = NSColor(srgbRed:1,green:0.72,blue:0.29,alpha:1)
            reflectedLight.light?.intensity = CGFloat(34*sin(.pi*q))
        } else { energy?.show(nil) }
        if phase == .receive, !sample.reduced, !sample.participants.isEmpty {
            let i = min(sample.participants.count-1, Int(p*Float(sample.participants.count)))
            let stone = sample.participants[i]
            if let gem = nodes["gem-"+stone.rawValue] {
                reflectedLight.simdPosition = gem.simdPosition + Point3(0,0,0.4)
                reflectedLight.light?.color = NSColor(stone.tint)
                reflectedLight.light?.intensity = 48
            }
        }
        let show = !sample.reduced && (phase == .flash || phase == .returning)
        flare.isHidden = !show
        if show, let tip = mesh.poses["hold"]?.tip {
            flare.simdPosition = tip
            if phase == .flash {
                reflectedLight.simdPosition = tip+Point3(0,0.1,0.5)
                reflectedLight.light?.color = NSColor(red:1,green:0.83,blue:0.60,alpha:1)
                reflectedLight.light?.intensity = CGFloat(390*(1-p))
            }
            let radius: Float = phase == .flash ? 0.03+0.64*p : 0.67+0.81*p
            for (i, spark) in sparks.enumerated() {
                let n = Float(i), theta = n*2.40
                spark.simdPosition = i == 0 ? .zero : Point3(cos(theta),sin(theta),sin(n*1.7)*0.55)*radius*(0.62+0.11*Float(i%5))
                spark.opacity = i == 0 && phase == .returning ? 0 : CGFloat(phase == .flash ? 1-p*0.5 : (1-p)*0.5)
            }
        }
    }
}
