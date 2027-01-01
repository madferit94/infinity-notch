import SwiftUI
import ImageIO
import InfinityCore

extension Stone {
    var tint: Color {
        switch self {
        case .space: return Color(red: 0.32, green: 0.71, blue: 1)
        case .mind: return Color(red: 1, green: 0.83, blue: 0.32)
        case .reality: return Color(red: 1, green: 0.36, blue: 0.44)
        case .time: return Color(red: 0.36, green: 0.86, blue: 0.61)
        case .soul: return Color(red: 1, green: 0.59, blue: 0.30)
        case .power: return Color(red: 0.75, green: 0.54, blue: 1)
        }
    }
}

extension StoneState {
    var label: String {
        switch self {
        case .dormant: return "휴면"
        case .collecting: return "수집 중"
        case .active: return "저장 가능"
        case .processing: return "저장 중"
        case .synced: return "저장됨"
        case .error: return "확인 필요"
        }
    }
    var moves: Bool { self == .collecting || self == .processing || self == .active }
}

private struct VisualTime: EnvironmentKey { static let defaultValue: TimeInterval? = nil }
private struct MotionSample: EnvironmentKey { static let defaultValue: Bool? = nil }
@propertyWrapper struct ReducedVisualMotion: DynamicProperty {
    @Environment(\.accessibilityReduceMotion) private var system
    @Environment(\.motionSample) private var sample
    var wrappedValue: Bool { sample ?? system }
}
extension EnvironmentValues {
    var motionSample: Bool? {
        get { self[MotionSample.self] }
        set { self[MotionSample.self] = newValue }
    }
    /// Fixed sample time only for deterministic offscreen rendering.
    var visualTime: TimeInterval? {
        get { self[VisualTime.self] }
        set { self[VisualTime.self] = newValue }
    }
}

struct VisualClock<Content: View>: View {
    @Environment(\.visualTime) private var sample
    @ReducedVisualMotion private var reduced
    let moving: Bool
    let fps: Double
    var allowOpacityFade = false
    @ViewBuilder let content: (TimeInterval) -> Content

    var body: some View {
        if let sample { content(sample) }
        else if moving && (!reduced || allowOpacityFade) {
            TimelineView(.animation(minimumInterval: 1 / fps)) { _ in content(ProcessInfo.processInfo.systemUptime) }
        } else { content(ProcessInfo.processInfo.systemUptime) }
    }
}

struct StoneRail: View {
    let states: [Stone: StoneState]
    let gap, height: CGFloat
    var sessions: [Engine.Card] = []

    var body: some View {
        VisualClock(moving: states.values.contains(where: \.moves), fps: 12) { time in
            HStack(spacing: 2) {
                if !sessions.isEmpty { SessionWing(sessions: sessions, trailing: false) }
                ForEach(Array(Stone.allCases.prefix(3))) { glyph($0, time: time) }
                Color.clear.frame(width: gap)
                ForEach(Array(Stone.allCases.suffix(3))) { glyph($0, time: time) }
                if !sessions.isEmpty { SessionWing(sessions: sessions, trailing: true) }
            }.frame(maxWidth: .infinity).frame(height: height).background(.black)
        }
    }

    private func glyph(_ stone: Stone, time: TimeInterval) -> some View {
        StoneGlyph(stone: stone, state: states[stone] ?? .dormant, size: 16, time: time)
    }
}

private enum CrystalIcons {
    static let frames: [Stone: [CGImage]] = {
        var images: [Stone: [CGImage]] = [:]
        for stone in Stone.allCases {
            guard let url = Bundle.main.url(forResource: "crystal-"+stone.rawValue,withExtension: "png",subdirectory: "GauntletArt"),
                  let source = CGImageSourceCreateWithURL(url as CFURL,nil),
                  let strip = CGImageSourceCreateImageAtIndex(source,0,nil), strip.width == 12*strip.height else { continue }
            let side = strip.height
            let cropped = (0..<12).compactMap { strip.cropping(to:CGRect(x:$0*side,y:0,width:side,height:side)) }
            if cropped.count == 12 { images[stone] = cropped }
        }
        return images
    }()
}

struct StoneGlyph: View {
    let stone: Stone
    let state: StoneState
    let size: CGFloat
    let time: TimeInterval
    @ReducedVisualMotion private var reduced

