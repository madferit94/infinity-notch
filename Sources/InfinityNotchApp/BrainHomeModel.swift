import SwiftUI
import InfinityCore

final class BrainHomeModel: ObservableObject {
    private unowned let panel: PanelModel
    @Published private(set) var policy = Policy()
    @Published private(set) var root: String?
    @Published private(set) var page: ContextResult?
    @Published private(set) var questions: [BrainReviewQuestion] = []
    /// What each session did, from verified records of sessions the policy permits. Most recently active first.
    @Published private(set) var sessions: [SessionDigest] = []
    @Published private(set) var reviewing = false
    @Published private(set) var source: BrainCitation?
    @Published private(set) var stone: Stone?
    @Published private(set) var records: [BrainStoneRecord]?
    @Published var selected: String?
    @Published var searchText = ""
    @Published private(set) var localExample: String?
    @Published private(set) var receipts: [String] = []
    @Published private(set) var handoffReceipt: PaseoReceipt?
    private var detailWatch: PaseoReceipt.Watch?
    private var reviewTarget: HermesButton.Selection?
    @Published private var reviewReceipt: PaseoReceipt?
    @Published var handoffDraft: HandoffDraft? {
        didSet {
            if handoffDraft?.id != oldValue?.id { reviewTarget = nil; reviewReceipt = nil; reviewSent = false }
        }
    }
    @Published private(set) var sendingHandoff = false
    private var cancellation: HermesButton.Cancellation?
    func cancelHandoff() { cancellation?.cancel() }
    /// The open sheet pressed the button for `reviewTarget`. Its record is then followed
    /// to the end, whatever snap the page shows meanwhile. Closing the sheet clears it.
    private var reviewSent = false
    @Published private(set) var loadingPage = false
    @Published var terminal = false
    /// The ontology page is open.
    @Published var ontologyOpen = false
    /// Objects and relations of the open project, from the same permitted, verified records as the rest of the page.
    @Published private(set) var ontology: OntologyGraph?
    @Published var note = ""
    private var revision = 0
    private(set) var pageRevision = 0
    private var lastRequestedRoot: String?
    private var displayedDiskPolicy: Policy?
    init(panel: PanelModel) { self.panel = panel }
    var projects: [Policy.Project] { policy.projects.filter { $0.excluded != true } }
    var scope: Policy.Project? { projects.first { $0.root == root } }
    var entry: BrainEntry? { page?.entries.first { $0.id == selected } }

    func reload(root preferred: String? = nil) {
        revision += 1
        loadingPage = true
        detailWatch = nil; handoffReceipt = nil
        pageRevision += 1
        let ticket = pageRevision, desired = preferred ?? root ?? lastRequestedRoot
        lastRequestedRoot = desired
        if preferred != nil && preferred != root { selected = nil; stone = nil; terminal = false; ontologyOpen = false; reviewing = false; searchText = "" }
        records = nil
        page = nil; questions = []; sessions = []; ontology = nil; source = nil; receipts = []; note = ""
        panel.withStorage { [weak self] engine in
            let disk = Result { try Policy.current(at: engine.paths.policy) }
            do {
                let diskPolicy = try disk.get()
                let (policy, example) = try engine.homePolicy(from: diskPolicy)
                let projects = policy.projects.filter { $0.excluded != true }
                let scope = projects.first { $0.root == desired } ?? projects.first
                let result = try scope.flatMap { try engine.coordinator?.context(project: $0, policy: policy) }
                let questions = result?.review.questions ?? []
                let receipts = scope.map { ReceptionReport.load(paths: engine.paths).lines(for: $0.root) } ?? []
                // An extra on the page: if it cannot be read, the decisions and tasks above are still shown.
                var sessions: [SessionDigest] = []
                if let scope, let store = engine.coordinator?.store,
                   let recorded = try? store.verifiedEvents(project: ProjectIdentity.projectId(root: scope.root)) {
                    sessions = SessionDigest.digests(recorded.filter { policy.permits(session: $0.event.sessionKey, in: scope) })
                }
                var graph: OntologyGraph?
                if let scope, let result { graph = try? engine.coordinator?.ontology(from: result, project: scope, policy: policy, digests: sessions) }
                DispatchQueue.main.async {
                    guard let self, self.pageRevision == ticket else { return }
                    self.displayedDiskPolicy = diskPolicy
                    self.loadingPage = false
                    self.lastRequestedRoot = scope?.root ?? desired
                    self.localExample = example; self.receipts = receipts
                    if self.root != scope?.root || scope?.textMode != .scanned { self.searchText = ""; self.reviewing = false }
                    self.policy = policy; self.root = scope?.root; self.page = result; self.questions = questions
                    self.sessions = sessions
                    self.ontology = graph
                    if self.entry == nil { self.selected = nil }
                    if let stone = self.stone, self.selected == nil, scope?.root == desired { self.showStone(stone) }
                    else if scope?.root != desired { self.stone = nil }
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self, self.pageRevision == ticket else { return }
                    self.displayedDiskPolicy = try? disk.get()
                    self.loadingPage = false
                    self.policy = Policy(); self.root = nil; self.localExample = nil
                    self.selected = nil; self.stone = nil; self.searchText = ""; self.reviewing = false
                    self.note = "검증된 기록을 읽을 수 없습니다."
                }
            }
        }
    }

