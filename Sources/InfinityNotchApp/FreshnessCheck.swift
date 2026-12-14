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
                        exit(0)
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
