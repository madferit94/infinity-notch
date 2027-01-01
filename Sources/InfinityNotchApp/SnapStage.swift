import SwiftUI
import InfinityCore

extension SnapPhase {
    var title: String {
        switch self {
        case .gather: return "스톤 수집"
        case .receive: return "스톤 장착"
        case .hold: return "저장 검증 중"
        case .release, .flash, .returning: return "스냅"
        case .complete: return "위키 저장 완료"
        case .failed: return "저장 실패"
        case .noop: return "새로운 내용 없음"
        case .attention: return "확인 필요"
        case .waiting: return "다른 프로젝트 저장 대기"
        }
    }
}

extension SnapFrame {
    var displayTitle: String {
        if dissolve?.progress == 1 { return "위키에 저장됨" }
        return energyProgress == nil ? phase.title : "여섯 스톤 연결"
    }
}

struct SnapStage: View {
    let sequence: SnapSequence?
    let states: [Stone: StoneState]
    @ReducedVisualMotion private var reduced

    var height: CGFloat = 132
    var outside = false
    var rehearsal = false

    var body: some View {
        VisualClock(moving: sequence != nil || states.values.contains(where: \.moves), fps: sequence == nil ? 12 : 30,
                        allowOpacityFade: outside && sequence?.outcome == .verified) { time in
            let frame = outside ? sequence?.actionFrame(at: time, reduced: reduced) : sequence?.frame(at: time, reduced: reduced)
            GeometryReader { geometry in
                stage(size: geometry.size, time: time, frame: frame)
            }
        }.frame(height: height)
    }

    private func stage(size: CGSize, time: TimeInterval, frame: SnapFrame?) -> some View {
        let phase = frame?.phase
        let available = size.height - (phase == nil ? 0 : 19)
        let side = min(size.width * 0.92, available)
        let center = CGPoint(x: size.width/2, y: available/2)
        let art = GauntletArt.poses[(frame?.gauntletPose ?? .rest).rawValue]
        return ZStack {
            ZStack {
                Ellipse()
                    .fill(RadialGradient(colors: [Color(red: 0.44, green: 0.29, blue: 0.13).opacity(0.22), .clear],
                                         center: .center, startRadius: 0, endRadius: side * 0.52))
                    .frame(width: side*1.38, height: side).position(center)
                if let art {
                    Image(nsImage: art.empty).resizable().interpolation(.high)
                        .frame(width: side, height: side).position(center)
                } else {
                    Image(systemName: "hand.raised.fill").resizable().scaledToFit()
                        .foregroundStyle(Color(red: 0.61, green: 0.44, blue: 0.23))
                        .frame(width: side, height: side).position(center)
                }
                ForEach(Array(Stone.allCases.enumerated()), id: \.element) { i, stone in
                    stoneLayer(stone, index: i, art: art, center: center, side: side, width: size.width, frame: frame, time: time)
                }
                if let progress = frame?.energyProgress, !reduced {
                    energyTrails(progress, art: art)
                        .frame(width:side,height:side).position(center)
                }
                if let frame, frame.phase == .flash || frame.phase == .returning {
                    let contact = GauntletArt.fingerContact
                    sparks(frame, at: CGPoint(x: center.x + side*(contact.x-0.5), y: center.y + side*(contact.y-0.5)), side: side)
                }
            }
            .frame(width: size.width, height: size.height)
            .modifier(HandErosion(effect: frame?.dissolve))
            if rehearsal {
                Text("동작 미리보기").font(.caption).position(x: center.x, y: size.height-8)
            } else if let frame {
                caption(frame).position(x: center.x, y: size.height-8)
            }
        }.frame(width: size.width, height: size.height)
    }

