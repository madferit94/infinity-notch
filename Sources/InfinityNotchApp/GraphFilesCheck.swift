import AppKit
import InfinityCore
@preconcurrency import WebKit

extension Delegate {
    /// File relations in the graph: two agents change the same file (development examples), the snap is verified,
    /// and the graph window shows the file with both sessions. The window is captured from outside the app.
    func checkGraphFiles() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 40) { fputs("graphFiles: timeout\n", stderr); exit(1) }
        afterStorage { [self] in
            guard model.ready, model.cards.isEmpty, ProcessInfo.processInfo.environment["INOTCH_SUPPORT"] != nil else {
                fputs("graphFiles: start ready=\(model.ready) cards=\(model.cards.count)\n", stderr); exit(1)
            }
            let paths = RuntimePaths()
            let root = paths.support.appendingPathComponent("MOCK_Project").path
            let project = ProjectIdentity.projectId(root: root)
            let todo = root + "/todo.py", readme = root + "/README.md"
            var second = 0.0
            func write(_ agent: AgentType, _ session: String, _ type: EventType, _ payload: [String: String], _ v: VerificationStatus) {
                second += 1
                let event = CommonEvent(agentType: agent, sessionId: session, projectId: project, projectRoot: root, eventType: type,
                                        timestamp: Date().addingTimeInterval(second - 60), origin: .devMock, sourceName: "개발용 예시(MOCK)",
                                        providerKeys: ["n": String(second)], payload: payload, verification: v)
                guard (try? paths.spool.write(event)) != nil else { fputs("graphFiles: spool\n", stderr); exit(1) }
            }
            write(.claude, "MOCK_claude", .promptSubmitted, ["text": "[결정 storage] JSON 파일에 저장한다 이유: 외부 의존성 없음"], .userStated)
            write(.claude, "MOCK_claude", .toolCompleted, ["tool_name": "Write", "files": todo], .observed)
            write(.claude, "MOCK_claude", .toolCompleted, ["tool_name": "Edit", "files": todo], .observed)
            write(.codex, "MOCK_codex", .promptSubmitted, ["text": "개발용 예시(MOCK) 정렬 옵션 추가"], .userStated)
            write(.codex, "MOCK_codex", .toolCompleted, ["tool_name": "apply_patch", "files": todo], .observed)
            write(.codex, "MOCK_codex", .toolCompleted, ["tool_name": "apply_patch", "files": readme], .observed)
            Task { @MainActor in
                @MainActor func wait(_ what: String, _ done: @MainActor () -> Bool) async {
                    for _ in 0..<120 { if done() { return }; try? await Task.sleep(for: .milliseconds(100)) }
                    fputs("graphFiles: \(what) cards=\(self.model.cards.map { "\($0.id):\($0.session.unsnappedCount)" }) message=\(self.model.message)\n", stderr); exit(1)
                }
                await wait("receive") { !self.model.busy && self.model.cards.count == 2 && self.model.cards.allSatisfy { $0.session.unsnappedCount >= 3 } }
                self.model.snapProject(project)
                await wait("snap") { !self.model.busy && self.model.cards.count == 2 && self.model.cards.allSatisfy { $0.session.unsnappedCount == 0 } }
                self.model.selection = self.model.cards.first?.id
                var rendered = false
                self.model.openGraph { rendered = true }
                await wait("graph") { rendered && self.model.graphWindow?.window.isVisible == true }
                guard let graph = self.model.graphWindow else { exit(1) }
                @MainActor func js(_ script: String) async -> Any? {
                    await withCheckedContinuation { continuation in
                        graph.web.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { continuation.resume(returning: try? $0.get()) }
                    }
                }
                @MainActor func expect(_ expression: String) async {
                    for _ in 0..<80 {
                        if await js("return stage.getAttribute('aria-busy')==='false' && (" + expression + ")") as? Bool == true { return }
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                    let state = await js("return JSON.stringify({focus, summary: el('summary').textContent, kinds: records.map(r=>r.kind), h3: el('inspector').querySelector('h3')?.textContent})")
                    fputs("graphFiles: \(expression) · \(String(describing: state))\n", stderr); exit(1)
                }
                // The app has no Screen Recording permission of its own, so the script that started it takes the picture:
                // leave the window number in a request file and wait for the image to appear.
                @MainActor func capture(_ name: String) async {
                    try? await Task.sleep(for: .milliseconds(900))
                    let folder = paths.support.deletingLastPathComponent()
                    let request = folder.appendingPathComponent(name + ".request"), out = folder.appendingPathComponent(name + ".png")
                    try? Data(String(graph.window.windowNumber).utf8).write(to: request)
                    for _ in 0..<60 where !FileManager.default.fileExists(atPath: out.path) { try? await Task.sleep(for: .milliseconds(100)) }
                    print("capture=\(name) taken=\(FileManager.default.fileExists(atPath: out.path))")
                }
                await expect("records.filter(r=>r.kind==='file').length===2 && records.filter(r=>r.kind==='decision').length===1")
                await expect("el('summary').textContent.includes('바뀐 파일 2개') && el('summary').textContent.includes('출처 세션 2개')")
                await expect("!!document.querySelector('.legend.file .entity.doc') && el('mock').textContent.includes('MOCK')")
                await expect("Array.from(buttons.values()).filter(b=>b.matches('.file')).every(b=>!!b.querySelector('.entity.doc'))")
                await capture("graph-files-overview")
                _ = await js("buttons.get(\(Self.quoted("file/" + todo))).click()")
                await expect("nodes.get(focus).kind==='file' && nodes.get(focus).label==='todo.py'")
                await expect("el('inspector').querySelector('h3').textContent==='이 파일을 바꾼 세션 · 2'")
                await expect("el('inspector').querySelector('.detail').textContent.includes('변경 3회') && buttons.size===4")
                await capture("graph-files-file")
                _ = await js("buttons.get('session/codex:MOCK_codex').click()")
                await expect("nodes.get(focus).kind==='session' && Array.from(el('inspector').querySelectorAll('blockquote')).some(q=>q.textContent==='apply_patch · todo.py')")
                await expect("Array.from(el('inspector').querySelectorAll('.rel.file')).length===2")
                // The session node says what the session did, counted from its records.
                await expect("el('inspector').querySelector('.detail').textContent==='MOCK_codex · 요청 1 · 도구 2 · 바꾼 파일 2'")
                print("graphFiles=true")
                exit(0)
            }
        }
    }

    private static func quoted(_ text: String) -> String {
        String(decoding: (try? JSONEncoder().encode(text)) ?? Data("\"\"".utf8), as: UTF8.self)
    }
}