    func checkDisplayedPolicy(_ disk: Policy?, revision: Int, watch: PaseoReceipt.Watch?, receipt: PaseoReceipt?) {
        guard revision == pageRevision else { return }
        guard displayedDiskPolicy == disk else { reload(); return }
        guard let watch, watch == handoffWatch else { return }
        if watch == detailWatch && receipt != handoffReceipt { handoffReceipt = receipt }
        if let receipt { recordReview(receipt, watch: watch) }
    }

    // Reuse the window's existing, read-only policy/receipt poll. A review
    // opened from the notch does not necessarily have a task detail underneath.
    var handoffWatch: PaseoReceipt.Watch? {
        guard let draft = handoffDraft else { return detailWatch }
        guard let target = reviewTarget, target.root == draft.root, target.root == root,
              reviewSent || target.snapshot == page?.snapshot, scope?.paseoHandoffAllowed == true, !policy.paused,
              reviewReceipt?.phase != .acknowledged else { return nil }
        return target.watch
    }

    func watchReview(_ target: HermesButton.Selection?, draftID: UUID) {
        guard handoffDraft?.id == draftID, !reviewSent, reviewTarget != target else { return }
        reviewTarget = target
        reviewReceipt = nil
    }

    func receiptForReview(_ target: HermesButton.Selection?, draftID: UUID) -> PaseoReceipt? {
        guard handoffDraft?.id == draftID, let target, reviewTarget == target else { return nil }
        return reviewReceipt
    }

    private func recordReview(_ receipt: PaseoReceipt, watch: PaseoReceipt.Watch) {
        guard handoffDraft != nil, reviewTarget?.watch == watch else { return }
        let next = reviewReceipt?.advanced(by: receipt) ?? receipt
        if next != reviewReceipt { reviewReceipt = next }
    }

    func watchHandoff(decisions: [String]) {
        guard let root, let page, let task = entry?.topic, scope?.paseoHandoffAllowed == true else {
            detailWatch = nil; handoffReceipt = nil
            return
        }
        let watch = BrainMCP.paseoReceiptWatch(page, root: root, task: task, decisions: decisions)
        if detailWatch != watch { detailWatch = watch; handoffReceipt = nil }
    }

    func reviewHandoff(decisions: [String]) {
        guard !sendingHandoff, handoffDraft == nil, let root, let page, let snapshot = page.snapshot,
              let task = entry?.topic, scope?.paseoHandoffAllowed == true, !policy.paused,
              HermesButton.Selection(page: page, root: root, task: task, decisions: decisions) != nil
        else { note = "최신 스냅과 사용자가 남긴 작업·결정을 확인하세요."; return }
        handoffDraft = HandoffDraft(root: root, snapshot: snapshot, task: task, decisions: decisions)
    }