    private func energyTrails(_ progress: Double, art: GauntletArt?) -> some View {
        Canvas { ctx, size in
            func socket(_ stone: Stone) -> CGPoint {
                let r = art?.settings[stone] ?? GauntletArt.fallbackSetting(stone)
                return CGPoint(x:r.midX*size.width,y:r.midY*size.height)
            }
            let heart = socket(.mind)
            func draw(_ path: Path, _ stone: Stone, _ local: Double) {
                let head = local*1.42
                guard head > 0, head < 1.42 else { return }
                let end = min(1,head), tail = max(0,head-0.42)
                guard end > tail else { return }
                let opacity = min(1, (1.42-head)/0.42)
                for (span,width,alpha) in [(0.42,0.022,0.24),(0.28,0.009,0.83),(0.12,0.004,0.95)] {
                    let start = max(0,head-span)
                    guard start < end else { continue }
                    ctx.stroke(path.trimmedPath(from:start,to:end),
                               with:.color((span == 0.12 ? .white : stone.tint).opacity(alpha*opacity)),
                               style:StrokeStyle(lineWidth:max(0.7,size.width*width),lineCap:.round,lineJoin:.round))
                }
            }
            for (i,stone) in [Stone.soul,.reality,.space,.power,.time].enumerated() {
                let from = socket(stone)
                var line = Path()
                line.move(to:from)
                line.addQuadCurve(to:heart,control:CGPoint(x:from.x,y:heart.y-0.04*size.height))
                draw(line,stone,(progress-0.015*Double(i))/0.53)
            }
            for (i,stone) in [Stone.space,.mind,.power].enumerated() {
                let dx = CGFloat(i-1)*size.width
                let bottom = art == nil ? 0.88 : 0.92
                var line = Path()
                line.move(to:heart)
                line.addCurve(to:CGPoint(x:heart.x+dx*0.06,y:size.height*bottom),
                              control1:CGPoint(x:heart.x+dx*0.16,y:heart.y+size.height*0.08),
                              control2:CGPoint(x:heart.x-dx*0.014,y:size.height*(bottom-0.07)))
                draw(line,stone,(progress-0.40-Double(i)*0.025)/0.56)
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }

    @ViewBuilder private func stoneLayer(_ stone: Stone, index: Int, art: GauntletArt?, center: CGPoint,
                                         side: CGFloat, width: CGFloat, frame: SnapFrame?, time: TimeInterval) -> some View {
        let state = states[stone] ?? .dormant
        let selected = sequence?.participants.contains(stone) == true
        let bounds = art?.settings[stone] ?? GauntletArt.fallbackSetting(stone)
        let target = CGPoint(x: center.x+(bounds.midX-0.5)*side, y: center.y+(bounds.midY-0.5)*side)
        if let travel = gauntletTravel(state: state, participates: selected, frame: frame, stagger: Double(index)*0.07) {
            let sign: CGFloat = index < 3 ? -1 : 1
            let inset = min(width*0.42, side*0.34 + 24 + CGFloat(index%3)*6)
            let home = CGPoint(x: center.x+sign*inset, y: center.y+CGFloat(index%3-1)*min(36,side*0.28))
            let settle = max(0, min(1, (travel-0.84)/0.16))
            if settle > 0 {
                if let gem = art?.gems[stone] {
                    Image(decorative: gem, scale: 1).resizable().interpolation(.high)
                        .frame(width: bounds.width*side, height: bounds.height*side)
                        .opacity(settle).position(target)
                    Ellipse()
                        .fill(RadialGradient(colors: [stone.tint.opacity(0.16), stone.tint.opacity(0.07), .clear],
                                             center: .center, startRadius: 0, endRadius: bounds.width*side*0.90))
                        .frame(width: bounds.width*side*1.9, height: bounds.height*side*1.8)
                        .blendMode(.screen).opacity(settle).position(target)
                } else {
                    Image(systemName: "diamond.fill").resizable().scaledToFit().foregroundStyle(stone.tint)
                        .frame(width: bounds.width*side, height: bounds.height*side).opacity(settle).position(target)
                }
            }
            if travel < 1 {
                let failed = selected && (frame?.phase == .attention || frame?.phase == .failed)
                StoneGlyph(stone: stone, state: failed ? .error : state, size: min(30, max(20,side*0.17)), time: time)
                    .opacity(1-settle)
                    .position(x: home.x+(target.x-home.x)*travel,
                              y: home.y+(target.y-home.y)*travel-side*0.10*sin(.pi*travel))
            }
            if frame?.phase == .returning, selected, let progress = frame?.progress {
                Circle().fill(stone.tint).frame(width: 3, height: 3).opacity((1-progress)*0.85)
                    .position(x: target.x+(home.x-target.x)*progress, y: target.y+(home.y-target.y)*progress)
            }
        }
    }

    private func sparks(_ frame: SnapFrame, at start: CGPoint, side: CGFloat) -> some View {
        Canvas { ctx, _ in
            let flash = frame.phase == .flash
            let p = frame.progress
            let radius = side * (flash ? 0.025 + 0.14*p : 0.165 + 0.08*p)
            if flash {
                let rect = CGRect(x: start.x-radius, y: start.y-radius, width: 2*radius, height: 2*radius)
                let gradient = Gradient(colors: [.white.opacity(0.85*(1-p)), .yellow.opacity(0.28*(1-p)), .clear])
                ctx.fill(Path(ellipseIn: rect), with: .radialGradient(gradient, center: start, startRadius: 0, endRadius: radius))
            }
            for i in 0..<10 {
                let angle = Double(i)*2.39996
                let r = radius*(0.72 + Double(i%4)*0.12)
                let x = start.x + CGFloat(Darwin.cos(angle))*r, y = start.y + CGFloat(Darwin.sin(angle))*r
                ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 2, height: 2)), with: .color(.yellow.opacity(flash ? 0.85 : 0.65*(1-p))))
            }
        }.accessibilityHidden(true)
    }

    private func caption(_ frame: SnapFrame) -> some View {
        let phase = frame.phase
        let icons: [SnapPhase: String] = [.complete: "checkmark", .failed: "xmark.circle", .noop: "minus", .attention: "exclamationmark.triangle"]
        let tint: Color = phase == .failed ? Color(red: 1, green: 0.50, blue: 0.50) : phase == .attention ? .orange : .secondary
        return HStack(spacing: 5) {
            if let icon = icons[phase] { Image(systemName: icon) }
            Text(frame.displayTitle)
        }.font(.system(size: 10, weight: .medium)).foregroundStyle(tint)
    }

}

