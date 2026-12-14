import SwiftUI
import ImageIO
import InfinityCore

/// Normalized bounds come from the same orthographic camera that exposed the metal plates.
struct GauntletArt {
    let empty: NSImage
    let gems: [Stone: CGImage]
    let settings: [Stone: CGRect]

    static let poses: [String: Self] = {
        guard let root = Bundle.main.resourceURL?.appendingPathComponent("GauntletArt"),
              let data = try? Data(contentsOf: root.appendingPathComponent("sockets.json")),
              let map = try? JSONDecoder().decode([String: [String: [Double]]].self, from: data) else { return [:] }
        var result: [String: Self] = [:]
        for (name, values) in map {
            guard let base = NSImage(contentsOf: root.appendingPathComponent(name + "-empty.png")),
                  let source = CGImageSourceCreateWithURL(root.appendingPathComponent(name + "-set.png") as CFURL, nil),
                  let exposure = CGImageSourceCreateImageAtIndex(source, 0, nil) else { continue }
            let w = CGFloat(exposure.width), h = CGFloat(exposure.height)
            var gems: [Stone: CGImage] = [:]
            var settings: [Stone: CGRect] = [:]
            for stone in Stone.allCases {
                guard let v = values[stone.rawValue], v.count == 4, v.allSatisfy(\.isFinite),
                      v[0] >= 0, v[1] >= 0, v[2] > 0, v[3] > 0, v[0]+v[2] <= 1, v[1]+v[3] <= 1 else { continue }
                let pixels = CGRect(x: v[0]*w, y: v[1]*h, width: v[2]*w, height: v[3]*h).integral
                guard let crop = exposure.cropping(to: pixels) else { continue }
                gems[stone] = crop
                settings[stone] = CGRect(x: pixels.minX/w, y: pixels.minY/h, width: pixels.width/w, height: pixels.height/h)
            }
            if settings.count == Stone.allCases.count {
                result[name] = Self(empty: base, gems: gems, settings: settings)
            }
        }
        return result
    }()

    /// Orthographic projection of the touching thumb and middle fingertip in the hold pose.
    static let fingerContact: CGPoint = {
        guard let file = Bundle.main.url(forResource: "gesture", withExtension: "json", subdirectory: "GauntletArt"),
              let data = try? Data(contentsOf: file),
              let map = try? JSONDecoder().decode([String: [Double]].self, from: data),
              let v = map["fingerContact"], v.count == 2, v.allSatisfy({ (0...1).contains($0) })
        else { return CGPoint(x: 0.67, y: 0.28) }
        return CGPoint(x: v[0], y: v[1])
    }()

    // Align the six gems to the dorsal side of the upright fallback hand.
    static func fallbackSetting(_ stone: Stone) -> CGRect {
        let center: CGPoint
        switch stone {
        case .soul: center = CGPoint(x: 0.18, y: 0.54)
        case .reality: center = CGPoint(x: 0.32, y: 0.47)
        case .space: center = CGPoint(x: 0.45, y: 0.43)
        case .power: center = CGPoint(x: 0.59, y: 0.46)
        case .time: center = CGPoint(x: 0.75, y: 0.55)
        case .mind: center = CGPoint(x: 0.49, y: 0.69)
        }
        let diameter = stone == .mind ? 0.15 : 0.087
        return CGRect(x: center.x-diameter/2, y: center.y-diameter/2, width: diameter, height: diameter)
    }
}

/// Full-height inspection inside the same nonactivating panel. Preview never calls snap().
struct GauntletInspection: View {
    @ObservedObject var model: PanelModel
    @State private var yaw: Float = 0
    @State private var pitch: Float = 0
    @GestureState private var drag = CGSize.zero
    private var preview: Bool { model.gauntletPage == .allStones }

    var body: some View {
        VStack(spacing: 7) {
            HStack {
                Button { model.gauntletPage = nil } label: {
                    Label("건틀렛", systemImage: "chevron.left")
                }.buttonStyle(.plain).font(.headline).accessibilityLabel("세션으로 돌아가기")
                Spacer()
                Button(preview ? "현재 세션 보기" : "전체 장착 미리보기") { model.gauntletPage = preview ? .session : .allStones }
                    .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
            }
            GeometryReader { size in
                let current = model.current
                let states = Dictionary(uniqueKeysWithValues: Stone.allCases.map { ($0, preview ? StoneState.synced : model.state(of: $0)) })
                LiveGauntlet(sequence: !preview && model.sequence?.session == current?.id ? model.sequence : nil,
                          states: states, height: size.size.height,
                          yaw: yaw + Float(drag.width)*0.012, pitch: max(-1.15,min(1.15,pitch+Float(drag.height)*0.009)))
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 2)
                        .updating($drag) { value, state, _ in state = value.translation }
                        .onEnded { value in
                            yaw = (yaw+Float(value.translation.width)*0.012).truncatingRemainder(dividingBy: 2 * .pi)
                            pitch = max(-1.15,min(1.15,pitch+Float(value.translation.height)*0.009))
                        })
                    .onTapGesture(count: 2) { yaw = 0; pitch = 0 }
                    .help("드래그해서 돌리기 · 두 번 클릭해서 정면 보기")
                    .accessibilityAdjustableAction { direction in yaw += direction == .increment ? 0.30 : -0.30 }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(preview ? "전체 장착 미리보기, 스톤 여섯 개" :
                        Stone.allCases.map { "\($0.title) \(states[$0]?.label ?? "")" }.joined(separator: ", "))
            }
            SnapSizeControl(model: model)
            Divider()
            HStack {
                if preview {
                    Text("여섯 스톤 장착 미리보기").font(.caption)
                } else {
                    if model.current?.session.hasMockEvents == true { Text("개발용 예시(MOCK)").font(.caption) }
                    Spacer()
                    Button { model.snap() } label: {
                        Label(model.processing ? "저장 중…" : "Quick Snap", systemImage: "bolt.fill")
                    }.disabled(!model.ready || model.busy || model.current == nil)
                }
            }.frame(minHeight: 26)
        }.padding(.horizontal, 16).padding(.vertical, 12)
    }
}
