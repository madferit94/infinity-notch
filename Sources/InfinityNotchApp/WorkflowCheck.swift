import AppKit
import SwiftUI
import InfinityCore

extension Delegate {
    /// A control of the panel by its accessibility identifier, once it is there.
    @MainActor func control(_ id: String) async throws -> NSObject {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if let node = panel.diagnosticControl(id) { return node }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw NSError(domain: "PanelControlMissing/" + id, code: 1)
    }
    /// Presses it the way assistive software would.
    @MainActor func press(_ id: String) async throws {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            let node: AnyObject = try await control(id)
            if node.isAccessibilityEnabled?() == true && node.accessibilityPerformPress?() == true { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw NSError(domain: "PanelControlNotPressed/" + id, code: 1)
    }

    @MainActor private func noticeFits() -> Bool {
        guard let host = panel.contentView else { return false }
        host.layoutSubtreeIfNeeded()
        func locate(_ key: String, in view: NSView) -> NSView? {
            if view.identifier?.rawValue == "notice-probe-" + key { return view }
            for child in view.subviews {
                if let found = locate(key, in: child) { return found }
            }
            return nil
        }
        guard let below = locate("below", in: host) else { return false }
        // 창 기준 좌표의 y 값은 아래에서 위로 증가한다.
        var previous = host.convert(host.bounds, to: nil).maxY
        let bottom = below.convert(below.bounds, to: nil).maxY
        for (i, text) in CollectionNotice.lines.enumerated() {
            guard let view = locate(String(i), in: host) else { return false }
            let frame = view.convert(view.bounds, to: nil)
            let expected = NSHostingView(rootView: Text(text).font(.caption)
                .fixedSize(horizontal: false, vertical: true).frame(width: frame.width)).fittingSize.height
            print("noticeLine=\(i) height=\(frame.height) required=\(expected) visible=\(view.visibleRect.height)")
            guard frame.width > 0, frame.height >= expected - 1, expected > 0,
                  view.visibleRect.insetBy(dx: -1, dy: -1).contains(view.bounds),
                  frame.maxY <= previous + 1, frame.minY >= bottom - 1 else { return false }
            previous = frame.minY
        }
        return true
    }

    /// 프로젝트가 하나도 없는 첫 실행의 설정 화면: 수집 안내의 모든 줄이 있고, 화면 사본을 남긴다.
    func checkFirstRun() {
        afterStorage { [self] in
            guard model.ready, model.policy.projects.isEmpty, model.cards.isEmpty else {
                fputs("firstRunFixtureFailed ready=\(model.ready) projects=\(model.policy.projects.count)\n", stderr)
                exit(1)
            }
            layout(true)
            Task { @MainActor in
                do {
                    try await press("panel-settings")
                    _ = try await control("collection-notice")
                    try await Task.sleep(for: .milliseconds(250))
                    captureVisiblePanel(as: "first-run-notice.png")
                    guard noticeFits() else { print("firstRunClipped=true"); exit(1) }
                    print("firstRunLayout=true")
                    print("firstRunNotice=\(CollectionNotice.lines.count)")
                    exit(0)
                } catch {
                    fputs("firstRunCheckFailed=\(error)\n", stderr)
                    exit(1)
                }
            }
        }
    }

    func checkCompactSupport() {
        afterStorage { [self] in
            guard model.ready, model.cards.count > 1, model.cards.allSatisfy({ $0.session.hasMockEvents }),
                  model.cards.contains(where: { $0.session.unsnappedCount > 0 }) else {
                fputs("compactSupportFixtureFailed ready=\(model.ready) cards=\(model.cards.count) unsnapped=\(model.cards.map(\.session.unsnappedCount))\n", stderr)
                exit(1)
            }
            layout(true)
            Task { @MainActor in
                do {
                    try await press("panel-settings")
                    try await press("compact-support-toggle")
                    let notice: AnyObject = try await control("compact-unsupported")
                    let text = [notice.accessibilityLabel?(), notice.accessibilityValue?(), notice.accessibilityTitle?()]
                    guard text.contains("Compact Snap · 미지원"),
                          model.sequence == nil, actionWindow == nil, !panel.isKeyWindow else {
                        throw NSError(domain: "CompactSupportNotice/\(text)/key=\(panel.isKeyWindow)", code: 1)
                    }
                    // The list scrolls the answer into view a moment after it opens.
                    try await Task.sleep(for: .milliseconds(250))
                    captureVisiblePanel(as: "compact-unsupported.png")
                    try await press("compact-support-toggle")
                    try await Task.sleep(for: .milliseconds(140))
                    guard panel.diagnosticControl("compact-unsupported") == nil,
                          !panel.isKeyWindow, focusLeftAlone
                    else { throw NSError(domain: "CompactSupportDismiss/noticeGone=\(panel.diagnosticControl("compact-unsupported") == nil)/key=\(panel.isKeyWindow)/focusLeftAlone=\(focusLeftAlone)", code: 1) }
                    print("compactUnsupported=true · 개발용 예시(MOCK)")
                    exit(0)
                } catch {
                    fputs("compactSupportCheckFailed=\(error)\n", stderr)
                    exit(1)
                }
            }
        }
    }

    /// Play the local files once using real UI, audio and storage code with isolated synthetic inputs.
    func auditionSounds() {
        Task { @MainActor in
            func storageSettled() async {
                await withCheckedContinuation { continuation in
                    afterStorage { continuation.resume() }
                }
            }
            await storageSettled()
            guard model.ready, model.cards.isEmpty else { exit(1) }
            let epoch = ProcessInfo.processInfo.systemUptime
            var started: [LocalCuePlayer.Cue] = []
            var completed: [LocalCuePlayer.Cue] = []
            var targets: [LocalCuePlayer.Cue: TimeInterval] = [:]
            var receipt: SnapSequence?
            let capture = CommandLine.arguments.contains("--audition-frames")
            let frames = RuntimePaths().support.deletingLastPathComponent().appendingPathComponent("frames")
            let recorder = capture ? Task { @MainActor in
                do { try FileManager.default.createDirectory(at: frames, withIntermediateDirectories: false) } catch { exit(1) }
                var index = 0
                while !Task.isCancelled {
                    let time = ProcessInfo.processInfo.systemUptime - epoch
                    let window = actionWindow?.panel ?? panel
                    let name = String(format: "frames/%04d-%@-%.4f.png", index, actionWindow == nil ? "rail" : "action", time)
                    do { try captureAppWindow(window, name: name) } catch { exit(1) }
                    index += 1
                    try await Task.sleep(for: .milliseconds(60))
                }
            } : nil
            sounds.playbackAccepted = { [self] cue, target in
                if cue == .snap {
                    guard let sequence = model.sequence ?? receipt,
                          let release = sequence.snapSoundTime(reducedMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion),
                          let seat = targets[.seated], target >= release,
                          target + 0.025 >= seat + sequence.seatingSoundDuration else { exit(1) }
                }
                started.append(cue)
                targets[cue] = target
                print(String(format: "audio=%@ %.4f", cue.name, target - epoch))
            }
            sounds.didFinish = { cue, success in
                guard success else { exit(1) }
                completed.append(cue)
                print("audioFinish=\(cue.name)")
            }
            let steps: [(EventType, [String:String], [Stone])] = [
                (.sessionStarted, [:], [.space]),
                (.promptSubmitted, ["text":"개발용 예시(MOCK)"], [.soul]),
                (.toolStarted, ["tool_name":"Read"], [.power]),
                (.toolCompleted, ["tool_name":"Read", "exit_code":"0"], [.reality]),
                (.turnStopped, ["last_assistant_message":"개발용 예시(MOCK) 완료"], [.mind,.time])
            ]
            try await Task.sleep(for: .milliseconds(350))
            for (type, payload, stones) in steps {
                let prior = started.count
                await storageSettled()
                model.run { engine in
                    let root = engine.paths.support.appendingPathComponent("MOCK_Project").path
                    let event = CommonEvent(agentType: .codex, sessionId: "MOCK_seating", projectId: ProjectIdentity.projectId(root: root),
                                            projectRoot: root, eventType: type, origin: .devMock, sourceName: "개발용 예시(MOCK)",
                                            payload: payload, verification: .observed)
                    _ = try engine.paths.spool.write(event)
                    return nil
                }
                await storageSettled()
                guard Array(started.dropFirst(prior)) == stones.map(LocalCuePlayer.Cue.activation) else { exit(1) }
                try await Task.sleep(for: .milliseconds(500))
            }
            let activationCues = Set(Stone.allCases.map(LocalCuePlayer.Cue.activation))
            let deadline = Date().addingTimeInterval(7)
            while completed.count < 6 && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
            guard started.count == 6, Set(completed) == activationCues else { exit(1) }
            guard let card = model.current else { exit(1) }
            await storageSettled()
            model.run { engine in
                let s = card.session
                let repeatEvent = CommonEvent(agentType: s.agentType, sessionId: s.sessionId, projectId: s.projectId,
                    projectRoot: s.projectRoot, eventType: .toolStarted, origin: .devMock, sourceName: "개발용 예시(MOCK)",
                    payload: ["tool_name":"Read"], verification: .observed)
                _ = try engine.paths.spool.write(repeatEvent)
                return nil
            }
            await storageSettled()
            // 효과음이 늘지 않은 것만으로는 입력이 실제 처리됐다는 증거가 되지 않는다.
            guard started.count == 6, model.current?.id == card.id,
                  model.current?.session.unsnappedCount == card.session.unsnappedCount + 1 else { exit(1) }
            print("repeatInputRecorded=true")
            model.snap()
            await storageSettled()
            receipt = model.sequence
            guard let release = receipt?.snapSoundTime(reducedMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) else { exit(1) }
            try await Task.sleep(for: .seconds(max(0, release + 0.45 - ProcessInfo.processInfo.systemUptime)))
            guard let playback = sounds.elapsedPlayback(of: .snap), playback > 0 else { exit(1) }
            print(String(format: "snapPlayerClockOffsetMs=%.1f", (ProcessInfo.processInfo.systemUptime - playback - release)*1000))
            try await Task.sleep(for: .seconds(2))
            recorder?.cancel()
            guard Array(started.suffix(2)) == [.seated,.snap], completed.count == 8,
                  Set(completed) == activationCues.union([.seated,.snap]) else { exit(1) }
            model.snap()
            await storageSettled()
            guard model.sequence?.outcome == .noop else { exit(1) }
            try await Task.sleep(for: .seconds(1.3))
            guard started.count == 8 else { exit(1) }
            print("verifiedAudioAudition=true · 개발용 예시(MOCK)")
            exit(0)
        }
    }

    func checkLiveWorkflow() {
        afterStorage { [self] in
            guard model.ready, model.cards.isEmpty else { exit(1) }
            // Optional: record the out-of-panel gesture for partial gauntlets (development examples only).
            if CommandLine.arguments.contains("--audition-frames") {
                let frames = RuntimePaths().support.deletingLastPathComponent().appendingPathComponent("frames")
                do { try FileManager.default.createDirectory(at: frames, withIntermediateDirectories: false) } catch { exit(1) }
                let epoch = ProcessInfo.processInfo.systemUptime
                Task { @MainActor in
                    var index = 0
                    while true {
                        if let window = actionWindow?.panel {
                            let name = String(format: "frames/%04d-action-%.4f.png", index, ProcessInfo.processInfo.systemUptime - epoch)
                            do { try captureAppWindow(window, name: name) } catch { exit(1) }
                            index += 1
                        }
                        try await Task.sleep(for: .milliseconds(60))
                    }
                }
            }
            model.setDisplays(.all)
            model.setSnapSize(SnapActionSize(640))
            guard model.displays == .all else { exit(1) }
            let project = RuntimePaths().support.appendingPathComponent("MOCK_project").path
            model.updatePolicy {
                var scope = Policy.Project(root: project)
                scope.terminalReadAllowed = true
                $0.projects = [scope]
            }
            let deadline = Date().addingTimeInterval(30)
            func waitForDelivery() {
                if !model.busy && model.collecting.isEmpty && model.cards.count == 2 && model.cards.allSatisfy({ $0.session.unsnappedCount == 1 && $0.session.hasMockEvents }) {
                    snapExample(.codex) { self.snapExample(.claude) { print("liveMockWorkflow=true"); exit(0) } }
                } else if Date() < deadline {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { waitForDelivery() }
                } else { exit(1) }
            }
            waitForDelivery()
        }
    }

    private func snapExample(_ agent: AgentType, then next: @escaping () -> Void) {
        guard let card = model.cards.first(where: { $0.session.agentType == agent }) else { exit(1) }
        model.selection = card.id
        let expectedPower: StoneState = agent == .claude ? .active : .dormant
        guard model.state(of: .soul) == .active && model.state(of: .power) == expectedPower else { exit(1) }
        model.snap()
        afterStorage { [self] in
            guard model.state(of: .soul) == .synced else { exit(1) }
            // While recording, let each gesture finish before the next step.
            let linger = CommandLine.arguments.contains("--audition-frames") ? 5.0 : 0
            DispatchQueue.main.asyncAfter(deadline: .now() + linger) { next() }
        }
    }

    func checkReopenedWorkflow() {
        afterStorage { [self] in
            guard model.ready, model.displays == .all, model.snapSize.points == 640, model.cards.count == 2, let card = model.current,
                  model.cards.allSatisfy({ $0.session.hasMockEvents && $0.session.unsnappedCount == 0 }) else { exit(1) }
            let board = NSPasteboard.withUniqueName()
            model.showSources(card)
            afterStorage { [self] in
                guard let detail = model.detail, detail.sources.count == 1, let source = detail.sources.first,
                      source.state == "verified",
                      let handoff = detail.handoff, handoff.includesMock else { exit(1) }
                Task { @MainActor in
                    guard let location = try? await model.locateSource(source), location.line == 1,
                          location.file == source.rawFile(in: RuntimePaths().brain) else { exit(1) }
                    print("reopenedMockSourceLine=\(location.line)")
                    do { try await checkHandoffButton(card, detail: detail, handoff: handoff, board: board) }
                    catch { fputs("handoffButtonFailed=\(error)\n", stderr); exit(1) }
                    board.releaseGlobally()
                    print("reopenedMockHandoff=true")
                    exit(0)
                }
            }
        }
    }

    @MainActor private func checkHandoffButton(_ card: Engine.Card, detail: PanelModel.Detail,
                                               handoff: VerifiedHandoff, board: NSPasteboard) async throws {
        let paths = RuntimePaths(), original = try Policy.current(at: paths.policy)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 480), styleMask: [.titled],
                              backing: .buffered, defer: false)
        // Keep the originally enabled view open to check a policy change between display and press.
        window.contentView = NSHostingView(rootView: SourcesView(model: model, card: card, detail: detail, handoffBoard: board))
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(250))
        func press() async throws {
            guard let button = window.diagnosticControl("copy-project-handoff") as AnyObject?,
                  button.accessibilityPerformPress?() == true else { throw CocoaError(.validationMissingMandatoryProperty) }
            try await Task.sleep(for: .milliseconds(80))
            await withCheckedContinuation { continuation in afterStorage { continuation.resume() } }
        }
        try await press()
        guard let helper = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("inotch"),
              let command = board.string(forType: .string), command == handoff.command(helper: helper.path, paths: paths)
        else { throw ContextError.invalid }
        try Data(command.utf8).write(to: paths.support.deletingLastPathComponent().appendingPathComponent("clipboard-command.txt"),
                                     options: .withoutOverwriting)
        for mode in ["exclude", "metadata", "readOff"] {
            var policy = original
            switch mode {
            case "exclude": policy.sessionsDeny = ["codex:MOCK_codex"]
            case "metadata": policy.projects[0].textMode = .metadataOnly
            default: policy.projects[0].terminalReadAllowed = false
            }
            try policy.save(to: paths.policy)
            board.clearContents(); board.setString("MOCK sentinel", forType: .string)
            try await press()
            guard board.string(forType: .string) == "MOCK sentinel", model.message == Engine.handoffDenied,
                  model.detail?.handoff == nil else { throw ContextError.integrity }
            print("handoffButtonBlocked=\(mode)")
        }
        try original.save(to: paths.policy)
    }
}