/// Metal을 쓸 수 없는 대체 그림도 자막과 분리해 손끝부터 지운다.
private struct HandErosion: ViewModifier {
    let effect: GauntletDissolve?

    @ViewBuilder func body(content: Content) -> some View {
        if let effect, effect.particleLimit > 0 {
            content.mask {
                Canvas { ctx, size in
                    let step = max(2, size.width / 100)
                    let edge = (effect.progress * 1.32 - 0.16) * size.height
                    var keep = Path()
                    for x in stride(from: 0.0, to: size.width, by: step) {
                        let y = edge + size.height * (0.06*sin(x/step*0.32) + 0.025*sin(x/step*7.8))
                        keep.addRect(CGRect(x: x, y: y, width: step+0.5, height: max(0, size.height-y)))
                    }
                    ctx.fill(keep, with: .color(.white))
                }
            }
            .overlay {
                Canvas { ctx, size in
                    let p = effect.progress
                    for i in 0..<180 {
                        let n = Double(i)
                        let age = (p - 0.75 * n / 180) / 0.25
                        guard age > 0, age < 1 else { continue }
                        let x = 0.5 + 0.17*sin(n*4.1) + (0.22+0.1*sin(n))*age
                        let y = 0.04 + 0.91*n/180 - (0.18+0.12*cos(n))*age
                        let r = size.width * 0.006 * (1-age)
                        let rect = CGRect(x: x*size.width, y: y*size.height, width: r, height: r)
                        ctx.fill(Path(ellipseIn: rect), with: .color(.orange.opacity(0.8*(1-age))))
                    }
                }.accessibilityHidden(true)
            }
        } else {
            content.opacity(effect?.opacity ?? 1)
        }
    }
}