    /// The sole UI launch site. Do not tie this to a snap, a timer or a view appearing.
    func sendHandoff(_ selection: HermesButton.Selection, link: HermesButton.Link, password: String,
                     completion: @escaping (Result<HermesButton.Report, Error>) -> Void) {
        guard !sendingHandoff, let draft = handoffDraft, draft.root == selection.root,
              draft.snapshot == nil || draft.snapshot == selection.snapshot,
              let page, root == selection.root, !policy.paused, scope?.paseoHandoffAllowed == true,
              HermesButton.Selection(page: page, root: selection.root, task: selection.task,
                                     decisions: selection.decisions) == selection else {
            completion(.failure(HermesButton.Failure.changed))
            return
        }
        let token = HermesButton.Cancellation()
        cancellation = token
        sendingHandoff = true
        if reviewTarget == selection { reviewSent = true }
        // Keep both the UI and the ledger queue free while the coordinator waits for ACK.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try HermesButton.send(selection, paired: link, paths: RuntimePaths(), password: password, cancellation: token) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.cancellation = nil
                self.sendingHandoff = false
                // The sheet that sent it always learns what happened: a session may exist now.
                // What it shows for another project or a revoked permission is the sheet's choice.
                guard self.handoffDraft?.id == draft.id else { return }
                if case .success(let report) = result {
                    self.recordReview(report.receipt, watch: selection.watch)
                    if self.detailWatch == selection.watch {
                        self.handoffReceipt = self.handoffReceipt?.advanced(by: report.receipt) ?? report.receipt
                    }
                }
                completion(result)
            }
        }
    }

    func choose(_ id: String?, reviewing: Bool = false) {
        revision += 1
        detailWatch = nil; handoffReceipt = nil
        self.reviewing = reviewing; selected = id; source = nil; terminal = false; ontologyOpen = false; stone = nil; records = nil; note = ""
    }
    func showStone(_ value: Stone) {
        guard page != nil else { return }
        choose(nil)
        stone = value
        guard value != .space, value != .mind, let snapshot = page?.snapshot else { records = []; return }
        loadStone(value, snapshot: snapshot, delivery: nil)
    }
    func showStoneSource(_ id: String) {
        guard let stone, let snapshot = page?.snapshot else { return }
        loadStone(stone, snapshot: snapshot, delivery: id)
    }
    private func loadStone(_ stone: Stone, snapshot: String, delivery: String?) {
        guard let root else { return }
        revision += 1
        let ticket = revision
        panel.withStorage { [weak self] engine in
            do {
                let policy = try engine.homePolicy().policy
                guard let scope = policy.projects.first(where: { $0.root == root }), let snap = engine.coordinator
                else { throw ContextError.denied }
                let records = try snap.stoneRecords(stone, project: scope, policy: policy, snapshot: snapshot, delivery: delivery)
                DispatchQueue.main.async {
                    guard let self, self.revision == ticket else { return }
                    if delivery == nil { self.records = records }
                    else if let item = records.first { self.source = item.citation }
                    else { self.reload() }
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self, self.revision == ticket else { return }
                    self.records = []; self.source = nil; self.note = "허용 범위와 원본 기록을 확인할 수 없습니다."
                }
            }
        }
    }
    func showSource(_ id: String) {
        guard let root, let snapshot = page?.snapshot else { return }
        revision += 1
        let ticket = revision
        panel.withStorage { [weak self] engine in
            do {
                let policy = try engine.homePolicy().policy
                guard let scope = policy.projects.first(where: { $0.root == root }),
                      let result = try engine.coordinator?.context(project: scope, policy: policy, snapshot: snapshot, citation: id),
                      let entry = result.entries.first,
                      let found = entry.citations.first(where: { $0.id == id }) ?? entry.linkedRuns?.first(where: { $0.id == id })?.citation
                else { throw ContextError.sourceMissing }
                DispatchQueue.main.async { guard self?.revision == ticket else { return }; self?.source = found }
            } catch {
                DispatchQueue.main.async { guard self?.revision == ticket else { return }; self?.reload() }
            }
        }
    }

    func closeSource() { revision += 1; source = nil }
    func setRead(_ allowed: Bool) {
        guard let root, localExample != root else { return }
        panel.updatePolicy { policy in
            if let i = policy.projects.firstIndex(where: { $0.root == root && $0.excluded != true }) {
                policy.projects[i].terminalReadAllowed = allowed
            }
        }
    }
    func setPaseoHandoff(_ allowed: Bool) {
        guard let root, localExample != root else { return }
        panel.updatePolicy { policy in
            guard let i = policy.projects.firstIndex(where: { $0.root == root }),
                  !allowed || (policy.projects[i].canEnablePaseoHandoff && !policy.paused) else { return }
            policy.projects[i].paseoHandoffAllowed = allowed ? true : nil
        }
    }
    func copyGuide(to board: NSPasteboard = .general) {
        copyCommand(to: board) { helper, project in
            TerminalGuide.text(helper: helper, paths: RuntimePaths(), project: project)
        }
    }
    func copyConfirmation(of entry: BrainEntry, to board: NSPasteboard = .general) {
        guard entry.isInferredCandidate else { return }
        let line = MarkerParser.confirmation(versionId: entry.id, statement: entry.title, reason: entry.reason.isEmpty ? nil : entry.reason)
        board.clearContents()
        note = board.setString(line, forType: .string)
            ? (entry.reason.isEmpty ? "복사했습니다. 끝의 \"이유:\" 뒤에 이유를 적어 보내세요." : "복사했습니다. 에이전트 대화에 붙여 넣어 보내세요.")
            : "복사 실패"
    }
    func copyMCPSetup(to board: NSPasteboard = .general) {
        guard let scope, scope.terminalReadAllowed == true else { note = "먼저 브레인 읽기를 허용하세요."; return }
        let paths = RuntimePaths()
        let text = TerminalGuide.mcpSetup(helper: HookInstaller.stableHelperPath(support: paths.support), paths: paths,
                                          project: ProjectIdentity.projectId(root: scope.root))
        board.clearContents()
        note = board.setString(text, forType: .string) ? "프로젝트 폴더의 터미널에서 실행하세요." : "복사 실패"
    }
    func copyHandoff(decisions: [String], viaPaseo: Bool = false, to board: NSPasteboard) {
        guard let root, scope?.terminalReadAllowed == true, scope?.textMode == .scanned,
              let item = entry, BrainMCP.assignable(item), let task = item.topic,
              let page, let snapshot = page.snapshot else { note = "읽기 허용과 열린 할 일을 확인하세요."; return }
        revision += 1
        let ticket = revision
        note = "최신 스냅과 근거 확인 중…"
        panel.withStorage { [weak self] engine in
            let result = Result {
                try BrainMCP.handoffPrompt(paths: engine.paths, cwd: root, project: page.project, snapshot: snapshot,
                                           task: task, decisions: decisions, viaPaseo: viaPaseo)
            }
            DispatchQueue.main.async {
                guard let self, self.revision == ticket, self.entry?.id == item.id,
                      self.page?.snapshot == snapshot, self.root == root else { return }
                switch result {
                case .success(let prompt):
                    board.clearContents()
                    let message = viaPaseo ? "인계 요청을 복사했습니다. Hermes에 붙여 넣거나 터미널에서 --from-notch로 보내세요."
                                            : "인계 요청을 복사했습니다. 같은 프로젝트의 Hermes나 새 세션에 붙여 넣으세요."
                    self.note = board.setString(prompt, forType: .string) ? message : "복사 실패"
                case .failure:
                    self.note = "인계할 수 없습니다. 읽기 권한을 확인하고 프로젝트를 다시 열어 최신 할 일을 선택하세요."
                }
            }
        }
    }
    func copyQuestion(_ question: BrainReviewQuestion, to board: NSPasteboard) {
        guard scope?.textMode == .scanned, let snapshot = page?.snapshot,
              questions.contains(where: { $0.id == question.id }) else { note = "질문을 다시 열어 주세요."; return }
        copyCommand(to: board) { helper, project in
            TerminalGuide.question(helper: helper, paths: RuntimePaths(), project: project, snapshot: snapshot, id: question.id)
        }
    }
    private func copyCommand(to board: NSPasteboard, make: (String, String) -> String) {
        guard let scope, scope.terminalReadAllowed == true,
              let helper = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("inotch"),
              FileManager.default.isExecutableFile(atPath: helper.path) else { note = "조회 도구를 확인하세요."; return }
        board.clearContents()
        note = board.setString(make(helper.path, ProjectIdentity.projectId(root: scope.root)), forType: .string) ? "현재 터미널 대화에 붙여 넣으세요." : "복사 실패"
    }
    func openOntologyFiles() {
        let folder = RuntimePaths().brain.appendingPathComponent("ontology")
        if FileManager.default.fileExists(atPath: folder.path) { NSWorkspace.shared.activateFileViewerSelecting([folder.appendingPathComponent("schema.yaml")]) }
        else { note = "정의 파일은 첫 스냅이 검증된 뒤에 생깁니다." }
    }
    func openFiles() { NSWorkspace.shared.activateFileViewerSelecting([RuntimePaths().brain.appendingPathComponent("wiki")]) }
}

extension PanelModel {
    func openCodexHandoff() {
        guard let root = current?.session.projectRoot, !busy, ready else { return }
        if home.handoffDraft != nil || home.sendingHandoff {
            (homeWindow as? AppWindow)?.bringForward()
            return
        }
        openBrainHome()
        home.handoffDraft = HandoffDraft(root: root)
    }

    func openBrainHome(queryBoard: NSPasteboard = .general) {
        if homeWindow == nil {
            let w = AppWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 680),
                styleMask: [.titled,.closable,.miniaturizable,.resizable], backing: .buffered, defer: false)
            w.title = "Infinity Wiki"; w.minSize = NSSize(width: 740, height: 490)
            w.isReleasedWhenClosed = false; w.appearance = NSAppearance(named: .darkAqua)
            w.contentView = NSHostingView(rootView: BrainHomeView(home: home, panel: self, queryBoard: queryBoard))
            w.center(); homeWindow = w
        }
        home.reload(root: current?.session.projectRoot)
        if let w = homeWindow as? AppWindow { w.bringForward() } else {
            homeWindow?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
