import SceneKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers
import InfinityCore

@MainActor
enum DepthCapture {
    static func write(to directory: URL, pending: SnapSequence, verified: SnapSequence,
                      states: [Stone: StoneState], partial: [Stone: StoneState], receipt: String) throws {
        guard GauntletScene.available else { return }
        guard verified.outcome == .verified, let hand = GauntletScene(), let device = MTLCreateSystemDefaultDevice()
        else { throw CocoaError(.coderInvalidValue) }
        let output = directory.appendingPathComponent("depth")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = hand.scene
        renderer.pointOfView = hand.camera
        hand.scene.background.contents = NSColor(srgbRed: 0.055, green: 0.063, blue: 0.08, alpha: 1)

        func render(_ sample: HandSample, pixels: Int) -> NSImage {
            hand.update(sample)
            SCNTransaction.flush()
            return renderer.snapshot(atTime: sample.time, with: CGSize(width: pixels,height: pixels), antialiasingMode: .multisampling4X)
        }
        func png(_ image: CGImage, _ name: String) throws {
            guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { throw CocoaError(.coderInvalidValue) }
            try data.write(to: output.appendingPathComponent(name))
        }
        func labeled(_ image: NSImage, _ caption: String, width: CGFloat) throws -> CGImage {
            let imageRenderer = ImageRenderer(content: VStack(spacing: 0) {
                Image(nsImage: image).resizable().frame(width: width, height: width)
                HStack {
                    Text(caption).font(.system(size: 12,weight: .medium))
                    Spacer()
                    Text("개발용 예시(MOCK)").font(.caption2).foregroundStyle(.secondary)
                }.padding(.horizontal,14).frame(height: 32)
            }.background(Color(red: 0.055, green: 0.063, blue: 0.08)).environment(\.colorScheme,.dark))
            imageRenderer.scale = 1
            guard let image = imageRenderer.cgImage else { throw CocoaError(.coderInvalidValue) }
            return image
        }
        for (name,angle,label) in [("three-quarter",Float(0),"여섯 스톤 장착"),("profile",Float(1.43),"측면 회전")] {
            let sample = HandSample(frame: nil, participants: [], states: states, yaw: angle)
            try png(try labeled(render(sample,pixels: 560),label,width: 560), name+".png")
        }
        try png(try labeled(render(HandSample(frame:nil,participants:[],states:partial),pixels:560),
                            "네 스톤 장착",width:560),"four.png")
        let angles: [(String, Float)] = [("정면",0.48),("사선",-0.24),("측면",1.89)]
        let shots = angles.map { name,angle in
            (name,render(HandSample(frame:nil,participants:[],states:states,yaw:angle),pixels:420))
        }
        let sheet = ImageRenderer(content: VStack(alignment:.leading,spacing:0) {
            HStack(spacing:0) {
                ForEach(0..<shots.count,id:\.self) { i in
                    VStack(spacing:0) {
                        Image(nsImage:shots[i].1).resizable().frame(width:230,height:230)
                        Text(shots[i].0).font(.caption)
                    }
                }
            }
            Text("개발용 예시(MOCK)").font(.caption2).foregroundStyle(.secondary).padding(8)
        }.background(Color(red:0.055,green:0.063,blue:0.08)).environment(\.colorScheme,.dark))
        sheet.scale = 2
        guard let orbit = sheet.cgImage else { throw CocoaError(.coderInvalidValue) }
        try png(orbit,"orbit.png")
        let file = output.appendingPathComponent("snap-3d.gif")
        let count = 80
        guard let gif = CGImageDestinationCreateWithURL(file as CFURL, UTType.gif.identifier as CFString, count, nil)
        else { throw CocoaError(.coderInvalidValue) }
        CGImageDestinationSetProperties(gif,[kCGImagePropertyGIFDictionary:[kCGImagePropertyGIFLoopCount:0]] as CFDictionary)
        let flickURL = output.appendingPathComponent("snap-flick.gif")
        guard let finish = verified.finished else { throw CocoaError(.coderInvalidValue) }
        let flickFrames = (Int((finish * 20).rounded()) - 5)...(Int((finish * 20).rounded()) + 13)
        guard flickFrames.lowerBound >= 0, flickFrames.upperBound < count,
              let flick = CGImageDestinationCreateWithURL(flickURL as CFURL, UTType.gif.identifier as CFString, flickFrames.count, nil)
        else { throw CocoaError(.coderInvalidValue) }
        CGImageDestinationSetProperties(flick, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let energyFrames = 15...44
        let energyURL = output.appendingPathComponent("six-stone-flow.gif")
        guard let flow = CGImageDestinationCreateWithURL(energyURL as CFURL, UTType.gif.identifier as CFString, energyFrames.count, nil)
        else { throw CocoaError(.coderInvalidValue) }
        CGImageDestinationSetProperties(flow, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        var timeline: [[String: Any]] = []
        let active = Dictionary(uniqueKeysWithValues: pending.participants.map { ($0, StoneState.active) })
        var exportedFlash = false
        for i in 0..<count {
            try autoreleasepool {
                let time = Double(i)/20
                let received = time >= (verified.finished ?? .infinity)
                let seq = received ? verified : pending
                let frame = seq.actionFrame(at: time, reduced: false)
                let sample = HandSample(frame: frame, participants: seq.participants, states: received ? states : active,
                                        emerges: true, time: time)
                let image = try labeled(render(sample,pixels: 384), frame.displayTitle, width: 384)
                if i == 20 {
                    guard frame.phase == .hold, frame.gripProgress == 0 else { throw CocoaError(.coderInvalidValue) }
                    try png(try labeled(render(sample,pixels:768),"여섯 스톤 장착 · 손등",width:768), "seated-open.png")
                }
                if energyFrames.contains(i) {
                    let detail = try labeled(render(sample,pixels:512),frame.displayTitle,width:512)
                    let delay = i == energyFrames.upperBound ? 0.45 : 0.07
                    CGImageDestinationAddImage(flow, detail, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
                }
                if i == 45 {
                    guard frame.phase == .hold, !received else { throw CocoaError(.coderInvalidValue) }
                    let detail = try labeled(render(sample,pixels: 768),frame.phase.title,width: 768)
                    try png(detail, "contact.png")
                    var front = sample
                    front.yaw = 1.00
                    front.pitch = -0.27
                    let straight = try labeled(render(front,pixels: 560),"손등 정면 · 저장 검증 중",width: 560)
                    try png(straight, "contact-front.png")
                    var thumbSide = sample
                    thumbSide.yaw = -0.99
                    let profile = try labeled(render(thumbSide,pixels: 560),"엄지 쪽 · 저장 검증 중",width: 560)
                    try png(profile,"contact-thumb.png")
                    hand.update(sample)
                    SCNTransaction.flush()
                }
                if i == 25 || i == 31 || i == 36 {
                    var unlit = sample
                    unlit.showsConduction = false
                    try png(try labeled(render(unlit,pixels:560),frame.displayTitle,width:560),"unlit-\(i).png")
                    try png(try labeled(render(sample,pixels:560),frame.displayTitle,width:560),"energy-\(i).png")
                }
                if frame.phase == .flash && !exportedFlash {
                    try png(image,"flash.png")
                    exportedFlash = true
                }
                let delay = i == count-1 ? 0.7 : 0.05
                CGImageDestinationAddImage(gif, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
                if flickFrames.contains(i) {
                    let slowDelay = i == flickFrames.upperBound ? 0.45 : 0.10
                    CGImageDestinationAddImage(flick, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: slowDelay]] as CFDictionary)
                }
                let pose = hand.measureArticulation()
                timeline.append(["time":time,"phase":frame.phase.rawValue,"verified":received,
                                 "grip":frame.gripProgress,
                                 "mountedOffsets":hand.mountedOffsets(),
                                 "energy":frame.energyProgress as Any? ?? NSNull(),
                                 "hingeGap":pose.hingeGap,"padDistance":pose.padDistance,
                                 "padNormalDot":pose.padNormalDot,"tipDistance":pose.tipDistance,
                                 "wrist":[pose.wrist.x, pose.wrist.y, pose.wrist.z]])
            }
        }
        guard CGImageDestinationFinalize(gif), CGImageDestinationFinalize(flick), CGImageDestinationFinalize(flow) else { throw CocoaError(.coderInvalidValue) }
        // Export reusable micro artwork with a transparent background. No Metal
        // renderer is allocated for the collapsed notch's six 16pt icons.
        hand.scene.background.contents = NSColor.clear
        for stone in Stone.allCases {
            let n = 12, side = 72
            guard let atlas = CGContext(data:nil,width:n*side,height:side,bitsPerComponent:8,bytesPerRow:0,
                              space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw CocoaError(.coderInvalidValue) }
            for i in 0..<n {
                let angle = Float(2*Double.pi*Double(i)/Double(n))
                hand.isolateCrystal(stone, angle: -0.22 + 0.86*sin(angle))
                SCNTransaction.flush()
                let sample = renderer.snapshot(atTime:Double(i),with:CGSize(width:side,height:side),antialiasingMode:.multisampling4X)
                guard let cg = sample.cgImage(forProposedRect:nil,context:nil,hints:nil) else { throw CocoaError(.coderInvalidValue) }
                atlas.draw(cg,in:CGRect(x:i*side,y:0,width:side,height:side))
            }
            guard let result=atlas.makeImage() else { throw CocoaError(.coderInvalidValue) }
            try png(result,"crystal-"+stone.rawValue+".png")
        }
        let report: [String: Any] = ["origin":"개발용 예시(MOCK)","snapID":receipt,"session":verified.session,
                                     "renderer":"SceneKit Metal","timeline":timeline]
        try JSONSerialization.data(withJSONObject: report,options:[.prettyPrinted,.sortedKeys])
            .write(to: output.appendingPathComponent("scene.json"))
    }
}