extension Delegate {
    /// Exercise the live spool while the user reads a session's sources.
    func checkOpenSourceUpdates(_ original: Engine.Card) {
        model.selection = nil
        model.showSources(original)
        afterStorage { [self] in
            guard model.detail?.session == original.id, model.selection == original.id else { exit(1) }
            let paths = RuntimePaths()
            let first = original.session
            let otherRoot = paths.support.appendingPathComponent("MOCK_Archive").path
            let newFirst = CommonEvent(agentType: .codex, sessionId: first.sessionId, projectId: first.projectId,
                projectRoot: first.projectRoot, eventType: .promptSubmitted, origin: .devMock,
                sourceName: "개발용 예시(MOCK)", payload: ["text": "출처 확인 결과를 위키에 추가합니다."], verification: .userStated)
            let newOther = CommonEvent(agentType: .codex, sessionId: "MOCK_archive", projectId: ProjectIdentity.projectId(root: otherRoot),
                projectRoot: otherRoot, eventType: .promptSubmitted, timestamp: newFirst.timestamp.addingTimeInterval(0.01), origin: .devMock,
                sourceName: "개발용 예시(MOCK)", payload: ["text": "별도 프로젝트의 작업 기록입니다."], verification: .userStated)
            do {
                // Rows are shown only for allowed projects; register the second example project first.
                try Policy.update(at: paths.policy) { $0.projects.append(Policy.Project(root: otherRoot)) }
                _ = try paths.spool.write(newFirst)
                _ = try paths.spool.write(newOther)
            } catch { exit(1) }
            let deadline = ProcessInfo.processInfo.systemUptime + 10
            func waitForArrival() {
                if !model.busy, model.cards.count == 2, let latest = model.cards.first, latest.id != original.id {
                    guard model.current?.id == original.id, let detail = model.detail, detail.session == original.id,
                          model.sequence?.outcome != .noop, detail.sources.count == 5, detail.sources.first?.id == newFirst.deliveryId,
                          detail.sources.first?.state == nil, detail.sources.dropFirst().allSatisfy({ $0.state == "verified" }),
                          latest.session.unsnappedCount == 1 else { exit(1) }
                    captureVisiblePanel(as: "sources-updated-window.png")
                    model.detail = nil
                    captureVisiblePanel(as: "sessions-window.png")
                    model.snap()
                    afterStorage { [self] in
                        guard model.sequence?.outcome == .verified, model.current?.id == original.id,
                              model.current?.session.unsnappedCount == 0,
                              model.cards.first(where: { $0.id == latest.id })?.session.unsnappedCount == 1 else { exit(1) }
                        print("checkSelectedSourceUpdates=true")
                        exit(0)
                    }
                } else if ProcessInfo.processInfo.systemUptime < deadline {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { waitForArrival() }
                } else { exit(1) }
            }
            model.poll()
            waitForArrival()
        }
    }
}

