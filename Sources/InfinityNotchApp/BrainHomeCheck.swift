import SwiftUI
import InfinityCore

extension Delegate {
    func checkBrainHome() {
        afterStorage { [self] in
            Task { @MainActor in
                do { try await exerciseBrainHome(); print("brainHome=true"); exit(0) }
                catch { fputs("brainHomeFailed=\(error)\n", stderr); exit(1) }
            }
        }
    }

    @MainActor private func exerciseBrainHome() async throws {
        let support = RuntimePaths().support
        func wait(_ label: String, until: () -> Bool) async throws {
            for _ in 0..<200 {
                if until() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            if let window = model.homeWindow {
                print("homeCheckTimeout=\(label) active=\(NSApp.isActive) key=\(window.isKeyWindow) visible=\(window.occlusionState.contains(.visible))")
                _ = window.diagnosticControl(label, trace: true)
            }
            throw NSError(domain: label, code: 1)
        }
        func require(_ condition: Bool, line: Int = #line) throws {
            if !condition { throw NSError(domain: "BrainHomeCheck line " + String(line), code: 1) }
        }
        guard let card = model.cards.first(where: { $0.session.sessionId == "MOCK-tests" }) else { throw ContextError.invalid }
        model.selection = card.id
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        model.openBrainHome(queryBoard: board)
        let home = model.home
        try await wait("home entries") { home.page?.entries.count == 3 }
        guard let w = model.homeWindow, w.contentView != nil else { throw ContextError.invalid }
        func capture(_ name: String, window: NSWindow? = nil) async throws {
            try await Task.sleep(for: .milliseconds(180))
            if let window, window.isVisible, window.windowNumber > 0 {
                let request = support.deletingLastPathComponent().appendingPathComponent(name + ".request")
                try Data(String(window.windowNumber).utf8).write(to: request, options: .withoutOverwriting)
                for _ in 0..<60 {
                    if !FileManager.default.fileExists(atPath: request.path) { break }
                    try await Task.sleep(for: .milliseconds(25))
                }
            }
            guard let host = (window ?? w).contentView else { throw ContextError.invalid }
            host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw CocoaError(.fileWriteUnknown) }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to: support.deletingLastPathComponent().appendingPathComponent(name), options: .withoutOverwriting)
        }
        try require(home.projects.count == 2 && home.scope?.terminalReadAllowed != true)
        try await capture("brain-home.png")
        func control(_ id: String) -> NSObject? { w.diagnosticControl(id) }
        func press(_ item: NSObject, line: Int = #line) throws {
            let accessible: AnyObject = item
            try require(accessible.accessibilityPerformPress?() == true, line: line)
        }
        func pressWhenEnabled(_ id: String) async throws {
            try await wait(id + " enabled") {
                guard let item = control(id) else { return false }
                let button: AnyObject = item
                return button.isAccessibilityEnabled?() == true
            }
            guard let item = control(id) else { throw ContextError.invalid }
            let button: AnyObject = item
            guard button.accessibilityPerformPress?() == true else { throw NSError(domain: "press " + id, code: 1) }
        }
        for stone in Stone.allCases {
            let id = "home-stone-" + stone.rawValue
            try await wait(id) { control(id) != nil }
            guard let button = control(id) else { throw ContextError.invalid }; try press(button)
            try await wait(stone.title) { home.stone == stone && home.records != nil }
            switch stone {
            case .soul, .time:
                guard let first = home.records?.first else { throw ContextError.sourceMissing }
                home.showStoneSource(first.id)
                try await wait("verified stone source") { home.source?.id == first.id }
                try require(home.source?.line ?? 0 > 0 && home.source?.mock == true)
                if stone == .soul { try await capture("brain-stone-source.png") }
            case .reality: try require(home.records?.isEmpty == true)
            case .power:
                let taskSession = model.cards.first { $0.session.sessionId == "MOCK-handoff" }
                try require(taskSession?.states[.power] == .synced && home.page?.entries.contains { $0.kind == "todo" } == true)
                try require(home.records?.allSatisfy { [.toolStarted,.toolCompleted,.toolFailed].contains($0.eventType) } == true)
                print("savedTodoPower=true")
            default: break
            }
            home.choose(nil)
            try await Task.sleep(for: .milliseconds(70))
        }
        func screenFrame(_ id: String) throws -> CGRect {
            guard let element = control(id) else { throw NSError(domain: id, code: 1) }
            let accessible: AnyObject = element
            guard let rect = accessible.accessibilityFrame?(), rect.width > 0 else { throw ContextError.invalid }
            return rect
        }
        // The poles have their captions outside the orbit. Side gems sit at the inward edge of their button.
        func gemCenter(_ stone: Stone) throws -> CGPoint {
            let rect = try screenFrame("home-stone-" + stone.rawValue)
            switch stone {
            case .mind: return CGPoint(x: rect.midX, y: rect.minY + (rect.height - 24) / 2)
            case .time: return CGPoint(x: rect.midX, y: rect.maxY - (rect.height - 24) / 2)
            case .reality, .soul: return CGPoint(x: rect.maxX - rect.height / 2, y: rect.midY)
            case .space, .power: return CGPoint(x: rect.minX + rect.height / 2, y: rect.midY)
            }
        }
        for dimensions in [NSSize(width: 1060, height: 680), NSSize(width: 740, height: 490)] {
            w.setContentSize(dimensions)
            try await Task.sleep(for: .milliseconds(120))
            let top = try gemCenter(.mind), bottom = try gemCenter(.time)
            let center = CGPoint(x: (top.x + bottom.x) / 2, y: (top.y + bottom.y) / 2)
            let radius = (top.y - bottom.y) / 2
            for stone in Stone.allCases {
                let point = try gemCenter(stone)
                try require(radius > 40 && abs(hypot(point.x - center.x, point.y - center.y) - radius) < 3)
                let location = w.convertPoint(fromScreen: point)
                func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
                    guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                        eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else { throw ContextError.invalid }
                    return event
                }
                NSApp.postEvent(try mouse(.leftMouseUp), atStart: false)
                w.sendEvent(try mouse(.leftMouseDown))
                try await wait("ring click " + stone.rawValue) { home.stone == stone }
                home.choose(nil)
                try await Task.sleep(for: .milliseconds(80))
            }
        }
        print("ringMouseClicks=12")
        print("ringStoneButtons=6")
        try await capture("brain-home-small.png")
        for state in ["current", "open"] {
            guard let item = home.page?.entries.first(where: { $0.state == state }),
                  let content = w.contentView else { throw ContextError.invalid }
            let visible = w.convertToScreen(content.convert(content.bounds, to: nil))
            let row = try screenFrame("brain-entry-" + item.id)
            try require(visible.insetBy(dx: 0, dy: 30).contains(row))
        }
        print("smallWindowRecords=true")
        w.setContentSize(NSSize(width: 1060, height: 680))
        guard let entry = home.page?.entries.first(where: { $0.title.contains("SQLite") }), entry.citations.count == 2,
              let find = control("home-find") else { throw ContextError.invalid }
        try press(find)
        try await wait("search focus") { w.firstResponder is NSTextView }
        guard let field = w.firstResponder as? NSTextView else { throw ContextError.invalid }
        field.insertText("sqlite", replacementRange: field.selectedRange())
        try await wait("search typed") { home.searchText == "sqlite" && control("home-stone-mind") == nil }
        guard let result = control("brain-entry-" + entry.id), let todo = home.page?.entries.first(where: { $0.kind == "todo" })
        else { throw ContextError.invalid }
        try require(control("brain-entry-" + todo.id) == nil)
        try await capture("brain-search.png")
        try press(result)
        try await wait("open search result") { home.entry?.id == entry.id }
        home.choose(nil)
        home.searchText = "결과없는검색어"
        try await wait("empty search") { control("home-no-results") != nil }
        guard let clear = control("home-clear-search") else { throw ContextError.invalid }
        try press(clear)
        try await wait("clear search") { home.searchText.isEmpty && control("home-stone-mind") != nil }
        print("projectSearch=true")
        try await pressWhenEnabled("home-review")
        try await wait("project questions") { home.reviewing && home.questions.count == 1 }
        let question = home.questions[0]
        try require(question.kind == .compareSessions && question.records.first?.id == entry.id)
        try require(control("copy-review-" + question.id) == nil)
        try await capture("brain-review.png")
        try await pressWhenEnabled("review-record-" + question.id + "-" + entry.id)
        try await wait("review record detail") { home.entry?.id == entry.id && home.reviewing }
        print("reviewQuestionSources=true")
        try await capture("brain-detail.png")
        for ref in entry.citations {
            try await pressWhenEnabled("entry-source-" + ref.id)
            try await wait("citation") { home.source?.id == ref.id }
            try require(home.source?.line == 1 && home.source?.storedText?.contains("SQLite") == true)
            home.closeSource()
        }
        home.choose(nil); home.terminal = true; home.setRead(true)
        try await wait("terminal enabled") { home.scope?.terminalReadAllowed == true && !model.busy }
        home.copyGuide(to: board)
        let copied = board.string(forType: .string) ?? ""
        try require(copied.contains("context questions") && copied.contains("context search") && copied.contains(card.session.projectId))
        try await capture("brain-terminal.png")
        home.choose(todo.id)
        try await wait("agent task") { home.entry?.isAgentWrittenTask == true }
        try require(control("copy-task-handoff") == nil)
        home.copyHandoff(decisions: [], to: board)
        try require(board.string(forType: .string) == copied)
        home.choose(nil)
        // The ontology page: the same records as objects and relations, with every rule holding.
        try await pressWhenEnabled("home-ontology")
        try await wait("ontology page") { home.ontologyOpen && home.ontology != nil }
        guard let graph = home.ontology else { throw NSError(domain: "ontology page without a graph", code: 1) }
        try require(graph.validate().isEmpty && (graph.counts.objects["decision"] ?? 0) > 0 && (graph.counts.objects["session"] ?? 0) > 0)
        try require((graph.counts.relations["references"] ?? 0) > 0 && graph.relations.allSatisfy { $0.status == "review" || !$0.evidence.isEmpty })
        try await capture("brain-ontology.png")
        try await pressWhenEnabled("home-review")
        try await pressWhenEnabled("copy-review-" + question.id)
        guard let command = board.string(forType: .string), command.contains(question.id),
              !command.contains(entry.title) else { throw ContextError.invalid }
        let paths = RuntimePaths()
        guard ProcessInfo.processInfo.environment["INOTCH_BRAIN"] == paths.brain.path,
              paths.brain.deletingLastPathComponent() == support.deletingLastPathComponent() else { throw ContextError.invalid }
        try Data(command.utf8).write(to: support.deletingLastPathComponent().appendingPathComponent("question-command.txt"),
                                     options: .withoutOverwriting)
        try await capture("brain-review-copy.png")
        print("reviewCopyButton=true")
        home.searchText = "SQLite"
        home.reload(root: support.appendingPathComponent("Portfolio").path)
        try await wait("other brain") { home.page?.state == "no_snapshot" }
        try require(home.page?.entries.isEmpty == true && home.questions.isEmpty && !home.reviewing && home.source == nil && home.selected == nil && home.stone == nil && home.searchText.isEmpty)
        home.showStone(.reality)
        try require(home.records?.isEmpty == true)
        home.choose(nil)
        try await capture("brain-portfolio.png")
        // model.run은 다른 작업이 진행 중이면 아무것도 하지 않고 돌아온다(정책 변경 직후의 갱신 등). 비기를 기다린 뒤 맡긴다.
        try await wait("ready for conflict fixture") { !model.busy }
        // Create a conflict only in the project page generated by this isolated diagnostic.
        model.run { engine in
            guard let snap = engine.coordinator, let slug = try snap.store.project(card.session.projectId)?.slug else {
                throw ContextError.invalid
            }
            try Data("개발용 예시(MOCK) 외부 편집".utf8).write(to: paths.brain.appendingPathComponent("wiki/projects/\(slug).md"))
            let event = CommonEvent(agentType: .claude, sessionId: card.session.sessionId,
                projectId: card.session.projectId, projectRoot: card.session.projectRoot, eventType: .promptSubmitted,
                origin: .devMock, sourceName: "개발용 예시(MOCK)", payload: ["text":"공개 충돌 확인"], verification: .userStated)
            _ = try engine.paths.spool.write(event)
            return nil
        }
        try await wait("conflict setup") { !model.busy && model.cards.contains { $0.id == card.id && $0.session.unsnappedCount > 0 } }
        model.snapProject(card.session.projectId)
        try await wait("A conflict") { !model.busy && model.sequence?.outcome == .needsAttention && !model.conflicts.isEmpty }
        try await pressWhenEnabled("home-project-snap")
        try await wait("B waiting for A") { !model.busy && model.sequence?.outcome == .waiting && model.waitingNotice != nil }
        guard let waiting = model.waitingNotice else { throw ContextError.invalid }
        let portfolio = ProjectIdentity.projectId(root: support.appendingPathComponent("Portfolio").path)
        try require(model.failedSession == nil && home.page?.state == "no_snapshot" && waiting.project == portfolio)
        // 요청한 프로젝트와 다음 행동은 보이되, 다른 프로젝트의 이름과 경로는 안내에서 제외한다.
        try require(waiting.message.hasPrefix("Portfolio 저장 대기") && waiting.message.contains("다시 스냅"))
        let otherName = URL(fileURLWithPath: card.session.projectRoot).lastPathComponent
        try require(!waiting.message.contains(otherName) && !waiting.message.contains("/"))
        try await capture("brain-project-wait.png")
        print("waitingProjectPrivacy=true")
        guard let conflict = model.conflicts.first else { throw ContextError.invalid }
        model.keep(conflict)
        try await wait("conflict resolved") { !model.busy && model.conflicts.isEmpty && model.waitingNotice == nil && home.page != nil }
        try await pressWhenEnabled("home-project-snap")
        try await wait("selected project snap") { home.page?.state == "verified" && !model.busy }
        try require(home.page?.project == ProjectIdentity.projectId(root: support.appendingPathComponent("Portfolio").path))
        print("homeProjectSnap=true")
        print("otherProjectWaitAndRetry=true")
        guard let candidate = home.page?.entries.first(where: \.isInferredCandidate),
              candidate.title == "패스 성공률의 분모는 전체 시도로 고정하기로 했습니다",
              candidate.reason == "경기별로 같은 기준을 쓰기 위해서입니다", let citation = candidate.citations.first
        else { throw ContextError.invalid }
        try await pressWhenEnabled("home-review")
        let proposalID = "pendingDecision/" + candidate.id
        try await pressWhenEnabled("review-record-" + proposalID + "-" + candidate.id)
        try await wait("candidate status") { control("detail-inferred-candidate") != nil }
        try await pressWhenEnabled("entry-source-" + citation.id)
        try await wait("candidate source") { home.source?.id == citation.id }
        try require(home.source?.storedText == candidate.title + ". 이유는 " + candidate.reason + ".")
        try await capture("brain-decision-candidate.png")
        print("naturalDecisionSource=true")
        let savedPolicy = try Policy.current(at: paths.policy)
        do {
            defer { try? savedPolicy.save(to: paths.policy) }
            try Policy.update(at: paths.policy) { $0.sessionsDeny.append(citation.sessionKey) }
            try await wait("live session revocation") {
                home.page?.state == "verified" && home.page?.entries.contains(where: { $0.id == candidate.id }) == false &&
                home.source == nil && control("entry-source-" + citation.id) == nil
            }
            try require(home.questions.allSatisfy { $0.id != proposalID })
            try await capture("brain-revoked-source.png")
            try AtomicFile.write(Data("{".utf8), to: paths.policy, permissions: 0o600)
            try await wait("invalid policy clears home") { home.root == nil && home.page == nil && home.questions.isEmpty }
        }
        try await wait("restored view policy") { home.page?.entries.contains { $0.id == candidate.id } == true }
        try require(home.source == nil)
        print("liveSourceRevocation=true")
        home.choose(nil)
        // Confirm that an explicit reference opens the earlier tool event's original line.
        let projectRoot = support.appendingPathComponent("Portfolio").path
        let projectID = ProjectIdentity.projectId(root: projectRoot)
        let observed = CommonEvent(agentType: .claude, sessionId: "MOCK-report", projectId: projectID,
            projectRoot: projectRoot, eventType: .toolFailed, origin: .devMock, sourceName: "개발용 예시(MOCK)",
            payload: ["tool_name":"Bash", "command":"swift test", "exit_code":"0"], verification: .observed)
        let declaration = CommonEvent(agentType: .codex, sessionId: "MOCK-review", projectId: projectID,
            projectRoot: projectRoot, eventType: .promptSubmitted, timestamp: observed.timestamp.addingTimeInterval(0.1),
            origin: .devMock, sourceName: "개발용 예시(MOCK)",
            payload: ["text":"[결정 recovery] 복구 검사 유지 이유: 회귀 방지 inotch:run:" + observed.deliveryId],
            verification: .userStated)
        let action = CommonEvent(agentType: .codex, sessionId: "MOCK-review", projectId: projectID,
            projectRoot: projectRoot, eventType: .promptSubmitted, timestamp: observed.timestamp.addingTimeInterval(0.2),
            origin: .devMock, sourceName: "개발용 예시(MOCK)", providerKeys: ["prompt_id": "MOCK-action"],
            payload: ["text":"[할일 inspect] 회귀 원인 찾기\nMOCK-private-line"], verification: .userStated)
        try await wait("ready for linked run fixture") { !model.busy }
        model.run { engine in
            _ = try engine.paths.spool.write(observed)
            _ = try engine.paths.spool.write(declaration)
            _ = try engine.paths.spool.write(action)
            return nil
        }
        try await wait("linked run inputs") {
            !model.busy && model.cards.filter { $0.session.projectId == projectID }.reduce(0) { $0 + $1.session.unsnappedCount } == 3
        }
        try await pressWhenEnabled("home-project-snap")
        try await wait("linked run saved") {
            !model.busy && home.page?.entries.contains { $0.linkedRuns?.first?.id == observed.deliveryId } == true
        }
        guard let linked = home.page?.entries.first(where: { $0.linkedRuns?.first?.id == observed.deliveryId }) else { throw ContextError.invalid }
        try await pressWhenEnabled("home-review")
        try await wait("linked failure question") { home.reviewing && home.questions.contains { $0.kind == .citedRunFailed } }
        guard let failedRun = home.questions.first(where: { $0.kind == .citedRunFailed }) else { throw ContextError.invalid }
        try await pressWhenEnabled("review-record-" + failedRun.id + "-" + linked.id)
        try await pressWhenEnabled("entry-source-" + observed.deliveryId)
        try await wait("linked run source") { home.source?.id == observed.deliveryId }
        try require(home.source?.storedText?.contains("swift test") == true && home.source?.line == 1)
        try await capture("brain-linked-run.png")
        print("decisionRunSource=true")
        home.closeSource()
        guard let task = home.page?.entries.first(where: { $0.topic == "inspect" }) else { throw ContextError.invalid }
        home.choose(task.id)
        try await wait("read gate") { control("handoff-read-settings") != nil }
        try require(control("copy-task-handoff") == nil)
        home.setRead(true)
        try await wait("handoff permission") { home.scope?.terminalReadAllowed == true && !model.busy && home.page != nil }
        home.choose(task.id)
        try await pressWhenEnabled("copy-task-handoff")
        try await wait("selection copy") { board.string(forType: .string)?.contains("brain_prepare_handoff") == true }
        let prompt = board.string(forType: .string) ?? ""
        try require(prompt.contains("MOCK") && prompt.contains("inspect") && prompt.contains(projectID)
                    && !prompt.contains("회귀 원인") && !prompt.contains("MOCK-private-line")
                    && !prompt.contains(action.sessionId) && !prompt.contains(projectRoot))
        try await capture("brain-task-handoff.png")
        home.choose(nil)
        home.terminal = true
        try await wait("permission control") { control("allow-paseo-handoff") != nil }
        try await capture("brain-handoff-settings.png")
        try await pressWhenEnabled("allow-paseo-handoff")
        try await wait("paseo enabled explicitly") { home.scope?.paseoHandoffAllowed == true && !model.busy && home.page != nil }
        home.choose(task.id)
        try require(control("copy-paseo-handoff") == nil && control("review-codex-handoff") == nil)
        home.reviewHandoff(decisions: [])
        try require(home.handoffDraft == nil && !home.sendingHandoff)
        home.copyHandoff(decisions: [], viaPaseo: true, to: board)
        try await wait("mock denied") { home.note.contains("인계할 수 없습니다") }
        try require(board.string(forType: .string) == prompt)
        // The separate panel action may open a review, but opening and
        // cancelling must not pair Hermes, launch Codex or write the clipboard.
        guard let selected = model.cards.first(where: { $0.session.projectRoot == projectRoot })
        else { throw ContextError.invalid }
        model.selection = selected.id
        model.openCodexHandoff()
        try await wait("manual handoff review") {
            guard let sheet = w.attachedSheet, home.page != nil, home.root == projectRoot,
                  let send = sheet.diagnosticControl("send-codex-handoff") else { return false }
            let button: AnyObject = send
            return button.isAccessibilityEnabled?() == false
        }
        try require(home.handoffDraft?.root == projectRoot && home.handoffDraft?.task == "")
        guard let cancel = w.attachedSheet?.diagnosticControl("cancel-codex-handoff") else { throw ContextError.invalid }
        try press(cancel)
        try await wait("cancel handoff review") { home.handoffDraft == nil && w.attachedSheet == nil }
        try require(!home.sendingHandoff && board.string(forType: .string) == prompt)
        for directory in ["hermes-buttons-v1", "paseo-handoffs-v1"] {
            try require(!FileManager.default.fileExists(atPath: support.appendingPathComponent(directory).path))
        }
        print("manualHandoffGate=true")
        // Only the isolated development fixture may exercise the real-marker
        // branch. No button pairing, interpreter or external daemon is present.
        let sandbox = support.deletingLastPathComponent()
        try require(RuntimePaths.isDevelopmentBundle && sandbox.lastPathComponent.hasPrefix("sessions-") &&
                    sandbox.deletingLastPathComponent().lastPathComponent == "build" &&
                    support.lastPathComponent == "Support" && paths.brain.path == sandbox.appendingPathComponent("Brain").path &&
                    sandbox.resolvingSymlinksInPath().path == sandbox.path &&
                    support.resolvingSymlinksInPath().path == support.path &&
                    paths.brain.resolvingSymlinksInPath().path == paths.brain.path)
        let fixture = CommonEvent(agentType: .codex, sessionId: "MOCK-receipt", projectId: projectID,
            projectRoot: projectRoot, eventType: .promptSubmitted, origin: .hook, sourceName: "MOCK receipt test",
            payload: ["text": "[할일 lateack] MOCK 인수 기록 표시 검사"], verification: .userStated)
        try await wait("ready for receipt fixture") { !model.busy }
        model.run { engine in
            guard let ledger = engine.coordinator else { throw ContextError.invalid }
            guard try ledger.store.insert(fixture), try ledger.snap(projectId: projectID).status == .verified
            else { throw ContextError.invalid }
            return nil
        }
        try await wait("receipt fixture snap") { !model.busy }
        home.choose(nil)
        home.reload(root: projectRoot)
        try await wait("receipt fixture visible") { home.page?.entries.contains { $0.topic == "lateack" } == true }
        guard let page = home.page, let snap = page.snapshot, let item = page.entries.first(where: { $0.topic == "lateack" }),
              let choice = HermesButton.Selection(page: page, root: projectRoot, task: "lateack", decisions: [])
        else { throw ContextError.invalid }
        // Construct the wire markers independently, not through a write API in the app.
        func hash(_ value: Any) throws -> String {
            Hashing.sha256Hex(try JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes]))
        }
        let group = try hash([projectRoot, paths.brain.path, projectID])
        let ref = try hash(["notch-dispatch-1", projectRoot, projectID, item.id, fixture.deliveryId])
        let key = Hashing.sha256Hex(#"{"project":"\#(projectID)","snapshot":"\#(snap)","task_key":"lateack","decision_keys":[]}"#)
        func mark(_ path: URL) throws {
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }
        var directory = support
        for name in ["paseo-handoffs-v1", group, ref] {
            directory.appendPathComponent(name)
            try mark(directory)
        }
        try mark(directory.appendingPathComponent(key))
        try mark(directory.appendingPathComponent("read"))
        let draft = HandoffDraft(root: projectRoot, task: "lateack")
        home.handoffDraft = draft
        try await wait("review read without detail view") {
            home.selected == nil && home.handoffWatch == choice.watch &&
                w.attachedSheet?.diagnosticControl("codex-handoff-read") != nil
        }
        guard let review = w.attachedSheet else { throw ContextError.invalid }
        try await capture("handoff-read.png", window: review)
        try mark(directory.appendingPathComponent("acknowledged"))
        try await wait("same open sheet received delayed ACK") {
            w.attachedSheet === review && home.handoffDraft?.id == draft.id &&
                home.receiptForReview(choice, draftID: draft.id)?.phase == .acknowledged &&
                review.diagnosticControl("codex-handoff-acknowledged") != nil
        }
        try await capture("handoff-ack.png", window: review)
        try require(home.handoffWatch == nil && !home.sendingHandoff && board.string(forType: .string) == prompt)
        guard let close = review.diagnosticControl("cancel-codex-handoff") else { throw ContextError.invalid }
        try press(close)
        try await wait("review stopped after close") { home.handoffDraft == nil && w.attachedSheet == nil }
        try require(home.receiptForReview(choice, draftID: draft.id) == nil && home.handoffWatch == nil)
        print("lateReceiptInOpenSheet=true")
        home.setRead(false)
        try await wait("handoff revoked") {
            home.scope?.terminalReadAllowed != true && home.scope?.paseoHandoffAllowed != true && !model.busy && home.page != nil
        }
        print("paseoDispatchGate=true")
        print("taskHandoffCopy=true")
        // Exercise the same fallback used when the optional stone images cannot be decoded.
        var fallbackSelection: Stone?
        let fallback = BrainStoneRing(project: "Notch", states: [:], select: { fallbackSelection = $0 }, image: { _ in nil })
            .frame(height: 288).padding(25).background(Color(white: 0.07)).preferredColorScheme(.dark)
        w.contentView = NSHostingView(rootView: fallback)
        try await Task.sleep(for: .milliseconds(120))
        for stone in Stone.allCases {
            guard let button = control("home-stone-" + stone.rawValue) else { throw ContextError.invalid }
            try press(button)
            try await wait("fallback-" + stone.rawValue) { fallbackSelection == stone }
        }
        try await capture("brain-ring-fallback.png")
        print("ringFallbackButtons=6")
    }
}
