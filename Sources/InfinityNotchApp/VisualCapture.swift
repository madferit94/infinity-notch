import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers
import InfinityCore

private let mockLabel = "개발용 예시(MOCK)"
private let captureBackground = Color(red: 0.075, green: 0.078, blue: 0.085)

private struct StoneSheet: View {
    let time: TimeInterval
    let states: [StoneState] = [.dormant, .collecting, .active, .processing, .synced, .error]
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("스톤 상태").font(.title2.weight(.semibold))
                Spacer()
                Text(mockLabel).font(.caption).foregroundStyle(.secondary)
            }
            Grid(alignment: .center, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Color.clear.frame(width: 92, height: 2)
                    ForEach(Stone.allCases) { stone in
                        Text(stone.title).font(.caption).frame(width: 54)
                    }
                }
                ForEach(states, id: \.self) { state in
                    GridRow {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(state.label).font(.callout)
                            Text(state.rawValue.capitalized).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        ForEach(Stone.allCases) { stone in
                            StoneGlyph(stone: stone, state: state, size: 35, time: time)
                        }
                    }
                }
            }
        }.padding(20).background(captureBackground)
    }
}

// The display rectangles are fixtures. The placement calculation and rail are the app's.
private func sampleDisplay(notched: Bool, expanded: Bool = false) -> PanelGeometry {
    let screen = notched ? CGRect(x: 0, y: 0, width: 1728, height: 1117) : CGRect(x: -1920, y: 300, width: 1920, height: 1080)
    return PanelGeometry(screen: screen, inset: notched ? 33 : 0,
                         left: notched ? CGRect(x: 0, y: 1084, width: 771.5, height: 33) : nil,
                         right: notched ? CGRect(x: 956.5, y: 1084, width: 771.5, height: 33) : nil,
                         menuHeight: 24, expanded: expanded)
}

