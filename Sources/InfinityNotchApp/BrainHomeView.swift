import SwiftUI
import InfinityCore

private let ink = Color(red: 0.046, green: 0.052, blue: 0.059)
private let gold = Color(red: 0.94, green: 0.74, blue: 0.40)
private let cyan = Color(red: 0.47, green: 0.86, blue: 0.90)
private let secondaryInk = Color(red: 0.73, green: 0.76, blue: 0.85)
private let edge = Color.white.opacity(0.10)

private struct BrainGem: View {
    let stone: Stone
    var size: CGFloat
    var body: some View {
        Group {
            if let image = Bundle.main.image(forResource: stone.assetStem + (size <= 19 ? "-micro" : "")) {
                Image(nsImage: image).resizable().scaledToFit()
            } else { Image(systemName: "diamond.fill").resizable().scaledToFit().foregroundStyle(stone.tint) }
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct BrainHomeView: View {
    @ObservedObject var home: BrainHomeModel
    @ObservedObject var panel: PanelModel
    var queryBoard: NSPasteboard = .general
    @FocusState private var focusedSource: String?
    @FocusState private var searching: Bool

    private func cards(in scope: Policy.Project) -> [Engine.Card] {
        panel.displayCards.filter { $0.session.projectRoot == scope.root &&
            home.policy.permits(session: $0.session.agentType.rawValue + ":" + $0.session.sessionId, in: scope) }
    }
    private func state(_ stone: Stone, _ cards: [Engine.Card]) -> StoneState {
        var states = cards.compactMap { card -> StoneState? in
            guard let state = card.states[stone], state == .active else { return card.states[stone] }
            if panel.processing, panel.sequence?.expectedSessions.contains(card.id) == true { return .processing }
            if panel.failedSession == card.id { return .error }
            return panel.collecting[card.id]?.contains(stone) == true ? .collecting : .active
        }
        states.append(.dormant)
        return [.error, .processing, .collecting, .active, .synced, .dormant].first(where: states.contains) ?? .dormant
    }
    private func title(_ root: String) -> String {
        let name = URL(fileURLWithPath: root).lastPathComponent
        return home.projects.filter { URL(fileURLWithPath: $0.root).lastPathComponent == name }.count > 1 ? root : name
    }
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text("∞").font(.system(size: 31, weight: .medium)).foregroundStyle(gold)
                    Text("Infinity Wiki").font(.headline)
                }.padding(.bottom, 32)
                Text("프로젝트").font(.caption.weight(.semibold)).foregroundStyle(secondaryInk).padding(.bottom, 9)
                ScrollView {
                    ForEach(home.projects, id: \.root) { scope in
                        Button { home.reload(root: scope.root) } label: {
                            Label(title(scope.root), systemImage: "folder")
                                .font(.system(size: 15, weight: home.root == scope.root ? .semibold : .regular)).lineLimit(2)
                                .padding(11).frame(maxWidth: .infinity, alignment: .leading)
                                .background(home.root == scope.root ? gold.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 7))
                                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(home.root == scope.root ? gold.opacity(0.50) : .clear))
                        }.help(scope.root)
                    }
                }
                Divider().padding(.vertical, 13)
                Button { home.choose(nil, reviewing: true) } label: { Label("검토 질문", systemImage: "text.bubble") }
                    .disabled(home.scope?.textMode != .scanned || home.page == nil)
                    .accessibilityIdentifier("home-review").padding(.bottom, 12)
                Button { home.choose(nil); home.ontologyOpen = true } label: { Label("온톨로지", systemImage: "point.3.connected.trianglepath.dotted") }
                    .disabled(home.scope == nil || home.page == nil).accessibilityIdentifier("home-ontology").padding(.bottom, 12)
                Button { home.choose(nil); home.terminal = true } label: { Label("터미널 연결", systemImage: "terminal") }
                    .disabled(home.scope == nil || home.page == nil).padding(.bottom, 12)
                Button { home.openFiles() } label: { Label("위키 폴더 보기", systemImage: "folder") }
            }.padding(17).frame(width: 207).background(ink.opacity(0.85))
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 9) {
                    if let root = home.root, home.terminal || home.ontologyOpen || home.reviewing || home.stone != nil || home.entry != nil {
                        Button(title(root)) { home.choose(nil) }
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(secondaryInk)
                    }
                    Text(home.terminal ? "터미널 연결" : home.ontologyOpen ? "온톨로지" : home.stone?.roleTitle ?? (home.entry != nil ? "기록 상세" : home.reviewing ? "검토 질문" : "프로젝트 홈")).foregroundStyle(secondaryInk)
                    Spacer()
                    if let scope = home.scope, scope.textMode == .scanned,
                       !home.terminal, !home.ontologyOpen, !home.reviewing, home.stone == nil, home.entry == nil {
                        HStack(spacing: 6) {
                            Button { searching = true } label: { Image(systemName: "magnifyingglass") }
                                .keyboardShortcut("f").accessibilityLabel("프로젝트 검색")
                                .accessibilityIdentifier("home-find")
                            TextField("이 프로젝트 검색", text: $home.searchText)
                                .textFieldStyle(.plain).focused($searching)
                                .accessibilityIdentifier("home-search")
                            if !home.searchText.isEmpty {
                                Button { home.searchText = ""; searching = true } label: { Image(systemName: "xmark.circle.fill") }
                                    .accessibilityLabel("검색어 지우기").accessibilityIdentifier("home-clear-search")
                            }
                        }.padding(.horizontal, 9).frame(maxWidth: 205).frame(height: 27)
                            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                    }
                    if let scope = home.scope {
                        let allowed = cards(in: scope)
                        Button {
                            panel.snapProject(ProjectIdentity.projectId(root: scope.root), allowedSessions: Set(allowed.map(\.id)))
                        } label: { Label("스냅", systemImage: "hand.tap") }
                        .disabled(panel.busy || home.page == nil || !allowed.contains { $0.session.unsnappedCount > 0 })
                        .accessibilityIdentifier("home-project-snap").foregroundStyle(gold).help("이 프로젝트의 저장 가능한 세션을 함께 스냅합니다.")

                    }
                }.font(.callout).padding(.horizontal, 25).frame(height: 47).background(ink.opacity(0.6))
                Divider()
                if let notice = panel.waitingNotice, let scope = home.scope,
                   notice.project == ProjectIdentity.projectId(root: scope.root) {
                    Label(notice.message, systemImage: "clock").font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 25).padding(.vertical, 8)
                }
                GeometryReader { available in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 19) {
                            if home.terminal, let scope = home.scope { terminal(scope) }
                            else if home.ontologyOpen { ontologyPage }
                            else if let entry = home.entry { detail(entry) }
                            else if home.reviewing, home.scope?.textMode == .scanned { reviewPage }
                            else if let stone = home.stone, let scope = home.scope { stonePage(stone, scope) }
                            else { overview(height: available.size.height) }
                            if !home.note.isEmpty && home.entry.map(BrainMCP.assignable) != true {
                                Text(home.note).font(.callout).foregroundStyle(cyan)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(28)
                    }
                }
                if let scope = home.scope, cards(in: scope).contains(where: { $0.session.hasMockEvents }) {
                    Divider()
                    Text("개발용 예시(MOCK) 포함").font(.caption).foregroundStyle(secondaryInk).padding(.horizontal, 25).padding(.vertical, 9)
                }
            }
        }.buttonStyle(.plain).foregroundStyle(.white).preferredColorScheme(.dark)
        .background(ZStack {
            LinearGradient(colors: [ink,Color(red: 0.076, green: 0.082, blue: 0.088),ink], startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [gold.opacity(0.05),.clear], center: .topTrailing, startRadius: 0, endRadius: 460)
        })
        .sheet(item: $home.handoffDraft) { draft in
            HandoffSheet(home: home, draft: draft)
        }
    }

    @ViewBuilder private func overview(height: CGFloat) -> some View {
        let query = home.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let scope = home.scope, query.isEmpty {
            let allowed = cards(in: scope)
            BrainStoneRing(project: URL(fileURLWithPath: scope.root).lastPathComponent,
                          states: Dictionary(uniqueKeysWithValues: Stone.allCases.map { ($0, state($0, allowed)) }),
                          select: home.showStone)
                .frame(height: min(345, max(174, height * 0.49))).disabled(home.page == nil)
            Divider()
        }
        if home.scope == nil && home.note.isEmpty {
            Text("노치의 수집 설정에서 프로젝트 폴더를 등록하세요.").foregroundStyle(secondaryInk)
        } else if let page = home.page {
            if page.state == "legacy_snapshot" {
                Text("이 스냅은 조회 색인이 생기기 전에 저장했습니다. 위키 폴더에서 기존 문서를 볼 수 있습니다. 다음 새 이벤트를 스냅하면 여기에 표시됩니다.")
            } else if home.scope?.textMode == .metadataOnly {
                Text("메타데이터만 허용한 프로젝트입니다. 결정과 원문은 숨겨집니다.")
                sessionRows(showsRequests: false)
            } else if !query.isEmpty {
                let found = page.entries.filter { $0.title.localizedCaseInsensitiveContains(query) ||
                                                  $0.reason.localizedCaseInsensitiveContains(query) }
                if found.isEmpty {
                    Text("일치하는 결정이나 할 일이 없습니다.").foregroundStyle(secondaryInk)
                        .accessibilityIdentifier("home-no-results")
                } else {
                    rows("검색 결과", icon: "magnifyingglass", entries: found, summaries: true)
                }
            } else {
                let decisions = page.entries.filter { $0.state == "current" }, todos = page.entries.filter { $0.state == "open" }
                HStack(alignment: .top, spacing: 18) {
                    rows("최근 결정", icon: "doc.text", entries: decisions, summaries: true)
                    rows("열린 할 일", icon: "checklist", entries: todos, summaries: true)
                }
                let other = page.entries.filter { !["current","open"].contains($0.state) }
                if !other.isEmpty { rows("이전 기록과 검토 대기", icon: "clock", entries: other) }
                sessionRows(showsRequests: true)
            }
        } else if home.note.isEmpty { ProgressView().controlSize(.small) }
    }
    @ViewBuilder private func stonePage(_ stone: Stone, _ scope: Policy.Project) -> some View {
        Button { home.choose(nil) } label: { Label("프로젝트 홈", systemImage: "chevron.left") }.foregroundStyle(cyan)
        HStack(spacing: 10) {
            tile(stone)
            Text(stone.roleTitle).font(.system(size: 26, weight: .semibold))
            Text(stone.title).foregroundStyle(secondaryInk)
        }
        if stone == .space {
            let sessions = cards(in: scope)
            if sessions.isEmpty { Text("이 프로젝트에서 허용된 세션이 없습니다.") }
            ForEach(sessions) { card in
                HStack {
                    Image(systemName: "terminal").foregroundStyle(stone.tint)
                    Text(card.session.agentType.title).bold()
                    Text(card.session.sessionId).foregroundStyle(secondaryInk)
                    Spacer()
                    Text(card.session.displayLabel).font(.caption)
                }.padding(11).background(self.card)
            }
        } else if scope.textMode == .metadataOnly {
            Text("메타데이터 전용 프로젝트입니다. 본문 조회가 꺼져 있습니다.")
        } else if let page = home.page {
            if page.state == "legacy_snapshot" && (stone == .mind || stone == .power) {
                Text("이 스냅의 결정·할 일은 위키 폴더에서 확인할 수 있습니다.")
            }
            if stone == .mind {
                rows("결정 기록", icon: "doc.text", entries: page.entries.filter { $0.kind == "decision" })
            } else {
                if stone == .power { rows("할 일", icon: "checklist", entries: page.entries.filter { $0.kind == "todo" }) }
                if let records = home.records {
                    Text(stone == .reality ? "도구 검증 결과" : stone == .soul ? "사용자 요청" :
                         stone == .time ? "저장된 이벤트 이력" : "도구 실행 기록").font(.headline)
                    if records.isEmpty && home.note.isEmpty {
                        Text("이 범위에 저장 검증을 마친 기록이 없습니다.").foregroundStyle(secondaryInk)
                    }
                    ForEach(records) { item in
                        let ref = item.citation
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(ref.agent).bold()
                                Text(ref.session).font(.caption).foregroundStyle(secondaryInk)
                                Spacer()
                                Button(home.source?.id == ref.id ? "원문 닫기" : "원문 보기 ↗") {
                                    if home.source?.id == ref.id { home.closeSource() } else { home.showStoneSource(ref.id) }
                                }.foregroundStyle(cyan)
                            }
                            Text(item.eventType.sourceTitle + "  ·  " + (ISOTime.date(ref.timestamp)?.formatted(date: .abbreviated, time: .shortened) ?? ref.timestamp)).font(.caption.monospaced()).foregroundStyle(secondaryInk)
                            if home.source?.id == ref.id {
                                Text(home.source?.storedText ?? "저장된 본문 없음").textSelection(.enabled)
                                Text(ref.path + " · " + String(ref.line) + "행").font(.caption.monospaced()).textSelection(.enabled)
                            } else if !ref.excerpt.isEmpty { Text(ref.excerpt).lineLimit(2) }
                        }.padding(12).background(card)
                    }
                    if records.count == 30 { Text("최근 30건 표시").font(.caption).foregroundStyle(secondaryInk) }
                } else { ProgressView().controlSize(.small) }
            }
        }
    }

    /// Who did what: the most recent sessions with what was counted from their records.
    /// `showsRequests` is false for a project that stores no text, even if older records still hold some.
    @ViewBuilder private func sessionRows(showsRequests: Bool, limit: Int = 6) -> some View {
        if !home.sessions.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
                Label("최근 세션", systemImage: "terminal").font(.headline).padding(.bottom, 2)
                ForEach(home.sessions.prefix(limit), id: \.sessionKey) { session in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(session.agent).font(.body.weight(.semibold))
                            Text(String(session.sessionId.prefix(8))).font(.caption.monospaced()).foregroundStyle(secondaryInk)
                            if session.viaPaseo { Text("Paseo").font(.caption).foregroundStyle(cyan) }
                            Spacer(minLength: 8)
                            Text(session.last.formatted(date: .numeric, time: .shortened)).font(.caption).foregroundStyle(secondaryInk)
                        }
                        Text(session.summary + (session.filesChanged.isEmpty ? "" : " · " + session.filesChanged.prefix(3)
                            .map { FileHistory.display($0, root: home.scope?.root ?? "") }.joined(separator: ", ")
                            + (session.filesChanged.count > 3 ? " 외 \(session.filesChanged.count - 3)개" : "")))
                            .font(.callout).foregroundStyle(secondaryInk).lineLimit(1).truncationMode(.middle)
                        if showsRequests, let topic = session.topic {
                            Text(topic).font(.callout).lineLimit(1).truncationMode(.tail)
                        }
                    }.padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(alignment: .bottom) { Rectangle().fill(edge).frame(height: 1) }
                        .accessibilityElement(children: .combine).accessibilityIdentifier("home-session-" + session.sessionId)
                }
                if home.sessions.count > limit {
                    Text("외 \(home.sessions.count - limit)개 세션은 위키의 \"세션별 작업\"에서 볼 수 있습니다.").font(.caption).foregroundStyle(secondaryInk)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6).accessibilityIdentifier("home-sessions")
        }
    }

    private func rows(_ title: String, icon: String, entries: [BrainEntry], summaries: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(title, systemImage: icon).font(.headline).padding(.bottom, 2)
            if entries.isEmpty { Text("아직 기록이 없습니다.").foregroundStyle(secondaryInk).padding(.vertical, 8) }
            ForEach(entries) { item in
                Button { home.choose(item.id) } label: {
                    if summaries {
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Image(systemName: item.kind == "todo" ? "square" : "doc.text")
                                .font(.callout).foregroundStyle(secondaryInk)
                            Text(item.title).font(.body).lineLimit(2)
                            Spacer(minLength: 0)
                            if item.isInferredCandidate { Text("결정 후보").font(.caption).foregroundStyle(secondaryInk) }
                            if item.isAgentWrittenTask { Text("에이전트가 적음").font(.caption).foregroundStyle(secondaryInk) }
                        }.padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
                            .overlay(alignment: .bottom) { Rectangle().fill(edge).frame(height: 1) }.contentShape(Rectangle())
                    } else {
                        HStack(spacing: 12) {
                            tile(item.kind == "todo" ? .power : .mind)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title).font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                                Text([item.isInferredCandidate ? "결정 후보" : "", item.isAgentWrittenTask ? "에이전트가 적음" : "", item.reason, "근거 " + String(item.citations.count) + "개"].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.callout).foregroundStyle(secondaryInk)
                            }
                            Spacer(); Image(systemName: "chevron.right").foregroundStyle(secondaryInk)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(13).background(card)
                    }
                }.accessibilityIdentifier("brain-entry-" + item.id)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var card: some View {
        RoundedRectangle(cornerRadius: 10).fill(gold.opacity(0.08))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(edge))
    }
    private func tile(_ stone: Stone) -> some View {
        BrainGem(stone: stone, size: 29).padding(6).background(stone.tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
    }
    private var reviewPage: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("검토 질문").font(.system(size: 25, weight: .semibold))
            if home.page == nil {
                ProgressView().controlSize(.small)
            } else if home.page?.state == "legacy_snapshot" {
                Text("이 스냅에는 관계를 조회할 수 있는 색인이 없습니다.").foregroundStyle(secondaryInk)
            } else if home.questions.isEmpty {
                Text("현재 읽을 수 있는 기록에서 검토할 관계를 찾지 못했습니다.")
                    .foregroundStyle(secondaryInk)
            } else {
                Text("기록을 열어 근거를 비교하세요. 비슷한 결정은 검토 대상으로만 표시하며 자동으로 합치지 않습니다.")
                    .font(.callout).foregroundStyle(secondaryInk)
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(home.questions) { question in
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(question.prompt).font(.headline)
                                Spacer()
                                if home.scope?.terminalReadAllowed == true {
                                    Button { home.copyQuestion(question, to: queryBoard) } label: {
                                        Label("조회 명령 복사", systemImage: "terminal")
                                    }.font(.callout).foregroundStyle(cyan)
                                        .accessibilityIdentifier("copy-review-" + question.id)
                                        .help("현재 프로젝트 폴더의 터미널에서 이 질문과 근거를 조회합니다.")
                                }
                            }
                            ForEach(question.records) { item in
                                Button { home.choose(item.id, reviewing: true) } label: {
                                    HStack {
                                        Image(systemName: "doc.text")
                                        if question.kind == .changedDecision {
                                            Text(item.id == question.records.first?.id ? "이전" : "후속").foregroundStyle(secondaryInk)
                                        }
                                        if question.kind == .similarDecision, let key = item.topic {
                                            Text(key).font(.caption.monospaced()).foregroundStyle(cyan)
                                        }
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(item.title)
                                            if question.kind == .similarDecision && !item.reason.isEmpty {
                                                Text(item.reason).font(.caption).foregroundStyle(secondaryInk)
                                            }
                                        }
                                        Spacer()
                                        Text("근거 " + String(item.citations.count) + "개").font(.callout).foregroundStyle(secondaryInk)
                                        Image(systemName: "chevron.right")
                                    }.padding(.vertical, 6).contentShape(Rectangle())
                                }.accessibilityIdentifier("review-record-" + question.id + "-" + item.id)
                            }
                            Divider()
                        }
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detail(_ entry: BrainEntry) -> some View {
        let stone: Stone = entry.kind == "todo" ? .power : .mind
        let agents = Set(entry.citations.map { $0.agent + " · " + $0.session }).sorted()
        return VStack(alignment: .leading, spacing: 17) {
            Button { home.choose(nil, reviewing: home.reviewing) } label: { Label(home.reviewing ? "검토 질문" : "프로젝트 홈", systemImage: "chevron.left").font(.callout).foregroundStyle(cyan) }
            HStack(spacing: 13) {
                tile(stone)
                VStack(alignment: .leading, spacing: 6) {
                    if entry.isInferredCandidate {
                        Text("자동 추출한 결정 후보 · 검토 대기").font(.caption).foregroundStyle(secondaryInk)
                            .accessibilityIdentifier("detail-inferred-candidate")
                    }
                    if entry.pendingReason == "withdrawn" || entry.pendingReason == "needs_review" {
                        Text(entry.pendingReason == "withdrawn" ? "사용자가 철회한 결정" : "조건·재검토 확인 필요")
                            .font(.caption).foregroundStyle(gold)
                    }
                    Text(entry.title).font(.system(size: 25, weight: .semibold))
                    if !entry.reason.isEmpty { Text("결정 이유   " + entry.reason).foregroundStyle(secondaryInk) }
                }
            }
            if entry.isInferredCandidate {
                VStack(alignment: .leading, spacing: 8) {
                    Text("이 후보를 결정으로 확정하려면 아래 한 줄을 이 프로젝트의 에이전트 대화에 직접 보내세요. 다음 스냅에서 결정으로 바뀝니다. 키(d-…)는 주제 이름으로 바꿔도 됩니다.")
                        .font(.callout).foregroundStyle(secondaryInk).fixedSize(horizontal: false, vertical: true)
                    Button { home.copyConfirmation(of: entry) } label: { Label("확정 문구 복사", systemImage: "checkmark.seal") }
                        .buttonStyle(.bordered).accessibilityIdentifier("copy-confirmation")
                    if !home.note.isEmpty { Text(home.note).font(.caption).foregroundStyle(cyan) }
                }
            }
            if BrainMCP.assignable(entry) {
                TaskHandoff(home: home, board: queryBoard)
                    .id(entry.id + (home.page?.snapshot ?? ""))
            } else if entry.isAgentWrittenTask && entry.state == "open" {
                Label("에이전트가 제안한 일입니다. 직접 할 일로 기록한 뒤 스냅하면 인계할 수 있습니다.", systemImage: "person.crop.circle.badge.questionmark")
                    .font(.callout).foregroundStyle(secondaryInk).fixedSize(horizontal: false, vertical: true)
            }
            if !agents.isEmpty { BrainBranches(stone: stone, sessions: agents) }
            Label("근거 세션 " + String(agents.count) + "개", systemImage: "link").font(.headline)
            ForEach(entry.citations) { citationCard($0) }
            if let runs = entry.linkedRuns {
                Label("결정에서 인용한 실행", systemImage: "terminal").font(.headline)
                ForEach(runs) { run in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(outcome(of: run)).font(.callout.bold())
                        citationCard(run.citation)
                    }
                }
            }
        }
    }

    private func outcome(of run: DecisionRunEvidence) -> String {
        switch run.outcome {
        case .toolFailed: return "도구가 실패를 보고함"
        case .exitedZero, .exitedNonzero: return "종료 코드 " + (run.exitCode.map(String.init) ?? "미상")
        case .unknown: return "종료 코드 미상"
        }
    }

    private func citationCard(_ citation: BrainCitation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "terminal").foregroundStyle(secondaryInk).accessibilityHidden(true)
                Text(citation.agent).font(.headline)
                Text(citation.session).font(.caption).foregroundStyle(secondaryInk)
                Spacer()
                Button("원문 보기 ↗") { home.showSource(citation.id) }.foregroundStyle(cyan).focused($focusedSource, equals: citation.id)
                    .accessibilityIdentifier("entry-source-" + citation.id)
            }
            if home.source?.id == citation.id {
                Text(home.source?.storedText ?? "저장된 본문 없음").textSelection(.enabled)
                Text(citation.path + " · " + String(citation.line) + "행").font(.caption.monospaced()).foregroundStyle(secondaryInk).textSelection(.enabled)
                Button("원문 닫기") { home.closeSource(); focusedSource = citation.id }
            } else {
                Text(citation.excerpt.isEmpty ? "저장된 본문 없음" : citation.excerpt).lineLimit(2).foregroundStyle(secondaryInk)
            }
        }.padding(13).background(card)
    }

    /// What kinds of things this project's brain holds, how they are related, and whether the rules hold.
    @ViewBuilder private var ontologyPage: some View {
        Text("온톨로지").font(.system(size: 30, weight: .semibold))
        Text("이 프로젝트의 검증된 스냅이 담고 있는 것과 그 사이의 관계입니다. 기록된 관계는 모두 근거 기록을 가리킵니다.")
            .foregroundStyle(secondaryInk).fixedSize(horizontal: false, vertical: true)
        if let graph = home.ontology {
            let counts = graph.counts, violations = graph.validate(), waiting = graph.objects.filter(\.review)
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 9) {
                    Label("객체 \(graph.objects.count)개", systemImage: "square.on.circle").font(.headline).padding(.bottom, 2)
                    ForEach(Ontology.ObjectType.allCases, id: \.self) { type in
                        ontologyRow(Ontology.info(type).name, counts.objects[type.rawValue] ?? 0, Ontology.info(type).meaning)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 9) {
                    Label("관계 \(graph.relations.count)개", systemImage: "arrow.triangle.branch").font(.headline).padding(.bottom, 2)
                    ForEach(Ontology.RelationType.allCases, id: \.self) { type in
                        ontologyRow(Ontology.info(type).name, counts.relations[type.rawValue] ?? 0,
                                    Ontology.info(type).allowed.map { Ontology.info($0.from).name + " → " + Ontology.info($0.to).name }.joined(separator: ", "))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.accessibilityIdentifier("ontology-counts")
            VStack(alignment: .leading, spacing: 8) {
                Label(violations.isEmpty ? "규칙 \(Ontology.rules.count)개 모두 통과" : "규칙 위반 \(violations.count)건",
                      systemImage: violations.isEmpty ? "checkmark.seal" : "exclamationmark.triangle")
                    .font(.headline).foregroundStyle(violations.isEmpty ? cyan : gold).accessibilityIdentifier("ontology-rules")
                ForEach(Array(violations.enumerated()), id: \.offset) { _, violation in
                    Text(violation.rule + " · " + violation.subject + " · " + violation.message).font(.callout).foregroundStyle(secondaryInk)
                }
                ForEach(Ontology.rules, id: \.id) { rule in Text("· " + rule.text).font(.callout).foregroundStyle(secondaryInk) }
            }
            VStack(alignment: .leading, spacing: 8) {
                Label("확인을 기다리는 항목 \(waiting.count)개", systemImage: "hourglass").font(.headline)
                if waiting.isEmpty { Text("모두 확인된 기록입니다.").foregroundStyle(secondaryInk) }
                ForEach(waiting, id: \.id) { object in
                    // "decision/v_…" and "task/t_…" carry the id of the entry the detail page shows.
                    Button { home.choose(String(object.id.drop { $0 != "/" }.dropFirst())) } label: {
                        HStack(spacing: 8) {
                            Text(Ontology.ObjectType(rawValue: object.type).map { Ontology.info($0).name } ?? object.type).font(.caption).foregroundStyle(secondaryInk)
                            Text(object.label).lineLimit(1)
                            Spacer(); Image(systemName: "chevron.right").foregroundStyle(secondaryInk)
                        }.padding(.vertical, 6).contentShape(Rectangle())
                            .overlay(alignment: .bottom) { Rectangle().fill(edge).frame(height: 1) }
                    }.accessibilityIdentifier("ontology-review-" + object.id)
                }
            }
            Button { home.openOntologyFiles() } label: { Label("정의 파일 보기 (schema.yaml · rules.yaml)", systemImage: "doc.text") }
                .buttonStyle(.bordered)
        } else if home.note.isEmpty { ProgressView().controlSize(.small) }
    }

    private func ontologyRow(_ name: String, _ count: Int, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(name).frame(width: 150, alignment: .leading)
            Text(String(count)).font(.body.monospacedDigit().weight(.semibold)).foregroundStyle(count == 0 ? secondaryInk : .white)
                .frame(width: 34, alignment: .trailing)
            Text(detail).font(.caption).foregroundStyle(secondaryInk).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
        }.padding(.vertical, 4).overlay(alignment: .bottom) { Rectangle().fill(edge).frame(height: 1) }
    }

    private func terminal(_ scope: Policy.Project) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("터미널 연결").font(.system(size: 30, weight: .semibold))
            Text((scope.root as NSString).abbreviatingWithTildeInPath).font(.callout.monospaced()).foregroundStyle(secondaryInk).textSelection(.enabled)
            if home.localExample == scope.root { Text("개발용 예시(MOCK)입니다. 터미널에서 시험하려면 먼저 이 폴더를 프로젝트로 등록하세요.").foregroundStyle(secondaryInk) }
            Toggle("이 프로젝트의 브레인 읽기 허용", isOn: Binding(get: { scope.terminalReadAllowed == true }, set: home.setRead))
                .toggleStyle(.switch).disabled(panel.busy || home.localExample == scope.root)
            Text("조회 안내를 기존 에이전트 대화에 붙여 넣으세요. 에이전트가 읽은 발췌는 사용하는 모델의 대화에 포함될 수 있습니다.")
                .foregroundStyle(secondaryInk)
            HStack(spacing: 12) {
                Button { home.copyGuide() } label: { Label("조회 안내 복사", systemImage: "doc.on.doc") }
                    .buttonStyle(.borderedProminent).tint(gold).disabled(scope.terminalReadAllowed != true)
                Button { home.copyMCPSetup() } label: { Label("MCP 연결 명령 복사", systemImage: "point.3.connected.trianglepath.dotted") }
                    .buttonStyle(.bordered).disabled(scope.terminalReadAllowed != true)
                    .help("Claude Code와 Codex가 이전 결정·이유·인계 문서를 읽기 전용 도구로 직접 조회하게 합니다. 한 번만 등록하면 됩니다.")
            }
            Divider()
            let permitted = scope.paseoHandoffAllowed == true
            HStack(spacing: 12) {
                Label(permitted ? "Codex 인계 허용됨" : "Codex 인계 꺼짐",
                      systemImage: permitted ? "checkmark.circle" : "lock")
                    .font(.headline).foregroundStyle(permitted ? cyan : secondaryInk)
                Button(permitted ? "인계 권한 끄기" : "인계 권한 켜기") {
                    home.setPaseoHandoff(!permitted)
                }
                .buttonStyle(.bordered)
                .disabled(panel.busy || home.localExample == scope.root ||
                          (!permitted && (!scope.canEnablePaseoHandoff || home.policy.paused)))
                .accessibilityIdentifier("allow-paseo-handoff")
            }
            if !permitted && !scope.canEnablePaseoHandoff {
                Text("먼저 위키 저장과 마스킹한 텍스트 수집, 브레인 읽기를 허용하세요.")
                    .font(.callout).foregroundStyle(secondaryInk)
            }
            Text("Quick Snap은 위키에만 저장합니다. 노치의 ‘Codex 인계’에서 선택한 뒤 ‘Hermes로 인계’를 누르면 새 Codex 세션에 작업과 결정을 보냅니다. 토큰이 소모될 수 있습니다.")
                .font(.callout).foregroundStyle(secondaryInk).fixedSize(horizontal: false, vertical: true)
            Text("앱 버튼은 프로젝트별로 한 번 연결하세요. 저장소의 HERMES-PASEO.md에서 --connect-app 절차를 확인할 수 있습니다. 이 권한은 직접 요청한 Hermes 채팅·터미널 인계에도 적용됩니다. 끄면 새 인계가 차단됩니다. 이미 시작한 작업은 Paseo에서 중지하세요.")
                .font(.callout).foregroundStyle(secondaryInk).fixedSize(horizontal: false, vertical: true)
            Divider()
            Text("최근 검증 스냅").font(.headline)
            Text(home.page?.snapshot ?? "저장 기록 없음").textSelection(.enabled)
            Text("이벤트 수신").font(.headline)
            Text(home.policy.paused ? "수집 일시정지" : "수집 허용")
            ForEach(home.receipts, id: \.self) { Text($0).font(.caption).foregroundStyle(secondaryInk) }
        }
    }
}