    var body: some View {
        let micro = size <= 18
        let cycle = reduced ? 0.35 : (time / 2.8).truncatingRemainder(dividingBy: 1)
        let wave = (1 + sin(2 * .pi * cycle)) / 2
        let tint = stone.tint
        let asset = stone.assetStem + (micro ? "-micro" : "")
        ZStack {
            if state == .active || state == .collecting {
                Circle().fill(RadialGradient(colors: [tint.opacity(state == .active ? 0.23 : 0.15), .clear],
                                             center: .center, startRadius: 0, endRadius: size / 2))
            }
            Group {
                if let frames = CrystalIcons.frames[stone] {
                    let index = state.moves && !reduced ? Int(cycle*Double(frames.count)) % frames.count : 0
                    Image(decorative: frames[index],scale:1).resizable().interpolation(.high).scaledToFit()
                } else if let image = Bundle.main.image(forResource: asset) {
                    Image(nsImage: image).resizable().scaledToFit()
                } else { Image(systemName: "diamond.fill").resizable().scaledToFit().foregroundStyle(tint) }
            }
            .frame(width: size * 0.83, height: size * 0.83)
            .saturation(state == .dormant ? 0.38 : 1)
            .opacity(state == .dormant ? 0.43 : 1)
            .scaleEffect(state == .active && !reduced ? 0.98 + 0.04 * wave : 1)

            Canvas { ctx, frame in
                let w = frame.width, c = CGPoint(x: w/2, y: w/2)
                let radius = w * 0.42, line = max(0.8, w * 0.033)
                func point(_ angle: Double, _ r: CGFloat) -> CGPoint {
                    CGPoint(x: c.x + CGFloat(Darwin.cos(angle)) * r, y: c.y + CGFloat(Darwin.sin(angle)) * r)
                }
                func arc(_ start: Double, _ end: Double, _ opacity: Double) {
                    var p = Path()
                    p.addArc(center: c, radius: radius, startAngle: .degrees(start), endAngle: .degrees(end), clockwise: false)
                    ctx.stroke(p, with: .color(tint.opacity(opacity)), style: StrokeStyle(lineWidth: line, lineCap: .round))
                }
                switch state {
                case .dormant: break
                case .active:
                    // Keep the six small signatures close to their stones.
                    switch stone {
                    case .space: arc(-54, 48, 0.62); arc(126, 228, 0.62)
                    case .mind:
                        let r = w*(0.06 + 0.05*wave)
                        ctx.fill(Path(ellipseIn: CGRect(x: c.x-r, y: c.y-r, width: 2*r, height: 2*r)),
                                 with: .radialGradient(Gradient(colors: [.white.opacity(0.70), .clear]), center: c, startRadius: 0, endRadius: r))
                    case .time: arc(360 * cycle, 360 * cycle + 106, 0.78)
                    case .reality:
                        for i in 0..<3 {
                            let angle = (Double(i)-1)*0.52 - .pi/3
                            let r = w*(0.032 + 0.013*wave)
                            let pt = point(angle, radius*(0.9+0.1*wave))
                            ctx.fill(Path(ellipseIn: CGRect(x: pt.x-r, y: pt.y-r, width: 2*r, height: 2*r)), with: .color(tint.opacity(0.85)))
                        }
                    case .soul:
                        let mist = CGPoint(x: c.x + w*0.08*wave, y: c.y+w*0.16)
                        ctx.fill(Path(ellipseIn: CGRect(x: mist.x-w*0.32, y: mist.y-w*0.2, width: w*0.64, height: w*0.4)),
                                 with: .radialGradient(Gradient(colors: [tint.opacity(0.38), .clear]), center: mist, startRadius: 0, endRadius: w*0.30))
                    case .power:
                        var bolt = Path()
                        bolt.move(to: CGPoint(x: w*0.74, y: w*0.12))
                        bolt.addLine(to: CGPoint(x: w*0.87, y: w*0.24))
                        bolt.addLine(to: CGPoint(x: w*0.80, y: w*0.25))
                        bolt.addLine(to: CGPoint(x: w*0.93, y: w*0.38))
                        ctx.stroke(bolt, with: .color(tint.opacity(0.55+0.4*wave)), style: StrokeStyle(lineWidth: line, lineJoin: .round))
                    }
                case .collecting:
                    for i in 0..<3 {
                        let t = (cycle + Double(i)/3).truncatingRemainder(dividingBy: 1)
                        let p = point(Double(i)*2.1 - 1.0, radius * (1.12 - 0.50*t))
                        let d = max(1.1, w*0.08)
                        ctx.fill(Path(ellipseIn: CGRect(x: p.x-d/2, y: p.y-d/2, width: d, height: d)),
                                 with: .color(tint.opacity(0.95 - 0.5*t)))
                    }
                case .processing: arc(360*cycle, 360*cycle + 230, 0.94)
                case .synced, .error:
                    let rect = CGRect(x: w*0.56, y: w*0.57, width: w*0.41, height: w*0.41)
                    ctx.fill(Path(ellipseIn: rect), with: .color(Color(white: 0.09)))
                    var p = Path()
                    if state == .synced {
                        p.move(to: CGPoint(x:w*0.63,y:w*0.77)); p.addLine(to: CGPoint(x:w*0.73,y:w*0.85))
                        p.addLine(to: CGPoint(x:w*0.91,y:w*0.67))
                    } else {
                        p.move(to: CGPoint(x:w*0.77,y:w*0.63)); p.addLine(to: CGPoint(x:w*0.77,y:w*0.79))
                        p.move(to: CGPoint(x:w*0.77,y:w*0.89)); p.addLine(to: CGPoint(x:w*0.77,y:w*0.90))
                    }
                    ctx.stroke(p, with: .color(state == .synced ? .mint : .orange), style: StrokeStyle(lineWidth: line*1.3, lineCap: .round))
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore).accessibilityLabel("\(stone.title), \(state.label)")
        .help("\(stone.title) · \(state.label)")
    }
}
