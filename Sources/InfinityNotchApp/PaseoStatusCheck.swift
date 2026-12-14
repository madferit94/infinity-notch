import AppKit
import InfinityCore

extension Delegate {
    /// Development example (MOCK): Paseo status snapshots for two Codex sessions and one Claude session in one
    /// project whose wiki storage is off. Driven by scripts/check-paseo-status.py through the bundled CLI.
    func checkPaseoStatus() {
        let paths = RuntimePaths()
        afterStorage { [self] in
            let folder = paths.support.appendingPathComponent("Notch").path
            guard model.ready, model.cards.isEmpty else { fail("not-empty") }
            model.updatePolicy { policy in
                var project = Policy.Project(root: folder)
                project.wiki = false
                policy.projects = [project]
            }
            let deadline = Date().addingTimeInterval(30)
            var before: [String: (SessionStatus, Date?)] = [:]
            func rows() -> [Engine.Card] { model.dashboard.projects.flatMap(\.cards) }
            func phase1() {
                let cards = rows()
                // Wait for the direct Codex hook too (newer than the Paseo snapshots) so phase 2 compares a settled view.
                let direct = cards.first { $0.id == "codex:MOCK-codex-a" }?.session.lastEventAt
                let paseoOnly = cards.first { $0.id == "claude:MOCK-claude-c" }?.session.lastEventAt
                if !model.busy, cards.count == 3, cards.allSatisfy({ $0.session.status == .running }),
                   let direct, let paseoOnly, direct > paseoOnly {
                    let project = model.dashboard.projects
                    guard project.count == 1, project[0].cards.count == 3,
                          cards.filter({ $0.session.agentType == .codex }).count == 2,
                          cards.filter({ $0.session.agentType == .claude }).count == 1,
                          cards.allSatisfy({ $0.session.viaPaseo && $0.session.hasMockEvents && $0.session.unsnappedCount == 0 })
                    else { fail("phase1-shape \(cards.map { ($0.id, $0.session.status) })") }
                    for card in cards { before[card.id] = (card.session.status, card.session.lastEventAt) }
                    layout(true)
                    captureVisiblePanel(as: "paseo-status-running.png")
                    print("paseoStatusRows=\(cards.count) · " + cards.map { "\($0.id)=\($0.session.status.monitorLabel)" }.sorted().joined(separator: ", "))
                    FileManager.default.createFile(atPath: paths.support.appendingPathComponent("phase1.done").path, contents: Data())
                    phase2()
                } else if Date() < deadline {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { phase1() }
                } else { fail("phase1-timeout \(cards.map { ($0.id, $0.session.status) })") }
            }
            func phase2() {
                let cards = rows()
                if !model.busy, cards.contains(where: { $0.session.status == .waitingApproval }) {
                    let changed = cards.filter { card in
                        guard let prior = before[card.id] else { return true }
                        return prior.0 != card.session.status || prior.1 != card.session.lastEventAt
                    }
                    guard cards.count == 3, changed.count == 1, changed[0].id == "codex:MOCK-codex-b",
                          changed[0].session.status == .waitingApproval,
                          model.dashboard.ongoing.first?.id == changed[0].id else {
                        fail("phase2 changed=\(changed.map(\.id)) all=\(cards.map { ($0.id, $0.session.status) })")
                    }
                    captureVisiblePanel(as: "paseo-status-approval.png")
                    model.selection = changed[0].id
                    model.snap()
                    guard model.message == PanelModel.wikiOff, model.sequence == nil else { fail("snap-not-blocked \(model.message)") }
                    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
                    // The user may switch apps meanwhile; the property checked is that this app never takes focus.
                    guard !panel.isKeyWindow, front != getpid() else { fail("focus front=\(front ?? -1) initial=\(initialFront ?? -1)") }
                    print("paseoStatusChangedRows=1 · \(changed[0].id)=\(changed[0].session.status.monitorLabel)")
                    print("paseoStatusWikiOff=true · 개발용 예시(MOCK)")
                    exit(0)
                } else if Date() < deadline {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { phase2() }
                } else { fail("phase2-timeout \(cards.map { ($0.id, $0.session.status) })") }
            }
            phase1()
        }
    }

    private func fail(_ why: String) -> Never {
        fputs("paseoStatusCheckFailed=\(why)\n", stderr)
        exit(1)
    }
}
