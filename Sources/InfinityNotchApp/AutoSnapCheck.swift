import AppKit
import InfinityCore

extension Delegate {
    /// Auto snap from the records to the saved snapshot, in an isolated folder with development examples (MOCK):
    /// off by default, saves by itself a quiet moment after a turn stops (without a window or sound of its own,
    /// unless the person asked to watch auto snaps), waits when the user goes on, and stops when the setting on
    /// disk is turned off. The quiet moment is shortened for the check.
    func checkAutoSnap() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 125) { fputs("autoSnap: timeout\n", stderr); exit(1) }
        AutoSnapSchedule.settle = 2
        afterStorage { [self] in
            guard model.ready, model.cards.isEmpty, ProcessInfo.processInfo.environment["INOTCH_SUPPORT"] != nil else {
                fputs("autoSnap: start ready=\(model.ready) cards=\(model.cards.count)\n", stderr); exit(1)
            }
            let paths = RuntimePaths()
            let folder = paths.support.appendingPathComponent("MOCK_AutoProject")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let root = folder.resolvingSymlinksInPath().path
            let project = ProjectIdentity.projectId(root: root)
            func setPolicy(auto: Bool?, paused: Bool = false, highOnly: Bool = false) {
                var scope = Policy.Project(root: root)
                scope.autoSnap = auto
                scope.highContextOnly = highOnly
                do { try Policy(paused: paused, projects: [scope]).save(to: paths.policy) } catch { fputs("autoSnap: policy \(error)\n", stderr); exit(1) }
            }
            var counter = 0.0
            func write(_ type: EventType, _ payload: [String: String] = [:], session: String = "MOCK_auto") {
                counter += 1
                let event = CommonEvent(agentType: .claude, sessionId: session, projectId: project, projectRoot: root, eventType: type,
                                        timestamp: Date(), origin: .devMock, sourceName: "개발용 예시(MOCK)",
                                        providerKeys: ["n": String(counter)], payload: payload,
                                        verification: type == .promptSubmitted ? .userStated : (type == .turnStopped ? .agentClaim : .observed))
                guard (try? paths.spool.write(event)) != nil else { fputs("autoSnap: spool\n", stderr); exit(1) }
            }
            func turn(_ text: String) {
                write(.promptSubmitted, ["text": text])
                write(.toolCompleted, ["tool_name": "Bash", "command": "true", "exit_code": "0"])
                write(.turnStopped, ["last_assistant_message": "개발용 예시(MOCK) 완료"])
            }
            Task { @MainActor in
                @MainActor func unsnapped(_ session: String = "MOCK_auto") -> Int {
                    self.model.cards.first { $0.session.sessionId == session }?.session.unsnappedCount ?? -1
                }
                @MainActor func wait(_ what: String, seconds: Double = 12, _ done: @MainActor () -> Bool) async {
                    for _ in 0..<Int(seconds * 10) { if done() { return }; try? await Task.sleep(for: .milliseconds(100)) }
                    fputs("autoSnap: \(what) unsnapped=\(unsnapped()) busy=\(self.model.busy) message=\(self.model.message)\n", stderr); exit(1)
                }
                @MainActor func stays(_ what: String, seconds: Double, _ holds: @MainActor () -> Bool) async {
                    for _ in 0..<Int(seconds * 10) {
                        if !holds() { fputs("autoSnap: \(what) unsnapped=\(unsnapped()) message=\(self.model.message)\n", stderr); exit(1) }
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                }
                let settle = AutoSnapSchedule.settle
                final class Heard { var cues: [String] = [] }
                let heard = Heard()
                self.sounds.playbackAccepted = { cue, _ in heard.cues.append(cue.name) }
                guard self.model.presentation == SnapPresentation() else { fputs("autoSnap: presentation is not the default\n", stderr); exit(1) }

                // 1. Off (the default): a finished turn is received and nothing is saved.
                setPolicy(auto: nil)
                turn("개발용 예시(MOCK) 첫 요청")
                await wait("receive") { !self.model.busy && unsnapped() == 3 }
                await stays("saved although the setting is off", seconds: settle + 2) { unsnapped() == 3 }
                print("offByDefault=true")

                // 2. On: the next finished turn is saved by itself after the quiet moment, with everything before it.
                setPolicy(auto: true)
                var openedByItself = false
                turn("개발용 예시(MOCK) 둘째 요청")
                await wait("receive second") { unsnapped() == 6 }
                await wait("auto snap") {
                    if self.actionWindow != nil { openedByItself = true }
                    return !self.model.busy && unsnapped() == 0 && self.model.sequence == nil
                }
                guard self.model.message.hasPrefix("자동 스냅 · 위키 저장 완료") else {
                    fputs("autoSnap: summary \(self.model.message)\n", stderr); exit(1)
                }
                // As set by default, an auto snap interrupts nothing: no window of its own, no seating or snap sound.
                guard !openedByItself, self.actionWindow == nil, !heard.cues.contains("seated"), !heard.cues.contains("snap") else {
                    fputs("autoSnap: not quiet window=\(openedByItself) heard=\(heard.cues)\n", stderr); exit(1)
                }
                print("savedByItself=true quiet=true message=\(self.model.message.split(separator: "\n").first ?? "")")

                // 2b. The person asks to watch auto snaps too, and turns the sounds off: the scene opens, nothing sounds.
                self.model.setPresentation(SnapPresentation(sounds: false, autoSnapScene: true))
                guard (try? SnapPresentation.load(from: paths.support)) == SnapPresentation(sounds: false, autoSnapScene: true) else {
                    fputs("autoSnap: the setting was not saved\n", stderr); exit(1)
                }
                heard.cues.removeAll()
                var shown = false
                turn("개발용 예시(MOCK) 장면을 보는 자동 스냅")
                await wait("receive with the scene on") { unsnapped() == 3 }
                await wait("auto snap with the scene") {
                    if self.actionWindow != nil { shown = true }
                    return !self.model.busy && unsnapped() == 0 && self.model.sequence == nil
                }
                guard shown, heard.cues.isEmpty else {
                    fputs("autoSnap: scene shown=\(shown) heard with sounds off=\(heard.cues)\n", stderr); exit(1)
                }
                self.model.setPresentation(SnapPresentation())
                await wait("the scene closes") { self.actionWindow == nil }
                print("sceneOnlyWhenAsked=true silentWhenSoundsAreOff=true")

                // 3. The user goes on before the quiet moment passes: not saved until that turn stops too.
                write(.promptSubmitted, ["text": "개발용 예시(MOCK) 셋째 요청"])
                write(.turnStopped, ["last_assistant_message": "개발용 예시(MOCK) 중간 답"])
                write(.promptSubmitted, ["text": "개발용 예시(MOCK) 바로 이어서"])
                await wait("receive third") { unsnapped() == 3 }
                await stays("saved while the user was still going", seconds: settle + 2) { unsnapped() == 3 }
                write(.turnStopped, ["last_assistant_message": "개발용 예시(MOCK) 끝"])
                await wait("auto snap after the last stop") { !self.model.busy && unsnapped() == 0 && self.model.sequence == nil }
                print("waitsWhileTheUserGoesOn=true")

                // 4. Turned off on disk while a session is waiting: it is not saved.
                turn("개발용 예시(MOCK) 넷째 요청")
                await wait("receive fourth") { unsnapped() == 3 }
                setPolicy(auto: nil)
                await stays("saved after the setting was turned off", seconds: settle + 2) { unsnapped() == 3 }
                print("stopsWhenTurnedOff=true")

                // 5. Collection paused: received records are dropped by the receiver in real use; a session that was
                //    already waiting is not saved either.
                setPolicy(auto: true)
                write(.turnStopped, ["last_assistant_message": "개발용 예시(MOCK) 다시 끝"])
                await wait("receive fifth") { unsnapped() == 4 }
                setPolicy(auto: true, paused: true)
                await stays("saved while collection was paused", seconds: settle + 2) { unsnapped() == 4 }
                print("stopsWhilePaused=true")

                // 6. The user is looking at another session: the auto snap saves its own session and leaves the
                //    selection, and the other session's unsaved records, alone.
                setPolicy(auto: true)
                write(.promptSubmitted, ["text": "개발용 예시(MOCK) 다른 세션의 요청"], session: "MOCK_other")
                write(.toolCompleted, ["tool_name": "Bash", "command": "true", "exit_code": "0"], session: "MOCK_other")
                await wait("receive other") { unsnapped("MOCK_other") == 2 }
                guard let other = self.model.cards.first(where: { $0.session.sessionId == "MOCK_other" }) else { exit(1) }
                self.model.selection = other.id
                write(.turnStopped, ["last_assistant_message": "개발용 예시(MOCK) 마지막"])
                await wait("auto snap of the first session") { !self.model.busy && unsnapped() == 0 && self.model.sequence == nil }
                guard self.model.selection == other.id, self.model.current?.id == other.id, unsnapped("MOCK_other") == 2 else {
                    fputs("autoSnap: selection moved to \(self.model.selection ?? "nil") other=\(unsnapped("MOCK_other"))\n", stderr); exit(1)
                }
                print("leavesTheSelectionAlone=true")

                // 7. Nobody is watching (played here without locking the Mac): the session is saved, no snap window
                //    opens, and when the screen comes back the panel says what happened meanwhile.
                ScreenVisibility.simulated = true
                self.refreshScreenVisibility()
                guard self.screenHidden, self.model.screenHidden, self.actionWindow == nil else { fputs("autoSnap: not hidden\n", stderr); exit(1) }
                self.model.message = ""
                turn("개발용 예시(MOCK) 자리를 비운 사이의 요청")
                await wait("receive while away") { unsnapped() == 3 }
                var opened = false
                await wait("auto snap while away") {
                    if self.actionWindow != nil { opened = true }
                    return !self.model.busy && unsnapped() == 0 && self.model.sequence == nil
                }
                guard !opened, self.actionWindow == nil else { fputs("autoSnap: a snap window opened on a hidden screen\n", stderr); exit(1) }
                ScreenVisibility.simulated = false
                self.refreshScreenVisibility()
                let note = "자리를 비운 사이 자동 스냅 1건 · 위키에 저장했습니다."
                guard !self.screenHidden, self.model.awayNotice == note else {
                    fputs("autoSnap: after return notice=\(self.model.awayNotice ?? "nil")\n", stderr); exit(1)
                }
                // A snap right after the return (it clears the status line) does not take the notice away …
                turn("개발용 예시(MOCK) 돌아온 뒤의 요청")
                await wait("receive after return") { unsnapped() == 3 }
                await wait("auto snap after return") { !self.model.busy && unsnapped() == 0 && self.model.sequence == nil }
                guard self.model.awayNotice == note else { fputs("autoSnap: notice lost to a later snap\n", stderr); exit(1) }
                // … it goes once the panel has been opened with it and closed again.
                self.layout(true)
                guard self.model.awayNotice == note else { fputs("autoSnap: notice gone on open\n", stderr); exit(1) }
                try? await Task.sleep(for: .milliseconds(400))
                self.captureVisiblePanel(as: "away-notice.png")
                self.layout(false)
                guard self.model.awayNotice == nil else { fputs("autoSnap: notice kept after it was read\n", stderr); exit(1) }
                self.refreshScreenVisibility(); self.model.reportSnapsWhileAway()
                guard self.model.awayNotice == nil else { fputs("autoSnap: reported twice\n", stderr); exit(1) }
                print("savesQuietlyWhileAwayAndSaysSo=true")
                setPolicy(auto: true, highOnly: true)
                turn("개발용 예시(MOCK) 사용량을 알 수 없는 응답")
                await wait("receive without context") { unsnapped() == 3 }
                await stays("saved without context in high-only mode", seconds: settle + 2) { unsnapped() == 3 }
                print("skipsUnknownContext=true")

                // The real pipe and panel receive only a MOCK sample for this MOCK row.
                // Observe the meter before Stop so no timing assumption about the polling cycle is needed.
                func reading(_ percent: Int) {
                    let json: [String: Any] = ["session_id": "MOCK_auto", "cwd": root,
                                               "context_window": ["used_percentage": percent]]
                    guard let data = try? JSONSerialization.data(withJSONObject: json),
                          let sample = ContextSample.parse(data, agent: .claude, cwd: root,
                              policy: try? Policy.load(from: paths.policy).get(), example: true),
                          ContextPipe.send(sample, support: paths.support) else {
                        fputs("autoSnap: MOCK meter delivery failed\n", stderr); exit(1)
                    }
                }
                @MainActor func gauge() -> Double? {
                    self.model.displayCards.first { $0.session.sessionId == "MOCK_auto" }?.session.contextUsage
                }
                func generationCount() -> Int {
                    let dir = paths.brain.appendingPathComponent("snapshots")
                    guard let folders = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else {
                        fputs("autoSnap: generations unavailable\n", stderr); exit(1)
                    }
                    return folders.filter { !$0.hasPrefix(".") }.count
                }
                let before = generationCount()
                write(.promptSubmitted, ["text": "개발용 예시(MOCK) 89%"])
                await wait("89 prompt") { unsnapped() == 4 }
                reading(89)
                await wait("89 displayed") { gauge() == 89 }
                write(.turnStopped, ["last_assistant_message": "개발용 예시(MOCK) 89% 보류"])
                await wait("89 stop") { unsnapped() == 5 }
                await stays("saved at 89", seconds: settle + 2) { unsnapped() == 5 && generationCount() == before }
                write(.promptSubmitted, ["text": "개발용 예시(MOCK) 90%"])
                await wait("new prompt clears 89") { unsnapped() == 6 && gauge() == nil }
                reading(90)
                await wait("90 displayed") { gauge() == 90 }
                await stays("saved during active turn", seconds: settle + 1) { unsnapped() == 6 }
                write(.turnStopped, ["last_assistant_message": "개발용 예시(MOCK) 90% 저장"])
                await wait("90 stop and verified save") {
                    !self.model.busy && unsnapped() == 0 && self.model.sequence == nil && generationCount() == before + 1
                }
                reading(90)
                await stays("duplicate or wrong session", seconds: settle + 1) {
                    generationCount() == before + 1 && unsnapped("MOCK_other") == 2 && self.model.selection == other.id
                }
                print("contextGate=true unknown=skip 89=skip 90=oneAfterStop")
                print("autoSnap=true")
                exit(0)
            }
        }
    }
}
