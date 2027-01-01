import AppKit
import InfinityCore

/// Settings › "기록 지우기…" from end to end, with two development example projects (MOCK): one that was
/// disconnected and has no line in the settings list any more, and one that still has its line.
/// Runs only with an isolated drop-off folder (`INOTCH_TRASH`), so nothing can reach the person's Trash.
extension Delegate {
    func checkEraseFlow() {
        let paths = RuntimePaths()
        guard let trash = paths.trash, ProcessInfo.processInfo.environment["INOTCH_BRAIN"] != nil else {
            print("eraseCheckNeedsIsolatedFolders=true"); exit(1)
        }
        let kept = paths.support.appendingPathComponent("Kept").path, gone = paths.support.appendingPathComponent("Gone").path
        Task { @MainActor in
            @MainActor func until(_ what: String, seconds: Double = 20, _ done: () -> Bool) async throws {
                let deadline = Date().addingTimeInterval(seconds)
                while !done() {
                    guard Date() < deadline else { throw NSError(domain: "EraseCheckTimeout/\(what)/message=\(model.message)", code: 1) }
                    try await Task.sleep(for: .milliseconds(60))
                }
            }
            @MainActor func require(_ what: String, _ holds: Bool) throws {
                if !holds { throw NSError(domain: "EraseCheck/\(what)/message=\(model.message)", code: 1) }
            }
            @MainActor func settled() -> Bool {
                model.ready && !model.busy && !model.processing && model.sequence == nil && actionWindow == nil
            }
            @MainActor func gathered() -> Int { ((try? FileManager.default.contentsOfDirectory(atPath: trash.path)) ?? []).count }
            @MainActor func snap(_ root: String) async throws {
                try await until("idle before snapping") { settled() }
                let id = model.cards.first { $0.session.projectRoot == root }?.session.projectId
                try require("a session of " + root, id != nil)
                model.snapProject(id!)
                try await until("snap result") { model.sequence?.outcome != nil }
                try require("snap verified", model.sequence?.outcome == .verified)
                try await until("snap shown to the end") { settled() }
            }
            @MainActor func erase(_ root: String) async throws -> ErasePlan {
                try await until("idle before erasing") { settled() }
                model.message = ""
                var shown: ErasePlan?
                model.eraseProject(projectRoot: root) { plan in shown = plan; return true }
                try await until("erase") { model.message.hasPrefix("기록을 지웠습니다") && !model.busy }
                try require("the preview came before the erase", shown != nil)
                return shown!
            }
            do {
                try await until("storage") { model.ready && !model.busy }
                try require("empty start", model.cards.isEmpty && gathered() == 0)
                model.updatePolicy { $0.projects = [kept, gone].map { Policy.Project(root: $0) } }
                try await until("two sessions with content", seconds: 25) {
                    !model.busy && model.cards.filter { $0.session.unsnappedContent > 0 }.count == 2
                }
                try await snap(kept)
                try await snap(gone)

                layout(true)
                try await press("panel-settings")
                try await until("settings") { model.settings && !model.busy && model.reception != nil }
                _ = try await control("erase-project")
                try require("both projects have their own line", model.unlisted.isEmpty && panel.diagnosticControl("erase-unlisted") == nil)

                let event = CommonEvent(agentType: .codex, sessionId: "MOCK-kept",
                    projectId: ProjectIdentity.projectId(root: kept), projectRoot: kept,
                    eventType: .promptSubmitted, origin: .devMock, sourceName: "MOCK", payload: ["text": "MOCK-discard"])
                _ = try paths.spool.write(event)
                try await until("pending text") {
                    settled() && model.cards.contains { $0.session.lastPrompt == "MOCK-discard" }
                }
                model.updatePolicy { $0.projects[0].textMode = .metadataOnly }
                try await until("metadata only") { settled() && model.policy.projects.first?.textMode == .metadataOnly }
                _ = try await control("discard-pending-text")
                var preview: PendingTextPlan?
                model.discardPendingText(root: kept) { preview = $0; return false }
                try await until("cancel discard") { preview != nil && settled() }
                let discard = PanelModel.discardAlert(preview!)
                try require("safe default", preview?.count == 1 && discard.buttons[0].keyEquivalent == "\r"
                    && discard.buttons[1].hasDestructiveAction && discard.buttons[1].keyEquivalent.isEmpty)
                model.discardPendingText(root: kept) { $0 == preview }
                try await until("discard confirmed") { settled() && model.message.contains("미저장 본문 1건을 버렸습니다") }
                model.discardPendingText(root: kept) { _ in false }
                try await until("discard once") { settled() && model.message.contains("버릴 본문이 없습니다") }
                print("discardPendingText=true")

                // What `inotch disconnect` does to the policy: the line goes, the records stay.
                // (The model drops a change made while it is busy, so each step starts from an idle model.)
                try await until("idle before disconnecting") { settled() }
                model.updatePolicy { $0.projects.removeAll { $0.root == gone } }
                try await until("the disconnected folder is listed") { !model.busy && model.unlisted.count == 1 }
                let left = model.unlisted[0]
                try require("what is left of it", left.root == gone && left.snapshots == 1 && left.events >= 1 && model.cards.count == 1)
                _ = try await control("erase-unlisted")
                captureVisiblePanel(as: "erase-settings.png")

                // Declining changes nothing, and the dialog's Return key is "취소".
                var asked: ErasePlan?
                try await until("idle before asking") { settled() }
                model.eraseProject(projectRoot: gone) { plan in asked = plan; return false }
                try await until("preview") { asked != nil }
                let alert = PanelModel.eraseAlert(asked!)
                try require("dialog buttons", alert.buttons.count == 2 && alert.buttons[0].title == "취소"
                            && alert.buttons[0].keyEquivalent == "\r" && alert.buttons[1].title == "기록 지우기"
                            && alert.buttons[1].hasDestructiveAction && alert.buttons[1].keyEquivalent.isEmpty)
                try require("dialog text", alert.informativeText.contains("스냅 1개") && alert.informativeText.contains("휴지통")
                            && alert.informativeText.contains("Gone") && asked!.files > 0 && asked!.snapshots == 1)
                try await until("idle after declining") { settled() }
                model.loadPolicy()
                try await until("after declining") { !model.busy }
                try require("declined: nothing moved", model.unlisted == [left] && gathered() == 0)

                let first = try await erase(gone)
                try require("the disconnected folder is erased", first.snapshots == 1 && model.unlisted.isEmpty && model.cards.count == 1 && gathered() == 1)
                try await until("its line is gone") { panel.diagnosticControl("erase-unlisted") == nil }

                // A project that still has its line: the records go, the connection stays.
                let second = try await erase(kept)
                try require("the listed project is erased", second.snapshots == 1 && model.cards.isEmpty && model.unlisted.isEmpty && gathered() == 2)
                try require("still connected", model.policy.projects.map(\.root) == [kept])
                try require("the panel took no focus", !panel.isKeyWindow && focusLeftAlone)
                print("eraseFlow=true · 개발용 예시(MOCK)")
                exit(0)
            } catch {
                print("eraseCheckFailed=\(error)")
                exit(1)
            }
        }
    }
}
