import SwiftUI
import InfinityCore

extension Stone {
    var roleTitle: String {
        switch self {
        case .soul: return "요구"
        case .reality: return "검증"
        case .mind: return "결정"
        case .space: return "연결"
        case .power: return "실행"
        case .time: return "이력"
        }
    }
}

/// Each button includes the jewel and its outward-facing label.
struct BrainStoneRing: View {
    let project: String
    let states: [Stone: StoneState]
    let select: (Stone) -> Void
    var image: (Stone) -> NSImage? = { Bundle.main.image(forResource: $0.assetStem) }
    private let clockwise: [Stone] = [.mind, .space, .power, .time, .reality, .soul]

    var body: some View {
        GeometryReader { geometry in
            ring(in: geometry.size)
        }
    }

    private func ring(in size: CGSize) -> some View {
        let compact = size.height < 230
        let gem: CGFloat = compact ? 34 : 49
        let labelWidth: CGFloat = compact ? 62 : 78
        let radius = max(0, min((size.height - gem) / 2 - 27, (size.width - gem) / 2 - labelWidth - 4))
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        return ZStack(alignment: .topLeading) {
            Circle().stroke(Color(red: 0.76, green: 0.61, blue: 0.37).opacity(0.52),
                            style: StrokeStyle(lineWidth: 0.8, dash: [5, 4]))
                .frame(width: radius * 2, height: radius * 2)
                .position(center).accessibilityHidden(true)
            VStack(spacing: 3) {
                Text("세컨드 브레인").font(.caption).foregroundStyle(Color(white: 0.73))
                Text(project).font(.system(size: compact ? 20 : 30, weight: .semibold))
                    .lineLimit(2).minimumScaleFactor(0.7).multilineTextAlignment(.center)
            }.frame(width: radius * 1.4).position(center).help(project)
            ForEach(clockwise.indices, id: \.self) { index in
                let stone = clockwise[index]
                let angle = Double(index) * .pi / 3 - .pi / 2
                let offset = labelOffset(stone, width: labelWidth)
                RingButton(stone: stone, state: states[stone] ?? .dormant, size: gem, labelWidth: labelWidth,
                           image: image(stone), select: select)
                    .position(x: center.x + radius * cos(angle) + offset.width,
                              y: center.y + radius * sin(angle) + offset.height)
            }
        }
    }

    // Move the button by half its extra label extent, leaving the center of the gem on the circle.
    private func labelOffset(_ stone: Stone, width: CGFloat) -> CGSize {
        switch stone {
        case .mind: return CGSize(width: 0, height: -12)
        case .time: return CGSize(width: 0, height: 12)
        case .reality, .soul: return CGSize(width: -(width + 4) / 2, height: 0)
        case .power, .space: return CGSize(width: (width + 4) / 2, height: 0)
        }
    }
}

private struct RingButton: View {
    let stone: Stone
    let state: StoneState
    let size: CGFloat
    let labelWidth: CGFloat
    let image: NSImage?
    let select: (Stone) -> Void
    @State private var hovered = false

    var body: some View {
        Button { select(stone) } label: {
            label.contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel(stone.roleTitle + " · " + stone.title).accessibilityValue(state.label)
            .accessibilityIdentifier("home-stone-" + stone.rawValue)
            .help(stone.roleTitle + " 기록 보기 · " + state.label)
            .onHover { hovered = $0 }
    }

    @ViewBuilder private var label: some View {
        if stone == .mind || stone == .time {
            VStack(spacing: 4) {
                if stone == .mind { poleLabel }
                jewel
                if stone == .time { poleLabel }
            }
        } else {
            let left = stone == .reality || stone == .soul
            HStack(spacing: 4) {
                if left { sideLabel(left: true) }
                jewel
                if !left { sideLabel(left: false) }
            }
        }
    }

    private var jewel: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
            } else {
                Image(systemName: "diamond.fill").resizable().scaledToFit().foregroundStyle(stone.tint).padding(4)
            }
        }.saturation(state == .dormant ? 0.55 : 1).opacity(state == .dormant ? 0.72 : 1)
            .shadow(color: hovered ? stone.tint.opacity(0.45) : .black.opacity(0.5), radius: hovered ? 6 : 2, y: 1)
            .frame(width: size, height: size)
    }

    private var poleLabel: some View {
        HStack(spacing: 5) {
            Text(stone.roleTitle).font(.headline)
            Text(state.label).font(.caption).foregroundStyle(Color(white: 0.73))
        }.fixedSize().frame(height: 20)
    }

    private func sideLabel(left: Bool) -> some View {
        VStack(alignment: left ? .trailing : .leading, spacing: 2) {
            Text(stone.roleTitle).font(.headline)
            Text(state.label).font(.caption).foregroundStyle(Color(white: 0.73))
        }.frame(width: labelWidth, alignment: left ? .trailing : .leading)
    }
}