extension Delegate {
    func checkSessionDashboard() {
        let paths = RuntimePaths()
        afterStorage { [self] in
            let folders = ["Notch", "Portfolio"].map { paths.support.appendingPathComponent($0).path }
            guard model.ready, model.cards.isEmpty else { exit(1) }
            model.updatePolicy { $0.projects = folders.map { Policy.Project(root: $0) } }
            let deadline = Date().addingTimeInterval(25)
            func waitForCards() {
                if !model.busy, model.cards.reduce(0, { $0 + $1.session.unsnappedCount }) == 12 {
                    let dashboard = model.dashboard
                    guard model.showsSessionRail, dashboard.ongoing.count == 6,
                          dashboard.ongoing.first?.session.status == .waitingApproval,
                          Set(dashboard.ongoing.map { $0.session.number }).count == 6,
                          let project = dashboard.projects.first(where: { $0.title == "Notch" }),
                          Set(project.cards.map { $0.session.agentType }) == [.codex,.claude,.antigravity,.hermes],
                          project.cards.filter({ $0.session.viaPaseo }).map({ $0.session.agentType }) == [.claude],
                          project.cards.count == 4, dashboard.projects.count == 2 else { exit(1) }
                    layout(false)
                    guard !panel.isKeyWindow else { exit(1) }
                    do { try captureAppWindow(panel, name: "sessions-rail.png") } catch { exit(1) }
                    layout(true)
                    model.selection = nil
                    let input = dashboard.attention.first { $0.status == .waitingInput }?.keys ?? []
                    guard input.count >= 2, Set(input) == Set(dashboard.ongoing.filter { $0.session.status == .waitingInput }.map(\.id)),
                          model.nextSession(needing: .waitingApproval) == dashboard.ongoing.first?.id,
                          model.nextSession(needing: .error) == nil else { exit(1) }
                    for key in input + [input[0]] {
                        guard model.nextSession(needing: .waitingInput) == key, model.current?.id == key else { exit(1) }
                    }
                    guard model.nextSession(needing: .waitingApproval) == dashboard.ongoing.first?.id,
                          model.sequence == nil, !panel.isKeyWindow else { exit(1) }
                    print("attentionNavigation=true")
                    captureVisiblePanel(as: "session-projects.png")
                    model.snapProject(project.id)
                    afterStorage { [self] in
                        guard model.sequence?.outcome == .verified,
                              model.cards.allSatisfy({ $0.session.unsnappedCount == ($0.session.projectId == project.id ? 0 : 2) })
                        else { exit(1) }
                        print("multiSessionProjectSnap=true")
                        model.settings = true
                        model.showReception = true
                        model.loadPolicy()
                        afterStorage { [self] in
                            guard let report = model.reception, report.pending == 0,
                                  report.lines(for: folders[0]).count == 5,
                                  report.lines(for: folders[1]).count == 3,
                                  report.receipts.allSatisfy({ $0.origin == .devMock && $0.lastReceived != nil }),
                                  report.drops == ["Codex · 개발용 예시(MOCK) · 프로젝트 미허용 1건"] else { exit(1) }
                            layout(true)
                            captureVisiblePanel(as: "reception-settings.png")
                            print("receptionSettings=true")
                            exit(0)
                        }
                    }
                } else if Date() < deadline {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { waitForCards() }
                } else { exit(1) }
            }
            waitForCards()
        }
    }
}