private struct TaskHandoff: View {
    @ObservedObject var home: BrainHomeModel
    let board: NSPasteboard
    @State private var keys: Set<String> = []

    private var decisions: [BrainEntry] {
        (home.page?.entries ?? []).filter { $0.kind == "decision" && $0.state == "current" && $0.topic != nil }
    }
    private func stage(_ phase: PaseoReceipt.Phase) -> String {
        switch phase {
        case .reserved: "인계 요청 접수"
        case .uncertain: "세션 생성 여부 확인 필요"
        case .created: "Codex 세션 생성"
        case .read: "Codex가 할 일을 조회함"
        case .acknowledged: "Codex 인수 확인"
        }
    }
    private func detail(_ receipt: PaseoReceipt) -> String {
        if !receipt.matchesSelection && receipt.phase != .reserved {
            return "이전 스냅 또는 다른 결정에 대한 인계입니다. 지금 선택한 내용은 전달되지 않았습니다."
        }
        switch receipt.phase {
        case .reserved, .uncertain:
            return "다시 요청하지 말고 Paseo에서 아래 제목의 세션을 확인하세요."
        case .created, .read:
            return "근거 확인을 기다리고 있습니다. 오래 걸리면 Paseo에서 세션과 승인 요청을 확인하세요."
        case .acknowledged:
            return "작업과 근거를 받았습니다. 실제 작업 결과는 Paseo에서 확인하세요."
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("다음 세션에 인계", systemImage: "arrow.triangle.branch").font(.headline)
                Spacer()
                if home.scope?.terminalReadAllowed == true {
                    Button { home.copyHandoff(decisions: keys.sorted(), to: board) } label: {
                        Label("인계 요청 복사", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.borderedProminent).tint(gold).foregroundStyle(ink)
                    .accessibilityIdentifier("copy-task-handoff")
                } else {
                    Button("읽기 설정 보기") { home.choose(nil); home.terminal = true }
                        .buttonStyle(.bordered).accessibilityIdentifier("handoff-read-settings")
                }
            }
            if home.scope?.terminalReadAllowed == true {
                Text("프로젝트와 스냅 ID, 작업·결정 키만 복사합니다. Hermes와 새 세션은 각자 근거를 확인합니다.")
                    .font(.callout).foregroundStyle(secondaryInk).fixedSize(horizontal: false, vertical: true)
                if !decisions.isEmpty {
                    HStack(spacing: 10) {
                        Menu {
                            ForEach(decisions) { decision in
                                if let key = decision.topic {
                                    Toggle(key + " · " + String(decision.title.prefix(45)), isOn: Binding(
                                        get: { keys.contains(key) },
                                        set: { selected in
                                            if selected && keys.count < 2 { keys.insert(key) }
                                            if !selected { keys.remove(key) }
                                        }))
                                        .disabled(keys.count == 2 && !keys.contains(key))
                                }
                            }
                        } label: { Label("결정 선택 \(keys.count)/2", systemImage: "link") }
                        .fixedSize().accessibilityIdentifier("handoff-choose-decisions")
                        Text(keys.isEmpty ? "선택 사항" : keys.sorted().joined(separator: " · "))
                            .font(.caption).lineLimit(2).foregroundStyle(cyan)
                    }
                }
                if home.scope?.paseoHandoffAllowed == true && !home.policy.paused &&
                    home.entry?.citations.contains(where: { $0.mock }) == false {
                    VStack(alignment: .leading, spacing: 5) {
                        if let receipt = home.handoffReceipt {
                            let confirmed = receipt.matchesSelection && receipt.phase == .acknowledged
                            let earlier = !receipt.matchesSelection && receipt.phase != .reserved
                            Label((earlier ? "이전 인계 · " : "") + stage(receipt.phase),
                                  systemImage: confirmed ? "checkmark.circle.fill" : "info.circle")
                                .font(.callout.weight(.semibold)).foregroundStyle(confirmed ? cyan : gold)
                                .accessibilityIdentifier("paseo-handoff-receipt")
                            Text(detail(receipt)).font(.callout).foregroundStyle(secondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(receipt.sessionTitle).font(.caption.monospaced()).textSelection(.enabled)
                        } else {
                            Button { home.reviewHandoff(decisions: keys.sorted()) } label: {
                                Label("새 Codex에 인계…", systemImage: "arrow.up.right.square")
                            }
                            .buttonStyle(.borderedProminent).tint(cyan).foregroundStyle(ink)
                            .disabled(home.sendingHandoff)
                            .accessibilityIdentifier("review-codex-handoff")
                            .help("작업과 모델을 확인한 뒤 Hermes가 Paseo에서 새 Codex 세션을 엽니다.")
                            Button { home.copyHandoff(decisions: keys.sorted(), viaPaseo: true, to: board) } label: {
                                Label("Hermes 자동 인계 요청 복사", systemImage: "arrow.right.circle")
                            }
                            .buttonStyle(.bordered).accessibilityIdentifier("copy-paseo-handoff")
                            .help("총괄 Hermes에 붙여 넣으면 선택한 작업을 새 Codex에 맡깁니다. 복사만으로 실행되지는 않습니다.")
                        }
                    }
                    .onChange(of: keys, initial: true) { _, chosen in home.watchHandoff(decisions: chosen.sorted()) }
                }
                if !home.note.isEmpty { Text(home.note).font(.caption).foregroundStyle(cyan) }
            } else {
                Text("이 프로젝트에서 브레인 읽기를 허용하면 인계 요청을 복사할 수 있습니다.")
                    .font(.callout).foregroundStyle(secondaryInk)
            }
        }
        .padding(14).background(cyan.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(cyan.opacity(0.20)))
    }
}

private struct BrainBranches: View {
    let stone: Stone
    let sessions: [String]
    var body: some View {
        let shown = Array(sessions.prefix(4)), height = max(89, CGFloat(shown.count) * 31 + 16)
        GeometryReader { geo in
            let w = geo.size.width, start = CGPoint(x: w * 0.14, y: height / 2)
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    for x in stride(from: 9, to: w, by: 18) {
                        for y in stride(from: 8, to: height, by: 18) {
                            ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.3, height: 1.3)), with: .color(gold.opacity(0.30)))
                        }
                    }
                }
                ForEach(shown.indices, id: \.self) { i in
                    let y = height * CGFloat(2*i+1) / CGFloat(2*shown.count)
                    Path { p in
                        p.move(to: start)
                        p.addCurve(to: CGPoint(x: w*0.46, y: y), control1: CGPoint(x: w*0.29,y: start.y), control2: CGPoint(x: w*0.32,y: y))
                    }.stroke(LinearGradient(colors: [cyan, .blue], startPoint: .leading, endPoint: .trailing), lineWidth: 1.4)
                    HStack { Image(systemName: "terminal").foregroundStyle(secondaryInk); Text(shown[i]).font(.caption).lineLimit(1) }
                        .frame(width: w*0.47, alignment: .leading).position(x: w*0.70,y: y)
                }
                BrainGem(stone: stone, size: 46).shadow(color: stone.tint.opacity(0.32), radius: 9).position(start)
            }
        }.frame(height: height).background(ink.opacity(0.5), in: RoundedRectangle(cornerRadius: 10)).accessibilityHidden(true)
    }
}
