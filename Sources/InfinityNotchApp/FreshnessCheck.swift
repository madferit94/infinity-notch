import AppKit
import InfinityCore

extension Delegate {
    /// Development example (MOCK): a hook-observed session that goes silent is shown as "확인 불가", and becomes
    /// live again when a new event arrives. Driven by scripts/check-freshness.py (INOTCH_STALE_RUNNING=6).
    func checkFreshness() {
        let paths = RuntimePaths()
        afterStorage { [self] in
            let folder = paths.support.appendingPathComponent("Notch").path
            guard model.ready, model.cards.isEmpty else { freshFail("not-empty") }
            model.updatePolicy { policy in
                var project = Policy.Project(root: folder)
                project.wiki = false
                policy.projects = [project]
            }
            let deadline = Date().addingTimeInterval(45)
            func row() -> SessionInfo? { model.displayCards.first { $0.id == "codex:MOCK-quiet" }?.session }
            func marker(_ name: String) {
                FileManager.default.createFile(atPath: paths.support.appendingPathComponent(name).path, contents: Data())
            }
            func wait(_ label: String, _ condition: @escaping () -> Bool, then: @escaping () -> Void) {
                if condition() { then() }
                else if Date() < deadline { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { wait(label, condition, then: then) } }
                else { freshFail(label + "-timeout status=\(String(describing: row()?.status)) unconfirmed=\(String(describing: row()?.unconfirmed))") }
            }
            // 외부 정책 변경 직후 이전 화면에서 저장하는 경우도 검증한다.
            func checkRevocation() {
                guard paths.support.deletingLastPathComponent().lastPathComponent.hasPrefix("freshness-"),
                      paths.support.deletingLastPathComponent() == paths.brain.deletingLastPathComponent()
                else { freshFail("격리 경로") }
                model.updatePolicy { $0.projects[0].wiki = true }
                wait("쓰기 허용", { !self.model.busy && self.model.policy.projects.first?.wikiEnabled == true }) {
                    let event = CommonEvent(agentType: .codex, sessionId: "MOCK-quiet",
                        projectId: ProjectIdentity.projectId(root: folder), projectRoot: folder,
                        eventType: .promptSubmitted, origin: .devMock, sourceName: "MOCK",
                        payload: ["text":"MOCK-PRIVATE"], verification: .userStated)
                    do { _ = try paths.spool.write(event) } catch { self.freshFail("합성 입력") }
                    wait("기존 본문", { !self.model.busy && row()?.lastPrompt == "MOCK-PRIVATE" }, then: openSources)
                }
            }
            func openSources() {
                guard let card = model.current else { freshFail("세션") }
                model.showSources(card)
                wait("출처 열림", { !self.model.busy && self.model.detail?.sources.first?.storedText == "MOCK-PRIVATE" }) {
                    do { try Policy.update(at: paths.policy) { $0.projects[0].wiki = false } }
                    catch { self.freshFail("위키 저장 끄기") }
                    self.model.snap()
                    wait("저장 차단", { !self.model.busy }, then: verifyBlocked)
                }
            }
            func verifyBlocked() {
                guard model.sequence?.outcome == .failed, model.current?.session.unsnappedCount == 1
                else { freshFail("권한 변경 뒤 스냅 결과") }
                wait("본문 숨김", { row() != nil && row()?.lastPrompt == nil &&
                    self.model.policy.projects.first?.wiki == false && !self.model.busy }) { [self] in
                    guard self.model.detail?.sources.isEmpty != false else { freshFail("출처 노출") }
                    layout(true)
                    captureVisiblePanel(as: "policy-status-only.png")
                    do { try Policy.update(at: paths.policy) { $0.sessionsDeny = ["codex:MOCK-quiet"] } }
                    catch { freshFail("세션 제외") }
                    wait("세션 숨김", { self.model.cards.isEmpty && self.model.detail == nil }) {
                        print("policyChangedWithoutEvent=true privateTextHidden=true staleSnapBlocked=true")
                        exit(0)
                    }
                }
            }
            wait("live", { row()?.status == .running && row()?.unconfirmed == false }) { [self] in
                print("freshnessLive=작업 중 · 개발용 예시(MOCK)")
                wait("quiet", { row()?.unconfirmed == true }) { [self] in
                    guard let quiet = row(), quiet.status == .running, quiet.displayLabel == "확인 불가",
                          model.dashboard.ongoing.contains(where: { $0.id == "codex:MOCK-quiet" && $0.session.unconfirmed }) else { freshFail("quiet-shape") }
                    layout(true)
                    captureVisiblePanel(as: "freshness-quiet.png")
                    print("freshnessQuiet=확인 불가 · 저장된 상태는 작업 중 그대로")
                    marker("quiet.done")
                    wait("again", { row()?.status == .toolExecuting && row()?.unconfirmed == false }) { [self] in
                        guard !panel.isKeyWindow, NSWorkspace.shared.frontmostApplication?.processIdentifier != getpid() else { freshFail("focus") }
                        print("freshnessAgain=도구 실행 · 새 이벤트로 다시 확인됨")
                        checkRevocation()
                    }
                }
            }
        }
    }

    private func freshFail(_ why: String) -> Never {
        fputs("freshnessCheckFailed=\(why)\n", stderr)
        exit(1)
    }
}
