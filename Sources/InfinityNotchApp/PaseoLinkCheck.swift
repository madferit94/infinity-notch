import AppKit
import InfinityCore

extension Delegate {
    /// Development example (MOCK): the Paseo link polls a FAKE `paseo` CLI (INOTCH_PASEO_CLI) whose output the
    /// driver script (scripts/check-paseo-link.py) rewrites. No real Paseo daemon or session list is read.
    func checkPaseoLink() {
        let paths = RuntimePaths()
        afterStorage { [self] in
            let folder = paths.support.appendingPathComponent("Notch").path
            guard model.ready, model.cards.isEmpty, !model.paseoLink.enabled else { linkFail("initial-state") }
            model.updatePolicy { policy in
                var project = Policy.Project(root: folder)
                project.wiki = false
                policy.projects = [project]
            }
            model.setPaseoLink(true)
            let deadline = Date().addingTimeInterval(60)
            var before: [String: SessionStatus] = [:]
            func rows() -> [Engine.Card] { model.dashboard.projects.flatMap(\.cards) }
            func status() -> [String: SessionStatus] { Dictionary(uniqueKeysWithValues: rows().map { ($0.id, $0.session.status) }) }
            func marker(_ name: String) {
                FileManager.default.createFile(atPath: paths.support.appendingPathComponent(name).path, contents: Data())
            }
            func wait(_ label: String, _ condition: @escaping () -> Bool, then: @escaping () -> Void) {
                if !model.busy, condition() { then() }
                else if Date() < deadline { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { wait(label, condition, then: then) } }
                else { linkFail(label + "-timeout \(status()) error=\(model.paseoLink.lastError ?? "-")") }
            }
            // Agent a is also reported by a hook carrying PASEO_AGENT_ID: its placeholder row merges into the native row.
            let expected: Set<String> = ["codex:MOCK-native-a", "codex:paseo-MOCK-paseo-b", "claude:paseo-MOCK-paseo-c"]
            wait("phase1", { Set(status().keys) == expected && status().values.allSatisfy { $0 == .running } }) { [self] in
                guard rows().allSatisfy({ $0.session.viaPaseo && $0.session.hasMockEvents }), model.paseoLink.lastSuccess != nil,
                      PaseoLink.Setting.load(from: paths.support).enabled else { linkFail("phase1-shape") }
                before = status()
                print("paseoLinkRows=3 · 개발용 예시(MOCK)")
                marker("phase1.done")
                wait("phase2", { status()["codex:paseo-MOCK-paseo-b"] == .waitingApproval }) { [self] in
                    let now = status()
                    guard now.filter({ before[$0.key] != $0.value }).keys.sorted() == ["codex:paseo-MOCK-paseo-b"] else { linkFail("phase2 \(now)") }
                    layout(true)
                    captureVisiblePanel(as: "paseo-link-approval.png")
                    print("paseoLinkMerged=codex:MOCK-native-a · paseoLinkChangedRows=1 · codex:paseo-MOCK-paseo-b=승인 대기")
                    before = now
                    marker("phase2.done")
                    wait("phase3", { status()["claude:paseo-MOCK-paseo-c"] == .unknown }) { [self] in
                        let now = status()
                        guard now.filter({ before[$0.key] != $0.value }).keys.sorted() == ["claude:paseo-MOCK-paseo-c"] else { linkFail("phase3 \(now)") }
                        print("paseoLinkAbsent=claude:paseo-MOCK-paseo-c=상태 미상")
                        marker("phase3.done")
                        wait("phase4", { self.model.paseoLink.lastError != nil && self.model.paseoLink.isStale()
                                          && self.model.displayCards.contains { $0.session.unconfirmed } }) { [self] in
                            // The ledger keeps the last observed status; only the display marks it unconfirmed.
                            guard status() == now else { linkFail("phase4-status-changed \(status())") }
                            layout(true)
                            captureVisiblePanel(as: "paseo-link-unreachable.png")
                            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
                            // The user may switch apps meanwhile; the property checked is that this app never takes focus.
                            guard !panel.isKeyWindow, front != getpid() else { linkFail("focus front=\(front ?? -1) initial=\(initialFront ?? -1)") }
                            func shown() -> [String: Bool] {
                                Dictionary(uniqueKeysWithValues: model.displayCards.map { ($0.id, $0.session.unconfirmed) })
                            }
                            // Link on but failing: every live Paseo-linked row is unconfirmed; the vanished row is not live.
                            guard shown() == ["codex:MOCK-native-a": true, "codex:paseo-MOCK-paseo-b": true,
                                              "claude:paseo-MOCK-paseo-c": false] else { linkFail("phase4-display \(shown())") }
                            print("paseoLinkUnreachable=확인 불가 · \(model.paseoLink.lastError ?? "")")
                            guard model.dashboard.attention.isEmpty else { linkFail("unconfirmed-attention") }
                            marker("phase4.done")
                            wait("late-start", { FileManager.default.fileExists(atPath:
                                paths.support.appendingPathComponent("late.started").path) }) { [self] in
                                model.setPaseoLink(false)
                                wait("phase5", { !self.model.paseoLink.enabled }) {
                                    marker("late.release")
                                    wait("late-release", { !self.model.paseoLink.running }) { [self] in
                                        guard model.paseoLink.lastSuccess == nil, model.paseoLink.lastError == nil,
                                              status() == now else { linkFail("late-result-after-off") }
                                        guard shown() == ["codex:MOCK-native-a": false, "codex:paseo-MOCK-paseo-b": true,
                                                          "claude:paseo-MOCK-paseo-c": false],
                                              rows().first(where: { $0.id == "codex:paseo-MOCK-paseo-b" })?.session.displayLabel == "확인 불가"
                                        else { linkFail("phase5-display") }
                                        layout(true)
                                        captureVisiblePanel(as: "paseo-link-off.png")
                                        print("paseoLinkOff=Paseo 전용 줄 확인 불가 · 훅 보고 줄 유지")
                                        print("paseoLateResultIgnored=true")
                                        exit(0)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func linkFail(_ why: String) -> Never {
        fputs("paseoLinkCheckFailed=\(why)\n", stderr)
        exit(1)
    }
}