private struct RailSheet: View {
    let states: [StoneState] = [.dormant, .collecting, .active, .processing, .synced, .error]
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("접힌 노치").font(.title2.weight(.semibold))
                Spacer()
                Text(mockLabel).font(.caption).foregroundStyle(.secondary)
            }
            Grid(horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow {
                    Color.clear.frame(width: 68, height: 1)
                    Text("카메라 여백 185pt")
                    Text("가상 노치")
                }.font(.caption)
                ForEach(states, id: \.self) { state in
                    GridRow {
                        Text(state.label).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                        rail(state, notched: true)
                        rail(state, notched: false)
                    }
                }
            }
        }.padding(20).background(captureBackground).environment(\.visualTime, 0.6).environment(\.motionSample, false)
    }

    private func rail(_ state: StoneState, notched: Bool) -> some View {
        let g = sampleDisplay(notched: notched)
        let values = Dictionary(uniqueKeysWithValues: Stone.allCases.map { ($0, state) })
        return StoneRail(states: values, gap: g.gap, height: g.bar)
            .frame(width: g.frame.width).clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

private struct Sample {
    let sequence: SnapSequence
    let states: [Stone: StoneState]
    let time: Double
    let reduced: Bool
    let receipt: String?
    var frame: SnapFrame { sequence.frame(at: time, reduced: reduced) }
    var phase: SnapPhase { frame.phase }
}

private struct StageSample: View {
    let sample: Sample
    var height: CGFloat = 132
    var body: some View {
        VStack(spacing: 2) {
            HStack {
                Text("Quick Snap").font(.system(.caption, design: .monospaced))
                Spacer()
                Text(mockLabel).font(.caption2)
            }.foregroundStyle(.secondary)
            SnapStage(sequence: sample.sequence, states: sample.states, height: height)
        }
        .padding(12).background(captureBackground)
        .environment(\.visualTime, sample.time)
        .environment(\.motionSample, sample.reduced)
    }
}

@MainActor
struct VisualCapture {
    struct Frame: Encodable {
        let file, phase, pose: String
        let time: Double
        let reduced: Bool
        let snapID: String?
        let outcome: String?
    }
    struct Report: Encodable {
        let origin: String
        let loadedResources: [String]
        let participants: [String]
        let frames: [Frame]
        let playbackFrames: [Frame]
        let fullPlayback: [Frame]
        let contactFrames: [Frame]
        let fullSession: String
        let fullParticipants: [String]
        let gauntletPoses: [String]
    }

    private func rendered<V: View>(_ content: V) throws -> CGImage {
        let renderer = ImageRenderer(content: content.environment(\.colorScheme, .dark))
        renderer.scale = 2
        guard let image = renderer.cgImage else { throw CocoaError(.coderInvalidValue) }
        return image
    }

    private func png<V: View>(_ content: V, to file: URL) throws {
        let image = try rendered(content)
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw CocoaError(.coderInvalidValue) }
        try data.write(to: file, options: .withoutOverwriting)
    }

    /// Space the fixture deliveries apart so each corresponding stone can be seen on the actual rail.
    private func notchPlayback(engine: Engine, to output: URL) throws {
        let panel = PanelModel()
        typealias Beat = (label: String, states: [Stone: StoneState], duration: Double)
        func states() -> [Stone: StoneState] {
            Dictionary(uniqueKeysWithValues: Stone.allCases.map { ($0, panel.state(of: $0)) })
        }
        let labels: [EventType: String] = [.sessionStarted: "세션 시작", .promptSubmitted: "결정 입력",
                                          .toolCompleted: "도구 실행 완료", .turnStopped: "응답 종료"]
        var beats: [Beat] = [("이벤트 대기", states(), 0.65)]
        try engine.example {
            var arrivals: [CommonEvent] = []
            let cards = try engine.refresh { arrivals.append($0) }
            guard arrivals.count == 1, let event = arrivals.first, event.origin == .devMock,
                  let card = cards.first(where: { $0.id == event.sessionKey }),
                  let label = labels[event.eventType] else { throw CocoaError(.coderInvalidValue) }
            panel.cards = [card]
            panel.collecting = [card.id: Set(Stone.triggered(by: event))]
            beats.append((label + " · 수집 중", states(), PanelModel.collectionDuration))
            panel.collecting = [:]
            beats.append((label + " · 활성", states(), 0.72))
        }
        guard states().values.allSatisfy({ $0 == .active }) else { throw CocoaError(.coderInvalidValue) }
        beats.append(("여섯 스톤 활성", states(), 1.2))
        let geometry = sampleDisplay(notched: true)
        let url = output.appendingPathComponent("notch-activation.gif")
        let fps = 12.0
        let counts = beats.map { Int(($0.duration * fps).rounded()) }
        guard let gif = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, counts.reduce(0,+), nil)
        else { throw CocoaError(.coderInvalidValue) }
        CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        var index = 0
        for (beat, count) in zip(beats, counts) {
            for _ in 0..<count {
                try autoreleasepool {
                    let view = VStack(spacing: 0) {
                        StoneRail(states: beat.states, gap: geometry.gap, height: geometry.bar)
                            .frame(width: geometry.frame.width).clipShape(RoundedRectangle(cornerRadius: 10))
                        HStack {
                            Text(beat.label).font(.system(size: 12, weight: .medium))
                            Spacer()
                            Text(mockLabel).font(.caption2).foregroundStyle(.secondary)
                        }.padding(.horizontal, 18).frame(height: 38)
                    }.frame(width: geometry.frame.width + 30).background(captureBackground)
                        .environment(\.visualTime, Double(index) / fps).environment(\.motionSample, false)
                    let frame = try rendered(view)
                    let delay = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / fps]]
                    CGImageDestinationAddImage(gif, frame, delay as CFDictionary)
                }
                index += 1
            }
        }
        guard CGImageDestinationFinalize(gif) else { throw CocoaError(.coderInvalidValue) }
    }

    /// The receipt time is fixed for a readable preview. Both poses and particles use the app's SnapStage.
    private func playback(from initial: Sample, to verified: Sample, in output: URL, fullSize: Bool = false) throws -> [Frame] {
        guard initial.sequence.outcome == nil, verified.sequence.outcome == .verified,
              let receiptTime = verified.sequence.finished, let snapID = verified.receipt else {
            throw CocoaError(.coderInvalidValue)
        }
        let filename = fullSize ? "gauntlet-six.gif" : "snap-playback.gif"
        let bytes = NSMutableData()
        let step = 0.05
        let last = Int(ceil((receiptTime + 0.65) / step))
        guard let writer = CGImageDestinationCreateWithData(bytes, UTType.gif.identifier as CFString, last + 1, nil)
        else { throw CocoaError(.coderInvalidValue) }
        var records: [Frame] = []
        for index in 0...last {
            let time = Double(index) * step
            let source = time < receiptTime ? initial : verified
            let sample = Sample(sequence: source.sequence, states: source.states, time: time, reduced: false, receipt: source.receipt)
            let image = try rendered(StageSample(sample: sample, height: fullSize ? 252 : 132).frame(width: fullSize ? 400 : 360))
            let delay = index == last ? 0.8 : step
            let properties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]]
            CGImageDestinationAddImage(writer, image, properties as CFDictionary)
            records.append(Frame(file: filename, phase: sample.phase.rawValue, pose: sample.frame.gauntletPose.rawValue, time: time, reduced: false,
                                 snapID: time < receiptTime ? nil : snapID, outcome: source.sequence.outcome?.rawValue))
        }
        guard CGImageDestinationFinalize(writer), let decoded = CGImageSourceCreateWithData(bytes, nil),
              CGImageSourceGetCount(decoded) == records.count else { throw CocoaError(.coderInvalidValue) }
        try (bytes as Data).write(to: output.appendingPathComponent(filename), options: .withoutOverwriting)
        return records
    }

    /// Use AppKit backing for the live panel's native scroll and button controls.
    /// System controls (buttons, toggles) are AppKit views, which ImageRenderer replaces with a placeholder.
    /// Lay the view out in a real window at its fitting size and read that back instead.
    private func hosted<V: View>(_ content: V, to file: URL) throws {
        let host = NSHostingView(rootView: content.environment(\.colorScheme, .dark))
        let size = host.fittingSize
        let window = NSPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        host.sizingOptions = []
        window.contentView = host
        host.frame.size = size
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw CocoaError(.coderInvalidValue) }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.coderInvalidValue) }
        try data.write(to: file, options: .withoutOverwriting)
    }

    private func panel(_ model: PanelModel, expanded: Bool, notched: Bool = true, to file: URL) throws {
        let geometry = sampleDisplay(notched: notched, expanded: expanded)
        let size = geometry.frame.size
        let host = NSHostingView(rootView: PanelView(model: model, expanded: expanded, gap: geometry.gap, barHeight: geometry.bar)
            .environment(\.visualTime, 0.6).environment(\.motionSample, false))
        let window = NSPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        host.sizingOptions = []
        window.contentView = host
        host.frame.size = size
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw CocoaError(.coderInvalidValue) }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.coderInvalidValue) }
        try data.write(to: file, options: .withoutOverwriting)
    }

    func run(at output: URL) throws {
        let engine = Engine()
        let fm = FileManager.default
        let root = output.standardizedFileURL.resolvingSymlinksInPath().deletingLastPathComponent()
        let brain = engine.paths.brain.standardizedFileURL.resolvingSymlinksInPath()
        let support = engine.paths.support.standardizedFileURL.resolvingSymlinksInPath()
        guard root.lastPathComponent.hasPrefix("visual-"), root.deletingLastPathComponent().lastPathComponent == "build",
              output.lastPathComponent == "frames", brain.path == root.appendingPathComponent("Brain").path,
              support.path == root.appendingPathComponent("Support").path,
              [brain, support, output].allSatisfy({ !fm.fileExists(atPath: $0.path) })
        else { throw CocoaError(.fileWriteFileExists) }
        try fm.createDirectory(at: output, withIntermediateDirectories: false)
        try engine.start()
        guard let ledger = engine.coordinator else { throw CocoaError(.fileReadUnknown) }

        let project = support.appendingPathComponent("MOCK_Project").path
        let id = ProjectIdentity.projectId(root: project)
        var scope = Policy.Project(root: project)
        scope.terminalReadAllowed = true
        try Policy(projects: [scope]).save(to: engine.paths.policy)
        func submit(_ type: EventType, _ payload: [String: String]) throws {
            let event = CommonEvent(agentType: .codex, sessionId: "MOCK_visual", projectId: id,
                                    projectRoot: project, eventType: type, origin: .devMock,
                                    sourceName: mockLabel, payload: payload, verification: type == .promptSubmitted ? .userStated : .observed)
            _ = try engine.paths.spool.write(event)
        }
        try submit(.promptSubmitted, ["text": "[결정 storage] 위키를 로컬에 저장합니다. 이유: 출처 확인"])
        try submit(.toolCompleted, ["tool_name": "Bash", "command": "swift --version", "exit_code": "0"])
        func card(_ session: String = "MOCK_visual") throws -> Engine.Card {
            guard let card = try engine.refresh(received: { _ in }).first(where: { $0.session.sessionId == session }) else { throw CocoaError(.fileReadUnknown) }
            return card
        }
        let initial = try card()
        let model = PanelModel()
        model.ready = true
        model.cards = [initial]
        try panel(model, expanded: true, to: output.appendingPathComponent("panel.png"))
        // Presentation fixture only. Never inject simulated telemetry into the live meter.
        var high = initial.session
        high.contextUsage = 91
        high.contextSource = .codex
        model.cards = [Engine.Card(session: high, source: initial.source, states: initial.states)]
        try panel(model, expanded: true, to: output.appendingPathComponent("panel-context-high.png"))
        model.cards = [initial]
        try panel(model, expanded: false, to: output.appendingPathComponent("notch.png"))

        try panel(model, expanded: false, notched: false, to: output.appendingPathComponent("virtual-notch.png"))
        // The project row of the settings list at the panel's real content width, with every option switched on.
        var row = Policy.Project(root: "/Users/MOCK/workspace/a-project-with-a-rather-long-folder-name/개발용-예시-MOCK")
        row.autoSnap = true
        try hosted(ProjectSettingsRow(model: model, project: row) {}.padding(12).frame(width: 420).background(Color(white: 0.11)),
                   to: output.appendingPathComponent("settings-project-row.png"))
        // A folder that was disconnected but still has records: only export and erase.
        let left = RecordedProject(projectId: "p_mock", root: "/Users/MOCK/workspace/a-project-that-was-disconnected/개발용-예시-MOCK",
                                   snapshots: 3, events: 41)
        try hosted(VStack(alignment: .leading, spacing: 8) {
            Text(UnlistedProjectRow.title).font(.subheadline.weight(.semibold))
            Text(UnlistedProjectRow.note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            UnlistedProjectRow(model: model, item: left)
        }.padding(12).frame(width: 420).background(Color(white: 0.11)), to: output.appendingPathComponent("settings-unlisted-row.png"))
        // The sound and auto-snap-scene switches with their notes, at the same width.
        try hosted(SnapPresentationRows(model: model).padding(12).frame(width: 420).background(Color(white: 0.11)),
                   to: output.appendingPathComponent("settings-presentation.png"))
        try png(RailSheet(), to: output.appendingPathComponent("micro-states.png"))

        model.detail = try engine.sourceDetail(for: initial)
        guard model.detail?.sources.count == 2, model.detail?.handoff == nil,
              model.detail?.sources.allSatisfy({ $0.generation == nil }) == true else { throw CocoaError(.coderInvalidValue) }
        try panel(model, expanded: true, to: output.appendingPathComponent("sources-pending.png"))

        let participants = Stone.allCases.filter { initial.states[$0] == .active }
        var samples: [Sample] = []
        func sequence(_ active: [Stone]) -> SnapSequence {
            SnapSequence(started: 0, session: initial.id, participants: active)
        }
        func sample(_ seq: SnapSequence, _ time: Double, _ states: [Stone: StoneState], reduced: Bool = false, receipt: String? = nil) {
            samples.append(Sample(sequence: seq, states: states, time: time, reduced: reduced, receipt: receipt))
        }
        var success = sequence(participants)
        for t in [0.12, 0.34, 0.85] { sample(success, t, initial.states) }
        let result = try ledger.snap(projectId: id)
        success.finish(result, ledger: ledger, at: 1)
        guard success.outcome == .verified else { throw CocoaError(.coderInvalidValue) }
        let synced = try card()
        model.cards = [synced]
        model.detail = try engine.sourceDetail(for: synced)
        guard model.detail?.handoff?.includesMock == true, model.detail?.sources.count == 2,
              model.detail?.sources.allSatisfy({ $0.state == "verified" }) == true else { throw CocoaError(.coderInvalidValue) }
        try panel(model, expanded: true, to: output.appendingPathComponent("sources-verified.png"))
        for t in [1.04, 1.145, 1.42, 1.94] { sample(success, t, synced.states, receipt: result.snapId) }
        var noop = sequence([])
        noop.finish(try ledger.snap(projectId: id), ledger: ledger, at: 1)
        sample(noop, 1.25, synced.states)
        // The same four-event fixture as the panel button activates all six channels.
        try notchPlayback(engine: engine, to: output)
        let all = try card("MOCK_local")
        let allStones = Stone.allCases.filter { all.states[$0] == .active }
        guard allStones.count == 6 else { throw CocoaError(.coderInvalidValue) }
        let allStart = SnapSequence(started: 0, session: all.id, participants: allStones)
        var allFinish = allStart
        let allResult = try ledger.snap(projectId: id, sessionKeys: [all.id])
        allFinish.finish(allResult, ledger: ledger, at: 1)
        let allSynced = try card("MOCK_local")
        guard allFinish.outcome == .verified, allStones.allSatisfy({ allSynced.states[$0] == .synced })
        else { throw CocoaError(.coderInvalidValue) }
        guard let receipt = allResult.snapId else { throw CocoaError(.coderInvalidValue) }
        var actionReceipt = allStart
        actionReceipt.finish(allResult, ledger: ledger, at: 2.40)
        try DepthCapture.write(to: output, pending: allStart, verified: actionReceipt, states: allSynced.states, partial: synced.states, receipt: receipt)
        let full = Sample(sequence: allFinish, states: allSynced.states, time: 2, reduced: false, receipt: allResult.snapId)
        let four = Sample(sequence: success, states: synced.states, time: 2, reduced: false, receipt: result.snapId)
        for (name, item) in [("gauntlet-six", full), ("gauntlet-four", four)] {
            try png(StageSample(sample: item, height: 340).frame(width: 420), to: output.appendingPathComponent(name + ".png"))
        }
        let fullPlayback = try playback(from: Sample(sequence: allStart, states: all.states, time: 0, reduced: false, receipt: nil),
                                        to: full, in: output, fullSize: true)
        let gesture = [(0.98, "손끝 접촉"), (1.04, "손가락 튕김"), (1.145, "섬광")]
        let strip = HStack(spacing: 1) {
            ForEach(0..<gesture.count, id: \.self) { i in
                let (time, label) = gesture[i]
                let waiting = time < 1
                VStack(spacing: 6) {
                    Text(label).font(.callout)
                    SnapStage(sequence: waiting ? allStart : allFinish, states: waiting ? all.states : allSynced.states, height: 192)
                }.frame(width: 172).padding(6).background(captureBackground)
                    .environment(\.visualTime, time).environment(\.motionSample, false)
            }
        }
        let contactSheet = VStack(alignment: .leading, spacing: 8) {
            Text(mockLabel).font(.caption).foregroundStyle(.secondary)
            strip
        }.padding(10).background(captureBackground)
        try png(contactSheet, to: output.appendingPathComponent("gauntlet-contact.png"))
        let contactFrames = gesture.map { time, _ in
            let seq = time < 1 ? allStart : allFinish
            let frame = seq.frame(at: time, reduced: false)
            return Frame(file: "gauntlet-contact.png", phase: frame.phase.rawValue, pose: frame.gauntletPose.rawValue,
                         time: time, reduced: false, snapID: time < 1 ? nil : allResult.snapId, outcome: seq.outcome?.rawValue)
        }
        try submit(.sessionStarted, [:])
        let retry = try card()
        ledger.hooks.fault = { if $0 == .prepareMidWrite { throw POSIXError(.ENOSPC) } }
        let failedResult = try ledger.snap(projectId: id)
        ledger.hooks.fault = nil
        var failed = sequence([.space])
        failed.finish(failedResult, ledger: ledger, at: 1)
        sample(failed, 1.25, retry.states, receipt: failedResult.snapId)
        try submit(.turnStopped, [:])
        let changed = try card()
        try Data("개발용 예시(MOCK) 외부 편집".utf8).write(to: brain.appendingPathComponent("wiki/index.md"))
        let conflict = try ledger.snap(projectId: id)
        var attention = sequence(Stone.allCases.filter { changed.states[$0] == .active })
        attention.finish(conflict, ledger: ledger, at: 1)
        sample(attention, 1.25, try card().states, receipt: conflict.snapId)
        guard noop.outcome == .noop, failed.outcome == .failed, attention.outcome == .needsAttention else {
            throw CocoaError(.coderInvalidValue)
        }
        sample(sequence(participants), 0.6, initial.states, reduced: true)
        sample(success, 1.145, synced.states, reduced: true, receipt: result.snapId)
        var records: [Frame] = []
        for item in samples {
            let name = (item.reduced ? "reduced-" : "snap-") + item.phase.rawValue + ".png"
            try png(StageSample(sample: item).frame(width: 360), to: output.appendingPathComponent(name))
            records.append(Frame(file: name, phase: item.phase.rawValue, pose: item.frame.gauntletPose.rawValue, time: item.time, reduced: item.reduced,
                                 snapID: item.receipt, outcome: item.sequence.outcome?.rawValue))
        }
        let sheet = VStack(alignment: .leading, spacing: 10) {
            Text("Quick Snap").font(.title2.weight(.semibold))
            Grid(horizontalSpacing: 2, verticalSpacing: 2) {
                ForEach(0..<5, id: \.self) { row in
                    GridRow {
                        StageSample(sample: samples[row*2]).frame(width: 310)
                        StageSample(sample: samples[row*2+1]).frame(width: 310)
                    }
                }
            }
        }.padding(16).background(Color(white: 0.12))
        try png(sheet, to: output.appendingPathComponent("snap-sequence.png"))
        for reduced in [false, true] {
            for (i,t) in [0.25, 1.3].enumerated() {
                let name = (reduced ? "reduced-stones" : "stones") + (i == 0 ? "" : "-later") + ".png"
                try png(StoneSheet(time: t).environment(\.motionSample, reduced), to: output.appendingPathComponent(name))
            }
        }
        let start = Sample(sequence: sequence(participants), states: initial.states, time: 0, reduced: false, receipt: nil)
        let end = Sample(sequence: success, states: synced.states, time: 2, reduced: false, receipt: result.snapId)
        let playbackFrames = try playback(from: start, to: end, in: output)
        let resources = Stone.allCases.flatMap { [$0.assetStem, $0.assetStem+"-micro"] }
            + ["pose-rest","pose-receive","pose-hold","pose-release","second-brain@2x"]
        let report = Report(origin: mockLabel, loadedResources: resources.filter { Bundle.main.image(forResource: $0) != nil },
                            participants: participants.map(\.rawValue), frames: records, playbackFrames: playbackFrames, fullPlayback: fullPlayback, contactFrames: contactFrames,
                            fullSession: all.id, fullParticipants: allStones.map(\.rawValue), gauntletPoses: GauntletArt.poses.keys.sorted())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: output.appendingPathComponent("frames.json"), options: .withoutOverwriting)
    }
}
