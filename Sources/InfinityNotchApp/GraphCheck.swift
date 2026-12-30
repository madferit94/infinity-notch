import AppKit
import InfinityCore
@preconcurrency import WebKit

extension Delegate {
    func checkGraph() {
        DispatchQueue.main.asyncAfter(deadline: .now()+35) { fputs("graphTimeout\n", stderr); exit(1) }
        afterStorage { [self] in
            guard let group = model.dashboard.projects.first(where: { $0.title == "Notch" }),
                  let card = group.cards.first else { exit(1) }
            model.selection = card.id
            model.openGraph { [self] in
                guard let view = model.graphWindow else { exit(1) }
                Task { @MainActor in
                    do { try await self.exerciseGraph(view); print("graphNavigation=true"); exit(0) }
                    catch { fputs("graphCheckFailed=\(error)\n", stderr); exit(1) }
                }
            }
        }
    }

    @MainActor private func exerciseGraph(_ graph: BrainGraphWindow) async throws {
        let web = graph.web
        let frames = RuntimePaths().support.deletingLastPathComponent().appendingPathComponent("graph-frames")
        try FileManager.default.createDirectory(at: frames, withIntermediateDirectories: false)
        let start = ProcessInfo.processInfo.systemUptime
        func run(_ script: String, on target: WKWebView? = nil) async throws -> Any? {
            try await withCheckedThrowingContinuation { continuation in
                (target ?? web).callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { result in
                    continuation.resume(with: result.map { $0 as Any? })
                }
            }
        }
        func check(_ expression: String) async throws {
            guard try await run("return " + expression) as? Bool == true else {
                throw NSError(domain: "그래프 검사 · " + expression, code: 1)
            }
        }
        func settled(_ expected: String) async throws {
            for _ in 0..<100 {
                if try await run("return stage.getAttribute('aria-busy')==='false' && (" + expected + ")") as? Bool == true { return }
                try await Task.sleep(for: .milliseconds(30))
            }
            let state = try await run("return JSON.stringify({focus, busy:stage.getAttribute('aria-busy'), nodes:buttons.size, records:records.length, selected:el('inspector').querySelector('h2')?.textContent})")
            throw NSError(domain: "그래프 전환 · " + expected + " · " + String(describing: state), code: 1)
        }
        func capture(_ name: String) async throws {
            let config = WKSnapshotConfiguration()
            config.snapshotWidth = 1000
            let image = try await web.takeSnapshot(configuration: config)
            guard let tiff = image.tiffRepresentation,
                  let bytes = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let ms = Int((ProcessInfo.processInfo.systemUptime-start)*1000)
            try bytes.write(to: frames.appendingPathComponent(String(format: "%06d-", ms)+name+".png"), options: .withoutOverwriting)
        }
        func transition(_ command: String, name: String, expected: String) async throws {
            let state = try await run(command + "; return JSON.stringify({busy:stage.getAttribute('aria-busy'),hidden:document.hidden,focused:document.hasFocus(),reduced:motion.matches})")
            print("graphTransition=" + name + " " + String(describing: state))
            for _ in 0..<8 {
                try await capture(name)
                try await Task.sleep(for: .milliseconds(32))
            }
            try await settled(expected)
            try await capture(name+"-settled")
        }
        guard graph.window.isVisible else { throw CocoaError(.coderInvalidValue) }
        try await check("el('summary').textContent.includes('출처 세션 4개') && el('mock').textContent.includes('MOCK') && buttons.size===8")
        let systemReduced = try await run("return motion.matches") as? Bool ?? false
        print("systemReducedMotion=\(systemReduced)")
        try await check("Array.from(buttons.values()).every(b => { const r=b.querySelector('.dot').getBoundingClientRect(); return document.elementFromPoint(r.x+r.width/2,r.y+r.height/2)?.closest('button')===b; })")
        _ = try await run("await Promise.all(Array.from(document.images, image => image.decode()))")
        try await check("Array.from(buttons.values()).every(b=>(b.matches('.project,.session,.file') ? !!b.querySelector('.entity') && !b.querySelector('img') : b.querySelector('.gem.loaded img')?.naturalWidth>0))")
        try await check("!!el('inspector').querySelector('.entity.folder') && el('inspector').querySelector('h2').textContent==='Notch' && !!document.querySelector('.legend.session .terminal')")
        _ = try await run("const plate=new Image();plate.src='graphite.webp';await plate.decode();return plate.width")
        try await capture("overview")
        try await Task.sleep(for: .milliseconds(850))
        try await transition("buttons.get(records.find(r=>r.label.includes('SQLite')).id).click()", name: "decision", expected: "buttons.size===4 && nodes.get(focus).kind==='decision'")
        try await check("buttons.size===4 && el('inspector').textContent.includes('오프라인 복구') && el('inspector').querySelectorAll('.rel').length===2")
        try await Task.sleep(for: .milliseconds(700))
        try await transition("buttons.get('session/claude:MOCK-tests').click()", name: "source", expected: "buttons.size===2 && nodes.get(focus).kind==='session'")
        try await check("el('inspector').querySelector('blockquote').textContent.includes('SQLite') && buttons.size===2")
        _ = try await run("el('larger').click()")
        try await check("el('fit').textContent==='120%'")
        _ = try await run("el('fit').click(); document.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape'}))")
        try await check("nodes.get(focus).label.includes('SQLite') && document.activeElement.dataset.node==='session/claude:MOCK-tests'")
        _ = try await run("el('home').click()")
        try await check("focus===root && el('fit').textContent==='100%'")
        try await Task.sleep(for: .milliseconds(650))
        guard let card = model.cards.first(where: { $0.session.sessionId == "MOCK-tests" }) else {
            throw CocoaError(.coderInvalidValue)
        }
        let session = card.session
        // model.run은 다른 작업이 진행 중이면 아무것도 하지 않는다. 비기를 기다린 뒤 맡긴다.
        for _ in 0..<200 where model.busy { try await Task.sleep(for: .milliseconds(20)) }
        model.run { engine in
            let event = CommonEvent(agentType: session.agentType, sessionId: session.sessionId,
                projectId: session.projectId, projectRoot: session.projectRoot, eventType: .promptSubmitted,
                origin: .devMock, sourceName: "개발용 예시(MOCK)", payload: ["text": "[할일 graph] 새 결정의 출처를 검토한다"],
                verification: .userStated)
            _ = try engine.paths.spool.write(event)
            return nil
        }
        while model.busy { try await Task.sleep(for: .milliseconds(20)) }
        try await check("records.length===3")
        try await capture("before-snap")
        model.snapProject(session.projectId)
        for _ in 0..<12 {
            try await capture("snap")
            try await Task.sleep(for: .milliseconds(32))
        }
        while model.busy { try await Task.sleep(for: .milliseconds(20)) }
        // The capture runner checks the persisted receipt after exit. The visual sequence may already have finished.
        try await settled("records.length===4 && data.links.length===5 && focus===root && buttons.size===9")
        try await capture("snap-settled")
        // A second selection must win even when WebKit supplies no more animation frames.
        _ = try await run("""
            const original=window.requestAnimationFrame; window.requestAnimationFrame=()=>0;
            try {
                buttons.get(records.find(r=>r.label.includes('SQLite')).id).click();
                buttons.get('session/claude:MOCK-tests').click();
            } finally { window.requestAnimationFrame=original; }
            """)
        try await settled("focus==='session/claude:MOCK-tests' && buttons.size===3 && el('inspector').querySelector('h2').textContent==='Claude Code'")
        _ = try await run("el('home').click()")
        try await settled("focus===root && buttons.size===9")
        print("graphInterruptedNavigation=true")
        // Emulate the page media query to check immediate navigation without changing macOS settings.
        _ = try await run("Object.defineProperty(motion,'matches',{value:true,configurable:true}); buttons.get('session/claude:MOCK-tests').click()")
        try await check("frame.size===3 && frame.get(focus).a===1 && buttons.size===3")
        _ = try await run("delete motion.matches")
        try await check("!!el('inspector').querySelector('.entity.terminal') && el('inspector').querySelector('h2').textContent==='Claude Code' && !buttons.get(focus).querySelector('.gem')")
        _ = try await run("buttons.get(records.find(r=>r.label.includes('SQLite')).id).click()")
        try await settled("nodes.get(focus).kind==='decision' && !!buttons.get(focus).querySelector('.gem.loaded')")
        // Force an actual local resource miss, then verify the fallback is visible and still operable.
        _ = try await run("""
            const b=buttons.get(focus), img=b.querySelector('img');
            await new Promise(resolve => {
                img.addEventListener('error',resolve,{once:true});
                img.src='missing-graph-check.webp';
            });
            """)
        try await check("buttons.get(focus).querySelector('img').hidden && !buttons.get(focus).querySelector('.gem').classList.contains('loaded') && getComputedStyle(buttons.get(focus).querySelector('.gem'),'::before').clipPath!=='none'")
        _ = try await run("el('home').click()")
        try await check("focus===root")
        let originalFrame = graph.window.frame
        graph.window.setFrame(NSRect(origin: originalFrame.origin, size: graph.window.minSize), display: true)
        try await Task.sleep(for: .milliseconds(700))
        try await check("innerWidth<=760 && Array.from(buttons.values()).every(b=>{const r=b.querySelector('.dot').getBoundingClientRect();return document.elementFromPoint(r.x+r.width/2,r.y+r.height/2)?.closest('button')===b;})")
        try await check("Array.from(buttons.values()).every(b=>{const cap=b.querySelector('.caption').getBoundingClientRect(), box=stage.getBoundingClientRect();return cap.left>=box.left && cap.right<=box.right && cap.bottom<=box.bottom;})")
        graph.window.setFrame(originalFrame, display:true)
        print("graphEntityIcons=2 graphStoneRoles=2 plate=true missingArtFallback=true smallWindow=true")
        print("graphProject=Notch initialRecords=3 verifiedRecords=4 sessions=4 evidenceLinks=5 zoomReset=true keyboardReturn=true reducedMotion=true")
        let policyURL = RuntimePaths().policy
        let savedPolicy = try Policy.current(at: policyURL)
        defer { try? savedPolicy.save(to: policyURL) }
        _ = try await run("buttons.get(records.find(r => r.label.includes('SQLite')).id).click()")
        try await settled("nodes.get(focus).label.includes('SQLite')")
        try Policy.update(at: policyURL) { $0.sessionsDeny.append("claude:MOCK-tests") }
        try await settled("focus===root && records.length>0 && !records.some(r=>r.label.includes('SQLite')) && !nodes.has('session/claude:MOCK-tests') && !document.body.innerText.includes('SQLite')")
        guard graph.window.isVisible else { throw ContextError.invalid }
        try AtomicFile.write(Data("{".utf8), to: policyURL, permissions: 0o600)
        for _ in 0..<100 where graph.window.isVisible { try await Task.sleep(for: .milliseconds(40)) }
        guard !graph.window.isVisible else { throw NSError(domain: "invalid policy left graph open", code: 1) }
        // 잘못된 정책은 그래프와 노치 양쪽에서 기존 데이터를 숨겨야 한다.
        for _ in 0..<100 where !model.cards.isEmpty || model.busy { try await Task.sleep(for: .milliseconds(40)) }
        guard model.cards.isEmpty, model.detail == nil, model.current == nil else {
            throw NSError(domain: "invalid policy left session text visible", code: 1)
        }
        try savedPolicy.save(to: policyURL)
        // 복원된 세션이 노치에 다시 나타나야 사용자가 관계 그래프 버튼을 누를 수 있다.
        for _ in 0..<100 where model.current?.session.projectId != graph.projectID || model.busy {
            try await Task.sleep(for: .milliseconds(40))
        }
        guard model.current?.session.projectId == graph.projectID, model.policy == savedPolicy else {
            throw NSError(domain: "restored session selection", code: 1)
        }
        print("restoredSessionAfterPolicyRepair=true")
        var reopened = false
        model.openGraph { reopened = true }
        for _ in 0..<100 where !reopened { try await Task.sleep(for: .milliseconds(40)) }
        guard reopened, let restored = model.graphWindow, restored !== graph, restored.window.isVisible,
              try await run("return focus===root && records.some(r=>r.label.includes('SQLite'))", on: restored.web) as? Bool == true
        else { throw NSError(domain: "restored graph access", code: 1) }
        print("liveGraphRevocation=true")
    }
}
